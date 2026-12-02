mod apple;
mod ax;
mod favorites;
mod mac;
mod settings;
mod store;

use favorites::{AppError, Favorites, Login};
use serde::Serialize;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};
use tauri::menu::{MenuBuilder, MenuItemBuilder};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Emitter, Manager, State, WebviewWindow, WindowEvent};
use tauri_plugin_global_shortcut::{Code, GlobalShortcutExt, Modifiers, Shortcut, ShortcutState};

const SHORTCUT_LABEL: &str = "⌃⌥Space";
const CLEAR_CLIPBOARD_AFTER: u64 = 60;
/// Clicks on these belong to the running action (Touch ID, Passwords' own unlock), not a click away.
const PART_OF_ACTION: [&str; 3] = [mac::PASSWORDS, "com.apple.LocalAuthentication.UIAgent", "com.apple.SecurityAgent"];
/// The panel stays up next to System Settings while access is being granted.
const SETTINGS: &str = "com.apple.systempreferences";

static BUSY: AtomicBool = AtomicBool::new(false);
static FAVORITES_UNLOCKED: AtomicBool = AtomicBool::new(false);
static LAST_CLICK_AWAY: AtomicU64 = AtomicU64::new(0);
static RECLAIM_UNTIL: AtomicU64 = AtomicU64::new(0);
static PREVIOUS_APP: AtomicI32 = AtomicI32::new(0);
/// When the running Passwords action started, for bringing the panel back after Touch ID.
static ACTION_STARTED: AtomicU64 = AtomicU64::new(0);
/// Whether the running action started in the app window rather than the shortcut panel.
static ACTION_FROM_MAIN: AtomicBool = AtomicBool::new(false);
/// When the panel last hid, so a click on the menu bar icon that first blurred the panel doesn't reopen it.
static PANEL_HIDDEN_AT: AtomicU64 = AtomicU64::new(0);

/// Panel decisions only (event names and bundle IDs, never logins), in
/// ~/Library/Logs/SnelWachtwoord/panel.log, to see why the panel did or didn't come back.
pub(crate) fn diag(message: &str) {
    use std::io::Write;
    let Some(home) = std::env::var_os("HOME") else { return };
    let dir = std::path::Path::new(&home).join("Library/Logs/SnelWachtwoord");
    let _ = std::fs::create_dir_all(&dir);
    if let Ok(mut file) = std::fs::OpenOptions::new().create(true).append(true).open(dir.join("panel.log")) {
        let _ = writeln!(file, "{} {message}", now_ms());
    }
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

struct Shared {
    favorites: Favorites<store::Keychain, store::JsonFile>,
    search_list: store::JsonFile,
    passwords: apple::Passwords,
    settings: settings::SettingsFile,
    /// Passwords is driven one action at a time.
    passwords_lock: Mutex<()>,
}

type SharedState = Arc<Shared>;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Snapshot {
    favorites: Vec<Login>,
    logins: Vec<Login>,
    accessibility: bool,
    shortcut: &'static str,
    show_dock_icon: bool,
}

/// Marks the app busy so clicks in Passwords or Touch ID don't close the panel.
struct BusyGuard;
impl BusyGuard {
    fn start() -> Result<Self, AppError> {
        if BUSY.swap(true, Ordering::SeqCst) {
            return Err(AppError::Busy);
        }
        Ok(BusyGuard)
    }
}
impl Drop for BusyGuard {
    fn drop(&mut self) {
        BUSY.store(false, Ordering::SeqCst);
    }
}

fn panel(app: &AppHandle) -> Option<WebviewWindow> {
    app.get_webview_window("panel")
}

fn main_window(app: &AppHandle) -> Option<WebviewWindow> {
    app.get_webview_window("main")
}

fn show_main(app: &AppHandle) {
    let Some(window) = main_window(app) else { return };
    diag("show main");
    mac::activate_self();
    let _ = window.unminimize();
    let _ = window.show();
    let _ = window.set_focus();
}

fn dock_policy(show: bool) -> tauri::ActivationPolicy {
    if show { tauri::ActivationPolicy::Regular } else { tauri::ActivationPolicy::Accessory }
}

/// Remembers where an action that may go through Passwords or Touch ID started. Call it only
/// after `BusyGuard::start`, so an action refused as busy leaves the running one's state alone.
fn start_action(started: u64, from_main: bool) {
    ACTION_STARTED.store(started, Ordering::SeqCst);
    ACTION_FROM_MAIN.store(from_main, Ordering::SeqCst);
}

/// Brings back the window the action started from, unless the user clicked another app meanwhile.
fn return_after_action(app: &AppHandle, started: u64) {
    if !ACTION_FROM_MAIN.load(Ordering::SeqCst) {
        return return_to_panel(app, started);
    }
    if LAST_CLICK_AWAY.load(Ordering::SeqCst) > started {
        diag("return: main skipped, clicked away during the action");
        return;
    }
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || show_main(&handle));
}

fn show_panel(app: &AppHandle) {
    show_panel_at(app, None)
}

/// Shows the panel centered, or with its top centered on `anchor` (below the menu bar icon).
fn show_panel_at(app: &AppHandle, anchor: Option<tauri::PhysicalPosition<f64>>) {
    let Some(window) = panel(app) else { return };
    diag("show");
    if !window.is_visible().unwrap_or(false) {
        let own = std::process::id() as i32;
        // Passwords or Touch ID in front means the panel returns from an action: keep the app from before it.
        let part_of_action = |pid| mac::bundle_id_of(pid).is_some_and(|id| PART_OF_ACTION.contains(&id.as_str()));
        if let Some(pid) = mac::frontmost_pid().filter(|&pid| pid != own && !part_of_action(pid)) {
            PREVIOUS_APP.store(pid, Ordering::SeqCst);
        }
        match (anchor, window.outer_size()) {
            (Some(at), Ok(size)) => {
                let _ = window.set_position(tauri::PhysicalPosition::new(at.x - size.width as f64 / 2.0, at.y));
            }
            _ => {
                let _ = window.center();
            }
        }
        let _ = app.emit("panel-opened", ());
    }
    // Make the panel the key window first: activating then brings only it forward, not the app window.
    let _ = window.show();
    let _ = window.set_focus();
    mac::activate_key_window_only();
    let _ = window.set_focus();
}

/// Hides the panel. Gives focus back to the app it was opened from unless the user clicked away.
fn hide_panel(app: &AppHandle, restore_focus: bool) {
    let Some(window) = panel(app) else { return };
    diag(&format!("hide, restore focus {restore_focus}"));
    PANEL_HIDDEN_AT.store(now_ms(), Ordering::SeqCst);
    let _ = window.hide();
    let previous = PREVIOUS_APP.swap(0, Ordering::SeqCst);
    if restore_focus && previous > 0 {
        mac::activate_pid(previous);
    }
}

/// After an action that went through Passwords or Touch ID, the panel comes back with the same
/// search, unless the user deliberately clicked another app meanwhile.
fn return_to_panel(app: &AppHandle, started: u64) {
    if LAST_CLICK_AWAY.load(Ordering::SeqCst) > started {
        diag("return: skipped, clicked away during the action");
        return;
    }
    diag("return: showing panel");
    // When Passwords hides, macOS hands focus back to the previous app a moment later.
    RECLAIM_UNTIL.store(now_ms() + 1_000, Ordering::SeqCst);
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || show_panel(&handle));
}

fn on_panel_blur(app: &AppHandle) {
    let handle = app.clone();
    let blurred_at = now_ms();
    std::thread::spawn(move || {
        // The new front app isn't always reported yet when focus starts to move.
        std::thread::sleep(std::time::Duration::from_millis(50));
        if BUSY.load(Ordering::SeqCst) || mac::frontmost_pid().and_then(mac::bundle_id_of).as_deref() == Some(SETTINGS) {
            return;
        }
        let inner = handle.clone();
        let _ = handle.run_on_main_thread(move || {
            let Some(window) = panel(&inner) else { return };
            if !window.is_visible().unwrap_or(false) || window.is_focused().unwrap_or(false) {
                return;
            }
            let clicked_away = LAST_CLICK_AWAY.load(Ordering::SeqCst) + 200 >= blurred_at;
            let front = mac::frontmost_pid().and_then(mac::bundle_id_of);
            diag(&format!("blur: front {front:?}, clicked away {clicked_away}"));
            if now_ms() < RECLAIM_UNTIL.load(Ordering::SeqCst) && !clicked_away {
                show_panel(&inner);
            } else {
                hide_panel(&inner, false);
            }
        });
    });
}

async fn blocking<T: Send + 'static>(work: impl FnOnce() -> Result<T, AppError> + Send + 'static) -> Result<T, AppError> {
    tauri::async_runtime::spawn_blocking(work).await.map_err(|e| AppError::Store(e.to_string()))?
}

#[tauri::command]
fn snapshot(state: State<SharedState>) -> Snapshot {
    Snapshot {
        // Shown empty when unreadable; adding and removing then fail instead of overwriting it.
        favorites: state.favorites.list().unwrap_or_default(),
        logins: state.search_list.load_logins(),
        accessibility: ax::is_trusted(),
        shortcut: SHORTCUT_LABEL,
        show_dock_icon: state.settings.load().show_dock_icon,
    }
}

/// Shows or hides the Dock icon (and the app in ⌘Tab) right away and remembers the choice.
#[tauri::command]
fn set_show_dock_icon(app: AppHandle, state: State<SharedState>, show: bool) -> Result<bool, AppError> {
    let mut settings = state.settings.load();
    settings.show_dock_icon = show;
    state.settings.save(&settings).map_err(|e| AppError::Store(e.to_string()))?;
    app.set_activation_policy(dock_policy(show)).map_err(|e| AppError::Store(e.to_string()))?;
    // Changing the policy can push the window behind other apps; bring it back.
    show_main(&app);
    Ok(show)
}

#[tauri::command]
fn accessibility() -> bool {
    ax::is_trusted()
}

#[tauri::command]
fn request_accessibility() {
    ax::open_trust_settings();
}

/// Reloads titles and usernames from Passwords. Never stores passwords.
#[tauri::command]
async fn refresh_apple_list(app: AppHandle, window: WebviewWindow, state: State<'_, SharedState>) -> Result<Vec<Login>, AppError> {
    let shared = state.inner().clone();
    let (started, from_main) = (now_ms(), window.label() == "main");
    let result = blocking(move || {
        let _busy = BusyGuard::start()?;
        start_action(started, from_main);
        let _one = shared.passwords_lock.lock().map_err(|e| AppError::Store(e.to_string()))?;
        let logins = shared.passwords.load_logins()?;
        shared.search_list.save_logins(&logins)?;
        Ok(logins)
    })
    .await;
    diag(&format!("refresh: {} after {} ms", if result.is_ok() { "ok" } else { "error" }, now_ms() - started));
    if !matches!(result, Err(AppError::Busy)) {
        return_after_action(&app, started);
    }
    result
}

#[tauri::command]
async fn add_favorite(app: AppHandle, window: WebviewWindow, state: State<'_, SharedState>, login: Login) -> Result<Vec<Login>, AppError> {
    let shared = state.inner().clone();
    let (started, from_main) = (now_ms(), window.label() == "main");
    let result = blocking(move || {
        let _busy = BusyGuard::start()?;
        start_action(started, from_main);
        let _one = shared.passwords_lock.lock().map_err(|e| AppError::Store(e.to_string()))?;
        shared.favorites.add(&login, &shared.passwords)
    })
    .await;
    diag(&format!("add: {} after {} ms", if result.is_ok() { "ok" } else { "error" }, now_ms() - started));
    if !matches!(result, Err(AppError::Busy)) {
        return_after_action(&app, started);
    }
    result
}

#[tauri::command]
async fn remove_favorite(state: State<'_, SharedState>, login: Login) -> Result<Vec<Login>, AppError> {
    let shared = state.inner().clone();
    blocking(move || shared.favorites.remove(&login)).await
}

/// Copies from the local copy only. The first copy after starting or locking asks macOS to authenticate.
#[tauri::command]
async fn copy_favorite(app: AppHandle, window: WebviewWindow, state: State<'_, SharedState>, login: Login) -> Result<(), AppError> {
    let shared = state.inner().clone();
    let (started, from_main) = (now_ms(), window.label() == "main");
    let needs_auth = !FAVORITES_UNLOCKED.load(Ordering::SeqCst);
    let result = blocking(move || {
        let _busy = BusyGuard::start()?;
        start_action(started, from_main);
        if needs_auth {
            if !mac::authenticate("je lokale favoriete wachtwoorden te ontgrendelen") {
                return Err(AppError::AuthDenied);
            }
            FAVORITES_UNLOCKED.store(true, Ordering::SeqCst);
        }
        let password = shared.favorites.password(&login)?;
        mac::copy_secret(&password, CLEAR_CLIPBOARD_AFTER);
        Ok(())
    })
    .await;
    match result {
        // From the panel, focus goes back to the app to paste in; the app window stays.
        Ok(()) if !from_main => {
            let handle = app.clone();
            let _ = app.run_on_main_thread(move || hide_panel(&handle, true));
        }
        Ok(()) => {}
        Err(AppError::Busy) => {}
        Err(_) if needs_auth => return_after_action(&app, started),
        Err(_) => {}
    }
    result
}

/// Usernames are not secret, so this needs no local authentication.
#[tauri::command]
fn copy_username(app: AppHandle, window: WebviewWindow, login: Login) -> Result<(), AppError> {
    if login.username.is_empty() {
        return Err(AppError::NoUsername);
    }
    mac::copy_text(&login.username);
    if window.label() == "panel" {
        hide_panel(&app, true);
    }
    Ok(())
}

#[tauri::command]
fn close_panel(app: AppHandle) {
    hide_panel(&app, true);
}

pub fn run() {
    tauri::Builder::default()
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, _shortcut, event| {
                    if event.state() != ShortcutState::Pressed {
                        return;
                    }
                    let visible = panel(app).and_then(|w| w.is_visible().ok()).unwrap_or(false);
                    if visible { hide_panel(app, true) } else { show_panel(app) }
                })
                .build(),
        )
        .setup(|app| {
            let data = app.path().app_data_dir()?;
            let settings = settings::SettingsFile(data.join("settings.json"));
            let show_dock_icon = settings.load().show_dock_icon;
            app.set_activation_policy(dock_policy(show_dock_icon));
            let handle = app.handle().clone();
            let back = app.handle().clone();
            let shared: SharedState = Arc::new(Shared {
                favorites: Favorites::new(store::Keychain, store::JsonFile(data.join("favorites.json"))),
                search_list: store::JsonFile(data.join("logins.json")),
                passwords: apple::Passwords::new(Box::new(move || {
                    // Step aside so Passwords' unlock window and Touch ID are visible.
                    if ACTION_FROM_MAIN.load(Ordering::SeqCst) {
                        return;
                    }
                    diag("unlock: hiding panel for Touch ID");
                    let inner = handle.clone();
                    let _ = handle.run_on_main_thread(move || {
                        if let Some(window) = panel(&inner) {
                            let _ = window.hide();
                        }
                    });
                }), Box::new(move || {
                    diag("unlock: done, panel comes back while reading continues");
                    return_after_action(&back, ACTION_STARTED.load(Ordering::SeqCst));
                })),
                settings,
                passwords_lock: Mutex::new(()),
            });
            app.manage(shared);

            mac::observe_lock(|| FAVORITES_UNLOCKED.store(false, Ordering::SeqCst));
            let clicks = app.handle().clone();
            mac::observe_clicks(move |target| {
                let part_of_action = target.as_deref().is_some_and(|t| PART_OF_ACTION.contains(&t));
                let busy = BUSY.load(Ordering::SeqCst);
                if busy && part_of_action {
                    return;
                }
                LAST_CLICK_AWAY.store(now_ms(), Ordering::SeqCst);
                diag(&format!("click away: {target:?}, busy {busy}"));
                // A global monitor only sees clicks in other apps, so this is a click away, also while
                // an action reads on in the background. System Settings is exempt while granting access.
                if target.as_deref() != Some(SETTINGS) {
                    if let Some(window) = panel(&clicks) {
                        if window.is_visible().unwrap_or(false) {
                            hide_panel(&clicks, false);
                        }
                    }
                }
            });

            app.global_shortcut().register(Shortcut::new(
                Some(Modifiers::CONTROL | Modifiers::ALT),
                Code::Space,
            ))?;

            let main = MenuItemBuilder::with_id("main", "Open SnelWachtwoord…").build(app)?;
            let quit = MenuItemBuilder::with_id("quit", "Stop SnelWachtwoord").build(app)?;
            let menu = MenuBuilder::new(app).items(&[&main]).separator().items(&[&quit]).build()?;
            TrayIconBuilder::with_id("tray")
                .icon_templated(tauri::include_image!("icons/tray.png"))
                .tooltip("SnelWachtwoord")
                // Left click opens the panel below the icon; right click shows the menu.
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_tray_icon_event(|tray, event| {
                    let TrayIconEvent::Click { rect, button: MouseButton::Left, button_state: MouseButtonState::Up, .. } = event
                    else {
                        return;
                    };
                    let app = tray.app_handle();
                    let Some(window) = panel(app) else { return };
                    if window.is_visible().unwrap_or(false) {
                        return hide_panel(app, true);
                    }
                    if now_ms() < PANEL_HIDDEN_AT.load(Ordering::SeqCst) + 300 {
                        return;
                    }
                    let scale = window.scale_factor().unwrap_or(1.0);
                    let position = rect.position.to_physical::<f64>(scale);
                    let size = rect.size.to_physical::<f64>(scale);
                    show_panel_at(app, Some(tauri::PhysicalPosition::new(position.x + size.width / 2.0, position.y + size.height + 4.0)));
                })
                .on_menu_event(|app, event| match event.id().as_ref() {
                    "main" => show_main(app),
                    "quit" => app.exit(0),
                    _ => {}
                })
                .build(app)?;

            if let Some(window) = panel(app.handle()) {
                let handle = app.handle().clone();
                window.on_window_event(move |event| {
                    if let WindowEvent::Focused(false) = event {
                        on_panel_blur(&handle);
                    }
                });
            }
            if let Some(window) = main_window(app.handle()) {
                let inner = window.clone();
                // Closing the window keeps the app running in the menu bar, like Polly.
                window.on_window_event(move |event| {
                    if let WindowEvent::CloseRequested { api, .. } = event {
                        api.prevent_close();
                        let _ = inner.hide();
                    }
                });
            }
            if show_dock_icon { show_main(app.handle()) } else { show_panel(app.handle()) }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            snapshot,
            accessibility,
            request_accessibility,
            refresh_apple_list,
            add_favorite,
            remove_favorite,
            copy_favorite,
            copy_username,
            close_panel,
            set_show_dock_icon
        ])
        .build(tauri::generate_context!())
        .expect("error while building SnelWachtwoord")
        .run(|app, event| {
            // Clicking the Dock icon with no window open shows the app window.
            if let tauri::RunEvent::Reopen { has_visible_windows: false, .. } = event {
                show_main(app);
            }
        });
}

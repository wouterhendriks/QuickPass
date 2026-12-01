mod apple;
mod ax;
mod favorites;
mod mac;
mod store;

use favorites::{AppError, Favorites, Login};
use serde::Serialize;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};
use tauri::menu::{MenuBuilder, MenuItemBuilder};
use tauri::tray::TrayIconBuilder;
use tauri::{AppHandle, Emitter, Manager, State, WebviewWindow, WindowEvent};
use tauri_plugin_global_shortcut::{Code, GlobalShortcutExt, Modifiers, Shortcut, ShortcutState};

/// ⌃⌥⇧Space: one key more than the Swift app's ⌃⌥Space, so both apps can run side by side.
const SHORTCUT_LABEL: &str = "⌃⌥⇧Space";
const CLEAR_CLIPBOARD_AFTER: u64 = 60;
/// Clicks on these belong to the running action (Touch ID, Passwords' own unlock), not a click away.
const PART_OF_ACTION: [&str; 3] = [mac::PASSWORDS, "com.apple.LocalAuthentication.UIAgent", "com.apple.SecurityAgent"];

static BUSY: AtomicBool = AtomicBool::new(false);
static FAVORITES_UNLOCKED: AtomicBool = AtomicBool::new(false);
static LAST_CLICK_AWAY: AtomicU64 = AtomicU64::new(0);
static RECLAIM_UNTIL: AtomicU64 = AtomicU64::new(0);
static PREVIOUS_APP: AtomicI32 = AtomicI32::new(0);

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

struct Shared {
    favorites: Favorites<store::Keychain, store::JsonFile>,
    search_list: store::JsonFile,
    passwords: apple::Passwords,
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

fn show_panel(app: &AppHandle) {
    let Some(window) = panel(app) else { return };
    if !window.is_visible().unwrap_or(false) {
        let own = std::process::id() as i32;
        if let Some(pid) = mac::frontmost_pid().filter(|&pid| pid != own) {
            PREVIOUS_APP.store(pid, Ordering::SeqCst);
        }
        let _ = window.center();
        let _ = app.emit("panel-opened", ());
    }
    mac::activate_self();
    let _ = window.show();
    let _ = window.set_focus();
}

/// Hides the panel. Gives focus back to the app it was opened from unless the user clicked away.
fn hide_panel(app: &AppHandle, restore_focus: bool) {
    let Some(window) = panel(app) else { return };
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
        return;
    }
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
        if BUSY.load(Ordering::SeqCst) {
            return;
        }
        let inner = handle.clone();
        let _ = handle.run_on_main_thread(move || {
            let Some(window) = panel(&inner) else { return };
            if !window.is_visible().unwrap_or(false) || window.is_focused().unwrap_or(false) {
                return;
            }
            let clicked_away = LAST_CLICK_AWAY.load(Ordering::SeqCst) + 200 >= blurred_at;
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
        favorites: state.favorites.list(),
        logins: state.search_list.load_logins(),
        accessibility: ax::is_trusted(),
        shortcut: SHORTCUT_LABEL,
    }
}

#[tauri::command]
fn request_accessibility() -> bool {
    ax::request_trust()
}

/// Reloads titles and usernames from Passwords. Never stores passwords.
#[tauri::command]
async fn refresh_apple_list(app: AppHandle, state: State<'_, SharedState>) -> Result<Vec<Login>, AppError> {
    let shared = state.inner().clone();
    let started = now_ms();
    let result = blocking(move || {
        let _busy = BusyGuard::start()?;
        let _one = shared.passwords_lock.lock().map_err(|e| AppError::Store(e.to_string()))?;
        let logins = shared.passwords.load_logins()?;
        shared.search_list.save_logins(&logins)?;
        Ok(logins)
    })
    .await;
    return_to_panel(&app, started);
    result
}

#[tauri::command]
async fn add_favorite(app: AppHandle, state: State<'_, SharedState>, login: Login) -> Result<Vec<Login>, AppError> {
    let shared = state.inner().clone();
    let started = now_ms();
    let result = blocking(move || {
        let _busy = BusyGuard::start()?;
        let _one = shared.passwords_lock.lock().map_err(|e| AppError::Store(e.to_string()))?;
        shared.favorites.add(&login, &shared.passwords)
    })
    .await;
    return_to_panel(&app, started);
    result
}

#[tauri::command]
async fn remove_favorite(state: State<'_, SharedState>, login: Login) -> Result<Vec<Login>, AppError> {
    let shared = state.inner().clone();
    blocking(move || shared.favorites.remove(&login)).await
}

/// Copies from the local copy only. The first copy after starting or locking asks macOS to authenticate.
#[tauri::command]
async fn copy_favorite(app: AppHandle, state: State<'_, SharedState>, login: Login) -> Result<(), AppError> {
    let shared = state.inner().clone();
    let started = now_ms();
    let needs_auth = !FAVORITES_UNLOCKED.load(Ordering::SeqCst);
    let result = blocking(move || {
        let _busy = BusyGuard::start()?;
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
        Ok(()) => {
            let handle = app.clone();
            let _ = app.run_on_main_thread(move || hide_panel(&handle, true));
        }
        Err(_) if needs_auth => return_to_panel(&app, started),
        Err(_) => {}
    }
    result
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
            app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            let data = app.path().app_data_dir()?;
            let handle = app.handle().clone();
            let shared: SharedState = Arc::new(Shared {
                favorites: Favorites::new(store::Keychain, store::JsonFile(data.join("favorites.json"))),
                search_list: store::JsonFile(data.join("logins.json")),
                passwords: apple::Passwords::new(Box::new(move || {
                    // Step aside so Passwords' unlock window and Touch ID are visible.
                    let inner = handle.clone();
                    let _ = handle.run_on_main_thread(move || {
                        if let Some(window) = panel(&inner) {
                            let _ = window.hide();
                        }
                    });
                })),
                passwords_lock: Mutex::new(()),
            });
            app.manage(shared);

            mac::observe_lock(|| FAVORITES_UNLOCKED.store(false, Ordering::SeqCst));
            mac::observe_clicks(|target| {
                let part_of_action = target.as_deref().is_some_and(|t| PART_OF_ACTION.contains(&t));
                if !(BUSY.load(Ordering::SeqCst) && part_of_action) {
                    LAST_CLICK_AWAY.store(now_ms(), Ordering::SeqCst);
                }
            });

            app.global_shortcut().register(Shortcut::new(
                Some(Modifiers::CONTROL | Modifiers::ALT | Modifiers::SHIFT),
                Code::Space,
            ))?;

            let open = MenuItemBuilder::with_id("open", format!("Open paneel ({SHORTCUT_LABEL})")).build(app)?;
            let quit = MenuItemBuilder::with_id("quit", "Stop SnelWachtwoord Proef").build(app)?;
            let menu = MenuBuilder::new(app).items(&[&open]).separator().items(&[&quit]).build()?;
            TrayIconBuilder::with_id("tray")
                .icon_templated(tauri::include_image!("icons/tray.png"))
                .tooltip("SnelWachtwoord Proef")
                .menu(&menu)
                .on_menu_event(|app, event| match event.id().as_ref() {
                    "open" => show_panel(app),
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
            show_panel(app.handle());
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            snapshot,
            request_accessibility,
            refresh_apple_list,
            add_favorite,
            remove_favorite,
            copy_favorite,
            close_panel
        ])
        .run(tauri::generate_context!())
        .expect("error while running SnelWachtwoord Proef");
}

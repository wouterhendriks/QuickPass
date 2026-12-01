//! AppKit and LocalAuthentication calls: other apps, the clipboard and the lock state.

use block2::RcBlock;
use dispatch2::DispatchQueue;
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Bool};
use objc2::{class, msg_send, MainThreadMarker};
use objc2_app_kit::{
    NSApplication, NSApplicationActivationOptions, NSEvent, NSEventMask, NSPasteboard, NSPasteboardContentsOptions,
    NSPasteboardTypeString, NSRunningApplication, NSWorkspace, NSWorkspaceWillSleepNotification,
};
use objc2_foundation::{
    NSArray, NSBundle, NSDictionary, NSDistributedNotificationCenter, NSError, NSLocale, NSNotification, NSString,
};
use objc2_local_authentication::{LAContext, LAPolicy};
use std::ffi::c_void;
use std::ptr::NonNull;
use std::sync::mpsc;

pub const PASSWORDS: &str = "com.apple.Passwords";

/// Runs on the main thread and waits for the result. Never call from the main thread itself.
pub fn on_main<T: Send>(work: impl FnOnce() -> T + Send) -> T {
    if MainThreadMarker::new().is_some() {
        return work();
    }
    let mut out = None;
    DispatchQueue::main().exec_sync(|| out = Some(work()));
    out.expect("main queue ran the work")
}

fn running(bundle_id: &str) -> Option<Retained<NSRunningApplication>> {
    let apps = NSRunningApplication::runningApplicationsWithBundleIdentifier(&NSString::from_str(bundle_id));
    apps.firstObject()
}

pub fn passwords_pid() -> Option<i32> {
    running(PASSWORDS).map(|app| app.processIdentifier())
}

pub struct AppState {
    pub active: bool,
}

pub fn passwords_state() -> Option<AppState> {
    running(PASSWORDS).map(|app| AppState { active: app.isActive() })
}

pub fn hide_passwords() {
    on_main(|| {
        if let Some(app) = running(PASSWORDS) {
            app.hide();
        }
    })
}

pub fn unhide_passwords() {
    on_main(|| {
        if let Some(app) = running(PASSWORDS) {
            app.unhide();
        }
    })
}

/// macOS only lets an app come forward when the active app hands over to it.
pub fn activate_passwords() {
    on_main(|| {
        let Some(app) = running(PASSWORDS) else { return };
        if let Some(mtm) = MainThreadMarker::new() {
            let ns_app = NSApplication::sharedApplication(mtm);
            let _: () = unsafe { msg_send![&*ns_app, yieldActivationToApplication: &*app] };
        }
        app.unhide();
        app.activateWithOptions(NSApplicationActivationOptions(0));
    })
}

pub fn quit_passwords() {
    on_main(|| {
        if let Some(app) = running(PASSWORDS) {
            app.terminate();
        }
    })
}

/// Launches Passwords hidden and in the background.
pub fn launch_passwords_hidden() {
    let _ = std::process::Command::new("/usr/bin/open").args(["-g", "-j", "-b", PASSWORDS]).status();
}

/// The panel takes keyboard focus like Spotlight, so every keystroke lands in it.
pub fn activate_self() {
    on_main(|| {
        if let Some(mtm) = MainThreadMarker::new() {
            #[allow(deprecated)]
            NSApplication::sharedApplication(mtm).activateIgnoringOtherApps(true);
        }
    })
}

/// Activates this app without bringing its other windows along, so opening the panel leaves the
/// app window where it is.
pub fn activate_key_window_only() {
    on_main(|| {
        NSRunningApplication::currentApplication().activateWithOptions(NSApplicationActivationOptions(0));
    })
}

pub fn frontmost_pid() -> Option<i32> {
    NSWorkspace::sharedWorkspace().frontmostApplication().map(|app| app.processIdentifier())
}

pub fn activate_pid(pid: i32) {
    on_main(|| {
        if let Some(app) = NSRunningApplication::runningApplicationWithProcessIdentifier(pid) {
            app.activateWithOptions(NSApplicationActivationOptions(0));
        }
    })
}

pub fn bundle_id_of(pid: i32) -> Option<String> {
    NSRunningApplication::runningApplicationWithProcessIdentifier(pid)?.bundleIdentifier().map(|id| id.to_string())
}

/// Copies plain text such as a username for this Mac only, without clearing it later.
pub fn copy_text(value: &str) {
    on_main(|| {
        let pasteboard = NSPasteboard::generalPasteboard();
        pasteboard.prepareForNewContentsWithOptions(NSPasteboardContentsOptions::CurrentHostOnly);
        pasteboard.setString_forType(&NSString::from_str(value), unsafe { NSPasteboardTypeString });
    });
}

/// Copies a secret for this Mac only and asks clipboard managers not to record it. Clears it after
/// `clear_after` seconds unless something else was copied meanwhile.
pub fn copy_secret(value: &str, clear_after: u64) {
    let count = on_main(|| {
        let pasteboard = NSPasteboard::generalPasteboard();
        pasteboard.prepareForNewContentsWithOptions(NSPasteboardContentsOptions::CurrentHostOnly);
        pasteboard.setString_forType(&NSString::from_str(value), unsafe { NSPasteboardTypeString });
        pasteboard.setString_forType(&NSString::new(), &NSString::from_str("org.nspasteboard.ConcealedType"));
        pasteboard.changeCount()
    });
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_secs(clear_after));
        on_main(|| {
            let pasteboard = NSPasteboard::generalPasteboard();
            if pasteboard.changeCount() == count {
                pasteboard.clearContents();
            }
        });
    });
}

/// Touch ID or the login password, the same check the Swift app makes before the first copy.
pub fn authenticate(reason: &str) -> bool {
    let (sender, receiver) = mpsc::channel();
    let context = unsafe { LAContext::new() };
    let reply = RcBlock::new(move |allowed: Bool, _error: *mut NSError| {
        let _ = sender.send(allowed.as_bool());
    });
    unsafe {
        context.evaluatePolicy_localizedReason_reply(
            LAPolicy::DeviceOwnerAuthentication,
            &NSString::from_str(reason),
            &reply,
        )
    };
    receiver.recv().unwrap_or(false)
}

/// Calls `locked` when the screen locks or the Mac goes to sleep. Call once, on the main thread.
pub fn observe_lock(locked: impl Fn() + Clone + 'static) {
    let screen = locked.clone();
    let on_screen = RcBlock::new(move |_: NonNull<NSNotification>| screen());
    let token = unsafe {
        NSDistributedNotificationCenter::defaultCenter().addObserverForName_object_queue_usingBlock(
            Some(&NSString::from_str("com.apple.screenIsLocked")),
            None,
            None,
            &on_screen,
        )
    };
    std::mem::forget(token);
    let on_sleep = RcBlock::new(move |_: NonNull<NSNotification>| locked());
    let token = unsafe {
        NSWorkspace::sharedWorkspace().notificationCenter().addObserverForName_object_queue_usingBlock(
            Some(NSWorkspaceWillSleepNotification),
            None,
            None,
            &on_sleep,
        )
    };
    std::mem::forget(token);
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGEventGetLocation(event: *const c_void) -> crate::ax::Pair;
}

/// Reports the bundle ID of the app under every mouse click in another app. Call once, on the main thread.
pub fn observe_clicks(clicked: impl Fn(Option<String>) + 'static) {
    let handler = RcBlock::new(move |event: NonNull<NSEvent>| {
        // A global monitor's event reports this app as its target, so look at what is under the mouse.
        let cg: *const c_void = unsafe { msg_send![event.as_ref(), CGEvent] };
        let target = (!cg.is_null())
            .then(|| unsafe { CGEventGetLocation(cg) })
            .and_then(|point| crate::ax::pid_at(point.a, point.b))
            .and_then(bundle_id_of);
        clicked(target);
    });
    let monitor = NSEvent::addGlobalMonitorForEventsMatchingMask_handler(
        NSEventMask::LeftMouseDown | NSEventMask::RightMouseDown,
        &handler,
    );
    std::mem::forget(monitor);
}

/// One of Passwords' own strings in the language Passwords shows, so matching works in any language.
pub fn passwords_string(key: &str, fallback: &str) -> String {
    let lookup = || -> Option<String> {
        let bundle = NSBundle::bundleWithPath(&NSString::from_str(
            "/System/Library/PrivateFrameworks/PasswordManagerUI.framework",
        ))?;
        let preferred = NSLocale::preferredLanguages();
        let languages: Retained<NSArray<NSString>> =
            NSBundle::preferredLocalizationsFromArray_forPreferences(&bundle.localizations(), Some(&preferred));
        let language = languages.firstObject()?;
        let key = NSString::from_str(key);
        if let Some(path) = bundle.pathForResource_ofType_inDirectory_forLocalization(
            Some(&NSString::from_str("Localizable")),
            Some(&NSString::from_str("strings")),
            None,
            Some(&language),
        ) {
            let strings: Option<Retained<NSDictionary<NSString, AnyObject>>> =
                unsafe { msg_send![class!(NSDictionary), dictionaryWithContentsOfFile: &*path] };
            let strings = strings?;
            let value = strings.objectForKey(&key)?;
            return value.downcast::<NSString>().ok().map(|s| s.to_string());
        }
        None
    };
    lookup().unwrap_or_else(|| fallback.to_string())
}

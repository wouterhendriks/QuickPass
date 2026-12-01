//! Thin wrapper around the macOS Accessibility API, enough to drive Apple Passwords.

use core_foundation::array::{CFArray, CFArrayRef};
use core_foundation::base::{CFType, CFTypeID, CFTypeRef, TCFType};
use core_foundation::boolean::CFBoolean;
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::number::CFNumber;
use core_foundation::string::{CFString, CFStringRef};
use std::ffi::c_void;
use std::ptr::null;

type AXUIElementRef = CFTypeRef;

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    fn AXUIElementCreateApplication(pid: i32) -> AXUIElementRef;
    fn AXUIElementCreateSystemWide() -> AXUIElementRef;
    fn AXUIElementCopyElementAtPosition(element: AXUIElementRef, x: f32, y: f32, out: *mut AXUIElementRef) -> i32;
    fn AXUIElementGetPid(element: AXUIElementRef, pid: *mut i32) -> i32;
    fn AXUIElementCopyAttributeValue(element: AXUIElementRef, attribute: CFStringRef, value: *mut CFTypeRef) -> i32;
    fn AXUIElementSetAttributeValue(element: AXUIElementRef, attribute: CFStringRef, value: CFTypeRef) -> i32;
    fn AXUIElementPerformAction(element: AXUIElementRef, action: CFStringRef) -> i32;
    fn AXUIElementCopyActionNames(element: AXUIElementRef, names: *mut CFArrayRef) -> i32;
    fn AXUIElementSetMessagingTimeout(element: AXUIElementRef, seconds: f32) -> i32;
    fn AXUIElementGetTypeID() -> CFTypeID;
    fn AXIsProcessTrusted() -> bool;
    fn AXIsProcessTrustedWithOptions(options: CFDictionaryRef) -> bool;
    fn AXValueCreate(kind: u32, value: *const c_void) -> CFTypeRef;
    fn AXValueGetValue(value: CFTypeRef, kind: u32, out: *mut c_void) -> bool;
    static kAXTrustedCheckOptionPrompt: CFStringRef;
}

const AX_VALUE_CG_POINT: u32 = 1;

pub fn is_trusted() -> bool {
    unsafe { AXIsProcessTrusted() }
}

/// Lists this app under Privacy & Security > Accessibility and opens that pane. macOS' own prompt
/// often doesn't show for a menu bar app, so the Swift app does the same.
pub fn open_trust_settings() {
    unsafe {
        let key = CFString::wrap_under_get_rule(kAXTrustedCheckOptionPrompt);
        let options = CFDictionary::from_CFType_pairs(&[(key.as_CFType(), CFBoolean::false_value().as_CFType())]);
        AXIsProcessTrustedWithOptions(options.as_concrete_TypeRef());
    }
    let _ = std::process::Command::new("/usr/bin/open")
        .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        .status();
}

/// The process that owns whatever is on screen at this point, in top-left based coordinates.
pub fn pid_at(x: f64, y: f64) -> Option<i32> {
    unsafe {
        let system = CFType::wrap_under_create_rule(AXUIElementCreateSystemWide());
        // Called for every click, so a hung app must not stall it.
        AXUIElementSetMessagingTimeout(system.as_CFTypeRef(), 0.25);
        let mut element: AXUIElementRef = null();
        if AXUIElementCopyElementAtPosition(system.as_CFTypeRef(), x as f32, y as f32, &mut element) != 0 || element.is_null() {
            return None;
        }
        let element = CFType::wrap_under_create_rule(element);
        let mut pid = 0;
        (AXUIElementGetPid(element.as_CFTypeRef(), &mut pid) == 0 && pid > 0).then_some(pid)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
#[repr(C)]
pub struct Pair {
    pub a: f64,
    pub b: f64,
}

#[derive(Clone, PartialEq)]
pub struct El(CFType);

impl El {
    pub fn application(pid: i32) -> El {
        let element = unsafe { CFType::wrap_under_create_rule(AXUIElementCreateApplication(pid)) };
        // A busy Passwords answers slowly; the default 6 s would freeze every step.
        unsafe { AXUIElementSetMessagingTimeout(element.as_CFTypeRef(), 2.0) };
        El(element)
    }

    fn raw(&self) -> AXUIElementRef {
        self.0.as_CFTypeRef()
    }

    pub fn attr(&self, name: &str) -> Option<CFType> {
        let name = CFString::new(name);
        let mut value: CFTypeRef = null();
        let status = unsafe { AXUIElementCopyAttributeValue(self.raw(), name.as_concrete_TypeRef(), &mut value) };
        (status == 0 && !value.is_null()).then(|| unsafe { CFType::wrap_under_create_rule(value) })
    }

    pub fn string(&self, name: &str) -> Option<String> {
        self.attr(name)?.downcast::<CFString>().map(|s| s.to_string())
    }

    pub fn bool(&self, name: &str) -> Option<bool> {
        self.attr(name)?.downcast::<CFBoolean>().map(bool::from)
    }

    pub fn int(&self, name: &str) -> Option<i64> {
        self.attr(name)?.downcast::<CFNumber>()?.to_i64()
    }

    pub fn element(&self, name: &str) -> Option<El> {
        let value = self.attr(name)?;
        (value.type_of() == unsafe { AXUIElementGetTypeID() }).then(|| El(value))
    }

    pub fn elements(&self, name: &str) -> Vec<El> {
        let Some(value) = self.attr(name) else { return vec![] };
        if value.type_of() != CFArray::<CFType>::type_id() {
            return vec![];
        }
        let array: CFArray<CFType> = unsafe { CFArray::wrap_under_get_rule(value.as_CFTypeRef() as CFArrayRef) };
        let element_type = unsafe { AXUIElementGetTypeID() };
        array.iter().filter(|item| item.type_of() == element_type).map(|item| El(item.clone())).collect()
    }

    pub fn children(&self) -> Vec<El> {
        self.elements("AXChildren")
    }

    pub fn role(&self) -> Option<String> {
        self.string("AXRole")
    }

    pub fn identifier(&self) -> Option<String> {
        self.string("AXIdentifier")
    }

    pub fn perform(&self, action: &str) -> bool {
        let action = CFString::new(action);
        unsafe { AXUIElementPerformAction(self.raw(), action.as_concrete_TypeRef()) == 0 }
    }

    pub fn action_names(&self) -> Vec<String> {
        let mut names: CFArrayRef = null();
        if unsafe { AXUIElementCopyActionNames(self.raw(), &mut names) } != 0 || names.is_null() {
            return vec![];
        }
        let names: CFArray<CFType> = unsafe { CFArray::wrap_under_create_rule(names) };
        names.iter().filter_map(|n| n.downcast::<CFString>().map(|s| s.to_string())).collect()
    }

    fn set(&self, name: &str, value: CFTypeRef) -> bool {
        let name = CFString::new(name);
        unsafe { AXUIElementSetAttributeValue(self.raw(), name.as_concrete_TypeRef(), value) == 0 }
    }

    pub fn set_selected_rows(&self, rows: &[El]) -> bool {
        let items: Vec<CFType> = rows.iter().map(|r| r.0.clone()).collect();
        let array = CFArray::from_CFTypes(&items);
        self.set("AXSelectedRows", array.as_CFTypeRef())
    }

    fn pair(&self, name: &str, kind: u32) -> Pair {
        let mut out = Pair::default();
        if let Some(value) = self.attr(name) {
            unsafe { AXValueGetValue(value.as_CFTypeRef(), kind, &mut out as *mut Pair as *mut c_void) };
        }
        out
    }

    fn set_pair(&self, name: &str, kind: u32, value: Pair) {
        let created = unsafe { AXValueCreate(kind, &value as *const Pair as *const c_void) };
        if created.is_null() {
            return;
        }
        let created = unsafe { CFType::wrap_under_create_rule(created) };
        self.set(name, created.as_CFTypeRef());
    }

    pub fn position(&self) -> Pair {
        self.pair("AXPosition", AX_VALUE_CG_POINT)
    }

    pub fn move_to(&self, point: Pair) {
        self.set_pair("AXPosition", AX_VALUE_CG_POINT, point)
    }

    /// Depth-first search for an element by identifier. Skips outlines, which can hold thousands of rows.
    pub fn find(&self, identifier: &str, depth: usize) -> Option<El> {
        if depth == 0 {
            return None;
        }
        for child in self.children() {
            if child.identifier().as_deref() == Some(identifier) {
                return Some(child);
            }
            if child.role().as_deref() == Some("AXOutline") {
                continue;
            }
            if let Some(found) = child.find(identifier, depth - 1) {
                return Some(found);
            }
        }
        None
    }

    /// Like `find`, but also looks inside outlines, for the sidebar tiles.
    pub fn find_anywhere(&self, identifier: &str, depth: usize) -> Option<El> {
        if depth == 0 {
            return None;
        }
        for child in self.children() {
            if child.identifier().as_deref() == Some(identifier) {
                return Some(child);
            }
            if let Some(found) = child.find_anywhere(identifier, depth - 1) {
                return Some(found);
            }
        }
        None
    }

    /// The static texts of a row, in order.
    pub fn texts(&self, depth: usize) -> Vec<String> {
        if depth == 0 {
            return vec![];
        }
        self.children()
            .into_iter()
            .flat_map(|child| {
                if child.role().as_deref() == Some("AXStaticText") {
                    vec![child.string("AXValue").unwrap_or_default()]
                } else {
                    child.texts(depth - 1)
                }
            })
            .collect()
    }
}

// AXUIElement references are CF objects that may be used from any thread.
unsafe impl Send for El {}

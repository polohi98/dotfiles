use core::ffi::{CStr, c_char, c_void};
use core::ptr;

type Ref = *const c_void;

pub const SHIFT: u64 = 1 << 17;
pub const CONTROL: u64 = 1 << 18;
pub const OPTION: u64 = 1 << 19;
pub const COMMAND: u64 = 1 << 20;

const MODIFIER_KEYS: [(u64, u16); 4] = [
    (COMMAND, 0x37),
    (CONTROL, 0x3b),
    (SHIFT, 0x38),
    (OPTION, 0x3a),
];

const HID_EVENT_TAP: u32 = 0;
const HID_SYSTEM_STATE: i32 = 1;
const UTF8: u32 = 0x0800_0100;

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn CGEventSourceCreate(state: i32) -> Ref;
    fn CGEventCreateKeyboardEvent(source: Ref, key: u16, down: bool) -> Ref;
    fn CGEventSetFlags(event: Ref, flags: u64);
    fn CGEventPost(tap: u32, event: Ref);
    fn CFStringCreateWithCString(allocator: Ref, text: *const c_char, encoding: u32) -> Ref;
    fn CFRelease(object: Ref);
    fn CoreDockSendNotification(name: Ref, unused: i32) -> i32;
}

pub enum Action {
    Dock(&'static CStr),
    Keys { key: u16, modifiers: u64 },
}

impl Action {
    pub fn run(&self) {
        match *self {
            Self::Dock(name) => unsafe {
                let name = CFStringCreateWithCString(ptr::null(), name.as_ptr(), UTF8);
                CoreDockSendNotification(name, 0);
                CFRelease(name);
            },
            Self::Keys { key, modifiers } => press(key, modifiers),
        }
    }
}

// macOS loads its keyboard data on the first event, which delays that key press by about 30 ms.
pub fn warm_up() {
    unsafe {
        let source = CGEventSourceCreate(HID_SYSTEM_STATE);
        CFRelease(CGEventCreateKeyboardEvent(source, 0, true));
        CFRelease(source);
    }
}

fn press(key: u16, modifiers: u64) {
    let used = || {
        MODIFIER_KEYS
            .iter()
            .filter(|(flag, _)| modifiers & flag != 0)
    };
    let source = unsafe { CGEventSourceCreate(HID_SYSTEM_STATE) };
    let post = |key, down, flags| unsafe {
        let event = CGEventCreateKeyboardEvent(source, key, down);
        CGEventSetFlags(event, flags);
        CGEventPost(HID_EVENT_TAP, event);
        CFRelease(event);
    };
    // macOS ignores a synthetic system shortcut unless each modifier also goes down as a key:
    // https://github.com/AprilNEA/OpenLogi/issues/1653
    let mut held = 0;
    for (flag, modifier_key) in used() {
        held |= flag;
        post(*modifier_key, true, held);
    }
    post(key, true, held);
    post(key, false, held);
    for (flag, modifier_key) in used().rev() {
        held &= !flag;
        post(*modifier_key, false, held);
    }
    unsafe { CFRelease(source) };
}

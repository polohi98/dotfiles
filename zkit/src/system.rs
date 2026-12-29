use std::ffi::{CStr, c_char, c_int, c_ulong};

// https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/ttycom.h
const TIOCGWINSZ: c_ulong = 0x4008_7468;
const STDOUT: c_int = 1;

#[repr(C)]
#[derive(Default)]
struct WindowSize {
    rows: u16,
    columns: u16,
    x_pixels: u16,
    y_pixels: u16,
}

#[repr(C)]
struct PasswordRecord {
    name: *const c_char,
}

unsafe extern "C" {
    fn ioctl(descriptor: c_int, request: c_ulong, ...) -> c_int;
    fn getpwuid(uid: u32) -> *const PasswordRecord;
}

pub fn terminal_columns() -> Option<usize> {
    let mut size = WindowSize::default();
    // SAFETY: TIOCGWINSZ writes one winsize to the pointer, and `size` outlives the call.
    let status = unsafe { ioctl(STDOUT, TIOCGWINSZ, &raw mut size) };
    (status == 0 && size.columns > 0).then_some(size.columns.into())
}

pub fn owner_name(uid: u32) -> String {
    // SAFETY: getpwuid returns null or a record that starts with pw_name and stays valid until the next call. `zkit ls` calls it on one thread and copies the name at once.
    unsafe {
        match getpwuid(uid).as_ref() {
            Some(record) => CStr::from_ptr(record.name).to_string_lossy().into_owned(),
            None => uid.to_string(),
        }
    }
}

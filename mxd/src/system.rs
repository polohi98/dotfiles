use core::ffi::{CStr, c_char};
use core::time::Duration;

const CLOCK_UPTIME_RAW: u32 = 8;
const STANDARD_ERROR: i32 = 2;

#[link(name = "System")]
unsafe extern "C" {
    fn clock_gettime_nsec_np(clock: u32) -> u64;
    fn usleep(microseconds: u32) -> i32;
    fn dprintf(file: i32, format: *const c_char, ...) -> i32;
    fn exit(status: i32) -> !;
}

pub struct Failure {
    pub reason: &'static CStr,
    pub code: i32,
}

pub fn now() -> Duration {
    Duration::from_nanos(unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) })
}

pub fn sleep_ms(milliseconds: u32) {
    unsafe { usleep(milliseconds * 1000) };
}

pub fn exit_for_restart(failure: Failure) -> ! {
    let Failure { reason, code } = failure;
    unsafe {
        dprintf(
            STANDARD_ERROR,
            c"%s (%#x)\n".as_ptr(),
            reason.as_ptr(),
            code,
        );
        exit(1)
    }
}

#[cfg(not(test))]
#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    exit_for_restart(Failure {
        reason: c"mxd panicked",
        code: 0,
    })
}

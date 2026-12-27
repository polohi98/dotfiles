use crate::system::Failure;

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn CGRequestPostEventAccess() -> bool;
}

pub fn request() -> Result<(), Failure> {
    match unsafe { CGRequestPostEventAccess() } {
        true => Ok(()),
        false => Err(Failure {
            reason: c"turn on mxd in System Settings > Privacy & Security > Device Control and Data Access",
            code: 0,
        }),
    }
}

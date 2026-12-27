#![cfg_attr(not(test), no_std, no_main)]

mod action;
mod config;
mod gesture;
mod hid;
mod permission;
mod system;

#[cfg(test)]
#[path = "../build/config.rs"]
mod config_file;

use core::time::Duration;

use config::CONFIG;
use gesture::Hold;
use hid::{Handler, Mouse, REPORT_LEN};
use system::{Failure, exit_for_restart, now, sleep_ms};

const LOGITECH: i32 = 0x046d;
const MX_MASTER_3S_BLUETOOTH: i32 = 0xb034;

const DIRECT_DEVICE: u8 = 0xff;
const ROOT_FEATURE: u8 = 0;
const LAST_TAG: u8 = 0x0f;

const RECONNECT_NOTICE: u16 = 0x1d4b;
const BUTTONS: u16 = 0x1b04;
const DPI: u16 = 0x2201;
const SMART_SHIFT: u16 = 0x2110;
const SCROLL_WHEEL: u16 = 0x2121;

const REPLY_TIMEOUT: Duration = Duration::from_millis(100);
const POLL_INTERVAL_MS: u32 = 1;
const ATTEMPTS: usize = 40;

const GESTURE_BUTTON: u16 = 0x00c3;
const MODE_SHIFT_BUTTON: u16 = 0x00c4;
const DIVERT: u8 = 0b0000_0011;
const DIVERT_WITH_MOTION: u8 = 0b0011_0011;

type Report = [u8; REPORT_LEN];
type Parameters = [u8; REPORT_LEN - 4];

#[derive(Clone, Copy)]
struct Request {
    feature: u8,
    function: u8,
    parameters: [u8; 3],
    echoed: usize,
}

struct Daemon {
    tag: u8,
    reconnect_notice: u8,
    buttons: u8,
    hold: Option<Hold>,
    mode_shift_down: bool,
}

impl Handler for Daemon {
    fn connected(&mut self, mouse: &Mouse) {
        self.hold = None;
        self.mode_shift_down = false;
        if let Err(failure) = self.configure(mouse) {
            exit_for_restart(failure);
        }
        action::warm_up();
    }

    fn report(&mut self, mouse: &Mouse, report: Report) {
        let [_, _, feature, function_and_tag, parameters @ ..] = report;
        match (feature, function_and_tag) {
            (index, 0x00) if index == self.reconnect_notice => self.connected(mouse),
            (index, 0x00) if index == self.buttons => self.buttons_changed(&parameters),
            (index, 0x10) if index == self.buttons => {
                let [dx_high, dx_low, dy_high, dy_low, ..] = parameters;
                self.moved(
                    i16::from_be_bytes([dx_high, dx_low]),
                    i16::from_be_bytes([dy_high, dy_low]),
                );
            }
            _ => {}
        }
    }
}

impl Daemon {
    fn configure(&mut self, mouse: &Mouse) -> Result<(), Failure> {
        let features = [RECONNECT_NOTICE, BUTTONS, DPI, SMART_SHIFT, SCROLL_WHEEL];
        let lookups = features.map(|feature| {
            let [high, low] = feature.to_be_bytes();
            Request {
                feature: ROOT_FEATURE,
                function: 0,
                parameters: [high, low, 0],
                echoed: 0,
            }
        });
        let indexes = self.request(mouse, lookups)?.map(|[index, ..]| index);
        if let Some(missing) = indexes.iter().position(|&index| index == ROOT_FEATURE) {
            return Err(Failure {
                reason: c"the mouse lacks a feature",
                code: features[missing].into(),
            });
        }
        let [reconnect_notice, buttons, dpi, smart_shift, scroll_wheel] = indexes;
        self.reconnect_notice = reconnect_notice;
        self.buttons = buttons;

        let divert = |button: u16, reporting| {
            let [high, low] = button.to_be_bytes();
            Request {
                feature: buttons,
                function: 3,
                parameters: [high, low, reporting],
                echoed: 3,
            }
        };
        let [dpi_high, dpi_low] = CONFIG.dpi.to_be_bytes();
        let settings = [
            divert(GESTURE_BUTTON, DIVERT_WITH_MOTION),
            divert(MODE_SHIFT_BUTTON, DIVERT),
            Request {
                feature: dpi,
                function: 3,
                parameters: [0, dpi_high, dpi_low],
                echoed: 3,
            },
            Request {
                feature: smart_shift,
                function: 1,
                parameters: [CONFIG.wheel_mode, CONFIG.auto_disengage, 0],
                echoed: 2,
            },
            Request {
                feature: scroll_wheel,
                function: 2,
                parameters: [CONFIG.scroll_resolution, 0, 0],
                echoed: 1,
            },
        ];
        self.request(mouse, settings).map(drop)
    }

    // The mouse can drop or refuse a request just after it wakes or reconnects:
    // https://github.com/AprilNEA/OpenLogi/blob/v0.9.0/crates/openlogi-device/src/session/capture.rs
    fn request<const N: usize>(
        &mut self,
        mouse: &Mouse,
        requests: [Request; N],
    ) -> Result<[Parameters; N], Failure> {
        let mut replies = [None; N];
        let messages = requests.map(|request| {
            self.tag = self.tag % LAST_TAG + 1;
            let [first, second, third] = request.parameters;
            let mut message = [0; REPORT_LEN - 1];
            message[..6].copy_from_slice(&[
                DIRECT_DEVICE,
                request.feature,
                request.function << 4 | self.tag,
                first,
                second,
                third,
            ]);
            message
        });
        for _ in 0..ATTEMPTS {
            for (message, _) in messages.iter().zip(&replies).filter(|(_, r)| r.is_none()) {
                mouse.send(*message)?;
            }
            let sent = now();
            while now().saturating_sub(sent) < REPLY_TIMEOUT {
                let Some(report) = mouse.next_report() else {
                    sleep_ms(POLL_INTERVAL_MS);
                    continue;
                };
                let answers = |message: &[u8; REPORT_LEN - 1]| message[..3] == report[1..4];
                let Some(index) = messages.iter().position(answers) else {
                    self.report(mouse, report);
                    continue;
                };
                let echoed = requests[index].echoed;
                if report[4..4 + echoed] == messages[index][3..3 + echoed] {
                    let [_, _, _, _, reply @ ..] = report;
                    replies[index] = Some(reply);
                }
                if replies.iter().all(Option::is_some) {
                    return Ok(replies.map(Option::unwrap_or_default));
                }
            }
        }
        Err(Failure {
            reason: c"the mouse did not confirm every request",
            code: 0,
        })
    }

    fn buttons_changed(&mut self, pressed: &Parameters) {
        let is_down = |button: u16| pressed[..8].as_chunks().0.contains(&button.to_be_bytes());

        if !is_down(GESTURE_BUTTON) {
            if self.hold.take().is_some_and(|hold| hold.is_click()) {
                CONFIG.gesture_click.run();
            }
        } else if self.hold.is_none() {
            self.hold = Some(Hold::begin(now()));
        }

        let was_down = core::mem::replace(&mut self.mode_shift_down, is_down(MODE_SHIFT_BUTTON));
        if self.mode_shift_down && !was_down {
            CONFIG.mode_shift.run();
        }
    }

    fn moved(&mut self, dx: i16, dy: i16) {
        let swipe = self
            .hold
            .as_mut()
            .and_then(|hold| hold.motion(dx, dy, now()));
        if let Some(direction) = swipe {
            CONFIG.swipe(direction).run();
        }
    }
}

fn run() -> Result<(), Failure> {
    permission::request()?;
    let daemon = Daemon {
        tag: 0,
        reconnect_notice: ROOT_FEATURE,
        buttons: ROOT_FEATURE,
        hold: None,
        mode_shift_down: false,
    };
    hid::run(LOGITECH, MX_MASTER_3S_BLUETOOTH, daemon)
}

#[cfg_attr(not(test), unsafe(no_mangle))]
extern "C" fn main() -> i32 {
    match run() {
        Ok(()) => 0,
        Err(failure) => exit_for_restart(failure),
    }
}

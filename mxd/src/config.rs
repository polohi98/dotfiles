use crate::action::*;
use crate::gesture::Direction;

pub struct Config {
    pub dpi: u16,
    pub scroll_resolution: u8,
    pub wheel_mode: u8,
    pub auto_disengage: u8,
    pub mode_shift: Action,
    pub gesture_click: Action,
    gesture_up: Action,
    gesture_down: Action,
    gesture_left: Action,
    gesture_right: Action,
}

include!(concat!(env!("OUT_DIR"), "/config.rs"));

impl Config {
    pub fn swipe(&self, direction: Direction) -> &Action {
        match direction {
            Direction::Up => &self.gesture_up,
            Direction::Down => &self.gesture_down,
            Direction::Left => &self.gesture_left,
            Direction::Right => &self.gesture_right,
        }
    }
}

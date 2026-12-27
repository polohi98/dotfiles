use core::time::Duration;

// The thresholds and the stroke rules follow OpenLogi (MIT OR Apache-2.0):
// https://github.com/AprilNEA/OpenLogi/blob/v0.9.0/crates/openlogi-core/src/binding/swipe.rs
const SWIPE_DISTANCE: i32 = 50;
const MIN_CROSS_LIMIT: i32 = 40;
const REPEAT_DISTANCE: i32 = 600;
const HOLD_BEFORE_SWIPE: Duration = Duration::from_millis(160);
const PAUSE_ENDS_STROKE: Duration = Duration::from_millis(250);

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Direction {
    Up,
    Down,
    Left,
    Right,
}

impl Direction {
    fn of(dx: i32, dy: i32) -> Option<Self> {
        let horizontal = dx.abs() > dy.abs();
        let (main, cross) = if horizontal { (dx, dy) } else { (dy, dx) };
        if main.abs() < SWIPE_DISTANCE || !is_straight(main.abs(), cross) {
            return None;
        }
        Some(match (horizontal, main > 0) {
            (true, true) => Self::Right,
            (true, false) => Self::Left,
            (false, true) => Self::Down,
            (false, false) => Self::Up,
        })
    }

    fn along_and_across(self, dx: i32, dy: i32) -> (i32, i32) {
        match self {
            Self::Right => (dx, dy),
            Self::Left => (-dx, dy),
            Self::Down => (dy, dx),
            Self::Up => (-dy, dx),
        }
    }
}

fn is_straight(along: i32, across: i32) -> bool {
    across.abs() <= MIN_CROSS_LIMIT.max(along * 35 / 100)
}

struct Stroke {
    direction: Direction,
    along: i32,
    across: i32,
}

pub struct Hold {
    since: Duration,
    last_motion: Option<Duration>,
    stale_motion_dropped: bool,
    travel: (i32, i32),
    stroke: Option<Stroke>,
    swiped: bool,
}

impl Hold {
    pub fn begin(now: Duration) -> Self {
        Self {
            since: now,
            last_motion: None,
            stale_motion_dropped: false,
            travel: (0, 0),
            stroke: None,
            swiped: false,
        }
    }

    pub fn is_click(&self) -> bool {
        !self.swiped
    }

    pub fn motion(&mut self, dx: i16, dy: i16, now: Duration) -> Option<Direction> {
        // The first report of a hold carries motion from before the press.
        if !self.stale_motion_dropped {
            self.stale_motion_dropped = true;
            return None;
        }
        let (dx, dy) = (i32::from(dx), i32::from(dy));

        if self
            .last_motion
            .is_some_and(|last| now.saturating_sub(last) >= PAUSE_ENDS_STROKE)
        {
            self.stroke = None;
            if self.travel.0 * dx + self.travel.1 * dy < 0 {
                self.travel = (0, 0);
            }
        }
        self.last_motion = Some(now);

        if let Some(stroke) = &mut self.stroke {
            let (along, across) = stroke.direction.along_and_across(dx, dy);
            let returned_to_start = along < 0 && stroke.along + along <= 0;
            stroke.across = if returned_to_start {
                0
            } else {
                stroke.across + across
            };
            let earlier = stroke.along;
            stroke.along = (stroke.along + along).max(0);

            if along > 0 && along >= across.abs() {
                if stroke.along >= REPEAT_DISTANCE && is_straight(stroke.along, stroke.across) {
                    stroke.along -= REPEAT_DISTANCE;
                    let newest = stroke.along.min(along);
                    let older = stroke.along - newest;
                    stroke.across =
                        across * newest / along + (stroke.across - across) * older / earlier.max(1);
                    self.travel = (0, 0);
                    return Some(stroke.direction);
                }
                let reversing = stroke
                    .direction
                    .along_and_across(self.travel.0, self.travel.1)
                    .0
                    < 0;
                if !reversing {
                    return None;
                }
            }
        }

        self.travel.0 += dx;
        self.travel.1 += dy;
        match self.stroke.as_ref().map(|stroke| stroke.direction) {
            Some(Direction::Right) => self.travel.0 = self.travel.0.min(0),
            Some(Direction::Left) => self.travel.0 = self.travel.0.max(0),
            Some(Direction::Down) => self.travel.1 = self.travel.1.min(0),
            Some(Direction::Up) => self.travel.1 = self.travel.1.max(0),
            None => {}
        }
        if now.saturating_sub(self.since) < HOLD_BEFORE_SWIPE {
            return None;
        }
        let direction = Direction::of(self.travel.0, self.travel.1)?;
        self.stroke = Some(Stroke {
            direction,
            along: 0,
            across: 0,
        });
        self.travel = (0, 0);
        self.swiped = true;
        Some(direction)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn swipes(reports: &[(u64, i16, i16)]) -> (Vec<Direction>, bool) {
        let start = Duration::from_secs(1000);
        let mut hold = Hold::begin(start);
        hold.motion(-5000, 0, start);
        let swipes = reports
            .iter()
            .filter_map(|&(ms, dx, dy)| hold.motion(dx, dy, start + Duration::from_millis(ms)))
            .collect();
        (swipes, hold.is_click())
    }

    #[test]
    fn a_press_without_travel_is_a_click() {
        assert_eq!(swipes(&[]), (vec![], true));
        assert_eq!(swipes(&[(50, 300, 0)]), (vec![], true));
        assert_eq!(swipes(&[(200, 100, 100)]), (vec![], true));
    }

    #[test]
    fn each_direction_commits_once_past_the_threshold() {
        for (dx, dy, direction) in [
            (60, 5, Direction::Right),
            (-60, 5, Direction::Left),
            (5, 60, Direction::Down),
            (5, -60, Direction::Up),
        ] {
            assert_eq!(swipes(&[(200, dx, dy)]), (vec![direction], false));
        }
    }

    #[test]
    fn one_hold_can_repeat_reverse_and_start_again() {
        use Direction::{Left, Right};
        let repeated = [(200, 60, 0), (210, 300, 0), (220, 300, 0)];
        assert_eq!(swipes(&repeated).0, [Right, Right]);
        assert_eq!(swipes(&[(200, 60, 0), (210, -60, 0)]).0, [Right, Left]);
        assert_eq!(swipes(&[(200, 60, 0), (210, 60, 0)]).0, [Right]);
        assert_eq!(swipes(&[(200, 60, 0), (500, 60, 0)]).0, [Right, Right]);
    }
}

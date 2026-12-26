use std::time::{Duration, Instant};

#[derive(Default)]
pub struct Keyboard {
    pub session: u32,
    manual: bool,
    requested: bool,
}

impl Keyboard {
    pub fn publish(&mut self, session: u32, automatic: bool, requested: bool) {
        self.requested = requested || (self.session == session && self.requested);
        self.session = session;
        self.manual = !automatic;
    }

    pub fn tapped(&mut self) {
        self.requested = true;
    }

    pub fn follow(&mut self, new: bool) -> Action {
        match (new, self.manual, std::mem::take(&mut self.requested)) {
            (true, true, false) => Action::Wait,
            (false, _, true) => Action::Show,
            _ => Action::Sync,
        }
    }
}

#[derive(Debug, PartialEq)]
pub enum Action {
    Wait,
    Show,
    Sync,
}

#[derive(Default)]
pub struct Tap {
    fingers: usize,
    start: Option<([f32; 2], Instant)>,
}

impl Tap {
    pub fn press(&mut self, at: [f32; 2], time: Instant) {
        self.fingers += 1;
        self.start = (self.fingers == 1).then_some((at, time));
    }

    pub fn moved(&mut self, [x, y]: [f32; 2], slop: f32) {
        self.start = self.start.filter(|([a, b], _)| (x - a).hypot(y - b) <= slop);
    }

    pub fn release(&mut self, time: Instant, limit: Duration) -> Option<[f32; 2]> {
        self.fingers = self.fingers.saturating_sub(1);
        let (at, start) = self.start.take()?;
        (time.checked_duration_since(start)? < limit).then_some(at)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chat_focus_waits_but_an_explicit_action_can_open_or_reopen() {
        let mut keyboard = Keyboard::default();
        keyboard.publish(10, false, false);
        assert_eq!(keyboard.follow(true), Action::Wait);
        keyboard.tapped();
        assert_eq!(keyboard.follow(true), Action::Sync);
        assert_eq!(keyboard.follow(false), Action::Sync);
        keyboard.tapped();
        assert_eq!(keyboard.follow(false), Action::Show);
        for new in [false, true] {
            keyboard.publish(10, false, true);
            keyboard.publish(10, false, false);
            assert_eq!(keyboard.follow(new), if new { Action::Sync } else { Action::Show });
            assert_eq!(keyboard.follow(true), Action::Wait);
        }
    }

    #[test]
    fn requests_do_not_follow_focus_to_another_chat() {
        let mut keyboard = Keyboard::default();
        keyboard.publish(1, false, true);
        keyboard.publish(2, false, false);
        assert_eq!(keyboard.follow(true), Action::Wait);
        keyboard.publish(3, true, false);
        assert_eq!(keyboard.follow(true), Action::Sync);
        keyboard.publish(4, false, false);
        assert_eq!(keyboard.follow(true), Action::Wait);
    }

    #[test]
    fn only_a_short_single_press_without_a_drag_is_a_tap() {
        let mut tap = Tap::default();
        let start = Instant::now();
        let limit = Duration::from_millis(500);
        let at = [40., 50.];
        tap.press(at, start);
        tap.moved([42., 53.], 8.);
        assert_eq!(tap.release(start + limit / 2, limit), Some(at));
        tap.press(at, start);
        tap.moved([49., 50.], 8.);
        tap.moved(at, 8.);
        assert_eq!(tap.release(start, limit), None);
        tap.press(at, start);
        assert_eq!(tap.release(start + limit, limit), None);
        tap.press(at, start);
        tap.press(at, start);
        assert_eq!(tap.release(start, limit), None);
        assert_eq!(tap.release(start, limit), None);
    }
}

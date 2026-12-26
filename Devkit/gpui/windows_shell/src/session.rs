use std::{
    cell::OnceCell,
    sync::mpsc,
    thread::{self, JoinHandle},
};
use windows::{
    Win32::{
        Foundation::{HANDLE, HWND, LPARAM, LRESULT, WPARAM},
        System::{
            Power::{
                HPOWERNOTIFY, POWERBROADCAST_SETTING, RegisterPowerSettingNotification,
                UnregisterPowerSettingNotification,
            },
            RemoteDesktop::{
                NOTIFY_FOR_THIS_SESSION, WTS_CONNECTSTATE_CLASS, WTS_CURRENT_SESSION,
                WTS_SESSIONSTATE_LOCK, WTS_SESSIONSTATE_UNLOCK, WTSActive, WTSDisconnected,
                WTSFreeMemory, WTSINFOEXW, WTSQuerySessionInformationW,
                WTSRegisterSessionNotification, WTSSessionInfoEx, WTSUnRegisterSessionNotification,
            },
            SystemServices::GUID_SESSION_DISPLAY_STATUS,
        },
        UI::WindowsAndMessaging::{
            CHANGEFILTERSTRUCT, ChangeWindowMessageFilterEx, CreateWindowExW,
            DEVICE_NOTIFY_WINDOW_HANDLE, DefWindowProcW, DestroyWindow,
            DispatchMessageW, GetMessageW, KillTimer, MSG, MSGFLT_ALLOW, MSGFLTINFO_STATUS,
            PBT_POWERSETTINGCHANGE, PM_REMOVE,
            PeekMessageW, PostMessageW, RegisterClassW, SetTimer, WINDOW_STYLE, WM_APP, WM_CLOSE,
            WM_POWERBROADCAST, WM_TIMER, WM_WTSSESSION_CHANGE, WNDCLASSW, WS_EX_NOACTIVATE,
            WS_EX_TOOLWINDOW, WTS_CONSOLE_CONNECT, WTS_CONSOLE_DISCONNECT, WTS_SESSION_LOCK,
            WTS_SESSION_UNLOCK,
        },
    },
    core::{PCWSTR, PWSTR, Result, w},
};

const CLASS: PCWSTR = w!("LoomSessionWatch");
const STOP: u32 = WM_APP;
const RETRY: usize = 1;
const FIRST_RETRY: u32 = 250;
const MAX_RETRY: u32 = 30_000;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Event {
    Session(u32),
    Display(u32),
    Lost,
}

thread_local! {
    static REPORT: OnceCell<Box<dyn Fn(Event)>> = const { OnceCell::new() };
    static BROADCAST: OnceCell<(u32, fn())> = const { OnceCell::new() };
}

fn allow_message(window: HWND, message: u32) -> Result<MSGFLTINFO_STATUS> {
    let mut filter = CHANGEFILTERSTRUCT {
        cbSize: size_of::<CHANGEFILTERSTRUCT>() as u32,
        ..Default::default()
    };
    unsafe { ChangeWindowMessageFilterEx(window, message, MSGFLT_ALLOW, Some(&mut filter))? };
    Ok(filter.ExtStatus)
}

fn register_broadcast(window: HWND, message: u32, report: fn()) -> bool {
    let allowed = allow_message(window, message).is_ok();
    BROADCAST.with(|slot| _ = slot.set((message, report)));
    allowed
}

pub fn on_broadcast(message: u32, report: fn()) -> Result<bool> {
    Ok(register_broadcast(create()?, message, report))
}

fn report(event: Event) {
    REPORT.with(|report| {
        if let Some(report) = report.get() {
            report(event);
        }
    });
}

fn display(setting: LPARAM) -> Option<u32> {
    let setting = unsafe { (setting.0 as *const POWERBROADCAST_SETTING).as_ref()? };
    let is_state = setting.PowerSetting == GUID_SESSION_DISPLAY_STATUS
        && setting.DataLength as usize == size_of::<u32>();
    is_state.then(|| unsafe { (&raw const setting.Data).cast::<u32>().read_unaligned() })
}

unsafe extern "system" fn receive(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if let Some((id, notify)) = BROADCAST.with(|slot| slot.get().copied())
        && message == id
    {
        notify();
        return LRESULT(0);
    }
    match message {
        WM_WTSSESSION_CHANGE => report(Event::Session(wparam.0 as u32)),
        WM_POWERBROADCAST => {
            if wparam.0 as u32 == PBT_POWERSETTINGCHANGE
                && let Some(state) = display(lparam)
            {
                report(Event::Display(state));
            }
            return LRESULT(1);
        }
        WM_CLOSE => {}
        _ => return unsafe { DefWindowProcW(window, message, wparam, lparam) },
    }
    LRESULT(0)
}

fn state(connection: WTS_CONNECTSTATE_CLASS, flags: u32) -> Vec<Event> {
    let codes = [
        (connection == WTSActive, WTS_CONSOLE_CONNECT),
        (connection == WTSDisconnected, WTS_CONSOLE_DISCONNECT),
        (flags == WTS_SESSIONSTATE_LOCK, WTS_SESSION_LOCK),
        (flags == WTS_SESSIONSTATE_UNLOCK, WTS_SESSION_UNLOCK),
    ];
    codes
        .into_iter()
        .filter_map(|(is_so, code)| is_so.then_some(Event::Session(code)))
        .collect()
}

fn read(info: *const WTSINFOEXW, size: u32) -> Vec<Event> {
    if info.is_null() || (size as usize) < size_of::<WTSINFOEXW>() {
        return Vec::new();
    }
    let info = unsafe { info.read_unaligned() };
    if info.Level != 1 {
        return Vec::new();
    }
    let session = unsafe { info.Data.WTSInfoExLevel1 };
    state(session.SessionState, session.SessionFlags as u32)
}

fn current() -> Vec<Event> {
    let (mut info, mut size) = (PWSTR::null(), 0);
    let found = unsafe {
        WTSQuerySessionInformationW(
            None,
            WTS_CURRENT_SESSION,
            WTSSessionInfoEx,
            &mut info,
            &mut size,
        )
    };
    if found.is_err() {
        return Vec::new();
    }
    let events = read(info.0.cast(), size);
    unsafe { WTSFreeMemory(info.0.cast()) };
    events
}

struct Registration {
    window: HWND,
    display: Option<HPOWERNOTIFY>,
}

impl Registration {
    fn new(window: HWND) -> Result<Self> {
        unsafe { WTSRegisterSessionNotification(window, NOTIFY_FOR_THIS_SESSION)? };
        let display = unsafe {
            RegisterPowerSettingNotification(
                HANDLE(window.0),
                &GUID_SESSION_DISPLAY_STATUS,
                DEVICE_NOTIFY_WINDOW_HANDLE,
            )
        };
        Ok(Self {
            window,
            display: display.ok(),
        })
    }
}

impl Drop for Registration {
    fn drop(&mut self) {
        if let Some(display) = self.display {
            _ = unsafe { UnregisterPowerSettingNotification(display) };
        }
        _ = unsafe { WTSUnRegisterSessionNotification(self.window) };
    }
}

fn create() -> Result<HWND> {
    let class = WNDCLASSW {
        lpfnWndProc: Some(receive),
        lpszClassName: CLASS,
        ..Default::default()
    };
    unsafe {
        RegisterClassW(&class);
        CreateWindowExW(
            WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
            CLASS,
            PCWSTR::null(),
            WINDOW_STYLE::default(),
            0,
            0,
            0,
            0,
            None,
            None,
            None,
            None,
        )
    }
}

fn deliver_waiting(window: HWND) {
    let mut message = MSG::default();
    let code = WM_WTSSESSION_CHANGE;
    while unsafe { PeekMessageW(&mut message, Some(window), code, code, PM_REMOVE) }.as_bool() {
        unsafe { DispatchMessageW(&message) };
    }
}

fn listen<T>(window: HWND, register: impl Fn(HWND) -> Result<T>, current: impl Fn() -> Vec<Event>) {
    let mut registration = None;
    let mut delay = FIRST_RETRY;
    let mut message = MSG {
        hwnd: window,
        message: WM_TIMER,
        wParam: WPARAM(RETRY),
        ..Default::default()
    };
    while (message.hwnd, message.message) != (window, STOP) {
        let is_retry =
            (message.hwnd, message.message, message.wParam) == (window, WM_TIMER, WPARAM(RETRY));
        if is_retry && registration.is_none() {
            registration = register(window).ok();
            if registration.is_some() {
                _ = unsafe { KillTimer(Some(window), RETRY) };
                deliver_waiting(window);
                current().into_iter().for_each(report);
            } else {
                if delay == FIRST_RETRY {
                    report(Event::Lost);
                }
                unsafe { SetTimer(Some(window), RETRY, delay, None) };
                delay = (delay * 2).min(MAX_RETRY);
            }
        } else {
            unsafe { DispatchMessageW(&message) };
        }
        if unsafe { GetMessageW(&mut message, None, 0, 0) }.0 <= 0 {
            return report(Event::Lost);
        }
    }
}

pub struct SessionWatch {
    window: usize,
    thread: Option<JoinHandle<()>>,
}

impl SessionWatch {
    pub fn start(report: impl Fn(Event) + Send + 'static) -> Option<Self> {
        Self::open(report, Registration::new, current)
    }

    fn open<T>(
        report: impl Fn(Event) + Send + 'static,
        register: impl Fn(HWND) -> Result<T> + Send + 'static,
        current: impl Fn() -> Vec<Event> + Send + 'static,
    ) -> Option<Self> {
        let (ready, started) = mpsc::channel();
        let watch = move || {
            let Ok(window) = create() else { return };
            REPORT.with(|held| _ = held.set(Box::new(report)));
            _ = ready.send(window.0 as usize);
            listen(window, register, current);
            _ = unsafe { DestroyWindow(window) };
        };
        let thread = thread::Builder::new()
            .name("loom-session".into())
            .spawn(watch)
            .ok()?;
        Some(Self {
            window: started.recv().ok()?,
            thread: Some(thread),
        })
    }

    #[cfg(test)]
    fn window(&self) -> HWND {
        HWND(self.window as _)
    }
}

impl Drop for SessionWatch {
    fn drop(&mut self) {
        let window = HWND(self.window as _);
        _ = unsafe { PostMessageW(Some(window), STOP, WPARAM(0), LPARAM(0)) };
        if let Some(thread) = self.thread.take()
            && thread.thread().id() != thread::current().id()
        {
            _ = thread.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        sync::{
            Arc,
            atomic::{AtomicU32, Ordering::SeqCst},
            mpsc::Receiver,
        },
        time::{Duration, Instant},
    };
    use windows::Win32::{
        Foundation::WIN32_ERROR,
        System::{
            RemoteDesktop::{WTSConnected, WTSINFOEX_LEVEL_W, WTSINFOEX_LEVEL1_W},
            SystemServices::GUID_CONSOLE_DISPLAY_STATE,
        },
        UI::WindowsAndMessaging::{
            GetWindowThreadProcessId, IsWindow, MSGFLTINFO_ALREADYALLOWED_FORWND, MSGFLTINFO_NONE,
            PBT_APMSUSPEND, PostThreadMessageW, SendMessageW,
            WM_QUIT, WTS_REMOTE_CONNECT, WTS_REMOTE_DISCONNECT, WTS_SESSION_LOGON,
        },
    };
    use windows::core::GUID;

    const PATIENCE: Duration = Duration::from_secs(5);
    const RPC_S_INVALID_BINDING: WIN32_ERROR = WIN32_ERROR(1702);

    #[test]
    fn only_the_registered_broadcast_is_allowed_by_the_window_filter() {
        let window = create().unwrap();
        let message = 0xC000;
        let unrelated = 0xC001;
        assert!(register_broadcast(window, message, || {}));
        assert_eq!(
            allow_message(window, message).unwrap(),
            MSGFLTINFO_ALREADYALLOWED_FORWND
        );
        assert_eq!(allow_message(window, unrelated).unwrap(), MSGFLTINFO_NONE);
    }

    fn started<T>(
        register: impl Fn(HWND) -> Result<T> + Send + 'static,
        current: &'static [Event],
    ) -> (SessionWatch, Receiver<Event>) {
        let (send, events) = mpsc::channel();
        let report = move |event| _ = send.send(event);
        let watch = SessionWatch::open(report, register, || current.to_vec()).unwrap();
        (watch, events)
    }

    fn silent() -> (SessionWatch, Receiver<Event>) {
        started(|_| Ok(()), &[])
    }

    fn send(watch: &SessionWatch, message: u32, wparam: u32, lparam: isize) -> isize {
        let (wparam, lparam) = (WPARAM(wparam as usize), LPARAM(lparam));
        unsafe { SendMessageW(watch.window(), message, Some(wparam), Some(lparam)) }.0
    }

    fn send_setting(watch: &SessionWatch, kind: GUID, length: u32, state: u32) {
        #[repr(C)]
        struct Setting(GUID, u32, u32);
        let setting = Setting(kind, length, state);
        let answer = send(
            watch,
            WM_POWERBROADCAST,
            PBT_POWERSETTINGCHANGE,
            &raw const setting as isize,
        );
        assert_eq!(answer, 1);
    }

    fn seen(events: &Receiver<Event>) -> Vec<Event> {
        events.try_iter().collect()
    }

    #[test]
    fn locking_and_remote_desktop_are_reported_in_order() {
        let (watch, events) = silent();
        let sent = [
            WTS_SESSION_LOCK,
            WTS_SESSION_LOCK,
            WTS_REMOTE_DISCONNECT,
            WTS_REMOTE_CONNECT,
            WTS_SESSION_UNLOCK,
            WTS_SESSION_LOGON,
        ];
        for code in sent {
            send(&watch, WM_WTSSESSION_CHANGE, code, 0);
        }
        assert_eq!(seen(&events), sent.map(Event::Session));
    }

    #[test]
    fn only_the_state_of_the_display_is_read_from_a_power_message() {
        let (watch, events) = silent();
        for state in [0, 2, 1] {
            send_setting(&watch, GUID_SESSION_DISPLAY_STATUS, 4, state);
        }
        assert_eq!(seen(&events), [0, 2, 1].map(Event::Display));
        send_setting(&watch, GUID_CONSOLE_DISPLAY_STATE, 4, 0);
        send_setting(&watch, GUID_SESSION_DISPLAY_STATUS, 1, 0);
        send(&watch, WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE, 0);
        send(&watch, WM_POWERBROADCAST, PBT_APMSUSPEND, 0);
        assert_eq!(seen(&events), []);
    }

    #[test]
    fn the_state_of_a_session_becomes_the_messages_that_led_to_it() {
        for (connection, flags, codes) in [
            (WTSActive, WTS_SESSIONSTATE_LOCK, [1, 7]),
            (WTSActive, WTS_SESSIONSTATE_UNLOCK, [1, 8]),
            (WTSDisconnected, WTS_SESSIONSTATE_LOCK, [2, 7]),
        ] {
            assert_eq!(state(connection, flags), codes.map(Event::Session));
        }
        assert_eq!(state(WTSConnected, u32::MAX), []);
    }

    #[test]
    fn an_answer_of_another_shape_is_not_read() {
        let answer = |level| WTSINFOEXW {
            Level: level,
            Data: WTSINFOEX_LEVEL_W {
                WTSInfoExLevel1: WTSINFOEX_LEVEL1_W {
                    SessionFlags: WTS_SESSIONSTATE_LOCK as i32,
                    ..Default::default()
                },
            },
        };
        let size = size_of::<WTSINFOEXW>() as u32;
        assert_eq!(read(&answer(1), size), [1, 7].map(Event::Session));
        assert_eq!(read(&answer(2), size), []);
        assert_eq!(read(&answer(1), size - 1), []);
        assert_eq!(read(std::ptr::null(), size), []);
    }

    #[test]
    fn the_state_comes_after_the_messages_that_are_older() {
        let post = |window, message, wparam: u32| unsafe {
            PostMessageW(Some(window), message, WPARAM(wparam as usize), LPARAM(0))
        };
        let register = move |window| {
            post(window, WM_WTSSESSION_CHANGE, WTS_SESSION_UNLOCK)?;
            post(window, WM_WTSSESSION_CHANGE, WTS_REMOTE_CONNECT)
        };
        let (_watch, events) = started(register, &[Event::Session(WTS_SESSION_LOCK)]);
        for code in [WTS_SESSION_UNLOCK, WTS_REMOTE_CONNECT, WTS_SESSION_LOCK] {
            assert_eq!(events.recv_timeout(PATIENCE), Ok(Event::Session(code)));
        }
    }

    #[test]
    fn a_failed_registration_is_reported_once_and_tried_again() {
        let tries = Arc::new(AtomicU32::new(0));
        let count = tries.clone();
        let register = move |_| match count.fetch_add(1, SeqCst) {
            0 | 1 => Err(RPC_S_INVALID_BINDING.to_hresult().into()),
            _ => Ok(()),
        };
        let start = Instant::now();
        let (watch, events) = started(register, &[Event::Session(WTS_SESSION_LOCK)]);
        assert_eq!(events.recv_timeout(PATIENCE), Ok(Event::Lost));
        for timer in 2..6 {
            unsafe {
                PostMessageW(Some(watch.window()), WM_TIMER, WPARAM(timer), LPARAM(0)).unwrap();
            }
        }
        let locked = Event::Session(WTS_SESSION_LOCK);
        assert_eq!(events.recv_timeout(PATIENCE), Ok(locked));
        assert!(start.elapsed() > Duration::from_millis(700));
        assert!(events.recv_timeout(Duration::from_millis(1500)).is_err());
        assert_eq!(tries.load(SeqCst), 3);
    }

    #[test]
    fn a_thread_that_ends_on_its_own_reports_the_loss() {
        let (watch, events) = silent();
        unsafe {
            let thread = GetWindowThreadProcessId(watch.window(), None);
            PostThreadMessageW(thread, WM_QUIT, WPARAM(0), LPARAM(0)).unwrap();
        }
        assert_eq!(events.recv_timeout(PATIENCE), Ok(Event::Lost));
        assert!(events.recv_timeout(PATIENCE).is_err());
        assert!(!unsafe { IsWindow(Some(watch.window())) }.as_bool());
    }

    #[test]
    fn windows_accepts_the_registration_and_a_stopped_watch_is_gone() {
        for _ in 0..20 {
            let (watch, events) = started(Registration::new, &[]);
            let window = watch.window();
            send(&watch, WM_CLOSE, 0, 0);
            assert!(unsafe { IsWindow(Some(window)) }.as_bool());
            drop(watch);
            assert!(!unsafe { IsWindow(Some(window)) }.as_bool());
            assert!(
                events
                    .iter()
                    .all(|event| matches!(event, Event::Display(_)))
            );
        }
    }
}

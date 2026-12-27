//! One media button that does the obvious thing.
//!
//! Tap:  something playing -> pause it.
//!       Double tap: next track (the first tap's pause is undone). Triple:
//!       previous track.
//!       nothing playing   -> resume whatever played last, if that was recent,
//!                            otherwise Spotify.
//! Hold: the players picker, as soon as the hold registers. It presses
//!       Ctrl+Alt+Shift+F9, which Flow Launcher maps to the query `m players `
//!       (windows/flow/settings.json).
//!
//! Works on Windows' media sessions (the same ones the volume flyout shows), so
//! it never depends on which window has focus. Log: %LOCALAPPDATA%\mico\mediakey.log
//!
//! While Zebar (the status bar) runs, it also keeps the Windows taskbar hidden
//! on every monitor; if Zebar is gone, the taskbar comes back.
//! And it lifts the bar back above a fullscreen game (Skyrim) once something
//! that isn't fullscreen comes to the front.
//!
//! One-shot commands, used by the Flow plugin (windows/flow-m):
//!   mediakey players                         sessions as JSON
//!   mediakey players --watch                 a JSON line on every change
//!                                            (the status bar; one launch, so
//!                                            no busy cursor every second)
//!   mediakey picker                          open the players picker
//!   mediakey skip [previous]                 next / previous track on the
//!                                            playing session
//!   mediakey stash | unstash                 minimize the focused window /
//!                                            restore the last one stashed
//!   mediakey float                           toggle floating, remembering the
//!                                            floating size across a tile
//!   mediakey firefox-default                 plain Firefox launches open the
//!                                            main profile again (see firefox)
//!   mediakey activate <hwnd>                 focus a window, restoring it if
//!                                            minimized (the bar's window list)
//!   mediakey control <action> [app] [title]  toggle | next | previous on one
//!                                            session (tap = same as the
//!                                            button, discord-mute = the mute
//!                                            keybind); select = play it and
//!                                            pause the rest; music = the
//!                                            same for Spotify

#![windows_subsystem = "windows"]

use std::collections::HashMap;
use std::fs::{File, OpenOptions};
use std::io::Write;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use windows::Media::Control::{
    GlobalSystemMediaTransportControlsSession as Session,
    GlobalSystemMediaTransportControlsSessionManager as Manager,
    GlobalSystemMediaTransportControlsSessionPlaybackStatus as Status,
};
use windows::Win32::Foundation::{ERROR_ALREADY_EXISTS, GetLastError};
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, HOT_KEY_MODIFIERS, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBD_EVENT_FLAGS,
    KEYBDINPUT, KEYEVENTF_KEYUP, MOD_ALT, MOD_CONTROL, MOD_SHIFT, MOD_WIN, SendInput, VIRTUAL_KEY,
    VK_CONTROL, VK_F9, VK_F11, VK_F12, VK_F24, VK_MENU, VK_SHIFT,
};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::{
    GetMessageW, MSG, PM_REMOVE, PeekMessageW, SW_SHOWMINNOACTIVE, WM_HOTKEY,
};
use windows::core::{Result, w};

/// How long after something stops playing a tap still resumes it instead of Spotify.
const RESUME_WINDOW: Duration = Duration::from_secs(10 * 60);
/// Holding the button at least this long means "music".
const HOLD: Duration = Duration::from_millis(400);
const POLL: Duration = Duration::from_millis(500);
/// A tap this soon after the previous one's release makes a double/triple tap.
const MULTI_TAP: Duration = Duration::from_millis(350);
const DEFAULT_HOTKEY: &str = "ctrl+alt+shift+f12";
/// Discord's toggle-mute keybind is Ctrl+Alt+Shift+F24: a key no keyboard
/// has, so a game that gets it does nothing with it.
const DISCORD_MUTE: VIRTUAL_KEY = VK_F24;

type LastPlaying = Arc<Mutex<HashMap<String, Instant>>>;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("players") => {
            if args.get(1).map(String::as_str) == Some("--watch") {
                watch_players();
            } else {
                println!("{}", players_json());
            }
            return;
        }
        // Caps+ä / Caps+ö (whkdrc): next / previous on whatever is playing.
        Some("skip") => {
            if let Err(e) = skip(args.get(1).map(String::as_str) == Some("previous")) {
                log(&format!("skip failed: {e}"));
            }
            return;
        }
        // Caps+n / Caps+Shift+n (whkdrc): minimize a window and bring it back.
        Some("stash") => {
            stash::push();
            return;
        }
        Some("unstash") => {
            stash::pop();
            return;
        }
        // Caps+w: komorebic toggle-float, but a window floated again gets the
        // size and place it had before it was tiled. A window komorebi doesn't
        // manage at all (an ignored one, or one it missed, like the
        // Archipelago clients' SDL windows) is handed to it to tile instead.
        Some("float") => {
            if stash::foreground_managed() {
                stash::toggle_float();
            } else {
                stash::komorebic(&["manage"]);
            }
            return;
        }
        // `managed <komorebic args>` (whkdrc): run komorebic only when the
        // focused window is one komorebi manages. With a game (ignored by
        // komorebi) focused, komorebi still points at the last tiled window,
        // and Caps+q would close that one instead.
        Some("managed") => {
            if stash::foreground_managed() {
                let rest: Vec<&str> = args[1..].iter().map(String::as_str).collect();
                stash::komorebic(&rest);
            }
            return;
        }
        Some("firefox-default") => {
            firefox::pin_default_profile();
            return;
        }
        Some("activate") => {
            if let Some(h) = args.get(1).and_then(|v| v.parse().ok()) {
                stash::activate(h);
            }
            return;
        }
        // The status bar's "all players" click: same as holding the button.
        Some("picker") => {
            open_picker();
            return;
        }
        Some("control") => {
            let get = |i: usize| args.get(i).map(String::as_str).unwrap_or("");
            if let Err(e) = control(get(1), get(2), get(3)) {
                log(&format!("control {} failed: {e}", get(1)));
            }
            return;
        }
        _ => {}
    }

    // `mediakey list` prints the media sessions Windows sees, for debugging.
    if std::env::args().nth(1).as_deref() == Some("list") {
        match list_sessions() {
            Ok(sessions) => {
                for (id, s) in &sessions {
                    println!("{id}\t{:?}", status(s).0);
                }
            }
            Err(e) => println!("error: {e}"),
        }
        return;
    }

    // One instance per login session; a second start just exits.
    unsafe {
        let _ = CreateMutexW(None, true, w!("Local\\mico-mediakey"));
        if GetLastError() == ERROR_ALREADY_EXISTS {
            return;
        }
    }

    let spec = std::env::args()
        .nth(1)
        .unwrap_or_else(|| DEFAULT_HOTKEY.to_string());
    let Some((mods, vk)) = parse_hotkey(&spec) else {
        log(&format!(
            "bad hotkey spec {spec:?}, expected e.g. {DEFAULT_HOTKEY}"
        ));
        return;
    };

    // A keyboard hook, not RegisterHotKey: games that read the keyboard
    // through DirectInput (Skyrim) keep registered hotkeys from firing, and
    // get the keys themselves. The hook sees the press first and keeps it
    // from the focused window.
    if let Err(e) = hook::start(mods, vk, VK_F11.0 as u32) {
        log(&format!("keyboard hook for {spec} failed: {e}"));
        return;
    }
    log(&format!("listening on {spec}"));

    let last: LastPlaying = Arc::default();
    {
        let last = last.clone();
        thread::spawn(move || watch(last));
    }

    // Multi-tap: the first tap acts at once; a second one soon after turns
    // it into "next", a third into "previous" (see multi_tap).
    let mut last_tap: Option<Instant> = None;
    let mut taps = 0u32;
    let mut msg = MSG::default();
    while unsafe { GetMessageW(&mut msg, None, 0, 0) }.as_bool() {
        if msg.message != WM_HOTKEY {
            continue;
        }
        if is_held() {
            log("hold: opening the players picker");
            open_picker();
            taps = 0;
        } else {
            let quick = last_tap.is_some_and(|t| t.elapsed() < MULTI_TAP);
            taps = if quick { taps + 1 } else { 1 };
            let result = if taps == 1 {
                tap(&last)
            } else {
                // Second tap: wait out the window first, so a third tap goes
                // straight to "previous" without a moment of the next song.
                settle();
                taps = if third_tap() { 3 } else { 2 };
                multi_tap(taps, &last)
            };
            if let Err(e) = result {
                log(&format!("tap x{taps} failed: {e}"));
            }
            if taps >= 3 {
                taps = 0;
            }
        }
        settle();
        // Measured from the release, so a slow press still counts.
        last_tap = Some(Instant::now());
    }
}

/// After a second tap: does a third arrive within the multi-tap window?
fn third_tap() -> bool {
    let deadline = Instant::now() + MULTI_TAP;
    let mut msg = MSG::default();
    while Instant::now() < deadline {
        if unsafe { PeekMessageW(&mut msg, None, WM_HOTKEY, WM_HOTKEY, PM_REMOVE) }.as_bool() {
            return true;
        }
        // A press whose hotkey message hasn't been queued yet.
        if hook::held() {
            return true;
        }
        thread::sleep(Duration::from_millis(10));
    }
    false
}

/// Second tap: undo the first tap's pause and skip to the next track. Third:
/// the previous track (pressed twice when more than a few seconds in, since
/// players treat the first "previous" as "restart this song").
/// The session is the one that played most recently, i.e. the one the first
/// tap just paused or started.
fn multi_tap(taps: u32, last: &LastPlaying) -> Result<()> {
    let sessions = list_sessions()?;
    let recent = {
        let last = last.lock().unwrap();
        sessions
            .iter()
            .filter_map(|(id, s)| last.get(id).map(|t| (*t, id, s)))
            .max_by_key(|(t, _, _)| *t)
            .map(|(_, id, s)| (id.clone(), s.clone()))
    };
    let Some((id, s)) = recent.or_else(|| sessions.first().cloned()) else {
        return Ok(());
    };
    match taps {
        2 => {
            log(&format!("double tap: next on {id}"));
            s.TrySkipNextAsync()?.join()?;
        }
        3 => {
            let into = s
                .GetTimelineProperties()
                .and_then(|t| t.Position())
                .map(|p| p.duration as f64 / 1e7)
                .unwrap_or(0.0);
            log(&format!("triple tap: previous on {id} ({into:.0}s in)"));
            s.TrySkipPreviousAsync()?.join()?;
            if into > 3.0 {
                thread::sleep(Duration::from_millis(150));
                s.TrySkipPreviousAsync()?.join()?;
            }
        }
        _ => return Ok(()),
    }
    // Keep playing whatever the first tap did.
    s.TryPlayAsync()?.join()?;
    Ok(())
}

/// One physical press = one action. While the button is held the mouse keeps
/// repeating the key, and after the picker's injected F9 a repeat no longer
/// counts as one, so it would arrive as a fresh press. Wait for the release,
/// then drop whatever queued up meanwhile.
fn settle() {
    while hook::held() {
        thread::sleep(Duration::from_millis(15));
    }
    let mut msg = MSG::default();
    while unsafe { PeekMessageW(&mut msg, None, WM_HOTKEY, WM_HOTKEY, PM_REMOVE) }.as_bool() {}
}

/// Record when each session was last seen playing; every 2 s, sync the
/// taskbar's visibility with Zebar.
fn watch(last: LastPlaying) {
    let mut tick = 0u32;
    loop {
        if tick.is_multiple_of(4) {
            taskbar::sync();
        }
        tick = tick.wrapping_add(1);
        if let Ok(sessions) = list_sessions() {
            let now = Instant::now();
            let mut last = last.lock().unwrap();
            for (id, s) in &sessions {
                if status(s) == Status::Playing {
                    last.insert(id.clone(), now);
                }
            }
        }
        thread::sleep(POLL);
    }
}

fn tap(last: &LastPlaying) -> Result<()> {
    let sessions = list_sessions()?;
    describe("tap", &sessions, last);

    let playing: Vec<_> = sessions
        .iter()
        .filter(|(_, s)| status(s) == Status::Playing)
        .collect();
    if !playing.is_empty() {
        let mut last = last.lock().unwrap();
        for (id, s) in playing {
            log(&format!("  pause {id}"));
            s.TryPauseAsync()?.join()?;
            last.insert(id.clone(), Instant::now());
        }
        return Ok(());
    }

    let recent = {
        let last = last.lock().unwrap();
        sessions
            .iter()
            .filter_map(|(id, s)| last.get(id).map(|t| (*t, id, s)))
            .filter(|(t, _, _)| t.elapsed() < RESUME_WINDOW)
            .max_by_key(|(t, _, _)| *t)
            .map(|(_, id, s)| (id.clone(), s.clone()))
    };
    if let Some((id, s)) = recent {
        log(&format!("  resume {id}"));
        s.TryPlayAsync()?.join()?;
        return Ok(());
    }

    play_spotify(&sessions)
}

fn music(last: &LastPlaying) -> Result<()> {
    let sessions = list_sessions()?;
    describe("hold", &sessions, last);

    if let Some((id, s)) = sessions.iter().find(|(id, _)| is_spotify(id))
        && status(s) == Status::Playing
    {
        log(&format!("  pause {id}"));
        s.TryPauseAsync()?.join()?;
        return Ok(());
    }

    for (id, s) in &sessions {
        if !is_spotify(id) && status(s) == Status::Playing {
            log(&format!("  pause {id}"));
            s.TryPauseAsync()?.join()?;
        }
    }
    play_spotify(&sessions)
}

fn play_spotify(sessions: &[(String, Session)]) -> Result<()> {
    if let Some((id, s)) = sessions.iter().find(|(id, _)| is_spotify(id)) {
        log(&format!("  play {id}"));
        s.TryPlayAsync()?.join()?;
        return Ok(());
    }

    // Not running. The URI works for both the installer and Store builds.
    log("  launch spotify");
    unsafe {
        ShellExecuteW(
            None,
            w!("open"),
            w!("spotify:"),
            None,
            None,
            SW_SHOWMINNOACTIVE,
        );
    }
    // Its media session only appears once the app is up; wait for it off-thread.
    thread::spawn(|| {
        let deadline = Instant::now() + Duration::from_secs(20);
        while Instant::now() < deadline {
            thread::sleep(Duration::from_millis(500));
            let Ok(sessions) = list_sessions() else {
                continue;
            };
            if let Some((id, s)) = sessions.iter().find(|(id, _)| is_spotify(id)) {
                log(&format!("  play {id} (after launch)"));
                if let Err(e) = s.TryPlayAsync().and_then(|op| op.join()) {
                    log(&format!("  play after launch failed: {e}"));
                }
                return;
            }
        }
        log("  spotify never showed a media session");
    });
    Ok(())
}

/// Press Ctrl+Alt+Shift+F9: Flow's custom query hotkey for `m players `.
/// The mouse is still holding Ctrl+Alt+Shift (its button sends
/// Ctrl+Alt+Shift+F12), so only the modifiers that are up get pressed, and
/// only those are released again.
fn open_picker() {
    let key = |vk: VIRTUAL_KEY, up: bool| INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: vk,
                dwFlags: if up {
                    KEYEVENTF_KEYUP
                } else {
                    KEYBD_EVENT_FLAGS(0)
                },
                ..Default::default()
            },
        },
    };
    let missing: Vec<VIRTUAL_KEY> = [VK_CONTROL, VK_MENU, VK_SHIFT]
        .into_iter()
        .filter(|m| unsafe { GetAsyncKeyState(m.0 as i32) } as u16 & 0x8000 == 0)
        .collect();
    let mut inputs: Vec<INPUT> = missing.iter().map(|&m| key(m, false)).collect();
    inputs.push(key(VK_F9, false));
    inputs.push(key(VK_F9, true));
    inputs.extend(missing.iter().rev().map(|&m| key(m, true)));
    unsafe { SendInput(&inputs, size_of::<INPUT>() as i32) };
}

/// Ctrl+Alt+Shift+<key> down and up; modifiers already held are left alone.
fn press_combo(trigger: VIRTUAL_KEY) {
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        KEYEVENTF_SCANCODE, MAPVK_VK_TO_VSC, MapVirtualKeyW,
    };
    // As scan codes, like a physical keyboard: some apps' global keybinds
    // (Discord's) ignore injected virtual-key presses.
    let key = |vk: VIRTUAL_KEY, up: bool| INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: VIRTUAL_KEY(0),
                wScan: unsafe { MapVirtualKeyW(vk.0 as u32, MAPVK_VK_TO_VSC) } as u16,
                dwFlags: if up {
                    KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP
                } else {
                    KEYEVENTF_SCANCODE
                },
                ..Default::default()
            },
        },
    };
    let missing: Vec<VIRTUAL_KEY> = [VK_CONTROL, VK_MENU, VK_SHIFT]
        .into_iter()
        .filter(|m| unsafe { GetAsyncKeyState(m.0 as i32) } as u16 & 0x8000 == 0)
        .collect();
    let mut down: Vec<INPUT> = missing.iter().map(|&m| key(m, false)).collect();
    down.push(key(trigger, false));
    let mut up = vec![key(trigger, true)];
    up.extend(missing.iter().rev().map(|&m| key(m, true)));
    unsafe {
        SendInput(&down, size_of::<INPUT>() as i32);
        // A real press lasts a moment; some keybind listeners need that.
        thread::sleep(Duration::from_millis(40));
        SendInput(&up, size_of::<INPUT>() as i32);
    }
}

/// Friendly name for a session's app id.
fn app_name(id: &str) -> String {
    match id {
        "308046B0AF4A39CB" => "Firefox".into(),
        "Chrome" => "Chrome".into(),
        "MSEdge" => "Edge".into(),
        _ if is_spotify(id) => "Spotify".into(),
        _ => id
            .rsplit(['\\', '!'])
            .next()
            .unwrap_or(id)
            .trim_end_matches(".exe")
            .to_string(),
    }
}

/// Prints players_json() whenever it changes, checking 4 times a second. An
/// empty line every 10 s otherwise: the write fails once the reader (Zebar)
/// is gone, which ends this process.
fn watch_players() {
    let mut out = std::io::stdout().lock();
    let mut last = String::new();
    let mut quiet = Instant::now();
    loop {
        let now = players_json();
        let line = if now != last {
            last = now.clone();
            now
        } else if quiet.elapsed() >= Duration::from_secs(10) {
            String::new()
        } else {
            thread::sleep(Duration::from_millis(250));
            continue;
        };
        if writeln!(out, "{line}").and_then(|_| out.flush()).is_err() {
            return;
        }
        quiet = Instant::now();
        thread::sleep(Duration::from_millis(250));
    }
}

fn players_json() -> String {
    let Ok(sessions) = list_sessions() else {
        return "[]".into();
    };
    let items: Vec<String> = sessions
        .iter()
        .map(|(id, s)| {
            let (title, artist) = s
                .TryGetMediaPropertiesAsync()
                .and_then(|op| op.join())
                .map(|p| {
                    (
                        p.Title().map(|t| t.to_string_lossy()).unwrap_or_default(),
                        p.Artist().map(|a| a.to_string_lossy()).unwrap_or_default(),
                    )
                })
                .unwrap_or_default();
            let state = match status(s) {
                Status::Playing => "playing",
                Status::Paused => "paused",
                Status::Stopped => "stopped",
                _ => "idle",
            };
            let site = site::of(&title, &artist).unwrap_or_default();
            format!(
                "{{\"id\":{},\"app\":{},\"title\":{},\"artist\":{},\"site\":{},\"state\":\"{state}\"}}",
                json_str(id),
                json_str(&app_name(id)),
                json_str(&title),
                json_str(&artist),
                json_str(&site)
            )
        })
        .collect();
    format!("[{}]", items.join(","))
}

fn json_str(s: &str) -> String {
    let mut out = String::from('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// One action on one session, found by app id and (when several share it,
/// like browser tabs) by title.
/// Next or previous on the playing session; with nothing playing, on the
/// first one that can skip (usually the paused player you'd resume).
fn skip(previous: bool) -> Result<()> {
    let sessions = list_sessions()?;
    let target = sessions
        .iter()
        .find(|(_, s)| status(s) == Status::Playing)
        .or_else(|| sessions.first());
    let Some((id, s)) = target else {
        return Ok(());
    };
    log(&format!(
        "skip {} {id}",
        if previous { "previous" } else { "next" }
    ));
    if previous {
        s.TrySkipPreviousAsync()?.join()?;
    } else {
        s.TrySkipNextAsync()?.join()?;
    }
    Ok(())
}

/// The picker's Enter: play this session and pause every other one that's
/// playing. Taps then follow the usual rule, which now finds this one.
fn switch_to(id: &str, title: &str) -> Result<()> {
    let sessions = list_sessions()?;
    let title_of = |s: &Session| {
        s.TryGetMediaPropertiesAsync()
            .and_then(|op| op.join())
            .and_then(|p| p.Title())
            .map(|t| t.to_string_lossy())
            .unwrap_or_default()
    };
    let target = sessions
        .iter()
        .position(|(sid, s)| sid == id && title_of(s) == title)
        .or_else(|| sessions.iter().position(|(sid, _)| sid == id));
    let Some(t) = target else {
        log(&format!("switch: no session {id}"));
        return Ok(());
    };
    log(&format!("switch to {id}"));
    for (i, (sid, s)) in sessions.iter().enumerate() {
        if i != t && status(s) == Status::Playing {
            log(&format!("  pause {sid}"));
            s.TryPauseAsync()?.join()?;
        }
    }
    sessions[t].1.TryPlayAsync()?.join()?;
    Ok(())
}

fn control(action: &str, id: &str, title: &str) -> Result<()> {
    if action == "music" {
        return music(&Arc::default());
    }
    if action == "select" {
        return switch_to(id, title);
    }
    if action == "tap" {
        // Press the button's own key, so the running mediakey treats it as a
        // tap (its "what played last" memory, and double/triple taps).
        press_combo(VK_F12);
        return Ok(());
    }
    if action == "discord-mute" {
        // Discord's toggle-mute keybind (see hook: the mouse's other side
        // button becomes the same press).
        press_combo(DISCORD_MUTE);
        return Ok(());
    }
    let sessions = list_sessions()?;
    let title_of = |s: &Session| {
        s.TryGetMediaPropertiesAsync()
            .and_then(|op| op.join())
            .and_then(|p| p.Title())
            .map(|t| t.to_string_lossy())
            .unwrap_or_default()
    };
    // No id (`mediakey control next` by hand): the playing session, else the
    // first one Windows lists.
    let target = if id.is_empty() {
        sessions
            .iter()
            .find(|(_, s)| status(s) == Status::Playing)
            .or_else(|| sessions.first())
    } else {
        sessions
            .iter()
            .find(|(sid, s)| sid == id && title_of(s) == title)
            .or_else(|| sessions.iter().find(|(sid, _)| sid == id))
    };
    let Some((id, s)) = target else {
        log(&format!("control {action}: no session {id}"));
        return Ok(());
    };
    log(&format!("control {action} {id}"));
    match action {
        "next" => s.TrySkipNextAsync()?.join()?,
        "previous" => s.TrySkipPreviousAsync()?.join()?,
        _ => s.TryTogglePlayPauseAsync()?.join()?,
    };
    Ok(())
}

/// One manager per thread, kept for the process's life. Requesting a new one
/// on every poll made the Now Playing service (NPSMSvc's svchost) leak
/// handles and memory and burn CPU, which showed up as system-wide stutter.
fn manager() -> Result<Manager> {
    thread_local! {
        static MANAGER: std::cell::RefCell<Option<Manager>> = const { std::cell::RefCell::new(None) };
    }
    MANAGER.with(|m| {
        if let Some(m) = m.borrow().as_ref() {
            return Ok(m.clone());
        }
        let new = Manager::RequestAsync()?.join()?;
        *m.borrow_mut() = Some(new.clone());
        Ok(new)
    })
}

fn list_sessions() -> Result<Vec<(String, Session)>> {
    let manager = manager()?;
    let mut out = Vec::new();
    for s in manager.GetSessions()? {
        let id = s.SourceAppUserModelId()?.to_string_lossy();
        out.push((id, s));
    }
    Ok(out)
}

fn status(s: &Session) -> Status {
    s.GetPlaybackInfo()
        .and_then(|i| i.PlaybackStatus())
        .unwrap_or(Status::Closed)
}

fn is_spotify(id: &str) -> bool {
    id.to_ascii_lowercase().contains("spotify")
}

/// Poll the physical key for HOLD; released before then is a tap.
fn is_held() -> bool {
    let start = Instant::now();
    while start.elapsed() < HOLD {
        if !hook::held() {
            return false;
        }
        thread::sleep(Duration::from_millis(15));
    }
    true
}

fn parse_hotkey(spec: &str) -> Option<(HOT_KEY_MODIFIERS, u32)> {
    let mut mods = HOT_KEY_MODIFIERS(0);
    let mut vk = None;
    for part in spec.to_ascii_lowercase().split('+').map(str::trim) {
        match part {
            "ctrl" | "control" => mods |= MOD_CONTROL,
            "alt" => mods |= MOD_ALT,
            "shift" => mods |= MOD_SHIFT,
            "win" => mods |= MOD_WIN,
            _ => {
                vk = Some(match part.as_bytes() {
                    [c @ (b'a'..=b'z' | b'0'..=b'9')] => c.to_ascii_uppercase() as u32,
                    [b'f', ..] => {
                        let n: u32 = part[1..].parse().ok()?;
                        if !(1..=24).contains(&n) {
                            return None;
                        }
                        0x70 + n - 1 // VK_F1..VK_F24
                    }
                    _ => return None,
                })
            }
        }
    }
    vk.map(|vk| (mods, vk))
}

fn describe(what: &str, sessions: &[(String, Session)], last: &LastPlaying) {
    let last = last.lock().unwrap();
    let list: Vec<String> = sessions
        .iter()
        .map(|(id, s)| {
            let ago = last
                .get(id)
                .map(|t| format!("{}s ago", t.elapsed().as_secs()))
                .unwrap_or_else(|| "never".into());
            format!("{id}={:?} (played {ago})", status(s).0)
        })
        .collect();
    log(&format!("{what}: [{}]", list.join(", ")));
}

fn log(line: &str) {
    static FILE: Mutex<Option<File>> = Mutex::new(None);
    let mut file = FILE.lock().unwrap();
    if file.is_none() {
        let Ok(dir) = std::env::var("LOCALAPPDATA") else {
            return;
        };
        let dir = std::path::Path::new(&dir).join("mico");
        let _ = std::fs::create_dir_all(&dir);
        // Truncated on start so it never grows without bound.
        *file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(dir.join("mediakey.log"))
            .ok();
    }
    if let Some(f) = file.as_mut() {
        let secs = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        let _ = writeln!(f, "{secs} {line}");
    }
}

mod taskbar {
    //! Hide the Windows taskbars while Zebar runs. Re-applied every few
    //! seconds because Explorer recreates them (restart, display changes).

    use std::sync::atomic::{AtomicBool, Ordering};

    use windows::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW,
        TH32CS_SNAPPROCESS,
    };
    use windows::Win32::UI::WindowsAndMessaging::{FindWindowExW, SW_HIDE, SW_SHOW, ShowWindow};
    use windows::core::{PCWSTR, w};

    static HIDDEN: AtomicBool = AtomicBool::new(false);

    pub fn sync() {
        let hide = zebar_running();
        // Hiding is re-applied every time; showing only once, on the change.
        if hide || HIDDEN.load(Ordering::Relaxed) {
            set(!hide);
        }
        HIDDEN.store(hide, Ordering::Relaxed);
    }

    fn set(show: bool) {
        for class in [w!("Shell_TrayWnd"), w!("Shell_SecondaryTrayWnd")] {
            let mut after = None;
            loop {
                let Ok(h) = (unsafe { FindWindowExW(None, after, class, PCWSTR::null()) }) else {
                    break;
                };
                if h.is_invalid() {
                    break;
                }
                unsafe {
                    let _ = ShowWindow(h, if show { SW_SHOW } else { SW_HIDE });
                }
                after = Some(h);
            }
        }
    }

    fn zebar_running() -> bool {
        unsafe {
            let Ok(snap) = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) else {
                return false;
            };
            let mut entry = PROCESSENTRY32W {
                dwSize: size_of::<PROCESSENTRY32W>() as u32,
                ..Default::default()
            };
            let mut ok = Process32FirstW(snap, &mut entry).is_ok();
            let mut found = false;
            while ok {
                let len = entry.szExeFile.iter().position(|&c| c == 0).unwrap_or(0);
                if String::from_utf16_lossy(&entry.szExeFile[..len])
                    .eq_ignore_ascii_case("zebar.exe")
                {
                    found = true;
                    break;
                }
                ok = Process32NextW(snap, &mut entry).is_ok();
            }
            let _ = windows::Win32::Foundation::CloseHandle(snap);
            found
        }
    }
}

mod stash {
    //! A last-in-first-out list of minimized windows (Caps+n, and any other
    //! minimize while the mediakey daemon runs) in
    //! %LOCALAPPDATA%\\mico\\stash, one per line: handle, whether komorebi had
    //! it floating, and its rectangle. komorebi forgets a minimized window and
    //! tiles it on restore, so a floating one is floated again and put back.
    //! Handles of closed or already restored windows are skipped.

    use std::os::windows::process::CommandExt;
    use std::time::Duration;

    use windows::Win32::Foundation::{HWND, RECT};
    use windows::Win32::UI::WindowsAndMessaging::{
        GetForegroundWindow, GetWindowRect, IsIconic, IsWindow, SW_MINIMIZE, SW_RESTORE,
        SWP_NOACTIVATE, SWP_NOZORDER, SetForegroundWindow, SetWindowPos, ShowWindow,
    };

    const KOMOREBIC: &str = r"C:\Program Files\komorebi\bin\komorebic.exe";

    struct Entry {
        hwnd: isize,
        floating: bool,
        rect: [i32; 4],
    }

    fn file() -> std::path::PathBuf {
        std::path::Path::new(&std::env::var("LOCALAPPDATA").unwrap_or_default()).join("mico\\stash")
    }

    fn read() -> Vec<Entry> {
        std::fs::read_to_string(file())
            .unwrap_or_default()
            .lines()
            .filter_map(|l| {
                let n: Vec<i64> = l
                    .split_whitespace()
                    .filter_map(|v| v.parse().ok())
                    .collect();
                (n.len() == 6).then(|| Entry {
                    hwnd: n[0] as isize,
                    floating: n[1] != 0,
                    rect: [n[2] as i32, n[3] as i32, n[4] as i32, n[5] as i32],
                })
            })
            .collect()
    }

    fn write(list: &[Entry]) {
        let text: String = list
            .iter()
            .map(|e| {
                let [l, t, r, b] = e.rect;
                format!("{} {} {l} {t} {r} {b}\n", e.hwnd, e.floating as u8)
            })
            .collect();
        let _ = std::fs::write(file(), text);
    }

    pub(super) fn komorebic(args: &[&str]) -> Option<Vec<u8>> {
        std::process::Command::new(KOMOREBIC)
            .args(args)
            .creation_flags(0x0800_0000) // CREATE_NO_WINDOW
            .output()
            .ok()
            .map(|o| o.stdout)
    }

    /// Is the foreground window one komorebi manages (tiled, monocle,
    /// maximized or floating) in any workspace?
    pub fn foreground_managed() -> bool {
        let h = unsafe { GetForegroundWindow() }.0 as i64;
        let Some(out) = komorebic(&["state"]) else {
            return false;
        };
        let Ok(state) = serde_json::from_slice::<serde_json::Value>(&out) else {
            return false;
        };
        state["monitors"]["elements"]
            .as_array()
            .into_iter()
            .flatten()
            .flat_map(|m| m["workspaces"]["elements"].as_array().into_iter().flatten())
            .any(|ws| super::group::workspace_windows(ws).contains(&(h as isize)))
    }

    /// Is this window in any workspace's floating layer right now?
    fn is_floating(hwnd: isize) -> bool {
        let Some(out) = komorebic(&["state"]) else {
            return false;
        };
        let Ok(state) = serde_json::from_slice::<serde_json::Value>(&out) else {
            return false;
        };
        let monitors = state["monitors"]["elements"]
            .as_array()
            .cloned()
            .unwrap_or_default();
        monitors.iter().any(|m| {
            m["workspaces"]["elements"].as_array().is_some_and(|wss| {
                wss.iter().any(|ws| {
                    ws["floating_windows"]["elements"]
                        .as_array()
                        .is_some_and(|fw| {
                            fw.iter().any(|w| w["hwnd"].as_i64() == Some(hwnd as i64))
                        })
                })
            })
        })
    }

    pub fn push() {
        let h = unsafe { GetForegroundWindow() };
        if h.is_invalid() {
            return;
        }
        let hwnd = h.0 as isize;
        let mut r = RECT::default();
        unsafe {
            let _ = GetWindowRect(h, &mut r);
        }
        let mut list = read();
        list.retain(|e| e.hwnd != hwnd);
        list.push(Entry {
            hwnd,
            floating: is_floating(hwnd),
            rect: [r.left, r.top, r.right, r.bottom],
        });
        write(&list);
        unsafe {
            let _ = ShowWindow(h, SW_MINIMIZE);
        }
    }

    /// Windows minimized some other way (the title bar's button, Win+Down)
    /// go on the list too, so Caps+Shift+n brings them back. One that was
    /// floating comes back tiled unless a rule floats it: by the time the
    /// event arrives komorebi has already let go of it.
    pub fn watch_minimize() {
        use windows::Win32::UI::Accessibility::{HWINEVENTHOOK, SetWinEventHook};
        use windows::Win32::UI::WindowsAndMessaging::{
            EVENT_SYSTEM_MINIMIZEEND, EVENT_SYSTEM_MINIMIZESTART, GA_ROOT, GWL_EXSTYLE,
            GetAncestor, GetWindowLongW, IsWindowVisible, WINEVENT_OUTOFCONTEXT, WS_EX_TOOLWINDOW,
        };
        unsafe extern "system" fn on_minimize(
            _: HWINEVENTHOOK,
            _: u32,
            h: HWND,
            object: i32,
            child: i32,
            _: u32,
            _: u32,
        ) {
            let top = unsafe {
                object == 0
                    && child == 0
                    && GetAncestor(h, GA_ROOT) == h
                    && IsWindowVisible(h).as_bool()
                    && GetWindowLongW(h, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW.0 == 0
            };
            if top {
                let hwnd = h.0 as isize;
                std::thread::spawn(move || record(hwnd));
            }
        }
        // A restore by Alt+Tab or the taskbar: Windows sends the focus
        // change before the restore, while the window still sits at the
        // minimized position (-32000), and komorebi tiles it mid-animation,
        // so the monitor it lands on isn't laid out again. Retile once the
        // restore has settled.
        unsafe extern "system" fn on_restore(
            _: HWINEVENTHOOK,
            _: u32,
            h: HWND,
            object: i32,
            child: i32,
            _: u32,
            _: u32,
        ) {
            let top = unsafe { object == 0 && child == 0 && GetAncestor(h, GA_ROOT) == h };
            if top {
                std::thread::spawn(|| {
                    std::thread::sleep(Duration::from_millis(300));
                    komorebic(&["retile"]);
                });
            }
        }
        unsafe {
            SetWinEventHook(
                EVENT_SYSTEM_MINIMIZESTART,
                EVENT_SYSTEM_MINIMIZESTART,
                None,
                Some(on_minimize),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            );
            SetWinEventHook(
                EVENT_SYSTEM_MINIMIZEEND,
                EVENT_SYSTEM_MINIMIZEEND,
                None,
                Some(on_restore),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            );
        }
    }

    fn record(hwnd: isize) {
        let mut list = read();
        // Caps+n (push) wrote it already, with its floating state.
        if list.last().is_some_and(|e| e.hwnd == hwnd) {
            return;
        }
        list.retain(|e| e.hwnd != hwnd);
        list.push(Entry {
            hwnd,
            floating: false,
            rect: [0; 4],
        });
        write(&list);
    }

    pub fn pop() {
        let mut list = read();
        while let Some(e) = list.pop() {
            let h = HWND(e.hwnd as *mut _);
            // Closed, or brought back some other way already: skip it.
            if unsafe { !IsWindow(Some(h)).as_bool() || !IsIconic(h).as_bool() } {
                continue;
            }
            restore(&e);
            break;
        }
        write(&list);
    }

    fn float_file() -> std::path::PathBuf {
        std::path::Path::new(&std::env::var("LOCALAPPDATA").unwrap_or_default())
            .join("mico\\float-rects")
    }

    /// hwnd -> last floating rectangle, one "hwnd l t r b" per line.
    fn float_rects() -> Vec<(isize, [i32; 4])> {
        std::fs::read_to_string(float_file())
            .unwrap_or_default()
            .lines()
            .filter_map(|l| {
                let n: Vec<i64> = l
                    .split_whitespace()
                    .filter_map(|v| v.parse().ok())
                    .collect();
                (n.len() == 5).then(|| {
                    (
                        n[0] as isize,
                        [n[1] as i32, n[2] as i32, n[3] as i32, n[4] as i32],
                    )
                })
            })
            .collect()
    }

    pub fn toggle_float() {
        let h = unsafe { GetForegroundWindow() };
        if h.is_invalid() {
            return;
        }
        let hwnd = h.0 as isize;
        let mut rects = float_rects();
        // Drop entries for windows that no longer exist.
        rects.retain(|(x, _)| unsafe { IsWindow(Some(HWND(*x as *mut _))).as_bool() });
        if is_floating(hwnd) {
            let mut r = RECT::default();
            unsafe {
                let _ = GetWindowRect(h, &mut r);
            }
            rects.retain(|(x, _)| *x != hwnd);
            rects.push((hwnd, [r.left, r.top, r.right, r.bottom]));
            komorebic(&["toggle-float"]);
        } else {
            komorebic(&["toggle-float"]);
            if let Some((_, [l, t, r, b])) = rects.iter().find(|(x, _)| *x == hwnd) {
                // komorebi places the window first; put it back after that.
                std::thread::sleep(Duration::from_millis(150));
                unsafe {
                    let _ =
                        SetWindowPos(h, None, *l, *t, r - l, b - t, SWP_NOZORDER | SWP_NOACTIVATE);
                }
            }
        }
        let text: String = rects
            .iter()
            .map(|(x, [l, t, r, b])| format!("{x} {l} {t} {r} {b}\n"))
            .collect();
        let _ = std::fs::write(float_file(), text);
    }

    /// The bar's window list: bring this window to the front, restoring it
    /// (floating again if it was stashed that way) when it's minimized.
    pub fn activate(hwnd: isize) {
        let h = HWND(hwnd as *mut _);
        if unsafe { !IsWindow(Some(h)).as_bool() } {
            return;
        }
        let mut list = read();
        if unsafe { IsIconic(h).as_bool() } {
            if let Some(pos) = list.iter().position(|e| e.hwnd == hwnd) {
                let e = list.remove(pos);
                write(&list);
                restore(&e);
                return;
            }
            unsafe {
                let _ = ShowWindow(h, SW_RESTORE);
            }
        }
        focus(h);
    }

    fn restore(e: &Entry) {
        let h = HWND(e.hwnd as *mut _);
        unsafe {
            let _ = ShowWindow(h, SW_RESTORE);
        }
        focus(h);
        if e.floating {
            // Give komorebi a moment to take the window back (it tiles it),
            // then float the focused window again unless a rule did already.
            std::thread::sleep(Duration::from_millis(250));
            if !is_floating(e.hwnd) {
                komorebic(&["toggle-float"]);
                std::thread::sleep(Duration::from_millis(100));
            }
            let [l, t, r, b] = e.rect;
            unsafe {
                let _ = SetWindowPos(h, None, l, t, r - l, b - t, SWP_NOZORDER | SWP_NOACTIVATE);
            }
        }
    }

    /// Windows only lets the foreground process hand focus away; a process
    /// started by a click in the bar isn't it. A synthetic Alt tap counts as
    /// user input and lifts that lock for the next SetForegroundWindow.
    fn focus(h: HWND) {
        use windows::Win32::UI::Input::KeyboardAndMouse::{
            INPUT, INPUT_0, INPUT_KEYBOARD, KEYBD_EVENT_FLAGS, KEYBDINPUT, KEYEVENTF_KEYUP,
            SendInput, VK_MENU,
        };
        let key = |up: bool| INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: VK_MENU,
                    dwFlags: if up {
                        KEYEVENTF_KEYUP
                    } else {
                        KEYBD_EVENT_FLAGS(0)
                    },
                    ..Default::default()
                },
            },
        };
        unsafe {
            SendInput(&[key(false), key(true)], size_of::<INPUT>() as i32);
            let _ = SetForegroundWindow(h);
        }
    }
}

/// The mouse's side buttons, watched with a low-level keyboard hook. The hook
/// runs on its own thread so it answers at once even while a tap is being
/// handled (a slow hook stalls every keypress, and Windows drops one that is
/// too slow). With the modifiers held:
///   trigger (the media button)  WM_HOTKEY to the main thread
///   mute (the other button)     Discord's mute keybind (DISCORD_MUTE) instead
/// With Caps (F13, the WM key) also held, they step through the main
/// monitor's workspaces instead: mute -> next, trigger -> previous.
/// Either key's down and up are swallowed, so the focused window (a game)
/// never sees them; the modifiers go through untouched. The trigger's state is
/// tracked here, since swallowed keys never reach GetAsyncKeyState.
mod hook {
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering::SeqCst};

    use windows::Win32::Foundation::{LPARAM, LRESULT, WPARAM};
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::Threading::GetCurrentThreadId;
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        GetAsyncKeyState, HOT_KEY_MODIFIERS, MOD_ALT, MOD_CONTROL, MOD_SHIFT, MOD_WIN, VIRTUAL_KEY,
        VK_CONTROL, VK_F13, VK_LWIN, VK_MENU, VK_RWIN, VK_SHIFT,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        CallNextHookEx, GetMessageW, HC_ACTION, KBDLLHOOKSTRUCT, LLKHF_UP, MSG, PM_NOREMOVE,
        PeekMessageW, PostThreadMessageW, SetWindowsHookExW, WH_KEYBOARD_LL, WM_HOTKEY, WM_USER,
    };
    use windows::core::Result;

    static TRIGGER: AtomicU32 = AtomicU32::new(0);
    static MUTE: AtomicU32 = AtomicU32::new(0);
    static MUTE_DOWN: AtomicBool = AtomicBool::new(false);
    static CAPS: AtomicBool = AtomicBool::new(false);
    /// A key whose press went to a workspace step: its release is swallowed too.
    static STEPPED: AtomicU32 = AtomicU32::new(0);
    static MODS: AtomicU32 = AtomicU32::new(0);
    static MAIN: AtomicU32 = AtomicU32::new(0);
    static DOWN: AtomicBool = AtomicBool::new(false);
    /// Is the button down right now?
    pub fn held() -> bool {
        DOWN.load(SeqCst)
    }

    /// Install the hook; WM_HOTKEY goes to the calling thread's queue.
    pub fn start(mods: HOT_KEY_MODIFIERS, vk: u32, mute: u32) -> Result<()> {
        TRIGGER.store(vk, SeqCst);
        MUTE.store(mute, SeqCst);
        MODS.store(mods.0, SeqCst);
        MAIN.store(unsafe { GetCurrentThreadId() }, SeqCst);
        // Make sure this thread has a message queue to post to.
        unsafe {
            let mut msg = MSG::default();
            let _ = PeekMessageW(&mut msg, None, WM_USER, WM_USER, PM_NOREMOVE);
        }
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || unsafe {
            let hook = GetModuleHandleW(None)
                .and_then(|m| SetWindowsHookExW(WH_KEYBOARD_LL, Some(on_key), Some(m.into()), 0));
            let ok = hook.is_ok();
            let _ = tx.send(hook.map(|_| ()));
            if ok {
                // The window watchers get their own thread: their callbacks
                // move other processes' windows and can stall for a moment,
                // and on this thread that would hold up every keypress (or
                // get the keyboard hook dropped by Windows).
                std::thread::spawn(|| {
                    super::stash::watch_minimize();
                    super::bar::watch_foreground();
                    super::firefox::watch();
                    super::group::watch();
                    let mut msg = MSG::default();
                    while GetMessageW(&mut msg, None, 0, 0).as_bool() {}
                });
                // The hook is called from this thread's message loop.
                let mut msg = MSG::default();
                while GetMessageW(&mut msg, None, 0, 0).as_bool() {}
            }
        });
        rx.recv().unwrap_or(Ok(()))
    }

    fn down(vk: VIRTUAL_KEY) -> bool {
        unsafe { GetAsyncKeyState(vk.0 as i32) as u16 & 0x8000 != 0 }
    }

    fn mods_held() -> bool {
        let m = HOT_KEY_MODIFIERS(MODS.load(SeqCst));
        (!m.contains(MOD_CONTROL) || down(VK_CONTROL))
            && (!m.contains(MOD_ALT) || down(VK_MENU))
            && (!m.contains(MOD_SHIFT) || down(VK_SHIFT))
            && (!m.contains(MOD_WIN) || down(VK_LWIN) || down(VK_RWIN))
    }

    /// Previous / next workspace on monitor 0, the only one with several.
    fn step_workspace(next: bool) {
        use std::os::windows::process::CommandExt;
        let run = |args: &[&str]| {
            let _ = std::process::Command::new(r"C:\Program Files\komorebi\bin\komorebic.exe")
                .args(args)
                .creation_flags(0x0800_0000) // CREATE_NO_WINDOW
                .status();
        };
        run(&["focus-monitor", "0"]);
        run(&["cycle-workspace", if next { "next" } else { "previous" }]);
    }

    unsafe extern "system" fn on_key(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code == HC_ACTION as i32 {
            let k = unsafe { &*(lparam.0 as *const KBDLLHOOKSTRUCT) };
            let up = k.flags.contains(LLKHF_UP);
            if k.vkCode == VK_F13.0 as u32 {
                CAPS.store(!up, SeqCst);
            }
            let (mute, trigger) = (MUTE.load(SeqCst), TRIGGER.load(SeqCst));
            if k.vkCode == mute || k.vkCode == trigger {
                if up && STEPPED.load(SeqCst) == k.vkCode {
                    STEPPED.store(0, SeqCst);
                    return LRESULT(1);
                }
                let free = !MUTE_DOWN.load(SeqCst) && !DOWN.load(SeqCst);
                if !up && free && CAPS.load(SeqCst) && mods_held() {
                    if STEPPED.swap(k.vkCode, SeqCst) != k.vkCode {
                        let next = k.vkCode == mute;
                        std::thread::spawn(move || step_workspace(next));
                    }
                    return LRESULT(1);
                }
            }
            if k.vkCode == MUTE.load(SeqCst) {
                if k.flags.contains(LLKHF_UP) {
                    if MUTE_DOWN.swap(false, SeqCst) {
                        return LRESULT(1);
                    }
                } else if MUTE_DOWN.load(SeqCst) {
                    return LRESULT(1);
                } else if mods_held() {
                    MUTE_DOWN.store(true, SeqCst);
                    // Not from inside the hook: the press takes a moment.
                    std::thread::spawn(|| super::press_combo(super::DISCORD_MUTE));
                    return LRESULT(1);
                }
            } else if k.vkCode == TRIGGER.load(SeqCst) {
                if k.flags.contains(LLKHF_UP) {
                    if DOWN.swap(false, SeqCst) {
                        return LRESULT(1);
                    }
                } else if DOWN.load(SeqCst) {
                    // Key repeat while held.
                    return LRESULT(1);
                } else if mods_held() {
                    DOWN.store(true, SeqCst);
                    unsafe {
                        let _ =
                            PostThreadMessageW(MAIN.load(SeqCst), WM_HOTKEY, WPARAM(1), LPARAM(0));
                    }
                    return LRESULT(1);
                }
            }
        }
        unsafe { CallNextHookEx(None, code, wparam, lparam) }
    }
}

/// Keeps the status bar above windows that aren't fullscreen. The bar is an
/// ordinary window, not always-on-top, so a borderless game (Skyrim) covers
/// it, and stays over it after an alt-tab since komorebi doesn't manage the
/// game. Whenever a window that isn't fullscreen comes to the front, the bars
/// are raised above everything that isn't always-on-top; a fullscreen one is
/// left alone, so the bar never covers a game or a fullscreen video.
mod bar {
    //! Keeps each monitor's Zebar bar above ordinary windows, except behind a
    //! window that covers that monitor (fullscreen, or maximized by
    //! double-clicking its title bar) until it stops covering it. Focus on
    //! another monitor leaves this one's bar alone.
    //!
    //! Windows' own maximize also goes through komorebi: komorebi doesn't know
    //! about it and puts the window back in its tile the next time it gets
    //! focus, so a maximize becomes komorebic toggle-maximize, and so does
    //! the restore after it.

    use std::collections::{HashMap, HashSet};
    use std::sync::Mutex;

    use windows::Win32::Foundation::{HWND, RECT};
    use windows::Win32::Graphics::Gdi::{
        GetMonitorInfoW, MONITOR_DEFAULTTONEAREST, MONITORINFO, MonitorFromWindow,
    };
    use windows::Win32::UI::Accessibility::{HWINEVENTHOOK, SetWinEventHook};
    use windows::Win32::UI::WindowsAndMessaging::{
        EVENT_OBJECT_LOCATIONCHANGE, EVENT_SYSTEM_FOREGROUND, FindWindowExW, GetForegroundWindow,
        GetWindowRect, HWND_NOTOPMOST, HWND_TOPMOST, IsZoomed, OBJID_WINDOW, SWP_NOACTIVATE,
        SWP_NOMOVE, SWP_NOSIZE, SetWindowPos, WINEVENT_OUTOFCONTEXT,
    };
    use windows::core::w;

    /// Monitor -> the window its bar is behind.
    static UNDER: Mutex<Option<HashMap<isize, isize>>> = Mutex::new(None);
    /// Windows last seen maximized.
    static ZOOMED: Mutex<Option<HashSet<isize>>> = Mutex::new(None);

    pub fn watch_foreground() {
        unsafe {
            SetWinEventHook(
                EVENT_SYSTEM_FOREGROUND,
                EVENT_SYSTEM_FOREGROUND,
                None,
                Some(on_event),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            );
            // Fires for every window move and every cursor move; on_event
            // drops all but the windows it cares about.
            SetWinEventHook(
                EVENT_OBJECT_LOCATIONCHANGE,
                EVENT_OBJECT_LOCATIONCHANGE,
                None,
                Some(on_event),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            );
        }
    }

    fn monitor_of(h: HWND) -> isize {
        unsafe { MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST).0 as isize }
    }

    /// Does this window cover its whole monitor (or is it maximized)?
    pub(super) fn covers(h: HWND) -> bool {
        unsafe {
            if IsZoomed(h).as_bool() {
                return true;
            }
            let mut r = RECT::default();
            let mut mi = MONITORINFO {
                cbSize: size_of::<MONITORINFO>() as u32,
                ..Default::default()
            };
            GetWindowRect(h, &mut r).is_ok()
                && GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &mut mi)
                    .as_bool()
                && r.left <= mi.rcMonitor.left
                && r.top <= mi.rcMonitor.top
                && r.right >= mi.rcMonitor.right
                && r.bottom >= mi.rcMonitor.bottom
        }
    }

    /// The bar on this monitor (one bar window per monitor, all titled alike).
    fn bar_on(monitor: isize) -> Option<HWND> {
        let mut seen = Vec::new();
        while let Ok(b) =
            unsafe { FindWindowExW(None, seen.last().copied(), None, w!("Zebar - mico / bar")) }
        {
            if seen.contains(&b) {
                break;
            }
            if monitor_of(b) == monitor {
                return Some(b);
            }
            seen.push(b);
        }
        None
    }

    fn place(monitor: isize, under: Option<HWND>) {
        let Some(b) = bar_on(monitor) else { return };
        let flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE;
        unsafe {
            match under {
                // Just behind the window covering the monitor.
                Some(h) => {
                    let _ = SetWindowPos(b, Some(h), 0, 0, 0, 0, flags);
                }
                // HWND_TOP alone doesn't move another process's window above
                // the rest; always-on-top and then not does, leaving it first
                // of the ordinary windows.
                None => {
                    let _ = SetWindowPos(b, Some(HWND_TOPMOST), 0, 0, 0, 0, flags);
                    let _ = SetWindowPos(b, Some(HWND_NOTOPMOST), 0, 0, 0, 0, flags);
                }
            }
        }
    }

    /// Whether komorebi has this window in a tile, and as a workspace's
    /// maximized window.
    fn komorebi_has(h: isize) -> Option<(bool, bool)> {
        let out = super::stash::komorebic(&["state"])?;
        let state = serde_json::from_slice::<serde_json::Value>(&out).ok()?;
        let is_h = |w: &serde_json::Value| w["hwnd"].as_i64() == Some(h as i64);
        let (mut tiled, mut maximized) = (false, false);
        for m in state["monitors"]["elements"]
            .as_array()
            .into_iter()
            .flatten()
        {
            for ws in m["workspaces"]["elements"].as_array().into_iter().flatten() {
                maximized |= is_h(&ws["maximized_window"]);
                for c in ws["containers"]["elements"]
                    .as_array()
                    .into_iter()
                    .flatten()
                {
                    tiled |= c["windows"]["elements"]
                        .as_array()
                        .is_some_and(|ws| ws.iter().any(is_h));
                }
            }
        }
        Some((tiled, maximized))
    }

    /// komorebi's own maximize for a window Windows just maximized, and its
    /// restore for one Windows just restored.
    ///
    /// The toggle doesn't always take (komorebi busy with the same window's
    /// own events), and a restore komorebi missed is the worst case: it still
    /// has the window as maximized and maximizes it again on the next focus
    /// change, say a click on the window beside it. So the state is checked
    /// again after each toggle, while the window keeps focus (toggle-maximize
    /// acts on whatever komorebi has focused).
    fn sync_komorebi(h: isize, zoomed: bool) {
        let hwnd = HWND(h as *mut _);
        for attempt in 0..4 {
            if attempt > 0 {
                std::thread::sleep(std::time::Duration::from_millis(200));
            }
            let Some((tiled, maximized)) = komorebi_has(h) else {
                return;
            };
            if !((zoomed && tiled && !maximized) || (!zoomed && maximized)) {
                return;
            }
            // Windows' state moved on (maximized again, or restored again),
            // or focus left it: the toggle would hit the wrong thing.
            if unsafe { IsZoomed(hwnd) }.as_bool() != zoomed
                || unsafe { GetForegroundWindow() } != hwnd
            {
                super::log(&format!("{h}: komorebi out of sync, but focus or state moved on"));
                return;
            }
            super::log(&format!(
                "{} {h} through komorebi{}",
                if zoomed { "maximize" } else { "restore" },
                if attempt > 0 { " (again: the last one didn't take)" } else { "" }
            ));
            super::stash::komorebic(&["toggle-maximize"]);
        }
    }

    unsafe extern "system" fn on_event(
        _: HWINEVENTHOOK,
        event: u32,
        h: HWND,
        object: i32,
        child: i32,
        _: u32,
        _: u32,
    ) {
        if h.is_invalid() {
            return;
        }
        let key = h.0 as isize;
        let focused = h == unsafe { GetForegroundWindow() };
        let mut under = UNDER.lock().unwrap();
        let under = under.get_or_insert_default();
        if event == EVENT_OBJECT_LOCATIONCHANGE {
            if object != OBJID_WINDOW.0 || child != 0 {
                return;
            }
            // Moves of other windows matter only for one a bar is behind
            // (restored or closed while another window has focus).
            if !focused && !under.values().any(|&u| u == key) {
                return;
            }
            if focused {
                let zoomed = unsafe { IsZoomed(h) }.as_bool();
                let mut set = ZOOMED.lock().unwrap();
                let set = set.get_or_insert_default();
                let was = set.contains(&key);
                if zoomed != was {
                    if zoomed {
                        set.insert(key);
                    } else {
                        set.remove(&key);
                    }
                    std::thread::spawn(move || sync_komorebi(key, zoomed));
                }
            }
        }
        let monitor = monitor_of(h);
        // A bar this window was covering, on a monitor it has left.
        if let Some((&m, _)) = under.iter().find(|&(&m, &u)| u == key && m != monitor) {
            under.remove(&m);
            place(m, None);
        }
        if covers(h) {
            if under.get(&monitor) != Some(&key) {
                under.insert(monitor, key);
                place(monitor, Some(h));
            }
        } else if under.get(&monitor) == Some(&key) || (event == EVENT_SYSTEM_FOREGROUND && focused)
        {
            under.remove(&monitor);
            place(monitor, None);
        }
    }
}

/// komorebi's windows go in front of a game together. The game isn't
/// managed, but it still has its place in the stacking order: focus one tiled
/// window over it and the rest of the layout stays behind the game, so that
/// window looks alone in half the screen. Whenever a window of a workspace
/// comes to the front over a game, the workspace's other windows come up just
/// behind it. Alt-tabbing to the game puts it over all of them again.
mod group {
    use std::time::Duration;

    use windows::Win32::Foundation::HWND;
    use windows::Win32::Graphics::Dwm::{DWMWA_CLOAKED, DwmGetWindowAttribute};
    use windows::Win32::Graphics::Gdi::{MONITOR_DEFAULTTONEAREST, MonitorFromWindow};
    use windows::Win32::UI::Accessibility::{HWINEVENTHOOK, SetWinEventHook};
    use windows::Win32::UI::WindowsAndMessaging::{
        EVENT_SYSTEM_FOREGROUND, GW_HWNDFIRST, GW_HWNDNEXT, GW_HWNDPREV, GetClassNameW,
        GetForegroundWindow, GetWindow, HWND_NOTOPMOST, HWND_TOPMOST, IsIconic, IsWindowVisible,
        SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SetWindowPos, WINEVENT_OUTOFCONTEXT,
    };

    pub fn watch() {
        unsafe {
            SetWinEventHook(
                EVENT_SYSTEM_FOREGROUND,
                EVENT_SYSTEM_FOREGROUND,
                None,
                Some(on_foreground),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            );
        }
    }

    fn monitor_of(h: HWND) -> isize {
        unsafe { MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST).0 as isize }
    }

    /// Other visible windows on this one's monitor that cover the monitor,
    /// above or below it: on the first Alt+Tab out of a game, the game is
    /// often still on top when the new window gets focus. Cloaked windows
    /// (other workspaces) and the desktop are left out.
    fn covering_others(h: HWND) -> Vec<isize> {
        let monitor = monitor_of(h);
        let mut found = Vec::new();
        let mut next = unsafe { GetWindow(h, GW_HWNDFIRST) };
        while let Ok(w) = next {
            next = unsafe { GetWindow(w, GW_HWNDNEXT) };
            if w == h || unsafe { !IsWindowVisible(w).as_bool() || IsIconic(w).as_bool() } {
                continue;
            }
            let mut cloaked = 0u32;
            let is_cloaked = unsafe {
                DwmGetWindowAttribute(
                    w,
                    DWMWA_CLOAKED,
                    &mut cloaked as *mut u32 as *mut _,
                    size_of::<u32>() as u32,
                )
            }
            .is_ok()
                && cloaked != 0;
            let mut buf = [0u16; 32];
            let n = unsafe { GetClassNameW(w, &mut buf) } as usize;
            let desktop = matches!(
                String::from_utf16_lossy(&buf[..n]).as_str(),
                "Progman" | "WorkerW"
            );
            if !is_cloaked && !desktop && monitor_of(w) == monitor && super::bar::covers(w) {
                found.push(w.0 as isize);
            }
        }
        found
    }

    /// Every window komorebi has in this workspace: tiled (all of a stack),
    /// monocle, maximized and floating.
    pub(super) fn workspace_windows(ws: &serde_json::Value) -> Vec<isize> {
        let mut out = Vec::new();
        let mut add = |w: &serde_json::Value| {
            if let Some(h) = w["hwnd"].as_i64() {
                out.push(h as isize);
            }
        };
        for c in ws["containers"]["elements"]
            .as_array()
            .into_iter()
            .flatten()
        {
            c["windows"]["elements"]
                .as_array()
                .into_iter()
                .flatten()
                .for_each(&mut add);
        }
        ws["monocle_container"]["windows"]["elements"]
            .as_array()
            .into_iter()
            .flatten()
            .for_each(&mut add);
        add(&ws["maximized_window"]);
        ws["floating_windows"]["elements"]
            .as_array()
            .into_iter()
            .flatten()
            .for_each(&mut add);
        out
    }

    /// Whether one of these windows is above `h` in the stacking order.
    fn game_above(h: HWND, games: &[isize]) -> bool {
        let mut prev = unsafe { GetWindow(h, GW_HWNDPREV) };
        while let Ok(w) = prev {
            if games.contains(&(w.0 as isize)) {
                return true;
            }
            prev = unsafe { GetWindow(w, GW_HWNDPREV) };
        }
        false
    }

    fn raise_group(h: HWND, games: Vec<isize>, announce: bool) {
        let key = h.0 as isize;
        let Some(out) = super::stash::komorebic(&["state"]) else {
            return;
        };
        let Ok(state) = serde_json::from_slice::<serde_json::Value>(&out) else {
            return;
        };
        let workspaces: Vec<Vec<isize>> = state["monitors"]["elements"]
            .as_array()
            .into_iter()
            .flatten()
            .flat_map(|m| m["workspaces"]["elements"].as_array().into_iter().flatten())
            .map(workspace_windows)
            .collect();
        // A covering window komorebi manages (one it maximized) isn't a game.
        let managed = |x: isize| workspaces.iter().any(|ws| ws.contains(&x));
        if !games.iter().any(|&g| !managed(g)) {
            return;
        }
        let Some(group) = workspaces.iter().find(|ws| ws.contains(&key)) else {
            return;
        };
        // Focus may have moved on while komorebic ran.
        if unsafe { GetForegroundWindow() } != h {
            return;
        }
        if announce {
            super::log(&format!(
                "{key} over a game: raising its {} workspace windows",
                group.len()
            ));
        }
        let flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE;
        // Some games (Path of Exile 2) put themselves back on top a moment
        // after losing focus, over the window Alt+Tab just brought up. Put it
        // back over the game: always-on-top and then not, since HWND_TOP
        // alone doesn't move another process's window above the rest.
        let games: Vec<isize> = games.into_iter().filter(|&g| !managed(g)).collect();
        if game_above(h, &games) {
            super::log(&format!(
                "{key}: a game came back over it, raising it again"
            ));
            unsafe {
                let _ = SetWindowPos(h, Some(HWND_TOPMOST), 0, 0, 0, 0, flags);
                let _ = SetWindowPos(h, Some(HWND_NOTOPMOST), 0, 0, 0, 0, flags);
            }
        }
        for &w in group.iter().filter(|&&w| w != key) {
            // Just behind the focused window, so it stays on top.
            unsafe {
                let _ = SetWindowPos(HWND(w as *mut _), Some(h), 0, 0, 0, 0, flags);
            }
        }
    }

    unsafe extern "system" fn on_foreground(
        _: HWINEVENTHOOK,
        _: u32,
        h: HWND,
        _: i32,
        _: i32,
        _: u32,
        _: u32,
    ) {
        if h.is_invalid() {
            return;
        }
        // Cheap check first: komorebic state only when something else covers
        // the new foreground window's monitor.
        let games = covering_others(h);
        if games.is_empty() {
            return;
        }
        let key = h.0 as isize;
        std::thread::spawn(move || {
            // Let komorebi finish its own focus handling first. Then again
            // once things settle: a window that just joined the workspace
            // (Steam popping up as a game starts) gets laid out after the
            // first raise, and ends up behind the game again.
            for (i, ms) in [50, 500, 1000, 1500].into_iter().enumerate() {
                std::thread::sleep(Duration::from_millis(ms));
                raise_group(HWND(key as *mut _), games.clone(), i == 0);
            }
        });
    }
}

/// Firefox ignores where komorebi puts a window it is still starting up: the
/// first window of a launch keeps its saved spot, on top of whatever komorebi
/// tiled there (the terminal, say), while komorebi thinks both are in place.
/// A retile once the window has settled puts it in its tile. Runs for each new
/// Firefox window the first time it comes to the front.
///
/// It also keeps plain launches on the main profile. Any profile started from
/// the profile group (Miu, from the profile menu or a script) makes itself the
/// group's default, so the next plain launch would open it. The main profile
/// is the one Firefox created, named *.default-release.
/// Which site a browser's media session is on. Sessions don't say; the tab
/// playing it usually is the window's active tab, whose title ends in the site
/// ("feyy - Twitch — Miu — Mozilla Firefox", "Song - YouTube — Mozilla
/// Firefox"). Twitch puts the channel in the title and the stream title in the
/// session, so the artist is tried too.
mod site {
    use windows::Win32::Foundation::{HWND, LPARAM};
    use windows::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GetClassNameW, GetWindowTextW, IsWindowVisible,
    };
    use windows::core::BOOL;

    fn browser_titles() -> Vec<String> {
        unsafe extern "system" fn each(h: HWND, l: LPARAM) -> BOOL {
            let out = unsafe { &mut *(l.0 as *mut Vec<String>) };
            unsafe {
                if !IsWindowVisible(h).as_bool() {
                    return true.into();
                }
                let mut class = [0u16; 64];
                let n = GetClassNameW(h, &mut class) as usize;
                if String::from_utf16_lossy(&class[..n]) != "MozillaWindowClass" {
                    return true.into();
                }
                let mut buf = [0u16; 512];
                let n = GetWindowTextW(h, &mut buf) as usize;
                if n > 0 {
                    out.push(String::from_utf16_lossy(&buf[..n]));
                }
            }
            true.into()
        }
        let mut out: Vec<String> = Vec::new();
        unsafe {
            let _ = EnumWindows(Some(each), LPARAM(&mut out as *mut _ as isize));
        }
        out
    }

    /// The page title with " — <profile> — Mozilla Firefox" taken off.
    fn page(title: &str) -> &str {
        let t = title.strip_suffix("Mozilla Firefox").unwrap_or(title);
        let t = t.trim_end_matches([' ', '—', '-']);
        // A profile name (" — Miu") sits between the page and the browser.
        match t.rsplit_once(" — ") {
            Some((p, profile)) if !profile.contains(" - ") && p.contains(" - ") => p,
            _ => t,
        }
    }

    pub fn of(title: &str, artist: &str) -> Option<String> {
        let titles = browser_titles();
        let hit = [title, artist]
            .into_iter()
            .filter(|k| k.chars().count() >= 3)
            .find_map(|k| titles.iter().find(|t| t.contains(k)))?;
        let site = page(hit).rsplit_once(" - ")?.1.trim();
        // A site name, not the rest of a page title ("Fansly - Start Interacting…").
        let short = !site.is_empty() && site.len() <= 20 && site.split_whitespace().count() <= 2;
        short.then(|| site.to_string())
    }
}

mod firefox {
    use std::collections::HashSet;
    use std::sync::Mutex;
    use std::time::Duration;

    use windows::Win32::Foundation::HWND;
    use windows::Win32::UI::Accessibility::{HWINEVENTHOOK, SetWinEventHook};
    use windows::Win32::UI::WindowsAndMessaging::{
        EVENT_SYSTEM_FOREGROUND, GetClassNameW, WINEVENT_OUTOFCONTEXT,
    };

    static SEEN: Mutex<Option<HashSet<isize>>> = Mutex::new(None);

    pub fn watch() {
        unsafe {
            SetWinEventHook(
                EVENT_SYSTEM_FOREGROUND,
                EVENT_SYSTEM_FOREGROUND,
                None,
                Some(on_foreground),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            );
        }
    }

    fn retile() {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new(r"C:\Program Files\komorebi\bin\komorebic.exe")
            .arg("retile")
            .creation_flags(0x0800_0000) // CREATE_NO_WINDOW
            .status();
    }

    /// Point profiles.ini (the group's profile) and installs.ini back at the
    /// *.default-release profile when another one took over.
    pub fn pin_default_profile() {
        let Ok(appdata) = std::env::var("APPDATA") else {
            return;
        };
        let dir = std::path::Path::new(&appdata).join(r"Mozilla\Firefox");
        let Some(main) = std::fs::read_dir(dir.join("Profiles")).ok().and_then(|d| {
            d.flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .find(|n| n.ends_with(".default-release"))
        }) else {
            return;
        };
        let main = format!("Profiles/{main}");
        for file in ["profiles.ini", "installs.ini"] {
            let path = dir.join(file);
            let Ok(text) = std::fs::read_to_string(&path) else {
                continue;
            };
            let mut out = String::new();
            let mut section = String::new();
            let mut changed = false;
            for line in text.lines() {
                if line.starts_with('[') {
                    section = line.to_string();
                }
                // The install's default (installs.ini, and profiles.ini's
                // [Install...]) and the group's entry (the profile with a
                // StoreID); never the other profiles listed.
                let key = if line.starts_with("Default=") {
                    "Default="
                } else {
                    "Path="
                };
                let fix = line.starts_with(key)
                    && line[key.len()..].starts_with("Profiles/")
                    && line[key.len()..] != main
                    && if key == "Path=" {
                        group_section(&text, &section)
                    } else {
                        file == "installs.ini" || section.starts_with("[Install")
                    };
                if fix {
                    out.push_str(&format!("{key}{main}"));
                    changed = true;
                } else {
                    out.push_str(line);
                }
                out.push_str("\r\n");
            }
            if changed {
                let _ = std::fs::write(&path, out);
            }
        }
    }

    fn group_section(text: &str, header: &str) -> bool {
        let mut inside = false;
        for line in text.lines() {
            if line.starts_with('[') {
                inside = line == header;
            } else if inside && line.starts_with("StoreID=") {
                return true;
            }
        }
        false
    }

    unsafe extern "system" fn on_foreground(
        _: HWINEVENTHOOK,
        _: u32,
        h: HWND,
        _: i32,
        _: i32,
        _: u32,
        _: u32,
    ) {
        if h.is_invalid() {
            return;
        }
        let mut buf = [0u16; 64];
        let n = unsafe { GetClassNameW(h, &mut buf) } as usize;
        if String::from_utf16_lossy(&buf[..n]) != "MozillaWindowClass" {
            return;
        }
        let new = SEEN
            .lock()
            .map(|mut s| s.get_or_insert_with(HashSet::new).insert(h.0 as isize))
            .unwrap_or(false);
        if new {
            std::thread::spawn(|| {
                // komorebi takes the window on its first title change, then
                // Firefox finishes placing it; once more for a slow start.
                for wait in [1500, 3000] {
                    std::thread::sleep(Duration::from_millis(wait));
                    retile();
                    // Firefox writes its profile files while starting.
                    pin_default_profile();
                }
            });
        }
    }
}

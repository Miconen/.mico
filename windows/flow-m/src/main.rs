//! Flow Launcher plugin for `m` (scripts/m): every command in commands/ and
//! every quicklink, under the `m` keyword.
//!
//! Flow runs this exe once per keystroke with a JSON-RPC request as argv[1] and
//! reads results from stdout. It reads %LOCALAPPDATA%\mico\commands.json, which
//! `m` writes from WSL, so a keystroke never waits on WSL.
//!
//!   m                  every command
//!   m ins              fuzzy match; Enter fills in `m install `
//!   m install vlc      run it (in a terminal, or hidden for `run: background`)
//!   m gh flow plugin   quicklink, opened straight from here
//!   m <anything else>  save it as an idea, or make it a command
//!   m music            Spotify playlists (cached by `m spotify sync`); Enter plays
//!   m ask <question>   Enter keeps Flow open and shows the answer (m answer)
//!   m players          media sessions (via mediakey.exe): Enter picks the
//!                      one the media button's next tap resumes, Shift+Enter
//!                      play/pause / next / previous; holding the button
//!                      opens this

use std::ffi::OsStr;
use std::os::windows::ffi::OsStrExt;

use serde_json::{Value, json};
use windows::Win32::System::Threading::{
    CREATE_NEW_CONSOLE, CREATE_NO_WINDOW, CreateProcessW, PROCESS_CREATION_FLAGS,
    PROCESS_INFORMATION, STARTUPINFOW,
};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;
use windows::core::{HSTRING, PWSTR, w};

const KEYWORD: &str = "m";
const ICON: &str = "icon.png";

struct Command {
    name: String,
    kind: String,
    args: String,
    run: String,
    desc: String,
    url: Option<String>,
    /// Works without `m` (the global plugin): quicklinks and `# top: yes`.
    top: bool,
}

fn main() {
    let request: Value = std::env::args()
        .nth(1)
        .and_then(|a| serde_json::from_str(&a).ok())
        .unwrap_or(Value::Null);
    let method = request["method"].as_str().unwrap_or("");
    let params: Vec<String> = request["parameters"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|v| v.as_str().unwrap_or("").to_string())
                .collect()
        })
        .unwrap_or_default();

    match method {
        "query" => {
            let q = params.first().map(String::as_str).unwrap_or("");
            let results = match mode() {
                Mode::Spotify => spotify_query(q),
                Mode::Top => top_query(q),
                Mode::M => query(q),
            };
            println!("{}", json!({ "result": results }));
        }
        "run" => run(&params),
        "ask" => ask(params.first().map(String::as_str).unwrap_or("")),
        "spotify_search" => spotify_search(params.first().map(String::as_str).unwrap_or("")),
        "spotify_do" => spotify_do(&params),
        // Flow passes the selected result's ContextData as the one parameter.
        "context_menu" => {
            let data: Vec<String> = request["parameters"][0]
                .as_array()
                .map(|a| {
                    a.iter()
                        .map(|v| v.as_str().unwrap_or("").to_string())
                        .collect()
                })
                .unwrap_or_default();
            let menu = if data.first().map(String::as_str) == Some("track") {
                track_menu(&data)
            } else {
                player_menu(&data)
            };
            println!("{}", json!({ "result": menu }));
        }
        _ => {}
    }
}

fn index() -> (String, Option<String>, Vec<Command>) {
    let path = std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\commands.json";
    let v: Value = std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or(Value::Null);
    let s = |v: &Value| v.as_str().unwrap_or("").to_string();
    let commands = v["commands"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|c| Command {
                    name: s(&c["name"]),
                    kind: s(&c["kind"]),
                    args: s(&c["args"]),
                    run: s(&c["run"]),
                    desc: s(&c["desc"]),
                    url: c["url"].as_str().map(String::from),
                    top: c["top"].as_bool().unwrap_or(false),
                })
                .collect()
        })
        .unwrap_or_default();
    let distro = v["distro"].as_str().unwrap_or("archlinux").to_string();
    (distro, v["ai"].as_str().map(String::from), commands)
}

fn query(q: &str) -> Vec<Value> {
    let (_, ai, commands) = index();
    if commands.is_empty() {
        return vec![item(
            "m: no index yet",
            "Run `m` or `mico windows` once in WSL",
            Value::Null,
            0,
        )];
    }

    let q = q.trim();
    let (first, rest) = match q.split_once(char::is_whitespace) {
        Some((f, r)) => (f, r.trim()),
        None => (q, ""),
    };

    if first.eq_ignore_ascii_case("players") {
        return players(rest);
    }
    if first.eq_ignore_ascii_case("music") {
        return music(rest);
    }
    if first.eq_ignore_ascii_case("ask") {
        return ask_items(rest);
    }
    if first.eq_ignore_ascii_case("answer") {
        return answer();
    }
    // Built in here rather than in commands/, so it lists alongside them.
    let mut commands = commands;
    commands.push(Command {
        name: "music".into(),
        kind: "players".into(),
        args: "[filter]".into(),
        run: String::new(),
        desc: "Your Spotify playlists: Enter plays one".into(),
        url: None,
        top: false,
    });
    commands.push(Command {
        name: "players".into(),
        kind: "players".into(),
        args: "[filter]".into(),
        run: String::new(),
        desc: "Media players: play/pause, next, previous".into(),
        url: None,
        top: false,
    });

    // Exact name: run it with the rest as arguments.
    if let Some(c) = commands.iter().find(|c| c.name.eq_ignore_ascii_case(first)) {
        let mut out = vec![run_item(c, rest, 1000)];
        if c.name == "new" && ai.is_some() && !rest.is_empty() {
            let ai = ai.as_deref().unwrap_or("AI");
            out.push(item(
                &format!("new {rest}  (let {ai} write it)"),
                "Opens a terminal with the description handed to the AI",
                action("run", &["new", &format!("--ai {rest}"), "sh", "", ""]),
                900,
            ));
        }
        return out;
    }

    // Otherwise fuzzy over names and descriptions.
    let mut scored: Vec<(i64, &Command)> = commands
        .iter()
        .filter_map(|c| fuzzy(first, &c.name, &c.desc).map(|s| (s, c)))
        .collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.name.cmp(&b.1.name)));
    let mut out: Vec<Value> = scored
        .iter()
        .map(|(score, c)| {
            if !c.args.is_empty() || c.kind == "players" {
                // Needs arguments: fill in the name and keep typing.
                let mut v = item(
                    &c.name,
                    &format!("{}  ·  {}", c.args, c.desc),
                    json!({
                        "method": "Flow.Launcher.ChangeQuery",
                        "parameters": [format!("{KEYWORD} {} ", c.name), false],
                        "dontHideAfterAction": true
                    }),
                    *score,
                );
                if c.kind == "players" {
                    v["IcoPath"] = json!("music.png");
                }
                v
            } else {
                run_item(c, rest, *score)
            }
        })
        .collect();

    // Nothing to run yet: keep the thought.
    if !q.is_empty() {
        out.push(item(
            &format!("Save idea: {q}"),
            "m idea  ·  commands/IDEAS.md",
            action("run", &["idea", q, "sh", "background", ""]),
            -10,
        ));
        out.push(item(
            &format!("Make it a command: m new {q}"),
            "First word is the name, the rest describes it  ·  opens your editor",
            action("run", &["new", q, "sh", "", ""]),
            -20,
        ));
    }
    out
}

fn mediakey() -> String {
    std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\bin\\mediakey.exe"
}

fn players(filter: &str) -> Vec<Value> {
    use std::os::windows::process::CommandExt;
    let out = std::process::Command::new(mediakey())
        .arg("players")
        .creation_flags(CREATE_NO_WINDOW.0)
        .stdin(std::process::Stdio::null())
        .output();
    let list: Vec<Value> = out
        .ok()
        .and_then(|o| serde_json::from_slice(&o.stdout).ok())
        .unwrap_or_default();
    let s = |v: &Value| v.as_str().unwrap_or("").to_string();
    let filter = filter.to_lowercase();

    let mut out: Vec<Value> = list
        .iter()
        .filter(|p| {
            filter.is_empty()
                || [&p["app"], &p["title"], &p["artist"]]
                    .iter()
                    .any(|v| s(v).to_lowercase().contains(&filter))
        })
        .map(|p| {
            let (id, app, title, artist, state) =
                (s(&p["id"]), s(&p["app"]), s(&p["title"]), s(&p["artist"]), s(&p["state"]));
            let heading = match (title.is_empty(), artist.is_empty()) {
                (true, _) => app.clone(),
                (false, true) => title.clone(),
                (false, false) => format!("{title} \u{2014} {artist}"),
            };
            let verb = if state == "playing" { "pause" } else { "play" };
            // State first: the icon and the first word say it at a glance.
            let state_word = match state.as_str() {
                "playing" => "Playing",
                "paused" => "Paused",
                "stopped" => "Stopped",
                _ => "Idle",
            };
            let mut v = item(
                &heading,
                &format!("{state_word}  \u{b7}  {app}  \u{b7}  Enter: switch to this (pauses the others)  \u{b7}  Shift+Enter: {verb}, next, previous"),
                action("run", &["player", "select", &id, &title]),
                if state == "playing" { 200 } else { 100 },
            );
            v["ContextData"] = json!([id, title]);
            // The app's logo on the state's colour; plain play/pause otherwise.
            let st = if state == "playing" { "playing" } else { "paused" };
            let known = ["spotify", "firefox", "chrome", "edge"];
            let app_key = app.to_lowercase();
            v["IcoPath"] = json!(if known.contains(&app_key.as_str()) {
                format!("app-{app_key}-{st}.png")
            } else {
                format!("{st}.png")
            });
            v
        })
        .collect();

    let mut music = item(
        "Play music",
        "Pause everything else and play Spotify (starts it if needed)",
        action("run", &["player", "music", "", ""]),
        0,
    );
    music["IcoPath"] = json!("music.png");
    out.push(music);
    out
}

/// One exe, three Flow plugins, told apart by their folder:
/// m-mico (`m`), spotify-mico (`spotify`), top-mico (global: quicklinks and
/// `# top: yes` commands without a keyword).
enum Mode {
    M,
    Spotify,
    Top,
}

fn mode() -> Mode {
    let dir = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.to_string_lossy().to_lowercase()))
        .unwrap_or_default();
    if dir.ends_with("spotify-mico") {
        Mode::Spotify
    } else if dir.ends_with("top-mico") {
        Mode::Top
    } else {
        Mode::M
    }
}

/// Global plugin: answers only when the first word is a top-level command or
/// quicklink (exactly, or as a prefix while it's the only word), so normal
/// app searches stay clean.
fn top_query(q: &str) -> Vec<Value> {
    let (_, _, commands) = index();
    let q = q.trim();
    if q.len() < 2 {
        return vec![];
    }
    let (first, rest) = match q.split_once(char::is_whitespace) {
        Some((f, r)) => (f, r.trim()),
        None => (q, ""),
    };
    // "play" / "pause": the media button's tap.
    let f = first.to_lowercase();
    if rest.is_empty() && f.len() >= 2 && ("play".starts_with(&f) || "pause".starts_with(&f)) {
        let mut v = item(
            "Play / pause",
            "Same as tapping the media button  \u{b7}  also Caps+Space",
            action("run", &["player", "tap", "", ""]),
            2000,
        );
        v["IcoPath"] = json!("playing.png");
        return vec![v];
    }
    // "mute": Discord's toggle-mute keybind (Ctrl+Alt+Shift+F11).
    if rest.is_empty() && f.len() >= 2 && "mute".starts_with(&f) {
        let mut v = item(
            "Mute / unmute Discord",
            "Same as the mouse's mute button",
            action("run", &["player", "discord-mute", "", ""]),
            2000,
        );
        v["IcoPath"] = json!("discord.png");
        return vec![v];
    }
    let top: Vec<&Command> = commands.iter().filter(|c| c.top).collect();
    if let Some(c) = top.iter().find(|c| c.name.eq_ignore_ascii_case(first)) {
        if c.name == "ask" {
            return ask_items(rest);
        }
        return vec![run_item(c, rest, 2000)];
    }
    if rest.is_empty() {
        let f = first.to_lowercase();
        return top
            .iter()
            .filter(|c| c.name.to_lowercase().starts_with(&f))
            .map(|c| {
                item(
                    &c.name,
                    &format!("{}  \u{b7}  {}", c.args, c.desc),
                    json!({
                        "method": "Flow.Launcher.ChangeQuery",
                        "parameters": [format!("{} ", c.name), false],
                        "dontHideAfterAction": true
                    }),
                    10,
                )
            })
            .collect();
    }
    vec![]
}

/// `spotify <filter>`: playlists; with no filter also "Open Spotify", since
/// the keyword hides Flow's own app result.
fn spotify_query(filter: &str) -> Vec<Value> {
    let (first, rest) = match filter.trim().split_once(char::is_whitespace) {
        Some((f, r)) => (f, r.trim()),
        None => (filter.trim(), ""),
    };
    if first.eq_ignore_ascii_case("song") {
        let mut v = if rest.is_empty() {
            item(
                "Search for a song",
                "spotify song <name or artist>",
                Value::Null,
                0,
            )
        } else {
            item(
                &format!("Search Spotify for \u{201c}{rest}\u{201d}"),
                "Enter: top 10 songs here; then Enter plays, Shift+Enter queues",
                json!({ "method": "spotify_search", "parameters": [rest], "dontHideAfterAction": true }),
                1000,
            )
        };
        v["IcoPath"] = json!("app-spotify-playing.png");
        return vec![v];
    }
    if first.eq_ignore_ascii_case("results") {
        return spotify_results();
    }
    if first.eq_ignore_ascii_case("like") {
        let mut v = item(
            "Like the playing song",
            "Again on a liked song: remove it from Liked Songs  \u{b7}  also Caps+Shift+\u{e4}",
            json!({ "method": "spotify_do", "parameters": ["like"] }),
            1000,
        );
        v["IcoPath"] = json!("app-spotify-playing.png");
        return vec![v];
    }
    if first.eq_ignore_ascii_case("add") {
        return spotify_add(rest);
    }
    let mut out = music(filter);
    if filter.trim().is_empty() {
        for (i, (title, sub, q)) in [
            ("like", "Like the playing song", "spotify like"),
            (
                "add <playlist>",
                "Add the playing song to a playlist",
                "spotify add ",
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let mut v = item(
                title,
                sub,
                json!({ "method": "Flow.Launcher.ChangeQuery", "parameters": [q, false], "dontHideAfterAction": true }),
                3990 - i as i64,
            );
            v["IcoPath"] = json!("app-spotify-playing.png");
            out.insert(0, v);
        }
        let mut song = item(
            "song <name>",
            "Search Spotify for a song",
            json!({ "method": "Flow.Launcher.ChangeQuery", "parameters": ["spotify song ", false], "dontHideAfterAction": true }),
            4000,
        );
        song["IcoPath"] = json!("app-spotify-playing.png");
        out.insert(0, song);
    }
    if filter.trim().is_empty() {
        let mut open = item(
            "Open Spotify",
            "Start or show the app",
            action("run", &["spotify", "", "link", "", "spotify:"]),
            5000,
        );
        open["IcoPath"] = json!("app-spotify-playing.png");
        out.insert(0, open);
    }
    out
}

/// Runs the search in WSL (no window), then shows `spotify results`.
fn spotify_search(text: &str) {
    use std::os::windows::process::CommandExt;
    let (distro, _, _) = index();
    let line = format!("~/.mico/scripts/m spotify search {}", sh_quote(text));
    let _ = std::process::Command::new("wsl.exe")
        .args(["-d", &distro, "--cd", "~", "--exec", "zsh", "-lc", &line])
        .creation_flags(CREATE_NO_WINDOW.0)
        .stdin(std::process::Stdio::null())
        .output();
    println!(
        "{}",
        json!({ "method": "Flow.Launcher.ChangeQuery", "parameters": ["spotify results", true] })
    );
}

/// `m spotify <params...>` in WSL without a window; its output (or error)
/// comes back as a Flow message.
fn spotify_do(params: &[String]) {
    use std::os::windows::process::CommandExt;
    let (distro, _, _) = index();
    let args: Vec<String> = params.iter().map(|a| sh_quote(a)).collect();
    let line = format!("~/.mico/scripts/m spotify {}", args.join(" "));
    let out = std::process::Command::new("wsl.exe")
        .args(["-d", &distro, "--cd", "~", "--exec", "zsh", "-lc", &line])
        .creation_flags(CREATE_NO_WINDOW.0)
        .stdin(std::process::Stdio::null())
        .output();
    let msg = match out {
        Ok(o) => {
            let text = String::from_utf8_lossy(&o.stdout).trim().to_string();
            let err = String::from_utf8_lossy(&o.stderr).trim().to_string();
            if text.is_empty() { err } else { text }
        }
        Err(e) => format!("couldn't run m spotify: {e}"),
    };
    let msg = msg.trim_start_matches("m spotify: ").to_string();
    println!(
        "{}",
        json!({ "method": "Flow.Launcher.ShowMsg", "parameters": ["Spotify", msg, "app-spotify-playing.png"] })
    );
}

/// Playlists you can edit (owned or collaborative); Enter adds the playing song.
fn spotify_add(filter: &str) -> Vec<Value> {
    let path = std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\playlists.json";
    let list: Vec<Value> = std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    let f = filter.to_lowercase();
    let out: Vec<Value> = list
        .iter()
        .filter(|p| p["editable"].as_bool().unwrap_or(false))
        .filter(|p| f.is_empty() || p["name"].as_str().unwrap_or("").to_lowercase().contains(&f))
        .enumerate()
        .map(|(i, p)| {
            let mut v = item(
                &format!("Add to {}", p["name"].as_str().unwrap_or("")),
                "Adds the playing song",
                json!({ "method": "spotify_do", "parameters": ["add", p["uri"].as_str().unwrap_or("")] }),
                1000 - i as i64,
            );
            v["IcoPath"] = json!("app-spotify-playing.png");
            v
        })
        .collect();
    if out.is_empty() {
        return vec![item(
            "No editable playlists match",
            "m spotify sync refreshes the list",
            Value::Null,
            0,
        )];
    }
    out
}

fn spotify_results() -> Vec<Value> {
    let path = std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\search.json";
    let v: Value = std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or(Value::Null);
    let tracks = v["tracks"].as_array().cloned().unwrap_or_default();
    if tracks.is_empty() {
        return vec![item(
            "No songs found",
            "spotify song <name or artist>",
            Value::Null,
            0,
        )];
    }
    let n = tracks.len() as i64;
    tracks
        .iter()
        .enumerate()
        .map(|(i, t)| {
            let s = |k: &str| t[k].as_str().unwrap_or("").to_string();
            let uri = s("uri");
            let mut r = item(
                &format!("{} \u{2014} {}", s("name"), s("artists")),
                &format!(
                    "{}  \u{b7}  Enter: play  \u{b7}  Shift+Enter: add to queue",
                    s("album")
                ),
                action(
                    "run",
                    &[
                        "spotify",
                        &format!("play-track {uri}"),
                        "sh",
                        "background",
                        "",
                    ],
                ),
                n - i as i64,
            );
            r["IcoPath"] = json!("app-spotify-playing.png");
            r["ContextData"] = json!(["track", uri]);
            r
        })
        .collect()
}

fn track_menu(data: &[String]) -> Vec<Value> {
    let uri = data.get(1).map(String::as_str).unwrap_or("");
    vec![
        item(
            "Add to queue",
            "Plays after the current song",
            action(
                "run",
                &["spotify", &format!("queue {uri}"), "sh", "background", ""],
            ),
            2,
        ),
        item(
            "Play now",
            "",
            action(
                "run",
                &[
                    "spotify",
                    &format!("play-track {uri}"),
                    "sh",
                    "background",
                    "",
                ],
            ),
            1,
        ),
    ]
}

/// Playlists cached by `m spotify sync` (%LOCALAPPDATA%\\mico\\playlists.json).
fn music(filter: &str) -> Vec<Value> {
    let path = std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\playlists.json";
    let list: Vec<Value> = std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default();
    if list.is_empty() {
        return vec![item(
            "Connect Spotify first",
            "Runs m spotify login (approve in the browser)",
            action("run", &["spotify", "login", "sh", "", ""]),
            0,
        )];
    }
    let f = filter.to_lowercase();
    list.iter()
        .enumerate()
        .filter(|(_, p)| {
            f.is_empty() || p["name"].as_str().unwrap_or("").to_lowercase().contains(&f)
        })
        .map(|(i, p)| {
            let name = p["name"].as_str().unwrap_or("");
            let uri = p["uri"].as_str().unwrap_or("");
            let mut sub = vec![p["owner"].as_str().unwrap_or("").to_string()];
            if let Some(n) = p["tracks"].as_u64() {
                sub.push(format!("{n} tracks"));
            }
            sub.push("Enter: play".into());
            let mut v = item(
                name,
                &sub.join("  \u{b7}  "),
                action(
                    "run",
                    &["spotify", &format!("play {uri}"), "sh", "background", ""],
                ),
                // Keep Spotify's order (most recently changed first).
                1000 - i as i64,
            );
            v["IcoPath"] = json!("app-spotify-playing.png");
            v
        })
        .collect()
}

fn ask_items(rest: &str) -> Vec<Value> {
    if rest.is_empty() {
        return vec![item(
            "Ask a quick question",
            "ask <question>  \u{b7}  Claude Haiku, answer shown here",
            Value::Null,
            0,
        )];
    }
    vec![item(
        &format!("Ask: {rest}"),
        "Enter: answer here in a few seconds (Claude Haiku)",
        json!({ "method": "ask", "parameters": [rest], "dontHideAfterAction": true }),
        2000,
    )]
}

fn answer_file() -> String {
    std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\answer.txt"
}

/// Flow waits on this: run `m ask` in WSL without a window, keep the reply,
/// then switch Flow to `m answer`, which shows it.
fn ask(question: &str) {
    use std::os::windows::process::CommandExt;
    let (distro, _, _) = index();
    let line = format!("~/.mico/scripts/m ask {}", sh_quote(question));
    let out = std::process::Command::new("wsl.exe")
        .args(["-d", &distro, "--cd", "~", "--exec", "zsh", "-lc", &line])
        .creation_flags(CREATE_NO_WINDOW.0)
        .stdin(std::process::Stdio::null())
        .output();
    let text = match out {
        Ok(o) => {
            let mut t = String::from_utf8_lossy(&o.stdout).trim().to_string();
            let err = String::from_utf8_lossy(&o.stderr).trim().to_string();
            if t.is_empty() {
                t = if err.is_empty() {
                    "(no answer)".into()
                } else {
                    err
                };
            }
            t
        }
        Err(e) => format!("couldn't run m ask: {e}"),
    };
    let _ = std::fs::write(answer_file(), format!("{question}\n{text}"));
    println!(
        "{}",
        json!({ "method": "Flow.Launcher.ChangeQuery", "parameters": [format!("{KEYWORD} answer"), true] })
    );
}

/// The last `m ask` reply, wrapped into lines; Enter copies all of it.
fn answer() -> Vec<Value> {
    let saved = std::fs::read_to_string(answer_file()).unwrap_or_default();
    let (question, text) = saved.split_once('\n').unwrap_or(("", ""));
    if text.is_empty() {
        return vec![item("No answer yet", "m ask <question>", Value::Null, 0)];
    }
    let copy =
        json!({ "method": "Flow.Launcher.CopyToClipboard", "parameters": [text, false, true] });
    let mut lines = Vec::new();
    for para in text.lines().filter(|l| !l.trim().is_empty()) {
        let mut cur = String::new();
        for word in para.split_whitespace() {
            if cur.chars().count() + word.chars().count() > 90 && !cur.is_empty() {
                lines.push(std::mem::take(&mut cur));
            }
            if !cur.is_empty() {
                cur.push(' ');
            }
            cur.push_str(word);
        }
        if !cur.is_empty() {
            lines.push(cur);
        }
    }
    let n = lines.len() as i64;
    lines
        .iter()
        .enumerate()
        .map(|(i, l)| {
            let sub = if i == 0 {
                format!("{question}  \u{b7}  Enter: copy the answer")
            } else {
                String::new()
            };
            item(l, &sub, copy.clone(), n - i as i64)
        })
        .collect()
}

fn player_menu(data: &[String]) -> Vec<Value> {
    let id = data.first().map(String::as_str).unwrap_or("");
    let title = data.get(1).map(String::as_str).unwrap_or("");
    vec![
        item(
            "Play / pause",
            "",
            action("run", &["player", "toggle", id, title]),
            4,
        ),
        item(
            "Next",
            "Skip to the next track",
            action("run", &["player", "next", id, title]),
            3,
        ),
        item(
            "Previous",
            "Back to the previous track",
            action("run", &["player", "previous", id, title]),
            2,
        ),
    ]
}

fn run_item(c: &Command, rest: &str, score: i64) -> Value {
    let title = if rest.is_empty() {
        c.name.clone()
    } else {
        format!("{} {rest}", c.name)
    };
    let sub = match (c.kind.as_str(), &c.url) {
        ("link", Some(url)) => format!("{}  ·  {}", c.desc, fill(url, rest)),
        _ if c.args.is_empty() => c.desc.clone(),
        _ => format!("{}  ·  {}", c.args, c.desc),
    };
    item(
        &title,
        &sub,
        action(
            "run",
            &[
                &c.name,
                rest,
                &c.kind,
                &c.run,
                c.url.as_deref().unwrap_or(""),
            ],
        ),
        score,
    )
}

fn item(title: &str, sub: &str, action: Value, score: i64) -> Value {
    json!({
        "Title": title,
        "SubTitle": sub,
        "IcoPath": ICON,
        "Score": score,
        "JsonRPCAction": action
    })
}

fn action(method: &str, params: &[&str]) -> Value {
    json!({ "method": method, "parameters": params })
}

/// Prefix beats substring beats subsequence; descriptions count for less.
fn fuzzy(q: &str, name: &str, desc: &str) -> Option<i64> {
    if q.is_empty() {
        return Some(0);
    }
    let (q, name, desc) = (q.to_lowercase(), name.to_lowercase(), desc.to_lowercase());
    if name.starts_with(&q) {
        return Some(300 - name.len() as i64);
    }
    if name.contains(&q) {
        return Some(200);
    }
    let mut chars = name.chars();
    if q.chars().all(|qc| chars.any(|nc| nc == qc)) {
        return Some(100);
    }
    desc.contains(&q).then_some(50)
}

/// [name, rest, kind, run, url]
fn run(p: &[String]) {
    let get = |i: usize| p.get(i).map(String::as_str).unwrap_or("");
    let (name, rest, kind, run, url) = (get(0), get(1), get(2), get(3), get(4));

    if name == "player" {
        // [player, action, app id, title]: straight to mediakey, no WSL.
        let exe = mediakey();
        spawn(&[&exe, "control", rest, kind, run], CREATE_NO_WINDOW);
        return;
    }

    if kind == "link" {
        let target = HSTRING::from(fill(url, rest));
        unsafe { ShellExecuteW(None, w!("open"), &target, None, None, SW_SHOWNORMAL) };
        return;
    }

    let (distro, _, _) = index();
    // Words split like a shell would, each quoted for zsh. The script path, not
    // `m`, so it works before the first `mico switch` puts `m` on PATH.
    let mut line = String::from("~/.mico/scripts/m ");
    if run != "background" {
        line.push_str("--wait ");
    }
    line.push_str(&sh_quote(name));
    for word in rest.split_whitespace() {
        line.push(' ');
        line.push_str(&sh_quote(word));
    }

    let argv = [
        "wsl.exe", "-d", &distro, "--cd", "~", "--exec", "zsh", "-lc", &line,
    ];
    let flags = if run == "background" {
        CREATE_NO_WINDOW
    } else {
        CREATE_NEW_CONSOLE
    };
    spawn(&argv, flags);
}

/// CreateProcess without inheriting handles: Flow reads our stdout to the end,
/// so a child holding it would hang the launcher, and a console child must get
/// its own console rather than Flow's pipes.
fn spawn(argv: &[&str], flags: PROCESS_CREATION_FLAGS) {
    let line = argv
        .iter()
        .map(|a| win_quote(a))
        .collect::<Vec<_>>()
        .join(" ");
    let mut wide: Vec<u16> = OsStr::new(&line).encode_wide().chain(Some(0)).collect();
    let si = STARTUPINFOW {
        cb: size_of::<STARTUPINFOW>() as u32,
        ..Default::default()
    };
    let mut pi = PROCESS_INFORMATION::default();
    unsafe {
        let _ = CreateProcessW(
            None,
            Some(PWSTR(wide.as_mut_ptr())),
            None,
            None,
            false,
            flags,
            None,
            None,
            &si,
            &mut pi,
        );
    }
}

fn fill(url: &str, rest: &str) -> String {
    url.replace("{q}", &urlencode(rest))
}

fn urlencode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

fn sh_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

/// Windows command-line quoting (the CommandLineToArgvW rules).
fn win_quote(s: &str) -> String {
    if !s.is_empty() && !s.contains([' ', '\t', '"']) {
        return s.to_string();
    }
    let mut out = String::from('"');
    let mut slashes = 0;
    for c in s.chars() {
        match c {
            '\\' => slashes += 1,
            '"' => {
                out.push_str(&"\\".repeat(slashes * 2 + 1));
                out.push('"');
                slashes = 0;
            }
            _ => {
                out.push_str(&"\\".repeat(slashes));
                out.push(c);
                slashes = 0;
            }
        }
    }
    out.push_str(&"\\".repeat(slashes * 2));
    out.push('"');
    out
}

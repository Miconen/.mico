//! The daemon: a localhost HTTP/1.0 server Caddy falls back to while a site's
//! upstream is down. It starts the site and answers with a page that refreshes
//! until Caddy can reach the real thing. Also the control API (`/_mico/...`).

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::caddy;
use crate::config;
use crate::registry::{self, Mode, Site};

unsafe extern "C" {
    fn kill(pid: i32, sig: i32) -> i32;
}
const SIGTERM: i32 = 15;
const SIGKILL: i32 = 9;

/// After a crash, wait this long before a visit restarts the site, so a page
/// stuck on refresh doesn't respawn a broken app every second.
const CRASH_COOLDOWN: Duration = Duration::from_secs(10);

struct Proc {
    child: Child,
    exited: Option<(Instant, ExitStatus)>,
}

type Procs = Arc<Mutex<HashMap<String, Proc>>>;

pub enum State {
    Up,
    Starting,
    Exited(ExitStatus, Duration),
    Stopped,
    /// Proxy site whose port isn't answering.
    Down,
}

impl State {
    fn label(&self) -> String {
        match self {
            State::Up => "up".into(),
            State::Starting => "starting".into(),
            State::Exited(st, _) => match st.code() {
                Some(c) => format!("exited({c})"),
                None => "killed".into(),
            },
            State::Stopped => "stopped".into(),
            State::Down => "down".into(),
        }
    }
}

pub fn port_open(port: u16) -> bool {
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    TcpStream::connect_timeout(&addr, Duration::from_millis(150)).is_ok()
}

fn state(procs: &Procs, site: &Site) -> State {
    let mut map = procs.lock().unwrap();
    let child_state = map.get_mut(&site.name).map(|p| {
        if p.exited.is_none()
            && let Ok(Some(st)) = p.child.try_wait()
        {
            p.exited = Some((Instant::now(), st));
        }
        p.exited
    });
    drop(map);
    if port_open(site.port) {
        return State::Up;
    }
    if site.is_proxy() {
        return State::Down;
    }
    match child_state {
        Some(None) => State::Starting,
        Some(Some((at, st))) => State::Exited(st, at.elapsed()),
        None => State::Stopped,
    }
}

fn spawn(site: &Site) -> io::Result<Child> {
    let log = config::log_path(&site.name);
    if let Some(dir) = log.parent() {
        fs::create_dir_all(dir)?;
    }
    let mut out = OpenOptions::new().create(true).append(true).open(&log)?;
    let cmd = site.cmd.replace("{port}", &site.app_port().to_string());
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    writeln!(
        out,
        "\n--- mico: start {} (unix {stamp}) port {} in {}: {cmd}",
        site.name,
        site.port,
        site.dir.display()
    )?;

    let mut command = match site.mode {
        Mode::Proxy => {
            return Err(io::Error::other(format!("{} is proxy-only", site.name)));
        }
        // Fixed: the app's own port, host network. A port that is already
        // answering never gets here (state() says Up), so a hand-started
        // instance is simply proxied to.
        Mode::Env | Mode::Fixed => {
            let mut c = Command::new("sh");
            c.arg("-c").arg(&cmd);
            c
        }
        Mode::Pasta(n) => {
            // Own netns per site, so two apps can both hardcode :8080. -T keeps
            // host loopback services (databases) reachable, except N itself,
            // which the host may already be using.
            let mut c = Command::new("pasta");
            c.args(["--config-net", "--quiet", "-t"])
                .arg(format!("{}:{n}", site.port))
                .arg("-T")
                .arg(format!("auto,~{n}"))
                .args(["-u", "none", "--", "sh", "-c"])
                // The command is PID 1 of a fresh PID namespace, where SIGTERM
                // without a handler is ignored. A trapping shell takes PID 1;
                // when it exits the kernel kills whatever is left inside.
                .arg(r#"trap 'exit 143' TERM INT; sh -c "$1" & wait"#)
                .arg("sh")
                .arg(&cmd);
            c
        }
    };
    command
        .current_dir(&site.dir)
        .env("PORT", site.app_port().to_string())
        .stdin(Stdio::null())
        .stdout(out.try_clone()?)
        .stderr(out)
        .process_group(0);
    command.spawn()
}

/// Start unless running. Ok(true) if it was started now.
fn ensure_started(procs: &Procs, site: &Site, force: bool) -> io::Result<bool> {
    if site.is_proxy() {
        return Ok(false);
    }
    // Serialise starts: a phone's parallel requests must not spawn twice.
    static START: Mutex<()> = Mutex::new(());
    let _guard = START.lock().unwrap();
    match state(procs, site) {
        State::Up | State::Starting => Ok(false),
        State::Exited(_, ago) if !force && ago < CRASH_COOLDOWN => Ok(false),
        _ => {
            let child = spawn(site)?;
            eprintln!("mico-waker: started {} (pid {})", site.name, child.id());
            procs.lock().unwrap().insert(
                site.name.clone(),
                Proc {
                    child,
                    exited: None,
                },
            );
            Ok(true)
        }
    }
}

fn stop(procs: &Procs, name: &str) -> bool {
    let Some(mut p) = procs.lock().unwrap().remove(name) else {
        return false;
    };
    // The whole group, not just the leader: `sh -c` and the app's own
    // children (npm -> node -> esbuild) must go too.
    let pgid = p.child.id() as i32;
    let group_alive = || unsafe { kill(-pgid, 0) } == 0;
    unsafe { kill(-pgid, SIGTERM) };
    for _ in 0..50 {
        let _ = p.child.try_wait();
        if !group_alive() {
            return true;
        }
        thread::sleep(Duration::from_millis(100));
    }
    unsafe { kill(-pgid, SIGKILL) };
    let _ = p.child.wait();
    true
}

// --- HTTP ---------------------------------------------------------------

struct Request {
    method: String,
    path: String,
    host: String,
    forwarded: bool,
}

fn read_request(stream: &TcpStream) -> Option<Request> {
    let mut reader = BufReader::new(stream.take(16 * 1024));
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    let mut parts = line.split_whitespace();
    let method = parts.next()?.to_string();
    let path = parts.next()?.to_string();
    let (mut host, mut forwarded) = (String::new(), false);
    loop {
        line.clear();
        if reader.read_line(&mut line).ok()? == 0 {
            break;
        }
        let l = line.trim_end();
        if l.is_empty() {
            break;
        }
        if let Some((k, v)) = l.split_once(':') {
            let k = k.trim().to_ascii_lowercase();
            if k == "host" {
                host = v.trim().to_ascii_lowercase();
            } else if k == "x-forwarded-for" || k == "forwarded" {
                forwarded = true;
            }
        }
    }
    Some(Request {
        method,
        path,
        host,
        forwarded,
    })
}

fn respond(mut stream: &TcpStream, status: &str, ctype: &str, body: &str, extra: &str) {
    let _ = write!(
        stream,
        "HTTP/1.0 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\n\
         Cache-Control: no-store\r\nConnection: close\r\n{extra}\r\n{body}",
        body.len()
    );
    let _ = stream.flush();
    let _ = stream.shutdown(Shutdown::Write);
}

fn esc(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

fn log_tail(name: &str, lines: usize) -> String {
    let Ok(mut f) = File::open(config::log_path(name)) else {
        return String::new();
    };
    let mut buf = String::new();
    let _ = f.read_to_string(&mut buf);
    let all: Vec<&str> = buf.lines().collect();
    all[all.len().saturating_sub(lines)..].join("\n")
}

fn page(title: &str, refresh: bool, body: &str) -> String {
    format!(
        "<!doctype html><html><head><meta charset=utf-8>\
         <meta name=viewport content=\"width=device-width,initial-scale=1\">{}\
         <title>{}</title><style>\
         body{{font:16px/1.5 system-ui,sans-serif;background:#1e1e2e;color:#cdd6f4;\
         margin:0;padding:2rem 1.25rem;max-width:44rem}}\
         a{{color:#89b4fa}}h1{{font-size:1.3rem;font-weight:600}}\
         pre{{background:#11111b;padding:.75rem;border-radius:6px;overflow-x:auto;\
         font-size:12px;white-space:pre-wrap}}td{{padding:.2rem 1rem .2rem 0}}\
         .dim{{color:#7f849c}}</style></head><body>{body}</body></html>",
        if refresh {
            "<meta http-equiv=refresh content=1>"
        } else {
            ""
        },
        esc(title)
    )
}

fn site_page(procs: &Procs, site: &Site) -> (String, String) {
    let name = esc(&site.name);
    if site.is_proxy() {
        // Not ours to start. Keep checking, so the page turns into the site
        // as soon as the user starts it.
        let up = port_open(site.port);
        return (
            "502 Bad Gateway".into(),
            page(
                &site.name,
                true,
                &format!(
                    "<h1>{name} is {} (proxy to :{port})</h1><p class=dim>mico only \
                     forwards this name; start it yourself. This page retries.</p>",
                    if up {
                        "answering errors"
                    } else {
                        "not running"
                    },
                    port = site.port
                ),
            ),
        );
    }
    let started = ensure_started(procs, site, false);
    let tail = esc(&log_tail(&site.name, 12));
    match (started, state(procs, site)) {
        (Err(e), _) => (
            "500 Internal Server Error".into(),
            page(
                &site.name,
                false,
                &format!(
                    "<h1>could not start {name}</h1><pre>{}</pre>",
                    esc(&e.to_string())
                ),
            ),
        ),
        (_, State::Exited(st, ago)) => {
            let wait = CRASH_COOLDOWN.saturating_sub(ago).as_secs() + 1;
            (
                "502 Bad Gateway".into(),
                page(
                    &site.name,
                    false,
                    &format!(
                        "<h1>{name} {}</h1><p class=dim>Reload in {wait}s to try again, \
                         or <code>mico subdomain logs {name}</code>.</p><pre>{tail}</pre>",
                        esc(&State::Exited(st, ago).label())
                    ),
                ),
            )
        }
        // Up: Caddy raced us; the refresh lands on the real site.
        _ => (
            "503 Service Unavailable".into(),
            page(
                &format!("starting {}", site.name),
                true,
                &format!("<h1>starting {name}…</h1><pre>{tail}</pre>"),
            ),
        ),
    }
}

fn index_page(procs: &Procs, host: &str) -> String {
    let mut rows = String::new();
    for s in registry::load() {
        rows.push_str(&format!(
            "<tr><td><a href=\"{url}\">{name}</a></td><td class=dim>{st}</td></tr>",
            url = esc(&config::url(&s.name)),
            name = esc(&s.name),
            st = state(procs, &s).label()
        ));
    }
    if rows.is_empty() {
        rows = "<tr><td class=dim>none yet: <code>mico subdomain add &lt;name&gt; -- &lt;cmd&gt;</code></td></tr>".into();
    }
    page(
        "mico sites",
        false,
        &format!(
            "<h1>no site at {}</h1><table>{rows}</table>",
            esc(if host.is_empty() {
                "this address"
            } else {
                host
            })
        ),
    )
}

fn control(procs: &Procs, req: &Request) -> (&'static str, String) {
    let path = req.path.trim_start_matches("/_mico/");
    let (verb, name) = path.split_once('/').unwrap_or((path, ""));
    let post = req.method == "POST";
    match (verb, post) {
        ("ls", _) => {
            let mut out = String::new();
            for s in registry::load() {
                out.push_str(&format!("{}\t{}\n", s.name, state(procs, &s).label()));
            }
            ("200 OK", out)
        }
        ("start", true) => match registry::find(name) {
            None => ("404 Not Found", format!("no site {name}\n")),
            Some(s) if s.is_proxy() => (
                "409 Conflict",
                format!("{name} is proxy-only (:{}); start it yourself\n", s.port),
            ),
            Some(s) => match ensure_started(procs, &s, true) {
                Ok(true) => ("200 OK", format!("started {name}\n")),
                Ok(false) => ("200 OK", format!("{name} already running\n")),
                Err(e) => ("500 Internal Server Error", format!("{e}\n")),
            },
        },
        ("stop", true) if registry::find(name).is_some_and(|s| s.is_proxy()) => (
            "409 Conflict",
            format!("{name} is proxy-only; stop it yourself\n"),
        ),
        ("stop", true) => {
            if stop(procs, name) {
                ("200 OK", format!("stopped {name}\n"))
            } else {
                ("200 OK", format!("{name} was not started by mico\n"))
            }
        }
        _ => ("404 Not Found", "unknown control request\n".into()),
    }
}

fn is_local_host(host: &str) -> bool {
    let h = host.rsplit_once(':').map_or(host, |(h, _)| h);
    matches!(h, "127.0.0.1" | "localhost" | "[::1]")
}

fn handle(procs: &Procs, stream: TcpStream) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let Some(req) = read_request(&stream) else {
        return;
    };

    // Control only from this machine directly, never via Caddy (which sets
    // X-Forwarded-For and keeps the LAN Host header).
    if req.path.starts_with("/_mico/") && !req.forwarded && is_local_host(&req.host) {
        let (status, body) = control(procs, &req);
        return respond(&stream, status, "text/plain; charset=utf-8", &body, "");
    }

    let host = req
        .host
        .rsplit_once(':')
        .map_or(req.host.as_str(), |(h, p)| {
            if p.bytes().all(|b| b.is_ascii_digit()) {
                h
            } else {
                &req.host
            }
        });
    let suffix = format!(".{}", config::domain());
    let site = host.strip_suffix(&suffix).and_then(registry::find);
    match site {
        Some(s) => {
            let (status, body) = site_page(procs, &s);
            respond(
                &stream,
                &status,
                "text/html; charset=utf-8",
                &body,
                "Retry-After: 1\r\n",
            );
        }
        None => respond(
            &stream,
            "404 Not Found",
            "text/html; charset=utf-8",
            &index_page(procs, host),
            "",
        ),
    }
}

pub fn serve() -> io::Result<()> {
    // Caddy needs a config before its first start; keep it in step.
    caddy::write(&registry::load())?;
    let addr = SocketAddr::from(([127, 0, 0, 1], config::waker_port()));
    let listener = TcpListener::bind(addr)?;
    eprintln!(
        "mico-waker: listening on {addr}, sites at *.{} (registry {})",
        config::domain(),
        config::registry_path().display()
    );
    let procs: Procs = Arc::default();
    for stream in listener.incoming() {
        let Ok(stream) = stream else { continue };
        let procs = Arc::clone(&procs);
        thread::spawn(move || handle(&procs, stream));
    }
    Ok(())
}

//! mico-waker: on-demand local dev sites at http://<name>.<domain>.
//!
//! Caddy proxies each site to its fixed port; while that port is down it falls
//! back to `mico-waker serve`, which starts the site and shows a page that
//! refreshes until it is up. `mico subdomain` is the front end.

mod caddy;
mod config;
mod registry;
mod server;

use std::env;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use registry::{Mode, Site};

const USAGE: &str = "\
mico-waker - on-demand local sites at https://<name>.<domain>

  add <name> [--port N] [--dir D] -- <cmd...>   register (dir: cwd)
  add <name> --fixed P [--dir D] -- <cmd...>    app keeps its own :P (host network)
  add <name> --proxy P                          just route to :P, run it yourself
  rm <name>                                     stop and unregister
  ls                                            sites, state, URL
  start <name>                                  start now
  stop <name>                                   stop (kills its process group)
  logpath <name>                                print its log file
  serve                                         the daemon (systemd runs it)
  caddyfile                                     write the Caddyfile, print its path

The command gets PORT=<assigned> and `{port}` substituted. With --port N the
app keeps its hardcoded port N inside its own network namespace (pasta), and
the assigned port maps to it. --fixed P starts it on visit like the default,
unless :P already answers (then that is used). --proxy sites are never
started or stopped.";

fn die(msg: impl std::fmt::Display) -> ExitCode {
    eprintln!("mico-waker: {msg}");
    ExitCode::FAILURE
}

/// POST/GET to the daemon's control API. None if the daemon is down.
fn api(method: &str, path: &str) -> Option<(u16, String)> {
    let addr = SocketAddr::from(([127, 0, 0, 1], config::waker_port()));
    let mut s = TcpStream::connect_timeout(&addr, Duration::from_millis(500)).ok()?;
    s.set_read_timeout(Some(Duration::from_secs(15))).ok()?;
    write!(
        s,
        "{method} /_mico/{path} HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n"
    )
    .ok()?;
    let mut buf = String::new();
    s.read_to_string(&mut buf).ok()?;
    let (head, body) = buf.split_once("\r\n\r\n")?;
    let code = head.split_whitespace().nth(1)?.parse().ok()?;
    Some((code, body.to_string()))
}

fn need_daemon() -> ExitCode {
    die("daemon not reachable - systemctl --user status mico-waker")
}

/// Join argv back into one shell string, quoting only where needed.
fn shell_join(args: &[String]) -> String {
    if let [one] = args {
        return one.clone();
    }
    args.iter()
        .map(|a| {
            let safe = !a.is_empty()
                && a.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_./:=,@%+{}".contains(&b));
            if safe {
                a.clone()
            } else {
                format!("'{}'", a.replace('\'', r"'\''"))
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

const ADD_USAGE: &str =
    "usage: add <name> [--port N | --fixed P] [--dir D] -- <cmd...>  |  add <name> --proxy P";

fn cmd_add(args: &[String]) -> ExitCode {
    let mut name = None;
    let mut port = None;
    let mut proxy = None;
    let mut fixed = None;
    let mut dir = None;
    let mut cmd = Vec::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--" => {
                cmd = it.by_ref().cloned().collect();
                break;
            }
            flag @ ("--port" | "--proxy" | "--fixed") => {
                match (flag, it.next().and_then(|v| v.parse::<u16>().ok())) {
                    ("--port", Some(p)) => port = Some(p),
                    ("--proxy", Some(p)) => proxy = Some(p),
                    (_, Some(p)) => fixed = Some(p),
                    (_, None) => return die(format!("{flag} needs a port number")),
                }
            }
            "--dir" => match it.next() {
                Some(d) => dir = Some(PathBuf::from(d)),
                None => return die("--dir needs a path"),
            },
            s if s.starts_with('-') => return die(format!("unknown flag {s}")),
            s if name.is_none() => name = Some(s.to_string()),
            s => return die(format!("unexpected {s} (put the command after --)")),
        }
    }
    let Some(name) = name else {
        return die(ADD_USAGE);
    };
    if !registry::valid_name(&name) {
        return die(format!("bad name {name:?}: use a-z, 0-9 and -"));
    }
    if proxy.is_some() && (port.is_some() || fixed.is_some() || !cmd.is_empty()) {
        return die("--proxy takes no command, --port or --fixed: you run it yourself");
    }
    if port.is_some() && fixed.is_some() {
        return die("--port (own namespace) and --fixed (host network) don't mix");
    }
    let mut sites = registry::load();
    let existing = sites.iter().position(|s| s.name == name);
    let old = existing.map(|i| sites[i].clone());
    let others: Vec<Site> = sites.iter().filter(|s| s.name != name).cloned().collect();

    let cmd = shell_join(&cmd);
    if cmd.contains(['\t', '\n']) {
        return die("command can't contain tabs or newlines");
    }
    let cwd = env::current_dir().unwrap_or_else(|_| PathBuf::from("."));
    let dir = dir
        .map(|d| cwd.join(d))
        .or_else(|| old.as_ref().map(|o| o.dir.clone()))
        .unwrap_or(cwd);

    let site = if let Some(p) = proxy {
        if let Some(o) = others.iter().find(|s| s.port == p) {
            return die(format!(":{p} is already {}'s port", o.name));
        }
        Site {
            name: name.clone(),
            dir,
            mode: Mode::Proxy,
            port: p,
            cmd: String::new(),
        }
    } else {
        let old = old.as_ref().filter(|o| !o.is_proxy());
        let cmd = match (cmd.is_empty(), old) {
            (false, _) => cmd,
            (true, Some(o)) => o.cmd.clone(),
            (true, None) => return die(ADD_USAGE),
        };
        // Env and pasta sites keep the port mico assigned them; fixed and
        // proxy ports are the app's own, so leaving those modes gets a new one.
        let assigned = old
            .filter(|o| matches!(o.mode, Mode::Env | Mode::Pasta(_)))
            .map_or_else(|| registry::free_port(&others), |o| o.port);
        let (mode, port) = match (fixed, port) {
            (Some(p), _) => (Mode::Fixed, p),
            (None, Some(n)) => (Mode::Pasta(n), assigned),
            (None, None) => old.map_or((Mode::Env, assigned), |o| (o.mode.clone(), o.port)),
        };
        if mode == Mode::Fixed
            && let Some(o) = others.iter().find(|s| s.port == port)
        {
            eprintln!(
                "warning: {} also uses :{port}; only one of them can run at a time",
                o.name
            );
        }
        Site {
            name: name.clone(),
            dir,
            mode,
            port,
            cmd,
        }
    };
    let dir = match site.dir.canonicalize() {
        Ok(d) => d,
        Err(e) => return die(format!("{}: {e}", site.dir.display())),
    };
    let site = Site { dir, ..site };
    let line = format!(
        "{} {} -> 127.0.0.1:{}{}",
        if existing.is_some() {
            "updated"
        } else {
            "added"
        },
        config::url(&site.name),
        site.port,
        match site.mode {
            Mode::Pasta(n) => format!(" (app's :{n} via pasta)"),
            Mode::Proxy => " (proxy only: start it yourself)".into(),
            Mode::Fixed => " (app's own port, host network)".into(),
            Mode::Env => String::new(),
        }
    );
    match existing {
        Some(i) => sites[i] = site,
        None => sites.push(site),
    }
    if let Err(e) = registry::save(&sites).and_then(|()| caddy::sync(&sites)) {
        return die(e);
    }
    println!("{line}");
    warn_tls();
    ExitCode::SUCCESS
}

/// Without a token Caddy can't get a certificate, so nothing loads.
fn warn_tls() {
    if let Some(problem) = config::tls_problem() {
        eprintln!("warning: {problem}");
    }
}

fn cmd_rm(name: &str) -> ExitCode {
    let mut sites = registry::load();
    let before = sites.len();
    sites.retain(|s| s.name != name);
    if sites.len() == before {
        return die(format!("no site {name}"));
    }
    if !registry::find(name).is_some_and(|s| s.is_proxy()) {
        let _ = api("POST", &format!("stop/{name}"));
    }
    if let Err(e) = registry::save(&sites).and_then(|()| caddy::sync(&sites)) {
        return die(e);
    }
    println!("removed {name}");
    ExitCode::SUCCESS
}

fn cmd_ls() -> ExitCode {
    let sites = registry::load();
    if sites.is_empty() {
        println!("no sites - mico subdomain add <name> -- <cmd>");
        return ExitCode::SUCCESS;
    }
    let states = api("GET", "ls").map(|(_, body)| body).unwrap_or_default();
    let state_of = |s: &Site| {
        states
            .lines()
            .find_map(|l| l.strip_prefix(&format!("{}\t", s.name)))
            .map(str::to_string)
            .unwrap_or_else(|| {
                // Daemon down: the port is all we can see.
                if server::port_open(s.port) {
                    "up"
                } else if s.is_proxy() {
                    "down"
                } else {
                    "stopped"
                }
                .into()
            })
    };
    let w = sites.iter().map(|s| s.name.len()).max().unwrap_or(4);
    for s in &sites {
        println!(
            "{:w$}  {:9}  {:10}  {:5}  {}  {}  ({})",
            s.name,
            state_of(s),
            s.mode_str(),
            s.port,
            config::url(&s.name),
            if s.is_proxy() { "-" } else { &s.cmd },
            s.dir.display()
        );
    }
    if states.is_empty() {
        eprintln!("(daemon not reachable; states are port probes only)");
    }
    warn_tls();
    ExitCode::SUCCESS
}

fn cmd_control(verb: &str, name: &str) -> ExitCode {
    match registry::find(name) {
        None => return die(format!("no site {name}")),
        Some(s) if s.is_proxy() => {
            return die(format!(
                "{name} is proxy-only (routes to :{}); {verb} it yourself",
                s.port
            ));
        }
        Some(_) => {}
    }
    match api("POST", &format!("{verb}/{name}")) {
        Some((200, body)) => {
            print!("{body}");
            if verb == "start" {
                println!("{}", config::url(name));
            }
            ExitCode::SUCCESS
        }
        Some((_, body)) => die(body.trim()),
        None => need_daemon(),
    }
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let name_arg = || args.get(1).map(String::as_str);
    match args.first().map(String::as_str) {
        Some("add") => cmd_add(&args[1..]),
        Some("ls" | "list") => cmd_ls(),
        Some(verb @ ("rm" | "start" | "stop" | "logpath")) => {
            let Some(name) = name_arg() else {
                return die(format!("usage: {verb} <name>"));
            };
            match verb {
                "rm" => cmd_rm(name),
                "logpath" => match registry::find(name) {
                    Some(s) if s.is_proxy() => {
                        die(format!("{name} is proxy-only: mico has no log for it"))
                    }
                    _ => {
                        println!("{}", config::log_path(name).display());
                        ExitCode::SUCCESS
                    }
                },
                _ => cmd_control(verb, name),
            }
        }
        Some("serve") => match server::serve() {
            Ok(()) => ExitCode::SUCCESS,
            Err(e) => die(e),
        },
        // mico-caddy's ExecStartPre. Exit 78 (EX_CONFIG) without a token: the
        // unit has RestartPreventExitStatus=78, so it fails once, clearly,
        // instead of retrying forever.
        Some("caddyfile") => match caddy::write(&registry::load()) {
            Ok(()) => match config::tls_problem() {
                Some(problem) => {
                    eprintln!("mico-waker: {problem}");
                    ExitCode::from(78)
                }
                None => {
                    println!("{}", config::caddyfile_path().display());
                    ExitCode::SUCCESS
                }
            },
            Err(e) => die(e),
        },
        None | Some("-h" | "--help" | "help") => {
            println!("{USAGE}");
            ExitCode::SUCCESS
        }
        Some(other) => die(format!("unknown command {other}\n\n{USAGE}")),
    }
}

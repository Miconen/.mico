//! ~/.config/mico/sites.tsv: name, dir, mode, port, command.
//!
//! mode is `env` (the app reads $PORT / `{port}`), `pasta:<N>` (the app
//! hardcodes N; it runs in its own network namespace, N mapped to `port`) or
//! `proxy` (something the user runs on `port` themselves; no command) or
//! `fixed` (the app hardcodes `port` and runs in the host network; started on
//! visit like `env`, unless something already listens there).

use std::fs;
use std::io;
use std::path::PathBuf;

use crate::config;

#[derive(Clone, Debug, PartialEq)]
pub enum Mode {
    Env,
    Pasta(u16),
    Proxy,
    Fixed,
}

#[derive(Clone, Debug)]
pub struct Site {
    pub name: String,
    pub dir: PathBuf,
    pub mode: Mode,
    pub port: u16,
    pub cmd: String,
}

impl Site {
    /// Port the app itself binds: the assigned one, or its hardcoded one.
    pub fn app_port(&self) -> u16 {
        match self.mode {
            Mode::Env | Mode::Proxy | Mode::Fixed => self.port,
            Mode::Pasta(n) => n,
        }
    }

    pub fn mode_str(&self) -> String {
        match self.mode {
            Mode::Env => "env".into(),
            Mode::Pasta(n) => format!("pasta:{n}"),
            Mode::Proxy => "proxy".into(),
            Mode::Fixed => "fixed".into(),
        }
    }

    pub fn is_proxy(&self) -> bool {
        self.mode == Mode::Proxy
    }
}

pub fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 63
        && !name.starts_with('-')
        && !name.ends_with('-')
        && name
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

fn parse_line(line: &str) -> Option<Site> {
    let mut f = line.splitn(5, '\t');
    let name = f.next()?.to_string();
    let dir = PathBuf::from(f.next()?);
    let mode = match f.next()? {
        "env" => Mode::Env,
        "proxy" => Mode::Proxy,
        "fixed" => Mode::Fixed,
        m => Mode::Pasta(m.strip_prefix("pasta:")?.parse().ok()?),
    };
    let port = f.next()?.parse().ok()?;
    let cmd = f.next().unwrap_or("").to_string();
    valid_name(&name).then_some(Site {
        name,
        dir,
        mode,
        port,
        cmd,
    })
}

pub fn load() -> Vec<Site> {
    let Ok(text) = fs::read_to_string(config::registry_path()) else {
        return Vec::new();
    };
    text.lines()
        .filter(|l| !l.trim().is_empty() && !l.starts_with('#'))
        .filter_map(|l| {
            let site = parse_line(l);
            if site.is_none() {
                eprintln!("mico-waker: skipping bad registry line: {l}");
            }
            site
        })
        .collect()
}

pub fn save(sites: &[Site]) -> io::Result<()> {
    let path = config::registry_path();
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let mut out = String::from("# name\tdir\tmode\tport\tcommand  (managed by `mico subdomain`)\n");
    for s in sites {
        out.push_str(&format!(
            "{}\t{}\t{}\t{}\t{}\n",
            s.name,
            s.dir.display(),
            s.mode_str(),
            s.port,
            s.cmd
        ));
    }
    // Per-process temp name: the daemon and the CLI may write at once.
    let tmp = path.with_extension(format!("tsv.tmp.{}", std::process::id()));
    fs::write(&tmp, out)?;
    fs::rename(tmp, path)
}

pub fn find(name: &str) -> Option<Site> {
    load().into_iter().find(|s| s.name == name)
}

/// Lowest port from FIRST_PORT up that no other site holds.
pub fn free_port(sites: &[Site]) -> u16 {
    (config::FIRST_PORT..u16::MAX)
        .find(|p| sites.iter().all(|s| s.port != *p))
        .expect("ran out of ports")
}

//! Paths and settings, all overridable from the environment.

use std::env;
use std::path::PathBuf;

/// Sites live at `<name>.<DOMAIN>`. The Nix module sets MICO_SITES_DOMAIN;
/// this fallback only matters when the binary runs outside it.
pub const DEFAULT_DOMAIN: &str = "lan.miconen.dev";
pub const FIRST_PORT: u16 = 18000;

fn var(key: &str) -> Option<String> {
    env::var(key).ok().filter(|v| !v.is_empty())
}

fn home() -> PathBuf {
    PathBuf::from(var("HOME").unwrap_or_else(|| "/".into()))
}

pub fn domain() -> String {
    var("MICO_SITES_DOMAIN")
        .unwrap_or_else(|| DEFAULT_DOMAIN.into())
        .trim_matches('.')
        .to_ascii_lowercase()
}

/// Ports Caddy listens on: 80 only redirects, 443 serves the sites.
pub fn http_port() -> u16 {
    var("MICO_SITES_HTTP_PORT")
        .and_then(|v| v.parse().ok())
        .unwrap_or(80)
}

pub fn https_port() -> u16 {
    var("MICO_SITES_HTTPS_PORT")
        .and_then(|v| v.parse().ok())
        .unwrap_or(443)
}

/// `cloudflare` (wildcard cert via DNS-01, the default) or `internal`
/// (Caddy's own CA; for testing without a token).
pub fn tls_mode() -> String {
    var("MICO_SITES_TLS").unwrap_or_else(|| "cloudflare".into())
}

/// Holds CLOUDFLARE_API_TOKEN=...; mico-caddy loads it as an EnvironmentFile.
pub fn cloudflare_env_path() -> PathBuf {
    config_dir().join("cloudflare.env")
}

/// Why Caddy can't get a certificate, if it can't: the token file is missing
/// or has no token in it.
pub fn tls_problem() -> Option<String> {
    if tls_mode() != "cloudflare" {
        return None;
    }
    let path = cloudflare_env_path();
    let has_token = std::fs::read_to_string(&path).is_ok_and(|t| {
        t.lines().any(|l| {
            l.trim()
                .strip_prefix("CLOUDFLARE_API_TOKEN=")
                .is_some_and(|v| !v.trim().trim_matches(['"', '\'']).is_empty())
        })
    });
    (!has_token).then(|| {
        format!(
            "no Cloudflare token: put CLOUDFLARE_API_TOKEN=<token> in {} \
             (token permission Zone > DNS > Edit for the zone), then \
             systemctl --user restart mico-caddy",
            path.display()
        )
    })
}

/// Port this daemon listens on, on 127.0.0.1.
pub fn waker_port() -> u16 {
    var("MICO_WAKER_PORT")
        .and_then(|v| v.parse().ok())
        .unwrap_or(2020)
}

pub fn caddy_admin() -> String {
    var("MICO_CADDY_ADMIN").unwrap_or_else(|| "localhost:2019".into())
}

pub fn config_dir() -> PathBuf {
    var("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".config"))
        .join("mico")
}

pub fn state_dir() -> PathBuf {
    var("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".local/state"))
        .join("mico")
}

pub fn registry_path() -> PathBuf {
    config_dir().join("sites.tsv")
}

pub fn caddyfile_path() -> PathBuf {
    state_dir().join("Caddyfile")
}

pub fn log_path(name: &str) -> PathBuf {
    state_dir().join("sites").join(format!("{name}.log"))
}

pub fn url(name: &str) -> String {
    match https_port() {
        443 => format!("https://{name}.{}/", domain()),
        p => format!("https://{name}.{}:{p}/", domain()),
    }
}

//! Today's GeoGuessr daily challenge among my friends: the friends version
//! of ~/code/geoguessr-daily-challenge-recap's club endpoint (same response).
//! GeoGuessr has no public API; these are the site's own calls, authenticated
//! with the `_ncfa` session cookie: GEOGUESSR_NCFA from the environment, else from
//! %LOCALAPPDATA%\mico\.env, which `mico windows` copies from the
//! git-ignored windows/.env.local.
//! Requests go through Windows' own curl.exe, so mico-stats needs no TLS stack.
//!
//!   today()    {"date", "token", "endTime", "me", "played", "entries": [
//!               {"rank", "nick", "score", "time", "distance", "streak",
//!                "medal", "country", "me"}]}
//!              or {"error": "no-cookie" | "expired" | "..."}
//!              One request (the popup, on open); reused if under a minute old.
//!   summary()  {"played", "count"} or {"error"}: the bar's reminder icon.
//!
//! Being polite to the API: every bar (one per monitor) runs its own
//! mico-stats, so they share one cache file, %LOCALAPPDATA%\mico\geoguessr.json,
//! and a lock so only one of them fetches. summary() fetches at most every
//! 15 min, and not at all once today's daily is played (until the next one,
//! at midnight UTC). My user id is looked up once and kept there too.

use std::os::windows::process::CommandExt;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use crate::CREATE_NO_WINDOW;

/// How often `--watch` reads the cache. Cheap: it only fetches when the cache
/// says to.
pub const REFRESH: Duration = Duration::from_secs(60);
/// The bar's reminder: how stale the cache may get before it fetches again.
const BAR_MAX_AGE: u64 = 15 * 60;
/// The popup: shows the cache instead of fetching if it's this fresh.
const POPUP_MAX_AGE: u64 = 60;

const CURL: &str = r"C:\Windows\System32\curl.exe";
const API: &str = "https://www.geoguessr.com/api/v3";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36";

pub fn summary() -> Value {
    let cache = read_cache();
    let t = &cache["today"];
    let done = t["date"].as_str() == Some(&utc_date()) && t["played"] == true;
    let t = if done || age(&cache) < BAR_MAX_AGE { t.clone() } else { refresh(cache) };
    if t.is_null() {
        return Value::Null;
    }
    if t.get("error").is_some() {
        return json!({ "error": t["error"] });
    }
    json!({
        "played": t["played"],
        "count": t["entries"].as_array().map_or(0, Vec::len),
    })
}

pub fn today() -> Value {
    let cache = read_cache();
    if age(&cache) < POPUP_MAX_AGE && cache["today"]["date"].as_str() == Some(&utc_date()) {
        return cache["today"].clone();
    }
    refresh(cache)
}

/// Fetches, unless another mico-stats is fetching right now (then: whatever
/// the cache has). Writes the cache either way it ends, errors included, so a
/// failure isn't retried by every bar at once.
fn refresh(mut cache: Value) -> Value {
    let Some(_lock) = Lock::take() else {
        return cache["today"].clone();
    };
    let Some(ncfa) = cookie() else {
        // Nothing asked of GeoGuessr; no need to cache.
        return json!({ "error": "no-cookie" });
    };
    let who = cookie_id(&ncfa);
    let mut me = (cache["who"].as_str() == Some(&who))
        .then(|| cache["meId"].as_str().map(String::from))
        .flatten();
    let t = fetch(&ncfa, &mut me);
    cache["today"] = t.clone();
    cache["fetched"] = json!(now());
    cache["who"] = json!(who);
    cache["meId"] = json!(me);
    write_cache(&cache);
    t
}

fn fetch(ncfa: &str, me: &mut Option<String>) -> Value {
    let date = utc_date();
    let lb = match get(ncfa, &format!("{API}/challenges/daily-challenges/leaderboard/friends?dateStr={date}")) {
        Ok(v) => v,
        Err(e) => return json!({ "date": date, "error": e }),
    };
    // Who "me" is, to mark my row and know whether I've played. Asked once
    // per cookie. Optional: without it the list still shows.
    if me.is_none() {
        *me = get(ncfa, &format!("{API}/profiles"))
            .ok()
            .and_then(|p| p["user"]["id"].as_str().map(String::from));
    }
    let entries: Vec<Value> = lb["entries"]
        .as_array()
        .map(|a| a.as_slice())
        .unwrap_or_default()
        .iter()
        .map(|e| {
            json!({
                "rank": e["rank"],
                "nick": e["nick"],
                "score": e["totalScore"],
                "time": e["totalTime"],
                "distance": e["totalDistance"],
                "streak": e["currentStreak"],
                "medal": e["medal"],
                "country": e["countryCode"],
                "me": me.is_some() && e["userId"].as_str() == me.as_deref(),
            })
        })
        .collect();
    let played = me.as_ref().map(|_| entries.iter().any(|e| e["me"] == true));
    json!({
        "date": date,
        "token": lb["token"],
        "endTime": lb["endTime"],
        "me": me.is_some(),
        "played": played,
        "entries": entries,
    })
}

// ---- cache -------------------------------------------------------------------

fn dir() -> String {
    std::env::var("LOCALAPPDATA").unwrap_or_default() + r"\mico"
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

/// Seconds since the last fetch; huge when there's none.
fn age(cache: &Value) -> u64 {
    cache["fetched"].as_u64().map_or(u64::MAX, |t| now().saturating_sub(t))
}

fn read_cache() -> Value {
    std::fs::read_to_string(dir() + r"\geoguessr.json")
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!({}))
}

/// Written whole to a temp file and renamed, so a reader never sees half.
fn write_cache(cache: &Value) {
    let tmp = dir() + r"\geoguessr.json.tmp";
    if std::fs::write(&tmp, cache.to_string()).is_ok() {
        let _ = std::fs::rename(&tmp, dir() + r"\geoguessr.json");
    }
}

/// Which cookie the saved user id belongs to (a hash, not the cookie), so a
/// new account's cookie looks itself up again.
fn cookie_id(ncfa: &str) -> String {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    ncfa.hash(&mut h);
    format!("{:016x}", h.finish())
}

/// geoguessr.lock, created exclusively; gone when dropped. One left behind by
/// a crash is ignored after a minute.
struct Lock(String);

impl Lock {
    fn take() -> Option<Lock> {
        let path = dir() + r"\geoguessr.lock";
        let create = || std::fs::OpenOptions::new().write(true).create_new(true).open(&path);
        if create().is_err() {
            let stale = std::fs::metadata(&path)
                .and_then(|m| m.modified())
                .is_ok_and(|t| t.elapsed().unwrap_or_default() > Duration::from_secs(60));
            if !stale {
                return None;
            }
            let _ = std::fs::remove_file(&path);
            create().ok()?;
        }
        Some(Lock(path))
    }
}

impl Drop for Lock {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

/// The cookie's value; it may be given as `_ncfa=...` or just the value.
fn cookie() -> Option<String> {
    let raw = env_var("GEOGUESSR_NCFA")?;
    let v = raw.trim().trim_start_matches("_ncfa=").trim();
    (!v.is_empty()).then(|| v.to_string())
}

/// A variable from the environment, else from %LOCALAPPDATA%\mico\.env
/// (KEY=VALUE lines, `#` comments, optional quotes).
fn env_var(key: &str) -> Option<String> {
    if let Ok(v) = std::env::var(key) {
        return Some(v);
    }
    let path = std::env::var("LOCALAPPDATA").ok()? + r"\mico\.env";
    std::fs::read_to_string(path).ok()?.lines().find_map(|line| {
        let (k, v) = line.trim().strip_prefix("export ").unwrap_or(line.trim()).split_once('=')?;
        (k.trim() == key).then(|| v.trim().trim_matches(['"', '\'']).to_string())
    })
}

fn get(ncfa: &str, url: &str) -> Result<Value, String> {
    let out = std::process::Command::new(CURL)
        .args(["-s", "-m", "15", "-A", UA, "-H"])
        .arg(format!("Cookie: _ncfa={ncfa}"))
        .args(["-w", "\n%{http_code}", url])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| format!("curl: {e}"))?;
    let text = String::from_utf8_lossy(&out.stdout);
    let (body, code) = text.rsplit_once('\n').unwrap_or(("", &text));
    match code.trim() {
        "200" => serde_json::from_str(body).map_err(|_| "bad response".into()),
        "401" | "403" => Err("expired".into()),
        "000" => Err("offline".into()),
        c => Err(format!("HTTP {c}")),
    }
}

/// Today in UTC as YYYY-MM-DD (days-to-civil, Howard Hinnant's algorithm).
fn utc_date() -> String {
    let secs = now();
    let z = (secs / 86_400) as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}")
}

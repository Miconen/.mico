//! Prints one JSON object of hardware stats for the status bar (windows/zebar):
//!
//!   {"gpu": {"util", "temp", "vramUsed", "vramTotal"} | null,
//!    "cpuTemp": number | null,
//!    "mouse": {"percent", "charging"} | null,
//!    "minimized": [{"hwnd", "title", "exe"}],
//!    "volumes": {"spotify.exe": 0..100, ...},     per-app (mixer) volume
//!    "friends": [{"name", "city", "zone"}]}        from `m friend`
//!
//! GPU from nvidia-smi. CPU temperature from LibreHardwareMonitor's local web
//! server (Windows only exposes it to an admin process, which LHM is). Mouse
//! battery asked directly over Logitech HID++ on the Lightspeed receiver.
//! Anything unavailable is null, never an error: the bar just hides it.
//!
//!   mico-stats                      the JSON
//!   mico-stats --watch              the JSON every 3 s (plus {"fg"} lines when
//!                                   the focused window's title changes), for the status bar:
//!                                   one launch instead of one per update
//!                                   (each launch flashes the busy cursor)
//!   mico-stats mouse                HID++ conversation, for debugging
//!   mico-stats volume <exe> <+-n>   change one app's volume by n points
//!   mico-stats geoguessr            today's GeoGuessr daily: friends' results (geo.rs)

use std::io::{Read, Write};
use std::net::TcpStream;
use std::os::windows::process::CommandExt;
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use serde_json::{Value, json};

mod geo;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("volume") {
        let exe = args.get(1).map(String::as_str).unwrap_or("");
        let delta: f32 = args.get(2).and_then(|d| d.parse().ok()).unwrap_or(0.0);
        println!(
            "{}",
            audio::change(exe, delta).map_or(Value::Null, |v| json!(v))
        );
        return;
    }
    if std::env::args().nth(1).as_deref() == Some("mouse") {
        hidpp::DEBUG.store(true, std::sync::atomic::Ordering::Relaxed);
        println!("{}", hidpp::battery().map_or(Value::Null, |b| b));
        return;
    }
    if args.first().map(String::as_str) == Some("geoguessr") {
        println!("{}", geo::today());
        return;
    }
    if args.first().map(String::as_str) == Some("--watch") {
        watch();
        return;
    }
    println!("{}", stats(gpu()));
}

fn stats(gpu: Option<Value>) -> Value {
    json!({
        "gpu": gpu,
        "cpuTemp": cpu_temp(),
        "mouse": hidpp::battery(),
        "minimized": windows_list::minimized(),
        "alive": windows_list::alive(),
        "volumes": audio::volumes(),
        "friends": friends(),
    })
}

/// Stats every 3 s until the reader (Zebar) goes away. The GPU comes from one
/// long-running `nvidia-smi -l 3` instead of a launch per update.
fn watch() {
    static GPU: Mutex<Option<Value>> = Mutex::new(None);
    kill_children_with_us();
    thread::spawn(|| {
        use std::io::BufRead;
        let Ok(mut child) = std::process::Command::new(NVIDIA_SMI)
            .args([GPU_QUERY, GPU_FORMAT, "-l", "3"])
            .stdout(std::process::Stdio::piped())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
        else {
            return;
        };
        let stdout = child.stdout.take().unwrap();
        for line in std::io::BufReader::new(stdout).lines() {
            let Ok(line) = line else { break };
            *GPU.lock().unwrap() = parse_gpu(&line);
        }
    });
    // Whether today's GeoGuessr daily is played, for the bar's reminder.
    static GEO: Mutex<Value> = Mutex::new(Value::Null);
    thread::spawn(|| {
        loop {
            *GEO.lock().unwrap() = geo::summary();
            thread::sleep(geo::REFRESH);
        }
    });
    let mut out = std::io::stdout().lock();
    // Every 250 ms: the focused window's title, printed alone when it changes
    // (a browser switching tabs changes it, and komorebi doesn't announce
    // that). Every 3 s: everything.
    let mut last_fg = Value::Null;
    let mut tick = 0u32;
    loop {
        let fg = foreground();
        let line = if tick % 12 == 0 {
            let mut all = stats(GPU.lock().unwrap().clone());
            all["fg"] = fg.clone();
            all["geo"] = GEO.lock().unwrap().clone();
            Some(all)
        } else if fg != last_fg {
            Some(json!({ "fg": fg }))
        } else {
            None
        };
        last_fg = fg;
        if let Some(line) = line {
            if writeln!(out, "{line}").and_then(|_| out.flush()).is_err() {
                // nvidia-smi is a child with our stdout's lifetime; take it down too.
                std::process::exit(0);
            }
        }
        tick = tick.wrapping_add(1);
        thread::sleep(Duration::from_millis(250));
    }
}

/// {"hwnd", "title"} of the focused window.
fn foreground() -> Value {
    use windows::Win32::UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowTextW};
    unsafe {
        let h = GetForegroundWindow();
        if h.0.is_null() {
            return Value::Null;
        }
        let mut buf = [0u16; 512];
        let n = GetWindowTextW(h, &mut buf) as usize;
        json!({ "hwnd": h.0 as isize, "title": String::from_utf16_lossy(&buf[..n]) })
    }
}

/// Written by `m` (scripts/m) from commands/friends.local.
fn friends() -> Value {
    let path = std::env::var("LOCALAPPDATA").unwrap_or_default() + "\\mico\\friends.json";
    std::fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_else(|| json!([]))
}

const NVIDIA_SMI: &str = r"C:\Windows\System32\nvidia-smi.exe";
const GPU_QUERY: &str = "--query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total";
const GPU_FORMAT: &str = "--format=csv,noheader,nounits";

fn gpu() -> Option<Value> {
    let out = std::process::Command::new(NVIDIA_SMI)
        .args([GPU_QUERY, GPU_FORMAT])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .ok()?;
    parse_gpu(String::from_utf8_lossy(&out.stdout).lines().next()?)
}

fn parse_gpu(line: &str) -> Option<Value> {
    let n: Vec<f64> = line.split(',').filter_map(|v| v.trim().parse().ok()).collect();
    (n.len() == 4)
        .then(|| json!({ "util": n[0], "temp": n[1], "vramUsed": n[2], "vramTotal": n[3] }))
}

/// Puts this process in a job that kills everything in it when its last
/// handle closes, i.e. when we exit or are killed; children (nvidia-smi)
/// join it, so they can't outlive us.
fn kill_children_with_us() {
    use windows::Win32::System::JobObjects::*;
    use windows::Win32::System::Threading::GetCurrentProcess;
    unsafe {
        let Ok(job) = CreateJobObjectW(None, windows::core::PCWSTR::null()) else {
            return;
        };
        let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        let _ = SetInformationJobObject(
            job,
            JobObjectExtendedLimitInformation,
            &info as *const _ as *const std::ffi::c_void,
            std::mem::size_of_val(&info) as u32,
        );
        let _ = AssignProcessToJobObject(job, GetCurrentProcess());
        // The handle stays open for the life of the process, on purpose.
    }
}

/// LibreHardwareMonitor's /data.json is a tree of {Text, Value, Children};
/// the CPU package temperature is "Core (Tctl/Tdie)" on Ryzen and
/// "CPU Package" on Intel.
fn cpu_temp() -> Option<f64> {
    let mut s =
        TcpStream::connect_timeout(&"127.0.0.1:8085".parse().ok()?, Duration::from_millis(300))
            .ok()?;
    s.set_read_timeout(Some(Duration::from_secs(2))).ok()?;
    s.write_all(b"GET /data.json HTTP/1.0\r\nHost: localhost\r\n\r\n")
        .ok()?;
    let mut buf = Vec::new();
    s.read_to_end(&mut buf).ok()?;
    let text = String::from_utf8_lossy(&buf);
    let body = text.split_once("\r\n\r\n")?.1;
    let tree: Value = serde_json::from_str(body).ok()?;
    find_temp(&tree)
}

fn find_temp(node: &Value) -> Option<f64> {
    let text = node["Text"].as_str().unwrap_or("");
    if text == "Core (Tctl/Tdie)" || text == "CPU Package" {
        // "54.3 °C"
        let v = node["Value"].as_str()?;
        return v.split_whitespace().next()?.replace(',', ".").parse().ok();
    }
    node["Children"].as_array()?.iter().find_map(find_temp)
}

mod hidpp {
    //! Logitech HID++ 2.0 over the Lightspeed receiver. The receiver's third
    //! interface carries it: long reports (ID 0x11, 20 bytes) on collection 2.
    //! Device index 1 is the paired mouse. Root (feature index 0) maps a
    //! feature ID to its index; battery is UNIFIED_BATTERY (0x1004) on newer
    //! mice, BATTERY_VOLTAGE (0x1001) on older ones.

    use std::sync::atomic::{AtomicBool, Ordering};

    use serde_json::{Value, json};
    use windows::Win32::Devices::DeviceAndDriverInstallation::{
        DIGCF_DEVICEINTERFACE, DIGCF_PRESENT, SP_DEVICE_INTERFACE_DATA,
        SP_DEVICE_INTERFACE_DETAIL_DATA_W, SetupDiDestroyDeviceInfoList,
        SetupDiEnumDeviceInterfaces, SetupDiGetClassDevsW, SetupDiGetDeviceInterfaceDetailW,
    };
    use windows::Win32::Devices::HumanInterfaceDevice::HidD_GetHidGuid;
    use windows::Win32::Foundation::{CloseHandle, HANDLE, WAIT_OBJECT_0};
    use windows::Win32::Storage::FileSystem::{
        CreateFileW, FILE_FLAG_OVERLAPPED, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING,
        ReadFile, WriteFile,
    };
    use windows::Win32::System::IO::{CancelIo, GetOverlappedResult, OVERLAPPED};
    use windows::Win32::System::Threading::{CreateEventW, WaitForSingleObject};
    use windows::core::{GUID, PCWSTR};

    pub static DEBUG: AtomicBool = AtomicBool::new(false);
    const GENERIC_READ_WRITE: u32 = 0x8000_0000 | 0x4000_0000;
    const DEVICE: u8 = 0x01;
    const SWID: u8 = 0x0A;

    fn debug(msg: &str) {
        if DEBUG.load(Ordering::Relaxed) {
            eprintln!("{msg}");
        }
    }

    pub fn battery() -> Option<Value> {
        let dev = Dev::open()?;
        if let Some(idx) = dev.feature(0x1004) {
            // getStatus: state of charge %, level, charging status, external power
            let r = dev.call(idx, 1, &[])?;
            let charging = matches!(r[2], 1..=3);
            return Some(json!({ "percent": r[0], "charging": charging, "source": "unified" }));
        }
        if let Some(idx) = dev.feature(0x1001) {
            // getBatteryInfo: voltage (mV, big endian), flags
            let r = dev.call(idx, 0, &[])?;
            let mv = u16::from_be_bytes([r[0], r[1]]) as f64;
            let charging = r[2] & 0x80 != 0;
            // Li-ion, roughly linear between 3.5 V and 4.1 V under light load.
            let percent = ((mv - 3500.0) / 600.0 * 100.0).clamp(0.0, 100.0).round();
            return Some(
                json!({ "percent": percent, "charging": charging, "source": "voltage", "mv": mv }),
            );
        }
        debug("no battery feature");
        None
    }

    struct Dev(HANDLE);

    /// The buffer has to be `&mut` for reads: the kernel writes into it, and
    /// a shared borrow lets the compiler assume it never changed.
    enum Io<'a> {
        Write(&'a [u8]),
        Read(&'a mut [u8]),
    }

    impl Drop for Dev {
        fn drop(&mut self) {
            unsafe {
                let _ = CloseHandle(self.0);
            }
        }
    }

    impl Dev {
        /// The receiver's HID++ long-report collection.
        fn open() -> Option<Dev> {
            for path in hid_paths() {
                let lower = path.to_lowercase();
                if !(lower.contains("vid_046d")
                    && lower.contains("&mi_02")
                    && lower.contains("&col02"))
                {
                    continue;
                }
                debug(&format!("trying {path}"));
                let wide: Vec<u16> = path.encode_utf16().chain(Some(0)).collect();
                let h = unsafe {
                    CreateFileW(
                        PCWSTR(wide.as_ptr()),
                        GENERIC_READ_WRITE,
                        FILE_SHARE_READ | FILE_SHARE_WRITE,
                        None,
                        OPEN_EXISTING,
                        FILE_FLAG_OVERLAPPED,
                        None,
                    )
                };
                match h {
                    Ok(h) => return Some(Dev(h)),
                    Err(e) => debug(&format!("open failed: {e}")),
                }
            }
            None
        }

        fn feature(&self, id: u16) -> Option<u8> {
            let r = self.call(0x00, 0, &id.to_be_bytes())?;
            (r[0] != 0).then_some(r[0])
        }

        /// One request/response; returns the 16 parameter bytes.
        fn call(&self, feature: u8, function: u8, params: &[u8]) -> Option<[u8; 16]> {
            let mut req = [0u8; 20];
            req[0] = 0x11;
            req[1] = DEVICE;
            req[2] = feature;
            req[3] = (function << 4) | SWID;
            req[4..4 + params.len()].copy_from_slice(params);
            self.io(Io::Write(&req))?;
            debug(&format!("-> {req:02x?}"));
            for _ in 0..20 {
                let mut resp = [0u8; 20];
                self.io(Io::Read(&mut resp))?;
                debug(&format!("<- {resp:02x?}"));
                if resp[1] != DEVICE {
                    continue;
                }
                // HID++ 2.0 error: [0x11, dev, 0xFF, feature, fn|swid, code]
                if resp[2] == 0xFF && resp[3] == feature {
                    debug(&format!("error code {:#x}", resp[5]));
                    return None;
                }
                if resp[2] == feature && resp[3] == req[3] {
                    let mut out = [0u8; 16];
                    out.copy_from_slice(&resp[4..20]);
                    return Some(out);
                }
            }
            None
        }

        /// Overlapped read or write with a 1 s timeout: a sleeping mouse
        /// never answers, and the bar must not hang on it.
        fn io(&self, op: Io) -> Option<()> {
            unsafe {
                let event = CreateEventW(None, true, false, None).ok()?;
                let mut ov = OVERLAPPED {
                    hEvent: event,
                    ..Default::default()
                };
                let mut done = 0u32;
                let started = match op {
                    Io::Write(buf) => WriteFile(self.0, Some(buf), None, Some(&mut ov)),
                    Io::Read(buf) => ReadFile(self.0, Some(buf), None, Some(&mut ov)),
                };
                let ok = match started {
                    Ok(()) => true,
                    Err(e) if e.code().0 as u32 == 0x8007_03E5 => {
                        // ERROR_IO_PENDING
                        WaitForSingleObject(event, 1000) == WAIT_OBJECT_0
                    }
                    Err(e) => {
                        debug(&format!("io error: {e}"));
                        false
                    }
                };
                let ok = ok && GetOverlappedResult(self.0, &ov, &mut done, false).is_ok();
                if !ok {
                    let _ = CancelIo(self.0);
                }
                let _ = CloseHandle(event);
                ok.then_some(())
            }
        }
    }

    fn hid_paths() -> Vec<String> {
        let mut out = Vec::new();
        unsafe {
            let guid: GUID = HidD_GetHidGuid();
            let Ok(set) = SetupDiGetClassDevsW(
                Some(&guid),
                None,
                None,
                DIGCF_PRESENT | DIGCF_DEVICEINTERFACE,
            ) else {
                return out;
            };
            let mut i = 0;
            loop {
                let mut iface = SP_DEVICE_INTERFACE_DATA {
                    cbSize: size_of::<SP_DEVICE_INTERFACE_DATA>() as u32,
                    ..Default::default()
                };
                if SetupDiEnumDeviceInterfaces(set, None, &guid, i, &mut iface).is_err() {
                    break;
                }
                i += 1;
                let mut needed = 0u32;
                let _ =
                    SetupDiGetDeviceInterfaceDetailW(set, &iface, None, 0, Some(&mut needed), None);
                let mut buf = vec![0u8; needed as usize];
                let detail = buf.as_mut_ptr() as *mut SP_DEVICE_INTERFACE_DETAIL_DATA_W;
                (*detail).cbSize = size_of::<SP_DEVICE_INTERFACE_DETAIL_DATA_W>() as u32;
                if SetupDiGetDeviceInterfaceDetailW(set, &iface, Some(detail), needed, None, None)
                    .is_ok()
                {
                    let p = std::ptr::addr_of!((*detail).DevicePath) as *const u16;
                    let len = (0..).take_while(|&k| *p.add(k) != 0).count();
                    out.push(String::from_utf16_lossy(std::slice::from_raw_parts(p, len)));
                }
            }
            let _ = SetupDiDestroyDeviceInfoList(set);
        }
        out
    }
}

mod windows_list {
    //! Minimized top-level windows: komorebi forgets windows while they are
    //! minimized, so the bar asks here instead. Same filter as Alt+Tab, roughly:
    //! visible, unowned, not a tool window, has a title.

    use serde_json::{Value, json};
    use windows::Win32::Foundation::{CloseHandle, HWND, LPARAM};
    use windows::Win32::System::Threading::{
        OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
        QueryFullProcessImageNameW,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GW_OWNER, GWL_EXSTYLE, GetWindow, GetWindowLongW, GetWindowTextW,
        GetWindowThreadProcessId, IsIconic, IsWindowVisible, WS_EX_TOOLWINDOW,
    };
    use windows::core::{BOOL, PWSTR};

    /// Every top-level window that exists. komorebi sometimes keeps a window
    /// after its app has quit (a browser closed while hidden): the bar leaves
    /// out any window not in this list.
    pub fn alive() -> Vec<isize> {
        all().into_iter().map(|h| h.0 as isize).collect()
    }

    fn all() -> Vec<HWND> {
        let mut found: Vec<HWND> = Vec::new();
        unsafe extern "system" fn each(h: HWND, l: LPARAM) -> BOOL {
            let list = unsafe { &mut *(l.0 as *mut Vec<HWND>) };
            list.push(h);
            true.into()
        }
        unsafe {
            let _ = EnumWindows(Some(each), LPARAM(&mut found as *mut _ as isize));
        }
        found
    }

    pub fn minimized() -> Vec<Value> {
        all()
            .into_iter()
            .filter_map(|h| unsafe {
                if !IsWindowVisible(h).as_bool() || !IsIconic(h).as_bool() {
                    return None;
                }
                if GetWindow(h, GW_OWNER).is_ok_and(|o| !o.is_invalid()) {
                    return None;
                }
                if GetWindowLongW(h, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW.0 != 0 {
                    return None;
                }
                let mut buf = [0u16; 256];
                let n = GetWindowTextW(h, &mut buf);
                if n == 0 {
                    return None;
                }
                let title = String::from_utf16_lossy(&buf[..n as usize]);
                Some(json!({ "hwnd": h.0 as isize, "title": title, "exe": exe(h) }))
            })
            .collect()
    }

    fn exe(h: HWND) -> String {
        unsafe {
            let mut pid = 0u32;
            GetWindowThreadProcessId(h, Some(&mut pid));
            let Ok(p) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else {
                return String::new();
            };
            let mut buf = [0u16; 512];
            let mut len = buf.len() as u32;
            let ok = QueryFullProcessImageNameW(
                p,
                PROCESS_NAME_WIN32,
                PWSTR(buf.as_mut_ptr()),
                &mut len,
            )
            .is_ok();
            let _ = CloseHandle(p);
            if !ok {
                return String::new();
            }
            let path = String::from_utf16_lossy(&buf[..len as usize]);
            path.rsplit('\\').next().unwrap_or("").to_string()
        }
    }
}

mod audio {
    //! Per-app volume: Windows' audio sessions on the default output (what the
    //! volume mixer shows). An app can have several sessions (browser tabs);
    //! they're set together and reported as the loudest.

    use serde_json::{Map, Value, json};
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::Media::Audio::{
        IAudioSessionControl2, IAudioSessionManager2, IMMDeviceEnumerator, ISimpleAudioVolume,
        MMDeviceEnumerator, eConsole, eRender,
    };
    use windows::Win32::System::Com::{
        CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx,
    };
    use windows::Win32::System::Threading::{
        OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
        QueryFullProcessImageNameW,
    };
    use windows::core::{Interface, PWSTR};

    fn sessions() -> Vec<(String, ISimpleAudioVolume)> {
        let mut out = Vec::new();
        unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            let Ok(en) =
                CoCreateInstance::<_, IMMDeviceEnumerator>(&MMDeviceEnumerator, None, CLSCTX_ALL)
            else {
                return out;
            };
            let Ok(dev) = en.GetDefaultAudioEndpoint(eRender, eConsole) else {
                return out;
            };
            let Ok(mgr) = dev.Activate::<IAudioSessionManager2>(CLSCTX_ALL, None) else {
                return out;
            };
            let Ok(list) = mgr.GetSessionEnumerator() else {
                return out;
            };
            for i in 0..list.GetCount().unwrap_or(0) {
                let Ok(ctl) = list.GetSession(i) else {
                    continue;
                };
                let Ok(ctl2) = ctl.cast::<IAudioSessionControl2>() else {
                    continue;
                };
                let Ok(pid) = ctl2.GetProcessId() else {
                    continue;
                };
                let Ok(vol) = ctl.cast::<ISimpleAudioVolume>() else {
                    continue;
                };
                let exe = exe_of(pid);
                if !exe.is_empty() {
                    out.push((exe, vol));
                }
            }
        }
        out
    }

    fn exe_of(pid: u32) -> String {
        unsafe {
            let Ok(p) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else {
                return String::new();
            };
            let mut buf = [0u16; 512];
            let mut len = buf.len() as u32;
            let ok = QueryFullProcessImageNameW(
                p,
                PROCESS_NAME_WIN32,
                PWSTR(buf.as_mut_ptr()),
                &mut len,
            )
            .is_ok();
            let _ = CloseHandle(p);
            if !ok {
                return String::new();
            }
            String::from_utf16_lossy(&buf[..len as usize])
                .rsplit('\\')
                .next()
                .unwrap_or("")
                .to_lowercase()
        }
    }

    pub fn volumes() -> Value {
        let mut map = Map::new();
        for (exe, vol) in sessions() {
            let v = unsafe { vol.GetMasterVolume() }.unwrap_or(0.0);
            let pct = (v * 100.0).round();
            let cur = map.get(&exe).and_then(Value::as_f64).unwrap_or(-1.0);
            if pct as f64 > cur {
                map.insert(exe, json!(pct));
            }
        }
        Value::Object(map)
    }

    /// Change every session of `exe` by `delta` points; returns the new level.
    pub fn change(exe: &str, delta: f32) -> Option<f32> {
        let exe = exe.to_lowercase();
        let mut level = None;
        for (e, vol) in sessions() {
            if e != exe {
                continue;
            }
            unsafe {
                let v = vol.GetMasterVolume().unwrap_or(0.0);
                let new = (v + delta / 100.0).clamp(0.0, 1.0);
                let _ = vol.SetMasterVolume(new, std::ptr::null());
                level = Some((new * 100.0).round());
            }
        }
        level
    }
}

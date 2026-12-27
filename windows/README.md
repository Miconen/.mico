# Windows

The Windows half. Everything here is applied from WSL with `mico windows`.

```
mico windows                 install missing winget apps, copy configs,
                             apply Syncthing, build mediakey
mico windows install discord find it in winget, add to packages.txt, install
mico windows check           installed apps vs packages.txt, read-only
mico windows upgrade         winget upgrade --all
mico windows --dry-run       show what it would do
```

`install` takes a name or an exact winget ID. A name that matches exactly one
app is taken as is; otherwise it asks with fzf. Already-installed apps are
detected however they were installed, so declaring them is just bookkeeping.
`~Id` in packages.txt means "fine if installed, never install or report it".

On a bare Windows install, run this in PowerShell. It installs WSL and Arch,
runs `bootstrap.sh`, then `mico windows`:

```powershell
irm https://raw.githubusercontent.com/Miconen/.mico/main/windows/bootstrap.ps1 | iex
```

## Without WSL (taking pieces of it)

Here everything is applied from WSL by `mico windows`, but most of `windows/`
is plain config you can copy by hand:

- `packages.txt`: `winget install --id <id> -e` for what you want.
- `komorebi/`: `komorebi.json` into `%USERPROFILE%\.config\komorebi\` (set
  `KOMOREBI_CONFIG_HOME` to that folder), `whkdrc` into `%USERPROFILE%\.config\`.
  The keys assume Caps Lock as F13: the `Scancode Map` line in `registry.tsv`.
- `terminal/`, `flow/settings.json`: merge the keys into each app's
  settings.json. `mpv/` goes in `%APPDATA%\mpv\`.
- `registry.tsv`: `reg add <key> /v <name> /t <type> /d <value> /f` per line.

The helpers (media button, bar stats, Flow plugin) are Rust. On Windows with
[Rust](https://rustup.rs): `cargo build --release --target x86_64-pc-windows-msvc`
in `windows/`, then put `mediakey.exe` and `mico-stats.exe` in a folder and
replace `__MICO_BIN__` in `zebar/mico/*` with it (forward slashes). The bar
also needs Zebar's client library as `zebar/mico/zebar.js`: in an empty folder,
`npm i zebar@3.3.1 esbuild` and
`npx esbuild node_modules/zebar --bundle --format=esm --outfile=zebar.js`.
Copy `zebar/mico/` to `%USERPROFILE%\.glzr\zebar\mico\`.

Needs WSL as written: the `m` commands (Flow plugin, quicklinks, `ask`,
`spotify`, friends), Discord/Spotify auto-repair setup, and `mico windows`.

## Layout

```
packages.txt         winget IDs, like packages/*.txt
syncthing.json       Syncthing folders (devices: config/syncthing/devices.json)
bootstrap.ps1        bare Windows -> WSL + Arch + everything else
komorebi/            komorebi.json, whkdrc  -> %USERPROFILE%\.config\
mediakey/            the media button (Rust, cross-compiled from WSL)
mpv/                 mpv.conf (thewiki.moe base + Catppuccin), uosc theme; mpv replaced VLC
                     scripts fetched by mico windows: uosc (pinned), thumbfast, autoload
registry.tsv         Windows settings as registry values (dark mode, accent, Caps -> F13,
                     Explorer, no mouse acceleration, key repeat, no call ducking)
defaults/            default apps per file type (see Default apps below)
altsnap/             Caps + drag moves windows (AltSnap keys we set)
startup/             allow.txt: what may start at sign-in; everything else is switched off
firefox/             policies.json: Tridactyl (Shift+Insert toggles it per tab)
terminal/            Windows Terminal: Catppuccin Mocha scheme + theme, font
spotify/             Spicetify: Catppuccin Mocha, auto re-apply after Spotify updates
discord/             Vencord: auto-repair after Discord updates, Catppuccin theme
flow/                Flow Launcher: managed settings keys, Catppuccin theme (MIT, catppuccin/flow-launcher)
flow-m/              Flow Launcher plugin for `m`; reads %LOCALAPPDATA%\mico\commands.json
```

Configs are copied, not symlinked. Windows apps can't follow links into
`\\wsl$`, and they have to work while WSL is asleep. Edit here, re-run.

## Windows: komorebi + whkd

Caps Lock is the WM key (remapped to F13 in `registry.tsv`; needs one reboot).
Actions sit on the right hand so every chord uses both hands. Win is plain
Windows; a Win tap opens Flow.

```
Caps+h/j/k/l        focus            Caps+Shift+h/j/k/l   move
                                     Win+Shift+arrows     move
Caps+y/u/i/o/p      workspace 1-5    Caps+Shift+y..p      send to workspace
Caps+1..5           workspace 1-5    Caps+Shift+1..5      send to workspace
Caps/Win+Tab        next workspace   Caps/Win+Shift+Tab   previous workspace
Caps+Enter          terminal         Caps+Shift+Enter     promote to main
Caps+e              Explorer
Caps+q              close            Caps+w               float
Caps+m              monocle          Caps++ / Caps+-      resize (Ctrl: vertical)
Caps+n              stash window     Caps+Shift+n         bring the last one back
Caps+Shift+w        floating layer in front / back
Caps+Shift+r        retile           Caps+Shift+Backspace pause tiling
Caps+,              reload whkd      Caps+Shift+,         reload komorebi
Caps+Space          play / pause (= a media button tap; twice = next)
Caps+ä / Caps+ö     next / previous track (whatever is playing)
Caps+Shift+ä        like the playing Spotify song (again: un-like)
Caps+?              cheatsheet (komorebi's shortcuts overlay, read from whkdrc)
```

**Games.** Anything under `steamapps\common`, `Epic Games`, `Riot Games` or
`Battle.net` is ignored entirely (`ignore_rules` in komorebi.json). A game
somewhere else that gets resized: Caps+Shift+Backspace, then add its path to the rules.
A workspace's windows go in front of a game together: focus one of them over
the game and mediakey brings the rest of that workspace up behind it, so none
stays hidden under the game. Alt-tab to the game covers them all again.
Mouse-follows-focus is off; focus-follows-mouse is not used.

komorebi and whkd are free for personal use only. Not on a work machine
without a licence.

## Syncthing

Same idea as the laptop's `hosts/arch.nix`, sharing one device list
(`config/syncthing/devices.json`). `mico windows` creates or corrects the
folders in `syncthing.json` through Syncthing's API. Unlike the laptop it never
removes anything; folders or devices made in the web UI are only reported.

On a reinstalled Windows, Syncthing gets a new device ID. `mico windows` writes
it to devices.json; commit, `mico switch` on the laptop, add it on the phone.

## Discord (Vencord)

Each Discord update unpacks a new `app-<version>` folder without Vencord.
The scheduled task `mico\vencord-repair` (sign-in + every 15 min) checks the
newest one and, only if it's unpatched, runs `VencordInstallerCli -install`,
which closes and reopens Discord. Log: `%LOCALAPPDATA%\mico\vencord.log`.
The Catppuccin theme is a `themeLinks` entry in Vencord's settings.

Client mods are against Discord's terms. Bans for them are rare, but it is a
risk you take.

## Spotify (Spicetify)

Catppuccin Mocha via Spicetify (theme: catppuccin/spicetify, fetched into
`%APPDATA%\spicetify\Themes`). A Spotify update restores `Apps\xpui.spa`;
the task `mico\spicetify-repair` (sign-in + every 15 min) sees it and runs
`spicetify backup apply`, which restarts Spotify. Log:
`%LOCALAPPDATA%\mico\spicetify.log`. Pick the accent in Spotify's settings.

Extensions: every `.js` in `spotify/extensions/` is installed and enabled.
`mico-declutter.js` hides ads, sponsored shelves and the Podcasts/Audiobooks
chips. Spicetify's bundled ones (`keyboardShortcut.js`, `shuffle+.js`, ...) can
be added to the list in `scripts/windows.sh`.

## Spotify Web API (playlists in Flow)

In Flow, `spotify song <name>` searches songs: Enter on the search shows the
top 10, Enter plays one (autoplay continues), Shift+Enter adds it to the queue.
`spotify <name>` (its own keyword, no `m`) lists your playlists
(and Liked Songs); Enter plays one, starting Spotify if needed. `spotify`
alone also offers "Open Spotify". `m music` does the same under `m`. It goes through Spotify's Web API, set up once:

1. developer.spotify.com/dashboard: **Create app**. Redirect URI
   `http://127.0.0.1:8888/callback`, API: **Web API**. Any name.
2. Its **Client ID** goes in `commands/spotify.sh` (`CLIENT_ID=`). It's public
   by design: the login is PKCE, which uses no client secret. Never put the
   secret anywhere.
3. `m spotify login`: approve in the browser. The redirect reaches WSL through
   its localhost forwarding; the token is kept in WSL at
   `~/.local/state/mico/spotify.json`, never in the repo.

```
m spotify sync          refresh the playlist list Flow shows (also after each play)
m spotify like          like / un-like the playing song   (Flow: spotify like)
m spotify add <uri>     add the playing song to a playlist (Flow: spotify add <name>)
m spotify play <uri>    what Enter in `m music` runs
m spotify volume +10    Spotify's own volume (Premium)
```

## Quick questions

`m ask <question>`: Claude Haiku with a "be extremely concise" system prompt,
no tools, nothing saved, so it's quick and cheap. Uses opencode when Claude
isn't usable.

## Media button

`mediakey.exe` listens for Ctrl+Alt+Shift+F12, which the mouse sends. It uses a
keyboard hook rather than a registered hotkey, so it works over games that read
the keyboard directly (Skyrim), and the game never sees the F12. The mouse's
other button (Ctrl+Alt+Shift+F11) is kept from the game the same way and turned
into Ctrl+Alt+Shift+F24, Discord's mute keybind: no game does anything with F24.
With Caps held, the two buttons step through the main monitor's workspaces
instead: side button 1 (F11) next, side button 2 (F12) previous.

```
tap    something playing          -> pause it
       nothing playing            -> resume what played last, if < 10 min ago
                                     otherwise Spotify
double tap                        -> next track    (first tap acts at once;
triple tap                        -> previous track  its pause is undone)
hold   (opens after 0.4 s)        -> the players picker in Flow (`m players`)
```

The picker lists every media session (Spotify, each browser tab, ...): type
to filter. Enter switches to that player (plays it, pauses the rest);
Shift+Enter has play/pause, next and previous. "Play music" at the bottom does
the same for Spotify, starting it if needed.

The bar's volume (scroll over it) is the playing app's entry in the Windows
volume mixer, not the system volume. The tray's speaker icon opens the mixer.
Keep Spotify's own slider at 100. Holding presses Ctrl+Alt+Shift+F9,
which Flow maps to `m players ` (`flow/settings.json`).

So pausing a YouTube video and tapping again brings the video back, and an
hour later the same tap means music. Browser media keys stay enabled.
`mediakey players` and `mediakey control <toggle|next|previous|music> [app]
[title]` are what the picker runs.

It reads Windows' media sessions, not window focus. Debug:

```
%LOCALAPPDATA%\mico\mediakey.log     every press, with each session's state
mediakey.exe list                    sessions right now (4 = playing, 5 = paused)
```

A different key: pass it as the argument (`mediakey.exe f13`) in the
`mico-mediakey` value under `HKCU\...\CurrentVersion\Run`.

## GeoGuessr daily

A globe sits on the clock's pill: accent until today's daily challenge is
played, grey after, yellow when the cookie needs replacing. Click it (or
right-click the clock) for your friends' results so far and a button to play
(Enter). `mico-stats geoguessr` fetches them with the same
API call as `~/code/geoguessr-daily-challenge-recap`, using your session cookie: copy
`_ncfa` from geoguessr.com (F12, Storage, Cookies) into `windows/.env.local`
(git-ignored) as `GEOGUESSR_NCFA=...`; `mico windows` copies it to
`%LOCALAPPDATA%\mico\.env`. A real `GEOGUESSR_NCFA` environment variable
wins over the file. The popup says when the cookie has expired.

Requests: the bars share one cache (`%LOCALAPPDATA%\mico\geoguessr.json`)
and check at most every 15 min until today's is played, then not at all until
the next daily (midnight UTC). Opening the popup fetches once, so the list is
current when you look.

Desktop icons are hidden (`registry.tsv`); `m desktop-icons` toggles them
instantly.

## Sign-in

`startup/signin.ps1` (Run key `mico-signin`) waits for komorebi, re-tiles
the apps that started before it, focuses Discord once so it is not left
hidden in its tile, restarts Zebar if it started before komorebi (its
komorebi provider would never see workspace changes), and opens Windows
Terminal (Arch, so WSL is running) on workspace u.

`startup/steam-shortcuts.ps1` (also run at sign-in and by `mico windows`)
keeps `Start Menu\Programs\Steam games` in sync with installed Steam games,
so Flow finds them: one `steam://rungameid` shortcut per game Steam made no
shortcut for, removed again on uninstall. Steam's own game shortcuts for
uninstalled games are removed too. Nothing is removed while a library drive
is missing. `-DryRun` shows what it would change.

`games.tsv` lists non-Steam games (emulators, Archipelago): `mico windows`
turns each line into a shortcut in `Start Menu\Programs\Games` and removes
ones no longer listed. A line can start a second program too (the
Archipelago client next to EmuHawk).
`m games` lists them with anything missing (emulator, ROM, BIOS); `m games --edit`
edits the list, then syncs. Emulators and tools in `game-tools.tsv` (BizHawk,
Archipelago, apworlds) are downloaded when missing by `mico windows` and
`m games --sync`. ROMs and BIOS files are never in the repo.
Emulators live in `D:\Games\Emulation\Emulators\<name-version>`, games in
`D:\Games\Emulation\ROMs\<system>`, BIOS files in `D:\Games\Emulation\BIOS\<system>` (BizHawk's
firmware folder points there).
ROMs need no line: every game folder in `ROMs\<system>\<game>\` (from
`game-systems.tsv`: emulator, extensions, BIOS) becomes "<game> · <system>",
so searching `ps1` lists the PS1 games (`m games ps1` in a terminal), with
the console's logo as icon (URL, crop and tint in `game-systems.tsv`).
Ship of Harkinian (Archipelago build) lives in `D:\Games\Ports`. BizHawk's
settings and PS1 binds are `bizhawk/config.jq`, applied while it's closed.

## Monitors

komorebi pins its monitor numbers to the displays (`display_index_preferences`,
by device ID): 0 the main one (workspaces y u i o p), 1 the right one,
2 the left one. Discord opens on the right and Spotify on `p`; each only where
it first opens, so moving it later sticks. Firefox has no such rule: it would
also pull every tab dragged out to another monitor back to the left one, and
komorebi leaves a window it moves that way hidden in an empty tile. On another PC the IDs won't match; `komorebic monitor-information`
lists the right ones.

## Firefox profiles

Firefox opens without asking for a profile (the switcher's "show when Firefox
opens" is off), and goes to the main one (`*.default-release`). Other profiles
in the switcher (Miu) make themselves the default whenever they start, so
`mediakey` sets it back each time a new Firefox window appears
(`mediakey firefox-default` does it once). It also retiles shortly after: Firefox
ignores komorebi's first move while it starts, and would otherwise sit on top of
the window it was tiled next to.

## Default apps

`defaults/defaults.tsv`: videos, music and pictures in mpv, web and PDF in
Firefox, text and code in nvim. Windows 11 doesn't let tools set defaults,
so `mico windows` registers "mpv (mico)" and "nvim (mico)" with all their
types, and **Win, `defaults`** lists any type that's wrong and opens that
app's page in Settings > Default apps to fix it (once per fresh install).
It also writes Windows Pro's "default associations" policy, which older
Windows versions apply at sign-in; 26H2 ignored it here.

Text files open in a new Windows Terminal window running nvim in the file's
folder (`scripts/open-in-nvim`, via WSL). Explorer, mpv, qView and
Photos windows always float in komorebi; hold Caps and drag any window to
move it, Caps + right-drag resizes (AltSnap, `altsnap/AltSnap.ini`). mpv's
next/previous and autoload skip a folder's pictures.

**Adding a program to search:** Win, `shortcut`, pick its .exe. It goes in
your Start menu folder (Flow and Windows search both read it), named after
the program, and that folder opens with it selected: F2 renames, Delete
removes. `m shortcut C:\path\app.exe "Name"` skips the dialog.

**Cleaning up Windows:** Win, `debloat`: the current
[Win11Debloat](https://github.com/Raphire/Win11Debloat) in its own window
(admin prompt) to pick ads, nags and preinstalled apps to remove. Not
declared here on purpose: it's maintained, so it keeps up with what new
Windows versions add. Run it again after big Windows updates;
`m debloat saved` loads `debloat.json`, everything picked on this PC so far (Win11Debloat's own settings format).

## WSL networking (LAN access)

`mico windows` puts WSL in mirrored networking mode (`[wsl2]
networkingMode=mirrored` in `%UserProfile%\.wslconfig`, other keys kept),
lets the Hyper-V firewall pass inbound traffic to the WSL VM, and removes
`netsh interface portproxy` rules, which mirrored mode makes unnecessary. Each
admin change is a UAC prompt, and only when needed. It never restarts WSL: when
it says so, run `wsl --shutdown` from Windows yourself. This is what lets
phones reach `mico subdomain` sites (main README) at the host's LAN IP.

## By hand

**Mouse (PRO X Superlight 2 Dex).** Settings live in onboard memory, so no
Logitech software runs. Set once with [OpenMouse](https://control.openmouse.app)
(Chrome/Edge), or G HUB in onboard-memory mode if OpenMouse can't see it:

```
DPI            800
side button 1  Ctrl+Alt+Shift+F11   Discord mute (mediakey turns it into F24)
side button 2  Ctrl+Alt+Shift+F12   mediakey
```

Map the buttons to the keys, not to G HUB's built-in "Play/Pause". That sends the
normal media key, which the browser grabs. Then uninstall G HUB and the old
Logitech Gaming Software.

**Discord.** Settings > Keybinds > Toggle Mute > press side button 1 (with
mediakey running, Discord records Ctrl+Alt+Shift+F24).

**Flow Launcher.** Quicklinks (`yt cats`, `spanish hola`) and commands with
`# top: yes` (like `ask`) work without the `m` keyword. Uninstall Raycast. Flow's hotkey (Win tap), Ctrl+N/P
navigation, theme and "ignore hotkey in fullscreen games" are in
`flow/settings.json`; only the keys listed there are managed, and
`mico windows` stops Flow to merge them (it rewrites the file on exit). Commands and quicklinks come from `m` (see the main README), not
Flow's own Web Searches; `mico windows` installs the `m` plugin
(`windows/flow-m/`) into Flow and restarts it when the plugin changes.

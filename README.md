# mico

Your Arch laptop and Arch-on-WSL, as a git repo. You forgot how this works.
That is fine. You almost never need the internals.

Nix owns CLI tools and their configs. Pacman owns the kernel, drivers, desktop,
GUI, `gcc`/`base-devel`, the `zsh` binary, `vim`/`nano`, `openssh`, and `podman`.
AUR packages go in `packages/aur-*.txt` and get installed by paru.

After the first switch, `mico` is on PATH everywhere.

```
mico switch              apply nix home config          (used to be hms)
mico update              bump flake.lock, then switch
mico bootstrap           first boot / re-run machine setup
mico install             open packages/ in nvim
mico install mesa        add to packages/common.txt, then bootstrap
mico check               report pacman drift, change nothing
mico lint                format and lint this repo
mico windows             WSL: Windows apps and configs (windows/README.md)
m                        every thought as a command (see "m" below)
```

`hms` still works. It is just `mico switch`.

## First time

```bash
sudo pacman -S --needed git
git clone https://github.com/Miconen/.mico.git ~/.mico
~/.mico/bootstrap.sh
```

Safe to re-run. Use `--dry-run` on a machine you care about.

On WSL, put this in `/etc/wsl.conf` on the Windows side, then `wsl --shutdown`:

```ini
[boot]
systemd=true

[interop]
appendWindowsPath=false
```

systemd is mandatory. The nix daemon needs it. Turning off Windows PATH stops
`code.exe` from shadowing nix binaries. You lose `code` and `explorer.exe` in
the shell. That is the trade.

Until the first successful switch, there is no `mico` on PATH. Run
`~/.mico/bootstrap.sh` (or `~/.mico/scripts/mico bootstrap`) once, then forget
the path.

## Adding a package

Try it first. Nothing gets installed.

```bash
, cowsay hello              # one-off from nixpkgs
nsearch ripgrep             # search nixpkgs
nwhich bin/ffmpeg           # which package provides this binary
```

Want to keep it? It depends what it is.

**CLI tool.** Open `home/common.nix` (`pkgconf`) and add a line to
`home.packages`. If home-manager has a `programs.*` module for it, use that
instead. The module also owns the config, which is why btop settings survive a
new machine and a first-run `btop.conf` does not. Then:

```bash
mico switch
```

**System / GUI / kernel thing.**

```bash
mico install mesa                 # packages/common.txt, both machines
mico install --local hyprland     # packages/arch.txt or wsl.txt
mico install --aur something      # packages/aur-common.txt
mico install                      # just open the folder in nvim
```

That writes the list, then runs bootstrap so pacman/paru actually install it.

Two rules you will break if you are tired:

- Never `nix profile install`. Invisible to this repo. Drifts between machines.
- Never put `gcc` or `zsh` in the nix profile. gcc shadows pacman's and breaks
  makepkg. A store login shell can lock you out after GC.

New files under `home/` need `git add` before switch. Flakes silently ignore
untracked files. Editing an already-tracked file without committing is fine.

## Daily

```bash
mico switch                 # apply home.nix changes
mico update                 # flake.lock + switch
mico bootstrap              # pacman/AUR + the rest of machine setup
mico check                  # did you pacman -S something and forget?
mico lint                   # before a push, or whenever
```

```bash
capture mico windows --dry-run  # run it, show output, copy "$ cmd" + output
make |& capture                 # or pipe into it
```

`mico switch` prints a package diff, syntax-checks `~/.zshrc`, then execs zsh.
That last bit matters. home-manager will happily write a `.zshrc` that does not
parse.

```bash
zshconf                     # home/zsh.nix
nixconf                     # flake.nix
pkgconf                     # home/common.nix
```

`nix flake check` builds both hosts. CI does the same on every push.

## Neovim

Config is `.config/nvim` in this repo. `~/.config/nvim` is an out-of-store
symlink into the working tree, because lazy.nvim writes `lazy-lock.json` and a
store path is read-only. Plugin updates show up as a dirty lockfile. Commit it.

After pulling a commit that moves the lockfile, `:Lazy restore` then `:TSUpdate`.
Mismatched treesitter parsers crash highlighting. This is not optional.

## Zellij

Mode entry is Alt, not Ctrl. Globally, zellij only eats Ctrl-g and Ctrl-q.

```
Alt-p    pane      Alt-t    tab       Alt-r    resize
Alt-s    scroll    Alt-m    move
Alt-d    detach    Alt-n    new pane  Alt-h/j/k/l  move focus
Ctrl-g   lock               Ctrl-q    quit (kills the session)
```

Config changes need a new session. zellij reads config when the server starts,
and `session_serialization` resurrects the old layout on attach. `mico switch`
alone re-execs zsh *inside* the existing session and looks like a no-op.

```bash
zreload                     # delete the `main` session
```

The terminal closes. Open a new one.

## Syncthing

Laptop only. Pairing is declarative in `hosts/arch.nix`. Do not accept devices
or folders in the web UI. `overrideDevices` / `overrideFolders` delete anything
you click on the next switch.

GUI is `http://127.0.0.1:8384`. Localhost only, no password, which is why no
secret lives in this public repo.

This machine's own device ID does not need declaring. Get it with
`syncthing device-id` if a phone or the desktop needs it.

## When it breaks

**Broken shell after a switch.** Keep a second terminal open while editing
`zsh.nix`. Roll back with:

```bash
home-manager generations
/nix/store/<hash>-home-manager-generation/activate
```

**`nix` not found.** Current shell: `. /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh`

**`compgen: command not found` during an AUR build.** A nix bash won on PATH.
`readlink -f "$(command -v bash)"` should be `/usr/bin/bash`. If not:
`PATH=/usr/bin:$PATH makepkg -si`

**`--check` reports a `*-debug` package.** `sudo pacman -Rns paru-bin-debug`

**Clipboard does nothing in WSL.** `pbcopy`/`pbpaste` are the wrappers. They
prefer WSLg, then fall back to `clip.exe`.

**Playwright headed mode fails with `libnspr4.so: cannot open shared object
file`.** Headless mode's `headless_shell` binary has few dependencies; headed
mode needs the full `chrome` binary's runtime libs, added to
`packages/wsl.txt`. Re-run `mico bootstrap` after pulling.

**Playwright against Windows Chrome (`win-chrome-debug`) can't connect.** Chrome's
CDP port only binds to Windows' loopback, unreachable from NAT-mode WSL. One-time,
in an elevated PowerShell:

```powershell
netsh interface portproxy add v4tov4 listenaddress=0.0.0.0 listenport=9223 connectaddress=127.0.0.1 connectport=9222
New-NetFirewallRule -DisplayName "WSL Chrome CDP 9223" -Direction Inbound -Protocol TCP -LocalPort 9223 -RemoteAddress 172.16.0.0/12 -Action Allow
```

The shell exports `PW_CDP_URL` pointing at that. That is NAT mode only: in
mirrored mode (which `mico subdomain` uses) `PW_CDP_URL` is plain
`http://127.0.0.1:9222`, no portproxy needed. If loopback-only servers (Vite)
stop being reachable from Windows browsers in mirrored mode, bind them to
`0.0.0.0` or open them through `mico subdomain`.

**Prompt glyphs are tofu.** Restart kitty. It already has Maple Mono NF.

## Dev sites on the LAN (`mico subdomain`)

WSL only. Any project becomes `https://<name>.lan.miconen.dev`, reachable from
the phone; visiting a stopped one starts it.

```
mico subdomain add blog -- pnpm dev --port {port} --host 127.0.0.1
mico subdomain add api --port 8080 -- go run .   # app hardcodes :8080
mico subdomain add game --fixed 8080 -- make run  # own :8080, host network
mico subdomain add other --proxy 8080            # just route; you start it
mico subdomain run blog                          # start now, follow log, Ctrl-C stops
mico subdomain ls | stop blog | logs blog | rm blog
```

The command runs in its directory (cwd at `add`, or `--dir`) with
`PORT=<assigned>`, `{port}` replaced. Assigned ports are fixed, from 18000 up.
`--port N` runs the app in its own network namespace (pasta) with N mapped to
the assigned port, so two apps can both hardcode :8080. `--fixed P` keeps the
app on its own :P in the host network (for apps that also need fixed loopback
ports, which pasta would hide); it still starts on visit, and if :P already
answers (started by hand) that is used instead. `--proxy P` only
routes the name to :P, for things you always start yourself; mico never starts
or stops those.

How: Caddy (user service `mico-caddy`) serves `*.lan.miconen.dev` on :443
with one wildcard certificate from Let's Encrypt via Cloudflare DNS-01 (.dev
is HSTS-preloaded, so browsers refuse plain http); :80 only redirects. Each
name proxies to its port; while that's down Caddy falls back to `mico-waker`
(127.0.0.1:2020), which starts the site and shows a page that refreshes until
it's up. Registry `~/.config/mico/sites.tsv`, logs
`~/.local/state/mico/sites/`. Code in `tools/mico-waker`, services in
`home/sites.nix` (the domain is set there).

Setup, once:

1. Cloudflare DNS: `*.lan` A record to the Windows host's LAN IP, DNS only
   (not proxied).
2. Cloudflare API token (My Profile > API Tokens > Create > "Edit zone DNS"
   template): permission Zone > DNS > Edit, zone resources: the domain only.
   Then `printf 'CLOUDFLARE_API_TOKEN=%s\n' '<token>' > ~/.config/mico/cloudflare.env && chmod 600 ~/.config/mico/cloudflare.env`.
   Without it `mico-caddy` stops with a message saying so.
3. `mico bootstrap` (lets user services bind :80 and :443), `mico switch`,
   `mico windows` (mirrored networking, Hyper-V firewall), then
   `wsl --shutdown` from Windows.

## m: every thought as a command

`commands/` is a folder of small scripts; each file is a command, each line of
`commands/links.tsv` a quicklink. Same names in the terminal and in Flow
Launcher on Windows (`m` keyword).

```
m                              pick one (fzf)
m install vlc                  run one
m gh flow plugin               quicklink: {q} in the URL = the rest
m new pomodoro 25 min timer    make one: template, then the editor
m new --ai pomodoro ...        same, but claude/opencode writes it ($MICO_AI)
m link yt 'https://youtube.com/results?search_query={q}' YouTube
m idea pause spotify in 30m    capture now, build later (commands/IDEAS.md)
m friend Aki Tokyo             add to the bar clock's hover (commands/friends.local, not committed)
m edit install                 open it
```

A command file's first comment line is its description. Optional `# args:`
shows a hint, `# run: background` runs it from the launcher without a window.
In Flow, text that matches nothing offers "save idea" and "make it a command".

AI is optional. `--ai` (and the launcher's "let it write it") only appears when
a tool can actually run: claude logged in with a paid plan or API key, else
opencode with a stored credential. `MICO_AI=off` hides it. If the AI fails or
writes nothing, you land in the editor anyway.

## Windows

The Windows side (komorebi, the media button, winget apps) lives in
`windows/` and is applied from WSL with `mico windows`. See
[windows/README.md](windows/README.md).

## Layout

```
bootstrap.sh         first boot, and what `mico bootstrap` runs
scripts/mico         the command
flake.nix            nixpkgs + home-manager
home/                zsh, git, tools, packages
hosts/               arch.nix, wsl.nix
packages/            pacman and AUR lists
config/              zellij, kitty, bat, podman, claude skills
windows/             Windows: winget apps, komorebi, mediakey, Flow plugin
tools/mico-waker     mico subdomain: starts dev sites on first visit (Rust)
commands/            m: one file per command, links.tsv for quicklinks
.config/nvim         neovim
```

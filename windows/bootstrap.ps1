# First boot on a bare Windows install. Safe to re-run; each step checks first.
#
#   irm https://raw.githubusercontent.com/Miconen/.mico/main/windows/bootstrap.ps1 | iex
#
# 1. WSL itself (admin prompt, then a reboot, then run this again)
# 2. the Arch distro, a sudo user, /etc/wsl.conf
# 3. inside Arch: clone ~/.mico, bootstrap.sh, then `mico windows`, which
#    installs the winget apps and Windows-side configs. From then on
#    everything runs from WSL.

$ErrorActionPreference = 'Stop'
$Distro = 'archlinux'
$User = 'miso'
$Repo = 'https://github.com/Miconen/.mico.git'

# wsl.exe prints UTF-16 unless told otherwise, which breaks -contains.
$env:WSL_UTF8 = '1'

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Blue }

# Runs a bash script inside the distro. Shipped as base64 to a file so quoting
# and CRLF never reach bash, and run from the file so prompts get the terminal.
function Invoke-Arch($as, $script) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($script -replace "`r", ''))
    $b64 = [Convert]::ToBase64String($bytes)
    wsl.exe -d $Distro -u $as --exec sh -c "echo $b64 | base64 -d > /tmp/mico-step.sh"
    wsl.exe -d $Distro -u $as --exec bash /tmp/mico-step.sh
    if ($LASTEXITCODE -ne 0) { throw "step failed inside $Distro (exit $LASTEXITCODE)" }
}

Step 'WSL'
wsl.exe --status *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Installing WSL. Approve the admin prompt.'
    Start-Process wsl.exe -ArgumentList '--install', '--no-distribution' -Verb RunAs -Wait
    Write-Host 'Reboot, then run this script again.' -ForegroundColor Yellow
    return
}
Write-Host '  - WSL present'

Step "Distro ($Distro)"
if ((wsl.exe --list --quiet) -contains $Distro) {
    Write-Host "  - $Distro already installed"
} else {
    wsl.exe --install $Distro --no-launch
    if ($LASTEXITCODE -ne 0) { throw "wsl --install $Distro failed" }
}

Step "User ($User)"
wsl.exe -d $Distro -u root --exec id -u $User *> $null
if ($LASTEXITCODE -eq 0) {
    Write-Host "  - $User exists"
} else {
    Invoke-Arch root @"
set -euo pipefail
pacman-key --init
pacman-key --populate archlinux
pacman -Syu --noconfirm --needed sudo git base-devel
useradd -m -G wheel -s /bin/bash $User
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/wheel
chmod 440 /etc/sudoers.d/wheel
cat > /etc/wsl.conf <<'CONF'
[boot]
systemd=true

[user]
default=$User

[interop]
appendWindowsPath=false
CONF
"@
    Write-Host "Choose a password for $User (sudo asks for it):"
    wsl.exe -d $Distro -u root --exec passwd $User
    # wsl.conf (systemd, default user) is only read on a fresh start.
    wsl.exe --terminate $Distro
}

Step 'Repo, Linux bootstrap, then the Windows side'
Invoke-Arch $User @"
set -euo pipefail
cd ~
[ -d ~/.mico ] || git clone $Repo ~/.mico
~/.mico/bootstrap.sh
~/.mico/scripts/mico windows
"@

Write-Host "`nDone. Sign out and back in so komorebi, whkd and mediakey start." -ForegroundColor Green
Write-Host 'Then the by-hand steps in windows/README.md.'

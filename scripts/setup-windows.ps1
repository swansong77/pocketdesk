# PocketDesk One-Stop Setup Tool for Windows 10/11 (PowerShell)
# Installs and verifies Tailscale, PocketDesk Host (pd-agent), Windows Firewall rules,
# and/or PocketDesk Desktop Client (plus optional Android APK download/adb install).
#
# One-liner usage:
#   irm https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/setup-windows.ps1 | iex
# Parameterized usage:
#   .\scripts\setup-windows.ps1 -Role Both -InstallDir D:\Apps\PocketDesk -ConfigureFirewall -StartServe

[CmdletBinding()]
param(
    [ValidateSet("", "Host", "Client", "Both", "Proxy", "Doctor")]
    [string]$Role = "",
    [string]$InstallDir = "",
    [switch]$SkipTailscale,
    [switch]$ConfigureFirewall,
    [switch]$Tray,
    [switch]$AutoStart,
    [switch]$NoAutoStart,
    [switch]$InstallService,
    [switch]$StartServe,
    [switch]$FromSource,
    [switch]$Android,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"
$Repo = "swansong77/pocketdesk"
$DefaultInstallRoot = Join-Path $env:LOCALAPPDATA "PocketDesk"
$InstallMetaDir = Join-Path $env:APPDATA "PocketDesk"
$InstallRootFile = Join-Path $InstallMetaDir "install-root.txt"
$InstallRoot = $DefaultInstallRoot
$BinDir = Join-Path $InstallRoot "bin"
$ClientDir = Join-Path $InstallRoot "client"
$SrcDir = Join-Path $InstallRoot "src"
$ExePath = Join-Path $BinDir "pd-agent.exe"
$ClientExePath = Join-Path $ClientDir "pocketdesk_client.exe"

function Resolve-InstallRoot([string]$SelectedRole) {
    if ($SelectedRole -eq "Doctor") {
        if ($InstallDir -ne "") {
            $script:InstallRoot = $InstallDir
        } elseif (Test-Path $InstallRootFile) {
            $saved = (Get-Content -Path $InstallRootFile -Raw).Trim()
            if ($saved) { $script:InstallRoot = $saved }
        }
    } elseif ($InstallDir -ne "") {
        $script:InstallRoot = $InstallDir
    } elseif (-not $Yes -and [Environment]::UserInteractive) {
        Write-Host ""
        Write-Host "Installation Location:"
        Write-Host "  1) Standard path ($DefaultInstallRoot)"
        Write-Host "  2) Custom folder (e.g. D:\Apps\PocketDesk)"
        Write-Host ""
        $loc = Read-Host "Select install location [1-2, default 1]"
        if ($loc -eq "2") {
            $custom = Read-Host "Enter custom installation directory"
            if ([string]::IsNullOrWhiteSpace($custom)) {
                throw "Custom installation directory cannot be empty."
            }
            $script:InstallRoot = $custom.Trim().TrimEnd('\', '/')
        }
    }

    $script:BinDir = Join-Path $script:InstallRoot "bin"
    $script:ClientDir = Join-Path $script:InstallRoot "client"
    $script:SrcDir = Join-Path $script:InstallRoot "src"
    $script:ExePath = Join-Path $script:BinDir "pd-agent.exe"
    $script:ClientExePath = Join-Path $script:ClientDir "pocketdesk_client.exe"

    if ($SelectedRole -ne "Doctor") {
        New-Item -ItemType Directory -Force -Path $InstallMetaDir | Out-Null
        Set-Content -Path $InstallRootFile -Value $script:InstallRoot -NoNewline
        Write-Step "Install location: $script:InstallRoot"
    }
}

function Write-Step([string]$msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "  [OK] $msg" -ForegroundColor Green }
function Write-Warn([string]$msg) { Write-Host "  [!]  $msg" -ForegroundColor Yellow }

function Confirm-Action([string]$prompt) {
    if ($Yes) { return $true }
    try {
        if (-not [Environment]::UserInteractive) { return $true }
        $ans = Read-Host "$prompt [Y/n]"
        return ([string]::IsNullOrWhiteSpace($ans) -or $ans -match '^[Yy]')
    } catch {
        return $true
    }
}

function Select-SetupRole {
    if ($Role -ne "") { return $Role }
    if ($Yes -or -not [Environment]::UserInteractive) { return "Host" }
    Write-Host ""
    Write-Host "PocketDesk One-Stop Setup (Windows)"
    Write-Host "  1) Host PC        (share this PC + Tailscale + Firewall + QR pairing)"
    Write-Host "  2) Desktop Client (control other PCs + Tailscale)"
    Write-Host "  3) Host + Client  (full two-way PC-to-PC + Tailscale)"
    Write-Host "  4) WoL Proxy Node (headless Wake-on-LAN proxy over Tailscale)"
    Write-Host "  5) Doctor Check   (verify Tailscale, pd-agent, firewall & client)"
    Write-Host ""
    $pick = Read-Host "Select option [1-5, default 1]"
    switch ($pick) {
        ""  { return "Host" }
        "1" { return "Host" }
        "2" { return "Client" }
        "3" { return "Both" }
        "4" { return "Proxy" }
        "5" { return "Doctor" }
        default { throw "Invalid selection: $pick" }
    }
}

function Find-TailscaleExe {
    $cmd = Get-Command tailscale -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $std = "C:\Program Files\Tailscale\tailscale.exe"
    if (Test-Path $std) { return $std }
    return $null
}

function Ensure-Tailscale {
    $tsExe = Find-TailscaleExe
    if (-not $tsExe) {
        Write-Step "Tailscale not detected; installing official Tailscale..."
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            winget install -e --id Tailscale.Tailscale --accept-source-agreements --accept-package-agreements
            $tsExe = Find-TailscaleExe
        } else {
            Write-Warn "winget not found. Install Tailscale from https://tailscale.com/download/windows and re-run."
            return
        }
    }

    if (-not $tsExe) {
        Write-Warn "Tailscale installed, but CLI not found yet (restart terminal after Tailscale setup)."
        return
    }
    Write-Ok "Tailscale found: $tsExe"

    $ipnExe = "C:\Program Files\Tailscale\tailscale-ipn.exe"
    if (Test-Path $ipnExe) {
        Start-Process -FilePath $ipnExe -ErrorAction SilentlyContinue
    }

    $raw = & $tsExe status --json 2>$null
    if ($LASTEXITCODE -eq 0 -and $raw) {
        try {
            $parsed = $raw | ConvertFrom-Json
            if ($parsed.BackendState -ne "Running") {
                Write-Warn "Tailscale backend state: $($parsed.BackendState)"
                if (Confirm-Action "Sign into Tailscale now ('tailscale up')?") {
                    & $tsExe up
                    $raw = & $tsExe status --json 2>$null
                    if ($raw) { $parsed = $raw | ConvertFrom-Json }
                }
            }
            $ips = @($parsed.Self.TailscaleIPs)
            $ip4 = ($ips | Where-Object { $_ -like "*.*" } | Select-Object -First 1)
            $dns = ($parsed.Self.DNSName -replace '\.$', '')
            if ($ip4) {
                Write-Ok "Tailscale active: $ip4 ($dns)"
            } else {
                Write-Warn "Tailscale not authenticated yet. Click the Tailscale tray icon to sign in."
            }
        } catch {
            Write-Warn "Could not parse tailscale status --json."
        }
    } else {
        Write-Warn "Tailscale service is not running yet. Open Tailscale from Start Menu and sign in."
    }
}

function Add-ToUserPath([string]$dir) {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if (-not $userPath) { $userPath = "" }
    if ($userPath.Split(';') -notcontains $dir) {
        $next = if ($userPath.Trim()) { "$userPath;$dir" } else { $dir }
        [Environment]::SetEnvironmentVariable("Path", $next, "User")
        $env:Path = "$env:Path;$dir"
        Write-Ok "Added $dir to User PATH"
    }
}

function Ensure-RepoSource {
    if ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot "..\host\Cargo.toml"))) {
        return (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw "git is required to build from source."
    }
    if (Test-Path (Join-Path $SrcDir ".git")) {
        git -C $SrcDir fetch --depth 1 origin main
        git -C $SrcDir checkout -B main origin/main
    } else {
        git clone --depth 1 --branch main "https://github.com/$Repo.git" $SrcDir
    }
    return $SrcDir
}

function Install-PocketDeskHost {
    New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
    $done = $false
    if (-not $FromSource) {
        $url = "https://github.com/$Repo/releases/latest/download/pocketdesk-host-windows-x86_64.zip"
        $zip = Join-Path $env:TEMP "pocketdesk-host-windows-x86_64.zip"
        Write-Step "Downloading prebuilt pd-agent.exe from GitHub Releases..."
        try {
            Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
            Expand-Archive -Path $zip -DestinationPath $BinDir -Force
            Remove-Item -Force $zip -ErrorAction SilentlyContinue
            if (Test-Path $ExePath) {
                $done = $true
                Write-Ok "Installed host agent: $ExePath"
            }
        } catch {
            Write-Warn "Prebuilt release download failed; falling back to source build..."
        }
    }

    if (-not $done) {
        if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
            throw "Rust/Cargo is required for source builds (https://rustup.rs)."
        }
        $repoDir = Ensure-RepoSource
        Push-Location (Join-Path $repoDir "host")
        try {
            cargo build --release -p pd-agent
            Copy-Item "target\release\pd-agent.exe" $ExePath -Force
            Write-Ok "Built & installed host agent: $ExePath"
        } finally {
            Pop-Location
        }
    }

    Add-ToUserPath $BinDir

    if ($ConfigureFirewall -or (Confirm-Action "Allow PocketDesk port 47989/TCP & pd-agent.exe through Windows Firewall?")) {
        try {
            $ruleName = "PocketDesk Host (47989 TCP)"
            if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
                New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort 47989 -Profile Private,Public -Action Allow | Out-Null
            }
            $progRule = "PocketDesk Agent Program"
            if (-not (Get-NetFirewallRule -DisplayName $progRule -ErrorAction SilentlyContinue)) {
                New-NetFirewallRule -DisplayName $progRule -Direction Inbound -Program $ExePath -Profile Private,Public -Action Allow | Out-Null
            }
            Write-Ok "Configured Windows Firewall rules for PocketDesk."
        } catch {
            Write-Warn "Firewall rule creation requires an elevated Administrator PowerShell (skipped cleanly)."
        }
    }

    if (-not $NoAutoStart) {
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($AutoStart -or $InstallService -or (Confirm-Action "Auto-start PocketDesk Host automatically after restarting this PC?")) {
            $autoArgs = @("--enable-autostart")
            if ($ChosenRole -eq "Proxy") { $autoArgs += "--headless-proxy" }
            & $ExePath @autoArgs
            Write-Ok "Enabled auto-start on login/restart."

            if ($InstallService -or $isAdmin) {
                & $ExePath --install-service
            } else {
                Write-Warn "Running without Administrator: installed per-user auto-start. For pre-login boot / Lock Screen / UAC support, run as Admin: pd-agent --install-service"
            }
        }
    }

    Write-Step "Running host setup diagnostics..."
    & $ExePath --setup-check
}

function Install-PocketDeskClient {
    New-Item -ItemType Directory -Force -Path $ClientDir | Out-Null
    $url = "https://github.com/$Repo/releases/latest/download/pocketdesk-client-windows-x86_64.zip"
    $zip = Join-Path $env:TEMP "pocketdesk-client-windows-x86_64.zip"
    Write-Step "Downloading PocketDesk Windows Client from GitHub Releases..."
    Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $ClientDir -Force
    Remove-Item -Force $zip -ErrorAction SilentlyContinue

    if (-not (Test-Path $ClientExePath)) {
        $found = Get-ChildItem -Path $ClientDir -Filter "pocketdesk_client.exe" -Recurse | Select-Object -First 1
        if ($found) { $script:ClientExePath = $found.FullName }
    }

    if (Test-Path $ClientExePath) {
        Write-Ok "Installed desktop client: $ClientExePath"
        try {
            $wsh = New-Object -ComObject WScript.Shell
            $startMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\PocketDesk.lnk"
            $shortcut = $wsh.CreateShortcut($startMenu)
            $shortcut.TargetPath = $ClientExePath
            $shortcut.WorkingDirectory = (Split-Path $ClientExePath -Parent)
            $shortcut.Save()
            Write-Ok "Created Start Menu shortcut: PocketDesk"
        } catch {
            Write-Warn "Could not create Start Menu shortcut."
        }
    } else {
        Write-Warn "pocketdesk_client.exe not found after extraction."
    }
}

function Get-AndroidClientApk {
    $dlDir = Join-Path $HOME "Downloads"
    New-Item -ItemType Directory -Force -Path $dlDir | Out-Null
    $apkPath = Join-Path $dlDir "pocketdesk-client-android.apk"
    Write-Step "Downloading Android APK to $apkPath..."
    Invoke-WebRequest -Uri "https://github.com/$Repo/releases/latest/download/pocketdesk-client-android.apk" -OutFile $apkPath -UseBasicParsing
    Write-Ok "Saved: $apkPath"
    if (Get-Command adb -ErrorAction SilentlyContinue) {
        $adbOut = & adb devices
        if ($adbOut -match "\tdevice$") {
            if (Confirm-Action "Detected Android device via adb. Install APK now?") {
                & adb install -r $apkPath
                Write-Ok "Installed APK onto attached Android device."
            }
        }
    }
}

function Invoke-Doctor {
    Write-Host ""
    Write-Step "PocketDesk One-Stop Doctor (Windows)"
    $tsExe = Find-TailscaleExe
    if ($tsExe) {
        Write-Ok "Tailscale CLI: $tsExe"
        $raw = & $tsExe status --json 2>$null
        if ($LASTEXITCODE -eq 0 -and $raw) {
            $p = $raw | ConvertFrom-Json
            $ips = @($p.Self.TailscaleIPs)
            $ip4 = ($ips | Where-Object { $_ -like "*.*" } | Select-Object -First 1)
            $dns = ($p.Self.DNSName -replace '\.$', '')
            $onlinePeers = @($p.Peer.PSObject.Properties | Where-Object { $_.Value.Online }).Count
            Write-Host "       State=$($p.BackendState) IP=$ip4 MagicDNS=$dns OnlinePeers=$onlinePeers"
        } else {
            Write-Warn "Tailscale daemon not active."
        }
    } else {
        Write-Warn "Tailscale not installed."
    }

    if (Test-Path $ExePath) {
        Write-Ok "Host agent: $ExePath"
        & $ExePath --setup-check
    } else {
        Write-Warn "Host agent not installed ($ExePath)."
    }

    if (Test-Path $ClientExePath) {
        Write-Ok "Desktop client: $ClientExePath"
    } else {
        Write-Warn "Desktop client not installed ($ClientExePath)."
    }
    Write-Host ""
}

$ChosenRole = Select-SetupRole
Resolve-InstallRoot $ChosenRole
if ($ChosenRole -eq "Doctor") {
    Invoke-Doctor
    exit 0
}

if (-not $SkipTailscale) {
    Ensure-Tailscale
}

switch ($ChosenRole) {
    "Host" {
        Install-PocketDeskHost
    }
    "Proxy" {
        Install-PocketDeskHost
    }
    "Client" {
        Install-PocketDeskClient
    }
    "Both" {
        Install-PocketDeskHost
        Install-PocketDeskClient
    }
}

if ($Android) {
    Get-AndroidClientApk
}

Invoke-Doctor

if ($Tray) {
    Start-Process -FilePath $ExePath -ArgumentList "--tray"
} elseif ($StartServe) {
    if ($ChosenRole -eq "Proxy") {
        & $ExePath --setup-check --headless-proxy --port 47989 --print-qr
    } else {
        & $ExePath --setup-check --serve --print-qr
    }
} else {
    Write-Host "Next steps:"
    if ($ChosenRole -in @("Host", "Both")) {
        Write-Host "  * Start hosting + QR:      pd-agent --setup-check --serve --print-qr"
        Write-Host "  * Start Windows Tray UI:   pd-agent --tray"
        Write-Host "  * Auto-start on restart:   pd-agent --enable-autostart (or --install-service as Admin)"
    } elseif ($ChosenRole -eq "Proxy") {
        Write-Host "  * Start WoL Proxy + QR:    pd-agent --headless-proxy --port 47989 --print-qr"
    }
    if ($ChosenRole -in @("Client", "Both")) {
        Write-Host "  * Launch Desktop Client:   & `"$ClientExePath`""
    }
}

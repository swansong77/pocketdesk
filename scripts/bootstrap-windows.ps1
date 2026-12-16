# Remote GitHub installer for PocketDesk on Windows 10/11 (PowerShell).
# One-liner usage:
#   irm https://raw.githubusercontent.com/swansong77/pocketdesk/main/scripts/bootstrap-windows.ps1 | iex

param(
    [switch]$FromSource,
    [switch]$Tray,
    [switch]$InstallService
)

$ErrorActionPreference = "Stop"
$Repo = "swansong77/pocketdesk"
$InstallRoot = Join-Path $env:LOCALAPPDATA "PocketDesk"
$BinDir = Join-Path $InstallRoot "bin"
$SrcDir = Join-Path $InstallRoot "src"
$ExePath = Join-Path $BinDir "pd-agent.exe"

New-Item -ItemType Directory -Force -Path $BinDir | Out-Null

$InstalledFromRelease = $false
if (-not $FromSource) {
    $AssetUrl = "https://github.com/$Repo/releases/latest/download/pocketdesk-host-windows-x86_64.zip"
    $ZipPath = Join-Path $env:TEMP "pocketdesk-host-windows-x86_64.zip"
    Write-Host "==> Checking GitHub Releases for prebuilt pd-agent.exe..."
    try {
        Invoke-WebRequest -Uri $AssetUrl -OutFile $ZipPath -UseBasicParsing
        Expand-Archive -Path $ZipPath -DestinationPath $BinDir -Force
        Remove-Item -Force $ZipPath -ErrorAction SilentlyContinue
        if (Test-Path $ExePath) {
            $InstalledFromRelease = $true
            Write-Host "==> Downloaded prebuilt binary to $ExePath"
        }
    } catch {
        Write-Host "==> Prebuilt release not available yet; building from GitHub source..."
    }
}

if (-not $InstalledFromRelease) {
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw "git is required to build from source. Install Git for Windows and re-run."
    }
    if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
        throw "Rust/Cargo is required to build from source. Install via https://rustup.rs and re-run."
    }
    if (Test-Path (Join-Path $SrcDir ".git")) {
        git -C $SrcDir fetch --depth 1 origin main
        git -C $SrcDir checkout -B main origin/main
    } else {
        git clone --depth 1 --branch main "https://github.com/$Repo.git" $SrcDir
    }
    Push-Location (Join-Path $SrcDir "host")
    try {
        cargo build --release -p pd-agent
        Copy-Item "target\release\pd-agent.exe" $ExePath -Force
    } finally {
        Pop-Location
    }
}

# Add BinDir to User PATH if absent
$UserPath = [Environment]::GetEnvironmentVariable("Path", "User")
if (-not $UserPath) { $UserPath = "" }
if ($UserPath.Split(';') -notcontains $BinDir) {
    $NewPath = if ($UserPath.Trim()) { "$UserPath;$BinDir" } else { $BinDir }
    [Environment]::SetEnvironmentVariable("Path", $NewPath, "User")
    $env:Path = "$env:Path;$BinDir"
    Write-Host "==> Added $BinDir to User PATH"
}

Write-Host "==> Running host diagnostics..."
& $ExePath --setup-check

if ($InstallService) {
    & $ExePath --install-service
} elseif ($Tray) {
    Start-Process -FilePath $ExePath -ArgumentList "--tray"
} else {
    Write-Host ""
    Write-Host "PocketDesk Host ready at: $ExePath"
    Write-Host "Run interactive host + QR:  & `"$ExePath`" --serve --print-qr"
    Write-Host "Run Windows System Tray UI: & `"$ExePath`" --tray"
    Write-Host "Run as Lock-Screen Service: & `"$ExePath`" --install-service  (Admin PowerShell)"
}

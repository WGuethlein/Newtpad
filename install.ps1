# Newtpad installer for this repo. Builds release and hands the exe to its own
# built-in installer (`newtpad.exe --install`, src/program/install.odin), so there
# is ONE installer: the same code the Install button in Settings > About runs.
#
# It installs per user (no admin) to %LOCALAPPDATA%\Newtpad: the exe, a Start menu
# shortcut, the "Open with" registration for text_exts.txt, the user PATH and an
# entry in Settings > Apps. It deliberately does NOT try to seize the default
# .txt handler: Windows 10/11 protect that with a tamper-checked UserChoice hash,
# so the honest path is to appear in "Open with" and let you pick "Always use
# this app" once. See the note printed at the end.
#
#   .\install.ps1              build release, install
#   .\install.ps1 -SkipBuild   install whatever release exe is already in build\
#   .\install.ps1 -Uninstall   run the installed exe's own uninstall (it asks first)
#
# It never stops a running Newtpad: close it first. (Ending it would lose the
# text of unsaved tabs.)

param(
    [switch]$Uninstall,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'

$InstallDir = Join-Path $env:LOCALAPPDATA 'Newtpad'
$ExePath    = Join-Path $InstallDir 'newtpad.exe'

function Assert-NewtpadClosed {
    $running = Get-Process newtpad -ErrorAction SilentlyContinue
    if ($running) {
        throw "Newtpad is running (PID $($running.Id -join ', ')). Close it first, then run this again."
    }
}

# Run a GUI-subsystem exe and wait for its exit code (& would not wait).
function Invoke-Newtpad([string]$Exe, [string]$Arg) {
    $p = Start-Process -FilePath $Exe -ArgumentList $Arg -Wait -PassThru
    return $p.ExitCode
}

# --- uninstall ---------------------------------------------------------------

if ($Uninstall) {
    Assert-NewtpadClosed
    if (-not (Test-Path $ExePath)) { throw "Newtpad is not installed at $ExePath." }
    $code = Invoke-Newtpad $ExePath '--uninstall'
    if ($code -ne 0) { throw "The uninstall did not complete (exit $code). Its message box said why." }
    Write-Host "Newtpad uninstalled." -ForegroundColor Green
    return
}

# --- build -------------------------------------------------------------------

if (-not $SkipBuild) {
    Write-Host "Building release..."
    & (Join-Path $PSScriptRoot 'build.bat') release
    if ($LASTEXITCODE -ne 0) { throw "build failed" }
}

$source = Join-Path $PSScriptRoot 'build\newtpad.exe'
if (-not (Test-Path $source)) { throw "no exe at $source - run without -SkipBuild" }
# build\newtpad.exe is shared by the debug and release builds, so -SkipBuild could
# install a debug exe (audit 04-05). Read the PE header and the size; refuse anything
# that is not a release build, and say why. (A debug build also refuses --install.)
$kind = & (Join-Path $PSScriptRoot 'tools\exe_kind.ps1') -Path $source
if ($LASTEXITCODE -ne 0) { throw "refusing to install: $kind. Run .\build.bat release first." }
Write-Host $kind

# --- install -----------------------------------------------------------------

Assert-NewtpadClosed
$code = Invoke-Newtpad $source '--install'
switch ($code) {
    0 { }
    5 { Write-Host "Installed, but your user PATH was not changed: Windows could not read it as text." -ForegroundColor Yellow }
    4 { throw "Not installed: a newer Newtpad is installed already." }
    default { throw "The install failed (exit $code). The reason is in %APPDATA%\Newtpad\logs." }
}
if (-not (Test-Path $ExePath)) { throw "The install reported success, but there is no $ExePath." }

$size = [math]::Round((Get-Item $ExePath).Length / 1MB, 2)
Write-Host "Installed $ExePath ($size MB)"
Write-Host ""
Write-Host "Newtpad installed." -ForegroundColor Green
Write-Host ""
Write-Host "To make it the default for a file type (one time, per extension):"
Write-Host "  right-click a .txt -> Open with -> Choose another app -> Newtpad -> Always"
Write-Host ""
Write-Host "Windows guards the default-handler setting with a tamper-checked hash,"
Write-Host "so no installer can set it for you - that click is unavoidable."
Write-Host ""
Write-Host "Uninstall from Settings > Apps, or with:  .\install.ps1 -Uninstall"

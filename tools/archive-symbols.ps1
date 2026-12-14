# Keeps the symbols of one release: the exe, its PDB and (if any) its update
# signature, copied into <Root>\<Tag>\ after tools\pdb-match.ps1 has proved the
# PDB belongs to the exe. release.ps1 calls it after every signing step and
# before the tag, so the archived exe is byte-for-byte the uploaded one.
#
#   tools\archive-symbols.ps1 -Exe build\newtpad.exe -Pdb build\newtpad.pdb -Tag v0.139.0
#
# The PDB is NEVER uploaded: it holds every procedure name and the full source
# paths of the build machine. It stays in %USERPROFILE%\.newtpad-release\symbols. How to use it on a crash dump: HANDOFF 6fa.
#
# Exit 0 = archived, 1 = the PDB does not match or a copy failed.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Pdb,
    [Parameter(Mandatory = $true)][string]$Tag,
    [string]$Sig = '',
    # Durable and outside the repo, beside the release key, so deleting build\
    # or releasing from a worktree never loses them, and one folder backs up
    # both (owner question 1 of HANDOFF 6fa, answered by the orchestrator).
    [string]$Root = (Join-Path $env:USERPROFILE '.newtpad-release\symbols')
)
$ErrorActionPreference = 'Stop'

& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'pdb-match.ps1') -Exe $Exe -Pdb $Pdb
if ($LASTEXITCODE -ne 0) {
    Write-Host "archive-symbols: $Pdb is not the PDB of $Exe. Nothing was archived." -ForegroundColor Red
    exit 1
}

$dest = Join-Path $Root $Tag
try {
    New-Item -ItemType Directory -Force $dest | Out-Null
    # Fixed names, whatever the build called them: the exe records "newtpad.pdb"
    # (build.bat's /PDBALTPATH), and a debugger pointed at this folder looks for
    # that name.
    Copy-Item $Exe (Join-Path $dest 'newtpad.exe') -Force
    Copy-Item $Pdb (Join-Path $dest 'newtpad.pdb') -Force
    if ($Sig -and (Test-Path $Sig)) { Copy-Item $Sig (Join-Path $dest 'newtpad.exe.sig') -Force }
} catch {
    Write-Host "archive-symbols: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
$full = (Resolve-Path $dest).Path
Write-Host "  symbols kept in $full (not uploaded)" -ForegroundColor Green
exit 0

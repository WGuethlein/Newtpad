# The update signature for one release exe (installer/updater spec section 8).
# release.ps1 runs it before `git tag`; tools\sign\test.ps1 runs it on fixtures.
# Run from the repo root (newtpad-sign reads src\program\release_pubkey.txt).
#
#   exit 0  signed: <Exe>.sig is written and verified
#   exit 2  NOT signed, and that is allowed: release_pubkey.txt says `none` and
#           there is no private key (no key was ever made). Installed copies
#           refuse this update.
#   exit 1  STOP the release. A key is trusted (release_pubkey.txt holds one) but
#           the private key is missing, does not match, or signing failed. An
#           unsigned release then would be refused by every installed copy, so
#           it must never be published (red-team REVISE 3).
#
# The private key: $env:NEWTPAD_RELEASE_KEY, else
# %USERPROFILE%\.newtpad-release\release-ed25519.key. Never in the repo.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Signer
)
$sig = "$Exe.sig"
Remove-Item $sig -ErrorAction SilentlyContinue

$pubFile = 'src\program\release_pubkey.txt'
if (-not (Test-Path $pubFile)) { Write-Host "  STOP: $pubFile not found (run from the repo root)." -ForegroundColor Red; exit 1 }
$trusted = (Get-Content $pubFile -Raw).Trim() -ne 'none'

$keyFile = $env:NEWTPAD_RELEASE_KEY
if (-not $keyFile) { $keyFile = Join-Path $env:USERPROFILE '.newtpad-release\release-ed25519.key' }
$haveKey = Test-Path $keyFile

if (-not $trusted -and -not $haveKey) {
    Write-Host "  NOT SIGNED: no release key at $keyFile. Installed copies will refuse this update." -ForegroundColor Yellow
    Write-Host '  To make the key once: build\newtpad-sign.exe keygen, then commit src\program\release_pubkey.txt.' -ForegroundColor Yellow
    exit 2
}
if ($trusted -and -not $haveKey) {
    Write-Host "  STOP: release_pubkey.txt trusts a key, but there is no private key at $keyFile." -ForegroundColor Red
    Write-Host '  Restore the key from its backup (or set NEWTPAD_RELEASE_KEY). An unsigned release would be refused by every installed copy.' -ForegroundColor Red
    exit 1
}
# The key file's public key must be the one compiled into the exe. This also
# stops a key file made while release_pubkey.txt still says none.
& $Signer check
if ($LASTEXITCODE -ne 0) { Write-Host '  STOP: the release key does not match src\program\release_pubkey.txt.' -ForegroundColor Red; exit 1 }
& $Signer sign $Exe $sig
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $sig)) { Write-Host '  STOP: update signing failed.' -ForegroundColor Red; exit 1 }
Write-Host "  update signature: $sig" -ForegroundColor Green
exit 0

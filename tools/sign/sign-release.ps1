# The update signature for one release exe.
# release.ps1 runs it before `git tag`; tools\sign\test.ps1 runs it on fixtures.
# Run from the repo root (newtpad-sign reads src\program\release_pubkey.txt).
#
#   exit 0  signed: <Exe>.sig is written and verified
#   exit 2  NOT signed, and that is allowed: release_pubkey.txt says `none` and
#           there is no private key (no key was ever made). Installed copies
#           refuse this update.
#   exit 1  STOP the release. A key is trusted (release_pubkey.txt holds one) but
#           the private key is missing, does not match, cannot be opened here, or
#           signing failed. An unsigned release then would be refused by every
#           installed copy, so it must never be published.
#
# -CheckOnly: the same answers with nothing signed and nothing asked. release.ps1 does it
# first, so that a key that cannot sign stops a release before anything is built.
#
# The private key: $env:NEWTPAD_RELEASE_KEY, else
# %USERPROFILE%\.newtpad-release\release-ed25519.key, else the .protected.key beside it.
# Never in the repo. newtpad-sign finds it and says what is wrong with it. A key with a
# passphrase asks for it on the console, once, when it signs.
param(
    [string]$Exe = '',
    [Parameter(Mandatory = $true)][string]$Signer,
    [switch]$CheckOnly
)
if (-not $CheckOnly) {
    if (-not $Exe) { Write-Host '  STOP: -Exe is missing.' -ForegroundColor Red; exit 1 }
    $sig = "$Exe.sig"
    Remove-Item $sig -ErrorAction SilentlyContinue
}

$pubFile = 'src\program\release_pubkey.txt'
if (-not (Test-Path $pubFile)) { Write-Host "  STOP: $pubFile not found (run from the repo root)." -ForegroundColor Red; exit 1 }
$trusted = (Get-Content $pubFile -Raw).Trim() -ne 'none'

# The key file's public key must be one compiled into the exe. This also stops a key
# file made while release_pubkey.txt still says none. Exit 3: there is no key file.
& $Signer check --no-ask
$check = $LASTEXITCODE

if (-not $trusted -and $check -eq 3) {
    Write-Host '  NOT SIGNED: there is no release key. Installed copies will refuse this update.' -ForegroundColor Yellow
    Write-Host '  To make the key once: build\newtpad-sign.exe keygen, then commit src\program\release_pubkey.txt.' -ForegroundColor Yellow
    exit 2
}
if ($check -eq 3) {
    Write-Host '  STOP: release_pubkey.txt trusts a key, but the private key is not there.' -ForegroundColor Red
    Write-Host '  Restore the key from its backup, or set NEWTPAD_RELEASE_KEY to the spare (docs\release-keys.md). An unsigned release would be refused by every installed copy.' -ForegroundColor Red
    exit 1
}
if ($check -ne 0) { Write-Host '  STOP: the release key cannot sign this release. The reason is above.' -ForegroundColor Red; exit 1 }
if ($CheckOnly) { exit 0 }
& $Signer sign $Exe $sig
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $sig)) { Write-Host '  STOP: update signing failed.' -ForegroundColor Red; exit 1 }
Write-Host "  update signature: $sig" -ForegroundColor Green
exit 0

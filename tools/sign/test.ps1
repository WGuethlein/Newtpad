# Tests for the release-key tooling (HANDOFF 6ez, red-team REVISE 2 and 3):
# newtpad-sign keygen never replaces a trusted public key by accident, and
# sign-release.ps1 (the step release.ps1 runs before `git tag`) never lets a
# release out unsigned once a key is trusted.
#
#   .\tools\sign\test.ps1            from the repo root
#
# Everything happens in a temp folder with throwaway keys made by keygen there.
# The real key file and src\program\release_pubkey.txt are never read or written:
# NEWTPAD_RELEASE_KEY points into the temp folder for every call.
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$signer = Join-Path $root 'build\newtpad-sign.exe'
& odin build (Join-Path $root 'tools\sign') "-collection:src=$(Join-Path $root 'src')" "-out:$signer"
if ($LASTEXITCODE -ne 0) { Write-Host 'signtest: FAIL -- newtpad-sign did not build'; exit 1 }
$gate = Join-Path $PSScriptRoot 'sign-release.ps1'

$d = Join-Path $env:TEMP "newtpad-signtest-$PID"
Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue
$bad = 0
function Chk([bool]$ok, [string]$label) {
    if ($ok) { Write-Host "  ok   $label" } else { Write-Host "  FAIL $label"; $script:bad++ }
}
function New-Fixture([string]$name, [string]$pub) {
    $f = Join-Path $d $name
    New-Item -ItemType Directory -Force (Join-Path $f 'src\program') | Out-Null
    Set-Content -Encoding ascii (Join-Path $f 'src\program\release_pubkey.txt') $pub
    Set-Content -Encoding ascii (Join-Path $f 'src\program\version.odin') 'NEWTPAD_VERSION :: "0.138.0"'
    [IO.File]::WriteAllBytes((Join-Path $f 'newtpad.exe'), [byte[]](0x4D, 0x5A) + [byte[]](1..200))
    return $f
}
function Pub([string]$f) { (Get-Content (Join-Path $f 'src\program\release_pubkey.txt') -Raw).Trim() }
function Gate([string]$f) {
    Push-Location $f
    & powershell -NoProfile -ExecutionPolicy Bypass -File $gate -Exe (Join-Path $f 'newtpad.exe') -Signer $signer *> $null
    $c = $LASTEXITCODE
    Pop-Location
    return $c
}

Write-Host '-- keygen --'
$a = New-Fixture 'a' 'none'
$env:NEWTPAD_RELEASE_KEY = Join-Path $d 'a.key'
Push-Location $a; & $signer keygen *> $null; $c = $LASTEXITCODE; Pop-Location
Chk ($c -eq 0 -and (Test-Path $env:NEWTPAD_RELEASE_KEY) -and (Pub $a) -ne 'none') 'keygen from none: makes the key and writes the public key'
$trustedA = Pub $a
Remove-Item $env:NEWTPAD_RELEASE_KEY # the private key is lost
Push-Location $a; & $signer keygen *> $null; $c = $LASTEXITCODE; Pop-Location
Chk ($c -ne 0 -and (Pub $a) -eq $trustedA -and -not (Test-Path $env:NEWTPAD_RELEASE_KEY)) 'keygen while release_pubkey.txt holds a key (private key lost): refused, the trusted key unchanged'
Push-Location $a; $out = & $signer keygen --rotate 2>&1 | Out-String; $c = $LASTEXITCODE; Pop-Location
Chk ($c -eq 0 -and (Pub $a) -ne $trustedA -and $out -match 'REFUSE every later update') 'keygen --rotate: replaces it, and warns that installed copies refuse later updates'

Write-Host '-- sign-release.ps1, the step before git tag --'
$n = New-Fixture 'none' 'none'
$env:NEWTPAD_RELEASE_KEY = Join-Path $d 'missing.key'
$c = Gate $n
Chk ($c -eq 2 -and -not (Test-Path (Join-Path $n 'newtpad.exe.sig'))) "no key anywhere (none): unsigned allowed, exit 2 (got $c)"
$env:NEWTPAD_RELEASE_KEY = Join-Path $d 'missing.key'
$c = Gate $a
Chk ($c -eq 1) "a trusted key and no private key: STOP, exit 1 (got $c)"
$env:NEWTPAD_RELEASE_KEY = Join-Path $d 'a.key' # the rotated key: matches $a
$c = Gate $n
Chk ($c -eq 1) "a private key but release_pubkey.txt says none: STOP, exit 1 (got $c)"
$c = Gate $a
$sig = Join-Path $a 'newtpad.exe.sig'
Push-Location $a; & $signer verify (Join-Path $a 'newtpad.exe') $sig *> $null; $v = $LASTEXITCODE; Pop-Location
Chk ($c -eq 0 -and (Test-Path $sig) -and $v -eq 0) "the matching key: signed and verified, exit 0 (got $c, verify $v)"
$b = New-Fixture 'b' 'none'
$env:NEWTPAD_RELEASE_KEY = Join-Path $d 'b.key'
Push-Location $b; & $signer keygen *> $null; Pop-Location
$c = Gate $a # $a trusts the a key; b.key is another
Chk ($c -eq 1 -and -not (Test-Path $sig)) "another key: STOP, exit 1, no .sig left (got $c)"

Remove-Item Env:\NEWTPAD_RELEASE_KEY
Remove-Item -Recurse -Force $d
if ($bad) { Write-Host "signtest: FAIL -- $bad failure(s)"; exit 1 }
Write-Host 'signtest: all ok'
exit 0

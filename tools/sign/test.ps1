# Tests for the release-key tooling (HANDOFF 6ez, red-team REVISE 2 and 3):
# newtpad-sign keygen never replaces a trusted public key by accident, and
# sign-release.ps1 (the step release.ps1 runs before `git tag`) never lets a
# release out unsigned once a key is trusted.
#
#   .\tools\sign\test.ps1            from the repo root
#
# Everything happens in a temp folder with throwaway keys made by keygen there.
# The real key file and src\program\release_pubkey.txt are never read or written:
# NEWTPAD_RELEASE_KEY points into the temp folder for every call, and both key
# variables are put back as they were in a `finally`, whatever happens. The keys
# made here are in %TEMP%, so every keygen call passes --allow-temp.
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$signer = Join-Path $root 'build\newtpad-sign.exe'
& odin build (Join-Path $root 'tools\sign') "-collection:src=$(Join-Path $root 'src')" "-out:$signer"
if ($LASTEXITCODE -ne 0) { Write-Host 'signtest: FAIL -- newtpad-sign did not build'; exit 1 }
$gate = Join-Path $PSScriptRoot 'sign-release.ps1'

$d = Join-Path $env:TEMP "newtpad-signtest-$PID"
Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue
$bad = 0
$oldRelease = $env:NEWTPAD_RELEASE_KEY
$oldLicense = $env:NEWTPAD_LICENSE_KEY
try {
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
Chk ($c -ne 0 -and -not (Test-Path $env:NEWTPAD_RELEASE_KEY) -and (Pub $a) -eq 'none') 'keygen with the key path in %TEMP%: refused, nothing written'
Push-Location $a; & $signer keygen --allow-temp *> $null; $c = $LASTEXITCODE; Pop-Location
Chk ($c -eq 0 -and (Test-Path $env:NEWTPAD_RELEASE_KEY) -and (Pub $a) -ne 'none') 'keygen from none: makes the key and writes the public key'
$trustedA = Pub $a
Remove-Item $env:NEWTPAD_RELEASE_KEY # the private key is lost
Push-Location $a; & $signer keygen --allow-temp *> $null; $c = $LASTEXITCODE; Pop-Location
Chk ($c -ne 0 -and (Pub $a) -eq $trustedA -and -not (Test-Path $env:NEWTPAD_RELEASE_KEY)) 'keygen while release_pubkey.txt holds a key (private key lost): refused, the trusted key unchanged'
Push-Location $a; $out = & $signer keygen --rotate --allow-temp 2>&1 | Out-String; $c = $LASTEXITCODE; Pop-Location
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
Push-Location $b; & $signer keygen --allow-temp *> $null; Pop-Location
$c = Gate $a # $a trusts the a key; b.key is another
Chk ($c -eq 1 -and -not (Test-Path $sig)) "another key: STOP, exit 1, no .sig left (got $c)"

Remove-Item Env:\NEWTPAD_RELEASE_KEY

# License keys (license spec 7): a separate pair, never the release key. The real
# license key file and src\program\license_pubkey.txt are never read or written.
Write-Host '-- license-keygen, license, license-verify --'
function New-LicFixture([string]$name) {
    $f = Join-Path $d $name
    New-Item -ItemType Directory -Force (Join-Path $f 'src\program') | Out-Null
    Set-Content -Encoding ascii (Join-Path $f 'src\program\license_pubkey.txt') 'none'
    Set-Content -Encoding ascii (Join-Path $f 'src\program\license_revoked.txt') '# none'
    return $f
}
function LicPub([string]$f) { (Get-Content (Join-Path $f 'src\program\license_pubkey.txt') -Raw) }
function Sign-Lic([string]$f, [string[]]$a) {
    Push-Location $f
    $o = & $signer @a 2>&1 | Out-String
    $script:lc = $LASTEXITCODE
    Pop-Location
    return $o
}
$L = New-LicFixture 'lic'
$env:NEWTPAD_LICENSE_KEY = Join-Path $d 'lic.key'
$o = Sign-Lic $L @('license-keygen')
Chk ($lc -ne 0 -and -not (Test-Path $env:NEWTPAD_LICENSE_KEY) -and (LicPub $L).Trim() -eq 'none' -and $o -match 'temp') 'license-keygen with the key path in %TEMP%: refused, nothing written'
$o = Sign-Lic $L @('license-keygen', '--allow-temp')
$p1 = LicPub $L
Chk ($lc -eq 0 -and (Test-Path $env:NEWTPAD_LICENSE_KEY) -and $p1 -match '(?m)^k1 [0-9a-f]{64}$' -and $o -notmatch '[0-9a-f]{64}') 'license-keygen from none: k1 in the public file, the private key in the key file, never printed'
$keyText = (Get-Content $env:NEWTPAD_LICENSE_KEY -Raw)
Chk ($keyText -match '^k1 [0-9a-f]{64}\s*$') 'the key file is "<key-id> <64 hex>"'
$o = Sign-Lic $L @('license-keygen', '--allow-temp')
Chk ($lc -ne 0 -and (LicPub $L) -eq $p1) 'license-keygen with the key file there: refused, the public file unchanged'
$o = Sign-Lic $L @('license', '--name', 'Jane  Example', '--order', 'txn_01test', '--date', '2026-12-20')
$block = $o
Chk ($lc -eq 0 -and $o -match 'BEGIN NEWTPAD LICENSE' -and $o -match '(?m)^name Jane Example\r?$' -and $o -match '(?m)^updates-until 2029-12-20\r?$' -and $o -notmatch 'email|@') "license prints a block: name folded, 3 years, no email"
$widest = ($o -split "`r?`n" | ForEach-Object { $_.Length } | Measure-Object -Maximum).Maximum
Chk ($o -match '(?m)^ed25519\r?$' -and $widest -le 76) "the block: ed25519 on its own line, no line over 76 columns (widest $widest)"
$bf = Join-Path $d 'block.txt'
Set-Content -Encoding utf8 $bf $block
$o = Sign-Lic $L @('license-verify', $bf)
Chk ($lc -eq 0 -and $o -match 'txn_01test' -and $o -match '2029-12-20') "license-verify accepts it"
$o = Sign-Lic $L @('license', '--name', 'Renewed', '--order', 'txn_02', '--date', '2029-11-01', '--years', '3')
Chk ($lc -eq 0 -and $o -match '(?m)^issued 2029-11-01\r?$' -and $o -match '(?m)^updates-until 2032-11-01\r?$') 'a renewal: 3 years from the renewal date'
Set-Content -Encoding utf8 $bf ($block -replace 'name Jane Example', 'name Jane Examplf')
$o = Sign-Lic $L @('license-verify', $bf)
Chk ($lc -ne 0 -and $o -match 'Bad_Signature') 'a changed name: Bad_Signature'
Set-Content -Encoding ascii (Join-Path $L 'src\program\license_revoked.txt') "order txn_01test"
Set-Content -Encoding utf8 $bf $block
$o = Sign-Lic $L @('license-verify', $bf)
Chk ($lc -ne 0 -and $o -match 'Revoked') 'a revoked order: Revoked'
$o = Sign-Lic $L @('license', '--name', ("Bad" + [char]1 + "Name"), '--order', 'txn_03')
Chk ($lc -ne 0) 'a control character in the name: refused'
# A business key (HANDOFF 6ff): --org and --seats, in their one place, read back
# by license-verify; bad seat counts refused.
Set-Content -Encoding ascii (Join-Path $L 'src\program\license_revoked.txt') '# none'
$o = Sign-Lic $L @('license', '--name', 'Dana Smith', '--org', 'Acme  Corp', '--seats', '25', '--order', 'txn_05biz', '--date', '2026-12-19')
$biz = $o
Chk ($lc -eq 0 -and $o -match '(?m)^name Dana Smith\r?\norg Acme Corp\r?\nseats 25\r?\norder txn_05biz\r?$') "license --org --seats: org (folded) and seats after the name, before the order"
Set-Content -Encoding utf8 $bf $biz
$o = Sign-Lic $L @('license-verify', $bf)
Chk ($lc -eq 0 -and $o -match 'org "Acme Corp"' -and $o -match 'seats 25' -and $o -match '2029-12-19') "license-verify reads the org and the seats back"
$o = Sign-Lic $L @('license', '--name', 'Dana', '--order', 'txn_06', '--seats', '1')
Chk ($lc -eq 0 -and $o -match '(?m)^seats 1\r?$' -and $o -notmatch '(?m)^org ') "--seats 1 and no --org: a seats line, no org line"
foreach ($s in @('0', '-1', '+5', '05', '1x', '1000001', '')) {
    $o = Sign-Lic $L @('license', '--name', 'Dana', '--order', 'txn_07', '--seats', $s)
    Chk ($lc -ne 0 -and $o -notmatch 'BEGIN') "--seats '$s': refused, no block"
}
# A non-ASCII name reaches the key as typed (os.args turned it into "?").
$prevOut = [Console]::OutputEncoding
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$jose = "Jos" + [char]0xE9 + " M" + [char]0xFC + "ller " + [char]0x674E
$o = Sign-Lic $L @('license', '--name', $jose, '--order', 'txn_12')
[Console]::OutputEncoding = $prevOut
Chk ($lc -eq 0 -and $o.Contains("name $jose")) "a non-ASCII --name is signed as typed, not as '?'"
foreach ($n in @(("Jane" + [char]0x00A0 + "Example"), ("Jane" + [char]0x200B + "Example"), ("Jane" + [char]0x2028 + "X"), [string][char]0x3164, ("Jane" + [char]0x2800), 'Jane (Acme)', 'Jane 25 SEATS')) {
    $o = Sign-Lic $L @('license', '--name', $n, '--order', 'txn_09')
    Chk ($lc -ne 0 -and $o -match 'refused' -and $o -notmatch 'BEGIN') ("--name refused: U+" + (($n.ToCharArray() | ForEach-Object { '{0:X4}' -f [int]$_ }) -join ' '))
}
$o = Sign-Lic $L @('license', '--name', 'Dana', '--order', 'txn_10', '--org', ("Acme" + [char]0x200E))
Chk ($lc -ne 0 -and $o -match 'org refused') '--org with U+200E: refused'
$o = Sign-Lic $L @('license', '--name', 'Dana', '--order', 'txn_11', '--org', 'Acme (Europe) GmbH')
Chk ($lc -eq 0 -and $o -match '(?m)^org Acme \(Europe\) GmbH\r?$') '--org may hold parentheses'
$o = Sign-Lic $L @('license', '--name', 'Dana', '--order', 'txn_08', '--org', ("Acme" + [char]10 + "!x 1"))
Chk ($lc -ne 0 -and $o -notmatch 'BEGIN') 'a line break in --org: refused, never a second line'
# Lost key file, trusted key in place: keygen refuses (the trusted key stays).
Remove-Item $env:NEWTPAD_LICENSE_KEY
$o = Sign-Lic $L @('license-keygen', '--allow-temp')
Chk ($lc -ne 0 -and (LicPub $L) -eq $p1 -and -not (Test-Path $env:NEWTPAD_LICENSE_KEY)) 'license-keygen while the public file trusts a key: refused, unchanged'
$o = Sign-Lic $L @('license-keygen', '--rotate', '--allow-temp')
$p2 = LicPub $L
Chk ($lc -eq 0 -and $p2 -match '(?m)^k1 ' -and $p2 -match '(?m)^k2 [0-9a-f]{64}' -and $o -match 'stay trusted') 'license-keygen --rotate: k2 ADDED, k1 still trusted'
# A key file whose key the public file does not trust: license refuses.
$other = New-LicFixture 'lic2'
$env:NEWTPAD_LICENSE_KEY = Join-Path $d 'lic2.key'
Sign-Lic $other @('license-keygen', '--allow-temp') | Out-Null
$o = Sign-Lic $L @('license', '--name', 'X', '--order', 'txn_04')
Chk ($lc -ne 0 -and $o -match 'not in') "a key file the public file does not trust: refused (got $lc)"
# The release key commands never read the license key, and the other way round.
$env:NEWTPAD_RELEASE_KEY = Join-Path $d 'lic2.key'
Push-Location $a; & $signer check *> $null; $c = $LASTEXITCODE; Pop-Location
Chk ($c -ne 0) 'a license key file is not a release key (check refuses it)'

Write-Host '-- revoked-lint --'
$rf = Join-Path $d 'revoked.txt'
Set-Content -Encoding ascii $rf "# refunds`r`norder txn_01abc`r`n`r`nkey k1"
$o = Sign-Lic $L @('revoked-lint', $rf)
Chk ($lc -eq 0) 'revoked-lint: comments, blanks, order and key lines pass'
foreach ($badLine in @('orders txn_02', 'order  txn_02', 'order txn_02 # refund', 'txn_02', 'key K1')) {
    Set-Content -Encoding ascii $rf "order txn_01abc`r`n$badLine"
    $o = Sign-Lic $L @('revoked-lint', $rf)
    Chk ($lc -ne 0 -and $o -match 'line 2') "revoked-lint refuses '$badLine' (line 2)"
}
Push-Location $root; $o = & $signer revoked-lint 'src\program\license_revoked.txt' 2>&1 | Out-String; $c = $LASTEXITCODE; Pop-Location
Chk ($c -eq 0) "revoked-lint passes the repo's own src\program\license_revoked.txt"

} finally {
    # Put the key variables back as they were, and clean up, whatever happened.
    if ($null -eq $oldRelease) { Remove-Item Env:\NEWTPAD_RELEASE_KEY -ErrorAction SilentlyContinue } else { $env:NEWTPAD_RELEASE_KEY = $oldRelease }
    if ($null -eq $oldLicense) { Remove-Item Env:\NEWTPAD_LICENSE_KEY -ErrorAction SilentlyContinue } else { $env:NEWTPAD_LICENSE_KEY = $oldLicense }
    Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue
}
if ($bad) { Write-Host "signtest: FAIL -- $bad failure(s)"; exit 1 }
Write-Host 'signtest: all ok'
exit 0

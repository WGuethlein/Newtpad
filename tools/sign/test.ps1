# Tests for the release-key tooling:
# newtpad-sign keygen never replaces a trusted public key by accident, and
# sign-release.ps1 (the step release.ps1 runs before `git tag`) never lets a
# release out unsigned once a key is trusted.
#
#   .\tools\sign\test.ps1            from the repo root
#
# Everything happens in a temp folder with throwaway keys made by keygen there.
# The real key files and src\program\release_pubkey.txt are never read or written:
# NEWTPAD_SIGN_TEST marks the run as a test, and then newtpad-sign refuses every
# command unless both key variables and USERPROFILE point into the temp folder. All
# of them are put back as they were in a `finally`, whatever happens. The keys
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
$names = 'NEWTPAD_SIGN_TEST', 'NEWTPAD_RELEASE_KEY', 'NEWTPAD_LICENSE_KEY', 'USERPROFILE', 'LOCALAPPDATA'
$old = @{}
foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
try {
New-Item -ItemType Directory -Force "$d\home\AppData\Local" | Out-Null
$env:USERPROFILE = "$d\home"; $env:LOCALAPPDATA = "$d\home\AppData\Local"
$env:NEWTPAD_RELEASE_KEY = "$d\missing.key"; $env:NEWTPAD_LICENSE_KEY = "$d\missing-license.key"
$env:NEWTPAD_SIGN_TEST = '1'
function Chk([bool]$ok, [string]$label, [string]$detail = '') {
    if ($ok) { Write-Host "  ok   $label" } else { Write-Host "  FAIL $label $(($detail -replace '\s+', ' ').Trim())"; $script:bad++ }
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

# A command in a fixture: its text, and its exit code in $rc.
function Run([string]$f, [string[]]$a) {
    Push-Location $f
    # Each line as text: Out-String would fold an error line at the console's width.
    $o = @(& $signer @a 2>&1 | ForEach-Object { "$_" }) -join "`r`n"
    $script:rc = $LASTEXITCODE
    Pop-Location
    return $o
}
# Nothing secret: no line of the output holds a private key of this run.
function Leaks([string]$o) {
    foreach ($k in @(Get-ChildItem $d -Recurse -Filter '*.key' -ErrorAction SilentlyContinue)) {
        foreach ($h in [regex]::Matches([IO.File]::ReadAllText($k.FullName), '[0-9a-f]{64}')) {
            if ($o.Contains($h.Value) -and [IO.File]::ReadAllText($k.FullName) -notmatch "public $($h.Value)") { return $true }
        }
    }
    return $false
}

Write-Host '-- the key files: odin test tools\sign --'
$u = @(& odin test (Join-Path $root 'tools\sign') "-collection:src=$(Join-Path $root 'src')" "-out:$d\unit.exe" '-define:ODIN_TEST_THREADS=3' 2>&1 | ForEach-Object { "$_" })
Chk ($LASTEXITCODE -eq 0 -and ($u -join ' ') -match 'Finished [1-9]\d* tests') 'the unit tests of the key files' (($u | Where-Object { $_ -match 'ERROR|Error' }) -join ' | ')

Write-Host '-- a test cannot reach a real key --'
$g = New-Fixture 'guard' 'none'
foreach ($n in 'NEWTPAD_RELEASE_KEY', 'NEWTPAD_LICENSE_KEY') {
    $was = [Environment]::GetEnvironmentVariable($n)
    [Environment]::SetEnvironmentVariable($n, $null)
    foreach ($a in @(@('check'), @('keygen', '--allow-temp'), @('license-keygen', '--allow-temp'), @('sign', "$g\newtpad.exe"))) {
        $o = Run $g $a
        Chk ($rc -ne 0 -and $o -match "a test.*$n" -and -not (Test-Path "$d\home\.newtpad-release")) "$n not set: '$($a[0])' refuses to run" "($o)"
    }
    [Environment]::SetEnvironmentVariable($n, 'C:\Windows\System32\nothing.key')
    $o = Run $g @('check')
    Chk ($rc -ne 0 -and $o -match "a test.*$n") "$n outside the temp folder: refuses to run"
    [Environment]::SetEnvironmentVariable($n, $was)
}
$env:NEWTPAD_SIGN_TEST = $null
$o = Run $g @('keygen', '--allow-temp')
Chk ($rc -ne 0 -and $o -match 'NEWTPAD_SIGN_TEST' -and -not (Test-Path $env:NEWTPAD_RELEASE_KEY)) '--allow-temp without the test mark: refused'
$env:NEWTPAD_SIGN_TEST = '1'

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

Write-Host '-- the spare key --'
$t = New-Fixture 'two' 'none'
$firstKey = "$d\keys\two-first.key"
New-Item -ItemType Directory -Force "$d\keys", "$d\stick", "$d\repo\.git", "$d\repo\sub", "$d\home\.newtpad-release\sub" | Out-Null
$env:NEWTPAD_RELEASE_KEY = $firstKey
$spareKey = "$d\stick\spare.key"
$o = Run $t @('keygen', '--spare', $spareKey, '--allow-temp')
Chk ($rc -ne 0 -and $o -match 'first key' -and -not (Test-Path $spareKey)) '--spare before there is a first key: refused' "($o)"
[void](Run $t @('keygen', '--allow-temp'))
$pubFirst = Pub $t
$o = Run $t @('keygen', '--spare', $spareKey)
Chk ($rc -ne 0 -and $o -match 'temp folder' -and -not (Test-Path $spareKey)) '--spare in the temp folder without --allow-temp: refused' "($o)"
foreach ($p in @(
        @("$d\home\.newtpad-release\spare.key", 'release folder'), @("$d\home\.newtpad-release\sub\spare.key", 'release folder'),
        @("$d\keys\spare.key", 'release folder'),   # the folder that NEWTPAD_RELEASE_KEY points into
        @("$d\repo\spare.key", 'repository'), @("$d\repo\sub\spare.key", 'repository'),
        @("$d\nowhere\spare.key", 'no folder'), @($firstKey, 'exists'))) {
    $was = if (Test-Path $p[0]) { [IO.File]::ReadAllText($p[0]) } else { '' }
    $o = Run $t @('keygen', '--spare', $p[0], '--allow-temp')
    $now = if (Test-Path $p[0]) { [IO.File]::ReadAllText($p[0]) } else { '' }
    Chk ($rc -ne 0 -and $o -match $p[1] -and $now -eq $was -and (Pub $t) -eq $pubFirst) "--spare $($p[0].Substring($d.Length)): refused, nothing written" "($o)"
}
& cmd /c mklink /J "$d\stick\link" "$d\home\.newtpad-release" *> $null
$o = Run $t @('keygen', '--spare', "$d\stick\link\spare.key", '--allow-temp')
Chk ((Test-Path "$d\stick\link") -and $rc -ne 0 -and $o -match 'release folder' -and -not (Test-Path "$d\home\.newtpad-release\spare.key")) '--spare through a link into the release folder: refused' "($o)"
& cmd /c rmdir "$d\stick\link" *> $null
# The first private key is not needed for this, and it is not touched.
Move-Item $firstKey "$firstKey.away"
$o = Run $t @('keygen', '--spare', $spareKey, '--allow-temp')
Move-Item "$firstKey.away" $firstKey
$lines = @((Pub $t) -split "`r?`n")
Chk ($rc -eq 0 -and $lines.Count -eq 2 -and $lines[0] -eq $pubFirst -and $lines[1] -match '^[0-9a-f]{64}$' -and $lines[1] -ne $pubFirst -and (Test-Path $spareKey)) '--spare, with the first private key away: line 1 stays, line 2 is new' "($o)"
Chk ($o -match 'backup-check' -and $o -match 'release_pubkey\.txt' -and -not (Leaks $o)) 'it says what to do with the file, and prints nothing secret' "($o)"
$o = Run $t @('keygen', '--spare', "$d\stick\third.key", '--allow-temp')
Chk ($rc -ne 0 -and $o -match 'two keys' -and -not (Test-Path "$d\stick\third.key") -and @((Pub $t) -split "`r?`n").Count -eq 2) 'a third key: refused' "($o)"
$o = Run $t @('keygen', '--spare')
Chk ($rc -ne 0) '--spare with no file name: refused'

Write-Host '-- either key signs; an old copy knows the first only --'
# The checkers that the installed copies run, built from their own tags. They know one
# key. The file is the same in 0.138.0 to 0.143.1, and from 0.143.2 to 0.143.4.
$oldTags = 'v0.143.0', 'v0.143.4'
$oldMain = @'
package main
import "core:fmt"
import "core:os"
import base "base"
main :: proc() {
	pub, ok := base.release_pubkey_parse(os.args[1])
	exe, _ := os.read_entire_file(os.args[2], context.allocator)
	sig, _ := os.read_entire_file(os.args[3], context.allocator)
	v, _ := base.release_check(pub, ok, sig, exe, {0, 138, 0}, {0, 137, 0})
	fmt.println(v)
}
'@
foreach ($v in $oldTags) {
    New-Item -ItemType Directory -Force "$d\$v\base" | Out-Null
    & cmd /c "git -C `"$root`" show ${v}:src/base/release_sig.odin > `"$d\$v\base\release_sig.odin`" 2>nul"
    [IO.File]::WriteAllText("$d\$v\main.odin", $oldMain)
    & odin build "$d\$v" "-out:$d\$v\old.exe"
    Chk ($LASTEXITCODE -eq 0 -and (Test-Path "$d\$v\old.exe")) "the checker of $v builds from its tag"
}
# One answer when every old checker gives the same.
function OldCopy([string]$sig) { return (@($oldTags | ForEach-Object { "$(& "$d\$_\old.exe" $pubFirst "$t\newtpad.exe" $sig)".Trim() } | Select-Object -Unique) -join '/') }
$sigFirst, $sigSpare = "$d\first.sig", "$d\spare.sig"
$o = Run $t @('sign', "$t\newtpad.exe", $sigFirst)
Chk ($rc -eq 0 -and $o -notmatch 'spare') 'signed with the first key' "($o)"
$env:NEWTPAD_RELEASE_KEY = $spareKey
$o = Run $t @('sign', "$t\newtpad.exe", $sigSpare)
Chk ($rc -eq 0 -and $o -match 'spare') 'signed with the spare, and it says so' "($o)"
$env:NEWTPAD_RELEASE_KEY = $firstKey
foreach ($x in $sigFirst, $sigSpare) {
    $o = Run $t @('verify', "$t\newtpad.exe", $x)
    Chk ($rc -eq 0) "a build with two keys accepts $(Split-Path -Leaf $x)" "($o)"
}
$got = OldCopy $sigFirst
Chk ($got -eq 'Ok') "an old copy accepts the release signed with the first key (got $got)"
$got = OldCopy $sigSpare
Chk ($got -eq 'Bad_Signature') "an old copy reads the spare's file and refuses its signature, not its format (got $got)"
$text = [IO.File]::ReadAllText($sigSpare)
[IO.File]::WriteAllText("$d\changed.sig", $text.Replace("`nsize 202`n", "`nsize 203`n"))
$o = Run $t @('verify', "$t\newtpad.exe", "$d\changed.sig")
Chk ($text -match 'size 202' -and $rc -ne 0 -and $o -match 'Bad_Signature') "a changed .sig of the spare: refused" "($o)"
$th = New-Fixture 'third' 'none'
$env:NEWTPAD_RELEASE_KEY = "$d\third.key"
[void](Run $th @('keygen', '--allow-temp'))
[void](Run $th @('sign', "$th\newtpad.exe", "$d\third.sig"))
$o = Run $t @('verify', "$t\newtpad.exe", "$d\third.sig")
Chk ((Test-Path "$d\third.sig") -and $rc -ne 0 -and $o -match 'Bad_Signature') 'a third key: refused' "($o)"
Remove-Item "$t\newtpad.exe.sig" -ErrorAction SilentlyContinue
$o = Run $t @('sign', "$t\newtpad.exe")
Chk ($rc -ne 0 -and -not (Test-Path "$t\newtpad.exe.sig")) 'sign with a third key: refused before a .sig is written' "($o)"
$env:NEWTPAD_RELEASE_KEY = $spareKey
$c = Gate $t
Chk ($c -eq 0 -and (Test-Path "$t\newtpad.exe.sig")) "a release with the spare, the first key lost: exit 0 (got $c)"
$env:NEWTPAD_RELEASE_KEY = $firstKey

Write-Host '-- backup-check, check --'
Copy-Item $firstKey "$d\stick\first-backup.key"
$o = Run $t @('backup-check', "$d\stick\first-backup.key")
Chk ($rc -eq 0 -and $o -match 'key 1 of 2' -and $o.Contains($pubFirst.Substring(0, 8)) -and -not (Leaks $o)) 'a backup of the first key fits, nothing secret printed' "($o)"
$o = Run $t @('backup-check', $spareKey)
Chk ($rc -eq 0 -and $o -match 'key 2 of 2' -and -not (Leaks $o)) 'the spare fits' "($o)"
$o = Run $t @('backup-check', "$d\third.key")
Chk ($rc -ne 0 -and $o -match 'not trusted' -and -not (Leaks $o)) 'a key that no copy trusts: refused' "($o)"
$o = Run $t @('backup-check', $firstKey)
Chk ($rc -ne 0 -and $o -match 'the key file itself') 'the key file in use is not its own backup' "($o)"
$half = [IO.File]::ReadAllText($firstKey).Trim().Substring(0, 60)
[IO.File]::WriteAllText("$d\stick\cut.key", $half)
$o = Run $t @('backup-check', "$d\stick\cut.key")
Chk ($rc -ne 0 -and $o -match 'is not a key file' -and -not $o.Contains($half)) 'a backup that is cut off: refused, its text not printed' "($o)"
$o = Run $t @('backup-check', "$d\stick\none.key")
Chk ($rc -ne 0) 'a backup that is not there: refused'
$o = Run $t @('check')
Chk ($rc -eq 0 -and $o -match 'key 1 of 2') 'check: the key in use is key 1 of 2' "($o)"
$env:NEWTPAD_RELEASE_KEY = "$d\missing.key"
$o = Run $t @('check')
Chk ($rc -eq 3) "check with no key file: exit 3 (got $rc)"
$env:NEWTPAD_RELEASE_KEY = $firstKey

Write-Host '-- protect --windows --'
$prot = "$d\keys\two-first.protected.key"
$plainText = [IO.File]::ReadAllText($firstKey)
$o = Run $t @('protect')
Chk ($rc -ne 0 -and -not (Test-Path $prot)) 'protect with no kind: refused, it does not choose' "($o)"
$o = Run $t @('protect', '--windows', '--passphrase')
Chk ($rc -ne 0 -and -not (Test-Path $prot)) 'protect with both kinds: refused' "($o)"
$o = Run $t @('protect', '--windows')
Chk ($rc -eq 0 -and (Test-Path $prot) -and [IO.File]::ReadAllText($firstKey) -eq $plainText -and $o -match 'Do not delete' -and $o -match 'not a backup' -and -not (Leaks $o)) 'the new file is made, the plain one is untouched, nothing secret printed' "($o)"
$pt = if (Test-Path $prot) { [IO.File]::ReadAllText($prot) } else { '' }
Chk ($pt -match '(?m)^kind windows$' -and -not $pt.Contains($plainText.Trim())) 'the new file does not hold the plain key'
$o = Run $t @('protect', '--windows')
Chk ($rc -eq 0 -and $o -match 'Nothing was changed' -and [IO.File]::ReadAllText($prot) -eq $pt -and @(Get-ChildItem "$d\keys").Count -eq 2) 'a second time: it opens, nothing changed, no third file' "($o)"
$o = Run $t @('check', $prot)
Chk ($rc -eq 0 -and $o -match 'delete the plain file' -and $o.Contains($firstKey) -and (Test-Path $firstKey)) 'check on it: works, and only now says what to delete; it deletes nothing' "($o)"
$o = Run $t @('backup-check', $prot)
Chk ($rc -ne 0 -and $o -match 'not a backup') 'backup-check on it: not a backup' "($o)"
Move-Item $firstKey "$firstKey.away" # the person deleted the plain file
$o = Run $t @('check')
Chk ($rc -eq 0 -and $o.Contains($prot)) 'the plain file gone: the protected one is used by itself' "($o)"
$c = Gate $t
Chk ($c -eq 0 -and (OldCopy "$t\newtpad.exe.sig") -eq 'Ok') "sign-release.ps1 signs with it and nobody types (got $c)"
$o = Run $t @('keygen', '--allow-temp', '--rotate')
Chk ($rc -ne 0 -and $o -match 'already exists' -and -not (Test-Path $firstKey)) 'keygen beside a protected key: refused' "($o)"
# A file that another Windows user made names a master key that this user does not have.
$at = $pt.IndexOf("`ndata ") + 6
$other = $pt.Substring(0, $at + 48) + ('ab' * 16) + $pt.Substring($at + 80)
[IO.File]::WriteAllText("$d\stick\other-user.key", $other)
$o = Run $t @('check', "$d\stick\other-user.key")
Chk ($rc -ne 0 -and $o -match 'Windows cannot open' -and $o -match 'backup') 'a file of another Windows user: a clear sentence' "($o)"
[IO.File]::WriteAllText("$d\stick\header.key", ($pt -replace '(?m)^public .{4}', 'public 0000'))
$o = Run $t @('check', "$d\stick\header.key")
Chk ($rc -ne 0) 'a changed line before "data": refused' "($o)"
# After a password reset Windows cannot open the file any more: the same as another user's.
$dead = "$d\keys\dead.key"
[IO.File]::WriteAllText($dead, $other)
$env:NEWTPAD_RELEASE_KEY = $dead
$o = Run $t @('check', '--no-ask')
Chk ($rc -eq 1 -and $o -match 'Windows cannot open') 'check --no-ask opens a Windows file: a dead one is said now, not at the signing' "($o)"
$env:NEWTPAD_RELEASE_KEY = $firstKey
Remove-Item $dead
Move-Item "$firstKey.away" $firstKey
$n = 0
foreach ($broken in $other, $pt.Substring(0, 200), '') {
    $n++
    [IO.File]::WriteAllText($prot, $broken)
    $o = Run $t @('protect', '--windows')
    $kept = "$d\keys\two-first.protected.old-$n.key"
    Chk ($rc -eq 0 -and $o -match 'does not open' -and $o.Contains($kept) -and (Test-Path $kept) -and [IO.File]::ReadAllText($kept) -ceq $broken) "a protected file that does not open ($($broken.Length) characters) is kept under another name" "($o)"
    $o = Run $t @('check', $prot)
    Chk ($rc -eq 0) '...and the new one opens' "($o)"
}
Copy-Item "$d\third.key" "$d\keys\x.key"
[void](Run $t @('protect', '--windows', "$d\keys\x.key"))
Copy-Item "$d\keys\x.protected.key" $prot -Force
$was = [IO.File]::ReadAllText($prot)
$o = Run $t @('protect', '--windows')
Chk ($rc -ne 0 -and $o -match 'another key' -and [IO.File]::ReadAllText($prot) -ceq $was) 'a protected file of ANOTHER key that opens: refused, unchanged' "($o)"
Remove-Item "$d\keys\x*.key", "$d\keys\*old-*.key", $prot
# --to: the copy goes where the person says; never into a repository, never over a key.
$o = Run $t @('protect', '--windows', '--to', "$d\keys\two-first.protected.key")
Chk ($rc -eq 0 -and (Test-Path $prot)) '--to names the new file' "($o)"
$o = Run $t @('protect', '--windows', "$d\stick\first-backup.key", '--to', "$d\repo\sub\k.key")
Chk ($rc -ne 0 -and $o -match 'repository' -and -not (Test-Path "$d\repo\sub\k.key")) '--to inside a repository: refused' "($o)"
$o = Run $t @('protect', '--windows', '--to', "$d\nowhere\k.key")
Chk ($rc -ne 0 -and $o -match 'no folder') '--to a folder that is not there: refused' "($o)"
$o = Run $t @('protect', '--windows', '--to', $firstKey)
Chk ($rc -ne 0 -and [IO.File]::ReadAllText($firstKey) -ceq $plainText) '--to the plain key itself: refused, unchanged' "($o)"
Remove-Item $firstKey # the plain file is deleted, as `check` said
$o = Run $t @('check', $firstKey)
Chk ($rc -eq 0 -and $o.Contains($prot)) 'the plain name still finds the protected file' "($o)"
$env:NEWTPAD_RELEASE_KEY = "$d\repo\first.key"
$g2 = New-Fixture 'inrepo' 'none'
$o = Run $g2 @('keygen', '--allow-temp')
Chk ($rc -ne 0 -and $o -match 'repository' -and (Pub $g2) -eq 'none' -and -not (Test-Path "$d\repo\first.key")) 'the first key inside a repository: refused' "($o)"
$env:NEWTPAD_RELEASE_KEY = $firstKey

Write-Host '-- the line of the spare was checked against its file --'
$record = "$d\home\.newtpad-release\checked-public-keys.txt"
$both = Pub $t
$c = Gate $t
$o = Run $t @('check')
Chk ($c -eq 0 -and $o -match 'line 2.*was checked against its key file on this PC') "a spare that was made here: the release goes on, and check says when (gate $c)" "($o)"
Move-Item $record "$record.away"
$o = Run $t @('check')
Chk ($rc -eq 0 -and $o -match 'line 2.*NEVER checked') 'on a PC that never saw the file, check says what it could not check' "($o)"
Remove-Item "$t\newtpad.exe.sig" -ErrorAction SilentlyContinue
$c = Gate $t
Chk ($c -eq 1 -and -not (Test-Path "$t\newtpad.exe.sig")) "...and no release goes out (gate $c)"
$o = Run $t @('sign', "$t\newtpad.exe")
Chk ($rc -ne 0 -and $o -match 'backup-check' -and -not (Test-Path "$t\newtpad.exe.sig")) '...nor a signature by hand; it says what to run' "($o)"
$o = Run $t @('backup-check', $spareKey)
$c = Gate $t
Chk ($rc -eq 0 -and $c -eq 0) "after backup-check on its file the release goes on (gate $c)" "($o)"
# One wrong digit in line 2 that is still a point of the curve.
$found = $false
foreach ($i in 65..96) {
    $ch = $both.ToCharArray(); $at2 = $both.IndexOf("`n") + 1 + ($i - 65)
    $ch[$at2] = $(if ($ch[$at2] -eq '0') { '1' } else { '0' })
    [IO.File]::WriteAllText("$t\src\program\release_pubkey.txt", (-join $ch))
    $o = Run $t @('check')
    if ($rc -eq 0) { $found = $true; break }
}
$c = Gate $t
$o2 = Run $t @('backup-check', $spareKey)
Chk ($found -and $o -match 'NEVER checked' -and $c -eq 1) "a wrong digit in line 2: check says so, and no release goes out (gate $c)" "($o)"
Chk ($o2 -match 'not trusted') '...and backup-check on the spare says that it does not fit' "($o2)"
[IO.File]::WriteAllText("$t\src\program\release_pubkey.txt", $both)

Write-Host '-- trust-only: after a loss or a theft --'
$o = Run $t @('trust-only', "$d\third.key")
Chk ($rc -ne 0 -and @((Pub $t) -split "`r?`n").Count -eq 2) 'a key that is not in the list: refused, the list unchanged' "($o)"
$o = Run $t @('trust-only', $firstKey)
Chk ($rc -eq 0 -and (Pub $t) -eq $pubFirst) 'the spare lost: the first key stays, named by its plain name while only the protected file is there' "($o)"
[IO.File]::WriteAllText("$t\src\program\release_pubkey.txt", $both)
$o = Run $t @('trust-only', $spareKey)
Chk ($rc -eq 0 -and (Pub $t) -eq $lines[1] -and -not (Leaks $o)) 'the spare stays, the first key is out' "($o)"
$o = Run $t @('verify', "$t\newtpad.exe", $sigFirst)
Chk ($rc -ne 0 -and $o -match 'Bad_Signature') 'a build of now refuses what the stolen key signs' "($o)"
$env:NEWTPAD_RELEASE_KEY = $spareKey
New-Item -ItemType Directory -Force "$d\stick2" | Out-Null
$o = Run $t @('keygen', '--spare', "$d\stick2\new-spare.key", '--allow-temp')
Chk ($rc -eq 0 -and ((Pub $t) -split "`r?`n")[0] -eq $lines[1] -and @((Pub $t) -split "`r?`n").Count -eq 2) 'a new spare beside it; the old spare is the first key now' "($o)"
$c = Gate $t
Chk ($c -eq 0) "and the release is signed with it (got $c)"

Write-Host '-- the prompt for a passphrase, on a hidden console --'
& python (Join-Path $PSScriptRoot 'console_test.py') $signer $gate $d
Chk ($LASTEXITCODE -eq 0) 'console_test.py'

$env:NEWTPAD_RELEASE_KEY = "$d\missing.key"

# License keys: a separate pair, never the release key. The real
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
    $o = Run $f $a
    $script:lc = $rc
    return "$o`r`n"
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
Write-Host '-- license --renews --'
$of = Join-Path $d 'old-license.txt'
$o = Sign-Lic $L @('license', '--name', 'Dana Smith', '--org', 'Acme Corp', '--seats', '25', '--order', 'txn_old', '--date', '2026-12-20')
Set-Content -Encoding utf8 $of ("Hello Dana,`r`n" + $o + "`r`nThank you.")
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--date', '2029-11-01')
Chk ($lc -eq 0 -and $o -notmatch 'BEGIN' -and $o -match '2032-12-20' -and $o -match 'Acme Corp' -and $o -match '--yes' -and $o -match 'last day of the old key') 'without --yes: shows the new period and the rule, signs nothing' "($o)"
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--date', '2029-11-01', '--yes')
Chk ($lc -eq 0 -and $o -match '(?m)^name Dana Smith\r?\norg Acme Corp\r?\nseats 25\r?\norder txn_r1\r?\nissued 2029-11-01\r?\nupdates-until 2032-12-20\r?$') 'before the end: 3 years from the last day of the old key, the true issue date, name, org and seats kept' "($o)"
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--date', '2029-12-20', '--yes')
Chk ($lc -eq 0 -and $o -match '(?m)^updates-until 2032-12-20\r?$') 'on the last day: the same end' "($o)"
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--date', '2030-03-05', '--yes')
Chk ($lc -eq 0 -and $o -match '(?m)^issued 2030-03-05\r?\nupdates-until 2033-03-05\r?$' -and $o -match 'renewal day') 'after the end: 3 years from the renewal day' "($o)"
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--date', '2029-11-01', '--years', '1', '--seats', '30', '--yes')
Chk ($lc -eq 0 -and $o -match '(?m)^seats 30\r?$' -and $o -match '(?m)^updates-until 2030-12-20\r?$') '--years and --seats change it' "($o)"
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_old', '--yes')
Chk ($lc -ne 0 -and $o -match 'order' -and $o -notmatch 'BEGIN') 'the old order number again: refused' "($o)"
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--date', '2026-12-01', '--yes')
Chk ($lc -ne 0 -and $o -notmatch 'BEGIN') 'a renewal day before the old key was issued: refused' "($o)"
Set-Content -Encoding utf8 (Join-Path $d 'forged.txt') ([IO.File]::ReadAllText($of) -replace 'updates-until 2029', 'updates-until 2039')
$o = Sign-Lic $L @('license', '--renews', (Join-Path $d 'forged.txt'), '--order', 'txn_r1', '--yes')
Chk ($lc -ne 0 -and $o -match 'Bad_Signature' -and $o -notmatch 'BEGIN') 'an old key with a changed end: refused' "($o)"
Set-Content -Encoding ascii (Join-Path $L 'src\program\license_revoked.txt') 'order txn_old'
$o = Sign-Lic $L @('license', '--renews', $of, '--order', 'txn_r1', '--yes')
Chk ($lc -ne 0 -and $o -match 'Revoked' -and $o -notmatch 'BEGIN') 'a refunded key: not renewed' "($o)"
Set-Content -Encoding ascii (Join-Path $L 'src\program\license_revoked.txt') '# none'
Write-Host '-- the license key, protected --'
$licPlain = $env:NEWTPAD_LICENSE_KEY
$o = Sign-Lic $L @('protect', '--windows', '--license')
Chk ($lc -eq 0 -and (Test-Path "$d\lic.protected.key") -and [IO.File]::ReadAllText("$d\lic.protected.key") -match '(?m)^key license k1$' -and -not (Leaks $o)) 'protect --windows --license' "($o)"
$o = Sign-Lic $L @('check', "$d\lic.protected.key")
Chk ($lc -eq 0 -and $o -match 'license key k1' -and $o.Contains($licPlain)) 'check reads it' "($o)"
Move-Item $licPlain "$licPlain.away"
$o = Sign-Lic $L @('license', '--name', 'Jane Example', '--order', 'txn_prot', '--date', '2026-12-20')
Chk ($lc -eq 0 -and $o -match '(?m)^order txn_prot\r?$') 'and a license is signed with it' "($o)"
Move-Item "$licPlain.away" $licPlain; Remove-Item "$d\lic.protected.key" -ErrorAction SilentlyContinue
Copy-Item $licPlain "$d\stick\lic-backup.key"
$o = Sign-Lic $L @('backup-check', "$d\stick\lic-backup.key")
Chk ($lc -eq 0 -and $o -match 'license key k1' -and -not (Leaks $o)) 'backup-check on a license key' "($o)"
Set-Content -Encoding utf8 $bf $block
Set-Content -Encoding ascii (Join-Path $L 'src\program\license_revoked.txt') "order txn_01test"
Set-Content -Encoding utf8 $bf $block
$o = Sign-Lic $L @('license-verify', $bf)
Chk ($lc -ne 0 -and $o -match 'Revoked') 'a revoked order: Revoked'
$o = Sign-Lic $L @('license', '--name', ("Bad" + [char]1 + "Name"), '--order', 'txn_03')
Chk ($lc -ne 0) 'a control character in the name: refused'
# A business key: --org and --seats, in their one place, read back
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

} catch {
    # Without this a test that stops in the middle would end as "all ok".
    Chk $false "stopped at line $($_.InvocationInfo.ScriptLineNumber)" "$($_.Exception.Message)"
} finally {
    # Put the variables back as they were, and clean up, whatever happened.
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    Remove-Item -Recurse -Force $d -ErrorAction SilentlyContinue
}
if ($bad) { Write-Host "signtest: FAIL -- $bad failure(s)"; exit 1 }
Write-Host 'signtest: all ok'
exit 0

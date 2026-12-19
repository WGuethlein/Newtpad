# Is this newtpad.exe a RELEASE build? ASCII only (PS 5.1 reads BOM-less scripts as ANSI).
#
#   .\tools\exe_kind.ps1 -Path build\newtpad.exe   exit 0 = release, 1 = not (reason printed)
#   .\tools\exe_kind.ps1 -SelfTest                 exit 0 = all ok, 1 = a FAIL line
#
# build\newtpad.exe is written by both `build.bat` (debug, console subsystem, ~17 MB)
# and `build.bat release` (GUI subsystem, ~2.4 MB), so "the exe in build\" says
# nothing about which one it is. install.ps1 -SkipBuild used to copy whichever was
# there into the owner's daily driver (audit 04-05). Two facts decide it, both read
# from the file itself:
#   - the PE optional header's Subsystem: 2 (Windows GUI) for release, 3 (console)
#     for debug -- read from the header, not guessed from the name;
#   - the size: a release exe is under 3 MB; a debug one carries ~15 MB of debug info.
param([string]$Path, [switch]$SelfTest)

$MaxBytes = 3MB

# Returns "release: ..." or "not release: <why>".
function Get-ExeKind([string]$p) {
	if (-not (Test-Path -LiteralPath $p)) { return "not release: no file at $p" }
	$full = (Resolve-Path -LiteralPath $p).Path
	$bytes = [IO.File]::ReadAllBytes($full)
	if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return "not release: $full is not a PE file (no MZ header)" }
	$pe = [BitConverter]::ToInt32($bytes, 0x3C)
	if ($pe -lt 0 -or $pe + 94 -gt $bytes.Length -or $bytes[$pe] -ne 0x50 -or $bytes[$pe + 1] -ne 0x45 -or $bytes[$pe + 2] -ne 0 -or $bytes[$pe + 3] -ne 0) {
		return "not release: $full has no PE signature"
	}
	# Optional header = PE signature (4) + COFF header (20); Subsystem is at +68 in both PE32 and PE32+.
	$subsystem = [BitConverter]::ToUInt16($bytes, $pe + 24 + 68)
	if ($subsystem -ne 2) {
		$what = if ($subsystem -eq 3) { "a console-subsystem exe (a debug build: build.bat without 'release')" } else { "subsystem $subsystem, not a GUI exe" }
		return "not release: $full is $what"
	}
	if ($bytes.Length -ge $MaxBytes) {
		return ("not release: $full is {0:N2} MB, and a release build is under {1} MB" -f ($bytes.Length / 1MB), ($MaxBytes / 1MB))
	}
	return ("release: $full (GUI subsystem, {0:N2} MB)" -f ($bytes.Length / 1MB))
}

if ($SelfTest) {
	# Synthetic PE headers, so the test needs no build and cannot install anything.
	$dir = Join-Path $env:TEMP ("exe-kind-test-" + $PID)
	New-Item -ItemType Directory -Force $dir | Out-Null
	function New-FakePe([string]$name, [int]$subsystem, [int]$size) {
		$b = New-Object byte[] $size
		$b[0] = 0x4D; $b[1] = 0x5A
		[BitConverter]::GetBytes([int]0x80).CopyTo($b, 0x3C)
		$b[0x80] = 0x50; $b[0x81] = 0x45
		[BitConverter]::GetBytes([uint16]$subsystem).CopyTo($b, 0x80 + 24 + 68)
		$f = Join-Path $dir $name
		[IO.File]::WriteAllBytes($f, $b)
		return $f
	}
	$script:bad = 0
	function Check([bool]$ok, [string]$label) {
		if ($ok) { Write-Output "  ok   $label" } else { Write-Output "  FAIL $label"; $script:bad++ }
	}
	$gui = Get-ExeKind (New-FakePe "gui.exe" 2 (2400KB))
	Check ($gui -like "release:*") "a 2.4 MB GUI exe is release ($gui)"
	$con = Get-ExeKind (New-FakePe "console.exe" 3 (2400KB))
	Check ($con -like "not release:*console-subsystem*") "a console exe is refused, and says console ($con)"
	$big = Get-ExeKind (New-FakePe "big.exe" 2 (17MB))
	Check ($big -like "not release:*under 3 MB*") "a 17 MB GUI exe is refused, and says the size ($big)"
	$txt = Join-Path $dir "text.exe"; [IO.File]::WriteAllText($txt, "not an exe")
	$nmz = Get-ExeKind $txt
	Check ($nmz -like "not release:*no MZ*") "a non-PE file is refused ($nmz)"

	# install.ps1 asks this script, and refuses before it stops Newtpad or copies anything.
	$inst = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\install.ps1'))
	$ask = $inst.IndexOf("tools\exe_kind.ps1")
	$refuse = $inst.IndexOf('if ($LASTEXITCODE -ne 0) { throw "refusing to install')
	$copy = $inst.IndexOf('Copy-Item $source')
	$stop = $inst.IndexOf("Stop-Newtpad`r`nif (-not (Test-Path `$InstallDir))")
	if ($stop -lt 0) { $stop = $inst.IndexOf("Stop-Newtpad`nif (-not (Test-Path `$InstallDir))") }
	Check ($ask -ge 0 -and $refuse -gt $ask -and $stop -gt $refuse -and $copy -gt $refuse) "install.ps1 refuses a non-release exe before it stops Newtpad or copies (ask $ask, refuse $refuse, stop $stop, copy $copy)"
	Remove-Item -Recurse -Force $dir
	if ($script:bad -gt 0) { Write-Output "exe_kind selftest: FAIL -- $($script:bad) failure(s)"; exit 1 }
	Write-Output "exe_kind selftest: all ok"
	exit 0
}

if (-not $Path) { Write-Output "usage: exe_kind.ps1 -Path <exe> | -SelfTest"; exit 2 }
$kind = Get-ExeKind $Path
Write-Output $kind
if ($kind -like "release:*") { exit 0 }
exit 1

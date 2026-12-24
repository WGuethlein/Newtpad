# Is this newtpad.exe a RELEASE build? ASCII only (PS 5.1 reads BOM-less scripts as ANSI).
#
#   .\tools\exe_kind.ps1 -Path build\newtpad.exe   exit 0 = release, 1 = not (reason printed)
#   .\tools\exe_kind.ps1 -Path <exe> -LoadFlag     exit 0 = its own DLLs come from System32 only
#   .\tools\exe_kind.ps1 -Path <exe> -TestBuild    exit 0 = it has the test modes (console subsystem)
#   .\tools\exe_kind.ps1 -SelfTest                 exit 0 = all ok, 1 = a FAIL line
#
# build\newtpad.exe is written by both `build.bat` (debug, console subsystem, ~20 MB)
# and `build.bat release` (GUI subsystem, ~3 MB), so "the exe in build\" says
# nothing about which one it is, and install.ps1 -SkipBuild installs what is there.
# Two facts decide it, both read from the file itself:
#   - the PE optional header's Subsystem: 2 (Windows GUI) for release, 3 (console)
#     for debug -- read from the header, not guessed from the name;
#   - the size: a debug exe carries the test code, ~17 MB of it. The limit is not a
#     budget for the release exe; it only has to stand between the two.
#
# -LoadFlag reads DependentLoadFlags from the load configuration. build.bat sets
# 0x800 (LOAD_LIBRARY_SEARCH_SYSTEM32): without it Windows takes a DLL the exe needs
# from the exe's own folder first, so a file left in Downloads would run.
#
# -TestBuild is the opposite question, for a script that is about to run a test mode. A
# release exe has no modes: it takes "langtest" as the name of a file and opens an ordinary
# window on the desktop (2026-12-24: a sweep did that for nine minutes, after a build that
# had failed and left the last exe in place).
param([string]$Path, [switch]$LoadFlag, [switch]$TestBuild, [switch]$SelfTest)

$MaxBytes = 6MB
$WantLoadFlag = 0x800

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

# "test build: ..." or "no test build: <why>".
function Get-TestKind([string]$p) {
	$k = Get-ExeKind $p
	if ($k -like "not release:*console-subsystem*") { return "test build: $p" }
	if ($k -like "release:*") { $k = "$p is a release exe, which has no test modes: it would open ordinary windows. Build with build.bat" }
	return "no test build: " + ($k -replace '^not release: ', '')
}

# DependentLoadFlags of a PE32+ file, or -1 when it has no load configuration.
function Get-LoadFlag([string]$p) {
	$b = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $p).Path)
	$pe = [BitConverter]::ToInt32($b, 0x3C)
	$opt = $pe + 24
	if ([BitConverter]::ToUInt16($b, $opt) -ne 0x20B) { return -1 }
	$rva = [BitConverter]::ToUInt32($b, $opt + 112 + 8 * 10) # directory 10: load configuration
	if ($rva -eq 0) { return -1 }
	$sec = $opt + [BitConverter]::ToUInt16($b, $pe + 20)
	for ($i = 0; $i -lt [BitConverter]::ToUInt16($b, $pe + 6); $i++) {
		$s = $sec + 40 * $i
		$va = [BitConverter]::ToUInt32($b, $s + 12)
		if ($rva -lt $va -or $rva -ge $va + [BitConverter]::ToUInt32($b, $s + 8)) { continue }
		$at = [BitConverter]::ToUInt32($b, $s + 20) + ($rva - $va)
		if ([BitConverter]::ToUInt32($b, $at) -lt 80) { return -1 } # too old to have the field
		return [int][BitConverter]::ToUInt16($b, $at + 78)
	}
	return -1
}

if ($SelfTest) {
	# Synthetic PE headers, so the test needs no build and cannot install anything.
	$dir = Join-Path $env:TEMP ("exe-kind-test-" + $PID)
	New-Item -ItemType Directory -Force $dir | Out-Null
	function New-FakePe([string]$name, [int]$subsystem, [int]$size, [int]$flag = -1) {
		$b = New-Object byte[] $size
		$b[0] = 0x4D; $b[1] = 0x5A
		[BitConverter]::GetBytes([int]0x80).CopyTo($b, 0x3C)
		$b[0x80] = 0x50; $b[0x81] = 0x45
		[BitConverter]::GetBytes([uint16]$subsystem).CopyTo($b, 0x80 + 24 + 68)
		if ($flag -ge 0) {
			# One section, RVA 0x1000 at file offset 0x400, with a load configuration at its start.
			$opt = 0x80 + 24; $sec = $opt + 240
			[BitConverter]::GetBytes([uint16]1).CopyTo($b, 0x80 + 6)
			[BitConverter]::GetBytes([uint16]240).CopyTo($b, 0x80 + 20)
			[BitConverter]::GetBytes([uint16]0x20B).CopyTo($b, $opt)
			[BitConverter]::GetBytes([uint32]0x1000).CopyTo($b, $opt + 112 + 80)
			[BitConverter]::GetBytes([uint32]0x1000).CopyTo($b, $sec + 8)
			[BitConverter]::GetBytes([uint32]0x1000).CopyTo($b, $sec + 12)
			[BitConverter]::GetBytes([uint32]0x400).CopyTo($b, $sec + 20)
			[BitConverter]::GetBytes([uint32]320).CopyTo($b, 0x400)
			[BitConverter]::GetBytes([uint16]$flag).CopyTo($b, 0x400 + 78)
		}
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
	Check ($big -like "not release:*under 6 MB*") "a 17 MB GUI exe is refused, and says the size ($big)"
	$txt = Join-Path $dir "text.exe"; [IO.File]::WriteAllText($txt, "not an exe")
	$nmz = Get-ExeKind $txt
	Check ($nmz -like "not release:*no MZ*") "a non-PE file is refused ($nmz)"

	Check ((Get-LoadFlag (New-FakePe "flag.exe" 2 2400KB 0x800)) -eq 0x800) "the load flag 0x800 is read back"
	Check ((Get-LoadFlag (New-FakePe "noflag.exe" 2 2400KB 0)) -eq 0) "a load configuration with no flag reads 0"
	Check ((Get-LoadFlag $gui.Substring(9, $gui.IndexOf(" (GUI") - 9)) -eq -1) "an exe with no load configuration reads -1"

	$t = Get-TestKind (Join-Path $dir "console.exe")
	Check ($t -like "test build:*") "a console exe has the test modes ($t)"
	foreach ($n in "gui.exe", "text.exe", "none.exe") { $t = Get-TestKind (Join-Path $dir $n); Check ($t -like "no test build:*") "$n is refused ($t)" }
	# The sweep, run for real on that release exe: it stops before the first start.
	$out = Join-Path $dir "sweep"
	$said = (& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'sweep.ps1') -Exe (Join-Path $dir "gui.exe") -Out $out -Only modeguardtest -NoSelftest 2>&1 | Out-String) -replace '\s+', ' '
	Check ($LASTEXITCODE -eq 2 -and $said -match 'no test build' -and -not (Test-Path $out)) "tools\sweep.ps1 refuses a release exe and starts nothing ($said)"

	# install.ps1 -SkipBuild, run for real in a folder of its own: it must stop at
	# this script's refusal. Start-Process and Get-Process are replaced in that
	# child, so nothing starts whatever the guard does, and a running Newtpad does
	# not matter. The second run is the control: a release exe passes the guard and
	# reaches the start.
	$repo = Join-Path $dir "repo"
	foreach ($f in @("build", "tools", "local")) { New-Item -ItemType Directory -Force (Join-Path $repo $f) | Out-Null }
	Copy-Item (Join-Path $PSScriptRoot '..\install.ps1') $repo
	Copy-Item $PSCommandPath (Join-Path $repo "tools")
	$old = $env:LOCALAPPDATA
	$env:LOCALAPPDATA = Join-Path $repo "local"
	$run = "function Start-Process { throw 'REACHED THE START' }; function Get-Process { }; & '$repo\install.ps1' -SkipBuild"
	Copy-Item (Join-Path $dir "console.exe") (Join-Path $repo "build\newtpad.exe") -Force
	$no = (& powershell -NoProfile -ExecutionPolicy Bypass -Command $run 2>&1 | Out-String) -replace '\s+', ' '
	Copy-Item (Join-Path $dir "gui.exe") (Join-Path $repo "build\newtpad.exe") -Force
	$yes = (& powershell -NoProfile -ExecutionPolicy Bypass -Command $run 2>&1 | Out-String) -replace '\s+', ' '
	$env:LOCALAPPDATA = $old
	Check ($no -match 'refusing to install' -and $no -match 'console-subsystem' -and $no -notmatch 'REACHED THE START') "install.ps1 -SkipBuild refuses a debug exe and starts nothing"
	Check ($yes -match 'REACHED THE START' -and $yes -notmatch 'refusing to install') "...and lets a release exe through to its own installer"
	Remove-Item -Recurse -Force $dir
	if ($script:bad -gt 0) { Write-Output "exe_kind selftest: FAIL -- $($script:bad) failure(s)"; exit 1 }
	Write-Output "exe_kind selftest: all ok"
	exit 0
}

if (-not $Path) { Write-Output "usage: exe_kind.ps1 -Path <exe> [-LoadFlag | -TestBuild] | -SelfTest"; exit 2 }
if ($TestBuild) {
	$t = Get-TestKind $Path
	Write-Output $t
	if ($t -like "test build:*") { exit 0 }
	exit 1
}
if ($LoadFlag) {
	$f = Get-LoadFlag $Path
	if ($f -eq $WantLoadFlag) { Write-Output ("load flag 0x{0:X4}: {1} takes its own DLLs from System32 only" -f $f, $Path); exit 0 }
	$what = if ($f -lt 0) { "none" } else { "0x{0:X4}" -f $f }
	Write-Output ("load flag {0}, want 0x{1:X4}: {2} would load a DLL from its own folder" -f $what, $WantLoadFlag, $Path)
	exit 1
}
$kind = Get-ExeKind $Path
Write-Output $kind
if ($kind -like "release:*") { exit 0 }
exit 1

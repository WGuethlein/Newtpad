# Newtpad headless-mode sweep. ASCII only (PS 5.1 decodes BOM-less scripts as ANSI).
#
#   .\tools\sweep.ps1 [-Root <checkout>] [-Exe <exe>] [-Only mode1,mode2] [-Out <dir>] [-TimeoutSec 180] [-NoSelftest]
#
# Runs every one-argument dispatch arm found in src\program\test_modes.odin (so a new
# mode cannot be forgotten), plus the two-argument file modes with correct arity,
# then `python tools\drive\selftest.py` (every driven instance hidden) as the last step.
# Each mode: own process, own timeout, cwd = Root, private NEWTPAD_SESSION_DIR.
# Emits <Out>\sweep.csv and <Out>\logs\<mode>.log, and prints a table.
#
# THE CLIPBOARD GUARD. Every headless mode runs on the virtual clipboard (the switch in
# test_mode_dispatch). The proof is IN-PROCESS: each mode's shared exit (mode_done)
# fails with a FAIL line if the process ever reached OpenClipboard, so a leak is a red
# row here like any other failure. The OS change counter, GetClipboardSequenceNumber,
# is read around every step too (column ClipSeq) and against an idle sample taken
# first, but it is only a cross-check: on the owner's machine something else changes
# the clipboard about once a second (measured 2026-12-09: 20 in 30 s with no Newtpad
# running), so it cannot be required to stand still. Pass -StrictClip on a quiet
# machine to fail on any movement. `clipboardrealtest` is the one mode that writes
# the real clipboard, by design, and is SKIPPED here: run it only when asked.
param(
	[string]$Root = "",
	[string]$Exe = "",
	[string[]]$Only = @(),
	[string]$Out = "",
	[int]$TimeoutSec = 180,
	[switch]$NoSelftest,
	[switch]$StrictClip,
	# Opt-in: the markdown preview against the checked-in Obsidian references
	# (tools\obsidian-ref\run.py, HANDOFF 6dr). Needs no Obsidian; drives hidden instances.
	[switch]$Parity
)
$ErrorActionPreference = 'Continue'
if ($Root -eq "") { $Root = Split-Path -Parent $PSScriptRoot }
$Root = (Resolve-Path $Root).Path
if ($Exe -eq "") { $Exe = Join-Path $Root "build\newtpad.exe" }
if ($Out -eq "") { $Out = Join-Path $env:TEMP "newtpad-sweep" }
$logs = Join-Path $Out "logs"
$fx = Join-Path $Out "fx"
$sess = Join-Path $Out "session"
foreach ($d in @($Out, $logs, $fx, $sess)) { New-Item -ItemType Directory -Force $d | Out-Null }
$env:NEWTPAD_SESSION_DIR = $sess

Add-Type -Namespace NpSweep -Name Clip -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();'
function Clip-Seq { [NpSweep.Clip]::GetClipboardSequenceNumber() }

# --- fixtures ---------------------------------------------------------------
$enc = New-Object System.Text.UTF8Encoding($false)
$txt = Join-Path $fx "hello.txt"
[IO.File]::WriteAllText($txt, "hello world foo`nsecond line foo`nthird ERROR line`n", $enc)
$json = Join-Path $fx "a.json"
[IO.File]::WriteAllText($json, '{"a":[1,2,{"b":null}],"c":"d"}', $enc)
$loss = Join-Path $fx "loss.txt"
[IO.File]::WriteAllText($loss, "on disk`n", $enc)
foreach ($d in @("savefail", "savepath", "watch")) { New-Item -ItemType Directory -Force (Join-Path $fx $d) | Out-Null }

# --- mode list ----------------------------------------------------------------
$src = Join-Path $Root "src\program\test_modes.odin"
$names = Select-String -Path $src -Pattern 'if os\.args\[1\] == "([a-z]+)"' -CaseSensitive |
	ForEach-Object { $_.Matches[0].Groups[1].Value } | Select-Object -Unique
# Never in a sweep: clipboardrealtest writes the owner's real clipboard on
# purpose; cmdlinechild is cmdlinetest's child, which only cmdlinetest can give
# its two arguments (run bare it prints its usage and exits 2).
$skip = @("clipboardrealtest", "cmdlinechild")
# Per-mode extra arguments. A mode not named here runs bare.
$argsFor = @{
	"savefailtest"    = @((Join-Path $fx "savefail"))
	"savepathtest"    = @((Join-Path $fx "savepath"))
	"watchtest"       = @((Join-Path $fx "watch"))
	"colperftest"     = @("8")
	"scrollperftest"  = @("8")
	"regextest"       = @("16")
	"sessionlosstest" = @($loss)
	"drawcount"       = @($txt)
	"jsonperf"        = @($json)
	"crashtest"       = @("panic")
}
# Exit code is not a verdict for these (see MODE_GUARD_EXEMPT / HANDOFF 7).
$noVerdict = @("menuseam", "drawcount", "jsonperf", "crashtest", "celltest", "bigfileperf", "lockprobe", "fsmutate", "mkfixture")

$runs = @()
$runs += [pscustomobject]@{ Name = "modeguardtest"; File = $Exe; Args = @("modeguardtest") }
foreach ($n in $names) {
	if ($n -eq "modeguardtest" -or $skip -contains $n) { continue }
	$a = @($n); if ($argsFor.ContainsKey($n)) { $a += $argsFor[$n] }
	$runs += [pscustomobject]@{ Name = $n; File = $Exe; Args = $a }
}
# Two-argument modes: <file> <mode> [...]. These have NO exit-code verdict at all.
$saveOut = Join-Path $fx "saved.txt"
$runs += [pscustomobject]@{ Name = "2:count"; File = $Exe; Args = @($txt, "count") }
$runs += [pscustomobject]@{ Name = "2:keytest"; File = $Exe; Args = @($txt, "keytest") }
$runs += [pscustomobject]@{ Name = "2:edittest"; File = $Exe; Args = @($txt, "edittest") }
$runs += [pscustomobject]@{ Name = "2:seltest"; File = $Exe; Args = @($txt, "seltest") }
$runs += [pscustomobject]@{ Name = "2:savetest"; File = $Exe; Args = @($txt, "savetest", $saveOut) }
$runs += [pscustomobject]@{ Name = "2:repltest"; File = $Exe; Args = @($txt, "repltest", "foo", "bar") }
$runs += [pscustomobject]@{ Name = "2:filtertest"; File = $Exe; Args = @($txt, "filtertest", "foo") }
$runs += [pscustomobject]@{ Name = "2:findtest"; File = $Exe; Args = @($txt, "findtest", "foo") }
# Last: the live driver's self-test (hidden instances only), the T4 seam test included.
if (-not $NoSelftest) {
	$py = (Get-Command python -ErrorAction SilentlyContinue).Source
	$runs += [pscustomobject]@{ Name = "drive:selftest"; File = $py; Args = @((Join-Path $Root "tools\drive\selftest.py")) }
	# High contrast, read from the pixels of hidden driven frames (HANDOFF 6ep).
	$runs += [pscustomobject]@{ Name = "drive:hcseam"; File = $py; Args = @((Join-Path $Root "tools\drive\hcseamtest.py")) }
	# A closed instance is gone: the hard exit and the teardown watchdog (HANDOFF 6es).
	$runs += [pscustomobject]@{ Name = "drive:exittest"; File = $py; Args = @((Join-Path $Root "tools\drive\exittest.py")) }
	# An HTML page's remote images: a real press on the placeholder, the fake hop only (HANDOFF 6ev).
	$runs += [pscustomobject]@{ Name = "drive:htmlconsent"; File = $py; Args = @((Join-Path $Root "tools\drive\htmlconsenttest.py")) }
}

if ($Parity) {
	$py = (Get-Command python -ErrorAction SilentlyContinue).Source
	$runs += [pscustomobject]@{ Name = "parity:obsidian"; File = $py; Args = @((Join-Path $Root "tools\obsidian-ref\run.py")) }
}

if ($Only.Count -gt 0) { $runs = $runs | Where-Object { $Only -contains $_.Name } }

function Quote-Arg([string]$s) { if ($s -match '[\s"]') { '"' + ($s -replace '"', '\"') + '"' } else { $s } }

$idle0 = Clip-Seq
Start-Sleep -Seconds 5
$idle1 = Clip-Seq
$idleRate = ($idle1 - $idle0) / 5.0
$seqStart = Clip-Seq
$sweepClock = [Diagnostics.Stopwatch]::StartNew()
$rows = @()
foreach ($r in $runs) {
	$safe = $r.Name -replace '[^A-Za-z0-9]', '_'
	$log = Join-Path $logs "$safe.log"
	$errf = Join-Path $logs "$safe.err"
	$psi = New-Object System.Diagnostics.ProcessStartInfo
	$psi.FileName = $r.File
	$psi.Arguments = (($r.Args | ForEach-Object { Quote-Arg $_ }) -join ' ')
	$psi.WorkingDirectory = $Root
	$psi.UseShellExecute = $false
	$psi.RedirectStandardOutput = $true
	$psi.RedirectStandardError = $true
	$psi.CreateNoWindow = $true
	$p = New-Object System.Diagnostics.Process
	$p.StartInfo = $psi
	$seq0 = Clip-Seq
	$sw = [Diagnostics.Stopwatch]::StartNew()
	[void]$p.Start()
	$so = $p.StandardOutput.ReadToEndAsync()
	$se = $p.StandardError.ReadToEndAsync()
	$limit = $TimeoutSec
	if ($r.Name -eq "drive:selftest") { $limit = [Math]::Max($TimeoutSec, 1800) }
	if ($r.Name -eq "drive:hcseam") { $limit = [Math]::Max($TimeoutSec, 1200) }
	if ($r.Name -eq "parity:obsidian") { $limit = [Math]::Max($TimeoutSec, 900) }
	$timedOut = -not $p.WaitForExit($limit * 1000)
	if ($timedOut) { try { $p.Kill() } catch {}; $p.WaitForExit(5000) | Out-Null }
	$sw.Stop()
	$seq1 = Clip-Seq
	$outText = ""; $errText = ""
	try { if ($so.Wait(5000)) { $outText = $so.Result } } catch {}
	try { if ($se.Wait(5000)) { $errText = $se.Result } } catch {}
	[IO.File]::WriteAllText($log, $outText, $enc)
	if ($errText.Length -gt 0) { [IO.File]::WriteAllText($errf, $errText, $enc) }
	$lines = @($outText -split "`r?`n")
	$all = @($lines) + @($errText -split "`r?`n")
	$fail = @($all | Where-Object { $_ -cmatch 'FAIL' }).Count
	$warn = @($all | Where-Object { $_ -cmatch 'WARN' }).Count
	$nonEmpty = @($lines | Where-Object { $_.Trim().Length -gt 0 })
	$summary = ""
	$cand = @($nonEmpty | Where-Object { $_ -match '(all ok|failure|FAIL --|: FAIL$)' })
	if ($cand.Count -gt 0) { $summary = $cand[-1] } elseif ($nonEmpty.Count -gt 0) { $summary = $nonEmpty[-1] }
	if ($summary.Length -gt 110) { $summary = $summary.Substring(0, 110) }
	$code = if ($timedOut) { "TIMEOUT" } else { "$($p.ExitCode)" }
	$verdict = "ok"
	if ($timedOut) { $verdict = "TIMEOUT" }
	elseif ($noVerdict -contains $r.Name -or $r.Name.StartsWith("2:")) { $verdict = if ($fail -gt 0) { "FAIL-LINE" } else { "no-verdict" } }
	elseif ($p.ExitCode -ne 0) { $verdict = "RED" }
	elseif ($fail -gt 0) { $verdict = "FAIL-LINE-EXIT0" }
	if ($StrictClip -and $seq1 -ne $seq0) { $verdict = "CLIP" }
	$rows += [pscustomobject]@{
		Mode = $r.Name; Exit = $code; Secs = [math]::Round($sw.Elapsed.TotalSeconds, 2)
		Lines = $nonEmpty.Count; FAIL = $fail; WARN = $warn; ClipSeq = ($seq1 - $seq0); Verdict = $verdict; Summary = $summary.Trim()
	}
}
$seqEnd = Clip-Seq
$sweepClock.Stop()
$rows | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $Out "sweep.csv")
$rows | Format-Table -AutoSize -Wrap Mode, Exit, Secs, Lines, FAIL, WARN, ClipSeq, Verdict, Summary | Out-String -Width 230
$red = @($rows | Where-Object { $_.Verdict -ne 'ok' -and $_.Verdict -ne 'no-verdict' }).Count
$expect = [math]::Round($idleRate * $sweepClock.Elapsed.TotalSeconds, 0)
"CLIPBOARD in-process guard: every mode_done checks OpenClipboard was never reached (a leak is a FAIL row above)"
"CLIPBOARD sequence $seqStart -> $seqEnd (moved $($seqEnd - $seqStart); the machine moved it $($idle1 - $idle0) in a 5 s idle sample, ~$expect expected over $([math]::Round($sweepClock.Elapsed.TotalSeconds,0)) s)"
"TOTAL modes=$($rows.Count) red=$red secs=$([math]::Round(($rows | Measure-Object Secs -Sum).Sum,1))"
if ($red -gt 0) { exit 1 }
if ($StrictClip -and $seqStart -ne $seqEnd) { exit 1 }
exit 0

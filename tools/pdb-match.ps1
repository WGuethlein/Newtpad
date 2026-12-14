# Checks that a PDB belongs to an exe: the GUID and age the linker wrote into the
# exe's CodeView record must equal the GUID in the PDB's info stream and the age
# in its DBI stream. Those are the two values a debugger compares; a PDB that
# fails here is a PDB no debugger will load for this exe (HANDOFF 6fa).
#
#   tools\pdb-match.ps1 -Exe build\newtpad.exe -Pdb build\newtpad.pdb
#
# Exit 0 = match, 1 = mismatch or unreadable. release.ps1 runs it before it
# archives the pair, so a stale PDB (a failed build that left the previous one in
# place) stops the release instead of being archived as the symbols of this tag.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Pdb
)
$ErrorActionPreference = 'Stop'

function Get-ExeCodeView([byte[]]$b) {
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    if ([BitConverter]::ToUInt32($b, $pe) -ne 0x4550) { throw 'not a PE file' }
    $nsec = [BitConverter]::ToUInt16($b, $pe + 6)
    $optSize = [BitConverter]::ToUInt16($b, $pe + 20)
    $opt = $pe + 24
    if ([BitConverter]::ToUInt16($b, $opt) -ne 0x20B) { throw 'not a PE32+ image' }
    $dbgRva = [BitConverter]::ToUInt32($b, $opt + 112 + 6 * 8)
    $dbgSize = [BitConverter]::ToUInt32($b, $opt + 112 + 6 * 8 + 4)
    if ($dbgRva -eq 0) { throw 'the exe has no debug directory (built without -debug?)' }
    # RVA -> file offset through the section table.
    $sec = $opt + $optSize
    $dbgOff = -1
    for ($i = 0; $i -lt $nsec; $i++) {
        $s = $sec + 40 * $i
        $va = [BitConverter]::ToUInt32($b, $s + 12)
        $vsz = [BitConverter]::ToUInt32($b, $s + 8)
        $raw = [BitConverter]::ToUInt32($b, $s + 20)
        if ($dbgRva -ge $va -and $dbgRva -lt $va + $vsz) { $dbgOff = $raw + ($dbgRva - $va) }
    }
    if ($dbgOff -lt 0) { throw 'the debug directory is outside every section' }
    for ($e = 0; $e -lt [int]($dbgSize / 28); $e++) {
        $d = $dbgOff + 28 * $e
        if ([BitConverter]::ToUInt32($b, $d + 12) -ne 2) { continue } # IMAGE_DEBUG_TYPE_CODEVIEW
        $p = [BitConverter]::ToUInt32($b, $d + 24)
        if ([Text.Encoding]::ASCII.GetString($b, $p, 4) -ne 'RSDS') { throw 'the CodeView record is not RSDS' }
        $g = New-Object byte[] 16
        [Array]::Copy($b, $p + 4, $g, 0, 16)
        $end = [Array]::IndexOf($b, [byte]0, $p + 24)
        return [pscustomobject]@{
            Guid = [Guid]::new($g)
            Age  = [BitConverter]::ToUInt32($b, $p + 20)
            Path = [Text.Encoding]::UTF8.GetString($b, $p + 24, $end - ($p + 24))
        }
    }
    throw 'the exe has no CodeView debug entry'
}

function Read-MsfStream([byte[]]$b, [int]$bs, [int[]]$blocks, [int]$size) {
    $out = New-Object byte[] $size
    $at = 0
    foreach ($blk in $blocks) {
        $n = [math]::Min($bs, $size - $at)
        if ($n -le 0) { break }
        [Array]::Copy($b, [int64]$blk * $bs, $out, $at, $n)
        $at += $n
    }
    return , $out
}

function Get-PdbIdentity([byte[]]$b) {
    $magic = [Text.Encoding]::ASCII.GetString($b, 0, 24)
    if ($magic -ne 'Microsoft C/C++ MSF 7.00') { throw 'not an MSF 7.00 PDB' }
    $bs = [BitConverter]::ToInt32($b, 32)
    $dirBytes = [BitConverter]::ToInt32($b, 44)
    $mapAddr = [BitConverter]::ToInt32($b, 52)
    $dirBlockCount = [int][math]::Ceiling($dirBytes / $bs)
    $dirBlocks = @(for ($i = 0; $i -lt $dirBlockCount; $i++) { [BitConverter]::ToInt32($b, $mapAddr * $bs + 4 * $i) })
    $dir = Read-MsfStream $b $bs $dirBlocks $dirBytes
    $nstreams = [BitConverter]::ToInt32($dir, 0)
    $sizes = @(for ($i = 0; $i -lt $nstreams; $i++) { [BitConverter]::ToInt32($dir, 4 + 4 * $i) })
    $at = 4 + 4 * $nstreams
    $lists = @{}
    for ($i = 0; $i -lt $nstreams; $i++) {
        $sz = [math]::Max($sizes[$i], 0)
        $cnt = [int][math]::Ceiling($sz / $bs)
        $lists[$i] = @(for ($j = 0; $j -lt $cnt; $j++) { [BitConverter]::ToInt32($dir, $at + 4 * $j) })
        $at += 4 * $cnt
    }
    if ($nstreams -lt 4) { throw 'the PDB has no DBI stream' }
    $info = Read-MsfStream $b $bs $lists[1] $sizes[1]
    $dbi = Read-MsfStream $b $bs $lists[3] $sizes[3]
    $g = New-Object byte[] 16
    [Array]::Copy($info, 12, $g, 0, 16)
    return [pscustomobject]@{
        Guid = [Guid]::new($g)
        Age  = [BitConverter]::ToUInt32($dbi, 8)
    }
}

try {
    $cv = Get-ExeCodeView ([IO.File]::ReadAllBytes((Resolve-Path $Exe).Path))
    $pd = Get-PdbIdentity ([IO.File]::ReadAllBytes((Resolve-Path $Pdb).Path))
} catch {
    Write-Host "pdb-match: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
Write-Host "  exe: {$($cv.Guid)} age $($cv.Age) ($($cv.Path))"
Write-Host "  pdb: {$($pd.Guid)} age $($pd.Age)"
if ($cv.Guid -ne $pd.Guid -or $cv.Age -ne $pd.Age) {
    Write-Host 'pdb-match: the PDB does not belong to this exe.' -ForegroundColor Red
    exit 1
}
Write-Host 'pdb-match: the PDB belongs to this exe.' -ForegroundColor Green
exit 0

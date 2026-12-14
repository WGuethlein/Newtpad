# Newtpad release cutter. Derives the version from src/program/version.odin (the
# single source of truth), builds the release exe, tags v<version>, and pushes
# the current branch + the tag to origin. If GitHub CLI (gh) is installed it also
# creates a GitHub Release with the exe attached; otherwise it prints the manual
# upload step.
#
#   .\release.ps1              build, tag, push (and gh release if available)
#   .\release.ps1 -NoPush      build + tag locally only
#   .\release.ps1 -DryRun      print what it would do, change nothing
#
# There is one download: newtpad.exe, which is its own installer (it offers to
# install when started from anywhere else; HANDOFF 6ez), plus newtpad.exe.sig,
# the signature the updater requires. The Inno Setup installer is gone.
#
# The release PDB is kept, never uploaded: $env:USERPROFILE\.newtpad-release\symbols\v<version>\ holds the
# exe, its PDB and its .sig (tools\archive-symbols.ps1; HANDOFF 6fa says how to
# read a crash dump with them).
param(
    [switch]$NoPush,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

# --- version (single source of truth) ---
$verLine = Select-String -Path 'src\program\version.odin' -Pattern 'NEWTPAD_VERSION\s*::\s*"([^"]+)"'
if (-not $verLine) { Write-Error 'Could not find NEWTPAD_VERSION in src\program\version.odin'; exit 1 }
$version = $verLine.Matches[0].Groups[1].Value
$tag = "v$version"
Write-Host "Releasing $tag" -ForegroundColor Cyan

# --- code signing (stub) -----------------------------------------------------
#
# Blocked on a purchased certificate, and deliberately inert until then. Read
# docs/development-loop.md "Signing" before touching this: no certificate, no
# .pfx path and no password is ever handled here, prompted for, or committed.
#
# When it becomes real it stays that way. NEWTPAD_SIGN_THUMBPRINT names a
# certificate ALREADY INSTALLED in the current user's certificate store;
# signtool finds the private key through the store, so there is no file to point
# at and nothing to type. A hardware- or HSM-backed EV certificate prompts for
# its PIN in the driver's own dialog, outside this script.
#
function Invoke-CodeSign {
    param([Parameter(Mandatory = $true)][string[]]$Paths)

    if (-not $env:NEWTPAD_SIGN_THUMBPRINT) {
        Write-Host "  signing: skipped, no certificate configured ($($Paths.Count) file(s))" -ForegroundColor DarkGray
        return
    }
    Write-Host '  signing: NEWTPAD_SIGN_THUMBPRINT is set, but signing is still a stub - nothing was signed.' -ForegroundColor Yellow
    Write-Host '  signing: uncomment the block in release.ps1 once the certificate exists.' -ForegroundColor Yellow

    # --- uncomment from here -------------------------------------------------
    # signtool ships with the Windows SDK and is not on PATH by default.
    # $signtool = (Get-Command signtool.exe -ErrorAction SilentlyContinue).Source
    # if (-not $signtool) {
    #     $found = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Filter signtool.exe -Recurse -ErrorAction SilentlyContinue |
    #         Where-Object { $_.FullName -like '*\x64\*' } | Sort-Object FullName -Descending | Select-Object -First 1
    #     if ($found) { $signtool = $found.FullName }
    # }
    # if (-not $signtool) { Write-Error 'signtool.exe not found - install the Windows SDK signing tools.'; exit 1 }
    #
    # /sha1 selects a certificate already in the store, by thumbprint. Never /f
    # with a .pfx path and never /p with a password: either would put
    # certificate material into this file or into a shell history. /fd and /td
    # pin SHA256 because SHA1 signatures are no longer accepted, and /tr
    # timestamps so signatures keep verifying after the certificate expires.
    # & $signtool sign /sha1 $env:NEWTPAD_SIGN_THUMBPRINT /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /v @Paths
    # if ($LASTEXITCODE -ne 0) { Write-Error 'signtool sign failed.'; exit 1 }
    # & $signtool verify /pa /v @Paths
    # if ($LASTEXITCODE -ne 0) { Write-Error 'signtool verify failed - the artifacts are not properly signed.'; exit 1 }
    # Write-Host "  signed $($Paths.Count) file(s)" -ForegroundColor Green
    #
    # Also delete the "This build is unsigned" paragraph from $notes below.
    # --- to here --------------------------------------------------------------
}

# --- refuse to release a dirty or already-tagged tree ---
if ((git status --porcelain).Length -gt 0) { Write-Error 'Working tree is dirty. Commit the version bump and fixes first.'; exit 1 }
if (git tag --list $tag) { Write-Error "$tag already exists. Bump NEWTPAD_VERSION before cutting a new release."; exit 1 }

# --- build the shipped exe ---
Write-Host 'Building release...' -ForegroundColor Cyan
if (-not $DryRun) {
    $bat = Join-Path $PSScriptRoot 'build.bat' # absolute: cmd does not search the cwd
    cmd /c "`"$bat`" release"
    if ($LASTEXITCODE -ne 0) { Write-Error 'Release build failed.'; exit 1 }
}
$exe = 'build\newtpad.exe'
if (-not $DryRun -and -not (Test-Path $exe)) { Write-Error "Release exe missing: $exe"; exit 1 }
if (-not $DryRun) {
    # The exe's VERSIONINFO is generated from version.odin (tools\gen-version-rh.ps1)
    # and cached as build\newtpad.res. If that cache goes stale the exe reports the
    # PREVIOUS version while the tag below carries the new one - they disagree while
    # looking like they agree, which is the failure tools\res-stale.ps1 exists to
    # prevent and this is the moment it would land in a published Release.
    $fileVer = (Get-Item $exe).VersionInfo.FileVersion
    if ($fileVer -ne $version) {
        Write-Error "Built exe reports FileVersion '$fileVer' but version.odin says '$version'. The version resource is stale: delete build\newtpad.res and rebuild."
        exit 1
    }
    Write-Host "  FileVersion $fileVer matches version.odin" -ForegroundColor Green

    $mb = [math]::Round((Get-Item $exe).Length / 1MB, 2)
    Write-Host "  built $exe ($mb MB)" -ForegroundColor Green
    Invoke-CodeSign -Paths @($exe)
}

# --- the update signature (installer/updater spec section 8) ---
# AFTER code signing: Authenticode changes the exe's bytes, and the .sig must
# cover the bytes that are uploaded. BEFORE the tag: tools\sign\sign-release.ps1
# stops the release (exit 1) when a key is trusted but the release cannot be
# signed with it. Only the state with no key at all may release unsigned.
$sig = "$exe.sig"
$signed = $false
if (-not $DryRun) {
    $signer = 'build\newtpad-sign.exe'
    & odin build tools\sign -collection:src=src "-out:$signer"
    if ($LASTEXITCODE -ne 0) { Write-Error 'The signing tool did not build. Nothing was tagged.'; exit 1 }
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'tools\sign\sign-release.ps1') -Exe $exe -Signer $signer
    switch ($LASTEXITCODE) {
        0 { $signed = $true }
        2 { }
        default { Write-Error 'The release is not signed for the updater. Nothing was tagged.'; exit 1 }
    }
}

# --- keep the symbols (HANDOFF 6fa) ---
# AFTER every step that can change the exe's bytes, so the archived exe is the
# uploaded one. BEFORE the tag: a PDB that does not match the exe (a failed
# build that left the previous PDB) stops the release, because a tag without
# usable symbols is a release whose crash dumps nobody can read. The PDB is
# never uploaded; it holds procedure names and this machine's source paths.
$archive = Join-Path $PSScriptRoot 'tools\archive-symbols.ps1'
if ($DryRun) {
    Write-Host "[dry run] would check build\newtpad.pdb against $exe and keep both in $env:USERPROFILE\.newtpad-release\symbols\$tag"
} else {
    $sigArg = if ($signed) { $sig } else { '' }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $archive -Exe $exe -Pdb 'build\newtpad.pdb' -Tag $tag -Sig $sigArg
    if ($LASTEXITCODE -ne 0) { Write-Error 'The release symbols were not kept. Nothing was tagged.'; exit 1 }
}

if ($DryRun) { Write-Host "[dry run] would tag $tag and push"; exit 0 }

# --- tag ---
git tag -a $tag -m "Newtpad $tag"
if ($NoPush) { Write-Host "Tagged $tag locally (-NoPush)."; exit 0 }

# --- push branch + tag ---
$branch = (git rev-parse --abbrev-ref HEAD).Trim()
# git writes progress and "Everything up-to-date" to stderr. Under
# $ErrorActionPreference = 'Stop' that stderr is a terminating error, so a branch
# that was already pushed stopped the script after the tag and before the
# Release (v0.139.0 and v0.140.0 were finished by hand). Judge by the exit code.
$eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
git push origin $branch 2>&1 | ForEach-Object { "$_" }
$pushBranch = $LASTEXITCODE
git push origin $tag 2>&1 | ForEach-Object { "$_" }
$pushTag = $LASTEXITCODE
$ErrorActionPreference = $eap
if ($pushBranch -ne 0 -or $pushTag -ne 0) { Write-Error "git push failed (branch $pushBranch, tag $pushTag)."; exit 1 }

# --- GitHub Release (needs gh) ---
# A shell opened before gh was installed does not have it on PATH, so look in the
# default install location too. Getting this wrong once meant the tag was pushed
# and the Release silently skipped, with the manual-upload fallback printed as
# though gh were absent.
$gh = (Get-Command gh -ErrorAction SilentlyContinue).Source
if (-not $gh) {
    $fallback = 'C:\Program Files\GitHub CLI\gh.exe'
    if (Test-Path $fallback) { $gh = $fallback }
}
if (-not $gh) {
    Write-Host "Pushed tag $tag, but 'gh' was not found on PATH or at the default install path." -ForegroundColor Yellow
    Write-Host "No GitHub Release was created. Install 'gh', or upload $exe manually at:" -ForegroundColor Yellow
    Write-Host "  https://github.com/WGuethlein/Newtpad/releases/new?tag=$tag"
    exit 1
}

# Prepended to the auto-generated notes. The repo is public and the exe is
# unsigned, so every download trips SmartScreen; say so rather than letting it
# look like a broken binary. Delete this once signing is in place.
#
# ASCII only, deliberately. PowerShell 5.1 decodes a BOM-less .ps1 as ANSI, so a
# non-ASCII character here is already mojibake by the time gh is invoked. An em
# dash in this string shipped as "a-EUR-quote" in the published v0.13.0 notes.
$notes = @"
**This build is unsigned.** Windows SmartScreen will warn when you download or first run it. Choose **More info**, then **Run anyway**. Code signing needs a purchased certificate and is tracked as ship-readiness work.
"@

# The exe first, always: it is the one that needs no install.
$assets = @($exe)
if ($signed) { $assets += $sig }
& $gh release create $tag @assets --title "Newtpad $tag" --notes $notes --generate-notes
if ($LASTEXITCODE -ne 0) { Write-Error "gh release create failed for $tag."; exit 1 }
Write-Host "GitHub Release $tag created with $($assets.Count) asset(s) attached." -ForegroundColor Green

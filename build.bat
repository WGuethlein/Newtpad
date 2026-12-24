@echo off
REM Newtpad build script. One script, no build-system sprawl.
REM Usage: build.bat [release] [run]
REM   (default = -debug with symbols; "release" = -o:speed with a PDB; "run" launches after)
REM        build.bat html = a debug build with the HTML view, build\newtpad-html.exe. It is off
REM   everywhere else (src\program\html_switch.odin). The gate builds this one and tests it.

setlocal enabledelayedexpansion
if not exist build mkdir build

REM One artifact needs MSVC tooling: the manifest resource (rc). It is compiled
REM once and cached. (The SEH shim's cl step went with the shim: nothing maps a
REM file any more.)
REM
REM The cache is invalidated by TIMESTAMP, not just by absence. It used to be
REM absence only, which meant editing newtpad.rc, the manifest or the icon left
REM a stale build\newtpad.res in place and the build silently shipped the old
REM resource. That cost a wrong release-size measurement the day the icon
REM landed, and would have shipped a stale icon just as quietly.
set "NEED_MSVC="
if not exist build\newtpad.res set "NEED_MSVC=1"
if exist build\newtpad.res (
	set "RES_STALE="
	for /f "usebackq delims=" %%T in (`powershell -NoProfile -ExecutionPolicy Bypass -File tools\res-stale.ps1`) do set "RES_STALE=%%T"
	if "!RES_STALE!"=="stale" (
		del /q build\newtpad.res
		set "NEED_MSVC=1"
	)
)
if defined NEED_MSVC call :msvc_artifacts || exit /b 1

REM Release is the shipped app: GUI subsystem, so launching it never flashes a
REM console window. Debug keeps the console subsystem because the headless test
REM modes (test_modes.odin) print their results to stdout.
REM
REM The harness is `package main`, so it ships inside whatever exe is built.
REM `release` gates it out via NEWTPAD_TESTS (see test_modes.odin). `release tests`
REM is the way back in: some measurements are only meaningful against an -o:speed
REM build (a held key over a 300-row column rectangle, the project notes), and gating
REM without this row would make that class of measurement impossible. It keeps the
REM console subsystem, or the modes would have nowhere to print.
REM
REM Release has symbols too: -debug writes build\newtpad.pdb from the same link
REM as the exe, so its GUID and age match, and release.ps1 archives the pair per
REM tag so a customer's crash dump can be resolved. -debug also
REM sets ODIN_DEBUG, so NEWTPAD_DEBUG=false turns the debug BEHAVIOR back off
REM (log level, stderr echo, debug-only asserts); src\ reads only NEWTPAD_DEBUG.
REM /PDBALTPATH stores the bare name "newtpad.pdb" in the exe instead of this
REM machine's build path, and -source-code-locations:filename does the same for
REM the source paths that an assert or a bounds check prints ("doc.odin", not the
REM build machine's folders and account name). Cost: +3 KB exe, about +4 s of build.
REM
REM /DEPENDENTLOADFLAG:0x800 (LOAD_LIBRARY_SEARCH_SYSTEM32): the DLLs this exe
REM needs come from System32 only. Without it Windows looks in the exe's own folder
REM first, so a dwmapi.dll that a web page left in Downloads would run in Newtpad.
REM Every DLL the exe needs is a system one. tools\exe_kind.ps1 -LoadFlag reads the
REM flag back from the built file. It covers the DLLs named in this exe, not the ones
REM that THOSE need (dxgi.dll for d3d11.dll), which Windows loads before main.
REM
REM /DELAYLOAD: those parents load at their first call instead, after main has told
REM Windows to look in System32 only (src\platform\dllsearch.odin). A new system
REM library that is not a KnownDLL belongs in this list; tools\drive\dllplanttest.py
REM --scan tells.
REM
REM /NODEFAULTLIB:libucrt.lib /DEFAULTLIB:ucrt.lib: the C runtime comes in two halves.
REM The compiler's half (start code, memcpy, exceptions) stays inside the exe; the half
REM that is a part of Windows (ucrtbase.dll, in memory already for user32) is used from
REM there and not copied in. 0.1 MB less, and nothing to install.
set "OPT=-debug"
set "NP_LINK=/STACK:8388608 /DEPENDENTLOADFLAG:0x800 /NODEFAULTLIB:libucrt.lib /DEFAULTLIB:ucrt.lib"
for %%D in (d3d11 dxgi D3DCOMPILER_47 DWrite WindowsCodecs dwmapi dbghelp urlmon WINHTTP) do set "NP_LINK=!NP_LINK! /DELAYLOAD:%%D.dll"
set "RELSYM=-debug -define:NEWTPAD_DEBUG=false -source-code-locations:filename"
if "%1"=="release" set "OPT=-o:speed %RELSYM% -subsystem:windows -define:NEWTPAD_TESTS=false"
if "%1"=="release" if "%2"=="tests" set "OPT=-o:speed %RELSYM% -define:NEWTPAD_TESTS=true"
if "%1"=="release" set "NP_LINK=%NP_LINK% /PDBALTPATH:newtpad.pdb"
set "EXE=build\newtpad.exe"
if "%1"=="html" set "OPT=-debug -define:NEWTPAD_HTML_VIEW=true"
if "%1"=="html" set "EXE=build\newtpad-html.exe"

REM -resource embeds newtpad.res, which carries the application manifest
REM declaring per-monitor-v2 DPI awareness. Building without it (a bare
REM `odin build src\program`) yields a DPI-unaware exe that renders bitmap-
REM stretched on non-96-DPI displays -- fine for the headless test modes, wrong
REM for anything you look at.
REM
REM -extra-linker-flags "/STACK:8388608" raises the thread stack from the
REM 1 MB default to 8 MB. test_modes.odin is one enormous procedure with many
REM nested test procs, each getting its own Odin stack frame on top of
REM test_mode_dispatch's already-large one; `blocktest` has hit a real
REM STATUS_STACK_OVERFLOW twice from this.
REM This one flag (applies to both debug and release, since both go through
REM this same invocation via %OPT%) raises the ceiling so the next added test
REM case doesn't crash with a cause that's invisible from the error alone.
REM
REM A shipped release is built through build\product, a junction to src\program that
REM lives as long as the build. Odin names a project after its folder, and the test files
REM start with "#+build-project-name !product": so a release has neither them nor what
REM they import, which made it 0.16 MB larger (src\program\harness.odin). rmdir takes the
REM junction away and never what is behind it.
REM
REM ODIN_CRYPTO_COMPACT is the crypto library's own switch: a signature check without
REM 56 KB of ready-made numbers. It takes a fraction of a millisecond longer, and there
REM is one check of the license per start and one per update.
set "MAIN=src\program"
if "%1"=="release" if not "%2"=="tests" set "MAIN=build\product"
if exist build\product rmdir build\product
if "%MAIN%"=="build\product" mklink /J build\product src\program >nul
if "%MAIN%"=="build\product" if not exist build\product\main.odin (
	echo build: could not make the junction build\product
	exit /b 1
)
REM The last exe goes first. A build that failed must not leave one behind that a script
REM then takes for the new one (2026-12-24: that one was a release, and a sweep of test modes
REM opened ordinary windows with it for nine minutes).
if exist %EXE% del /f /q %EXE% 2>nul
if exist %EXE% (
	echo build: %EXE% is running or locked - close it and build again
	if exist build\product rmdir build\product
	exit /b 1
)
odin build %MAIN% -out:%EXE% %OPT% -define:ODIN_CRYPTO_COMPACT=true -collection:src=src -resource:build\newtpad.res -extra-linker-flags:"%NP_LINK%"
REM A compiler that crashes ends with a negative code, and "if errorlevel 1" lets that pass.
set "BUILT=%errorlevel%"
if exist build\product rmdir build\product
if not "%BUILT%"=="0" exit /b 1
if not exist %EXE% (
	echo build: the compiler ended without an exe and without a word - build again
	exit /b 1
)

if "%1"=="run" build\newtpad.exe
if "%2"=="run" %EXE%
exit /b 0

REM --- rc needs its own env, so locate MSVC via vswhere and build the resource ---
:msvc_artifacts
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (
	echo build: vswhere not found - install Visual Studio C++ tools
	exit /b 1
)
REM Note: this line prints a harmless "'vswhere.exe' is not recognized" to stderr
REM (the sub-shell re-parses the "(x86)" in the path) yet still resolves VSPATH,
REM so the build succeeds. Only exercised when build\ is empty. If VSPATH ever
REM comes back unset the check below catches it -- don't read that message as the
REM failure.
for /f "usebackq delims=" %%i in (`"%VSWHERE%" -latest -prerelease -property installationPath`) do set "VSPATH=%%i"
if not defined VSPATH (
	echo build: could not locate a Visual Studio install via vswhere
	exit /b 1
)
call "%VSPATH%\VC\Auxiliary\Build\vcvars64.bat" >nul
if not exist build\newtpad.res (
	REM version.rh carries NEWTPAD_VERSION in rc's syntax for the VERSIONINFO
	REM block. Generated rather than hand-written so a version bump touches only
	REM version.odin -- see tools\gen-version-rh.ps1. /I build is what lets the
	REM .rc's #include find it.
	powershell -NoProfile -ExecutionPolicy Bypass -File tools\gen-version-rh.ps1
	if errorlevel 1 exit /b 1
	rc /nologo /I src\platform /I build /fo build\newtpad.res src\platform\newtpad.rc
	if errorlevel 1 exit /b 1
)
exit /b 0

# Installer and updater, built into newtpad.exe — design spec

Date 2026-12-13. Base: `main` at `9cb1892` (v0.136.0); rebased onto v0.137.0 (trusted servers)
before the first code commit. Branch `feat/installer-updater`. Target version **0.138.0**, HANDOFF
**§6ez**.

Status: design. Every claim about existing code was read at the base commit unless marked
**(unverified)**.

---

## 0. Owner decisions (Wyatt, 2026-12-13, fixed)

1. **The installer is newtpad.exe.** No Inno Setup, no MSIX. One file to download. Started from
   outside the install folder, Newtpad offers to install. Per user, no admin:
   `%LOCALAPPDATA%\Newtpad\newtpad.exe` — the path `install.ps1` uses today
   (`install.ps1:23-24`) and the `.iss` default (`DefaultDirName={localappdata}\Newtpad`), so
   every existing install is upgraded **in place**. The install makes: a Start menu shortcut, the
   "Open with" registration for every extension in `text_exts.txt` (exactly what `install.ps1`
   and the `.iss` write), the user `PATH` entry (`install.ps1` adds it today), and an entry in
   Windows Settings ▸ Apps whose uninstall runs `newtpad.exe --uninstall`. The uninstall removes
   everything the install made and keeps `%APPDATA%\Newtpad` unless the user asks. The user can
   decline and run portable; a "no" is remembered.
2. **Updater: check at start, then ask.** At most one check per 24 h, at start, on a worker, one
   HTTPS GET to the GitHub Releases API. A setting turns the automatic check off; "Check for
   updates" in About still works. A newer version is a quiet notice (never a modal at start). One
   click downloads, verifies, stages, and swaps the exe (rename the running exe aside, move the
   new one in), then offers a restart through the normal close path (hot exit). Never
   `TerminateProcess` the user's instance; never lose unsaved text. The old exe is deleted at the
   next start. A failure at any step leaves the current exe working and says so in one line.
3. **Trust: our own Ed25519 signature.** `release.ps1` signs each release exe with a private key
   that is never in the repo, and attaches the signature file. The public key is compiled in. The
   updater refuses a download whose signature does not verify, and any version that is not newer.
   **Until the real key exists, release.ps1 says it did not sign, and the updater refuses
   everything.** Claude does not make the real key.

Later (licence work, not now): paid updates for a 3-year window. This branch leaves one seam: a
check that can refuse an update by its signed release date (§4.4).

**Checked, not assumed:** the installed Odin (`dev-2026-07-nightly:819fdc7`) ships
`core:crypto/ed25519` (`sign`, `verify`, `private_key_set_bytes`, `public_key_set_bytes`) and
`core:crypto/sha2`. No new library.

---

## 1. What exists (base commit)

| Piece | Where | Kept / changed |
|---|---|---|
| Manual check: worker, `version_parse`, `version_newer`, `update_extract_tag`, `update_decide` | `src/program/update.odin` | kept; the worker gains a quiet mode, the result gains a download step |
| One HTTPS GET, no redirects | `plat.http_get` (`platform/http.odin:213`) | kept for the API call |
| Redirecting fetch, https-only, public hosts, peer check, wall deadline, size cap | `plat.http_fetch` (`http.odin:811`), one hop replaceable in tests (`g_http_hop`) | reused for the two downloads; the hop gains an `accept` field |
| About ▸ Updates row, `update_note` | `settings_sheet.odin:330-339` | a switch row and an Update / Restart button are added |
| "Newer" notice: Open releases page / Not now | `update_poll` (`update.odin:388`) | becomes **Update** / Not now |
| Hard exit after main | `plat.process_exit_hard` (`exit.odin`) | gains an armed restart (§5) |
| Single-instance mutex, primary mark | `platform/instance.odin` | gains `instance_release` for the restart |
| `install.ps1`, `installer/newtpad.iss`, `build-installer.ps1` | repo root | **unchanged** in this branch (owner question §11) |

---

## 2. File layout

```
src/base/release_sig.odin        THE TRUST CHECK (pure): the signature file's format, sign, verify.
src/base/release_sig_test.odin   odin test: round trip, every tamper, wrong key, no key.
src/program/update.odin          the check (as today) + the quiet start check + the 24 h rule.
src/program/update_apply.odin    THE TRUST PATH, end to end, in one file: download -> verify ->
                                 stage -> swap -> re-read; the restart; the old-exe cleanup.
src/program/release_pubkey.txt   the public key, 64 hex chars, or "none". #load-ed.
src/program/install.odin         the install offer, install, uninstall (plan + apply).
src/platform/install.odin        registry (HKCU, redirectable in tests), the .lnk, folders,
                                 the environment broadcast, the exe swap primitives.
tools/sign/main.odin             newtpad-sign: keygen / sign / verify / check.
```

A security reviewer reads `release_sig.odin` and `update_apply.odin`, in that order, and has the
whole trust path.

---

## 3. The signature file

Asset `newtpad.exe.sig` beside `newtpad.exe` on the GitHub release. ASCII, LF, exactly six lines:

```
newtpad-release 1
version 0.138.0
date 2026-12-13
size 2834432
sha256 <64 lowercase hex of the exe>
ed25519 <128 lowercase hex>
```

- The **signed message** is the bytes of the first five lines, each with its `\n` — the whole
  file up to (not including) `ed25519 `. The first line is a domain and format tag, so a signature
  made by this key for anything else can never pass as a release.
- The parser is strict: this order, these keys, one space, LF only, no blank or extra line, no
  trailing bytes, lowercase hex, decimal size with no sign or leading zero, `version` must
  `version_parse` (digits only, no `v`), `date` must be `YYYY-MM-DD`. Max 512 bytes. Any deviation
  is a refusal, never a best effort.
- `verify` uses `ed25519.verify` with `allow_small_order_A = false` (the default).

---

## 4. The trust decision

### 4.1 One procedure

`base.release_check(pub, sig_file, exe, expected, running) -> Release_Verdict` decides, in this
order, and the first failure is the answer:

1. **No key compiled in** (`release_pubkey.txt` is `none`, or not 64 hex, or not a valid point)
   → `.No_Key`. Until Wyatt makes the key, every update is refused here.
2. The signature file does not parse → `.Bad_Format`.
3. The Ed25519 signature over the signed message does not verify → `.Bad_Signature`.
4. The signed `version` is not the version the API announced (`expected`) → `.Wrong_Version`.
   (A signed old release replayed under a new tag fails here.)
5. The signed version is not newer than the running one → `.Not_Newer` (no downgrade, no
   reinstall of the same version).
6. `len(exe) != size` → `.Bad_Size`; `sha256(exe) != sha256` → `.Bad_Hash`.
7. The exe does not start with `MZ` → `.Not_Exe` (cheap; the hash already binds it).

Only `.Ok` lets the bytes touch the disk.

### 4.2 The URL

Never taken from the response. The API's `tag_name` goes through `version_parse` (three runs of
digits). The download URLs are built from the three integers and constants:
`https://github.com/WGuethlein/Newtpad/releases/download/v{a}.{b}.{c}/newtpad.exe` and `….sig`.
GitHub answers with a redirect to its asset host; `plat.http_fetch` follows at most 3, each re-checked
(https only, port 443, no local or dotless name, no IP literal, peer address not inward). Caps:
signature 4 KB, exe 64 MB. Wall deadline 120 s for the exe, 30 s for the signature.

### 4.3 Threat model

| Attacker | Stopped by |
|---|---|
| On the network, no valid TLS cert | WinHTTP TLS; and the signature anyway |
| Controls the GitHub account or a release asset, not the key | §4.1 step 3 |
| Replays an older signed release as "latest" | steps 4–5 |
| Serves a huge or endless body | the hop's size cap and the wall deadline |
| Redirects to a LAN / localhost service | `http_fetch`'s policy and the peer check |
| Puts text in `tag_name` to steer the URL | §4.2: only parsed integers reach the URL |
| Swaps the staged file between verify and move | the bytes are verified in memory, written, moved in, then **read back and hashed again**; a mismatch rolls back |
| Has the private key | **not stopped.** Mitigation: the key never enters the repo or the build machine's repo folder; rotation needs a release that compiles a new key in. |
| Has code execution as the same user | out of scope (they already own the account) |
| Hides updates (freeze) | out of scope; the user can still download by hand |

### 4.4 The licence seam

`update_licence_allows(release_date) -> bool`, in `update_apply.odin`, called after `.Ok`. Today it
returns `true`. The paid-update window ("updates for 3 years from purchase") becomes a compare
against the signed `date` — signed, so a release cannot lie about its date.

---

## 5. The swap and the restart

### 5.1 Stage and swap (`plat.exe_replace`)

Given the target path `T` (the running exe, `exe_path()`) and verified bytes:

1. Write `T.new` (create, write, flush, close). Fail → delete `T.new`, stop. `T` untouched.
2. `MoveFileExW(T, T.old-<pid>, WRITE_THROUGH)`. Windows allows renaming a running exe (the image
   section holds the file, not its name). Fail → delete `T.new`, stop. `T` untouched.
3. `MoveFileExW(T.new, T, WRITE_THROUGH)`. Fail → move `T.old-<pid>` back to `T`; delete `T.new`.
4. Read `T` back and compare its SHA-256 with the verified one. Different → put the old exe back
   (`T` → `T.bad`, `T.old-<pid>` → `T`), delete `T.bad`.

The same primitive installs: the "verified bytes" are then this exe's own bytes.

### 5.2 Cleanup

At start, the primary deletes `newtpad.exe.old-*`, `newtpad.exe.new` and `newtpad.exe.bad` in its
own folder. A file still in use (an old torn-off window) fails to delete and is tried next start.

### 5.3 Restart

"Restart now" (notice action and About button):

- If Restore session is **off** and a tab has unsaved changes: refuse with one line ("Save your
  changes first: Restore session is off, so Newtpad would not bring them back."). Nothing closes.
- Else arm the restart (`plat.exit_restart_arm(T)`) and post `WM_CLOSE` (`window_request_close`):
  the ordinary close. Hot exit saves every tab and unsaved buffer (`main.odin:1876`).
- `plat.process_exit_hard` — the one exit every GUI run takes, the teardown watchdog's too — sees the
  armed restart: it **closes the single-instance mutex**, starts `T` with **no arguments**, then
  ends this process as before. The new process claims the mutex, is primary, restores the session.
  The old process never had its primary mark at this point (`instance_unmark_primary` runs at the
  start of shutdown), and the session is on disk before the mutex is released.
- No `TerminateProcess` of anything but ourselves at our own exit (what `process_exit_hard`
  already does).

---

## 6. The update state machine (main thread)

```
Idle --start check (manual, or at start when due)--> Checking --worker done-->
   Up_To_Date | Failed                                   (manual: a note; at start: silent, logged)
   Newer(tag)  --notice "Newtpad X is available." [Update] [Not now]; About row: [Update to X]
Newer --Update--> Downloading (worker: sig, exe, release_check, exe_replace)
   --ok--> Ready(tag): Success notice "Newtpad X is installed. Restart to use it." [Restart now] [Later];
           About row: [Restart now]
   --fail--> Newer(tag) + Error notice, one line: "Could not update: <reason>. Newtpad <running> still works."
Ready --Restart now--> §5.3
```

One worker at a time (check or download). `app_destroy` joins it (as `update_stop` does). The
download worker holds its bytes privately; it writes to disk only after `.Ok`, so a cancel at exit
cannot leave a half-swapped exe (the swap runs to completion once begun: four renames, < 50 ms).

### 6.1 The automatic check

At start, after the window exists, the **primary** only:

```
due = settings.update_auto && (now - last_check >= 24 h || last_check > now)
```

`last_check` lives in `update-state.txt` beside `settings.txt` (`session_dir`), written when a
check **starts** (so a machine with no network still checks once a day, not at every start). The
setting is `update_auto` in `settings.txt`, default on. **Test builds never auto-check or
auto-offer** (`NEWTPAD_TESTS`): a debug exe started by a harness must not reach the network; the
decision itself (`update_auto_due`) is pure and tested.

### 6.2 UI (spec §11.3 About, §11.6 notices)

About, in this order:
- "Newtpad {version}" / build date (as today).
- **Updates** — description is the state ("Newtpad asks GitHub if there is a newer version." /
  "Checking…" / "Newtpad X is available." / "Downloading Newtpad X…" / "Newtpad X is installed.
  Restart to use it." / "Could not update: …"). Control: primary button "Check for updates", or
  "Update to X" when Newer, or "Restart now" when Ready.
- **Check at start** (NEW) — switch, "Once a day, when Newtpad starts. Only the version number is
  asked for; nothing about you or your files is sent."
- **Install** (NEW, only when this exe is not the installed one) — "Install Newtpad on this PC"
  button; description "Adds Newtpad to the Start menu and to Open with. Your settings stay where
  they are." When installed: no row.
- Licence, Logs (as today).

Notices: Info for "available" (hides after 7 s like every Info; About keeps the state), Success for
"installed", Error for a failure (stays until closed). Never a question at start.

---

## 7. The installer

### 7.1 Where things go (per user, HKCU only)

| What | Where |
|---|---|
| exe | `%LOCALAPPDATA%\Newtpad\newtpad.exe` |
| Start menu | `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Newtpad.lnk` (FOLDERID_Programs; the `.iss`'s `{autoprograms}\Newtpad` for a per-user install, so an Inno shortcut is replaced, not duplicated) |
| Open with | `HKCU\Software\Classes\Applications\newtpad.exe` (`FriendlyAppName`, `shell\open\command` = `"<exe>" "%1"`, `DefaultIcon` = `"<exe>",0`, `SupportedTypes\<ext>` = "") and `HKCU\Software\Classes\<ext>\OpenWithList\newtpad.exe` for each line of `text_exts.txt` — byte-for-byte what `install.ps1:85-101` writes |
| PATH | `HKCU\Environment\Path`: the install dir appended once if absent (compared case-insensitively, trailing `\` ignored), the value's type kept (REG_EXPAND_SZ or REG_SZ) |
| Apps entry | `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\Newtpad`: `DisplayName` "Newtpad", `DisplayVersion`, `Publisher` "Wyatt Guethlein", `DisplayIcon`, `InstallLocation`, `UninstallString` = `"<exe>" --uninstall`, `QuietUninstallString` absent, `NoModify` 1, `NoRepair` 1, `EstimatedSize` (KB) |
| Inno's entry | `…\Uninstall\{CB1E9F26-70CC-4798-84BB-53631ED6BBDB}_is1` is **deleted** when present and its `InstallLocation` is our folder, so an `.iss` install is taken over, not listed twice |

After the writes: `SHChangeNotify(SHCNE_ASSOCCHANGED)` and a `WM_SETTINGCHANGE "Environment"`
broadcast (`SendMessageTimeoutW`, `SMTO_ABORTIFHUNG`, 2 s). Neither runs in a test.

### 7.2 One plan, both directions

`install_plan(paths) -> Install_Plan` lists every key and value. Install writes the plan; uninstall
deletes the same plan. The test asserts that install-then-uninstall leaves the fake root empty, so a
value added to one direction and not the other fails.

### 7.3 The offer

At start, primary, release build, not running from the install path, `install_declined` not set,
and the installed version (the Apps entry's `DisplayVersion`) is not newer than this one: an Info
notice "Install Newtpad on this PC? It adds Newtpad to the Start menu and to Open with."
[Install] [Don't ask again]. Ignoring it (it hides after 7 s) asks again next start; "Don't ask
again" sets `install_declined 1` in `update-state.txt`. The palette's "Install Newtpad on This PC"
and About's row still work afterwards.

This is a notice at first run, which spec §15 ("First run: … no notice") does not have: the owner's
decision 1 wins over the spec, and §15 is amended in this branch.

Install = `exe_replace(<install dir>\newtpad.exe, own bytes)` (creates the folder; a running
installed copy is renamed aside, not overwritten), then the plan, then the notifications. Success
notice: "Newtpad is installed. Start it from the Start menu from now on." This process keeps running
from where it was; nothing is relaunched, nothing moves under the user.

### 7.4 Uninstall (`newtpad.exe --uninstall`)

Handled at the top of `main`, before the test modes and before the instance claim:

1. If this exe is **not** the installed exe (case-insensitive path compare): a message box "This copy
   of Newtpad is not the installed one. Nothing was removed." Exit. (So `build\newtpad.exe
   --uninstall` can never remove the owner's install.)
2. If a Newtpad is running (the single-instance mutex exists): "Close Newtpad first, then remove it
   again." Exit. Nothing is closed for the user.
3. "Remove Newtpad from this PC?" [Yes / No]. No → exit.
4. "Also delete your settings, themes and the text of tabs you did not save?" [Yes / No], default
   **No**.
5. Delete the plan's keys and values, remove the install dir from `PATH`, delete the shortcut, then
   the files Newtpad put in the install folder (`newtpad.exe` — this running exe is first renamed to
   `%TEMP%\newtpad-uninstall-<pid>.exe`, the one file that cannot be deleted while it runs —
   `newtpad.exe.old-*`, `.new`, `.bad`, `LICENSE.txt`, `unins000.*` from Inno), then the folder if it
   is empty. Never a recursive delete of the install folder.
6. If step 4 said yes: delete `%APPDATA%\Newtpad` recursively (the one recursive delete, and only on
   an explicit Yes).
7. "Newtpad was removed." Exit.

Message boxes, not the in-app dialog: there is no window or renderer in this mode (the crash
reporter's exception, spec §11.5).

---

## 8. The signing tool and release.ps1

`tools/sign/main.odin` (package main, imports `src:base`), built by
`odin build tools\sign -collection:src=src -out:build\newtpad-sign.exe`:

| Command | Does |
|---|---|
| `keygen` | Refuses if the key file exists. 32 random bytes (`crypto.rand_bytes`) → key file (64 hex), public key → `src\program\release_pubkey.txt`; prints both paths. |
| `sign <exe> [<sig out>]` | Reads `version` from `src\program\version.odin`, today's UTC date, signs, writes `<exe>.sig`, then verifies what it wrote. |
| `verify <exe> <sig>` | Verifies against `release_pubkey.txt` (what the next build will compile in). |
| `check` | The key file's public key equals `release_pubkey.txt` (exit 1 if not). |

Key file: `$NEWTPAD_RELEASE_KEY` if set, else `%USERPROFILE%\.newtpad-release\release-ed25519.key`.
Outside the repo, outside `build\`. The tool never prints the private key.

`release.ps1`, after the build and before the tag: build `newtpad-sign.exe`; if the key file exists,
`check` (a mismatch stops the release: it would ship an exe that refuses its own successors),
`sign`, and attach `newtpad.exe.sig` beside `newtpad.exe`. If the key file is missing: print in
yellow **"NOT SIGNED: no release key at <path>. Installed copies will refuse this update."**, attach
nothing, and go on (the exe still releases for manual download).

---

## 9. Tests (no network anywhere; nothing outside temp and a test key)

| Test | Proves |
|---|---|
| `odin test src\base` — `release_sig_test.odin` | round trip with a fixed test seed; each of the seven refusals; every tamper of the file (a byte of the exe, the version, size, hash, signature, a CRLF, an extra line, a missing line, a trailing byte, upper-case hex); a signature from another key |
| `updatetest` (amended) | the "available" notice's actions are **Update** / Not now; the 24 h rule (`update_auto_due`) at its edges; the URL builder takes only integers; the start check never runs in a test build |
| `updateapplytest` (NEW, one argument) | the whole pipeline over a **fake hop** (`g_http_hop` → a temp folder; the real `http_fetch` policy runs, including a redirect github.com → asset host); a signed fake release replaces a fake installed exe in a temp folder and reads back; each refusal leaves the target byte-identical with no `.new` left; a rename failure rolls back; the swap of an exe that is **running** (a child started from the target, in a known mode) succeeds; the cleanup at start; the restart arm's command line; no real network (a counting hop, and `http_get` refused) |
| `installtest` (NEW, one argument) | install into a temp folder + a fake registry root `HKCU\Software\NewtpadTest\<pid>` + a temp Start menu folder: every key and value, the shortcut's target, `PATH` appended once (and not twice on a second install), the Inno entry taken over; uninstall: the fake root is empty, the files are gone, the data folder is kept (and deleted only when asked); **nothing outside changed** — the real `Applications\newtpad.exe` tree, each real `OpenWithList\newtpad.exe`, the real Apps entry, the real `PATH`, the real Start menu shortcut and the real installed exe are read before and after and compared |
| guard | in a test build, every registry and file operation of the installer refuses unless the test root is set; `installtest` asserts that refusal first |

Each new test is sabotaged once (the bug put back, the FAIL line recorded, restored).

---

## 10. Not verified here, and why

- A real install, upgrade and uninstall on the owner's machine (the tests use a fake root by rule).
- SmartScreen's reaction to an unsigned (Authenticode) exe that writes to HKCU — the Ed25519
  signature is ours, not Windows'; SmartScreen still warns on first run.
- A real download from GitHub (the first signed release is the test; `updatetest live` checks the
  API only).
- Windows Settings ▸ Apps showing and running the entry.

---

## 11. Questions for the owner (the work proceeds on the default shown)

1. Delete `installer/newtpad.iss`, `build-installer.ps1` and `release.ps1 -Installer` now that the
   exe installs itself? Default: keep them untouched in this branch.
2. `install.ps1` writes no Apps entry and no shortcut. Should it call the exe's install instead of
   its own registry code? Default: unchanged.
3. The PATH entry is added without asking (as `install.ps1` does). Default: yes, always.

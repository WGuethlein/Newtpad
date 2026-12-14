# Trusted servers: pictures and links on network paths (2026-12-13)

Branch `feat/trusted-servers`, v0.137.0. Owner decisions of 2026-12-13 (fixed): use the Windows
security zones (Local intranet and Trusted sites are allowed with no question); Ctrl+click on a
link to a server that is not allowed asks first, names the server, and can remember it; ONE safe
list for links and pictures; the list is shown in Settings with a remove control on each row.

**Changed the same day (owner decision, "Pictures: safe list only"):** the zones skip the question
for a LINK only. A PICTURE on a network server loads with no click only when the server is on the
safe list or the path is on a mapped network drive; the picture door never asks for a zone, so no
picture host reaches `MapUrlToZone`. The reason: on the owner's PC every dotless name is Local
intranet (§2), so a hostile DHCP DNS suffix or an LLMNR/NetBIOS answer could make a previewed note
send his sign-in hash with no click. A link needs a click, a picture does not.

## 1. What identifies a server, and when it is allowed

`plat.path_net_server(path)` is the one parser. It never touches the path.

| What | A picture (no click) | A link (Ctrl+click) |
|---|---|---|
| Server on the safe list | loads | opens |
| Mapped network drive (`N:\...`) | loads | opens if its server is allowed, else asks |
| Server in Local intranet / Trusted sites, not on the list | refused, placeholder; **no zone lookup** | opens |
| Any other server | refused, placeholder | asks |
| Device paths, refused shapes below | refused | refused |

- **UNC in every spelling**: `\\h\s\...`, `//h/s/...` (any mix of slashes), `\\?\UNC\h\s\...`.
  The host is the first component; a share (second component) is required.
- **WebDAV suffix**: `h@SSL`, `h@8080`, `h@SSL@8443` are the host `h`. The suffix must match
  `(@SSL)?(@digits{1,5})?` exactly; anything else after `@` is refused (fail closed). The port or
  SSL changes the transport, not the machine that gets the sign-in.
- **Normal form**: ASCII is lower-cased; a non-ASCII host goes through `IdnToAscii` (STD3 rules)
  and the punycode result is the identity, so a look-alike never equals the name it imitates.
  After that only `[a-z0-9.-_]` is allowed; a leading or trailing dot, `..`, an empty host, `?`,
  `*` and `%` are refused.
- **IP literals**: a host made only of digits, dots and `x` must parse as IPv4 (`base.ip4_parse`,
  the inet_aton rules the resolver uses) and becomes canonical `a.b.c.d`, so `10.0.0.5`,
  `0x0a.0.0.5` and `167772165` are one identity. A numeric host that does not parse is refused.
- **`server` and `server.corp.example` are different identities.** No suffix matching, no
  guessing. Each is looked up and listed apart.
- **Shares that are not folders** are refused: `pipe`, `mailslot`, `IPC$`. A `:` anywhere after
  the host (an alternate stream, a drive-looking share) is refused. A DOS device name in any
  component is refused (`path_has_dos_device`, as before).
- **A component made only of dots and spaces** (`.`, `..`, `...`) anywhere after the host, or
  after a mapped drive's root, is refused: Windows folds it away, and `\\a\s\..\..\b\s\x` is
  `\\b\s\x` (added after the review, HANDOFF §6ey).
- **A mapped drive** (`GetDriveTypeW` = `DRIVE_REMOTE`): its server is read with
  `QueryDosDeviceW("X:")`, an object-manager lookup in this machine's kernel, no I/O to the
  share. On this machine the owner's `S:` gives `\Device\LanmanRedirector\;S:00000000860c54ee\
  storinator\media` (8.3 us). The parser takes the component after `;X:<hex>`; any other shape
  is refused. Letter type and server are cached per letter for **10 s** (this replaces the
  process-lifetime drive-type cache of §6eu: a re-mapped letter is seen within 10 s).
- **Always refused**, allowed list or not: `\\.\anything`, `\\?\` followed by anything but
  `X:\` or `UNC\`, `\\?\GLOBALROOT`, `Volume{...}`, relative and drive-relative paths.

## 2. The zone lookup

`IInternetSecurityManager::MapUrlToZone` (urlmon, `CoInternetCreateSecurityManager`), with
`MUTZ_NOSAVEDFILECHECK` (no file is opened to look for a "saved from" mark), on a URL Newtpad
builds itself: **`\\<identity>\newtpad\zone`**. Nothing from the document is passed to it.

Measured on this machine (`scratchpad/zoneprobe*`, Windows 11 26300, ZoneMap: `UNCAsIntranet=1`,
`IntranetName=1`, `ProxyBypass=1`, `AutoDetect=0`, not on a domain):

| Form | Zone |
|---|---|
| `\\newtpad-test-nohost\share\x.png` (dotless) | 1 Local intranet |
| `\\newtpad-test-nohost.invalid\share\x.png` | 3 Internet |
| `\\?\UNC\newtpad-test-nohost\share\x.png` | `E_INVALIDARG` (hence: always ask with the built form) |
| `\\h@SSL\DavWWWRoot\x.png`, `\\h@SSL@8443\...` | 1 (same as `\\h\`) |
| `\\localhost\c$\x.png` | 0 Local machine |
| `\\127.0.0.1\c$\x.png`, `\\127.0.0.5\...` | 3 Internet |
| `Z:\x.png` (letter not mapped) | 3 |
| `C:\x.png` | 0 |

So the owner's `storinator` (dotless) is in Local intranet on this machine, so a LINK to it opens with
no question (its pictures need the list, or the `S:` mapping); `server.corp.example` is Internet unless it is in his zone lists. Without the intranet
detection (`UNCAsIntranet=0`, `IntranetName=0`) a dotless name is Internet and asks: not measured
here, because the zone settings are the owner's and are not to be changed.

**It can touch the network, so it never runs on the UI thread.** One form is not safe:
`file://newtpad-test-nohost/x` (a host and ONE component) took **18.4 s** and loaded `ws2_32`,
`dnsapi`, `mswsock`, `davclnt`, `ntlanman` into the probe: urlmon tried to reach the name.
`file://host/` took 2.3–4.7 s. The three-component form Newtpad builds did not: 600 fresh random
names never looked up before (200 dotless, 200 `.invalid`, 200 `@SSL`) gave median 35–40 us,
p99 ≤ 180 us, max 2.7 ms (the first call), and **no network DLL was loaded** in the process. A
name lookup of a fresh dotless name cannot finish in 180 us (it took 18 s above). Because the
API is undocumented on this point and one form provably reaches out, the design does not rely on
the measurement alone:

- the lookup runs on its own **zone worker** (one thread, COM MTA), never on the UI thread;
- until the answer lands the host counts as **not allowed** (fail closed); the answer is merged
  once per frame and bumps the trust generation, which refreshes pictures and links;
- a lookup that takes over 1 s is logged; a stuck worker only leaves hosts unanswered (refused).

**The zone cache**: host -> zone, at most **64** hosts, oldest evicted; an answer lives **10
minutes**; the whole cache is dropped on any `WM_SETTINGCHANGE` (the window's `contrast_changed`
flag, set by every such broadcast; `window.odin` is not changed). Tests replace the lookup with
`plat.g_zone_fake` (host -> zone) and count real lookups (must be 0).

## 3. The producer

`plat.path_auto_read(path) -> {Refused, Local, Network}` is the ONE producer;
`path_auto_readable(p)` is `!= .Refused`. `.Local` is exactly the old answer. `.Network` is a
path on a mapped network drive, or a UNC path whose server is **on the safe list**. It never asks
the zone (owner decision above) and never waits, so there is no Pending answer. Device
paths and every refused shape of §1 stay refused whatever the list says. Its callers:
`md_img_request` (Markdown and HTML pictures), `link_stat` (decoration, wikilinks), `html_embed`'s
notice. `path_net_server` is the second, smaller question "which server would this reach", used
by link decoration and the click. The zone is asked only by the click (`link_net_route` ->
`trust_server_state`: list first, then zone, waiting at most 250 ms for a first answer).

## 4. Pictures: the slow-share problem

- **A second image worker for `.Network` keys.** Local pictures keep their worker; a dead share
  can hold only the network one.
- **Per-server down cache**: a failed stat or read marks the server down for **60 s**; a network
  job in flight for more than **10 s** marks its server down too (watchdog, checked once per
  frame). While down, a request for that server is "could not be found" at once and its queued
  jobs end with no I/O. At most **32** servers, oldest evicted. The cancelled-I/O variant
  (`CancelSynchronousIo`) is not built: it can cancel the next job's read by race.
- When the trust generation moves (the list changed; a zone answer moves it too, with no effect
  on pictures), every network picture whose allowed-ness changed is dropped and asked again: a
  picture from a server that was removed disappears; one that was added loads.

## 5. Links and the question

Network links are **decorated by shape**: `link_resolve` answers yes for a path `path_net_server`
can name, with **no stat** (a stat would block the UI thread for the redirector timeout). So
"underlined" means "Ctrl+click will open it or ask", not "it exists". Wikilink existence is not
claimed for a network note (unchanged: no stat, so "not created yet").

Every route that hands a path from document text to the shell, and what it does now:

| Route | Before | Now |
|---|---|---|
| Ctrl+click in the editor (`links_layout` -> `link_follow`) | network link not decorated, so not clickable | decorated; allowed -> Explorer; else the question |
| Ctrl+click in the table grid (`table_links`, not gated) | `link_bare_reveal_target` -> Explorer, no question | allowed -> Explorer; else the question |
| Ctrl+click in the Markdown preview (`md_preview_link_at`, gated) | not clickable | as the editor |
| Ctrl+click in the HTML Read view (same producer; a relative link in a page on a share) | not clickable | as the editor |
| Open Link (keyboard, caret's line, not gated) | Explorer, no question | allowed -> Explorer; else the question |
| Context menu Open Link (editor, filter, preview) | Explorer when the menu offered it | as Ctrl+click |
| `link_bare_reveal_target` (unmapped letter, CD) | Explorer | unchanged for those; device paths now refused ("Could not open") |
| Tab ▸ Show in File Explorer | the tab's own path (opened by the user) | unchanged |
| URL links (`shell_open_url`) | http/https/mailto only | unchanged; `file:` is not openable |

All of them meet in `link_follow`; the decision is `link_net_route` there.

**The question** (kind `Open_Network`, oracle `confirm_network`):

- Title: **Open a link to {server}?** (the server is the name elided first)
- Body: *To open the link, Windows sends your sign-in to {server}. If you select Always open, pictures from it also show with no question. Open it only if you trust this computer.*
  (Changed after the review, HANDOFF §6ey: it says what Always does to pictures, in three lines.)
- Buttons: **Open** · **Always open from {server}** · **Cancel**. Default and Esc: **Cancel**.
  Open and Always answer only to Alt+O / Alt+A (they send the sign-in), or Tab/arrows then
  Enter/Space, or a click; the 250 ms + key-up guard applies as to every question.
- **Open** reveals the target in Explorer once (as a non-local link always did) and remembers
  nothing. **Always** adds the server to the safe list, saves settings, then does the same.
  When the list is full (16) it opens once and says so in a notice.
- **The payload is POD**: the tab by gen, its revision/epoch/length at the ask, and a sequence
  number. The link's text is copied into `app.net_link` (one slot, like the context menu's
  `link_buf`), never into the queue. On the answer the tab is found by gen; if it went, nothing
  happens; if its text changed, nothing opens and a note says to click again (a link is not
  re-asked: it may no longer be there). The server shown is re-derived from the slot.

## 6. Storage and Settings

- `settings.txt`: `trusted_servers a,b,c`. On load each entry goes through the §1 normaliser;
  invalid and duplicate entries are dropped, at most **16** kept. Hand edits are safe.
- Settings ▸ **Advanced** ▸ *Trusted computers*: a heading row with the explanation; when empty it
  says how a computer gets there. Then one row per server (its name) with a **Remove** button.
  No add field: a server is added only from the question (adding needs the warning the question
  gives). Existing `Button` parts, so keyboard, the shared focus ring, high contrast and
  `ui.settings_sheet_layout` geometry come with them. Sixteen `Trusted_Remove_k` controls; the
  section's rows stay under `SHEET_ROWS_MAX`.

## 7. HTML reader

Spec 2026-12-12 §4.2 refused `file://host/...` and UNC image sources in the converter. Now a UNC
source and `file://host/share/x` become `.Image_Local` with the UNC path, and the program's door
decides: not allowed -> "Not loaded: this image is on another computer." (as before), allowed ->
the network worker. `\\?\`, `\\.\` stay refused in the converter. `//host/...` stays REMOTE
(https, consent). Links (`file://host`, UNC hrefs) stay plain text in v1; a relative link in a
page on a share reaches the question through `link_follow`.

## 8. Threats accepted

- **Name poisoning on the LAN** for a dotless name in the intranet zone (LLMNR/NetBIOS answer from
  another machine): accepted for a LINK, which needs a Ctrl+click. Not accepted for pictures,
  which need no click: hence the safe-list-only picture rule.
- **A junction or symlink on a local drive that points at a share** still reaches SMB: the
  producer judges the text, not where it leads (as `path_is_local` always has).
- **A letter re-mapped within 10 s** of the last look is judged by the old answer.
- **Allowed is per machine name, not per share**: trusting `nas` trusts every share on it.
- The zone answer is the machine's: a domain policy that puts `*` in intranet allows every
  server's links (not its pictures).

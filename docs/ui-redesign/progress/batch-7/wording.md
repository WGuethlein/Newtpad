# Hearth batch 7: every question, old and new

**Approved by the owner, 2026-12-13** (wording review W01 in `docs/ui-redesign/decisions/answers-2026-12-13.md`). No row was changed.

Every Win32 message box that asked a question at v0.123.0, and the in-app question that
replaced it (UI spec §11.5). "Default" is the button Enter answers. "Esc" is what Esc and
the caption's close answer. The source of the new words is `question_view` in
`src/program/question.odin`; HANDOFF §6el has the effects and the old-vs-new proof.

| # | Where | Old text | Old buttons (default; Esc) | New title / body | New buttons | Default | Esc |
|---|---|---|---|---|---|---|---|
| 1 | Close a file tab with unsaved changes | "Save changes to {name}?" | Yes / No / Cancel (Yes; Cancel) | **Save changes to {name}?** / If you close it without saving, your changes are lost. | Save · Close without saving · Cancel | Save | Cancel |
| 1u | Close an untitled tab with text | "Save changes to untitled?" | Yes / No / Cancel (Yes; Cancel) | **Save this text?** / This tab has text that is not saved in a file. If you close it without saving, the text is gone. | Save… · Close without saving · Cancel | Save… | Cancel |
| 2 | Reload from Disk with unsaved changes | "Save changes to {name}?" (only No reloaded; Yes did nothing) | Yes / No / Cancel (Yes; Cancel) | **Reload {name} from disk?** / Newtpad reads the file again. The changes you have not saved in this tab are lost. | Reload · Cancel | **Cancel** (Reload loses data) | Cancel |
| 3 | Reopen with an encoding, unsaved changes | "Reopen {name} as {enc}? It will be re-read from disk and your unsaved changes will be lost." | Yes / No (No; No) | **Reopen {name} as {enc}?** / Newtpad reads the file again from disk. The changes you have not saved in this tab are lost. | Reopen · Cancel | Cancel | Cancel |
| 4 | Save Windows-1252 text that has no Windows-1252 form | "{name} is {enc}, which cannot represent {n} character(s) in it. Save as UTF-8 instead to keep them?" + a Yes/No/Cancel legend | Yes (UTF-8) / No (anyway) / Cancel (Yes; Cancel) | **Some text cannot be saved as {enc}** / {n} characters in {name} have no {enc} form and will be saved as "?". | Save as UTF-8 · Save as {enc} · Cancel | Save as UTF-8 | Cancel |
| 5 | Save over a file that changed before Newtpad kept a copy | "The file this document was opened from changed on disk before Newtpad could secure a private copy of it, so parts of this document may be missing. Save over the changed file anyway? … Choose No to save to a different file instead." | Yes / No (Yes; none: Esc and × did nothing) | **{name} changed on disk** / Newtpad could not keep a copy of the file before it changed, so parts of this tab may be missing. Save to a new file, or save over the changed one? | Save as… · Save over it · Cancel | **Save as…** (was: save over) | Cancel (new) |
| 6 | Replace all with Find in All Tabs | "Replace {N} matches in {K} tabs?" | Yes / No (Yes; none) | **Replace {N} matches in {K} tabs?** / Each tab gets one undo step for its changes. | Replace all · Cancel | Replace all (undoable) | Cancel |

Each button's underlined letter answers it. A choice that loses nothing answers to the bare
letter: **S**ave, **C**ancel; Save as **U**TF-8; S**a**ve as…; **R**eplace all. A choice
that loses data answers only to **Alt**+letter, and its letter is never W or S (Ctrl+W and
Ctrl+S summon these questions): Cl**o**se without saving (Alt+O); **R**eload / **R**eopen
(Alt+R); Save as Win**d**ows-1252 (Alt+D); Save **o**ver it (Alt+O). Tab or an arrow to the
button and Enter or Space, or a click, also answer it.

The guard (review round, HANDOFF §6el): a question takes no key and no character — Esc
excepted, which only cancels — until 250 ms have passed since it appeared AND every key that
was down when it appeared has come up. It never takes an auto-repeat. A click is taken after
the 250 ms alone. So the W of Ctrl+W, its auto-repeat, a second Ctrl+W, and an Enter typed as
the question appears are never answers.

## Errors (no question: now Error notices, spec §11.6)

| Where | Old (message box, OK) | New notice | Actions |
|---|---|---|---|
| A save failed | "Could not write all data to {path}. The disk may be full." etc. (`write_error_text`) | Could not save {name}. {reason} | Save as… · Try again |
| Replace all stopped before the end of the file | "Replaced N occurrence(s). The search had not finished scanning the file, or there were more matches than Newtpad tracks at once, so there may be more. Run Replace All again to continue." | Replaced N occurrences. There may be more: the search had not finished, or found more matches than it tracks at once. | Replace all again |
| Reload could not read the file | "Could not re-read the file from disk." | Could not reload {name}. The file could not be read. | — |
| Reopen could not read the file | (status note) | Could not reopen {name}. The file could not be read. | — |
| A link could not be opened | "Could not open:\n\n{target}" | Could not open {target}. | — |
| A newer release found (was question 7, a Yes/No box; batch 7 first made it an in-app question, the review round made it a notice: it only informs, spec §11.5) | "Newtpad {tag} is available. You are running {ver}. Open the releases page in your browser?" | Newtpad {tag} is available. You are running {ver}. (Info: hides after 7 s, the pointer pauses it) | Open releases page · Not now |
| A link could not be resolved | "Could not resolve:\n\n{target}" | Could not find {target}. | — |
| The releases page could not open | "[COULD NOT OPEN THE RELEASES PAGE]" | Could not open the releases page. | — |

Left as message boxes: the crash reporter (`crash.odin`) and the GPU-lost exit
(`main.odin`), because the renderer that would draw the dialog is the thing that failed;
the open and save pickers (the OS's own).

# The UI specification

**This is the corpus for every UI change.** Read the relevant section before designing one.

- [`newtpad-ui-spec-v1.md`](newtpad-ui-spec-v1.md) — the spec. Use this one; it is what agents
  can read and grep. Since 2026-12-11 it describes **direction D, "Hearth"**. The file name and the
  section numbers stay as they were, so old citations ("ui-spec §9.3") still land on the section
  that now answers them.
- [`newtpad-ui-spec-v1.html`](newtpad-ui-spec-v1.html) — a visual companion: the colour tokens
  for light and dark, the type scale, radii, the icon set and the open-question pictures. It is
  self-contained; open it in a browser.
- [`../superpowers/specs/2026-12-11-ui-hearth-plan.md`](../superpowers/specs/2026-12-11-ui-hearth-plan.md)
  — the build plan: batches, tests, picture gates, risks.
- [`../ui-redesign/direction-d/`](../ui-redesign/direction-d/) — the D prototype (HTML) and its
  pictures. Where the prototype and the spec disagree, the spec wins; it says why each time.

## How to read a section

Each section starts with a three-line note, "Changed from the 2026-07 spec": what it kept, what it
changed, what it dropped, and why. The 2026-07 text is in git history (`git show
91d5c79:docs/ui-spec/newtpad-ui-spec-v1.md`).

§0 lists the locks and the four open questions. Each question has a picture in
`docs/ui-redesign/direction-d/shots/` (`s1-…` to `s4-…`) and a default that the work uses until
Wyatt answers.

## What it is, and what it is not

It is **a target state**. Unlike the 2026-07 text it was written against the code at v0.117.0,
so it names the procedures that draw each thing today and the layout producer that will own it.
Where the spec and the code disagree about *what should exist*, the spec wins unless Wyatt says
otherwise. Where they disagree about *what does exist*, the code wins.

## Why it lives here (2026-07-29)

It sat in a chat upload folder until then, so batches 12 to 16 cited it secondhand and details got
lost (§9.3's serif, §16's icon). Wyatt, 2026-07-29: *"you should be using it as the corpus for ui
changes already."* Do not quote a section you have not opened.

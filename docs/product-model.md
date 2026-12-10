# Newtpad product model: free, paid, licence, price

Status: proposal for Wyatt, 2026-12-10. Nothing here is decided. Section 8 has the questions.
Prices change. Each number has a source in "Sources" at the end (all fetched 2026-12-10).

## 1. The question and the constraints

**The question.** How does Newtpad earn money? What is free, what is paid, how much, and how does
the licence work?

**Already decided** (HANDOFF §6aa, fork 2): a free public beta comes first, then the paid V1.
Commerce (trial, offline key, storefront) is batch 12, after the beta. The price is published early
and held, as File Pilot did.

**The constraints.**

- **One developer.** Support, refunds, tax and key issue must cost minutes a week, not days.
- **A 2 MB handmade exe.** A feature that needs a browser engine or a JavaScript runtime is a large
  cost, not "one more feature".
- **"Fight options."** Two editions are two products to test.
- **No telemetry, no account, offline-first.** This is the most unanimous demand of the audience
  (`research/demand-side-feature-research.md` §A). So: no phone-home check, no sign-in, no activation.
- **Paid must not make free worse.** No feature moves from free to paid. The large-file and log tools
  (block read, tail, field wrap, filter context) are built and free today. They are the Notepad
  promise. They stay free in every model.
- **Never lose data.** A licence problem never blocks a save, closes a tab or hides a file.

## 2. The field

| Product | Price (USD) | Model | Free use | Withheld | Enforcement | Feel |
|---|---|---|---|---|---|---|
| **File Pilot** | Not shown on the page ("--"). Third-party: ~$50 Essential, ~$250 Pro (unconfirmed) | Perpetual. Essential: 1 year of updates. Pro: all updates, insider builds, support | Free during beta | **Nothing.** Every tier: "All program features" | Author: no DRM, offline, no checks; trial + nag planned | Premium, priced high on purpose |
| **Sublime Text** | $99; business $65/seat/year | Perpetual, 3 years of updates, per user, all machines | Unlimited evaluation | Nothing | "UNREGISTERED" title + occasional dialog on save (user reports) | The "nag, not block" reference |
| **Notepad++** | $0 | Donations | All | Nothing | None | Free default |
| **EmEditor** | $60 first year, $45 renewal, or $6/month. Lifetime ended Aug 2024 | Subscription | "Free" edition, personal use only, same exe | Pro features; all work use | Licence selects the edition | Subscription treadmill |
| **UltraEdit** | $99.95–119.95/year | Subscription | 7-day trial | All, after 7 days | 5 activations | Enterprise |
| **Typora** | $14.99 | One-time, 3 devices | 15-day trial | All, after the trial | Device activation; major versions may cost extra | Cheap, clean |
| **Obsidian** | App $0; Commercial $50/user/year; Sync $4–5/mo; Publish $8–10/mo; Catalyst $25 | Free app, paid services | All, no sign-up | Hosted services only | Commercial licence "not *required*" | Generous; money from services |
| **Everything** | $0 | Freeware, donations | All | Nothing | None | Free utility |
| **Total Commander** | EUR 42 + VAT | Shareware, free updates "until further notice" | 30-day demo | Nothing (buy or delete) | Start-up nag (well known; not on the order page) | Loved, slightly annoying |
| **4coder** | Was $12–24; now pay-what-you-want, BSD-2 | One-time, now free | All | Nothing | None | Handmade editor that did not stay paid |
| **Marked 2** | $13.99 | One-time; was sold via Paddle | 7-day trial | All, after the trial | Store / Paddle | Impulse-price single tool |

**Three facts that change the brief.**

1. **File Pilot has no free tier.** Every licence has "All program features". The author said V1 is
   "fully paid, free trial, perpetual licenses, no subscriptions, no feature-gating"
   (`research/filepilot-wookash-interview-notes.md`). The beta is free; the product is not. Its tiers
   sell updates and closeness to the author, not features.
2. **Sublime has no free tier either.** It has an unlimited evaluation with a reminder. The store
   says a licence "must be purchased for continued use". The honour system does the rest.
3. **Feature-split editions appear where the buyer is a business** (EmEditor, UltraEdit). The tools
   this audience loves (Sublime, File Pilot, Total Commander, Everything, Obsidian) do not split the
   program.

**Recent changes.** EV certificates lost instant SmartScreen trust in 2024. Store registration became
free for individuals (Sep 2025) and companies (May 2026). Lemon Squeezy closed sign-ups on 16 Nov
2026 and stops payments on 31 Mar 2027.

## 3. Three candidate models

### A. Free core + one-time "Pro" licence for a feature set

The free exe is the full Notepad. A key unlocks extra features (for example math and Mermaid).

- **For:** "Free" answers the biggest objection where Notepad++ and Windows Notepad cost $0. Free
  users spread the word.
- **Against:** It needs features worth paying for that Notepad use does not need. Section 4 shows
  that list is short and expensive. Each Pro feature is two code paths (locked, unlocked). It adds an
  edition to the core design. And it is *not* what File Pilot or Sublime do.
- **Revenue:** Only users who want the Pro features pay.

### B. Free for personal use + paid commercial licence (Obsidian style)

Everything is free. Work users are asked to buy. Nothing in the exe checks.

- **For:** No enforcement code. No friction. Fits "no account".
- **Against:** Obsidian's money comes from Sync and Publish, which are services. Newtpad has no
  service, and we do not want one. Work use of a Notepad is invisible and easy to ignore. In practice
  this is donation-ware with a polite letter.
- **Revenue:** Probably donation-level. I have no figure for this; it is a judgment.

### C. One-time purchase with a 14-day full trial (Typora / File Pilot V1 style)

One product. Every feature in every copy. 14 days free, then pay once.

- **For:** It is the File Pilot model, and HANDOFF §6aa already points at it. One edition. The price
  says "real tool". Every user who stays is asked.
- **Against:** Day 15 is the hard part. A hard block (Typora, UltraEdit) fights "never lose data" and
  makes enemies. A strict trial clock invites tamper code we do not want to write.

### The recommendation: C, with Sublime's enforcement

**One paid product, all features, a reminder instead of a lock.**

- Days 1–14: no reminder. The user sees the real product.
- From day 15: the title says "Unregistered". At most once a day, *after* a save completes, a small
  dialog gives the price and how to buy. One button closes it.
- Nothing is ever disabled. The trial start date is in the settings file. A user who deletes it gets a
  new trial. That is acceptable: that user was not going to pay.

This keeps the Notepad promise (everything works for everyone) and still asks every user to pay. It
adds one small feature and no editions. It is what Sublime has done for years and what the File Pilot
author plans.

### A note on subscriptions

A subscription needs either a server that knows who paid this month (an account and a phone-home) or
an exe that stops on a date (punishes offline users). Both break the offline, no-account rule. The
demand research also found this audience is tired of the subscription treadmill. This paper rejects it.

## 4. What could be premium

For each candidate: (1) Does Notepad use stay complete without it? (2) Is it a real cost to build and
maintain? (3) Would a user pay for it alone?

| Candidate | (1) Notepad complete without it? | (2) Real cost? | (3) Pay alone? | Verdict |
|---|---|---|---|---|
| **Large-file and log tools** (block read, tail, field wrap, filter context) | **No.** This is the Notepad promise | Built | Yes, but it is *why* people choose Newtpad | **Always free** |
| **Math and Mermaid rendering** | Yes | **High.** KaTeX and Mermaid are JavaScript. Native math layout is months of work. A WebView2 host avoids exe size (the runtime ships with Windows 11) but adds a COM host, a process and start-up cost | A few Obsidian / Typora users | Not a gate. If built, share one WebView2 host with the HTML view |
| **HTML reader view** | Yes | Medium with WebView2; very high handmade | Few: every browser does it | Same host as math. In the product, not gated |
| **Obsidian-parity preview, whole** | Yes | Built (v0.109.0) | No. Typora and Obsidian price a preview at $0–15 | Free |
| **User colour rules** | Yes | Built | No | Free |
| **Themes** | Yes | Built | Rarely. Personalisation at the edges is a principle | Free |
| **Live driver / MCP** | Yes | Built, but **test builds only** (`when NEWTPAD_TESTS`). Shipping it needs a security review: it types into a real editor | A few automation users | Not now. If shipped, free |
| **Second product: live HTML/CSS editor** | Yes. Newtpad does not change | **Very high.** A new app: WebView2 beside the editor, caret-to-element link, CSS/JS support | Possibly. Phoenix Code, VS Code Live Preview and Pinegrow set the frame; I did not research their prices | The only clean premium, but a new product, not a tier |

**The result.** Nothing cheap to gate is worth paying for. Nothing worth paying for is cheap to build.
Model A has no good Pro list today. That is the strongest reason for model C.

**The second product** is the right shape for "more money later": a separate exe and purchase that
never makes Newtpad worse. But it does not fund Newtpad now, it competes with a free tool (VS Code
Live Preview), and it needs WebView2, which Newtpad has avoided. Recommendation: record it as V2-era
product research. Plan it only after V1 has sold for some months and the numbers say whether this
audience pays at all.

**What the recommendation costs to build** (batch 12; my estimate, not measured):

- Ed25519 verify: small. `core:crypto/ed25519` is in the Odin toolchain. No new dependency.
- The reminder, "Enter Licence…" (palette and Help menu), "Licensed to …" in About: small to medium.
- Key issue: a small serverless webhook that signs and e-mails a key; the private key lives only
  there. At beta volume, Wyatt can sign keys by hand with a local tool instead.
- Tests: a headless mode for a good key, a bad key, a key outside its update window, and a save that
  completes with the reminder due.

## 5. Pricing

**Recommendation: $29 one-time. $24 for early buyers (about 20% off, as File Pilot did).**

- **Ceiling.** Sublime is $99 and is a full code editor. UltraEdit and EmEditor are $60–120 *per
  year*. A Notepad must be well under Sublime.
- **Floor.** Typora ($14.99) and Marked ($13.99) are single-purpose tools. Newtpad does more: multi-GB
  files, tables, filter, Markdown. File Pilot's author priced high "to reflect the engineering effort"
  and says it worked.
- **The "I'd pay for a Notepad" test.** The buyer already has a free Notepad. The price must feel like
  a good lunch, not a tool budget. $29 passes. $49 is a decision. $19 says "small".
- **Fee.** Paddle takes 5% + $0.50 = $1.95 of $29.
- **No team price at launch.** Per-user licences cover work use, as Sublime and File Pilot do.

**Regional pricing: not at launch.** One USD price; the merchant adds local tax. Merchants of record
generally let you localise prices later; I did not verify Paddle's exact feature. Revisit with sales
data.

**Upgrades: Sublime's window, not lifetime.**

- A licence covers one user, every machine, forever, for **every build released within 3 years of
  purchase**.
- After 3 years the user keeps every build they had. A newer build shows "Unregistered" (the same
  reminder, never a block). Renewal costs less than new (suggest $15).
- Not lifetime: one solo developer, one $29 price and no repeat income is a slow decline. File Pilot
  charges about five times more for lifetime updates.
- Not paid major versions: they reward a fake "2.0". A time window is honest and easy to check
  offline: the key holds the purchase date, the exe holds its build date.

## 6. Licence mechanics

**Key format.** A small payload plus an Ed25519 signature, as text.

- Payload: format version, licence id, the buyer's name as typed, purchase date (about 40 bytes). No
  e-mail, no machine id.
- Signature: 64 bytes. The public key is compiled into the exe. The private key is never in the repo.
- Text: base32 in groups, about 170 characters. Paste it into "Enter Licence…" or drop a
  `.newtpad-licence` file on the window.
- About shows "Licensed to <name>". That is the only anti-sharing measure. Sublime and File Pilot use
  the same social pressure.

**Verification: offline, always.** Check the signature; compare the purchase date with the exe's
build date. No network, no activation, no machine count (Keygen's "signed key" pattern, without
Keygen). **Machines: unlimited, one user.**

**Revocation.** Only for refunds and leaked keys: a short list of licence ids inside the next build.

**When anything fails** (bad, revoked or damaged key, odd clock): the copy is "Unregistered", which
means the title text and the reminder. Saving, opening, sessions and every feature work the same. A
licence error is never a start-up modal and never stops a save.

**Piracy.** A keygen or patched exe will appear within weeks, as for every offline-checked tool. Do
not spend code on it. People who crack a $29 Notepad were not going to pay. The File Pilot author said
the same.

**Refunds: 30 days, no questions.** Sublime gives 30, File Pilot 14, EmEditor 90. After an unlimited
trial, refunds will be rare, and a generous window reads as confidence. The merchant processes them.

**Legal minimum.**

- **EULA** (one page): per user, any machines, commercial use allowed, no transfer, the 3-year window,
  the refund window, "as is".
- **Privacy statement**: "Newtpad sends nothing. No telemetry, no account. It contacts GitHub only when
  you choose Check for Updates. Crash reports stay on your disk until you send one." Plus the
  merchant's policy for the purchase.
- **Third-party notices** for what the exe ships (check the Odin runtime's licence).
- I am not a lawyer. One hour of a lawyer's review of the EULA is worth it.

**Merchant of record (MoR).** An MoR sells in its own name and collects and pays VAT and sales tax in
every country. For a solo developer that is the point: without one, EU VAT on a $29 sale is Wyatt's
problem.

| Option | Fee | On $29 | Keys | Status | Fit |
|---|---|---|---|---|---|
| **Paddle** | 5% + $0.50 | $1.95 | Not in Paddle Billing; issue from a webhook | Stable; File Pilot uses it | **Recommended** |
| **Stripe Managed Payments** | 3.5% + processing (2.9% + $0.30) | ~$2.16 | Build your own | Newer; checkout reads "Sold through Link" | Second choice |
| **Lemon Squeezy** | 5% + $0.50 | $1.95 | Yes | **Closes 31 Mar 2027** | Excluded |
| **Gumroad** | 10% + $0.50 | $3.40 | — | MoR since 2025 | Too expensive |
| **Stripe alone** | 2.9% + $0.30 | — | — | **Not an MoR** | Excluded |
| **Microsoft Store** | 0% with own commerce (non-game apps); 15% with Microsoft's | $0 / $4.35 | Own | Free registration | A second channel (section 7) |

## 7. Ship-readiness a paid product needs

**Code signing.** An unsigned paid download means a SmartScreen warning and, today, one Defender ML
false positive (HANDOFF top section). From Microsoft's own table:

- **Azure Artifact Signing** (was Trusted Signing): ~$9.99/month, no hardware token. Individuals:
  **USA and Canada only.**
- **OV certificate**: $150–300/year, worldwide. Key on a hardware token or cloud HSM.
- **EV certificate**: $400+/year. Since 2024 it gives **no** extra SmartScreen trust. Do not buy it for
  that.
- With any of these, SmartScreen still warns until reputation builds (weeks). Sign every release with
  the same identity so it carries forward.
- **The Store route.** Microsoft re-signs an MSIX in the Store for free, with no SmartScreen warning.
  Registration is free, and a non-game app can sell its own keys and keep 100%. I did not check how
  MSIX fits a portable single exe. It is worth one investigation before buying a certificate.
- Wyatt handles the certificate and its password. Code never touches them.

**Updater.** It exists: manual "Check for Updates" against GitHub Releases, no background traffic
(HANDOFF §6af). Enough for V1. It must learn one fact: whether a newer build is inside the licence's
3-year window, and say so before the user installs it.

**Crash reports.** HANDOFF §6eb (v0.113.0): the `.txt` has the image base, PE timestamp, fault RVA,
`newtpad+0x…` per frame and the newest 160 log lines. **A release PDB is owed**, and the choice is
Wyatt's:

- `-debug -o:speed`: +5 KB exe, 8.5 MB PDB with full symbols, but it sets `ODIN_DEBUG`, so release
  logs at Debug level. Needs a fix first.
- Linker-only `/DEBUG`: +512 bytes, publics only; Odin procedures resolve to wrong names. Not useful.

A paid product must read every crash a customer sends. So: the first option, a separate release log
level, and `release.ps1` archives the PDB per tag (never shipped).

**Order of work.**

1. Wyatt answers section 8.
2. Signing identity (or first, the Store MSIX check). Identity checks take days, so start early.
3. The release PDB, archived per tag.
4. EULA, privacy statement, third-party notices.
5. Public beta, price published and held.
6. Batch 12: key verify, reminder, "Enter Licence…", revocation list, headless tests.
7. MoR account, product, key-signing webhook.
8. V1.

## 8. Open questions for Wyatt

1. **Model.** Model C with Sublime's enforcement (one product, all features, 14 quiet days, then a
   reminder that never blocks)? Or a free tier with Pro features (model A)?
2. **Price.** $29 one-time, $24 early? Or another number?
3. **Updates.** A 3-year window with cheaper renewal? Lifetime (simpler, less income)? Or two tiers
   like File Pilot's Essential and Pro?
4. **Math and Mermaid.** Not a paid gate, and if built, one WebView2 host shared with the HTML view?
5. **The live HTML/CSS editor.** A possible second product, researched after V1 sells? Or the main
   plan, with Newtpad as the free funnel?
6. **Signing.** Are you in the USA or Canada? As an individual or a company? (Artifact Signing for
   individuals is USA/Canada only.)
7. **Store.** Should I investigate the MSIX route before you buy a certificate?
8. **Merchant.** Paddle or Stripe Managed Payments?
9. **Key issue at beta volume.** A hosted webhook, or hand-signed keys until sales justify it?
10. **Name on the key.** Is "Licensed to <name>" acceptable?
11. **Release PDB.** `-debug -o:speed` with a separate release log level?
12. **Live driver / MCP.** Test-only, or a free shipped feature later?

## Sources

- File Pilot pricing: https://filepilot.tech/pricing — terms (14-day refund, Paddle): https://filepilot.tech/terms
- File Pilot third-party price claim (~$50 / ~$250, unconfirmed): https://gappsy.com/tools/file-pilot/
- File Pilot author on the model: `research/filepilot-wookash-interview-notes.md`, `research/filepilot-engine-talk-notes.md`
- Sublime Text store: https://www.sublimehq.com/store/text — sales FAQ (30-day refund, per user): https://www.sublimetext.com/sales_faq — reminder reports: https://forum.sublimetext.com/t/license-reminder/4098
- Notepad++ donations: https://notepad-plus-plus.org/donate/
- EmEditor: https://www.emeditor.com/buy/ — end of lifetime licences: https://emeditor.com/?p=29317
- UltraEdit: https://www.ultraedit.com/pricing/
- Typora: https://typora.io/ — licence: https://support.typora.io/License-Agreement/
- Obsidian: https://obsidian.md/pricing
- Everything: https://www.voidtools.com/faq/ , https://www.voidtools.com/donate/
- Total Commander: https://www.ghisler.com/order.htm
- 4coder: https://mr-4th.itch.io/4coder
- Marked 2: https://marked2app.com/ , https://apps.apple.com/us/app/marked-2-markdown-preview/id890031187 , https://brettterpstra.com/2013/09/26/marked-2-launched/
- Paddle: https://www.paddle.com/pricing — no keys in Paddle Billing: https://developer.paddle.com/migrate/paddle-classic/features
- Lemon Squeezy: https://www.lemonsqueezy.com/pricing , https://techstartups.com/2026/11/16/stripe-shuts-down-lemon-squeezy-just-two-years-after-acquisition-giving-businesses-until-march-2027-to-migrate
- Gumroad: https://gumroad.com/pricing
- Stripe: https://stripe.com/pricing , https://docs.stripe.com/payments/managed-payments , https://stripe.com/en-ch/managed-payments
- Microsoft Store registration: https://blogs.windows.com/windowsdeveloper/2025/09/10/free-developer-registration-for-individual-developers-on-microsoft-store/ , https://blogs.windows.com/windowsdeveloper/2026/05/07/publish-to-microsoft-store-as-a-company-now-with-free-registration-and-faster-onboarding/
- Store MSI/EXE requirements: https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msi/app-package-requirements
- Code signing options: https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options
- Offline licence pattern: https://keygen.sh/docs/choosing-a-licensing-model/offline-licenses/
- Ed25519 in Odin: `core:crypto/ed25519` (present in the local Odin `dist/core/crypto`)

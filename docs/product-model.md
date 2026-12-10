# Newtpad product model: free, paid, licence, price

Status: proposal for Wyatt, 2026-12-10. Nothing here is decided. Section 8 has the questions.
Research date: 2026-12-10. Prices change. Each number has a source in the "Sources" list at the end.

## 1. The question and the constraints

**The question.** How does Newtpad earn money? What is free, what is paid, how much, and how does
the licence work?

**What is already decided** (HANDOFF §6aa, fork 2): a free public beta comes first. The paid V1 comes
after it. Commerce (trial, offline key, storefront) is batch 12, after the beta. The plan also says
"publish the price early and hold it", which is what File Pilot did.

**The constraints.** Each one removes options.

- **One developer.** Every model must be cheap to run. Support, refunds, tax and key issue must not
  take a day each week.
- **A 2 MB handmade exe.** A feature that needs a browser engine or a JavaScript runtime is a large
  cost. It is not "one more feature".
- **Speed and simplicity.** "Fight options." Two editions are two products to test.
- **No telemetry, no account, offline-first.** The demand research found this is the most unanimous
  demand of the audience (`research/demand-side-feature-research.md` §A). So: no phone-home licence
  check, no sign-in, no activation server.
- **A paid tier must not make the free experience worse.** No feature may move from free to paid.
  Large-file and log tooling (block read, tail, field wrap, filter context) is built and free today.
  It is the Notepad promise. It stays free in every model below.
- **Never lose data.** A licence problem must never block a save, close a tab, or hide a file.

## 2. The field

| Product | Price (USD unless noted) | Model | Free use | What is withheld | Enforcement | How it feels |
|---|---|---|---|---|---|---|
| **File Pilot** | Not on the page (fields show "--"). Third-party: about $50 Essential, $250 Pro (unconfirmed) | Perpetual. Essential: 1 year of updates. Pro: all future updates, insider builds, Discord, priority support | Free during beta | **Nothing.** Every tier has "All program features". Tiers differ in updates and support only | Author: "no DRM, fully offline, no licence checks"; trial plus a nag is planned | Premium, honest, priced high on purpose |
| **Sublime Text** | $99 personal; business $65/seat/year | Perpetual, 3 years of updates, per user, all machines | Unlimited evaluation | Nothing | "UNREGISTERED" in the title bar and an occasional purchase dialog on save (user reports) | The reference "nag, not block" model |
| **Notepad++** | $0 | Donations | Everything | Nothing | None | Free default |
| **EmEditor** | $60 first year, $45/year renewal, $6/month. Lifetime sales ended 28 Aug 2024 | Subscription | "EmEditor Free": personal use only, limited features, same exe | Professional features; all work use | Licence and settings select the edition | Professional tool, subscription treadmill |
| **UltraEdit** | $99.95/year (Core), $119.95/year (Enterprise) | Subscription; perpetual on a separate page | 7-day trial | Everything after 7 days | 5 activations per licence | Enterprise |
| **Typora** | $14.99 | One-time, up to 3 devices, 15-day trial | 15 days | Everything after the trial | Device activation; major versions may cost extra | Cheap, clean |
| **Obsidian** | App $0; Commercial $50/user/year; Sync $4–5/month; Publish $8–10/month; Catalyst $25 once | Free app, paid services, optional commercial licence | Everything, no sign-up | Only hosted services | Commercial licence is honour system: "not *required*" | Generous; money comes from services |
| **Everything (voidtools)** | $0 | Freeware, donations | Everything | Nothing | None | Free utility |
| **Total Commander** | EUR 42 + VAT | Shareware, updates free "until further notice" | 30-day demo | Nothing (must buy or delete after 30 days) | Startup nag screen (well known; not on the order page) | Old, loved, slightly annoying |
| **4coder** | Was $12–24; now "name your own price", BSD-2 open source | One-time, now free | Everything | Nothing | None | A handmade editor that could not stay paid |
| **Marked 2** | $13.99 (Mac App Store) | One-time; was sold direct via Paddle | 7-day trial | Everything after the trial | Store / Paddle | Small single-purpose tool at an impulse price |

**Three facts from this table change the brief.**

1. **File Pilot does not have a free tier.** Its pricing page says every licence has "All program
   features". The author said V1 is "fully paid, free trial, perpetual licenses, no subscriptions, no
   feature-gating" (`research/filepilot-wookash-interview-notes.md`). The beta is free. The product is
   not. Its two tiers sell *updates and closeness to the author*, not features.
2. **Sublime does not have a free tier either.** It has an unlimited evaluation with a reminder. Users
   experience this as "free with a nag". The licence says a licence "must be purchased for continued
   use". The honour system does the rest.
3. **Feature-split editions exist only where the buyer is a business** (EmEditor, UltraEdit). The
   tools this audience loves (Sublime, File Pilot, Total Commander, Everything, Obsidian) do not split
   the program.

**The market moved in 2026.** Lemon Squeezy closed sign-ups on 16 Nov 2026 and stops payments on
31 Mar 2027. Microsoft made Store registration free for individuals (Sep 2025) and companies (May
2026). EV certificates lost instant SmartScreen trust in 2024.

## 3. Three candidate models

### A. Free core + one-time "Pro" licence for a feature set

The free exe is the full Notepad. A key unlocks extra features (for example math and Mermaid).

- **For:** "Free" removes the biggest objection in a market where Notepad++ and Windows Notepad cost
  $0. Free users spread the word. The Notepad promise is never touched.
- **Against:** It needs features that are worth paying for *and* not needed for Notepad use. Section 4
  shows that list is short and expensive. Every Pro feature is two code paths to test (locked and
  unlocked). It is the only model of the three that adds an option to the core design. And it is
  *not* what File Pilot or Sublime do (section 2).
- **Revenue:** Low conversion. Only users who want that one feature pay.

### B. Free for personal use + paid commercial licence (Obsidian style)

Everything is free. Companies and people who use it for work are asked to buy a licence. Nothing in
the exe checks.

- **For:** Zero enforcement code. Zero friction. Very generous. Fits "no account, no telemetry".
- **Against:** Obsidian can do this because its money comes from Sync and Publish, which are
  services. The commercial licence is a small extra. Newtpad has no service to sell, and we do not
  want one (no account). Notepad use at work is hard to see and easy to ignore. In practice this is
  donation-ware with a polite letter.
- **Revenue:** Close to Notepad++'s donations. Not enough to fund a full-time solo developer.

### C. One-time purchase with a 14-day full trial (Typora / File Pilot V1 style)

One product. Every feature in every copy. 14 days free, then pay once.

- **For:** It is the File Pilot model exactly, and the research and HANDOFF §6aa already point at it.
  One edition, no gated code. The price says "this is a real tool". Every user who stays is asked.
- **Against:** "What happens on day 15" is the hard part. A hard block (Typora, UltraEdit) fights "never
  lose data" and makes enemies. A store-style trial also needs a clock that users can reset, so it
  invites tamper code we do not want to write.

### The recommendation: C, with Sublime's enforcement

**One paid product, all features, and a reminder instead of a lock.**

- Days 1–14: no reminder at all. The user sees the real product.
- From day 15: the title bar says "Unregistered". At most once a day, on save, a small dialog says what
  Newtpad costs and how to buy. It has one button to close it. The save completes first, always.
- Nothing is ever disabled. Nothing is ever deleted. The trial start date lives in the settings file.
  If a user deletes the file, the trial restarts. That is acceptable: those users were not going to
  pay.

This is "nag, not block". It is what Sublime has done for 15 years and what the File Pilot author
plans. It keeps the Notepad promise (everything works for everyone, forever) and still asks every
user to pay. It adds one small feature (the reminder) and no editions.

### A note on subscriptions

A subscription needs a server that knows who paid this month, or an exe that stops working when a
date passes. The first is an account and a phone-home. The second punishes users for being offline.
Both fight the no-account, offline-first rule. The demand research also found the audience is tired
of the "subscription treadmill" (EmEditor, UltraEdit). A subscription is the one model this paper
rejects outright.

## 4. What could be premium

The question for each candidate: (1) Does the free experience stay complete for Notepad use? (2) Is
it a real cost to build and maintain? (3) Would a user pay for it on its own?

| Candidate | Notepad still complete without it? | Real cost? | Would someone pay for it alone? | Verdict |
|---|---|---|---|---|
| **Large-file and log tooling** (block read, tail, field wrap, filter context) | **No.** This *is* the Notepad promise | Built | Yes, but it is the reason to choose Newtpad | **Always free. Never gate.** |
| **Math ($…$) and Mermaid rendering** | Yes | **High.** KaTeX and Mermaid are JavaScript. Native math layout is months of work. Mermaid's layout engine is larger than Newtpad. A WebView2 host avoids the size cost (the runtime ships with Windows 11) but adds a COM host, a process and a start-up cost | A few Obsidian and Typora users | Not a premium feature by itself. If built, build it once, behind the same WebView2 host as the HTML view |
| **HTML reader view** | Yes | Medium, if WebView2. Very high if handmade | Few. Every browser already does it | Same host as math and Mermaid. Ship it in the product, not as a gate |
| **Obsidian-parity preview, as a whole** | Yes | Built (batches 1–4, v0.109.0) | No. Typora and Obsidian set the price of a preview at $0–15 | Free. It is already in the product |
| **User colour rules** (`rules.txt`) | Yes | Built | No | Free |
| **Themes** | Yes | Built | Rarely. Personalisation at the edges is a principle, not a product | Free |
| **Live driver / MCP** | Yes | Built, but **only in test builds** (`when NEWTPAD_TESTS`). Shipping it means a security review: it can type into a real editor | A small number of automation users | Not now. If it ships, ship it free. It is a developer tool, and gating it adds an edition |
| **A second product: the live HTML/CSS editor** | Yes. Newtpad does not change | **Very high.** A new app: WebView2 beside the editor, the caret-to-element link, CSS and JS language support | Possibly. The nearest products (Phoenix Code, VS Code Live Preview, Pinegrow) set the frame; I did not research their prices | The only clean "premium". But it is a new product, not a tier |

**The result.** Nothing that is cheap to gate is worth paying for. Nothing that is worth paying for is
cheap to build. A feature-gated Pro (model A) has no good Pro list today. That is the strongest reason
for model C.

**The second product.** It is the right shape for "more money later". It is a separate exe, a separate
purchase, and it never makes Newtpad worse. But it does not fund Newtpad now. It competes with free
tools (VS Code Live Preview is free). And it needs WebView2, which Newtpad has deliberately avoided.
Recommendation: write it down as V2-era product research. Do not plan it until Newtpad V1 has sold for
some months and the numbers say whether people pay for this family of tools at all.

**What the recommendation costs to build** (batch 12 scope, my estimate, not measured):

- Ed25519 key verify in the exe: small. `core:crypto/ed25519` is in the Odin toolchain already. No
  new dependency.
- The reminder (title bar, once-a-day dialog after save, "Enter licence" in the command palette and
  Help menu, "Licensed to …" in About): small to medium. It is one dialog and one state.
- Key issue on purchase: a webhook that signs a key and e-mails it. A small serverless function. The
  private key lives there and only there. Or, at beta volume, Wyatt signs keys by hand with a local
  tool.
- Tests: a headless mode that checks a good key, a bad key, an expired-updates key, and that a save
  completes with the reminder due.

## 5. Pricing

**The recommendation: $29, one-time. $24 for the first buyers (beta pre-order, about 20% off, as File
Pilot did).**

The reasoning:

- **The ceiling.** Sublime is $99, and it is a full code editor. UltraEdit and EmEditor are $60–120
  *per year*. Newtpad is a Notepad, so it must be well under Sublime.
- **The floor.** Typora ($14.99) and Marked ($13.99) are single-purpose tools at an impulse price.
  Newtpad does more than both: multi-GB files, tables, filter, find, Markdown. File Pilot's author
  priced high "to reflect the engineering effort", and he says it worked.
- **The "I'd pay for a Notepad" test.** The buyer already has a free Notepad. The price must feel like
  "a good lunch", not "a tool budget". $29 passes. $49 is a decision. $19 says "small".
- **The fee.** At $29, Paddle takes 5% + $0.50 = $1.95. You keep about $27 before income tax.
- **A team or business price** is not needed at launch. Per-user licences, as Sublime and File Pilot
  do, already cover work use.

**Regional pricing: not at launch.** One USD price is simple, and the merchant of record adds local
tax. Most merchants of record can localise prices later from a dashboard. I did not verify the exact
feature for Paddle. Revisit when the sales data shows which countries buy.

**Upgrades: Sublime's window, not "lifetime".**

- A licence is per user, on every machine the user owns, forever, for **every build released within
  3 years of purchase**.
- After 3 years, the user keeps every build they had. A newer build shows "Unregistered" again (the
  same reminder, never a block). A renewal costs less than a new licence (suggest $15).
- Why not lifetime updates: one solo developer, one $29 price, and no recurring income is a slow
  decline. File Pilot charges about five times more for lifetime updates for this reason.
- Why not paid major versions: they reward a fake "2.0". A time window is honest and easy to check
  offline: the key holds the purchase date, the exe holds its build date.

## Sources

All fetched 2026-12-10.

- File Pilot pricing: https://filepilot.tech/pricing — terms (14-day refund, Paddle): https://filepilot.tech/terms
- File Pilot third-party price claim ($50 / $250, unconfirmed): https://gappsy.com/tools/file-pilot/
- File Pilot author on model: `research/filepilot-wookash-interview-notes.md`, `research/filepilot-engine-talk-notes.md`
- Sublime Text store: https://www.sublimehq.com/store/text — sales FAQ (30-day refund, per user): https://www.sublimetext.com/sales_faq — nag reports: https://forum.sublimetext.com/t/license-reminder/4098
- Notepad++ donations: https://notepad-plus-plus.org/donate/
- EmEditor buy page: https://www.emeditor.com/buy/ — end of lifetime licences: https://emeditor.com/?p=29317
- UltraEdit pricing: https://www.ultraedit.com/pricing/
- Typora: https://typora.io/ — licence: https://support.typora.io/License-Agreement/
- Obsidian pricing: https://obsidian.md/pricing
- Everything: https://www.voidtools.com/faq/ , https://www.voidtools.com/donate/
- Total Commander order page: https://www.ghisler.com/order.htm
- 4coder: https://mr-4th.itch.io/4coder
- Marked 2: https://marked2app.com/ , https://apps.apple.com/us/app/marked-2-markdown-preview/id890031187 , https://brettterpstra.com/2013/09/26/marked-2-launched/
- Paddle pricing (5% + 50c, MoR): https://www.paddle.com/pricing — no licence keys in Paddle Billing: https://developer.paddle.com/migrate/paddle-classic/features
- Lemon Squeezy pricing and shutdown: https://www.lemonsqueezy.com/pricing , https://techstartups.com/2026/11/16/stripe-shuts-down-lemon-squeezy-just-two-years-after-acquisition-giving-businesses-until-march-2027-to-migrate
- Gumroad pricing (10% + 50c, MoR since 2025): https://gumroad.com/pricing
- Stripe pricing and Managed Payments: https://stripe.com/pricing , https://docs.stripe.com/payments/managed-payments , https://stripe.com/en-ch/managed-payments
- Microsoft Store free registration: https://blogs.windows.com/windowsdeveloper/2025/09/10/free-developer-registration-for-individual-developers-on-microsoft-store/ , https://blogs.windows.com/windowsdeveloper/2026/05/07/publish-to-microsoft-store-as-a-company-now-with-free-registration-and-faster-onboarding/
- Store MSI/EXE requirements: https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msi/app-package-requirements
- Code signing options (Artifact Signing, OV, EV, SmartScreen): https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options
- Offline licence pattern: https://keygen.sh/docs/choosing-a-licensing-model/offline-licenses/
- Ed25519 in the Odin toolchain: `core:crypto/ed25519` (present in the local Odin `dist/core/crypto`)

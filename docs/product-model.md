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

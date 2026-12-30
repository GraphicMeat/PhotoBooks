<p align="center">
  <img src=".github/images/icon.png" width="128" alt="PhotoBooks icon">
</p>

<h1 align="center">PhotoBooks</h1>

<p align="center">
  <b>Your photos deserve more than a folder.</b><br>
  Turn albums into beautifully arranged, print-ready photo books — native for macOS and iOS.
</p>

<p align="center">
  macOS 15+ · iOS 18+ · No sign-up · Local files · SwiftUI<br>
  <a href="https://graphicmeat.com/photobooks">graphicmeat.com/photobooks</a>
</p>

---

![PhotoBooks editor](.github/images/app-workspace.webp)

PhotoBooks turns albums from Apple Photos or folders on your Mac into finished photo books. A smart layout engine builds a polished first draft in moments, so you begin with a book, not a blank canvas. Your books are ordinary document files that live wherever you keep them, and your photos never leave your device.

## Features

### A book, not a grid

![Smart layout](.github/images/04-smart-layout.webp)

- **Balanced pages, automatically** — a hybrid layout engine (templates + generative partitioning, unified by a scorer) creates varied, harmonious spreads from your photos.
- **Zero-crop layouts** — justified, masonry, and grid styles that respect every photo's framing; two-page spreads with gutter-safe cropping.
- **Photos that matter get more room** — faces, saliency, and sharpness (via Vision, on device) give standout shots larger slots.
- **Rebuild any time** — change the book size or format and the layout reflows intelligently.

### Start from a curated selection

![Refine the selection](.github/images/03-refine-selection.webp)

Point PhotoBooks at an Apple Photos album or a folder and it proposes a balanced selection — scored for aesthetics, with duplicates removed and moments spread across time. Review and adjust before the book is built.

### Make it yours

![Photo tools](.github/images/05-photo-tools.webp)

- **Emphasize, replace, add, or remove** — per-photo weight reflows the whole book.
- **Direct manipulation** — drag to move, drag corners to resize, with snapping to margins and neighbors.
- **Freeform text** — add text boxes anywhere on the page.
- **Three edge styles** — framed, tiled, or borderless; per-page background colors; trim / bleed / safe-area guides.

### Perfect every crop

![Crop with zoom and positioning](.github/images/06-crop.webp)

Precise zoom and positioning inside each slot, with the gutter and trim always visible — what you frame is what prints.

### Nothing gets lost

![Photo tray](.github/images/07-photo-tray.webp)

Unused photos wait in the photo tray, ready to swap in. Reorder pages freely — the cover stays put.

### A real cover

![Wraparound cover](.github/images/08-cover.webp)

Wraparound cover with an editable title and spine text. The back cover picks its own best photo — override it if you disagree.

### Any format

![Book formats](.github/images/09-format.webp)

Square, portrait, and landscape presets with sizes in centimeters and inches. Switch late in the process — the book rebuilds around the new dimensions.

### Ready for print or sharing

![Export](.github/images/10-export.webp)

- **Blurb-ready** cover and interior PDFs for PDF-to-Book printing.
- **Print-ready PDF with bleed** for any other print service.
- **Digital PDF** — lightweight, for sharing and on-device viewing.
- **WYSIWYG** — screen and PDF renderers share the same layout math, so the print matches the preview.
- **Free to export, pay once per book**: every export is free, in every format, and includes sponsor pages. Paying once for a book removes them from all its exports. Buy 1, 3 or 10 books, or lifetime for every photo book in a standard size. A book with more than 2,000 words uses 2 credits, a custom size 4, also with lifetime.

### Localized

English, Deutsch, Français, Español, Italiano, 日本語, 한국어, 简体中文, Português (Brasil).

## Requirements

- macOS 15 Sequoia or later, or iOS 18 or later
- Distribution: notarized direct download with Sparkle auto-updates — grab the DMG from [graphicmeat.com/photobooks](https://graphicmeat.com/photobooks) or [Releases](https://github.com/GraphicMeat/PhotoBooks/releases) — and also on the App Store, for Mac and iOS

## Building

```sh
brew install xcodegen
xcodegen generate
open PhotoBooks.xcodeproj
```

After the first setup, **Run** automatically runs XcodeGen in both shared schemes.
Normal Debug runs continue after generation. Xcode loads build settings before
this pre-action, so changes to targets or build settings may require another build
to take effect; a warning appears when that happens. Release builds and archives
stop rather than use a configuration that changed during generation. Generation
errors appear in the build log; details are saved in `.build/xcodegen/generation.log`.


The app is a thin SwiftUI shell over local Swift packages:

- [PhotoBookCore](Packages/PhotoBookCore/) — document model, layout engine, scoring, pagination (pure Swift, no UI imports)
- [PhotoBookImport](Packages/PhotoBookImport/) — photo source providers (PhotoKit, filesystem)
- [PhotoBookRender](Packages/PhotoBookRender/) — screen + PDF renderers (shared layout math)
- [EditCore](Packages/EditCore/), [ModelLayer](Packages/ModelLayer/), [AppSupport](Packages/AppSupport/) — editing model, document plumbing, shared support
- [SetupFeature](Packages/SetupFeature/), [EditorFeature](Packages/EditorFeature/), [ExportFeature](Packages/ExportFeature/), [DocumentUI](Packages/DocumentUI/) — feature UI packages

Run the core test suites:

```sh
swift test --package-path Packages/PhotoBookCore
swift test --package-path Packages/PhotoBookImport
swift test --package-path Packages/PhotoBookRender
```

---

<p align="center">Made by <a href="https://graphicmeat.com">Graphic Meat</a></p>


### Feedback

The second completion screen asks for an in-app star rating first. The App Store
action always reads “Write a review.” It uses StoreKit only when the current
rating is five, no lower rating has been selected during this thank-you flow,
and `photobooks.appStoreReviewHandled` is false. Otherwise it opens the website
feedback form. Selecting 1–4 stars locks that flow to website feedback even if the
rating later becomes five. An App Store click persists
`photobooks.appStoreReviewHandled` in UserDefaults; there is no manual “already
reviewed” button. StoreKit cannot
confirm actual submission. Website feedback remains available for every rating,
including after an App Store invitation or an earlier website submission.
This five-star routing risks rejection under Apple's filtered-review rules.

### Sponsor pages and book credits

Every exported PDF opens without a password but refuses edits. Exporting is
always free, in every format, and saving or opening a book is never blocked.
Free exports carry a sponsor page after the cover and before the last page
(print adds a blank beside each, so facing pages and spreads stay aligned, and
the Blurb spine counts them).

Paying once for a book removes them. One credit pays for one photo book, 2 for a
book with more than 2,000 words and 4 for a custom size (`BookPrice`). A paid
book that grows costs only the difference. Packs hold 1, 3 or 10 credits, and
lifetime covers photo books in standard sizes with up to 2,000 words. The App Store build sells
them through StoreKit, the Developer ID build through Stripe's payment page,
which opens in the browser and returns through graphicmeat.com to
`photobooks://purchased`. The balance lives on the graphicmeat.com credits
server. The App Store build finds it again through the Apple account (Restore
purchases), the Developer ID build through the recovery code in the purchase
email. The two are never joined: App Store purchases stay with the Apple
account, website purchases with their recovery code.

The app contacts the credits server only to buy, use and check credits. Using a credit
sends a digest of the book's placed photos: a SHA-256 over one line per photo
with its ID, capture date and pixel size. Photos, titles, file names and photo
lists never leave the device. The server answers with a signed receipt that the
app checks offline, so a paid book exports again without a network, in every
format, until more than half of its photos are new. A photo counts as already
in the book when its ID, or its capture date and pixel size, match the photos
the book was paid with. Removing photos never locks a book. With lifetime, no
photo book in a standard size with up to 2,000 words gets sponsor pages.

Website feedback is disabled until `PHOTOBOOKS_REVIEW_ENDPOINT` is configured with
an HTTPS URL. The client proposes a JSON POST contract with `id` (UUID), `rating`
(1–5), `text` (up to 4,000 characters), and `publicationAllowed` (defaults false),
plus an `Idempotency-Key` header matching `id`. It sends no books, photographs,
device identifiers, or document metadata. Any 2xx response acknowledges storage; other
responses keep the form available for retry. The server must validate the input,
deduplicate IDs, rate-limit submissions, moderate publication, and only publish
entries with explicit permission. No server is included or deployed in this repo;
endpoint, authentication requirements, and production response contract still need
to be supplied before enabling this integration. Do not embed server secrets in the app.

App Store review clicks are queued durably in UserDefaults and sent to the HTTPS
`PHOTOBOOKS_REVIEW_EVENTS_ENDPOINT` when configured. The JSON event contains `id`,
`type: app_store_review_clicked`, `rating`, and ISO-8601 `occurredAt`; the
`Idempotency-Key` header matches `id`. Only a 2xx response removes a queued event;
errors are retried on the next feedback-screen visit. The endpoint and its database
implementation are not supplied in this repository, so unconfigured clicks remain
local rather than being reported as uploaded.

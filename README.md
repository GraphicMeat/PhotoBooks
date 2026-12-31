<p align="center">
  <img src=".github/images/icon.png" width="128" alt="PhotoBooks icon">
</p>

<h1 align="center">PhotoBooks</h1>

<p align="center">
  <b>Turn an album into a photo book.</b><br>
  Choose your photos, fine-tune the spreads and export a print-ready PDF on Mac, iPhone or iPad.
</p>

<p align="center">
  <a href="https://apps.apple.com/app/photobooks-by-graphicmeat/id6786722053?platform=mac"><img src=".github/images/mac-app-store-en-us.svg" height="40" alt="Download on the Mac App Store"></a>
  <a href="https://apps.apple.com/app/photobooks-by-graphicmeat/id6786722053"><img src=".github/images/app-store-en-us.svg" height="40" alt="Download on the App Store for iPhone and iPad"></a>
</p>

<p align="center">
  <a href="https://graphicmeat.com/photobooks">Website</a> ·
  <a href="https://graphicmeat.com/photobooks/docs">User guide</a> ·
  <a href="https://github.com/GraphicMeat/PhotoBooks/releases">Mac releases</a>
</p>

![PhotoBooks on Mac showing a beach album with a two-page spread, page thumbnails and layout choices](.github/images/album-mac-designed.webp)

PhotoBooks builds a first draft from an Apple Photos album or a folder on your Mac. It groups moments, varies the page layouts and gives standout photos more space. You can edit every spread before you print or share it.

No account is required. Photo selection and layout happen on your device, and your books are saved as local documents.

## Choose the photos

Review a suggested selection that filters out duplicates and draws from across the album. Add a favorite or remove a near miss before PhotoBooks lays out the pages.

![Reviewing selected beach photos and adding or removing shots on Mac](.github/images/album-mac-curate.webp)

## Edit the spreads

<p align="center">
  <img src=".github/images/album-ipad-emphasize.webp" width="56%" alt="Editing a spread with the page sidebar and layout choices on iPad">
  <img src=".github/images/album-iphone-emphasize.webp" width="34%" alt="Emphasizing a photo in the same album on iPhone">
</p>

- **Layout** — Choose a grid, fit photos without cropping or stretch a single image across two pages.
- **Photo tools** — Give a favorite more space, swap in an unused shot from the tray or adjust the crop with the gutter and trim in view.
- **Page design** — Move and resize photos with snapping guides, add text boxes and choose framed, tiled or borderless edges.

## Design the cover

Edit the title and spine, then pick a different front or back photo from the tray. Reordering the pages keeps the cover in place.

![Choosing a replacement cover photo from the tray for Summer by the Sea](.github/images/08-cover-tray.webp)

## Choose a format and export

Try square, portrait or landscape sizes in centimeters or inches. Changing the format reflows the book around the new dimensions.

![Choosing a book size in PhotoBooks on Mac](.github/images/album-mac-format.webp)

- **Blurb** — Separate cover and interior PDFs for PDF-to-Book printing.
- **Other printers** — A print-ready PDF with bleed.
- **Sharing** — A smaller PDF for reading on screen.

**Exporting is free.** Free PDFs include sponsor pages. Pay once per book to remove them from future exports. A standard book costs one credit, a book over 2,000 words costs two and a custom size costs four. Lifetime covers standard sizes up to 2,000 words.

## Languages

English, Deutsch, Français, Español, Italiano, 日本語, 한국어, 简体中文, Português (Brasil).

## Requirements

- **Mac** — macOS 15 Sequoia or later. Get PhotoBooks from the [Mac App Store](https://apps.apple.com/app/photobooks-by-graphicmeat/id6786722053?platform=mac) or download the notarized DMG from [Graphic Meat](https://graphicmeat.com/photobooks) or [GitHub Releases](https://github.com/GraphicMeat/PhotoBooks/releases). The direct download uses Sparkle for automatic updates.
- **iPhone and iPad** — iOS 18 or iPadOS 18 or later. Get PhotoBooks from the [App Store](https://apps.apple.com/app/photobooks-by-graphicmeat/id6786722053).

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

# Mochila store kit: Libreta, Lienzo and Lecturas

Everything needed to publish Libreta, Lienzo and Lecturas on the Apple App Store (iPad + Mac) and Google Play (phones and
tablets), in English (en-US) and Spanish (es-MX on Apple, es-419 on Play). Nothing here has been uploaded or published.

## Lecturas

Run `python3 templates/lecturas.py` with Pillow from this directory to regenerate the 26 localized graphics.
The campaign frames the iPad screen and shows detail crops of real Mac and Android captures. Tablet variants share
the Android tablet detail. Refresh these images after device review, in particular the toolbar and paper layout.
The website builds both privacy pages from the same Markdown as this kit. Verify the production URLs and complete
the publisher details before submitting. The older render instructions below apply to Libreta and Lienzo.

## Listing copy and compliance

### Where each store field comes from

File names follow fastlane (`deliver` for Apple, `supply` for Play). Play folders are in `supply`'s layout already.
The Apple folders are **not** in `deliver`'s layout (it reads `metadata/<locale>/*.txt` and `screenshots/<locale>/*.png`,
and iPad + Mac PNGs share one folder here), so `deliver` can upload them only after the per-platform copy step below,
which gives each `deliver` run only its own platform's files:

```sh
# from store/, per app (libreta | lienzo); writes ./fastlane-<app>/ (not part of the kit)
A=lienzo; for P in ipad mac; do for L in en-US es-MX; do
  mkdir -p fastlane-$A/metadata_$P/$L fastlane-$A/screenshots_$P/$L
  cp $A/appstore/$L/$P/{name,subtitle,promotional_text,description,keywords}.txt fastlane-$A/metadata_$P/$L/
  cp $A/appstore/$L/screenshots/$( [ $P = ipad ] && echo ipad13 || echo mac )_*.png fastlane-$A/screenshots_$P/$L/
done; done
# then: fastlane deliver --platform ios --metadata_path fastlane-$A/metadata_ipad --screenshots_path fastlane-$A/screenshots_ipad
#       fastlane deliver --platform osx --metadata_path fastlane-$A/metadata_mac  --screenshots_path fastlane-$A/screenshots_mac
```

| Store field | File |
| --- | --- |
| Apple · Name (≤30, shared by iPad and Mac; same text in both folders) | `<app>/appstore/<locale>/<ipad\|mac>/name.txt` |
| Apple · Subtitle (≤30, shared) | `<app>/appstore/<locale>/<ipad\|mac>/subtitle.txt` |
| Apple · Promotional text (≤170, per platform version) | `<app>/appstore/<locale>/<ipad\|mac>/promotional_text.txt` |
| Apple · Description (≤4000, per platform version) | `<app>/appstore/<locale>/<ipad\|mac>/description.txt` |
| Apple · Keywords (≤100 bytes, per platform version) | `<app>/appstore/<locale>/<ipad\|mac>/keywords.txt` |
| Apple · What's New (**not for 1.0**: App Store Connect has no What's New on a first version) | `<app>/appstore/<locale>/<ipad\|mac>/release_notes.next.txt`: placeholders only ("Version 1.1: [CHANGES]…"); write the real What's New when 1.1 is ready |
| Apple · iPad screenshots / Mac screenshots | `<app>/appstore/<locale>/screenshots/ipad13_*.png` / `mac_*.png` |
| Play · App name (≤30) | `<app>/playstore/<locale>/title.txt` |
| Play · Short description (≤80) | `<app>/playstore/<locale>/short_description.txt` |
| Play · Full description (≤4000) | `<app>/playstore/<locale>/full_description.txt` |
| Play · Release notes (≤500), versionCode 1 | `<app>/playstore/<locale>/changelogs/1.txt` |
| Screenshot captions (EN+ES, per platform, in story order) | `<app>/captions.json` |
| Privacy policy (to host on the website) | `<app>/privacy/privacy-policy.en.md`, `privacy-policy.es.md` |
| Apple App Privacy, Play Data safety, age ratings, categories, review notes | `<app>/compliance.md` |
| URLs, contact, prices (all empty until decided) | `config.json` |

Locales: `en-US` and `es-MX` (Apple), `en-US` and `es-419` (Play). Apple's Spain storefront uses `es-ES`: copy the
`es-MX` folder to `es-ES` if you want Spain covered by Spanish copy (the text uses neutral "tú"; only "computadora"
would read as Latin American).

### Decisions behind the copy

- **One App Store listing per app for iPad + Mac** (Universal Purchase: buy once, get both), matching "pay once".
  It needs one bundle ID across both platforms; today they differ (see each `compliance.md`). Name and subtitle are
  shared. Promotional text, description and keywords are **per platform version** in App Store Connect, so they are
  split into `appstore/<locale>/ipad/` and `appstore/<locale>/mac/`: the iPad page never advertises Mac-only
  features (Lienzo's AI agents, `ai,agent,mcp` keywords) and the Mac page never mentions Apple Pencil hardware it
  lacks or the iPad-only Safari share extension. For fastlane, run `deliver` once per platform with
  `--platform ios --metadata_path appstore_ipad/` and `--platform osx --metadata_path appstore_mac/` after laying
  the folders out as `<locale>/<file>` (a two-line `cp` per platform).
- **Honest about language:** every English description says the interface is in Spanish for now.
- **Platform hygiene:** Apple copy never mentions Android, S Pen, Google Play or ML Kit; Play copy never mentions
  Apple, iPad, Mac, Apple Pencil, Safari or AirDrop (`scripts/check_metadata.py` enforces both).
- **No pricing words:** no "free", "sale", prices or rankings (also enforced). "Open source under the MIT license"
  is stated without implying the app costs nothing.
- **Facts only:** every claim was checked against the code/specs. Notable limits kept honest:
  - Android handwriting to text recognizes Spanish only (ML Kit `ES` model, consented 20 MB download); Apple recognizes
    Spanish and English (Vision `es-ES`, `en-US`).
  - The 446-page book is claimed only as "imports in seconds, ready to search": the repo measures ≈1.5–1.9 s
    (libreta/docs/SPEC.md) and ≈10 s on the Android emulator, so the earlier "under half a second" was dropped.
  - Libreta does not use AI: the hero line is "Paper that speaks math." / "Papel que habla matemáticas." (it typesets math; it computes nothing) and the promo says
    "search like a computer" (not "think").
  - "Search scanned books" is worded as books "that carry an OCR text layer" (Libreta reads that layer; it does not run
    OCR itself).
  - Lienzo's AI agents are Mac-only (CLI/MCP); iPad/Android copy and captions do not promise them.
  - The `libreta` CLI is left out of the App Store copy (see the Mac App Store sandbox blocker).
- **Keywords** don't repeat words already in the name or subtitle (Apple indexes those already).

### Manual steps left for you

0. **Accounts and agreements (do these first; some take weeks).**
   - Google Play, personal developer account: before production access you must run a **closed test with at least
     12 testers opted in for 14 continuous days**, then apply for production in Play Console.
   - Google Play **payments profile** (merchant account) linked to the developer account: needed to sell a paid app.
   - Publish both Play apps **as paid from the very first upload**: on Play a paid app can later become free, but a
     free app can never become paid.
   - Apple: accept the **Paid Apps Agreement** in App Store Connect → Business and complete **tax and banking** info.
   - EU **Digital Services Act trader status**: declare it in App Store Connect and in Play Console. A trader's
     address, phone number and email are **shown publicly** on the listing in the EU; fill `config.json` →
     `trader_address`, `trader_phone` (and `contact_email`) with details you are willing to publish.
   - Apple **App Review contact** (first/last name, phone, email) for each submission: `config.json` → `review_contact`.
   - Apple **Copyright** field: `© 2026 Carlos Nexans` (`config.json` → `copyright`).
1. Decide the price (one-time purchase) and fill `config.json` → `price`. No in-app purchases are needed.
2. Host the four privacy policies on the website and put their URLs in `config.json`; replace `[CONTACT EMAIL]`,
   `[SUPPORT URL]` and the dates inside them.
3. Fill support URL (Apple, required), marketing URL (optional) and Play contact email (required).
4. Check the names are available in App Store Connect / Play Console. Fallbacks if taken:
   Libreta: "Libreta: Notebooks & PDFs" / "Libreta: cuadernos y PDFs"; Lienzo: "Lienzo: Boards for Ideas" /
   "Lienzo: tableros visuales" (re-run the checker after editing).
5. App code changes the listings depend on (not done here, by rule):
   - **Play blocker: target API level.** Both Android apps set `targetSdk = 35` (`libreta/android/app/build.gradle.kts`,
     `lienzo/android/app/build.gradle.kts`). Since 31 Aug 2026 new Play apps must target Android 16 (API 36), so the
     first upload would be refused. Move `targetSdk` (and `compileSdk`) to 36, check the exact current requirement in
     Play Console → Policy and programs → Target API level, then rebuild and re-test on an API 36 emulator;
   - **hard prerequisite: unify bundle IDs per app for Universal Purchase.** Do not create the App Store Connect
     record until the Mac and iPad targets share `dev.libreta.Libreta` / `dev.lienzo.Lienzo`; otherwise the "one
     listing for iPad + Mac" plan silently becomes two records, and Apple refuses the second record's (identical) name;
   - add `PrivacyInfo.xcprivacy` to every Apple target (incl. `LienzoShare`);
   - enable App Sandbox on the Mac apps (Mac App Store requirement) and decide how the `lienzo` CLI/MCP reach the
     sandboxed library (app group); if not ready for launch, trim Lienzo's Mac agent copy as listed in
     `lienzo/compliance.md`;
   - set `ITSAppUsesNonExemptEncryption = NO` in the Info.plists.
6. Fill App Privacy, Data safety, content rating and target audience in the consoles with the answers in each
   `compliance.md`; paste the review notes.
7. After editing any text file, run `python3 scripts/check_metadata.py --readme` (from this folder) and keep it green.
8. First submission: do **not** send What's New (Apple rejects it on 1.0). `release_notes.next.txt` holds only a
   placeholder ("Version 1.1: [CHANGES]. …" / "Versión 1.1: [CAMBIOS]."): write the real 1.1 changes there when the
   update is ready, then rename it to `release_notes.txt`. The first-release text lives only in Play's
   `changelogs/1.txt` (versionCode 1), which is correct for the first Play upload.
9. Ask the app team to reword the iPad sidebar footer "Biblioteca local de este iPad · Sin sync hasta la etapa 2"
   (internal roadmap wording). The new Lienzo iPad shots are portrait with the sidebar hidden, so it no longer
   appears; recapture landscape shots only after the wording changes.

### Round 5 changes (new captures)

- **No third-party content.** The YouTube cards in every Lienzo demo library now carry a thumbnail made for this
  project (`Integrales dobles` / `Ley de Gauss`, rendered from scratch HTML in the site's fonts) and neutral titles
  ("Clase 12 — Integrales dobles", channel "Cátedra de Cálculo II"); the 3Blue1Brown thumbnail is gone from every
  raw that a store image uses (iPad, Mac, Play phone and tablets). The red play badge is the app's own UI.
- **No real person's name.** Libraries are now seeded with `--actor user` (round 2 used `--actor carlos`, which the
  app treats as an agent called "carlos"). The only agent name that can appear is "Claude".
- **Lienzo iPad (5 shots):** 01 canvas · 02 "AI edits, marked." (purple Claude cards on Cálculo II) · 03 links ·
  04 "Every change, undoable." (Activity panel with "Deshacer lote") · 05 local-first (dark). The agent cards were
  written with the CLI and their batches back-dated 12 min before the iPad app opened, so the 60 s "conectado" pill
  is absent — verified by cropping the toolbar of every iPad raw. The copy says agents work "on your Mac".
- **Lienzo Mac:** recaptured in light appearance (`-NSRequiresAquaSystemAppearance YES` on our process only), with a
  live agent batch on Tesis (01) and on Cálculo II (02, toast "Claude modificó 2 tarjetas · Deshacer todo"). The
  window now fills ~69% of the width (`mac/side` geometry in `templates/render.mjs`; applies to Libreta too).
- **Lienzo Play:** feature graphic is now "Think on an infinite canvas." / "Piensa en un lienzo infinito." over the
  new tablet capture; kicker "Open source — MIT" (no double "Mochila"). Shot 02 headline "Made with AI? Still
  marked." / "¿Lo hizo una IA? Queda marcado."; Activity shots use the captures without the "(escritas en la Mac)"
  chip (verified: the r3 Activity raws contain no "Claude"/"Mac" text); boards recaptured with the neutral video.
- **Libreta Play tablets:** PDF and math shots recaptured on the tablet emulator at page width (the paper fills the
  canvas); loupes re-cropped.
- **Copy:** Libreta Apple descriptions now say "Export notebooks to vector PDF, or any page as PNG or JPEG"; en-US
  keywords swap "handwriting" for "calculus".
- **Known, not fixed here (app team):** on Mac the toolbar shows breadcrumb + title ("Tesis  Tesis"); the
  "Claude · hace 1 s" badge overlaps the first line of a just-written card (visible in the Mac 01 loupe). The Lienzo
  icon was not changed; a share-sheet "Save to Lienzo" shot is still not captured.

### Listing field lengths

<!-- metadata-lengths:start -->
Generated by `python3 scripts/check_metadata.py --readme` (Apple keywords counted in UTF-8 bytes; everything else in characters). Captions are listed only when they break a rule.

| App | Store | Locale | Field | Count | Limit | Check |
| --- | --- | --- | --- | ---: | ---: | --- |
| libreta | appstore | en-US/ipad | name.txt | 26 | 30 | ok |
| libreta | appstore | en-US/ipad | subtitle.txt | 30 | 30 | ok |
| libreta | appstore | en-US/ipad | promotional_text.txt | 157 | 170 | ok |
| libreta | appstore | en-US/ipad | description.txt | 1953 | 4000 | ok |
| libreta | appstore | en-US/ipad | keywords.txt | 92 | 100 | ok |
| libreta | appstore | en-US/ipad | release_notes.next.txt | 60 | 4000 | ok |
| libreta | appstore | en-US/mac | name.txt | 26 | 30 | ok |
| libreta | appstore | en-US/mac | subtitle.txt | 30 | 30 | ok |
| libreta | appstore | en-US/mac | promotional_text.txt | 150 | 170 | ok |
| libreta | appstore | en-US/mac | description.txt | 1864 | 4000 | ok |
| libreta | appstore | en-US/mac | keywords.txt | 95 | 100 | ok |
| libreta | appstore | en-US/mac | release_notes.next.txt | 60 | 4000 | ok |
| libreta | appstore | es-MX/ipad | name.txt | 23 | 30 | ok |
| libreta | appstore | es-MX/ipad | subtitle.txt | 27 | 30 | ok |
| libreta | appstore | es-MX/ipad | promotional_text.txt | 156 | 170 | ok |
| libreta | appstore | es-MX/ipad | description.txt | 2093 | 4000 | ok |
| libreta | appstore | es-MX/ipad | keywords.txt | 99 | 100 | ok |
| libreta | appstore | es-MX/ipad | release_notes.next.txt | 23 | 4000 | ok |
| libreta | appstore | es-MX/mac | name.txt | 23 | 30 | ok |
| libreta | appstore | es-MX/mac | subtitle.txt | 27 | 30 | ok |
| libreta | appstore | es-MX/mac | promotional_text.txt | 154 | 170 | ok |
| libreta | appstore | es-MX/mac | description.txt | 1995 | 4000 | ok |
| libreta | appstore | es-MX/mac | keywords.txt | 99 | 100 | ok |
| libreta | appstore | es-MX/mac | release_notes.next.txt | 23 | 4000 | ok |
| libreta | playstore | en-US | title.txt | 26 | 30 | ok |
| libreta | playstore | en-US | short_description.txt | 77 | 80 | ok |
| libreta | playstore | en-US | full_description.txt | 2082 | 4000 | ok |
| libreta | playstore | en-US | changelogs/1.txt | 302 | 500 | ok |
| libreta | playstore | es-419 | title.txt | 23 | 30 | ok |
| libreta | playstore | es-419 | short_description.txt | 78 | 80 | ok |
| libreta | playstore | es-419 | full_description.txt | 2281 | 4000 | ok |
| libreta | playstore | es-419 | changelogs/1.txt | 282 | 500 | ok |
| lienzo | appstore | en-US/ipad | name.txt | 26 | 30 | ok |
| lienzo | appstore | en-US/ipad | subtitle.txt | 28 | 30 | ok |
| lienzo | appstore | en-US/ipad | promotional_text.txt | 133 | 170 | ok |
| lienzo | appstore | en-US/ipad | description.txt | 1698 | 4000 | ok |
| lienzo | appstore | en-US/ipad | keywords.txt | 99 | 100 | ok |
| lienzo | appstore | en-US/ipad | release_notes.next.txt | 60 | 4000 | ok |
| lienzo | appstore | en-US/mac | name.txt | 26 | 30 | ok |
| lienzo | appstore | en-US/mac | subtitle.txt | 28 | 30 | ok |
| lienzo | appstore | en-US/mac | promotional_text.txt | 152 | 170 | ok |
| lienzo | appstore | en-US/mac | description.txt | 1813 | 4000 | ok |
| lienzo | appstore | en-US/mac | keywords.txt | 96 | 100 | ok |
| lienzo | appstore | en-US/mac | release_notes.next.txt | 60 | 4000 | ok |
| lienzo | appstore | es-MX/ipad | name.txt | 25 | 30 | ok |
| lienzo | appstore | es-MX/ipad | subtitle.txt | 24 | 30 | ok |
| lienzo | appstore | es-MX/ipad | promotional_text.txt | 147 | 170 | ok |
| lienzo | appstore | es-MX/ipad | description.txt | 1858 | 4000 | ok |
| lienzo | appstore | es-MX/ipad | keywords.txt | 91 | 100 | ok |
| lienzo | appstore | es-MX/ipad | release_notes.next.txt | 23 | 4000 | ok |
| lienzo | appstore | es-MX/mac | name.txt | 25 | 30 | ok |
| lienzo | appstore | es-MX/mac | subtitle.txt | 24 | 30 | ok |
| lienzo | appstore | es-MX/mac | promotional_text.txt | 156 | 170 | ok |
| lienzo | appstore | es-MX/mac | description.txt | 1969 | 4000 | ok |
| lienzo | appstore | es-MX/mac | keywords.txt | 87 | 100 | ok |
| lienzo | appstore | es-MX/mac | release_notes.next.txt | 23 | 4000 | ok |
| lienzo | playstore | en-US | title.txt | 26 | 30 | ok |
| lienzo | playstore | en-US | short_description.txt | 74 | 80 | ok |
| lienzo | playstore | en-US | full_description.txt | 1917 | 4000 | ok |
| lienzo | playstore | en-US | changelogs/1.txt | 328 | 500 | ok |
| lienzo | playstore | es-419 | title.txt | 25 | 30 | ok |
| lienzo | playstore | es-419 | short_description.txt | 77 | 80 | ok |
| lienzo | playstore | es-419 | full_description.txt | 2153 | 4000 | ok |
| lienzo | playstore | es-419 | changelogs/1.txt | 332 | 500 | ok |
| lecturas | appstore | en-US/ipad | name.txt | 8 | 30 | ok |
| lecturas | appstore | en-US/ipad | subtitle.txt | 27 | 30 | ok |
| lecturas | appstore | en-US/ipad | promotional_text.txt | 99 | 170 | ok |
| lecturas | appstore | en-US/ipad | description.txt | 792 | 4000 | ok |
| lecturas | appstore | en-US/ipad | keywords.txt | 84 | 100 | ok |
| lecturas | appstore | en-US/ipad | release_notes.next.txt | 30 | 4000 | ok |
| lecturas | appstore | en-US/mac | name.txt | 8 | 30 | ok |
| lecturas | appstore | en-US/mac | subtitle.txt | 27 | 30 | ok |
| lecturas | appstore | en-US/mac | promotional_text.txt | 99 | 170 | ok |
| lecturas | appstore | en-US/mac | description.txt | 792 | 4000 | ok |
| lecturas | appstore | en-US/mac | keywords.txt | 84 | 100 | ok |
| lecturas | appstore | en-US/mac | release_notes.next.txt | 30 | 4000 | ok |
| lecturas | appstore | es-MX/ipad | name.txt | 8 | 30 | ok |
| lecturas | appstore | es-MX/ipad | subtitle.txt | 27 | 30 | ok |
| lecturas | appstore | es-MX/ipad | promotional_text.txt | 99 | 170 | ok |
| lecturas | appstore | es-MX/ipad | description.txt | 879 | 4000 | ok |
| lecturas | appstore | es-MX/ipad | keywords.txt | 80 | 100 | ok |
| lecturas | appstore | es-MX/ipad | release_notes.next.txt | 41 | 4000 | ok |
| lecturas | appstore | es-MX/mac | name.txt | 8 | 30 | ok |
| lecturas | appstore | es-MX/mac | subtitle.txt | 27 | 30 | ok |
| lecturas | appstore | es-MX/mac | promotional_text.txt | 99 | 170 | ok |
| lecturas | appstore | es-MX/mac | description.txt | 879 | 4000 | ok |
| lecturas | appstore | es-MX/mac | keywords.txt | 80 | 100 | ok |
| lecturas | appstore | es-MX/mac | release_notes.next.txt | 41 | 4000 | ok |
| lecturas | playstore | en-US | title.txt | 8 | 30 | ok |
| lecturas | playstore | en-US | short_description.txt | 77 | 80 | ok |
| lecturas | playstore | en-US | full_description.txt | 792 | 4000 | ok |
| lecturas | playstore | en-US | changelogs/1.txt | 99 | 500 | ok |
| lecturas | playstore | es-419 | title.txt | 8 | 30 | ok |
| lecturas | playstore | es-419 | short_description.txt | 71 | 80 | ok |
| lecturas | playstore | es-419 | full_description.txt | 879 | 4000 | ok |
| lecturas | playstore | es-419 | changelogs/1.txt | 99 | 500 | ok |

Result: **all fields within limits and rules**.
<!-- metadata-lengths:end -->

## Store graphics

Open `index.html` (this folder) for a contact sheet of every graphic below. All were rendered from
`templates/panel.html` + `templates/campaign.css` (site fonts and tokens; fonts and OFL licenses copied to
`templates/fonts/`) with headless Chrome, and checked for exact size and alpha by `templates/gallery.py`.

| Asset | Size | Files (per app, per locale) | Store field |
| --- | --- | --- | --- |
| App Store iPad 13-inch screenshots | 2064×2752 portrait, RGB, no alpha | `<app>/appstore/<en-US\|es-MX>/screenshots/ipad13_NN-*.png` (Libreta 7, Lienzo 5) | App Store Connect → iPadOS version → iPad 13" screenshots |
| App Store Mac screenshots | 2880×1800 (16:10), RGB, no alpha | `<app>/appstore/<en-US\|es-MX>/screenshots/mac_NN-*.png` (Libreta 5, Lienzo 5) | App Store Connect → macOS version → screenshots |
| Play phone screenshots | 1440×2560 (9:16), RGB | `<app>/playstore/<en-US\|es-419>/images/phoneScreenshots/NN_*.png` (Libreta 8, Lienzo 5) | Phone screenshots (2–8) |
| Play 7-inch tablet screenshots | 1920×1080 (16:9), RGB | `.../images/sevenInchScreenshots/` (Libreta 5, Lienzo 5) | 7-inch tablet screenshots |
| Play 10-inch tablet screenshots | 2560×1440 (16:9), RGB | `.../images/tenInchScreenshots/` (Libreta 5, Lienzo 5) | 10-inch tablet screenshots |
| Play feature graphic | 1024×500, 24-bit PNG, no alpha | `.../images/featureGraphic.png` (a JPEG copy lives in `.../extras/` so `supply` sees only one file) | Feature graphic |
| Play app icon | 512×512 PNG 32-bit | `.../images/icon.png`. Libreta: the real iPad AppIcon 1024. **Lienzo: a store-icon proposal** (`lienzo/icon/lienzo-store-icon-1024.png`, from `templates/lienzo-icon.svg`: same cards/arrows/agent-dot artwork on an ultramarine wash with dark strokes); the current app artwork is kept as `lienzo/icon/lienzo-icon-current-512.png`. See "Still missing" #6 | App icon |

The folders follow fastlane naming (`deliver` reads `screenshots/` and picks the device by resolution; `supply`
reads `images/phoneScreenshots`, `sevenInchScreenshots`, `tenInchScreenshots`, `featureGraphic`, `icon`).

**The campaign.** Each set reads as one story on warm ruled paper with grain and a red margin line: mono kicker
(`INK —— 01 / 08`), a huge Anybody headline with one Instrument Serif italic word in ultramarine underlined by a
hand-drawn stroke, a one-line subline, then the real capture in a device frame. A taped "loupe" card magnifies a
crop of the same capture (legibility of ink, LaTeX, link cards), a yellow sticky note adds one fact, and one
continuous ink stroke runs across adjacent screenshots (panoramic continuity when the store shows them side by
side). Panel 01 is the hero (app icon lockup, larger type); the last panel is the dark closing panel ("Stays in your
backpack" / "Your boards stay yours") with a stamp (no account / no ads / open source · MIT).

**Rules kept.** Every screen is a real capture from `raw/` (UI in Spanish in every locale, as the English
descriptions say); Apple sets use only `raw/apple`, Play sets only `raw/android`; Apple sets mention Apple Pencil,
Play sets say "stylus" (S Pen or any active stylus; the Android code accepts any `TOOL_TYPE_STYLUS`); no prices, "free", rankings, ratings or invented numbers. Device frames are generic and brand-free:
iPad-proportioned bezel for App Store, phone with punch-hole / slim tablet bezel for Play. Live agent sessions (the "Claude conectado" pill and
the "Claude añadió… · Deshacer todo" toast) appear only in the Mac set (agents connect through the CLI/MCP on the Mac).
iPad and Play sets show agent work the way it reaches those devices: a `.lienzo` built by an agent and opened there,
with the "Claude · importado (.lienzo)" badges, purple outline and the import toast (`ImportProvenance`), plus Activity
entries, with copy that says the agent worked on a computer/Mac; no iPad raw used in a store image shows the pill and no
Play asset names Apple, Mac or iPad (verified by crop, round 5). Every video card uses a self-made thumbnail. Android handwriting-to-text is
captioned "On-device, in Spanish" (ML Kit `ES` only); Apple "Spanish and English". The 446-page claim appears only as
"imports in seconds" (Mac panel 02).

**Captures in round 2.** Mac: Release builds of both apps (Lienzo built into the scratchpad, Libreta's existing
Release build) launched with `LIENZO_HOME`/`LIBRETA_HOME` pointed at `mktemp` copies of the demo libraries while
holding `/private/tmp/lienzo-ui.lock`; window shots at 2560×1640 (`raw/apple/mac/`). The Mac follows the system
appearance, which is dark on the capture machine, so the Mac sets are dark panels. Lienzo's agent batch was a
scripted `lienzo` CLI run with `--actor claude --intent …`. iPad: the 13-inch simulator in portrait on a denser demo
library (Tesis: 15 cards with yellow/green/blue/red/purple tints, a YouTube card, a Wikipedia image card, a handwritten
image, two columns and three labeled arrows), boards rearranged for portrait so they fill the screen
(`raw/apple/ipad/lienzo-r2-*`).

**Captures in round 3.** Android (Lienzo): the `libreta_e2e` emulator, booted headless while holding the Android
emulator lock, Lienzo debug APK, SystemUI demo mode (10:50). Two `mktemp` `LIENZO_HOME` libraries (phone and tablet
layouts) seeded with the `lienzo` CLI as `--actor user`; `lienzo add link` fetched the Wikipedia and YouTube previews
on the Mac and the boards were exported as `.lienzo` (images included) and opened on the emulator through the app's
ACTION_VIEW import. Files: `lienzo/raw/android/phone-r3-*.png` (board, tree, activity, dark board) and
`tablet-r3-*.png` (board with tree sidebar, activity, dark board; `wm size 2560x1600`, density 320). The app was
uninstalled, the display reset, the emulator shut down and the temp libraries deleted afterwards. Play `02_ai`
(phone and 10/7-inch, both locales) and the Lienzo feature graphic use the round-2 `phone-01-board-agent.png` /
`tablet-01-board-agent.png` (verified: no third-party thumbnail, no personal names, only "Claude · importado" badges;
status bar repainted).

**Layout check (round 3).** `templates/panel.html` fits every headline to its column (steps the size down until the
text ends 64 px before the device, at most 4 lines), puts the Mac stamp in normal flow 52 px under the subline (dropped
if it would leave the panel), keeps the ink stroke at least 60 px clear of every text block, and reports any
intersection of headline / subline / stamp with a device, loupe or sticky note (and of the stroke with text).
`render.mjs` prints the offending files and exits 1. The Mac window now spans y≈120–1680 px and runs off the right
edge so the UI reads at thumbnail size.

**Regenerate.** From this folder: `npm i` (installs `playwright-core` from `package.json`), then `node templates/render.mjs [app] [appstore|playstore|phone|tablet|feature] [en|es] [n]`
then `python3 templates/gallery.py`. Captions, crops and sticky notes live in `templates/campaign.mjs`; sizes and
layout geometry in `templates/render.mjs`. `render.mjs` uses `playwright-core` from `store/node_modules` (fallback: any
`playwright-core` on the module path), and Chrome at `/Applications/Google Chrome.app`. Raw captures are copied to
`templates/.cache/` with metadata stripped first: the iPad landscape PNGs carry an EXIF orientation tag (8) although
their pixels are already upright, and Chrome would otherwise rotate them. (If you ever upload a raw landscape capture
directly, strip that tag first.)

### Fix round 1

- **Lienzo iPad**, recaptured (13-inch simulator, temp `LIENZO_HOME`, lock held): hero `01-canvas` on a re-seeded,
  portrait-shaped Tesis board at 92 % (14 cards: columns, two link cards, video, handwritten-notes image, to-do sticky,
  three labeled arrows; Hipótesis moved right so "se responde con" no longer covers it). `04-ai` (moved from slot 2)
  shows Cálculo II at 76 % with the agent's purple notes; the blank "Clase 13" image card is gone. The agent batches
  were back-dated 15 min before launch, so no "Claude conectado" pill appears on iPad (checked by crop). Order now:
  canvas · links · activity · AI · local (dark). Loupe caption "Written by an AI agent" (no brand).
- **Lienzo Mac**, recaptured on five different boards, each a sub-board so the breadcrumb reads
  "Semestre 2026-2 › Cálculo II" instead of "Tesis Tesis": 01 Cálculo II with a live agent batch editing 5 cards
  (purple badges + "Claude conectado" + toast), no loupe on the badge overlap; 02 Física II live batch, loupe on the
  "Deshacer todo" toast; 03 Tesis › Capítulo 2 — Método (dense canvas); 04 Tesis › Capítulo 1 — Marco teórico
  (link previews); 05 Parcial 2 in **dark** appearance with the sidebar tree expanded (Semestre › Cálculo II ›
  Parcial 1/2, Física II). Stamp text replaced by "No account, no ads, open source" in the subline.
- **Play**: agent panel moved to slot 4 on phone and tablets (`04_ai`), its phone loupe now ~1.9× the on-screen scale
  on one card; tablets use the split layout (headline column ~35 %, ~1.7× the old headline size, device fully
  visible). Emulator status-bar glyphs (Wi-Fi/cellular "!" marks) are repainted with clean Wi-Fi + battery glyphs by
  `templates/statusbar.py` (status bar only; the clock and every app pixel stay as captured).
- **Feature graphics**: 80 px headline, centred; category kicker ("Handwritten notes for students" / "Visual boards
  for students"); Libreta gets a sticky note in the empty corner; Lienzo's crop now starts on card edges.
- **Libreta iPad**: slot 6 is now "Your handwriting, now text." (lasso + "Convertir a texto" sheet, Vision on
  device); slot 7 is the dark library with the folders/favorites/search caption. Libreta Mac already closes on the dark
  library.
- **Copy**: Apple trademark casing ("MADE FOR iPad", "Apple Pencil double-tap and squeeze"), enforced by
  `scripts/check_metadata.py`; es-MX first line "Cuadernos que se sienten como papel, con búsqueda al instante.",
  "Agrega imágenes", "pluma fuente"; Play copy says "S Pen or any active stylus"; Lienzo iPad/Play descriptions gain the
  AI-agents bullet; Mac promo no longer names Claude Code. Closing stamps are ~1.5× larger.
- **Compliance**: YouTube player rationale + conservative Data safety/App Privacy fallback; agent-feature fallback now
  lists the iPad and Play agent shots; review notes gloss the Spanish labels and state the one-record/one-bundle-ID plan.
- **index.html**: rows wrap; each store/locale starts with a mock listing header (icon, name, subtitle or short
  description, promotional text) read from the metadata files.

### Fix round 2 (this round)

- **Lienzo iPad AI panel, recaptured honestly** (13-inch simulator, empty temp `LIENZO_HOME`, `/private/tmp/lienzo-ui.lock`
  held, status bar 9:41): a "Cálculo II" board was built with the `lienzo` CLI in another temp library (person's cards
  as `--actor user`; three cards and two arrows as `--actor claude --intent "Preparar el repaso del parcial 2"`,
  default card color), exported as `.lienzo` and opened on the iPad as from Files. With no board open the app imports
  and opens the board (`importArchives`), so the shot shows the real `ImportProvenance` result: purple outlines,
  "Claude · importado (.lienzo)" badges and the "Claude añadió 3 tarjetas y 2 conexiones · Ver cambios · Deshacer todo"
  toast, captured 2.5 s after import (inside the 10 s highlight). Raw: `lienzo/raw/apple/ipad/lienzo-r7-calculo-import-ai-light-portrait.png`.
  Board fills the screen at 94 %. Loupe on a badge + card ("Badged: Claude"); sticky "Undo the whole import in one tap."
  Headline "AI edits, marked." / "Hecho por IA, y se nota."; subline "Cards an AI agent added on your Mac show
  in purple." / "Lo que un agente de IA agregó en tu Mac aparece en morado."
- **Order (all Lienzo sets):** canvas · AI · activity · links (iPad) / tree (Play) · local (dark). Mac: canvas · live
  agent · undo batch · links · tree (canvas leads only as a stopgap for the badge/title app bugs; the live-agent shot
  gains a taped "Undo all / Deshacer todo" loupe of the toast).
- **Lienzo feature graphic:** board crop moved to the agent board (purple "Claude · importado" cards on the right) and a
  taped sticky "AI edits, in purple." / "La IA, en morado.".
- **Lienzo icon:** tinted store-icon proposal (see "Still missing" #6: needs the app icon to match before upload).
- **Lienzo copy:** subtitle "Boards you and your AI share" / "Tableros para ti y tu IA" (iPad + Mac); iPad promo now
  ends "Boards an AI agent built on your Mac arrive with its changes marked in purple."; iPad AI bullet: "Open a .lienzo
  an AI agent built on your Mac: its cards arrive badged, and Activity undoes the whole import in one tap"; "no
  tracking" → "no tracking by Lienzo" / "sin rastreo de nuestra parte"; YouTube bullets add the privacy-enhanced
  player; "tan hondo como quieras" → "con todos los niveles que necesites". Dark closing panels say "On your device,
  not on our servers." instead of "No tracking".
- **Libreta:** hero sublines no longer claim pressure/tilt for the synthetic ink (iPad + Play: the five pens); the iPad
  hero loupe now shows the three equation lines whole; Play phone `04_handwriting-to-text` rebuilt from the conversion
  result (ink above, typed text below, no scrim) with an "Ink → text" loupe; Play copy says "no servers of ours" /
  "sin servidores nuestros"; Mac lockup byline no longer wraps.
- **Release notes:** every `release_notes.next.txt` is now a 1.1 placeholder (no "First release" text).
- **Play tablets:** `04_tree` loupe now ends above the sidebar edge (no cut through "Historia argentina"); it still
  shares its raw with `01_canvas` (different crop) until a tree-only tablet capture exists.
- **index.html:** fixed-width grid cells per device class; long file names are ellipsized.

### Still missing (manual)

1. **Libreta ink realism.** The hero ink (iPad 01, Mac 01, Play phone/tablet 01, feature graphic) is synthetic strokes
   from a script font, with no pressure or tilt variation. Since fix round 2 no caption presents it as proof of
   pressure/tilt (sublines list the five pens; the sticky says "Apple Pencil, 120 Hz, palm rejection" on iPad and
   "Low latency, palm rejection" on Play). Still worth doing: write a page with a real Apple Pencil yourself into a
   temp `LIBRETA_HOME` (physical device, your hands) and recapture those four shots.
2. **Lienzo Play captures** are still the round-3/5 emulator captures: phone `01_canvas` is a dense cluster at small
   scale; a tighter phone capture (three large cards + one labeled arrow) would read better at thumbnail size.
3. ~~Lienzo iPad AI panel without badges~~: fixed in fix round 2 (`ipad13_02-ai`, imported `.lienzo`, badges + toast).
4. **App-side bugs (ask the app team; then recapture):** the Mac toolbar shows breadcrumb + title ("Cálculo II
   Cálculo II"), and the agent badge ("Claude · hace 1 s" / "Claude · importado (.lienzo)") is drawn over the first
   line of the card it labels instead of above it (`AgentBadge` in `lienzo/App/Shared/Canvas/CanvasCardView.swift`).
   Stopgap in fix round 2: the Lienzo Mac set now opens with the canvas (`mac_01-canvas`) and the live-agent shots
   are 02 and 03. Once fixed, recapture `mac_02-agent-live`, `mac_03-undo-batch` and the iPad/Play AI panels, and
   consider moving the agent shot back to slot 1 on Mac.
5. Lienzo "Save to Lienzo" share-sheet panel (iPad) and Android share target are not captured.
6. **Lienzo icon: request to the app team.** The store icon and every Lienzo lockup now use the tinted proposal
   (`lienzo/icon/lienzo-store-icon-1024.png`; source `templates/lienzo-icon.svg`), which holds at 48 px. Play requires
   the store icon to match the installed launcher icon, and Apple takes the icon from the binary, so **before
   uploading, either update the app icons (iPad/Mac AppIcon, Android adaptive launcher icon) to this artwork, or put
   back `lienzo/icon/lienzo-icon-current-512.png` as `playstore/*/images/icon.png`, point `APPS.lienzo.icon` in
   `templates/campaign.mjs` back to the app's AppIcon.png and re-render.**
7. No App Preview video.
8. Before upload, look at the sets once more on the real store preview (App Store Connect shows the first three
   screenshots in search results: Libreta ink / PDF / math; Lienzo canvas / AI / activity).
9. Libreta Play `05_lasso` (a short ink selection on a mostly empty page) and `06_paper` (an editor page, not the
   template picker) are still the round-3 emulator captures: recapture the Android "Nueva libreta" template/cover
   sheet and a denser lasso selection (Cálculo page: equations + a shape) on a temp `LIBRETA_HOME`.

Store graphics counts: Libreta iPad 7, Mac 5, Play phone 8, 5 per tablet size; Lienzo iPad 5, Mac 5, Play phone 5,
5 per tablet size (both locales each).

# Libreta: store compliance answers

Derived from the code on 2026-12-10 (`libreta/android/app/src/main/AndroidManifest.xml`, `Handwriting.kt`,
`NetworkSourceTest.kt`, `NoNetworkTest.kt`, `App/project.yml`, `App/Shared/Support/HandwritingRecognizer.swift`,
`docs/SPEC.md` "CA15"). Re-check if the code changes.

## Network use, exactly

| Platform | Network | Evidence |
| --- | --- | --- |
| macOS | None. No network APIs in the app; no network entitlement, no ATS keys. | `App/project.yml` comments; no `URLSession` in `App/` or `Sources/` |
| iPadOS | None. Handwriting to text uses Vision on device (es-ES, en-US). | `HandwritingRecognizer.swift` |
| Android | Only one consented, one-time download of the ML Kit Spanish Digital Ink model (~20 MB) from Google, after the user taps «Descargar» in the consent dialog. ML Kit's usage logging transport (Firebase datatransport CCT backend) is removed in the manifest, so ML Kit's diagnostics are not uploaded. No other code uses the network (enforced by `NetworkSourceTest`, checked at run time by `NoNetworkTest`). `allowBackup="false"`. | `AndroidManifest.xml` lines 5-7 and 71-78, `Handwriting.kt` |

## Apple: App Privacy ("nutrition label")

- **Do you or your third-party partners collect data from this app?** → **No, we do not collect data from this app.**
- Result shown on the App Store: **"Data Not Collected"**.
- Tracking (ATT): not used. No IDFA, no third-party SDKs.
- Privacy manifest (`PrivacyInfo.xcprivacy`): **missing today, required.** Add one to the Mac and iPad targets with
  `NSPrivacyTracking = false`, empty `NSPrivacyTrackingDomains` and `NSPrivacyCollectedDataTypes`, and the
  required-reason APIs the app actually uses (at least `NSPrivacyAccessedAPICategoryUserDefaults` → `CA92.1`; audit
  for file timestamps `C617.1`, disk space `E174.1`, system boot time `35F9.1`). Manual step: this touches app code.
- Export compliance: `ITSAppUsesNonExemptEncryption = NO` (no encryption beyond what the OS provides; SHA hashing is
  not encryption).

## Google Play: Data safety

- **Does your app collect or share any of the required user data types?** → **No.**
- Rationale to keep on file: the app never transmits user data. The only network request is the user-initiated,
  consented download of an on-device model; the request carries no user data (Play's definition of "collect" is
  transmitting user data off the device). ML Kit's own diagnostics upload is disabled (manifest removes the CCT
  transport backend), so the ML Kit SDK sends no "App info and performance" or "Device or other IDs" data. If that
  manifest override is ever removed, change the answer to: Collected → App info and performance (Diagnostics) and
  Device or other IDs, purpose Analytics, not shared, encrypted in transit, optional (only when Handwriting to text
  is used), per Google's ML Kit data disclosure.
- Security practices section: not shown when no data is collected. Account deletion: not applicable (no accounts).
- Shown on Play: **"No data collected" · "No data shared with third parties"**.

## Google Play: other App content declarations

| Declaration | Answer |
| --- | --- |
| Privacy policy | URL of the hosted `privacy/privacy-policy.en.md` (see `../config.json`) |
| Ads | No, the app contains no ads |
| App access | All functionality is available without special access (no login) |
| Content rating (IARC) | Category: **"Utility, Productivity, Communication, or Other"**. Violence, fear, sexuality, language, controlled substances, crude humor, gambling: **No** to all. Users interact or exchange content with other users: **No** (files are shared through the system share sheet, outside the app). Shares location: **No**. Digital purchases: **No** (paid app, no in-app purchases). Web browser / unrestricted internet: **No**. Expected rating: **Everyone / PEGI 3 / USK 0 / ClassInd L** |
| Target audience | Recommended: **13-15, 16-17, 18+** (students; not designed for children). Including under-13 groups brings in the Families policy; the app would pass (no data collected, no ads) but the review is longer. "Appeals to children": No |
| News app | No |
| COVID-19 / health / financial / government | No |
| Data safety | See above |
| Advertising ID | Not used (declare "No") |
| Foreground services / special permissions | None |

## Apple: age rating questionnaire (2025 questionnaire)

All content descriptors **None**: violence (cartoon/realistic/graphic), sexual content/nudity, profanity or crude
humor, horror/fear, alcohol/tobacco/drugs, mature/suggestive themes, medical/treatment information, health or
wellness topics, simulated gambling, contests. Capabilities: Unrestricted web access **No**, User-generated content
shared with others **No**, Messaging and chat **No**, Advertising **No**, Parental controls **No**, Age assurance
**No**, Loot boxes **No**. Made for Kids: **No**. Expected rating: **4+**.

## Categories

| Store | Primary | Secondary / tags |
| --- | --- | --- |
| App Store (iPad + Mac) | **Productivity** | **Education** |
| Google Play | **Productivity** | Tags (pick up to 5): Note taking, Handwriting, PDF editor, Students, Notebook (choose the closest ones Play offers) |

## Apple: one listing for iPad + Mac (Universal Purchase), recommended

Recommend one App Store app record with iPadOS and macOS (Universal Purchase): one page, one price, buy once and get
both. It matches the "pay once" promise. **Blocker:** Universal Purchase needs the same bundle ID on both platforms;
today the Mac app is `dev.libreta.Libreta` and the iPad app `dev.libreta.LibretaPad` (`App/project.yml`). Unify them
before creating the record (manual code change). Name and subtitle are shared; description, keywords, promotional
text and what's new are entered per platform in App Store Connect. Description, promotional text and keywords are per platform: paste appstore/<locale>/ipad/* into the iPadOS version and appstore/<locale>/mac/* into the macOS version.

## Mac App Store blocker

The Mac app is built with `ENABLE_APP_SANDBOX: NO` (`App/project.yml`). The Mac App Store requires App Sandbox.
Enabling it moves the library into the app's container; the `libreta` CLI (installed separately) would then need an app
group or a documented path. The listing copy does not mention the CLI for this reason.

## Play blockers (resolve before the first Play upload)

1. **Target API level.** `android/app/build.gradle.kts` sets `targetSdk = 35`. Since 31 Aug 2026 new apps on Google Play
   must target Android 16 (API 36). Move `targetSdk`/`compileSdk` to 36, confirm the exact current requirement in Play
   Console → Policy and programs → Target API level, rebuild and re-test on an API 36 emulator.
2. Personal developer accounts need a closed test (12+ testers, 14 continuous days) before production access, and a
   payments profile to sell the app. Publish as paid from the first upload (free → paid is impossible on Play).

## Apple: App Review notes (paste into "Notes")

```
Libreta is a local notebook app. No account or sign-in is needed, and nothing is sent over the network.
The interface is in Spanish (the only localization today). Quick tour: create a notebook ("Nueva libreta" =
New notebook), pick a paper ("Plantilla" = Template) and cover ("Portada" = Cover), then write with Apple Pencil
(or a finger: Más → Dibujar con el dedo = More → Draw with finger).
"Importar PDF…" (Import PDF) in the sidebar imports a PDF to annotate. Select ink with the lasso ("Lazo"), then
"Convertir a texto" (Convert to text): handwriting is recognized on device with Vision. "Biblioteca" = Library,
"Papelera" = Trash, "Exportar" = Export.
The iPad and Mac builds are one App Store record (Universal Purchase, same bundle ID dev.libreta.Libreta). The source code is public (MIT): github.com/cnexans/mochila.
```

## URLs and contact (fill in `../config.json`)

- Privacy policy URL: required by both stores. Suggested: `<site>/libreta/privacy` and `<site>/es/libreta/privacidad`.
- Support URL (Apple, required): suggested the GitHub issues page of the repository, or a page on the site.
- Marketing URL (Apple, optional): the site's Libreta section.
- Play contact email: required. Website: optional.
- Copyright (Apple): `© 2026 Carlos Nexans`.

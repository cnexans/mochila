# Lienzo: store compliance answers

Derived from the code on 2026-12-10 (`lienzo/docs/SPEC.md` "Link previews", `docs/SPEC-MOBILE.md`,
`Sources/LienzoCore/LinkPreview.swift`, `HTTPTransport.swift`, `App/Shared/Canvas/VideoPlayerLayer.swift`,
`android/app/src/main/AndroidManifest.xml`, `android/core/.../Links.kt`, `App/project.yml`). Re-check if the code
changes. Note: the Google Drive backup in `SPEC-MOBILE.md` "Stage 2" is a tentative idea, not built; if it ships, every
answer below must be revisited (it would add Google sign-in and uploads to the user's Drive).

## Network use, exactly

| What | When | Who receives what |
| --- | --- | --- |
| Link preview (HTML page, og:image, site icon, PDF first page, arXiv abs page) | User adds a link (paste, drop, toolbar, share extension/target, or an agent the user connected), or taps "Actualizar vista previa" | The website of that link, directly from the device: IP address, the URL, a User-Agent naming Lienzo (one retry with a desktop-browser UA). No cookies or user data. 8 s/request, 20 s/preview, 5 MB image cap. SSRF guard: never fetches LAN/loopback unless the user's own link points there |
| Image by URL | User adds an image URL | That image host, same rules |
| YouTube metadata | User adds a YouTube link | youtube.com (oEmbed, watch page fallback), i.ytimg.com (thumbnail) |
| YouTube playback | User presses play on a video card | Embedded IFrame player from youtube-nocookie.com in a web view (Mac/iPad WKWebView, Android WebView); navigation limited to YouTube/Google hosts. "Abrir en YouTube" opens the YouTube app/browser |
| AI agents (Mac only) | User installs the `lienzo` CLI / MCP server and connects an agent | Local only (stdio / SQLite). Lienzo sends nothing to any AI provider; the agent itself is third-party software the user runs |
| Anything else | Never | No analytics, crash reporting, ads or sync. Android: INTERNET + cleartext allowed for user links; `allowBackup="false"` |

## Apple: App Privacy ("nutrition label")

- **Do you or your third-party partners collect data from this app?** → **No, we do not collect data from this app.**
- Rationale to keep on file: Apple defines "collect" as transmitting data off the device in a way that lets you and/or
  your third-party partners access it beyond what is needed to service the request in real time. Link previews are
  requests the user starts, sent straight to the site the user chose; the developer has no server and receives
  nothing; Lienzo integrates no third-party SDK. The embedded YouTube player is web content the user opens on demand,
  in privacy-enhanced mode. Result: **"Data Not Collected"**.
- **YouTube player (recorded rationale).** A video card shows Lienzo's own thumbnail until the user presses play; only
  then does the web view load the IFrame player from `youtube-nocookie.com` (privacy-enhanced mode), and navigation
  inside it is limited to YouTube/Google hosts. Lienzo reads nothing back from the player and adds no identifiers.
  Whatever Google's player logs is collected by Google under its own policy, at a playback the user started, and is
  not accessible to the developer, so it is not "collected" by the app in Apple's sense. Re-check Apple's App Privacy
  guidance ("data collected by third-party partners", which includes embedded web content) before submitting; if in
  doubt, the conservative label is: Usage Data → Product Interaction, Identifiers → Device ID, "not linked to you",
  "not used for tracking", collected by a third party.
- Tracking (ATT): not used.
- Privacy manifest (`PrivacyInfo.xcprivacy`): **missing today, required** for the app and for the `LienzoShare`
  extension: `NSPrivacyTracking = false`, no tracking domains, no collected data types, plus the required-reason APIs
  in use (at least UserDefaults `CA92.1`; app group defaults `1C8F.1`; audit file timestamps, disk space, boot time).
  Manual step: touches app code.
- Export compliance: `ITSAppUsesNonExemptEncryption = NO` (HTTPS through the OS only).

## Google Play: Data safety

- **Does your app collect or share any of the required user data types?** → **No.**
- Rationale to keep on file: no data is sent to the developer or to any SDK; there are no third-party SDKs that
  transmit data (Coil only loads images the user added). Requests for link previews go from the device to the website
  the user added, at the user's request, carrying no user data beyond what any web request carries; Play treats data
  sent to a third party because of a specific user-initiated action the user expects (opening/adding a link) as not
  "shared". If Google disagrees in review, the fallback disclosure is: Collected → "Web browsing / Other user-generated
  content: URLs the user adds", processed ephemerally, not shared, encrypted in transit when the site uses HTTPS.
- **YouTube player.** Loads only when the user presses play on a video card; embedded IFrame player from
  `youtube-nocookie.com` in an Android WebView, navigation limited to YouTube/Google hosts; the app passes no user data
  to it. Google's Data safety guidance makes the developer responsible for data that a deliberately embedded
  third-party web component collects (the exemption covers only WebViews used for open-web browsing), so this case is
  recorded explicitly. Position taken: playback is a user-initiated request to a third party the user expects (Play's
  FAQ on user-initiated actions), not collection by the app. **Conservative fallback if review disagrees:** App
  activity → Other actions (video playback); Device or other IDs; collected by Google via the embedded YouTube player;
  not shared by the developer; optional (only when the user plays a video). Re-check the current Data safety help
  page before submitting.
- Shown on Play: **"No data collected" · "No data shared with third parties"**. Account deletion: not applicable.

## Google Play: other App content declarations

| Declaration | Answer |
| --- | --- |
| Privacy policy | URL of the hosted `privacy/privacy-policy.en.md` (see `../config.json`) |
| Ads | No |
| App access | All functionality available without special access |
| Content rating (IARC) | Category **"Utility, Productivity, Communication, or Other"**. Violence, fear, sexuality, language, controlled substances, crude humor, gambling: **No**. Users interact or exchange content with other users: **No** (no in-app sharing between users; `.lienzo` files go through the system share sheet). Shares location: **No**. Digital purchases: **No**. Web browser or search engine: **No** (it shows previews of links the user adds and an embedded YouTube player; pages open in the user's browser). Expected rating: **Everyone / PEGI 3** (a reviewer could argue the YouTube player shows unfiltered video; if asked, describe it as playback of videos the user adds) |
| Target audience | Recommended: **13-15, 16-17, 18+**. "Appeals to children": No |
| News app, health, financial, government | No |
| Advertising ID | Not used |
| Foreground services / special permissions | None (INTERNET only) |

## Apple: age rating questionnaire (2025 questionnaire)

All content descriptors **None** (violence, sexual content, profanity, horror, drugs/alcohol, mature themes, medical,
wellness, gambling, contests). Capabilities: **Unrestricted web access: No** (Lienzo has no browser; it fetches previews
of links the user adds, and links open in Safari / the default browser), User-generated content shared with others
**No**, Messaging **No**, Advertising **No**, Parental controls **No**, Age assurance **No**, Loot boxes **No**. Made for
Kids: **No**. Expected rating: **4+**. Risk: if App Review treats the inline YouTube player as unrestricted web content,
the answer becomes Yes and the rating rises to the top age band; keep the review note below.

## Categories

| Store | Primary | Secondary / tags |
| --- | --- | --- |
| App Store (iPad + Mac) | **Productivity** | **Education** |
| Google Play | **Productivity** | Tags: Whiteboard, Mind mapping, Note taking, Students, Organization (closest offered) |

## Apple: one listing for iPad + Mac (Universal Purchase), recommended

Same recommendation as Libreta: one record, iPadOS + macOS, buy once. **Blocker:** bundle IDs differ today
(`dev.lienzo.Lienzo` on Mac, `dev.lienzo.LienzoPad` on iPad, plus `dev.lienzo.LienzoPad.share`); unify before creating
the record. Description, promotional text and keywords are per platform: paste appstore/<locale>/ipad/* into the iPadOS version and appstore/<locale>/mac/* into the macOS version. Mac screenshots must be the only ones showing live agent edits.

## Mac App Store blockers (resolve before submitting the Mac build)

1. `ENABLE_APP_SANDBOX: NO` today; the Mac App Store requires App Sandbox (+ `com.apple.security.network.client` for
   previews and YouTube).
2. The listing promises the agents feature (CLI + MCP). With the sandbox the library moves into the app's container,
   so the CLI/MCP must reach it through an app group container (or be bundled in the app and installed from it). If the
   store build cannot offer this at launch, remove the "AI-NATIVE, IN THE OPEN" block in `appstore/en-US/mac/description.txt` (and its counterpart in `appstore/es-MX/mac/description.txt`), the promotional text's
   second sentence, keywords `ai,agent,mcp`, and screenshots `mac_01-agent-live.png` and `mac_02-undo-batch.png` of the Mac set (both locales),
   leaving `mac_03..05` (renumber them to `mac_01..03`). The iPad and Play agent panels go too, since they describe
   the same feature: `appstore/<locale>/screenshots/ipad13_04-ai.png` and `ipad13_03-activity.png` (both locales; the
   iPad set then has 3 shots, the App Store minimum), and on Play `04_ai.png` in `phoneScreenshots`,
   `sevenInchScreenshots` and `tenInchScreenshots` (both locales), plus the "AI agents, marked" bullet in the iPad
   descriptions and the matching bullet in the Play full descriptions.
3. Guideline 2.5.2 (no downloading code that changes features): the CLI is a separate tool by the same developer,
   documented on the website; nothing is executed by the app itself. Mention it in the review notes.

## Play blockers (resolve before the first Play upload)

1. **Target API level.** `android/app/build.gradle.kts` sets `targetSdk = 35`. Since 31 Aug 2026 new apps on Google Play
   must target Android 16 (API 36). Move `targetSdk`/`compileSdk` to 36, confirm the exact current requirement in Play
   Console → Policy and programs → Target API level, rebuild and re-test on an API 36 emulator.
2. Personal developer accounts need a closed test (12+ testers, 14 continuous days) before production access, and a
   payments profile to sell the app. Publish as paid from the first upload (free → paid is impossible on Play).

## Apple: App Review notes (paste into "Notes")

```
Lienzo is a local boards app. No account or sign-in; the developer runs no server. The interface is in
Spanish (the only localization today). The app uses the network only to fetch previews of links the user
adds (directly from those sites) and to play YouTube videos the user adds, in the youtube-nocookie embedded
player. It contains no web browser: links open in Safari.
On the Mac, optional AI agents (e.g. Claude Code) can read and edit the same local library through the
"lienzo" command-line tool / MCP server; changes appear highlighted in purple with "Deshacer todo" (Undo all).
Spanish labels: "Tableros" (Boards), "Nueva tarjeta" (New card), "Actividad" (Activity), "Deshacer lote"
(Undo batch), "Ver cambios" (See changes), "Actualizar vista previa" (Refresh preview), "Guardar en Lienzo"
(Save to Lienzo, iPad share extension).
The iPad and Mac builds are one App Store record (Universal Purchase, same bundle ID dev.lienzo.Lienzo).
To try it without an agent, use the app alone: every feature works without it.
Source code (MIT): github.com/cnexans/mochila.
```

## URLs and contact (fill in `../config.json`)

- Privacy policy URL: required. Suggested `<site>/lienzo/privacy` and `<site>/es/lienzo/privacidad`.
- Support URL (Apple, required), marketing URL (optional), Play contact email (required).
- Copyright (Apple): `© 2026 Carlos Nexans`.

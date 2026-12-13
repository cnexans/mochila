# Libreta privacy policy

_Effective date: [DATE OF FIRST RELEASE]_ · _Last updated: [DATE]_

Libreta is a notebook app for macOS, iPadOS and Android made by Carlos Nexans as part of Mochila, a collection of
open-source apps for students. This policy covers the Libreta apps distributed through the App Store and Google Play.

## The short version

**Libreta does not collect any data about you.** There is no account, no sign-in, no analytics, no advertising, no
tracking and no server of ours. Your notebooks never leave your device unless you send them somewhere yourself.

## What stays on your device

Everything you create in Libreta (notebooks, pages, handwriting, typed text, formulas, images, imported PDFs, covers,
folders and settings) is stored only on your device, in a local database inside the app's storage. We have no copy and
no way to see it.

- Deleting the app deletes its library. On Android the app opts out of Android's automatic app backup, so nothing is
  copied to a backup service by the app. On Apple devices, your system backups (for example an iCloud backup of your
  iPad, or Time Machine on your Mac) may include the app's data, according to your own system settings; Libreta does
  not upload anything itself.
- Search, PDF text extraction and LaTeX typesetting run entirely on your device.

## Handwriting to text

"Handwriting to text" turns your handwriting into typed text on your device:

- **On Mac and iPad** it uses Apple's Vision framework, which runs on the device. Libreta sends nothing anywhere.
- **On Android** it uses Google ML Kit Digital Ink Recognition, which also runs on the device. It needs a Spanish
  handwriting model (about 20 MB). The first time you use the feature, Libreta asks for your permission before
  downloading it; the download happens once, from Google's servers. Like any download, it reveals technical
  information needed to deliver the file (such as your IP address and device type) to Google, which handles it under
  [Google's Privacy Policy](https://policies.google.com/privacy). After that, recognition works offline. Your
  handwriting is never sent. ML Kit's usage-statistics reporting is turned off in Libreta. This download is the only
  time the Android app uses the network; the Mac and iPad apps never use the network.

## Photos, camera and files

When you add a photo, take a picture or import a PDF, the image or file is stored inside your notebook on your device.
On iPad, Libreta asks for camera access only when you choose to take a photo. On Android, photos are taken by your
camera app and picked with the system photo picker, so Libreta needs no camera or storage permission.

## Sharing and exporting

When you export a notebook (as `.libreta`, PDF, PNG or JPEG) and share it, the file goes only where you send it (for
example AirDrop, Files, a messaging app or email). What happens to it there is governed by that service.

## Children

Libreta collects no personal information from anyone, including children.

## Open source

Libreta's source code is public under the MIT license, so anyone can check these statements:
[github.com/cnexans/mochila](https://github.com/cnexans/mochila).

## Changes

If this policy changes, the new version will be published at this address with a new "Last updated" date. Because
Libreta collects nothing, changes would only describe new features.

## Contact

Carlos Nexans · [CONTACT EMAIL] · [SUPPORT URL]

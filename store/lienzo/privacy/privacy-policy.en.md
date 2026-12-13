# Lienzo privacy policy

_Effective date: [DATE OF FIRST RELEASE]_ · _Last updated: [DATE]_

Lienzo is a visual boards app for macOS, iPadOS and Android made by Carlos Nexans as part of Mochila, a collection of
open-source apps for students. This policy covers the Lienzo apps distributed through the App Store and Google Play.

## The short version

**Lienzo does not collect any data about you.** There is no account, no sign-in, no analytics, no advertising, no
tracking and no server of ours. Your boards stay on your device. Lienzo only talks to the internet to fetch the links,
images and videos that you add to a board, and it talks to those sites directly.

## What stays on your device

Everything you create in Lienzo (boards, cards, notes, links and their previews, images, arrows, the history of
changes and your settings) is stored only on your device, in a local database inside the app's storage. We have no copy
and no way to see it.

- Deleting the app deletes its library. On Android the app opts out of Android's automatic app backup. On Apple
  devices, your system backups (for example an iCloud backup of your iPad, or Time Machine on your Mac) may include
  the app's data, according to your own system settings; Lienzo does not upload anything itself.
- Search runs on your device.

## Link previews, images and YouTube videos

When you add a link (by pasting it, dropping it, sharing it to Lienzo, or when an agent you connected adds one), Lienzo
fetches a preview: the page's title, summary, image and icon. When you add an image by its web address, Lienzo
downloads it. To do this, your device connects **directly to the website of that link** (and to the addresses that
page points to for its image or icon). As with any web request, that site receives your IP address, the address
requested and a browser identifier that names Lienzo. No data goes through a server of ours, and Lienzo sends no
information about you or your boards with these requests.

- Previews and images are saved inside your board, so they keep working offline. "Refresh preview" asks the site
  again.
- For YouTube links, Lienzo asks YouTube (youtube.com and its image server ytimg.com) for the video's title, channel
  and thumbnail. When you press play, the video plays in YouTube's embedded player (from youtube-nocookie.com, the
  privacy-enhanced mode), and YouTube's [privacy policy](https://policies.google.com/privacy) applies to that
  playback. "Open in YouTube" leaves Lienzo for the YouTube app or your browser.
- Opening a board that someone else exported never makes Lienzo contact devices on your local network.
- Lienzo uses the network for nothing else.

## AI agents (Mac)

On the Mac, AI agents that you choose to connect (for example Claude Code) can read and edit your Lienzo library through
the `lienzo` command-line tool or its MCP server. Both run locally on your Mac; Lienzo sends nothing to any AI service.
An agent you connect is a separate program: what it reads from your boards may be sent to its provider under that
provider's terms, so connect only agents you trust. In each board you decide whether agents can edit freely, must ask
for confirmation before each batch, or can only read. Every agent change is labeled and can be undone. The iPad and
Android apps have no agent connection; boards imported from a Mac keep the label of the cards an agent wrote.

## Save to Lienzo, photos and files

"Save to Lienzo" (the share extension on iPad and the share target on Android) passes the page, text or image you
share to the app on your device. Images you add are stored inside your board.

## Sharing and exporting

When you export a board as a `.lienzo` file (or Markdown) and share it, the file goes only where you send it (for
example AirDrop, Files, Quick Share, a messaging app or email). What happens to it there is governed by that service.

## Children

Lienzo collects no personal information from anyone, including children.

## Open source

Lienzo's source code is public under the MIT license, so anyone can check these statements:
[github.com/cnexans/mochila](https://github.com/cnexans/mochila).

## Changes

If this policy changes, the new version will be published at this address with a new "Last updated" date.

## Contact

Carlos Nexans · [CONTACT EMAIL] · [SUPPORT URL]

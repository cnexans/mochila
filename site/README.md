# Mochila website

The landing page for [Mochila](https://github.com/cnexans/mochila). It's a static site built with [Astro](https://astro.build), with English at `/` and Spanish at `/es/`.

## Run it

```sh
cd site
npm install
npm run dev       # http://localhost:4391 while you work on it
npm run build     # writes the static site to dist/
npm run preview   # serves dist/ at http://localhost:4391
```

The output in `dist/` is plain HTML, CSS and a small script, so any static host can serve it. The built site makes no third-party requests: fonts, images and icons all ship with it, and it has no analytics.

## Where to change things

| What | Where |
| --- | --- |
| **Store, payment and donation links** | `src/config.ts`. Every value starts empty, which shows a "coming soon" state. Once a value is filled in, the button becomes a real link. The "Pay once" ticket uses `links.store.libretaMac` for now; point it wherever the purchase page ends up. |
| GitHub and license links, canonical domain | `src/config.ts` (`links`, `site`) and `astro.config.mjs` (`site`) |
| All copy, in both languages | `src/i18n.ts` (a single dictionary: `en` and `es`) |
| Page structure | `src/components/Page.astro` (shared by `src/pages/index.astro` and `src/pages/es/index.astro`) |
| Styles | `src/styles.css` |
| Interactive ink sheet, scroll reveals, copy button | `src/scripts/main.ts` (no dependencies) |
| Device frames (CSS) | `src/components/Device.astro` |

## Screenshots

Real product screenshots go in `public/shots/`, and `public/shots/manifest.json` lists them (`{ "shots": [{ "file", "app", "platform", ... }] }`). At build time `src/shots.ts` reads the manifest and picks a shot for each slot by file name, falling back to app and device. If no shot is found, the device frame shows a neutral placeholder. Notebook covers come from `public/shots/covers/`. Smaller copies for `srcset` live in `public/img/r/<name>-800.webp` and `<name>-1400.webp`; regenerate them when a shot changes. Without them the frame uses the original file.

## Icons and social image

- `public/favicon.svg` is the source icon. `favicon-32.png`, `apple-touch-icon.png` and `icon-512.png` are exported from it.
- `public/og.png` and `public/og-es.png` are the 1200×630 social cards.

## Fonts

Every font is self-hosted from `public/fonts/` under the SIL Open Font License (the license texts sit next to the files): Anybody (display), Instrument Serif (italic accents), Schibsted Grotesk (body) and JetBrains Mono (labels).

## Accessibility and motion

- The ink sheet is decorative (`role="img"` with a label). On touch screens only the lower part of the sheet takes ink, so the page still scrolls.
- With `prefers-reduced-motion`, animations and the cover marquee are switched off.
- Without JavaScript, everything is visible and the backpack is shown open.

## Production

Vercel builds `cnexans/mochila` on merges into `main`. Set the project root to
`site` and allow source files outside that directory. The two privacy pages
import Markdown from `store/lecturas/privacy`. Run `npm ci && npm run build`
inside `site` to check the same static output locally.

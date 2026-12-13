// Renders every store graphic at exact pixel sizes with headless Chrome.
// Usage (from store/):  node templates/render.mjs [app] [store] [locale-key en|es] [panelIndex]
// Then:                 python3 templates/gallery.py   (checks sizes/alpha, writes index.html)
// Needs playwright-core: `npm i` in store/ (package.json), or any playwright-core on the module path.
import { createRequire } from 'node:module';
import { execSync } from 'node:child_process';
import { mkdirSync, existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { SETS, APPS, LOCALES, DEVICES, FEATURE } from './campaign.mjs';

const require = createRequire(import.meta.url);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const STORE = path.resolve(HERE, '..');
const APPS_ROOT = path.resolve(STORE, '..');
let pw;
for (const p of [path.join(STORE, 'node_modules/playwright-core'), path.join(APPS_ROOT, 'site/node_modules/playwright-core'), 'playwright-core']) {
  try { pw = require(p); break; } catch {}
}
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const [fApp, fStore, fLoc, fIdx] = process.argv.slice(2);

const dims = f => { const o = execSync(`sips -g pixelWidth -g pixelHeight "${f}"`).toString(); return { w: +o.match(/pixelWidth: (\d+)/)[1], h: +o.match(/pixelHeight: (\d+)/)[1] }; };
const url = f => pathToFileURL(f).href;
// Chrome applies EXIF orientation to file:// images even with image-orientation:none (cross-origin rule), and the
// iPad landscape captures carry an orientation tag although their pixels are already upright. Strip metadata into
// a cache so the template sees the pixels as they are.
const CACHE = path.join(HERE, '.cache');
mkdirSync(CACHE, { recursive: true });
function clean(raw) {
  const out = path.join(CACHE, path.relative(STORE, raw).replace(/[\\/]/g, '__'));
  if (!existsSync(out)) {
    if (raw.includes(`${path.sep}raw${path.sep}android${path.sep}`)) execSync(`python3 -I "${path.join(HERE, 'statusbar.py')}" "${raw}" "${out}"`);
    else execSync(`python3 -I -c "import sys; from PIL import Image; im=Image.open(sys.argv[1]); im.convert('RGB').save(sys.argv[2])" "${raw}" "${out}"`);
  }
  return out;
}

// geometry per layout/device (design px)
const GEO = {
  'ipad13/portrait': { capX: 84, capY: 78, capW: 860, gap: 46, bleed: 34, maxSW: 760, shift: 34, loupeEdge: 30, stickyEdge: 26, stickyW: 230,
    tokens: { hs: '90px', ss: '26px', kick: '15px', st: '31px', stMax: '7.2em', ruleGap: '34px', marginX: '46px' }, heroTokens: { hs: '104px' },
    frame: { kind: 'ipad', bezel: 20, screenR: 30 } },
  'ipad13/side': { capX: 84, capW: 400, gap: 56, right: 56, vpad: 74, capMinY: 80, capAt: 0.02, stickyRight: 26,
    tokens: { hs: '70px', ss: '24px', kick: '15px', st: '30px', stMax: '7em', subMax: '20ch', ruleGap: '34px', marginX: '46px' }, heroTokens: { hs: '76px' },
    frame: { kind: 'ipad', bezel: 20, screenR: 26 } },
  'ipad13/top': { capX: 84, capY: 70, capW: 1220, gap: 40, bleed: 26, maxSW: 1010, shift: 0, loupeEdge: 30, stickyEdge: 30, stickyW: 230, lockupTR: true,
    tokens: { hs: '66px', ss: '24px', kick: '15px', st: '30px', stMax: '7em', subMax: '60ch', subGap: '18px', ruleGap: '34px', marginX: '46px', lk: '30px' }, heroTokens: { hs: '66px' },
    frame: { kind: 'ipad', bezel: 20, screenR: 26 } },
  'tablet/top': { capX: 64, capY: 44, capW: 1150, gap: 26, bleed: 60, maxSW: 1000, shift: 0, loupeEdge: 22, stickyEdge: 22, stickyW: 190, lockupTR: true,
    tokens: { hs: '50px', ss: '19px', kick: '12px', kickGap: '16px', subGap: '14px', st: '22px', stMax: '7em', subMax: '70ch', lp: '9px', lcap: '10px', tw: '80px', th: '26px', scribW: '4.5px', lk: '22px', lkGap: '0px', stp: '19px', ruleGap: '28px', marginX: '30px' },
    heroTokens: { hs: '50px' },
    frame: { kind: 'tablet', bezel: 15, screenR: 14 } },
  // Mac: copy column ~34% of the width (headlines on 2 lines); the whole window fits with >=40 design px (80 px) margin
  'mac/side': { capX: 58, capW: 340, gap: 36, right: 30, vpad: 50, capMinY: 70, capAt: 0, dy: -36, stickyRight: 40, stickyBelow: true, loupeBelow: true, loupeOut: 70,
    tokens: { hs: '64px', ss: '20px', kick: '14px', st: '25px', stMax: '9em', subMax: '24ch' }, heroTokens: { hs: '66px' },
    frame: { kind: 'mac', bezel: 0, screenR: 12 } },
  'phone/phone': { capX: 52, capY: 60, capW: 620, gap: 36, bleed: -44, maxSW: 470, shift: 74, loupeEdge: 18, stickyEdge: 16, stickyW: 210,
    tokens: { hs: '64px', ss: '21px', kick: '12px', kickGap: '16px', subGap: '16px', st: '24px', stMax: '7.4em', lp: '9px', lcap: '10px', tw: '80px', th: '26px', scribW: '4.5px', lk: '24px', lkGap: '22px', stp: '18px', ruleGap: '30px', marginX: '30px' },
    heroTokens: { hs: '70px' },
    frame: { kind: 'phone', bezel: 11, screenR: 38, hole: 15, holeTop: 16 } },
  'tablet/side': { capX: 56, capW: 420, gap: 40, right: 36, vpad: 54, capMinY: 56, capAt: 0.02, stickyRight: 18, loupeBelow: true, loupeOut: 30,
    tokens: { hs: '84px', ss: '24px', kick: '12px', kickGap: '16px', subGap: '16px', st: '23px', stMax: '7em', subMax: '20ch', lp: '9px', lcap: '10px', tw: '80px', th: '26px', scribW: '4.5px', lk: '22px', lkGap: '22px', stp: '18px', ruleGap: '28px', marginX: '30px' },
    heroTokens: { hs: '88px' },
    frame: { kind: 'tablet', bezel: 15, screenR: 14 } },
  'feature/feature': { capX: 52, capY: 96, capW: 500, colMax: 500, cardX: 470, cardY: 58, cardW: 640, cardRot: -4, stickyX: 64, stickyY: 384,
    tokens: { hs: '80px', ss: '19px', kick: '12px', lk: '30px', lkGap: '26px', subGap: '16px', tw: '80px', th: '26px', scribW: '4.5px', ruleGap: '30px', marginX: '30px' },
    frame: { kind: 'none', bezel: 0, screenR: 0 } },
};

function outPath(set, locKey, idx, p, variant) {
  const loc = LOCALES[set.store][locKey];
  const n = String(idx + 1).padStart(2, '0');
  if (set.store === 'appstore') return path.join(STORE, set.app, 'appstore', loc, 'screenshots', `${set.device}_${n}-${p.id.replace(/^\d+-/, '')}.png`);
  const folder = set.device === 'phone' ? 'phoneScreenshots' : variant === '7' ? 'sevenInchScreenshots' : 'tenInchScreenshots';
  return path.join(STORE, set.app, 'playstore', loc, 'images', folder, `${n}_${p.id.replace(/^\d+-/, '')}.png`);
}

const browser = await pw.chromium.launch({ executablePath: CHROME, headless: true });
const ctxs = {};
async function pageFor(W, H, dsf) {
  const k = `${W}x${H}@${dsf}`;
  if (!ctxs[k]) ctxs[k] = await (await browser.newContext({ viewport: { width: W, height: H }, deviceScaleFactor: dsf })).newPage();
  return ctxs[k];
}
async function shoot(spec, file, dsf) {
  const page = await pageFor(spec.W, spec.H, dsf);
  await page.goto(url(path.join(HERE, 'panel.html')) + '#' + encodeURIComponent(JSON.stringify(spec)));
  await page.reload(); // hash-only navigation does not re-run scripts
  await page.waitForSelector('body[data-ready="1"]', { timeout: 20000 });
  await page.waitForTimeout(250);
  const overlap = await page.evaluate(() => document.body.dataset.overlap || '');
  if (overlap) { FAILS.push(`${path.relative(STORE, file)}: ${overlap}`); console.error('OVERLAP', path.relative(STORE, file), overlap); }
  mkdirSync(path.dirname(file), { recursive: true });
  await page.screenshot({ path: file, type: 'png' });
  console.log('wrote', path.relative(STORE, file));
}

const FAILS = [];
const COUNT_LABEL = { en: (i, n) => `${String(i + 1).padStart(2, '0')} / ${String(n).padStart(2, '0')}`, es: (i, n) => `${String(i + 1).padStart(2, '0')} / ${String(n).padStart(2, '0')}` };

for (const set of SETS) {
  if (fApp && fApp !== set.app) continue;
  if (fStore && fStore !== set.store && fStore !== set.device) continue;
  const g = GEO[`${set.device}/${set.layout}`];
  const size = DEVICES[set.device][set.layout];
  const app = APPS[set.app];
  for (const locKey of ['en', 'es']) {
    if (fLoc && fLoc !== locKey) continue;
    for (const [i, p] of set.panels.entries()) {
      if (fIdx && +fIdx !== i + 1) continue;
      const raw0 = path.join(STORE, set.app, p.shot);
      if (!existsSync(raw0)) { console.warn('MISSING raw', raw0); continue; }
      const raw = clean(raw0); const d = dims(raw);
      const pick = v => (v && typeof v === 'object' && !Array.isArray(v) && ('en' in v)) ? v[locKey] : v;
      const spec = {
        W: size.W, H: size.H, lang: locKey, layout: set.layout, dark: !!p.dark, hero: !!p.hero, side: p.side || 'r',
        icon: url(path.join(APPS_ROOT, app.icon)), appName: app.name, by: app.by[locKey],
        kicker: pick(p.kicker), count: COUNT_LABEL[locKey](i, set.panels.length),
        headline: pick(p.h), sub: pick(p.s),
        shot: { src: url(raw), w: d.w, h: d.h },
        frame: g.frame, geo: g, tokens: { ...g.tokens, ...(p.hero ? g.heroTokens : {}), ...(p.tokens || {}) },
        stickyTop: !!set.stickyTop,
        ribbon: { n: set.panels.length, i, seed: set.seed, w: set.layout === 'phone' || set.device === 'tablet' ? 4.5 : 6, band: set.layout === 'portrait' || set.layout === 'phone' ? [.6, .97] : [.55, .97] },
        loupe: p.loupe ? { ...p.loupe, label: pick(p.loupe.label), zoomLabel: '' } : null,
        sticky: p.sticky ? { ...p.sticky, text: pick(p.sticky.text) } : null,
        stamp: p.stamp ? { lines: pick(p.stamp), at: p.stampAt } : null, devW: p.devW || null,
      };
      if (set.device === 'tablet') {
        await shoot(spec, outPath(set, locKey, i, p, '10'), 2);
        await shoot(spec, outPath(set, locKey, i, p, '7'), 1.5);
      } else {
        await shoot(spec, outPath(set, locKey, i, p), size.dsf);
      }
    }
  }
}

// Play feature graphic (1024x500) per app/locale
if (!fStore || fStore === 'feature') {
  for (const appKey of Object.keys(FEATURE)) {
    if (fApp && fApp !== appKey) continue;
    const F = FEATURE[appKey], app = APPS[appKey], g = GEO['feature/feature'];
    for (const locKey of ['en', 'es']) {
      if (fLoc && fLoc !== locKey) continue;
      const raw = clean(path.join(STORE, appKey, F.shot)); const d = dims(raw);
      const spec = { W: 1024, H: 500, lang: locKey, layout: 'feature', hero: true, icon: url(path.join(APPS_ROOT, app.icon)), appName: app.name, by: app.by[locKey],
        kicker: F.kicker[locKey], count: '',
        headline: F.h[locKey], sub: F.s ? F.s[locKey] : '', cards: F.cards || null, sticky: F.sticky ? { ...F.sticky, text: F.sticky.text[locKey] } : null, shot: { src: url(raw), w: d.w, h: d.h }, crop: F.crop || null, frame: g.frame, geo: g, tokens: g.tokens,
        ribbon: { n: 1, i: 0, seed: appKey === 'libreta' ? 7 : 9, w: 4, band: [.78, .96] } };
      await shoot(spec, path.join(STORE, appKey, 'playstore', LOCALES.playstore[locKey], 'images', 'featureGraphic.png'), 1);
    }
  }
}
await browser.close();
if (FAILS.length) { console.error(`\n${FAILS.length} layout overlap(s):\n` + FAILS.join('\n')); process.exit(1); }
console.log('layout check: no overlaps');

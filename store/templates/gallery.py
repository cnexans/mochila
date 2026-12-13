"""Checks every composed store graphic (size, alpha) and writes ../index.html (contact sheet). Run from store/."""
import glob, html, os
from PIL import Image
EXPECT = {'screenshots': [(2064, 2752), (2752, 2064)], 'mac': [(2880, 1800)], 'phoneScreenshots': [(1440, 2560)],
          'sevenInchScreenshots': [(1920, 1080)], 'tenInchScreenshots': [(2560, 1440)]}
rows, bad = [], []
LECTURAS = dict(EXPECT, phoneScreenshots=[(1080, 1920)], sevenInchScreenshots=[(1200, 1920)], tenInchScreenshots=[(1600, 2560)])
for app in ['libreta', 'lienzo', 'lecturas']:
    sizes = LECTURAS if app == 'lecturas' else EXPECT
    for store, locs in [('appstore', ['en-US', 'es-MX']), ('playstore', ['en-US', 'es-419'])]:
        for loc in locs:
            base = f'{app}/{store}/{loc}'
            groups = [('screenshots', sorted(glob.glob(f'{base}/screenshots/ipad13_*.png'))), ('mac', sorted(glob.glob(f'{base}/screenshots/mac_*.png')))] if store == 'appstore' else [
                (g, sorted(glob.glob(f'{base}/images/{g}/*.png'))) for g in ['phoneScreenshots', 'sevenInchScreenshots', 'tenInchScreenshots']] + [
                ('featureGraphic', [f'{base}/images/featureGraphic.png']), ('icon', [f'{base}/images/icon.png'])]
            for g, files in groups:
                items = []
                minimum = 3 if g == 'screenshots' else 2 if g.endswith('Screenshots') else 1
                if len(files) < minimum: bad.append((base, g, 'too few graphics'))
                for f in files:
                    im = Image.open(f); sz = im.size; alpha = im.mode in ('RGBA', 'LA', 'P')
                    ok = (sz in sizes[g]) if g in EXPECT else (sz == (1024, 500) and not alpha) if g == 'featureGraphic' else sz == (512, 512)
                    if g in EXPECT and alpha: ok = False
                    if not ok: bad.append((f, sz, im.mode))
                    items.append((f, sz, im.mode, ok))
                rows.append((app, store, loc, g, items))
for b in bad: print('BAD', *b)
print('checked', sum(len(r[4]) for r in rows), 'files;', len(bad), 'problems')

LABEL = {'screenshots': 'iPad 13-inch', 'mac': 'Mac · 2880×1800', 'phoneScreenshots': 'Phone · 1440×2560', 'sevenInchScreenshots': '7-inch tablet · 1920×1080',
         'tenInchScreenshots': '10-inch tablet · 2560×1440', 'featureGraphic': 'Feature graphic · 1024×500', 'icon': 'Icon · 512×512'}
out = ['''<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Mochila · store assets</title>
<style>
@font-face{font-family:Anybody;src:url(templates/fonts/anybody-var.woff2);font-weight:100 900;font-stretch:50% 150%}
@font-face{font-family:IS;src:url(templates/fonts/instrument-serif-italic.woff2);font-style:italic}
@font-face{font-family:SG;src:url(templates/fonts/schibsted-grotesk-latin-wght-normal.woff2);font-weight:400 900}
@font-face{font-family:JBM;src:url(templates/fonts/jetbrains-mono-var.woff2);font-weight:100 800}
body{margin:0;background:#f1ebdf;color:#1b1a17;font:16px/1.5 SG,system-ui;padding:48px 56px 120px}
h1{font:800 84px/.9 Anybody;font-stretch:112%;letter-spacing:-.035em;margin:0 0 12px}
h1 em{font:italic 400 1.08em IS;color:#2433ff}
h2{font:800 48px/1 Anybody;font-stretch:118%;margin:72px 0 6px;border-top:2px solid #1b1a17;padding-top:18px}
h3{font:600 13px/1 JBM;letter-spacing:.14em;text-transform:uppercase;color:#1a26d6;margin:28px 0 10px}
.k{font:500 13px JBM;color:#4a463e}
.row{display:grid;grid-template-columns:repeat(auto-fill,var(--w,225px));gap:18px 14px;padding-bottom:8px;align-items:start}
.row a{display:block;min-width:0;width:var(--w,225px);text-decoration:none;color:inherit}
.row img{display:block;width:100%;height:auto;border-radius:6px;box-shadow:0 14px 26px -16px rgba(60,45,20,.5)}
.row.icon img{border-radius:24px}
.row span{display:block;font:500 11px JBM;color:#4a463e;margin-top:6px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;max-width:100%}
.bad{outline:4px solid #e25454}
.note{max-width:70ch;color:#4a463e}
.listing{display:flex;gap:18px;align-items:flex-start;background:#fbf8f1;border-radius:14px;padding:16px 20px;margin:34px 0 4px;box-shadow:0 10px 24px -18px rgba(60,45,20,.45);max-width:1100px}
.listing img{width:84px;height:84px;border-radius:20px;flex:none}
.listing b{font:800 26px/1.1 Anybody;font-stretch:110%;display:block}
.listing i{display:block;color:#4a463e;margin:2px 0 6px}
.listing p{margin:0;font-size:14px;max-width:90ch}
.listing .k{display:block;margin-bottom:4px}
</style></head><body>
<h1>Mochila · <em>store assets</em></h1>
<p class="note">Every composed graphic for Libreta, Lienzo and Lecturas, both stores, both locales. Click any image for full size.
Screenshots frame real captures of the apps (UI in Spanish); see README.md for what goes where and the manual steps left. App Store rows: iPad 13-inch and Mac (2880×1800); Play rows: phone, 7- and 10-inch tablets, feature graphic, icon.</p>''']
cur = None
for app, store, loc, g, items in rows:
    if not items: continue
    if (app) != cur:
        cur = app; out.append(f'<h2>{app.capitalize()}</h2>')
    if g in ('screenshots', 'phoneScreenshots'):
        base = f'{app}/{store}/{loc}'
        rd = lambda f: open(f, encoding='utf-8').read().strip() if os.path.exists(f) else ''
        if store == 'appstore':
            name, sub, promo = rd(f'{base}/ipad/name.txt'), rd(f'{base}/ipad/subtitle.txt'), rd(f'{base}/ipad/promotional_text.txt')
        else:
            name, sub, promo = rd(f'{base}/title.txt'), rd(f'{base}/short_description.txt'), ''
        icon = f'{app}/playstore/en-US/images/icon.png'
        out.append(f'<div class="listing"><img src="{html.escape(icon)}" alt=""><div><span class="k">{"App Store" if store=="appstore" else "Google Play"} listing · {loc}</span><b>{html.escape(name)}</b><i>{html.escape(sub)}</i>' + (f'<p>{html.escape(promo)}</p>' if promo else '') + '</div></div>')
    cls = 'row icon' if g == 'icon' else 'row small' if g in ('featureGraphic',) else 'row'
    W = {'screenshots': 225, 'mac': 480, 'phoneScreenshots': 169, 'sevenInchScreenshots': 533, 'tenInchScreenshots': 533, 'featureGraphic': 410, 'icon': 128}[g]
    label = LABEL[g].split(" · ")[0]
    out.append(f'<h3>{"App Store" if store=="appstore" else "Google Play"} · {loc} · {label} <span class="k">({len(items)})</span></h3><div class="{cls}" style="--w:{W}px">')
    for f, sz, mode, ok in items:
        out.append(f'<a href="{html.escape(f)}" target="_blank"><img loading="lazy" src="{html.escape(f)}" class="{"" if ok else "bad"}" alt=""><span title="{html.escape(os.path.basename(f))}">{html.escape(os.path.basename(f))} · {sz[0]}×{sz[1]}</span></a>')
    out.append('</div>')
out.append('</body></html>')
open('index.html', 'w').write('\n'.join(out))
print('wrote index.html')

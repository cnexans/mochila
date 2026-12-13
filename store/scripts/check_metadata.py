#!/usr/bin/env python3
"""Check every store text field against its limit and rules; print a table and (with --readme) write it
into store/README.md between the <!-- metadata-lengths:start/end --> markers.

Usage:  python3 store/scripts/check_metadata.py [--readme]
Exit code 1 if any field is over its limit or breaks a rule.

Limits (Apple App Store Connect / Google Play Console, checked 2026-12):
  Apple: name 30, subtitle 30, promotional text 170, description 4000, keywords 100 (bytes, UTF-8),
         what's new 4000 (kept as release_notes.next.txt: App Store Connect has no What's New on a first version).
  Play:  title 30, short description 80, full description 4000, release notes 500 per language.
Counts are Unicode characters (what both consoles count), except Apple keywords: counted in UTF-8 bytes
to be safe (accented letters count 2), the stricter reading.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APPS = ["libreta", "lienzo", "lecturas"]
APPLE = {"name.txt": 30, "subtitle.txt": 30, "promotional_text.txt": 170, "description.txt": 4000,
         "keywords.txt": 100, "release_notes.next.txt": 4000}
PLAY = {"title.txt": 30, "short_description.txt": 80, "full_description.txt": 4000, "changelogs/1.txt": 500}

# Words that must not appear in store copy (pricing / ranking claims, other platforms).
BANNED_EN = [r"\bfree\b", r"\bsale\b", r"\bdiscount\b", r"#1\b", r"\bbest\b", r"\btop\b", r"\$\d", r"\bprice\b"]
BANNED_ES = [r"\bgratis\b", r"\bgratuit", r"\boferta\b", r"\bdescuento\b", r"#1\b", r"\bla mejor\b", r"\bel mejor\b",
             r"\$\d", r"\bprecio\b"]  # "sale" is a Spanish verb ("leaves"), so it is only banned in English
BANNED_APPLE = [r"\bandroid\b", r"\bs pen\b", r"\bgoogle play\b", r"\bml kit\b", r"\bgalaxy\b", r"\bsamsung\b"]
BANNED_PLAY = [r"\bapple\b", r"\bipad\b", r"\bmac\b", r"\bmacos\b", r"\bios\b", r"\bapple pencil\b", r"\bsafari\b",
               r"\bairdrop\b", r"\bapp store\b", r"\bvision\b"]


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read().rstrip("\n")


def check_file(path, limit, store, field, lang):
    text = read(path)
    problems = []
    n = len(text.encode("utf-8")) if field == "keywords.txt" else len(text)
    if n > limit:
        problems.append(f"over limit ({n} > {limit})")
    if not text.strip():
        problems.append("empty")
    low = text.lower()
    for pat in (BANNED_EN if lang == "en" else BANNED_ES) + (BANNED_APPLE if store == "appstore" else BANNED_PLAY):
        if re.search(pat, low):
            problems.append(f"banned word /{pat}/")
    if store == "appstore":
        # Apple trademarks are written exactly as Apple lists them, even in all-caps headings; never a bare "Pencil"
        for pat, why in [(r"IPAD|IPADOS", "write 'iPad' (Apple trademark casing)"), (r"(?<!Apple )(?<!APPLE )\bPencil\b", "write 'Apple Pencil', not bare 'Pencil'")]:
            if re.search(pat, text):
                problems.append(why)
    if field == "keywords.txt":
        if re.search(r",\s", text) or text != text.strip():
            problems.append("spaces after commas waste keyword bytes")
        kws = [k for k in text.split(",") if k]
        if len(kws) != len(set(kws)):
            problems.append("repeated keyword")
        # Apple already indexes the words of the name and subtitle: a keyword that repeats one wastes bytes.
        d = os.path.dirname(path)
        indexed = set()
        for fn in ("name.txt", "subtitle.txt"):
            for cand in (os.path.join(d, fn), os.path.join(os.path.dirname(d), fn)):
                if os.path.exists(cand):
                    indexed |= set(re.findall(r"\w+", read(cand).lower()))
                    break
        stop = {"and", "the", "for", "with", "con", "para", "los", "las", "del", "por", "una", "que"}
        indexed = {w for w in indexed if len(w) > 2 and w not in stop}
        dup = [k for k in low.split(",") if any(w in indexed for w in re.findall(r"\w+", k))]
        if dup:
            problems.append("keywords repeat name/subtitle words: " + ", ".join(dup))
        app_name = next((a for a in APPS if f"{os.sep}{a}{os.sep}" in path), "")
        if app_name and app_name in low:
            problems.append("keywords repeat the app name")
    if store == "playstore" and re.search(r"<(?!/?(b|i|u|br)\b)[a-z]", low):
        problems.append("HTML beyond <b><i><u><br>")
    return n, problems


def main():
    rows, bad = [], 0
    for app in APPS:
        for store, fields in (("appstore", APPLE), ("playstore", PLAY)):
            base = os.path.join(ROOT, app, store)
            if not os.path.isdir(base):
                continue
            locs = []
            for loc in sorted(os.listdir(base)):
                if not os.path.isdir(os.path.join(base, loc)):
                    continue
                # Apple: one metadata folder per platform version (ipad/, mac/); Play: the locale folder itself
                locs += [f"{loc}/{k}" for k in ("ipad", "mac")] if store == "appstore" else [loc]
            for loc in locs:
                for field, limit in fields.items():
                    p = os.path.join(base, loc, field)
                    if not os.path.exists(p):
                        rows.append((app, store, loc, field, "-", limit, "MISSING"))
                        bad += 1
                        continue
                    n, probs = check_file(p, limit, store, field, loc[:2])
                    bad += bool(probs)
                    rows.append((app, store, loc, field, n, limit, "; ".join(probs) or "ok"))
        # captions
        cp = os.path.join(ROOT, app, "captions.json")
        if os.path.exists(cp):
            data = json.load(open(cp, encoding="utf-8"))
            for plat, shots in data["platforms"].items():
                store = "playstore" if plat.startswith("android") else "appstore"
                for s in shots:
                    for lang in ("en", "es"):
                        h = s[lang]["headline"]
                        words = len(h.split())
                        probs = []
                        if words > 6:
                            probs.append(f"headline {words} words > 6")
                        low = (h + " " + s[lang]["subline"]).lower()
                        for pat in (BANNED_EN if lang == "en" else BANNED_ES) + (BANNED_APPLE if store == "appstore" else BANNED_PLAY):
                            if re.search(pat, low):
                                probs.append(f"banned /{pat}/")
                        if probs:
                            bad += 1
                            rows.append((app, f"captions:{plat}", lang, s["id"], words, 6, "; ".join(probs)))
                # store limits: App Store iPad 3-10, Mac 1-10; Google Play 2-8 per device class
                lo, hi = {"mac": (1, 10), "ipad": (3, 10)}.get(plat, (2, 8))
                if not lo <= len(shots) <= hi:
                    bad += 1
                    rows.append((app, f"captions:{plat}", "-", "count", len(shots), hi, f"need {lo}-{hi} shots"))

    lines = ["| App | Store | Locale | Field | Count | Limit | Check |", "| --- | --- | --- | --- | ---: | ---: | --- |"]
    for r in rows:
        lines.append("| " + " | ".join(str(x) for x in r) + " |")
    table = "\n".join(lines)
    print(table)
    print(f"\n{'ALL OK' if not bad else str(bad) + ' PROBLEM(S)'}")

    if "--readme" in sys.argv:
        readme = os.path.join(ROOT, "README.md")
        block = ("<!-- metadata-lengths:start -->\n"
                 "Generated by `python3 scripts/check_metadata.py --readme` (Apple keywords counted in UTF-8 bytes; "
                 "everything else in characters). Captions are listed only when they break a rule.\n\n"
                 + table + f"\n\nResult: **{'all fields within limits and rules' if not bad else str(bad) + ' problem(s)'}**.\n"
                 "<!-- metadata-lengths:end -->")
        text = read(readme) + "\n" if os.path.exists(readme) else ""
        if "<!-- metadata-lengths:start -->" in text:
            text = re.sub(r"<!-- metadata-lengths:start -->.*?<!-- metadata-lengths:end -->", lambda _: block, text, flags=re.S)
        else:
            text += "\n## Listing field lengths\n\n" + block + "\n"
        with open(readme, "w", encoding="utf-8") as f:
            f.write(text)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

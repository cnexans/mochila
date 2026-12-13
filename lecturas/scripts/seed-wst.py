#!/usr/bin/env python3
"""seed-wst (docs/SPEC.md «seed-wst», D48): a Lecturas library from the wst mirror, through the lecturas CLI.

Environment: WST_LIBRARY (default ~/wst-mirror/library), SEED_HOME (default a new /private/tmp/lecturas-seed-wst.*),
SEED_COUNT (stratified subset: every doc_type, ≥ 3 each when available, plus every EPUB), SEED_ALLOW_COPY=1 (allow a
SEED_HOME on another volume when there is room), LECTURAS_BIN (the CLI). Stdlib only.

WST_LIBRARY is read-only: nothing here writes, renames, moves or deletes under it; wst.db is opened with
mode=ro&immutable=1; a (path, size, mtime) snapshot of every file is taken before and after and compared.
"""
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unicodedata

CATEGORIES = {"book": "Libros", "paper": "Papers", "guide-theory": "Guías teóricas", "guide-practice": "Guías prácticas"}


def die(msg):
    print("seed-wst: " + msg, file=sys.stderr)
    sys.exit(1)


def snapshot(root):
    out = {}
    for d, dirs, files in os.walk(root, followlinks=False):
        for f in files:
            p = os.path.join(d, f)
            st = os.lstat(p)
            out[os.path.relpath(p, root)] = (st.st_size, st.st_mtime_ns)
    return out


def tag_key(s):
    """TagRules.key: NFD, drop combining marks except a tilde on n/N, NFC, lowercase (ς → σ)."""
    out, prev = [], ""
    for ch in unicodedata.normalize("NFD", s):
        if unicodedata.category(ch) == "Mn" and not (ch == "̃" and prev in "nN"):
            continue
        out.append(ch)
        prev = ch
    return unicodedata.normalize("NFC", "".join(out)).lower().replace("ς", "σ")


def clean_tag(s):
    return " ".join("".join(c for c in s if unicodedata.category(c)[0] != "C").split())


def json_list(v):
    if not v:
        return []
    try:
        a = json.loads(v)
        return [x for x in a if isinstance(x, str)] if isinstance(a, list) else []
    except ValueError:
        return []


def tags_of(row):
    seen, out = set(), []
    for t in json_list(row["topics"]) + ([row["subject"]] if row["subject"] else []) + json_list(row["tags"]):
        t = clean_tag(t)
        if not t or len(t) > 64 or tag_key(t) in seen:
            continue
        seen.add(tag_key(t))
        out.append(t)
    return out


def isbn(raw):
    """D8: spaces and hyphens removed, x → X; anything else left → '' (wst sometimes stores notes there)."""
    s = (raw or "").replace(" ", "").replace("-", "").replace("x", "X")
    return s if s and all(c.isdigit() or c == "X" for c in s) else ""


def inside(path, parent):
    path, parent = os.path.realpath(path), os.path.realpath(parent)
    return path == parent or path.startswith(parent.rstrip("/") + "/")


def stratified(rows, count):
    by = {}
    for r in rows:
        by.setdefault(r["doc_type"], []).append(r)
    chosen = {r["id"] for r in rows if r["file_path"].lower().endswith(".epub")}
    for t in sorted(by):
        for r in by[t][:3]:
            chosen.add(r["id"])
    i = 0
    order = sorted(by)
    while len(chosen) < min(count, len(rows)):
        t = order[i % len(order)]
        for r in by[t]:
            if r["id"] not in chosen:
                chosen.add(r["id"])
                break
        i += 1
        if i > 10 * len(rows):
            break
    return [r for r in rows if r["id"] in chosen]


def main():
    home_dir = os.path.expanduser("~")
    wst = os.path.realpath(os.path.expanduser(os.environ.get("WST_LIBRARY", "~/wst-mirror/library")))
    cli = os.environ.get("LECTURAS_BIN") or die("falta LECTURAS_BIN")
    db_path = os.path.join(wst, "wst.db")
    if not os.path.isfile(db_path):
        die("no encuentro %s" % db_path)
    seed_home = os.environ.get("SEED_HOME") or tempfile.mkdtemp(prefix="lecturas-seed-wst.", dir="/private/tmp")
    seed_home = os.path.realpath(os.path.expanduser(seed_home))
    real_support = os.path.join(home_dir, "Library/Application Support/Lecturas")
    for bad in [wst] + [os.path.join(home_dir, d) for d in os.listdir(home_dir) if d.startswith("wst")]:
        if inside(seed_home, bad):
            die("SEED_HOME no puede estar dentro de %s" % bad)
    if inside(seed_home, real_support) or "/Library/Containers/" in seed_home:
        die("SEED_HOME no puede ser la biblioteca real de Lecturas")
    os.makedirs(seed_home, exist_ok=True)
    if os.listdir(seed_home) and not os.path.exists(os.path.join(seed_home, "lecturas.db")):
        die("SEED_HOME no está vacío: %s" % seed_home)
    if os.stat(seed_home).st_dev != os.stat(wst).st_dev:
        size = sum(s for s, _ in snapshot(wst).values())
        if os.environ.get("SEED_ALLOW_COPY") != "1" or shutil.disk_usage(seed_home).free < size + (2 << 30):
            die("SEED_HOME está en otro volumen que WST_LIBRARY (los libros no serían clones); usá SEED_ALLOW_COPY=1 si hay espacio")

    started = time.time()
    before = snapshot(wst)
    con = sqlite3.connect("file:%s?mode=ro&immutable=1" % db_path, uri=True)
    con.row_factory = sqlite3.Row
    rows = con.execute("SELECT id, title, author, doc_type, year, publisher, isbn, language, tags, topics, subject, file_path FROM documents ORDER BY id").fetchall()
    con.close()
    if os.environ.get("SEED_COUNT"):
        rows = stratified(rows, int(os.environ["SEED_COUNT"]))

    def run(*args):
        p = subprocess.run([cli] + list(args) + ["--home", seed_home, "--json"], capture_output=True, text=True)
        try:
            out = json.loads(p.stdout) if p.stdout.strip() else None
        except ValueError:
            out = None
        return p.returncode, out, p.stderr.strip()

    counts = {"rows": len(rows), "added": 0, "skipped": 0, "missing": 0, "failed": 0, "edited": 0, "covers": 0, "editWarnings": 0}
    failures = []
    for r in rows:
        src = os.path.join(wst, r["file_path"])
        if not inside(src, wst) or not os.path.isfile(src):
            counts["missing"] += 1
            failures.append("%s: falta el archivo %s" % (r["id"], r["file_path"]))
            continue
        args = ["add", src, "--category", CATEGORIES.get(r["doc_type"], "Libros"), "--index", "later"]
        for t in tags_of(r):
            args += ["--tag", t]
        code, out, err = run(*args)
        res = (out or {}).get("results", [{}])[0] if out else {}
        status = res.get("status")
        if status == "added":
            counts["added"] += 1
            book_id = res["book"]["id"]
        elif status == "skipped":
            counts["skipped"] += 1
            book_id = res["duplicateOf"]["id"]
        else:
            counts["failed"] += 1
            failures.append("%s: %s" % (r["id"], (res.get("error") or {}).get("message") or err))
            continue
        if status == "added":
            edit = ["edit", book_id, "--title", r["title"] or "", "--author", r["author"] or "",
                    "--year", str(r["year"]) if r["year"] else "", "--publisher", r["publisher"] or "",
                    "--isbn", isbn(r["isbn"]), "--language", (r["language"] or "").strip()]
            code, out, err = run(*edit)
            if code != 0:
                # A language wst stores differently («Español») is dropped rather than losing the whole edit.
                edit[edit.index("--language") + 1] = ""
                code, out, err = run(*edit)
            if code == 0:
                counts["edited"] += 1
                counts["editWarnings"] += len((out or {}).get("warnings", []))
            else:
                failures.append("%s: edit: %s" % (r["id"], err))
            cover = os.path.join(wst, ".covers", "%d.jpg" % r["id"])
            if os.path.isfile(cover):
                code, out, err = run("cover", book_id, "--image", cover)
                if code == 0:
                    counts["covers"] += 1
                else:
                    failures.append("%s: cover: %s" % (r["id"], err))
    t_import = time.time() - started
    code, out, err = run("index", "--all")
    t_total = time.time() - started
    if code != 0:
        failures.append("index: " + err)
    indexed = out.get("books", []) if out else []
    # The seeded library must pass `lecturas check` (file names in NFC, files and rows in step); `--repair` fixes what
    # a library seeded by an older build left (e.g. decomposed file names), then it is checked again.
    code, out, err = run("check")
    if out and not out.get("ok", False):
        run("check", "--repair")
        code, out, err = run("check")
    if not out or not out.get("ok", False):
        failures.append("check: %s" % (json.dumps(out.get("problems", []), ensure_ascii=False)[:500] if out else err))
    text_states = {}
    for b in indexed:
        text_states[b["text"]] = text_states.get(b["text"], 0) + 1

    after = snapshot(wst)
    if before != after:
        changed = sorted(set(before) ^ set(after) | {k for k in before if k in after and before[k] != after[k]})
        die("¡WST_LIBRARY cambió! %d entradas: %s" % (len(changed), ", ".join(changed[:10])))

    summary = dict(counts, indexed=len(indexed), text=text_states, importSeconds=round(t_import, 1),
                   totalSeconds=round(t_total, 1), home=seed_home, wstUnchanged=True)
    for f in failures[:40]:
        print("  " + f, file=sys.stderr)
    print(json.dumps(summary, ensure_ascii=False, sort_keys=True))
    print("LECTURAS_HOME=%s" % seed_home)
    print("Abrir: open -n --env LECTURAS_HOME=%s <Lecturas.app>   ·   CLI: LECTURAS_HOME=%s lecturas list" % (seed_home, seed_home))


if __name__ == "__main__":
    main()

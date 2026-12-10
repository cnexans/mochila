#!/usr/bin/env python3
"""CA10: a .libreta round trip through the Swift CLI.

  check-libreta-roundtrip.py ARCHIVE CLI           ARCHIVE imports with the CLI (throwaway library) and re-exports
                                                  identically
  check-libreta-roundtrip.py --same A B           A and B hold the same notebook

"Identically" = equal after normalization: ids become tokens assigned in an id-independent order (pages by sort key,
elements by page and z key; asset ids are content hashes and stay), and per-library bookkeeping (timestamps, sort
keys) is dropped; a pencil stroke's implicit grain (its id's seed) is made explicit. Everything else — titles, covers, papers, backgrounds, bookmarks, stroke blobs, text, math SVG,
image frames and asset bytes — must match exactly.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

DROP = {"createdAt", "updatedAt", "sortKey", "zKey", "deletedAt", "openedAt", "lastPageId", "folderId", "favorite"}


def grain_seed(element_id):
    """The implicit pencil grain seed of an element: FNV-1a 64 of its id's UTF-8 bytes, as 16 lowercase hex digits."""
    h = 0xCBF29CE484222325
    for b in element_id.encode("utf-8"):
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


def explicit_grain(element):
    """A pencil stroke without `grain` draws with its id's seed; an imported copy (new id) carries that seed as `grain`
    (docs/SPEC.md, cores review round 4), so it is made explicit before comparing."""
    data = element.get("data")
    if element.get("kind") == "stroke" and isinstance(data, dict) and data.get("tool") == "pencil" and "grain" not in data:
        element = dict(element, data=dict(data, grain=grain_seed(element["id"])))
    return element


def normalize(archive):
    archive = dict(archive, elements=[explicit_grain(e) for e in archive["elements"]])
    nb = archive["notebook"]
    tokens = {nb["id"]: "N"}
    pages = sorted(archive["pages"], key=lambda p: p["sortKey"])
    for i, p in enumerate(pages):
        tokens[p["id"]] = f"P{i}"
    elements = sorted(archive["elements"], key=lambda e: (tokens.get(e["pageId"], "?"), e.get("zKey", "")))
    for i, e in enumerate(elements):
        tokens[e["id"]] = f"E{i}"

    def clean(v):
        if isinstance(v, dict):
            return {k: clean(tokens.get(x, x) if isinstance(x, str) else x) for k, x in v.items() if k not in DROP}
        if isinstance(v, list):
            return [clean(x) for x in v]
        return tokens.get(v, v) if isinstance(v, str) else v

    return {
        "format": archive.get("format"),
        "version": archive.get("version"),
        "notebook": clean(nb),
        "pages": [clean(p) for p in pages],
        "elements": [clean(e) for e in elements],
        "assets": sorted((clean(a) for a in archive.get("assets", [])), key=lambda a: a.get("id", "")),
    }


def load(path):
    with open(path, "rb") as f:
        return json.loads(f.read())


def diff(a, b, path="$", out=None):
    out = [] if out is None else out
    if type(a) is not type(b):
        out.append(f"{path}: {str(a)[:80]} != {str(b)[:80]}")
    elif isinstance(a, dict):
        for k in sorted(set(a) | set(b)):
            if k not in a or k not in b:
                out.append(f"{path}.{k}: {'missing' if k not in a else 'unexpected'}")
            else:
                diff(a[k], b[k], f"{path}.{k}", out)
    elif isinstance(a, list):
        if len(a) != len(b):
            out.append(f"{path}: {len(a)} items != {len(b)}")
        for i, (x, y) in enumerate(zip(a, b)):
            diff(x, y, f"{path}[{i}]", out)
    elif a != b:
        out.append(f"{path}: {str(a)[:80]} != {str(b)[:80]}")
    return out


def same(a_path, b_path):
    d = diff(normalize(load(a_path)), normalize(load(b_path)))
    if d:
        print(f"{a_path} and {b_path} differ ({len(d)}):\n  " + "\n  ".join(d[:30]), file=sys.stderr)
        return False
    return True


def through_cli(path, cli):
    home = tempfile.mkdtemp(prefix="libreta-roundtrip-")
    try:
        env = dict(os.environ, LIBRETA_HOME=home)
        out = subprocess.run([cli, "import", path, "--json"], env=env, check=True, capture_output=True).stdout
        nb = json.loads(out)["notebook"]["id"]
        again = os.path.join(home, "again.libreta")
        subprocess.run([cli, "export", nb, "-o", again, "--format", "libreta"], env=env, check=True, capture_output=True)
        subprocess.run([cli, "check"], env=env, check=True, capture_output=True)
        return same(path, again)
    finally:
        shutil.rmtree(home, ignore_errors=True)


def main(argv):
    if len(argv) == 4 and argv[1] == "--same":
        ok = same(argv[2], argv[3])
    elif len(argv) == 3:
        ok = through_cli(argv[1], argv[2])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    if ok:
        print(f"OK: {' '.join(argv[1:])}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

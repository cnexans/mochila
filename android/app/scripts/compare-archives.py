#!/usr/bin/env python3
"""Compares two .lienzo archives independently of ids and timestamps (exit status 1 when they differ).

    compare-archives.py <expected.lienzo> <actual.lienzo>

`make e2e-android` uses it to check that the committed CA16 fixture (app/src/androidTest/assets/fixtures/
mac-export.lienzo, imported on the emulator by MacFixtureImportTest) is still what the current macOS CLI
writes: it regenerates the fixture with app/scripts/make-mac-fixture.sh into a temp dir and compares. A
change in the Swift export then fails the run until `make android-fixture` refreshes the committed file.

Ids are random per run, so they become tokens assigned in an id-independent order (boards by path, cards
by board, kind, position and content, connections by endpoints); ids inside text (lienzo:// deep links)
are replaced too. createdAt/updatedAt/version/exportedAt are per-run bookkeeping and ignored; authorship
(updatedBy), geometry, colors, columns, content, labels and image bytes are compared.
"""
import difflib
import json
import sys

BOOKKEEPING = {"createdAt", "updatedAt", "version"}


def canonical(archive: dict) -> dict:
    boards = {b["id"]: b for b in archive["boards"]}

    def path(b: dict) -> str:
        parts, seen = [], set()
        while b is not None and b["id"] not in seen:
            seen.add(b["id"])
            parts.append(b["title"])
            b = boards.get(b.get("parentId"))
        return "/" + "/".join(reversed(parts))

    tokens: dict = {}
    for b in sorted(archive["boards"], key=path):
        tokens[b["id"]] = "board:" + path(b)

    def bare(content: dict) -> str:
        return json.dumps({k: v for k, v in content.items() if k not in ("linkedBoardId", "linkedItemId")}, sort_keys=True, ensure_ascii=False)

    def item_key(i: dict):
        return (tokens.get(i["boardId"], ""), i["kind"], i.get("x", 0), i.get("y", 0), i.get("sortIndex") or 0, bare(i.get("content", {})))

    for n, i in enumerate(sorted(archive["items"], key=item_key)):
        tokens[i["id"]] = f"item:{n}"

    def t(value):
        return tokens.get(value, f"?{value}") if value is not None else None

    def text(value):
        if not isinstance(value, str):
            return value
        for old, new in tokens.items():
            value = value.replace(old, new)
        return value

    def entity(e: dict, refs: tuple) -> dict:
        d = {k: v for k, v in e.items() if k not in BOOKKEEPING and k != "id" and k not in refs}
        for r in refs:
            d[r] = t(e.get(r))
        return d

    items = []
    for i in sorted(archive["items"], key=lambda i: tokens[i["id"]]):
        d = entity(i, ("boardId", "parentItemId"))
        content = dict(i.get("content", {}))
        for r in ("linkedBoardId", "linkedItemId"):
            if r in content:
                content[r] = t(content[r])
        d["content"] = {k: text(v) for k, v in content.items()}
        d["id"] = tokens[i["id"]]
        items.append(d)

    connections = sorted(
        (entity(c, ("boardId", "fromId", "toId")) for c in archive["connections"]),
        key=lambda c: (c["fromId"] or "", c["toId"] or "", c.get("label") or ""),
    )
    return {
        "format": archive.get("format"),
        "version": archive.get("version"),
        "root": t(archive["root"]),
        "boards": sorted((dict(entity(b, ("parentId",)), id=tokens[b["id"]]) for b in archive["boards"]), key=lambda b: b["id"]),
        "items": items,
        "connections": connections,
        "assets": sorted(archive.get("assets", []), key=lambda a: a["id"]),
    }


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    expected, actual = (canonical(json.load(open(p, encoding="utf-8"))) for p in sys.argv[1:])
    if expected == actual:
        print(f"{sys.argv[1]}: identical to {sys.argv[2]} (ids and timestamps aside)")
        return 0
    a = json.dumps(expected, indent=1, sort_keys=True, ensure_ascii=False).splitlines()
    b = json.dumps(actual, indent=1, sort_keys=True, ensure_ascii=False).splitlines()
    print(f"{sys.argv[1]} differs from {sys.argv[2]}:", file=sys.stderr)
    for line in list(difflib.unified_diff(a, b, "expected", "actual", lineterm="", n=2))[:80]:
        print("  " + line[:300], file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())

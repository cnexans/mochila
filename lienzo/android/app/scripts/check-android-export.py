#!/usr/bin/env python3
"""CA16, Android -> Mac: imports a .lienzo exported by the Android app with the Swift CLI and checks that
nothing was lost or changed.

    check-android-export.py <android-export.lienzo> [lienzo-cli]

The CLI runs against a fresh temporary library (LIENZO_HOME=mktemp, no network, no `open`): it imports the
archive, exports the imported tree again (--with-children) and the two archives are compared through the
import's id map: same boards (title, parent, permission), same cards (kind, position, size, z, color,
column, order, content), same connections and byte-identical images. Exit status 1 on any difference.

Authorship (`updatedBy`) is not compared here: the CLI's import stamps every entity with the importing actor
by design (the Mac app keeps the original authors in its own ledger, as Android does in Provenance.kt), so
the CLI's re-export always says `user`. `make e2e-android` checks authorship separately: the Mac fixture
imported and re-exported on the emulator (android-roundtrip.lienzo) must equal the fixture, `updatedBy` of
boards, cards and connections included (compare-archives.py).
"""
import json
import os
import subprocess
import sys
import tempfile

# updatedBy: see the docstring (the CLI import re-stamps it; authorship is checked with compare-archives.py).
VOLATILE = {"id", "createdAt", "updatedAt", "updatedBy", "version", "deleted", "boardId", "parentId", "parentItemId", "fromId", "toId"}


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    src = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    cli = sys.argv[2] if len(sys.argv) > 2 else os.environ.get("LIENZO_CLI") or os.path.join(here, "../../../.build/debug/lienzo")
    original = json.load(open(src, encoding="utf-8"))

    with tempfile.TemporaryDirectory(prefix="lienzo-android-check") as home:
        env = dict(os.environ, LIENZO_HOME=home, LIENZO_NO_NETWORK="1", LIENZO_NO_OPEN="1")

        def run(*args: str) -> str:
            r = subprocess.run([cli, "--home", home, *args], env=env, capture_output=True, text=True)
            if r.returncode != 0:
                raise SystemExit(f"lienzo {' '.join(args)} failed ({r.returncode}): {r.stderr.strip()}")
            return r.stdout

        result = json.loads(run("import", src, "--format", "json", "--actor", "user", "--intent", "android export check"))
        out = os.path.join(home, "reexport.lienzo")
        run("export", result["rootBoardId"], "--format", "lienzo", "--with-children", "-o", out)
        again = json.load(open(out, encoding="utf-8"))

    id_map: dict = result["idMap"]
    back = {new: old for old, new in id_map.items()}
    errors: list = []

    def remap(value):
        """Imported ids back to the original ones (also inside text, e.g. lienzo:// deep links)."""
        if isinstance(value, str):
            if value in back:
                return back[value]
            for new, old in back.items():
                if new in value:
                    value = value.replace(new, old)
            return value
        if isinstance(value, dict):
            return {k: remap(v) for k, v in value.items()}
        if isinstance(value, list):
            return [remap(v) for v in value]
        return value

    def stable(entity: dict, refs: tuple) -> dict:
        d = {k: v for k, v in entity.items() if k not in VOLATILE}
        for r in refs:
            if entity.get(r) is not None:
                d[r] = entity[r]
        return d

    def compare(kind: str, before: list, after: list, refs: tuple) -> None:
        a = {e["id"]: stable(e, refs) for e in before if not e.get("deleted")}
        b = {}
        for e in after:
            if e.get("deleted"):
                continue
            original_id = back.get(e["id"])
            if original_id is None:
                errors.append(f"{kind} {e['id']} appeared in the re-export but is not in the import id map")
                continue
            b[original_id] = remap(stable(e, refs))
        for missing in sorted(a.keys() - b.keys()):
            errors.append(f"{kind} {missing} was lost: {json.dumps(a[missing], ensure_ascii=False)[:200]}")
        for i in sorted(a.keys() & b.keys()):
            if a[i] != b[i]:
                keys = sorted(k for k in a[i].keys() | b[i].keys() if a[i].get(k) != b[i].get(k))
                errors.append(f"{kind} {i} differs in {keys}: {json.dumps({k: (a[i].get(k), b[i].get(k)) for k in keys}, ensure_ascii=False)[:400]}")

    if back.get(again["root"]) != original["root"]:
        errors.append(f"root board: expected {original['root']}, got {again['root']}")
    compare("board", original["boards"], again["boards"], ("parentId",))
    compare("item", original["items"], again["items"], ("boardId", "parentItemId"))
    compare("connection", original["connections"], again["connections"], ("boardId", "fromId", "toId"))
    assets_before = {a["id"]: a["data"] for a in original.get("assets", [])}
    assets_after = {a["id"]: a["data"] for a in again.get("assets", [])}
    if assets_before != assets_after:
        errors.append(f"images differ: {sorted(assets_before)} vs {sorted(assets_after)}")

    if errors:
        print(f"{src}: {len(errors)} difference(s) after the Swift CLI round trip:", file=sys.stderr)
        for e in errors:
            print("  - " + e, file=sys.stderr)
        return 1
    print(f"Android export OK with the Swift CLI: {len(original['boards'])} boards, {len(original['items'])} cards, "
          f"{len(original['connections'])} connections, {len(assets_before)} image(s) identical after import + re-export.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

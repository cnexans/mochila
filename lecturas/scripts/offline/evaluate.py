"""Blind PDF evaluation on a private, disposable copy. Requires PyMuPDF."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time

import pymupdf


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory", type=Path)
    p.add_argument("--report", type=Path, required=True)
    p.add_argument("--binary", type=Path, default=Path(".build/debug/lecturas"))
    args = p.parse_args()
    files = sorted(f for f in args.directory.rglob("*") if f.suffix.lower() == ".pdf" and f.is_file())
    if not files or args.report.exists():
        p.error("Provide a PDF directory and a new report path")
    start = time.monotonic()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        home = root / "home"
        src = root / "source"
        src.mkdir()
        manifest = {}
        for i, path in enumerate(files):
            name = f"{i:04}.pdf"
            with pymupdf.open(path) as doc:
                doc.set_metadata({})
                doc.del_xml_metadata()
                doc.save(src / name, garbage=1, no_new_id=True)
            manifest[name] = {"file": str(path.relative_to(args.directory)),
                              "sha256": sha256(path.read_bytes()).hexdigest()}
        cli = [str(args.binary.resolve())]

        def run(cmd, *params):
            result = subprocess.run(cli + [cmd, *params, "--home", str(home), "--json"],
                                    text=True, capture_output=True, check=True)
            return json.loads(result.stdout)

        results = run("add", str(src), "--offline")["results"]
        assert len(results) == len(files)
        assert run("check")["ok"]
        rows = []
        with sqlite3.connect((home / "lecturas.db").as_uri() + "?mode=ro", uri=True) as db:
            for result in results:
                key = Path(result["path"]).name
                item = manifest[key]
                item["status"] = result["status"]
                if "book" in result and result["book"]:
                    book = result["book"]
                    item.update(title=book["title"], author=book["author"], category=book["category"]["name"],
                                tags=book["tags"], pages=book["pages"], language=book["language"])
                    item["searchable"] = db.execute(
                        "SELECT count(*) FROM page_text WHERE book_id=? AND length(trim(text))>=20",
                        (book["id"],)).fetchone()[0]
                rows.append(item)
        for item in rows:
            assert sha256((args.directory / item["file"]).read_bytes()).hexdigest() == item["sha256"]
        summary = {"seconds": round(time.monotonic() - start, 2),
                   "status": Counter(x["status"] for x in rows),
                   "categories": Counter(x.get("category") for x in rows),
                   "tagged": sum(bool(x.get("tags")) for x in rows),
                   "searchable_pages": sum(x.get("searchable", 0) for x in rows)}
        with args.report.open("x") as out:
            out.write(json.dumps({"summary": summary, "books": rows}, ensure_ascii=False, indent=2))
        print(summary)


if __name__ == "__main__":
    main()

"""Compare two sets of final category assignments against the same private reference."""
import argparse
import json
import unicodedata
from pathlib import Path

import numpy as np

from evaluate import metrics


def normalize(name):
    return " ".join(unicodedata.normalize("NFC", name).casefold().split())


def compare(rows, baseline, candidate):
    keys = [row["id"] for row in rows]
    if len(set(keys)) != len(rows) or not keys:
        raise ValueError("expected a nonempty reference with unique IDs")
    gold = np.array([row["gold"] for row in rows])
    split = np.array([row["split"] for row in rows])
    if set(split) != {"dev", "test"}:
        raise ValueError("expected dev and test records")
    report = {}
    for version, mapping in (("baseline", baseline), ("candidate", candidate)):
        if set(keys) != set(mapping) or not all(isinstance(v, str) and normalize(v) for v in mapping.values()):
            raise ValueError("missing, empty or unexpected final category")
        labels = np.array([normalize(mapping[key]) for key in keys])
        scores = {part: metrics(gold, labels, None, split == part) for part in ("dev", "test")}
        report[version] = dict(categories=len(set(labels)), **scores)
    report["improved"] = all(report["candidate"][p]["f1"] > report["baseline"][p]["f1"]
                             for p in ("dev", "test"))
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for key in ("input", "baseline", "candidate"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    result = compare(*(json.loads(p.read_text()) for p in (args.input, args.baseline, args.candidate)))
    print(json.dumps(result, indent=2, allow_nan=False))
    raise SystemExit(0 if result["improved"] else 1)

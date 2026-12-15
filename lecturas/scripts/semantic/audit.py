"""Score final names independently from clusters, including explicit regression cases."""
import argparse
from collections import Counter
import json
from pathlib import Path


def audit(run, review):
    ids = [key for group in run["groups"] for key in group]
    if len(ids) != len(set(ids)) or set(ids) != set(review["ratings"]):
        raise ValueError("every document must have one assignment and one rating")
    names = review["names"]
    if len(names) != len(run["groups"]) or any(not name.strip() for name in names):
        raise ValueError("provide a name per group, in model order")
    assigned = {key: i for i, group in enumerate(run["groups"]) for key in group}
    ratings = review["ratings"]
    if not set(ratings.values()) <= {"correct", "partial", "wrong"}:
        raise ValueError("invalid rating")
    pending = set(run["review"])
    conflicts = []
    for a, b in review.get("separate", []):
        left, right = assigned[a], assigned[b]
        if left == right or names[left].strip().casefold() == names[right].strip().casefold():
            conflicts.append([a, b])
    return dict(total=len(ids), ratings=Counter(ratings.values()), flagged=len(pending),
                unflagged=Counter(v for key, v in ratings.items() if key not in pending),
                conflicts=conflicts,
                critical=[key for key in review.get("critical", []) if ratings[key] != "correct"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("runs", type=Path)
    parser.add_argument("review", type=Path)
    args = parser.parse_args()
    review = json.loads(args.review.read_text())
    run, = [r for r in json.loads(args.runs.read_text())
            if (r["source"], r["k"]) == (review["source"], review["k"])]
    print(json.dumps(audit(run, review), indent=2))

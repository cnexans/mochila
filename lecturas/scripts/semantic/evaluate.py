"""Offline, transductive topic benchmark. Never contacts providers or prints samples."""
import argparse
import json
from pathlib import Path
import numpy as np


def unit(x):
    norm = np.linalg.norm(x, axis=-1, keepdims=True)
    if not np.all(np.isfinite(norm)) or np.any(norm == 0):
        raise ValueError("missing, zero or nonfinite vector")
    return x / norm


def cluster(x, k):
    """Match LibraryTopics.semanticGroups, including stable ID order at the caller."""
    priority = 1 + x @ unit(x.sum(axis=0))
    seeds = []
    for i in range(k):
        j = priority.argmax()
        if priority[j] <= 1e-9:
            break
        seeds.append(j)
        distance = 1 - x @ x[j]
        priority = distance if not i else np.minimum(priority, distance)
    centers = x[seeds]
    previous = None
    for _ in range(20):
        labels = (x @ centers.T).argmax(axis=1)
        if np.array_equal(labels, previous):
            break
        previous = labels
        members = [np.flatnonzero(labels == j) for j in np.unique(labels)]
        centers = unit(np.array([x[m].sum(axis=0) for m in members]))
    return [m[np.argsort(-(x[m] @ center), kind="stable")].tolist()
            for m, center in zip(members, centers)]


def hierarchical(x, counts):
    """Average-link cosine clustering. One dendrogram supplies all requested cuts."""
    sim = x @ x.T
    np.fill_diagonal(sim, -np.inf)
    groups = {i: [i] for i in range(len(x))}
    for n in range(len(x), min(counts) - 1, -1):
        if n in counts:
            ranked = []
            for members in groups.values():
                a = x[members]
                ranked.append([members[i] for i in np.argsort(-(a @ a.sum(axis=0)), kind="stable")])
            yield n, ranked
        if n == min(counts):
            break
        i, j = np.unravel_index(sim.argmax(), sim.shape)
        left, right = len(groups[i]), len(groups[j])
        row = (left * sim[i] + right * sim[j]) / (left + right)
        sim[i, :] = sim[:, i] = row
        sim[j, :] = sim[:, j] = -np.inf
        sim[i, i] = -np.inf
        groups[i].extend(groups.pop(j))


def metrics(gold, labels, neighbors, mask):
    """B-cubed per anchor against all corpus members, with an optional neighbor metric."""
    expected = np.equal.outer(gold, gold)
    predicted = np.equal.outer(labels, labels)
    hit = (predicted & expected).sum(axis=1)
    precision = (hit / predicted.sum(axis=1))[mask].mean()
    recall = (hit / expected.sum(axis=1))[mask].mean()
    result = dict(precision=precision, recall=recall, f1=2 * precision * recall / (precision + recall))
    if neighbors is not None:
        eligible = mask & (expected.sum(axis=1) > 1)
        if eligible.any():
            result["neighbor"] = np.mean(gold[neighbors[eligible]] == gold[eligible])
    return result


def review_mask(labels, neighbors):
    """Flag singletons and assignments unsupported by any of the three closest peers."""
    return ~(labels[:, None] == labels[neighbors]).any(axis=1)


def evaluate(rows, counts, blends, explore=False):
    if len({r["id"] for r in rows}) != len(rows):
        raise ValueError("duplicate document ID")
    gold = np.array([r["gold"] for r in rows])
    split = np.array([r["split"] for r in rows])
    if set(split) != {"dev", "test"}:
        raise ValueError("provide dev and test labels")
    sources = {key: unit(np.asarray([r["vectors"][key] for r in rows], dtype=float))
               for key in rows[0]["vectors"]}
    for spec in blends:
        a, b, raw = spec.split(":")
        w = float(raw)
        if not 0 < w < 1:
            raise ValueError("weight must be between 0 and 1")
        sources[spec] = unit(w * sources[a] + (1 - w) * sources[b])
    if explore:
        for name, x in list(sources.items()):
            sources[name + "+center"] = unit(x - x.mean(axis=0))
    runs = []
    for name, x in sources.items():
        similarity = x @ x.T
        np.fill_diagonal(similarity, -np.inf)
        peers = np.argsort(-similarity, axis=1, kind="stable")[:, :min(3, len(rows)-1)]
        near = peers[:, 0]
        cuts = [(name, k, cluster(x, k)) for k in counts]
        if explore:
            cuts.extend((name + "+link", k, groups) for k, groups in hierarchical(x, counts))
        for source, k, members in cuts:
            labels = np.empty(len(rows), dtype=int)
            for j, group in enumerate(members):
                labels[group] = j
            scores = {part: metrics(gold, labels, near, split == part) for part in ("dev", "test")}
            flagged = review_mask(labels, peers)
            runs.append(dict(source=source, k=k, actual=len(members), **scores,
                             review=[rows[i]["id"] for i in np.flatnonzero(flagged)],
                             groups=[[rows[i]["id"] for i in group] for group in members]))
    return sorted(runs, key=lambda r: -r["dev"]["f1"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--counts", default="8,10,13,16,20,24,28,32")
    parser.add_argument("--blend", action="append", default=[])
    parser.add_argument("--explore", action="store_true", help="include centering and average linkage")
    args = parser.parse_args()
    rows = sorted(json.loads(args.input.read_text()), key=lambda r: r["id"])
    counts = [int(v) for v in args.counts.split(",")]
    if not counts or min(counts) < 1 or max(counts) > min(len(rows), 32):
        parser.error("invalid cluster count")
    runs = evaluate(rows, counts, args.blend, args.explore)
    with args.output.open("x") as stream:
        json.dump(runs, stream, allow_nan=False)
    winner = runs[0]
    print(winner["source"], winner["k"], "dev", round(winner["dev"]["f1"], 3),
          "test", round(winner["test"]["f1"], 3))


if __name__ == "__main__":
    main()

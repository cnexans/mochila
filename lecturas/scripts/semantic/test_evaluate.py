import unittest
import numpy as np
from evaluate import evaluate, metrics


class Benchmark(unittest.TestCase):
    def test_split_and_recovery(self):
        rows = [dict(id=str(i), gold=i // 2, split="test" if i % 2 else "dev",
                     vectors=dict(a=v, b=v)) for i, v in enumerate([[1, 0], [1, .1], [0, 1], [.1, 1]])]
        runs = evaluate(rows, [1, 2], ["a:b:0.5"])
        self.assertEqual(runs[0]["k"], 2)
        self.assertEqual(runs[0]["test"]["f1"], 1)
        self.assertEqual(len(runs), 6)
        rows[1]["id"] = rows[0]["id"]
        with self.assertRaises(ValueError):
            evaluate(rows, [2], [])

    def test_overmerge_and_fragmentation(self):
        gold = np.array([0, 0, 1, 1])
        mask = np.ones(4, dtype=bool)
        self.assertEqual(metrics(gold, np.zeros(4), None, mask)["precision"], .5)
        self.assertEqual(metrics(gold, np.arange(4), None, mask)["recall"], .5)

    def test_linkage_cuts_do_not_duplicate_or_drop_documents(self):
        from evaluate import hierarchical, unit
        x = unit(np.array([[1., 0], [1., .1], [0, 1], [.1, 1]]))
        cuts = dict(hierarchical(x, [1, 2, 4]))
        self.assertEqual({frozenset(m) for m in cuts[2]}, {frozenset([0, 1]), frozenset([2, 3])})
        for k, groups in cuts.items():
            self.assertEqual(len(groups), k)
            self.assertEqual(sorted(i for g in groups for i in g), list(range(4)))

    def test_review_and_naming_conflicts(self):
        from evaluate import review_mask
        from audit import audit
        flags = review_mask(np.array([0, 0, 1]), np.array([[1, 2], [2, 0], [0, 1]]))
        self.assertEqual(flags.tolist(), [False, False, True])
        run = dict(groups=[["a", "b"], ["c"]], review=["c"])
        review = dict(names=["Physics", "physics"], critical=["c"],
                      separate=[["a", "c"]], ratings=dict(a="correct", b="partial", c="wrong"))
        result = audit(run, review)
        self.assertEqual(result["conflicts"], [["a", "c"]])
        self.assertEqual(result["critical"], ["c"])
        self.assertEqual(result["unflagged"]["wrong"], 0)
        del review["ratings"]["b"]
        with self.assertRaises(ValueError):
            audit(run, review)

    def test_compare_final_names_counts_merges_and_rejects_missing_books(self):
        from compare import compare
        rows = [dict(id=str(i), gold=i // 2, split="test" if i % 2 else "dev") for i in range(4)]
        old = dict.fromkeys("0123", "Tema")
        new = dict(zip("0123", ["Biología", "BIOLOGÍA", " Arte", "Arte"]))
        result = compare(rows, old, new)
        self.assertTrue(result["improved"])
        self.assertEqual(result["candidate"]["categories"], 2)
        self.assertFalse(compare(rows, new, new)["improved"])
        del new["0"]
        with self.assertRaises(ValueError):
            compare(rows, old, new)

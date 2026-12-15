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

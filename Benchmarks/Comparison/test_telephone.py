"""Small deterministic metric and report checks; no models or network needed."""
import unittest
from telephone import normalized, score, summarize


class TelephoneMetricsTests(unittest.TestCase):
    def test_normalization(self):
        self.assertEqual(normalized('Ёж, ээ, аа, мм; 42. GitHub.'), ['еж', '42', 'github'])
        self.assertEqual(normalized('Теле-2'), ['теле', '2'])

    def test_counts(self):
        self.assertEqual(score('раз два три', 'раз три'), dict(words=3, errors=1, substitutions=0, deletions=1, insertions=0))
        self.assertEqual(score('раз два', 'раз три'), dict(words=2, errors=1, substitutions=1, deletions=0, insertions=0))
        self.assertEqual(score('раз', 'раз два'), dict(words=1, errors=1, substitutions=0, deletions=0, insertions=1))

    def test_micro_average(self):
        a = dict(condition='general_quietly', seconds=1, wall_seconds=0.1, spoken=score('раз два', 'раз'), written=score('раз два', 'раз'))
        b = dict(condition='general_noisily', seconds=3, wall_seconds=0.3, spoken=score('раз два три четыре', 'раз два три четыре'), written=score('раз два три четыре', 'раз два три четыре'))
        summary = summarize([a, b])
        self.assertEqual(summary['all']['spoken']['wer'], 1 / 6)
        self.assertEqual(summary['all']['spoken']['deletion_share'], 1.0)
        self.assertAlmostEqual(summary['all']['rtf'], 0.1)


if __name__ == '__main__':
    unittest.main()

"""Regression checks for the distinction between Cicero and later supplements."""
import unittest

from import_aratea import correct, extract


class ArateaTests(unittest.TestCase):
    def test_body_filter_excludes_headers_apparatus_and_grotius(self):
        pages = [[] for _ in range(49)]
        pages[23] = [("I. A loue Musarum primordia.", True, False),
                     ("[Cic. de legg. II 3, 7.]", True, True)]
        pages[27] = [("ARATEA. 7", True, False),
                     ("E quibus hunc subter possis cognoscere fultum.", True, False),
                     ("Non multo leuiora putes instare pericla,", True, True),
                     ("1 hunc Grotius: hinc D H", False, False)]
        aratea, prognostica, excluded = extract(pages)
        self.assertEqual([row["text"] for row in aratea],
                         ["A loue Musarum primordia.", "E quibus hunc subter possis cognoscere fultum."])
        self.assertEqual(prognostica, [])
        self.assertEqual(len(excluded), 1)

    def test_correction_matches_whole_tokens_on_reviewed_page_only(self):
        rows = [{"page": 10, "text": "lam flamen alam"}, {"page": 11, "text": "lam"}]
        changes = [{"old": "lam", "new": "Iam", "pages": [10], "count": 1}]
        self.assertEqual(correct(rows, changes), "Iam flamen alam\nlam\n")
        with self.assertRaises(ValueError):
            correct(rows, changes)


if __name__ == "__main__":
    unittest.main()

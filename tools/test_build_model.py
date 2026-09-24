"""Regression tests for corpus extraction and Latin stem families."""
import unittest
from xml.etree import ElementTree as ET

from build_model import sentences, stem, tei_text


class CorpusTests(unittest.TestCase):
    def test_editorial_and_non_latin_content_never_enters_training(self):
        body = ET.fromstring('''<body xmlns="http://www.tei-c.org/ns/1.0">
          <head>English title</head><p><reg>Quo</reg> usque\n tandem
          <note>English apparatus</note> abutere?</p>
          <p>Vita <foreign xml:lang="grc">logos</foreign> brevis est.</p>
          <label>editorial dateline</label>
          <p><choice><sic>errore</sic><corr>recte</corr></choice> scribit.</p>
        </body>''')
        self.assertEqual(list(sentences(tei_text(body))), [
            ["quo", "usque", "tandem", "abutere"],
            ["vita"], ["brevis", "est"], ["recte", "scribit"],
        ])

    def test_printed_line_and_page_breaks_do_not_split_words_or_sentences(self):
        body = ET.fromstring('''<body xmlns="http://www.tei-c.org/ns/1.0">
          <p>amici\n cari pa<pb n="3"/>tientia nostra.</p>
          <p>Alia res.</p></body>''')
        self.assertEqual(list(sentences(tei_text(body))), [
            ["amici", "cari", "patientia", "nostra"], ["alia", "res"],
        ])

    def test_normalization_preserves_latin_spelling_and_excludes_greek(self):
        self.assertEqual(list(sentences("VĪTA ÆQUA œconomia! λόγος. Jūlius.")),
                         [["vita", "aequa", "oeconomia"], ["julius"]])

    def test_stem_families_include_noun_and_verb_inflections(self):
        self.assertEqual([stem(w) for w in ("amicus", "amici", "amicam")], ["amic"] * 3)
        self.assertEqual(stem("amat"), stem("amamus"))
        self.assertEqual(stem("amicusque"), stem("amicus"))
        self.assertEqual(stem("atque"), "atque")
        self.assertEqual(stem("vita"), stem("uita"))
        self.assertEqual(stem("a"), "a")


if __name__ == "__main__":
    unittest.main()

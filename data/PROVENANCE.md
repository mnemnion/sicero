# Cicero corpus

`model.bin` is generated from **63 distinct works or fragment collections**,
including collections containing multiple speeches or books, represented by
66 source files. The complete pinned Perseus Latin Cicero collection contributes
59 works. The three books of *De Legibus* come from Latin Wikisource because
Perseus's corresponding 1959 edition is catalogued but not distributed in its
repository. Poetry supplements add *Aratea*, *Prognostica*, and five otherwise
missing *De consulatu suo* fragments.

The exact files, editions, source URLs, token counts, and SHA-256 checksums are
recorded in `manifest.json`. Supplement manifests record the Wikisource revision
IDs, contributor histories, cleanup, and source-edition limitations.

The poetry uses Baehrens's public-domain 1879 *Poetae Latini Minores*, volume I:
32 opening *Aratea* fragments, the surviving continuous text numbered through
verse 480, and all nine *Prognostica* fragments (27 verse lines). The extraction
uses original scan typography to exclude apparatus, witness citations, and
13 italic verses supplied by Grotius. Explicit OCR repairs were checked against
the scans and recorded with page references in
`supplement/aratea_ocr_corrections.json`; edition readings such as `soera` and
`uaecors`, and poetic elisions, remain. Original lacunae remain gaps. Some poetry
is also quoted inside the included prose works; the full poetry collections
retain that disclosed overlap. The *De consulatu suo* supplement adds only
five fragments absent from the base corpus; `supplement/poetry_coverage.json`
records quotations already present, including *De Mario*.

This covers the available digital collection, including Cicero's speeches,
rhetoric, philosophy, correspondence, and the named poetic collections. It does
**not** claim to recover every surviving fragment of lost speeches or treatises,
or every attribution made by later scholarship. The correspondence collections
also contain letters sent to Cicero; quotations of other ancient writers remain.
Perseus has two Latin *De Divinatione* editions; only `perseus-lat4` is used so
that the work is not counted twice. English translations are excluded.

The fused source spelling `adhibeaturetcontumelia` in *De Officiis* 1.137 is
intentionally retained as an honorary hapax legomenon, with its original single
occurrence. A three-token supplement also supplies the attested split reading
`adhibeatur et contumelia`, so the model can follow that stem trigram. Its words
already occurred separately in the base corpus; the supplement adds one occurrence
of each without duplicating the surrounding paragraph. See
`supplement/hapax_sources.json` for the source and checksum. With the honorary
hapax included, all word lengths from 1 through 22 are available; 23 is the first
empty length bucket.

## Attribution and license

The ancient writings of Marcus Tullius Cicero are public domain. The source
transcriptions and this derived corpus/model are distributed under
[Creative Commons Attribution-ShareAlike 4.0](https://creativecommons.org/licenses/by-sa/4.0/),
separately from the program's source-code license. See the full license in
`LICENSE-CC-BY-SA-4.0.md`.

Credit: **Marcus Tullius Cicero; Perseus Digital Library, Tufts University;
Gregory Crane and the editors and contributors credited in each source XML;
Latin Wikisource contributors; Emil Baehrens; Robarts Library, University of Toronto; Internet Archive**. Source headers preserve the edition-specific
editorial credits and publication details; each header is linked by its pinned
URL in the manifest. The Perseus repository is
<https://github.com/PerseusDL/canonical-latinLit>, pinned at
`01272812b540bf6a948f358754e43e3d8926c367`.

Modifications made here: extract Latin text from TEI bodies, remove editorial
apparatus/headings/labels/deletions and marked foreign passages, select the
preferred text in editorial choices, normalize spellings, stem words, and
count tokens and ngrams. Supplement manifests and the explicit OCR correction audit record the additional
cleanup for Wikisource and poetry sources.

## Rebuild

Normal Zig builds embed the checked-in data and need no network or Python.
Rebuilding the corpus uses Python 3's standard library:

```sh
python3 tools/build_model.py --source /tmp/sicero-canonical-latinLit --fetch
python3 -m unittest discover -s tools -p 'test_*.py'
```

`--fetch` creates a sparse Git checkout and checks out the pinned revision.
Omit it to reuse an existing checkout. Only tracked Latin XML paths at the pinned
revision are selected, and modified source files are rejected. Cleaned supplement
texts are checked in, with raw-input and cleaned-text hashes for audit. Output is
deterministic; the manifest records the binary checksum. To reproduce the poetry
transcription itself, download the ABBYY archive from the URL in
`supplement/aratea_sources.json`, then run:

```sh
python3 tools/import_aratea.py /path/to/poetaelatinimino12baeh_abbyy.gz
```

The importer verifies the pinned archive hash before extracting text and applies
only the checked-in page-scoped OCR repairs. Source spellings are preserved;
this is an audited modeling corpus, not a new critical edition.

## Normalization and model

Text stays in source order. TEI formatting whitespace is collapsed, and
paragraphs, structural divisions, gaps, and non-Latin passages end sequences.
Full stops, question marks, exclamation marks, colons, and semicolons also end
sequences. Each sequence starts with two BOS stem IDs. No sequence crosses
works. Editorial notes are excluded, not tokenized. Page breaks inside words
do not divide those words.

Surfaces are lowercase ASCII Latin: Unicode decomposition removes editorial
stress/quantity marks; ligatures `æ` and `œ` expand to `ae` and `oe`. Non-Latin
letter runs form boundaries. Surface `j`/`v` spellings stay as printed. This
makes byte length equal grapheme width for every stored candidate; runtime
input segmentation still uses `zg` for arbitrary Unicode.

Stemming is a documented single-state adaptation of the
[Schinke Latin stemmer](https://snowballstem.org/otherapps/schinke/): normalize
`j→i` and `v→u` in stem keys, handle the published `-que` exception list, and
form noun and verb candidates by longest suffix with at least two preceding
letters. Choose the shorter candidate, with the noun candidate winning ties.
The published verb suffix replacements are retained. This heuristic groups
inflections; it is not a morphological lemmatizer and can merge unrelated
words or leave related forms apart.

The model stores every observed surface count, its stem ID, and every stem
unigram, bigram, and trigram count. Emission score is
`log(count(surface) / count(stem))`. Transition score interpolates the observed
trigram with the bigram (backoff mass 4), the bigram with the unigram (mass 8),
and the unigram with a small additive mass (0.1 per stem). Unseen continuations
therefore remain possible.

Word IDs are ordered by length then spelling. Length ranges are direct-indexed;
ngram and context records are sorted and binary-searched. Context suggestions
retain the 64 most frequent next stems, each with its most frequent spelling
at each available length. All original counts remain in the scoring tables.
This bounds continuation lookup independently of corpus size. The decoder can
combine these suggestions with the whole length-matched vocabulary.

## Binary format, version 1

All integers are little-endian. The 80-byte header is `SICERO1\0` followed by
18 `u32` fields: word count, stem count including BOS, token count, maximum
word length, length-index offset, word-record offset, surface-bytes offset,
stem-record offset, bigram count, bigram offset, trigram count, trigram offset,
context count, context offset, successor-ID offset, best-variant offset, and
two reserved zero fields.

- Length index: `u32` starts for lengths 0 through maximum + 1.
- Word record: text offset `u32`, length `u16`, reserved `u16`, stem `u32`,
  count `u32`.
- Stem record: count, best-variant start, best-variant end (`u32` each).
- Bigram/trigram: two/three stem IDs followed by count (`u32` each).
- Context: previous two IDs, successor start, count, total observations
  (`u32` each). Previous-two `0xffffffff` denotes a bigram context.
- Successors: next-stem IDs in descending frequency order.
- Best variants: length and word ID (`u32` each), grouped by stem and sorted
  by length.

The Zig reader uses the embedded bytes directly. Startup performs no model
allocation, decompression, or parsing.

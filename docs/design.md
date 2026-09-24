# Decoder design

The runtime is Zig. Corpus preparation is an offline build tool; the distributable
binary embeds the resulting model. The model stores lowercase surface forms,
variant counts grouped by stems, and stem unigrams, bigrams, and trigrams.

`text.zig` segments using `zg` grapheme breaks and Unicode Latin-script properties.
It leaves the original input bytes in place and records replaceable spans. Keys
use Unicode lowercase and NFC, with apostrophe forms normalized to ASCII. An
English function-word set comes from the archived Cook list, with contractions
rehydrated. Other keys become paragraph-local equality classes.

`Decoder.zig` searches a rolling horizon of four words with an eight-path beam.
Each expansion considers up to 24 length-compatible surfaces: attested stem
continuations and frequency-weighted random proposals. Context indices, ngram
counts, and the vocabulary sampling CDF use indexed or binary-search lookups.
The small bounded beam uses binary insertion into a sorted fixed-size array.
Each beam state resolves its ngram ranges once; candidate scoring searches only
that context's continuations. Surface emission scores are cached per document.

A path's score combines the backed-off stem transition log probability, 0.35
times the surface-given-stem log probability, and a repetition penalty of
`2 * log(1 + recent_count)`. Repetition counts decay with a 128-word half-life
across the whole document and are updated lazily, without a vocabulary-wide scan
per token. Repeated content words are hard constraints both inside the current
beam and against previously committed choices. Exact source-word matches receive
an additional penalty when alternatives exist.

After four positions, the decoder samples a retained path using a softmax with
temperature 0.9 and commits it. This is intentionally bounded stochastic search,
not exhaustive maximum-likelihood decoding. Its random proposals and final path
sampling keep the output varied while continuation proposals allow real local
fragments. Paragraph boundaries reset context and bindings, not recency or the
seeded random stream.

When no attested word has a required length, the runtime concatenates shorter
attested words to exactly that length. Repeated long content words retain the
same compound within the paragraph. This fallback breaks language-model context;
there is no claim the invented compound occurs in Cicero.

`main.zig` accepts stdin or one input path. It accumulates a paragraph across
arbitrary read boundaries, decodes and flushes on blank lines or thematic-break
lines (three or more matching `-`, `*`, or `_` markers, optionally spaced with
spaces/tabs), and keeps original line endings. Memory is proportional to the
model index plus the largest paragraph processed, not the entire document.

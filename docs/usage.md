# Using sicero

Build with Zig 0.16.0:

```sh
zig build -Doptimize=ReleaseFast
printf 'Hello, SpOnGeBoB!\n' | zig-out/bin/sicero --seed 42
zig-out/bin/sicero --seed 42 sample.txt > sample.latin.txt
zig build test
```

Omit the seed for a fresh random result. The same seed, input, and model produce the
same output. `--` allows a filename beginning with a dash; `-` means stdin.
The executable embeds its language model and Unicode tables. It does not fetch
anything or require a corpus directory at runtime.

Sicero replaces Latin-script words, including accented letters and ligatures.
Lengths are Unicode grapheme counts, not byte counts or terminal column widths.
Each replacement position follows its source position's case, including mixed
case. Accents attached to a Latin letter are part of the replaced grapheme.
Interior apostrophes join the surrounding letters and occupy one lowercase
replacement position: `he’ll` becomes one five-letter word. Other punctuation,
whitespace, digits, other scripts, and malformed UTF-8 bytes pass through.

Repeated content words share one replacement within a paragraph, ignoring case
and canonical Unicode composition. Function words are free to vary. Blank lines
(including spaces/tabs and LF, CRLF, or CR line endings) and thematic-break lines
(three or more matching `-`, `*`, or `_` markers, optionally spaced with spaces/tabs)
reset these bindings. Repetition penalties and the seeded random stream continue
through the document. Complete paragraphs flush as
they arrive. An unterminated final paragraph flushes at EOF.

A width absent from the vocabulary uses a synthetic compound of attested words.
This guarantees replacement and length even for arbitrarily long input words;
those compounds are deliberate nonsense, not attested Latin words.

The source text is a formatting template, not an English-to-Latin translation.
Layout, word lengths, case patterns, and within-paragraph repetitions are
intentionally retained.

See [design](design.md), [function words](function-words.md), and the corpus
provenance under `data/` for the generation and source details.

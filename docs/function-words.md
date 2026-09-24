# Function words

Function words are still replaced. They are exempt only from the requirement that
repeated source words receive the same Latin word within a paragraph. Lookup is a
binary search over the sorted, unique table in `src/function_words.zig`.

The source is Vivian Cook's [List of English structure (function) words](https://web.archive.org/web/20160423092214/http://www.viviancook.uk/Words/StructureWordsList.htm),
the snapshot named in the project plan. Its original HTML was retrieved from the
[Wayback raw capture](https://web.archive.org/web/20160423092214id_/http://www.viviancook.uk/Words/StructureWordsList.htm).
The SHA-256 of the retrieved HTML bytes is
`b198ac79c7e9f303da89c23418ff4c4ffb8198dab60b0ff9d6934c77f8ada5d0`.

Cook describes a list built for a parser of student English, with some contracted
forms represented as separate suffixes. Although its introduction says 225 items,
this capture's list paragraphs contain 221 whitespace-delimited entries and
219 distinct entries: `after` and `almost` each occur twice. The source's
unusual spellings `inspite`, `mayn't`, `usedn't`, and `usen't` are retained.

Normalization and extensions are explicit:

- Lowercase all source entries, including `I`, and remove duplicates.
- Remove the detached suffix entries `'d`, `'ll`, `'m`, `'re`, and `'ve`.
- Store source `'cos` as `cos`: an apostrophe outside a word is punctuation,
  so the tokenizer supplies `cos` as the word key.
- Rehydrate the suffixes with the host words below. Preserve every original host
  word too, so `he` and `he'll` both remain function words.
- Add ordinary contractions ending in `'s`, which the source omits.

| Ending | Hosts |
| --- | --- |
| `'d` | `i`, `you`, `he`, `she`, `it`, `we`, `they`, `that`, `there`, `who`, `what` |
| `'ll` | `i`, `you`, `he`, `she`, `it`, `we`, `they`, `that`, `there`, `who`, `what` |
| `'m` | `i` |
| `'re` | `you`, `we`, `they` |
| `'ve` | `i`, `you`, `we`, `they`, `could`, `might`, `must`, `should`, `would` |
| `'s` | `he`, `she`, `it`, `that`, `there`, `here`, `what`, `where`, `who`, `how` |

This produces 259 unique keys. It is deliberately a small practical list,
not an exhaustive grammar of all possible English contractions.

The tokenizer supplies Unicode-lowercased NFC keys and normalizes an interior
curly apostrophe to ASCII `'`. An interior apostrophe consumes one grapheme position
and is replaced along with the letters: `he'll` and `he’ll` each become one
five-letter Latin word. Apostrophes surrounding a word stay untouched.

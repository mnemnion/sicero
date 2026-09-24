#!/usr/bin/env python3
"""Rebuild sicero's deterministic embedded model from pinned Latin TEI sources."""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import unicodedata
import xml.etree.ElementTree as ET

REVISION = "01272812b540bf6a948f358754e43e3d8926c367"
REPOSITORY = "https://github.com/PerseusDL/canonical-latinLit.git"
ROOT = Path(__file__).resolve().parents[1]
NS = {"t": "http://www.tei-c.org/ns/1.0"}
XML_LANG = "{http://www.w3.org/XML/1998/namespace}lang"
SKIP = {"note", "head", "label", "figure", "bibl", "speaker", "rdg", "del"}
BREAK = {"p", "div", "l", "sp"}
IGNORE = {"pb", "milestone", "lb"}
QUE_EXCEPTIONS = set("""atque quoque neque itaque absque apsque abusque adaeque adusque denique
 deque susque oblique peraeque plenisque quandoque quisque quaeque cuiusque cuique
 quemque quamque quaque quique quorumque quarumque quibusque quosque quasque
 quotusquisque quousque ubique undique usque uterque utique utroque utribique
 torque coque concoque contorque detorque decoque excoque extorque obtorque
 optorque retorque recoque attorque incoque intorque praetorque""".split())
NOUN_SUFFIXES = sorted("ibus ius ae am as em es ia is nt os ud um us a e i o u".split(), key=lambda s: (-len(s), s))
VERB_SUFFIXES = sorted("iuntur beris erunt untur iunt mini ntur stis bor ero mur mus ris sti tis tur unt bo ns nt ri m r s t".split(), key=lambda s: (-len(s), s))
VERB_REPLACEMENTS = {**dict.fromkeys(("iuntur", "erunt", "untur", "iunt", "unt"), "i"),
                     **dict.fromkeys(("beris", "bor", "bo"), "bi"), "ero": "eri"}
MAX_SUCCESSORS = 64
BIGRAM_CONTEXT = 0xFFFFFFFF


def stem(word: str) -> str:
    """Schinke noun/verb candidates, taking the shorter single-state form."""
    word = word.replace("j", "i").replace("v", "u")
    if word in QUE_EXCEPTIONS:
        return word
    if word.endswith("que") and len(word) >= 5:
        word = word[:-3]
    candidates = [word]
    for suffixes, replacements in ((NOUN_SUFFIXES, {}), (VERB_SUFFIXES, VERB_REPLACEMENTS)):
        for suffix in suffixes:
            if word.endswith(suffix) and len(word) - len(suffix) >= 2:
                candidates.append(word[:-len(suffix)] + replacements.get(suffix, ""))
                break
    return min(candidates, key=len)


def tei_text(element: ET.Element, language: str = "lat") -> str:
    tag = element.tag.rsplit("}", 1)[-1]
    language = element.get(XML_LANG, language)
    if tag in SKIP or language not in ("lat", "la"):
        return " " if tag in SKIP else "\n"
    if tag in IGNORE:
        return ""
    if tag == "gap":
        return "\n"
    if tag == "choice":
        for preferred in ("reg", "corr", "expan", "orig", "sic", "abbr"):
            child = element.find("t:" + preferred, NS)
            if child is not None:
                return tei_text(child, language)
        raise ValueError("Unrecognized TEI choice")
    parts = [re.sub(r"\s+", " ", element.text or "")]
    for child in element:
        parts.append(tei_text(child, language))
        parts.append(re.sub(r"\s+", " ", child.tail or ""))
    text = "".join(parts)
    return "\n" + text + "\n" if tag in BREAK else text


def sentences(text: str):
    # Diacritics in verse indicate quantity/stress; every stored surface is ASCII.
    text = unicodedata.normalize("NFKD", text.lower()).replace("æ", "ae").replace("œ", "oe")
    text = "".join(c for c in text if not unicodedata.combining(c))
    # Non-Latin runs form boundaries rather than splicing fragments into Latin.
    text = re.sub(r"[^\W\d_a-zA-Z]+", "\n", text)
    for sentence in re.split(r"[.!?;:\n]+", text):
        words = [w.lower() for w in re.findall(r"[A-Za-z]+", sentence)]
        if words:
            yield words


def fetch_source(path: Path):
    if not (path / ".git").exists():
        subprocess.run(["git", "clone", "--filter=blob:none", "--no-checkout", REPOSITORY, str(path)], check=True)
    subprocess.run(["git", "-C", str(path), "sparse-checkout", "set", "data/phi0474"], check=True)
    subprocess.run(["git", "-C", str(path), "checkout", "--detach", REVISION], check=True)


def read_sources(path: Path):
    revision = subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"], text=True).strip()
    if revision != REVISION:
        raise ValueError(f"Expected Perseus {REVISION}, found {revision}")
    subprocess.run(["git", "-C", str(path), "diff", "--quiet", REVISION, "--", "data/phi0474"], check=True)
    selected = {}
    tracked = subprocess.check_output(["git", "-C", str(path), "ls-tree", "-r", "--name-only", REVISION, "--", "data/phi0474"], text=True).splitlines()
    for relative in sorted(tracked):
        if not re.fullmatch(r"data/phi0474/[^/]+/[^/]+\.perseus-lat\d+\.xml", relative):
            continue
        file = path / relative
        # The highest numbered Latin edition wins: do not double-count a work.
        selected[file.parent.name] = file
    corpus, sources = [], []
    for file in selected.values():
        raw = file.read_bytes()
        tree = ET.fromstring(raw)
        body = tree.find("t:text/t:body", NS)
        if body is None:
            raise ValueError(f"No TEI body: {file}")
        seqs = list(sentences(tei_text(body)))
        corpus.extend(seqs)
        rel = file.relative_to(path).as_posix()
        sources.append({"path": rel, "work_id": file.parent.name, "title": "".join(tree.find(".//t:title", NS).itertext()).strip(),
                        "sha256": hashlib.sha256(raw).hexdigest(),
                        "url": f"https://github.com/PerseusDL/canonical-latinLit/blob/{REVISION}/{rel}",
                        "tokens": sum(map(len, seqs)), "sentences": len(seqs)})
    supplements = ROOT / "data/supplement"
    if supplements.exists():
        metadata = {}
        for metadata_path in sorted(supplements.glob("*sources.json")):
            metadata.update({entry["path"]: entry for entry in json.loads(metadata_path.read_text())})
        for file in sorted(supplements.glob("*.txt")):
            raw = file.read_bytes()
            entry = metadata.get(file.relative_to(ROOT).as_posix(), {})
            if entry.get("sha256") != hashlib.sha256(raw).hexdigest():
                raise ValueError(f"Supplement checksum mismatch: {file}")
            seqs = list(sentences(raw.decode()))
            corpus.extend(seqs)
            sources.append({**metadata.get(file.relative_to(ROOT).as_posix(), {}), "path": file.relative_to(ROOT).as_posix(), "work_id": entry.get("work_id", "phi044"), "title": metadata.get(file.relative_to(ROOT).as_posix(), {}).get("title", file.stem),
                            "sha256": hashlib.sha256(raw).hexdigest(),
                            "tokens": sum(map(len, seqs)), "sentences": len(seqs)})
    return corpus, sources


def generate(corpus, sources):
    words = Counter(word for sequence in corpus for word in sequence)
    stems_by_word = {word: stem(word) for word in words}
    stem_ids = {value: index + 1 for index, value in enumerate(sorted(set(stems_by_word.values())))}
    word_list = sorted(words, key=lambda word: (len(word), word))
    word_ids = {word: index for index, word in enumerate(word_list)}
    unigram, bigram, trigram = Counter(), Counter(), Counter()
    for sequence in corpus:
        prev2 = prev = 0
        for word in sequence:
            next_id = stem_ids[stems_by_word[word]]
            unigram[next_id] += 1
            bigram[prev, next_id] += 1
            trigram[prev2, prev, next_id] += 1
            prev2, prev = prev, next_id
    length_count = max(map(len, words))
    lengths = []
    pos = 0
    for length in range(length_count + 2):
        while pos < len(word_list) and len(word_list[pos]) < length:
            pos += 1
        lengths.append(pos)
    text_data, word_data = bytearray(), bytearray()
    best = defaultdict(dict)
    for word in word_list:
        sid = stem_ids[stems_by_word[word]]
        word_data.extend(struct.pack("<IHHII", len(text_data), len(word), 0, sid, words[word]))
        text_data.extend(word.encode("ascii"))
        current = best[sid].get(len(word))
        if current is None or words[word] > words[current]:
            best[sid][len(word)] = word
    stem_data, variants = bytearray(), bytearray()
    for sid in range(len(stem_ids) + 1):
        start = len(variants) // 8
        for length, word in sorted(best[sid].items()):
            variants.extend(struct.pack("<II", length, word_ids[word]))
        stem_data.extend(struct.pack("<III", unigram[sid], start, len(variants) // 8))
    context_counts = defaultdict(Counter)
    for (prev, next_id), count in bigram.items():
        context_counts[BIGRAM_CONTEXT, prev][next_id] = count
    for (prev2, prev, next_id), count in trigram.items():
        context_counts[prev2, prev][next_id] = count
    contexts, successors = bytearray(), bytearray()
    for (prev2, prev), counts in sorted(context_counts.items()):
        selected = sorted(counts, key=lambda sid: (-counts[sid], sid))[:MAX_SUCCESSORS]
        contexts.extend(struct.pack("<IIIII", prev2, prev, len(successors) // 4, len(selected), sum(counts.values())))
        successors.extend(struct.pack("<" + "I" * len(selected), *selected))
    bigrams = b"".join(struct.pack("<III", *key, value) for key, value in sorted(bigram.items()))
    trigrams = b"".join(struct.pack("<IIII", *key, value) for key, value in sorted(trigram.items()))
    data = bytearray(80)
    def append(section):
        offset = len(data)
        data.extend(section)
        return offset
    offsets = [append(struct.pack("<" + "I" * len(lengths), *lengths)), append(word_data), append(text_data)]
    while len(data) % 4:
        data.append(0)
    stem_offset = append(stem_data)
    bigram_offset = append(bigrams)
    trigram_offset = append(trigrams)
    context_offset = append(contexts)
    successors_offset = append(successors)
    variants_offset = append(variants)
    header = [len(word_list), len(stem_ids) + 1, sum(words.values()), length_count, *offsets,
              stem_offset, len(bigram), bigram_offset, len(trigram), trigram_offset,
              len(context_counts), context_offset, successors_offset, variants_offset, 0, 0]
    data[:80] = b"SICERO1\0" + struct.pack("<18I", *header)
    output = ROOT / "data/model.bin"
    output.write_bytes(data)
    manifest = {"format": 1, "repository": REPOSITORY, "revision": REVISION,
                "license": "CC-BY-SA-4.0", "sources": sources,
                "stats": {"works": len({source["work_id"] for source in sources}), "source_files": len(sources), "tokens": sum(words.values()), "sentences": len(corpus),
                          "words": len(words), "stems": len(stem_ids), "bigrams": len(bigram),
                          "trigrams": len(trigram), "max_word_length": length_count,
                          "model_bytes": len(data)}, "model_sha256": hashlib.sha256(data).hexdigest()}
    (ROOT / "data/manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    print(json.dumps(manifest["stats"], indent=2))
    print("sha256", manifest["model_sha256"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="Pinned canonical-latinLit Git checkout")
    parser.add_argument("--fetch", action="store_true", help="Clone/update the source checkout to the pinned revision")
    args = parser.parse_args()
    if args.fetch:
        fetch_source(args.source)
    generate(*read_sources(args.source))


if __name__ == "__main__":
    main()

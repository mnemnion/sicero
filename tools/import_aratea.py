#!/usr/bin/env python3
"""Extract the reviewed Baehrens 1879 poetry supplement from pinned ABBYY OCR.

Download the public-domain input from the URL in data/supplement/aratea_sources.json,
then run: python3 tools/import_aratea.py /path/to/poetaelatinimino12baeh_abbyy.gz
The explicit OCR corrections and source-page evidence are checked in separately.
"""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
RAW_SHA256 = "92e598ed9bdbe06098459025eb6b49ccb17896d6eb1675fc6e6efe0add44d13d"


def read_pages(path):
    if hashlib.sha256(path.read_bytes()).hexdigest() != RAW_SHA256:
        raise ValueError("The source ABBYY archive checksum changed")
    pages = []
    with gzip.open(path) as stream:
        for _, element in ET.iterparse(stream, events=["end"]):
            if not element.tag.endswith("}page"):
                continue
            lines = []
            for line in element.iter():
                if not line.tag.endswith("}line"):
                    continue
                formats = [f for f in line if f.tag.endswith("}formatting")]
                text = "".join("".join(f.itertext()) for f in formats)
                is_body = any(f.get("fs") == "13." for f in formats)
                italic = sum(len("".join(f.itertext())) for f in formats if f.get("italic") == "true")
                lines.append((text, is_body, italic > len(text) / 2))
            pages.append(lines)
            element.clear()
            if len(pages) == 49:
                break
    return pages


def extract(pages):
    aratea, prognostica, excluded = [], [], []
    started = False
    for index in range(23, 49):
        for text, body, italic in pages[index]:
            text = text.strip()
            if text.startswith("I. A loue"):
                started = True
            if not started:
                continue
            if "PROGNOSTICORUM" in text:
                started = "prognostica"
                continue
            if not body or "TULL" in text or re.match(r"^(?:ARATEA|AEATEA)\.", text):
                continue
            if italic:
                if 27 <= index <= 47 and started != "prognostica":
                    excluded.append({"page": index - 20, "ocr": text})
                continue
            target = prognostica if started == "prognostica" else aratea
            text = re.sub(r"\s+(?:\d+|lo|iio|aoo)$", "", text).strip()
            text = re.sub(r"^(?:[IVXL]+|n)\.\s+|^XXIL\s+", "", text)
            target.append({"page": index - 20, "text": re.sub(r"\s+", " ", text)})
    return aratea, prognostica, excluded


def correct(lines, corrections):
    for entry in corrections:
        matches = 0
        pattern = re.compile(r"(?<![A-Za-z])" + re.escape(entry["old"]) + r"(?![A-Za-z])")
        for line in lines:
            if line["page"] not in entry["pages"]:
                continue
            line["text"], count = pattern.subn(lambda _: entry["new"], line["text"])
            matches += count
        if matches != entry["count"]:
            raise ValueError(f"OCR correction count changed for {entry['old']!r}: {matches}")
    text = "\n".join(line["text"] for line in lines)
    # Printed line-wrap hyphens are not lexical hyphens; keep verse breaks elsewhere.
    text = re.sub(r"-\n(?=[a-z])", "", text)
    text = text.replace("^", ",").replace("*", "")
    return text + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    args = parser.parse_args()
    aratea, prognostica, excluded = extract(read_pages(args.source))
    audit = json.loads((ROOT / "data/supplement/aratea_ocr_corrections.json").read_text())
    for name, lines in (("aratea", aratea), ("prognostica", prognostica)):
        text = correct(lines, audit[name])
        (ROOT / f"data/supplement/poetry_{name}.txt").write_text(text)
    if len(excluded) != 13:
        raise ValueError("Unexpected number of postclassical supplement verses")
    print(f"Extracted {len(aratea)} Aratea and {len(prognostica)} Prognostica print lines; excluded {len(excluded)} Grotius lines")


if __name__ == "__main__":
    main()

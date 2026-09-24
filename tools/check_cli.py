#!/usr/bin/env python3
"""Independent executable-level contracts and process-inclusive benchmarks."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import selectors
import statistics
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]


@dataclass(frozen=True)
class Word:
    source: str
    mask: str
    binding: str | None = None


def payload(parts: list[Word | bytes]) -> bytes:
    return b"".join(part.source.encode() if isinstance(part, Word) else part for part in parts)


def check_parts(parts: list[Word | bytes], output: bytes) -> None:
    """Lengths/case are fixture facts, not a second implementation of tokenization."""
    offset = 0
    bindings: dict[str, bytes] = {}
    for part in parts:
        if isinstance(part, bytes):
            actual = output[offset : offset + len(part)]
            assert actual == part, ("unchanged gap", offset, part, actual)
            offset += len(part)
            continue
        actual = output[offset : offset + len(part.mask)]
        assert len(actual) == len(part.mask), ("grapheme width", part.source, actual)
        for byte, mask in zip(actual, part.mask):
            assert 65 <= byte <= 90 if mask == "U" else 97 <= byte <= 122, (
                "letter case", part.source, part.mask, actual
            )
        if part.binding is not None:
            lower = actual.lower()
            assert bindings.setdefault(part.binding, lower) == lower, (
                "paragraph equality", part.source, actual, bindings[part.binding]
            )
        offset += len(part.mask)
    assert offset == len(output), ("unexpected trailing bytes", output[offset:])


class Check:
    def __init__(self, binary: Path):
        self.binary = binary
        self.passed: list[str] = []

    def run(self, data: bytes, *args: str, seed: int = 42) -> bytes:
        result = subprocess.run(
            [str(self.binary), "--seed", str(seed), *args],
            input=data, capture_output=True, check=True, timeout=120,
        )
        assert result.stderr == b"", result.stderr
        return result.stdout

    def fixture(self, name: str, parts: list[Word | bytes]) -> None:
        check_parts(parts, self.run(payload(parts)))
        self.passed.append(name)

    def streaming(self, ending: bytes) -> dict[str, float | str]:
        first = b"Widget WIDGET,\twidget!" + ending + b" \t" + ending
        second = "Café Cafe\u0301.\n".encode()
        process = subprocess.Popen(
            [str(self.binary), "--seed", "42"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        assert process.stdin is not None and process.stdout is not None
        started = time.perf_counter()
        received = bytearray()
        try:
            process.stdin.write(first)
            process.stdin.flush()
            # A CR may be held while distinguishing CR from CRLF; the completed
            # paragraph itself must nevertheless become visible before EOF.
            required = len(b"Widget WIDGET,\twidget!")
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                deadline = started + 5
                while len(received) < required:
                    remaining = deadline - time.perf_counter()
                    assert remaining > 0, ("stream did not flush before EOF", ending)
                    events = selector.select(remaining)
                    assert events, ("stream did not flush before EOF", ending)
                    chunk = os.read(process.stdout.fileno(), 65536)
                    assert chunk, ("stream exited prematurely", process.poll())
                    received.extend(chunk)
            elapsed = time.perf_counter() - started
            assert process.poll() is None, "stream exited while stdin remained open"
            for byte in second:
                process.stdin.write(bytes([byte]))
                process.stdin.flush()
            process.stdin.close()
            process.stdin = None
            tail, errors = process.communicate(timeout=10)
            assert process.returncode == 0 and errors == b"", (process.returncode, errors)
            assert bytes(received) + tail == self.run(first + second), (
                "input fragmentation changed the seeded output", ending
            )
            label = {b"\n": "LF", b"\r\n": "CRLF", b"\r": "CR"}[ending]
            self.passed.append(f"{label} paragraph flushes before EOF; fragmented-input parity")
            return {"line_ending": label, "first_output_ms": elapsed * 1000}
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()


def exercise(check: Check) -> list[dict[str, float | str]]:
    check.fixture("Unicode grapheme widths, extended Latin, ligatures, exact mixed case", [
        Word("Café", "Ulll", "cafe"), b" / ",
        Word("CAFE\u0301", "UUUU", "cafe"), b" / ",
        Word("cafe\u0301", "llll", "cafe"), b"; ",
        Word("e\u0301lan", "llll"), b"; ",
        Word("ÆſǅẞﬃＡɐꞳ", "UlUUlUlU"), b"; ",
        Word("İ", "U", "dotted_i"), b" ",
        Word("i\u0307", "l", "dotted_i"), b"; ",
        Word("SpOnGeBoB", "UlUlUlUlU"), b"!\n",
    ])
    check.fixture("content-word bindings ignore case and retain each case mask", [
        Word("Widget", "Ulllll", "widget"), b", ",
        Word("WIDGET", "UUUUUU", "widget"), b"\n",
        Word("WiDgEt", "UlUlUl", "widget"), b"; ",
        Word("widget", "llllll", "widget"), b".\n",
    ])
    check.fixture("interior apostrophes are replaced positions; outer quotes survive", [
        b"'", Word("he'll", "lllll"), b"' ",
        Word("HE’LL", "UUlUU"), b" ",
        Word("he‘ll", "lllll"), b"; ",
        Word("rock'n'roll", "lllllllllll", "rock"), b" ",
        Word("ROCKʼNʼROLL", "UUUUlUlUUUU", "rock"), b" ",
        Word("l＇été", "lllll"), "; ‘".encode(), Word("x", "l"), "’\n".encode(),
    ])
    check.fixture("punctuation, whitespace, numbers, emoji and foreign scripts are byte exact", [
        "🙂\u0301 🧑‍🚀 👨‍👩‍👧‍👦 🇬🇷 42 ×÷—中文 Ελληνικά Кириллица हिन्दी 𝔸 Ⅷ\r\n".encode(),
        Word("hello", "lllll"), "世界Ж".encode(), Word("a", "l"), "β!".encode(),
        b"\t123.456\x00\xff\xc0\xaf\xed\xa0\x80\xf4\x90\x80\x80",
        Word("Cd", "Ul"), b"\xe2\x82\r\n \t\r\n\r\r\n",
    ])
    # These clusters contain non-Latin bytes that must survive inside the span.
    unusual = check.run("a\u200d a\u05b0 \u0600A B".encode())
    assert re.fullmatch(rb"[a-z]\xe2\x80\x8d [a-z]\xd6\xb0 \xd8\x80[A-Z] [A-Z]", unusual), unusual
    check.passed.append("non-Latin marks and format bytes inside Latin graphemes survive")
    long_source = "AéC\u0301d" * 257
    check.fixture("1028-grapheme compound and canonical repeated-word binding", [
        Word(long_source, "UlUl" * 257, "long"), b" ",
        Word(long_source.lower(), "llll" * 257, "long"), b".\n",
    ])
    check.fixture("17003-letter word spans the CLI read buffer", [
        Word("X" * 17003, "U" * 17003), b"!\n",
    ])
    check.fixture("stdin EOF flushes a final paragraph without a trailing newline", [
        Word("Unfinished", "Ulllllllll"), b" ", Word("paragraph", "lllllllll"),
    ])
    for unchanged in [b"", b"\r\n \t\r\n", "中文 Ελληνικά 🧑‍🚀 123\n".encode(), b"\xff\xc0\xaf\r\r\n"]:
        assert check.run(unchanged) == unchanged
    check.passed.append("empty and entirely non-Latin input pass through unchanged")

    data = payload([Word("Café", "Ulll"), b" widget WIDGET.\r\n\r\n", Word("he’ll", "lllll"), b"!\n"])
    expected = check.run(data)
    assert check.run(data) == expected
    assert check.run(data, "-") == expected
    with tempfile.TemporaryDirectory(prefix="sicero-cli-") as directory:
        path = Path(directory) / "input sample.txt"
        path.write_bytes(data)
        assert check.run(b"", str(path)) == expected
        assert check.run(b"", "--", str(path)) == expected
    variants = {check.run(data, seed=seed) for seed in range(8)}
    assert len(variants) > 1, "different seeds did not change sampled output"
    check.passed.append("seed reproducibility, seed variation, stdin/file/-- path parity")

    words = check.run(b"the " * 48).split()
    assert len(words) == 48 and all(re.fullmatch(rb"[a-z]{3}", word) for word in words)
    assert len(set(words)) > 1, "function words were all bound to one replacement"
    paragraphs = check.run(b"widget widget widget\n\n" * 12).split(b"\n\n")[:-1]
    assert all(len(set(paragraph.split())) == 1 for paragraph in paragraphs)
    assert len({paragraph.split()[0] for paragraph in paragraphs}) > 1, "bindings leaked between paragraphs"
    check.passed.append("function-word variation and paragraph-local content bindings")

    for args in [("--seed",), ("--seed", "-1"), ("--seed", "18446744073709551616"), ("--unknown",), ("-", "-")]:
        result = subprocess.run([str(check.binary), *args], input=b"", capture_output=True, timeout=5)
        assert result.returncode != 0 and b"sicero:" in result.stderr, (args, result)
    assert b"Usage: sicero" in subprocess.check_output([str(check.binary), "--help"])
    assert subprocess.check_output([str(check.binary), "--version"]).startswith(b"sicero ")
    check.passed.append("help/version and invalid CLI arguments")
    return [check.streaming(ending) for ending in [b"\n", b"\r\n", b"\r"]]


def benchmark(check: Check) -> dict:
    words = """The morning light crossed the workshop while curious builders arranged
    their tools upon the wooden table. Every small machine carried a different
    story about patience discovery and careful observation. Someone opened the
    window and listened to birds arguing above the garden. A notebook described
    the newest experiment with bright drawings strange symbols and several
    questions still waiting for answers. Before lunch the group tested another
    design measured each result and compared the numbers against earlier trials.
    Nothing hurried them except the delightful possibility that an ordinary
    afternoon could reveal something entirely unexpected beneath the familiar
    surface of their work. Tomorrow they would gather again with fresh questions
    and another pot of coffee.""".split()
    assert len(words) >= 100
    paragraph = (" ".join(words[:100]) + ".\n\n").encode()
    check.run(paragraph)
    results = {}
    for count, data, runs in [(100, paragraph, 7), (10_000, paragraph * 100, 3)]:
        samples = []
        for _ in range(runs):
            started = time.perf_counter()
            output = check.run(data)
            samples.append(time.perf_counter() - started)
            assert len(output.split()) == count
        median = statistics.median(samples)
        results[str(count)] = {
            "words": count, "bytes": len(data), "paragraphs": count // 100,
            "runs": runs, "samples_ms": [sample * 1000 for sample in samples],
            "median_ms": median * 1000, "min_ms": min(samples) * 1000,
            "max_ms": max(samples) * 1000, "words_per_second": count / median,
        }
    return results


def write_report(path: Path, result: dict) -> None:
    small, large = result["benchmarks"]["100"], result["benchmarks"]["10000"]
    lines = [
        "# Executable validation", "",
        f"Run at {result['timestamp']} on {result['machine']}.",
        "The tested executable was built with Zig ReleaseFast. Measurements include",
        "starting a new process, loading the embedded model, input/output pipes, and exit.",
        "One warm-up precedes measured runs; results describe this machine, not a guarantee.", "",
        "```sh", "zig build -Doptimize=ReleaseFast",
        "~/deck/m/skills/.venv/bin/python tools/check_cli.py --report docs/validation.md", "```", "",
        f"Binary SHA-256: `{result['binary_sha256']}`.", "",
        "The harness uses explicit known grapheme fixtures and independent byte/case",
        "expectations. It does not call the Zig tokenizer or import its implementation.", "",
    ]
    lines.extend(f"- Passed: {name}." for name in result["checks"])
    lines += ["", "| Input | Runs | Median | Range | Throughput |", "| --- | ---: | ---: | ---: | ---: |"]
    for sample in (small, large):
        lines.append(f"| {sample['words']:,} words / {sample['paragraphs']} paragraphs | {sample['runs']} | "
                     f"{sample['median_ms']:.2f} ms | {sample['min_ms']:.2f}–{sample['max_ms']:.2f} ms | "
                     f"{sample['words_per_second']:,.0f} words/s |")
    lines += ["", "Complete paragraphs were observed on stdout while stdin remained open:", ""]
    lines.extend(f"- {item['line_ending']}: {item['first_output_ms']:.2f} ms to first output."
                 for item in result["streaming"])
    lines += ["", "Timing samples are printed as JSON by the harness for inspection.", ""]
    path.write_text("\n".join(lines))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=ROOT / "zig-out/bin/sicero")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    binary = args.binary.resolve()
    if not binary.is_file():
        parser.error(f"binary does not exist: {binary}; build ReleaseFast first")
    check = Check(binary)
    streaming = exercise(check)
    benchmarks = benchmark(check)
    result = {
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "machine": platform.platform(), "python": platform.python_version(),
        "binary": str(binary), "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
        "checks": check.passed, "streaming": streaming, "benchmarks": benchmarks,
    }
    if args.report is not None:
        write_report(args.report, result)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()

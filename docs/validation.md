# Executable validation

Run at 2026-09-24T01:27:57.675386+00:00 on macOS-15.7.7-arm64-arm-64bit-Mach-O.
The tested executable was built with Zig ReleaseFast. Measurements include
starting a new process, loading the embedded model, input/output pipes, and exit.
One warm-up precedes measured runs; results describe this machine, not a guarantee.

```sh
zig build -Doptimize=ReleaseFast
~/deck/m/skills/.venv/bin/python tools/check_cli.py --report docs/validation.md
```

Binary SHA-256: `854a3fe9ed8e8cffe7a2c10354ca2a866a2406ffc0ed9d96a5018695dd665fc6`.

The harness uses explicit known grapheme fixtures and independent byte/case
expectations. It does not call the Zig tokenizer or import its implementation.

- Passed: Unicode grapheme widths, extended Latin, ligatures, exact mixed case.
- Passed: content-word bindings ignore case and retain each case mask.
- Passed: interior apostrophes are replaced positions; outer quotes survive.
- Passed: punctuation, whitespace, numbers, emoji and foreign scripts are byte exact.
- Passed: non-Latin marks and format bytes inside Latin graphemes survive.
- Passed: 1028-grapheme compound and canonical repeated-word binding.
- Passed: 17003-letter word spans the CLI read buffer.
- Passed: stdin EOF flushes a final paragraph without a trailing newline.
- Passed: empty and entirely non-Latin input pass through unchanged.
- Passed: seed reproducibility, seed variation, stdin/file/-- path parity.
- Passed: function-word variation and paragraph-local content bindings.
- Passed: help/version and invalid CLI arguments.
- Passed: LF paragraph flushes before EOF; fragmented-input parity.
- Passed: CRLF paragraph flushes before EOF; fragmented-input parity.
- Passed: CR paragraph flushes before EOF; fragmented-input parity.

| Input | Runs | Median | Range | Throughput |
| --- | ---: | ---: | ---: | ---: |
| 100 words / 1 paragraphs | 7 | 24.08 ms | 21.10–30.31 ms | 4,152 words/s |
| 10,000 words / 100 paragraphs | 3 | 951.94 ms | 854.67–1328.80 ms | 10,505 words/s |

Complete paragraphs were observed on stdout while stdin remained open:

- LF: 6.28 ms to first output.
- CRLF: 7.81 ms to first output.
- CR: 6.75 ms to first output.

Timing samples are printed as JSON by the harness for inspection.

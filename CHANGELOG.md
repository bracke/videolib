# Changelog

## 0.1.0-dev (unreleased)

### Foundation (M0–M3)

- Repository, Alire crates (library, tests, tools, public API smoke, examples), build modes and library
  kinds, CI on Linux, Windows and macOS, and the `check_all` quality gate with tooling self-tests.
- Common types and statuses, exact rational time with 128/256-bit intermediates, bounded UTF-8
  diagnostics, limit sets, cancellation tokens, memory and work budgets.
- Sources: files, memory and caller adapters (seekable or forward-only, short reads, live input), with a
  bounded look-back window and re-entrancy refusal.
- Bounded byte and bit readers (both bit orders, Exp-Golomb, prefix codes), plane geometry for all pixel
  formats, reference-counted frames and packets, the decoder state machine with back-pressure.
- Format detection, `Videolib.Formats.Probe_*`, `Videolib.Readers`, the YUV4MPEG2 demultiplexer with frame
  index seeking, and the raw video decoder.

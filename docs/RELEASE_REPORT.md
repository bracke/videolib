# Release report

**No release has been made.** The crate is 0.1.0-dev. Every feature milestone of the first release is complete
(M0 to M13, M15 to M18 and M22; M14, M23 and M24, added later, are too); release qualification, M19, is open. See ROADMAP.md.
`check_all --release` fails while M19 is open, by design.

## Gate state (2026-12-27, revision 2b7d4f4)

| Gate | State |
|---|---|
| `check_all` on Linux, development machine | 43 lanes passed, 0 failed, 1 pending (M19). zlib was a checkout with unpublished changes that were edited during the run; CI uses its published revision |
| Tests | 224 passed; 206 in the build without the AVC decoder |
| Library kinds | `static`, `static-pic` and `relocatable` build with the whole closure (DEPENDENCIES.md) |
| SPARK proof scope, fuzz smoke, support truth, public documentation, dependency review | passing, as lanes of `check_all` |
| Line coverage | 93.54 % (minimum 90 %, TESTING.md), measured before AAC, AC-3, ALAC, MP3 and MP2 audio were added and not repeated since |
| CI (`.github/workflows/ci.yml`: Linux, Windows, macOS) | revision 2b7d4f4, with AVC and AAC, passed on all three. AC-3, Opus in MP4, ALAC, MP3 and MP2 have not run in CI |
| Benchmarks | BENCHMARKS.md, measured on 2027-01-01 with every format built in, marks 5 of its targets as missed, all at 1080p: 60 pictures a second for noisy MJPEG, noisy VP9 and both FFV1 files, and 30 for noisy FFV1. AVC has no dataset |

## Open release obligations

- **Dependencies:** replace the path pins of imagelib, jpeglib, giflib, audiolib, zlib and textrender by released
  versions or pinned revisions, and build from a clean checkout without the sibling directories. The local zlib and
  textrender checkouts are newer than the reviewed revisions of DEPENDENCIES.md.
- **Codec review:** the owner's approval for distributing the AVC, AAC, AC-3, DTS, ALAC, MP3 and MP2 decoders is open, and so is the question
  whether the notice of 3GPP TS 26.410 restricts its use as a reference for AAC. The reviews of the other codecs are
  not recorded (CODEC_REVIEW.md).
- **Benchmarks:** record the current revision on an otherwise idle machine; the owner then accepts the missed targets or
  asks for more work.
- **Evidence:** measure coverage again; run extended fuzzing, the `ada_quality` report and `check_all --release`.
- **Publication:** release metadata, checksums and archived evidence (IMPLEMENTATION_PLAN.md, M19); the release itself
  needs the owner's approval.

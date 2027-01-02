# Release report

**No release has been made.** The crate is 0.1.0-dev. Every milestone of the plan is complete except release
qualification, M19, which is open, and HEVC (M20) and AV1 (M21), which come after the first release. See ROADMAP.md.
`check_all --release` fails while M19 is open, by design.

## Gate state (2027-01-02, revision 1b62f27)

| Gate | State |
|---|---|
| `check_all` on Linux, development machine | Last whole run on 2027-01-01, with the sources of bb1add3 before two comments were added: 53 lanes passed, 3 failed for those missing comments, 1 pending (M19). The lanes concerned (M0-03) have passed since. The whole gate was not repeated here for 1b62f27, which changes one file of the tests; CI ran it |
| CI (`.github/workflows/ci.yml`: Linux, Windows, macOS) | Revision 1b62f27 passed on all three: clean checkouts of videolib and of the newest published revisions of its sibling crates, then the whole gate |
| Tests | 528 passed with every format; 426 in the default build, which leaves out the formats that patents may cover (M40) |
| Library kinds | `static`, `static-pic` and `relocatable` build with the whole closure (DEPENDENCIES.md) |
| Build options | The library builds with and without the formats that patents may cover, and with and without the graphics card (`VIDEOLIB_VULKAN`) |
| SPARK proof scope, fuzz smoke, support truth, public documentation, dependency review | passing, as lanes of `check_all` |
| Line coverage | **Out of date:** 93.54 % (minimum 90 %, TESTING.md) was measured on 2026-12-27, before most formats, the network, the writers and the encoders were added |
| Benchmarks | Measured on 2027-01-01 with every format built in, before the player controls were added. BENCHMARKS.md marks 5 targets as missed, see below. AVC has no dataset |

### Missed speed targets

All at 1920x1080, as medians of five runs. A target needs the rate in decoding and in playback as a whole, no dropped
picture, and an end at most one picture's time late (16.7 ms at 60 pictures a second). No run dropped a picture.

| File | Target, pictures a second | Decoding | Playback as a whole | Late at the end, ms |
|---|---|---|---|---|
| `ffv1_noisy_1080p.mkv` | 60 | 22.43 | 19.96 | 969.4 |
| `ffv1_noisy_1080p.mkv` | 30 | 22.43 | 19.96 | 496.4 |
| `vp9_noisy_1080p.webm` | 60 | 61.34 | 59.50 | 47.4 |
| `ffv1_synthetic_1080p.mkv` | 60 | 65.39 | 59.76 | 0.4 |
| `mjpeg_noisy_1080p.avi` | 60 | 86.25 | 61.91 | 28.5 |

### Found and corrected since the last report

- On Windows the test program sometimes ended without a message. It died in the simulated camera of the RTSP tests, which
  went on using a socket after reading from it had timed out. The server now asks for data before it reads (1b62f27).
  The test concerned failed in 3 of about 300 repetitions on Windows before, and in none of 600 since. What happens
  inside Windows was not established. The RTSP code of the library itself does not read that way.

## Release criteria (M19)

| ID | State |
|---|---|
| M19-01 clean checkouts on three systems | Partly: CI builds and tests clean checkouts, but with the sibling crates beside them instead of fixed versions |
| M19-02 acceptance IDs, fixtures, support matrix | The lanes that check them pass |
| M19-03 coverage, proof, `ada_quality` | Open: coverage has to be measured again and `ada_quality` run |
| M19-04 extended fuzzing, vectors, benchmark | Open: only the short fuzz runs of the gate were made; the missed targets await the owner |
| M19-05 distribution and approval | Open, see below |

## Open release obligations

- **Dependencies:** replace the path pins of the sibling crates (`alire.toml`) by released versions or pinned revisions,
  and build without the sibling directories. None of these crates has a tagged release. The published revisions of
  these are newer than the reviewed ones of DEPENDENCIES.md, with changed library sources: zlib (19 commits), hostkit (7),
  imagelib (3), textrender (3) and jpeglib (2).
- **Codec review:** the owner's approval for distribution is not recorded for any format in CODEC_REVIEW.md. The formats that
  patents may cover are left out of the default build; that decides what is built, not what may be distributed. Open
  questions there:
  - whether the notice of 3GPP TS 26.410 restricts its use as a reference for AAC;
  - whether the two tables of numbers that audiolib's DTS decoder takes from FFmpeg (LGPL 2.1 or later) are protected,
    and what would follow for a distribution;
  - the reviews of MJPEG, FFV1, GIF and some audio codecs, which are not recorded.
- **Speed:** the owner accepts the missed targets or asks for more work.
- **Evidence:** measure coverage again; run extended fuzzing, the `ada_quality` report and `check_all --release`.
- **Publication:** release metadata, checksums and archived evidence (IMPLEMENTATION_PLAN.md, M19); the release itself
  needs the owner's approval.

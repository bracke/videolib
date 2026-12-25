# Roadmap and status

Milestones of docs/IMPLEMENTATION_PLAN.md §9. A milestone is **complete** only when every acceptance ID is
named by a passing test or `check_all` lane and `check_all` passes; `check_all` prints the others as PENDING.

| Milestone | Status | Notes |
|---|---|---|
| M0 Repository, standards and rules | complete, one blocker | crates, build modes, CI, `check_all` lanes M0-01..M0-04, tooling self-test. **Blocker:** the `static-pic` and `relocatable` kinds of `VIDEOLIB_LIBRARY_KIND` cannot build because jpeglib.gpr and giflib.gpr fix `Library_Kind` to `static`; needs an upstream change in those crates (owner approval). `check_all` reports it PENDING. |
| M1 Common types, sources, diagnostics, limits | complete | M1-01..M1-04; proof scope in SPARK.md |
| M2 Bitstream, frame and packet foundations | complete | M2-01..M2-04 |
| M3 YUV4MPEG2 and raw video | complete | M3-01..M3-04 |
| M4 AVI and MJPEG | complete | M4-01..M4-04 |
| M5 GIF animation | complete | M5-01..M5-04 |
| M6 EBML, Matroska, WebM | complete | M6-01..M6-04 |
| M7 ISO BMFF, MP4, QuickTime | complete | M7-01..M7-04. Owner decision (2026-12-25): obtain the specification elsewhere than ISO. The free 14496-12 edition needs an IEC webstore account, and the archived ITTF copy is licensed to one user only, so neither is used. Instead: the QuickTime File Format (Apple, online), the 14496-12/-15 box syntax and conformance files of the MPEG File Format Conformance framework (BSD-3-Clause-Clear, fetched at test time) and the VP codec ISO media binding; see STANDARDS.md. Decoded: MJPEG, VP8 and VP9 in MP4; raw RGB and MJPEG in QuickTime. Fragmented files wait for M17. |
| M8 Colour conversion and rendering | complete | M8-01..M8-04; `render_frame` example |
| M9 Indexing, seeking, thumbnails | complete | M9-01..M9-04 over Y4M, AVI (MJPEG, raw), GIF and Matroska; MP4 seeking is tested with M7 (M7-03, M7-04) |
| M10 Playback engine | complete | M10-01..M10-05; synchronous reference and one-worker asynchronous mode; `play_video` example |
| M11 FFV1 v3 | complete | M11-01..M11-04 in Matroska. Owner decision (2026-12-25): no FFV1 corpus with stated redistribution terms exists, so a test-only, documented offline oracle (§1.1) is used: `make_ffv1_oracle` encodes frames of the fixture generator with FFmpeg 6.1.1 (never run by `check_all` or the tests); the 15 outputs are committed with their SHA-256 (tests/fixtures/MANIFEST.md) and the expected samples are the generator's, since FFV1 is lossless. Four RFC 9043 points the text leaves open were settled by the oracle (docs/SPECIFICATION.md). Versions other than 3, depths other than 8 and transparency planes are refused (`Unsupported_Profile`). |
| M12 VP8 and IVF | complete | M12-01..M12-04 over IVF, WebM and Matroska. Owner decision (2026-12-25): the vp80-00..05 vectors (webm/vp8-test-vectors, pinned commit) are fetched at test time by `fetch_vectors` and never committed; all 61 decode to their frame digests. |
| M13 AVC restricted subset | dropped | Owner decision (2026-12-25): AVC decoding will not be implemented. AVC tracks stay detected and their packets delivered, never decoded (`Unsupported_Codec`). M17-03 (AVC reordered playback across fragments) and M13-dependent parts of M7-04 are reduced accordingly. |
| M14 MPEG-1/2 video | dropped | Owner decision (2026-12-25): MPEG-1/2 video decoding will not be implemented; such tracks are reported `Unsupported_Codec`. |
| M15 VP9 profile 0 | complete | M15-01..M15-04 over IVF, WebM and Matroska. Owner decision (2026-12-25): the libvpx vp90-2 test vectors are fetched at test time by `fetch_vectors` (libvpx test-data list pinned at commit `58d53b38`) and never committed; all 304 streams decode to their frame digests and the 20 invalid streams end with a status. Profiles 1 to 3 are refused (`Unsupported_Profile`). |
| M16 Subtitles and audio packets | complete | M16-01..M16-04 over SRT, WebVTT, Matroska/WebM text tracks and Matroska and AVI audio; `play_video --subtitles`. M16 names M7 as a dependency only for MP4 timed text: since M7, `tx3g`, `text` and `wvtt` tracks are reported and their packets delivered, not parsed into cues (`Unsupported_Codec`). |
| M17 Fragmented MP4, compatibility closure | complete | M17-01..M17-04. Owner decision (2026-12-25) on M17-03: since AVC decoding is dropped (M13), "AVC reordered playback across fragments" is checked without decoding: AVC packets of fragmented files come in decode order with the presentation times of the conformance corpus's reference dumps (and of generated files with reordered I P B B groups across fragments); the seek half stands as planned, through the bounded fragment scan, with every `sidx` verified. M17-04: every remaining required binding of §3.2 has an independent sample, 16 of them written offline by FFmpeg under the M11 oracle decision (tests/fixtures/interop/); VP8 in MP4, beyond the required matrix, has none (FFmpeg cannot write it) and is listed as verified by generated files only. |
| M18 Performance, concurrency, memory | not started | next: M17 is complete. Its golden-vector re-runs (M18-04) and per-codec targets cover the decoders that exist (MJPEG, GIF, raw, FFV1, VP8, VP9); AVC and MPEG-1/2 are dropped. The M10 benchmark tool exists (`benchmark_video`). |
| M19 Release qualification | blocked | depends on M0–M18; M19-05 also needs the open distribution decisions closed (M13 and M14 are dropped). Not release-ready. |
| M20 HEVC, M21 AV1 | post-0.1 | separately versioned |

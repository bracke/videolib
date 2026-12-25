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
| M7 ISO BMFF, MP4, QuickTime | blocked | **blocker:** ISO/IEC 14496-12/14/15 must be acquired and pinned in STANDARDS.md (the milestone entry requirement); the owner decides the purchase or the use of the ISO publicly available edition of 14496-12. M8 proceeded meanwhile (no dependency on M7). |
| M8 Colour conversion and rendering | complete | M8-01..M8-04; `render_frame` example |
| M9 Indexing, seeking, thumbnails | complete | M9-01..M9-04 over Y4M, AVI (MJPEG, raw), GIF and Matroska; MP4 joins when M7 is unblocked |
| M10 Playback engine | complete | M10-01..M10-05; synchronous reference and one-worker asynchronous mode; `play_video` example |
| M11 FFV1 v3 | blocked | RFC 9043 available. **Blocker:** no independent FFV1 conformance corpus exists with stated redistribution terms (checked 2026-12: RFC 9043 ships none; the IETF cellar repository holds the text only). §12 rules generated round-trips insufficient for FFV1. **Proposed action:** the owner approves either a test-only, documented offline oracle (§1.1 exception) or a licensed corpus; the decoder starts then. |
| M12 VP8 and IVF | blocked | RFC 6386 available. **Blocker:** the vp80-00..05 test vectors (webm/vp8-test-vectors, 61 IVF files with per-frame MD5) carry no licence or redistribution statement in their repository (reviewed 2026-12). **Proposed action:** the owner obtains or accepts their terms (or approves fetching them at test time without committing them); the decoder starts then. |
| M13 AVC restricted subset | planned | **blocker:** H.264.1 conformance access and distribution review |
| M14 MPEG-1/2 video | planned | **blocker:** ISO/IEC 11172-2 purchase; 13818-4 conformance access |
| M15 VP9 profile 0 | blocked | specification v0.7 available. **Blockers:** depends on M12; the vp90-2-* vectors are distributed with libvpx test data without a separate licence statement, same review as M12. |
| M16 Subtitles and audio packets | complete | M16-01..M16-04 over SRT, WebVTT, Matroska/WebM text tracks and Matroska and AVI audio; `play_video --subtitles`. M16 names M7 as a dependency only for MP4 timed text (`tx3g`, `wvtt`), which joins when M7 is unblocked. |
| M17 Fragmented MP4, compatibility closure | blocked | depends on M7 (containers.mp4) and on M11–M15 for the codec matrix of task 3 and M17-03 (AVC reordered playback across fragments); cannot start until M7 is unblocked. |
| M18 Performance, concurrency, memory | blocked | depends on M17; its golden-vector re-runs (M18-04) and per-codec targets need the M11–M15 decoders. The M10 benchmark tool exists (`benchmark_video`) for the formats verified now. |
| M19 Release qualification | blocked | depends on M0–M18; M19-05 also needs the open distribution decisions (M7, M11–M15) closed. Not release-ready. |
| M20 HEVC, M21 AV1 | post-0.1 | separately versioned |

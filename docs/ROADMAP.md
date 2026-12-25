# Roadmap and status

Milestones of docs/IMPLEMENTATION_PLAN.md §9. A milestone is **complete** only when every acceptance ID is
named by a passing test or `check_all` lane and `check_all` passes; `check_all` prints the others as PENDING.

| Milestone | Status | Notes |
|---|---|---|
| M0 Repository, standards and rules | complete, one blocker | crates, build modes, CI, `check_all` lanes M0-01..M0-04, tooling self-test. **Blocker:** the `static-pic` and `relocatable` kinds of `VIDEOLIB_LIBRARY_KIND` cannot build because jpeglib.gpr and giflib.gpr fix `Library_Kind` to `static`; needs an upstream change in those crates (owner approval). `check_all` reports it PENDING. |
| M1 Common types, sources, diagnostics, limits | complete | M1-01..M1-04; proof scope in SPARK.md |
| M2 Bitstream, frame and packet foundations | complete | M2-01..M2-04 |
| M3 YUV4MPEG2 and raw video | complete | M3-01..M3-04 |
| M4 AVI and MJPEG | planned | needs OpenDML 1.02 text (STANDARDS.md) |
| M5 GIF animation | planned | giflib integration |
| M6 EBML, Matroska, WebM | planned | RFC 8794 and RFC 9559 available |
| M7 ISO BMFF, MP4, QuickTime | planned | **blocker:** ISO/IEC 14496-12/14/15 must be acquired |
| M8 Colour conversion and rendering | planned | `Videolib.Colour` exists; its acceptance tests (M8-01..04) and `Videolib.Rendering` are outstanding |
| M9 Indexing, seeking, thumbnails | planned | packet-level Y4M seeking already verified (M3) |
| M10 Playback engine | planned | |
| M11 FFV1 v3 | planned | RFC 9043 available; conformance corpus to be identified (CONFORMANCE.md) |
| M12 VP8 and IVF | planned | RFC 6386 available; test-vector terms to be reviewed |
| M13 AVC restricted subset | planned | **blocker:** H.264.1 conformance access and distribution review |
| M14 MPEG-1/2 video | planned | **blocker:** ISO/IEC 11172-2 purchase; 13818-4 conformance access |
| M15 VP9 profile 0 | planned | specification v0.7 available; test-vector terms to be reviewed |
| M16 Subtitles and audio packets | planned | |
| M17 Fragmented MP4, compatibility closure | planned | depends on M7 |
| M18 Performance, concurrency, memory | planned | |
| M19 Release qualification | planned | |
| M20 HEVC, M21 AV1 | post-0.1 | separately versioned |

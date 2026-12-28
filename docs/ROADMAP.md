# Roadmap and status

Milestones of docs/IMPLEMENTATION_PLAN.md §9. A milestone is **complete** only when every acceptance ID is
named by a passing test or `check_all` lane and `check_all` passes; `check_all` prints the others as PENDING.

| Milestone | Status | Notes |
|---|---|---|
| M0 Repository, standards and rules | complete | crates, build modes, CI, `check_all` lanes M0-01..M0-04, tooling self-test. The `static-pic` and `relocatable` kinds build since jpeglib and giflib select theirs (2026-12-26): `check_all` builds the smoke crate with the whole closure in each kind and runs it on Linux. |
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
| M13 AVC restricted subset | complete | M13-01..M13-12. Dropped by owner decision 2026-12-25, taken up again by owner decision 2026-12-27. Progressive and interlaced video of 8 to 10 bits, gray, 4:2:0 and 4:2:2, of the Baseline, Main, Extended, High, High 10 and High 4:2:2 profiles in MP4, QuickTime, Matroska and AVI (extended from progressive 8-bit 4:2:0 by owner decision 2026-12-27); 187 ITU-T conformance streams decode bit-exactly (fetched at test time by `fetch_vectors`, never committed). Owner decision 2026-12-28 added 4:4:4, up to 14 bits, lossless coding, data partitioning and SI slices, verified by 20 committed streams of independent encoders (docs/CONFORMANCE.md). The decoder is in the default build (owner decision 2026-12-27); `VIDEOLIB_AVC=disabled` leaves it out, because no patent licence comes with it (docs/CODEC_REVIEW.md); `check_all` runs the whole suite in both builds. Not decoded: the scalable and multiview extensions, whose base layer or view is. |
| M14 MPEG-1/2 video | planned, after 0.1 | Dropped by owner decision 2026-12-25, planned again by owner decision 2026-12-28, with interlaced video and 4:2:2. Until then such tracks are `Unsupported_Codec`. |
| M15 VP9 profile 0 | complete | M15-01..M15-04 over IVF, WebM and Matroska. Owner decision (2026-12-25): the libvpx vp90-2 test vectors are fetched at test time by `fetch_vectors` (libvpx test-data list pinned at commit `58d53b38`) and never committed; all 304 streams decode to their frame digests and the 20 invalid streams end with a status. Profiles 1 to 3 are refused (`Unsupported_Profile`). |
| M16 Subtitles and audio packets | complete | M16-01..M16-04 over SRT, WebVTT, Matroska/WebM text tracks and Matroska and AVI audio; `play_video --subtitles`. M16 names M7 as a dependency only for MP4 timed text: since M7, `tx3g`, `text` and `wvtt` tracks are reported and their packets delivered, not parsed into cues (`Unsupported_Codec`). |
| M17 Fragmented MP4, compatibility closure | complete | M17-01..M17-04. Owner decision (2026-12-25) on M17-03: since AVC decoding was dropped at the time (M13), "AVC reordered playback across fragments" is checked without decoding: AVC packets of fragmented files come in decode order with the presentation times of the conformance corpus's reference dumps (and of generated files with reordered I P B B groups across fragments); the seek half stands as planned, through the bounded fragment scan, with every `sidx` verified. M17-04: every remaining required binding of §3.2 has an independent sample, 16 of them written offline by FFmpeg under the M11 oracle decision (tests/fixtures/interop/); VP8 in MP4, beyond the required matrix, has none (FFmpeg cannot write it) and is listed as verified by generated files only. |
| M18 Performance, concurrency, memory | complete | M18-01..M18-04. Decoder helper tasks under one `Max_Workers` budget (VP9 tile columns and loop-filter rows, VP8's row wavefront, FFV1 slices, MJPEG pictures; `Decoders.Configure (Workers)`, `Session_Options.Decode_Workers`), the serial path kept as reference and compared with 2 and 4 workers on the VP8, VP9 and FFV1 corpora, damaged copies included; serial speed-ups in VP8 and VP9 prediction, VP9 transforms and loop filter, FFV1 lines and range coding and a direct 8-bit render path, all checks on. Owner decision (2026-12-25) extended to the benchmark data: the M18-03 datasets are encoded offline by FFmpeg (`make_benchmark_samples`, pinned SHA-256, not committed). docs/BENCHMARKS.md records the medians and marks the targets missed; those are for owner review (plan M18 task 5), not fixed by disabling checks. |
| M22 Audio decoding through audiolib | complete | M22-01..M22-04. Owner decision 2026-12-26: the core depends on audiolib and decodes audio tracks (`Videolib.Audio`, `Playback.Next_Audio_Samples`); PCM, FLAC, Vorbis, Opus and (2026-12-27) AAC (LC, Main, SSR and LTP), AC-3, Enhanced AC-3, ALAC, DTS (the core), MP3, MP2 and ADPCM with 67 FFmpeg-written samples (exact for PCM, FLAC and ALAC, the libopus, libvorbis and FFmpeg AAC, DTS, MP3 and MP2 decoders within 2**-14, its AC-3 decoders up to their noise), CodecDelay and DiscardPadding applied, decoder reset at each flush; MP4 and QuickTime seeks now start the other tracks at the sample covering the landing. Not decoded: HE-AAC (its AAC-LC part is, when signalled compatibly), DTS extensions; no sound output (the application's). `play_video --audio-wav`. |
| M19 Release qualification | next | depends on M0–M13, M15–M18 and M22 (complete); M19-05 also needs the open distribution decisions closed (docs/CODEC_REVIEW.md). Not release-ready. |
| M20 HEVC, M21 AV1 | post-0.1 | separately versioned |
| M23 MPEG-4 Part 2 (Xvid, DivX), H.263 | complete | M23-01..M23-04. MPEG-4 Simple and Advanced Simple profiles, H.263 with its annexes, Sorenson H.263, Microsoft MPEG-4 versions 1 to 3 (DivX 3), in AVI, Matroska, MP4 and QuickTime. ISO's own conformance streams are not used, because their download asks for the acceptance of a licence; the evidence is files made by FFmpeg and Xvid and files of FFmpeg's test suite |
| M24 MPEG transport and program streams | planned, after 0.1 | television recordings, DVD and Blu-ray files |
| M25 VP9 profiles 1 to 3, HDR | planned, after 0.1 | 10 and 12 bits, 4:4:4, tone mapping |
| M26 Deinterlacing and filters | planned, after 0.1 |  |
| M27 FFV1 completed | planned, after 0.1 | all versions, up to 16 bits, alpha |
| M28 Ogg, Theora, FLV | planned, after 0.1 |  |
| M29 ASF and VC-1 | planned, after 0.1 | WMV 9; WMV 7/8 and WMA have no public specification |
| M30 ProRes, DNxHD, MXF | planned, after 0.1 |  |
| M31 Styled and picture subtitles | planned, after 0.1 | ASS, PGS, VobSub, DVB, captions |
| M32 Remaining audio formats | planned, after 0.1 | HE-AAC, DTS-HD, TrueHD and others, through audiolib |
| M33 Decoding on the graphics card | planned, after 0.1 | Vulkan, H.264 first, then VP9; optional crate; needs an exception to §1.1 |
| M34 Video over the network | planned, after 0.1 | HTTP, HLS, DASH, RTSP; crate of its own on httpclient |
| M35 Writing files without encoding | planned, after 0.1 | crate of its own; the core stays read-only |
| M36 Lossless and picture encoders | planned, after 0.1 | FFV1, Motion JPEG, GIF, FLAC |
| M37 Lossy encoders and conversion | planned, after 0.1 | H.264, VP8, VP9, Opus, AAC |
| M38 Encoding on the graphics card | planned, after 0.1 | Vulkan |
| M39 Scalable and 3D H.264 | planned, after 0.1 |  |

M14 and M23 to M39 were planned by owner decision 2026-12-28: what FFmpeg, GStreamer and libVLC offer that videolib
lacks, as compared feature by feature that day, except HEVC and AV1, which stay M20 and M21. M23 is implemented, the others are not. The plan suggests this order: M23, M14,
M24, M25, M26, M33, M31, M32, M27, M28, M29, M30, M34, M35, M36, M37, M38, M39.

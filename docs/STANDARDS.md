# Standards register

Specifications used for each implemented format, with the exact edition and the clauses the code follows.
Documents are referenced, not copied or redistributed. A milestone may start only when its documents are
available here; an inaccessible normative document is recorded as a blocker in ROADMAP.md.

| Area | Document | Edition used | Status |
|---|---|---|---|
| YUV4MPEG2 | No normative standard exists. The subset implemented is defined in FORMAT_SUPPORT.md and SPECIFICATION.md: header line `YUV4MPEG2` followed by space-separated parameters W, H, F (rate n:d), A (sample aspect n:d), I (p, t, b, m, ?), C (chroma), X (extensions), terminated by LF; each frame is a `FRAME` line (optional parameters, LF) followed by Y, Cb, Cr planes in that order, 8 bits per sample, chroma sizes rounded up. | Documented convention as implemented in M3 | Used (M3) |
| Raw planar and packed layouts | Pixel layouts of `Videolib.Pixel_Formats` (planar YCbCr orders I420 and YV12, packed YUY2 = Y0 U Y1 V, RGB/BGR byte orders, 16-bit little-endian storage); for AVI DIBs, the BITMAPINFOHEADER rules of the AVI RIFF reference (bottom-up rows, 4-byte alignment) | Microsoft AVI RIFF file reference, retrieved 2026-12 | Used (M3, M4) |
| Colorimetry code points | ITU-T H.273 (code points for matrix, primaries, transfer); ITU-R BT.601-7, BT.709-6, BT.2020-2 for Kr/Kb | H.273 (V2, 2021); BT.601-7; BT.709-6; BT.2020-2 | Used (M8): `Videolib.Colour` and `Videolib.Rendering`; chroma sample locations per H.273 §8.7 (chroma_sample_loc_type 0 to 5, 0 when unsignalled) |
| EBML | RFC 8794: VINTs (§4), element data sizes and unknown sizes (§6), header (§11.2), CRC-32 and Void (§11.3) | March 2020 | Used (detection, M6) |
| Matroska | RFC 9559: Segment structure (§5), block structure and lacing (§10), timestamps (§11), content encoding (§5.1.4.1.31) | October 2024 | Used (M6) |
| WebM | WebM container guidelines, webmproject.org: allowed codecs and elements | as retrieved at M6 | Used (M6) |
| AVI / OpenDML | Microsoft AVI RIFF file reference (avih, strh, strf, idx1 and AVIIF flags, chunk padding); OpenDML AVI File Format Extensions (AVIX, `indx` super index, `ix##` standard index with bit 31 non-key flag, `dmlh`, `vprp`) | AVI RIFF reference retrieved 2026-12; OpenDML 1.02 (1996) | Used (M4) |
| ISO BMFF / MP4 | ISO/IEC 14496-12 (no-charge edition, approved by the owner), 14496-14, 14496-15 | 14496-12: Ed. 8 (2026-04), to be pinned when obtained; 14496-14 and -15: purchase required | Pending (M7); access is a milestone entry requirement |
| QuickTime | QuickTime File Format, Apple developer documentation | as retrieved at M7 | Pending (M7) |
| JPEG / MJPEG | ITU-T T.81 (decoding by jpeglib; marker syntax B.1, Annex K.3 typical Huffman tables used for MJPEG pictures that omit DHT); MJPEG `AVI1` APP0 field polarity per the OpenDML MJPEG description | T.81 (09/92) | Used (M4) |
| GIF | GIF89a specification (CompuServe, 31 July 1990): block syntax sections 17 to 27 for framing, section 23 for disposal and delay, appendix E for interlacing; GIF87a for the older header. Pixels decoded and composed by giflib. NETSCAPE2.0 application extension for the repetition count (de facto convention, not part of GIF89a) | GIF89a (1990) | Used (M5) |
| FFV1 | RFC 9043 | August 2021 | Pending (M11) |
| VP8 | RFC 6386: bool decoder (§7), frame header (§9, §19), modes and probabilities (§11, §16, §17), tokens (§13), dequantisation and transforms (§14), loop filter (§15), inter prediction (§18); the section 20 reference source as the reading of the normative text | November 2011 | Used (M12); conformance vectors fetched at test time (docs/TESTING.md) |
| IVF | No normative standard; the layout is recorded in SPECIFICATION.md (32-byte DKIF header, 12-byte frame headers, little-endian) | — | Used (M12); detection: `DKIF` and a header length of at least 32 |
| VP9 | VP9 Bitstream & Decoding Process Specification v0.7: uncompressed and compressed headers (§6.2, §6.3, §7.2, §7.3), tiles, partitions, modes and tokens (§6.4, §7.4, §9.3), bool decoder (§9.2), motion vector prediction (§6.5), probability adaptation (§8.4), intra and inter prediction (§8.5), reconstruction and transforms (§8.6, §8.7), loop filter (§8.8), reference update (§8.10), superframes (Annex B), tables (§10) | v0.7, 22 February 2017 (the v0.6 text of 31 March 2016 reads the same in every section used) | Used (M15); conformance vectors fetched at test time (docs/TESTING.md) |
| AVC | ITU-T H.264 | — | Not used: M13 dropped (owner decision) |
| MPEG-1/2 video | ISO/IEC 11172-2; ITU-T H.262 | — | Not used: M14 dropped (owner decision) |
| WebVTT | W3C WebVTT: The Web Video Text Tracks Format (file structure, timestamps, cue settings as text, cue text tags and character references) | W3C Candidate Recommendation, 4 April 2019 | Used (M16) |
| SRT | No normative standard; the SubRip convention (numbered blocks, `HH:MM:SS,mmm --> HH:MM:SS,mmm`, blank-line separated) as recorded in SPECIFICATION.md | — | Used (M16) |
| Matroska subtitles | Matroska Media Container Codec Specifications, draft-ietf-cellar-codec-14 §5.2 (S_TEXT/UTF8) and §5.4 (S_TEXT/WEBVTT: CodecPrivate header, BlockAdditional settings and identifier); RFC 9559 BlockAdditions | draft 14, December 2024 | Used (M16) |

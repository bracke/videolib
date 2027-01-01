# Testing

## Running

```
alr test                                             # build tests/ and run the whole suite
alr --chdir=tests exec -- ./bin/videolib_tests M3-   # routines whose name contains "M3-" (any case)
```

The runner exits nonzero when any assertion fails, any routine raises, or the arguments select nothing.

`alr --chdir=tools exec -- ./bin/check_all --only M0-03 fuzz` runs only the gate's lanes whose label contains
one of the words. The test suite, fuzz, proof and GNATdoc lanes are skipped while their inputs (the library's
sources and those of the crates it builds on, the tests or tools, the fixture manifest) are those they last
passed with, as recorded under obj/gate-stamps; `--fresh` and `--release` run them anyway. Independent lanes
run side by side.
Every routine's name starts with the acceptance ID it evidences; `check_all` verifies that each acceptance
ID of a completed milestone is named by a routine or a lane.

## Suite

| Package | Routines |
|---|---|
| `Videolib.Testing.Test_Foundation` (M1) | M1-01 exact rational conversions without drift; M1-02 memory and file sources; M1-02 adapter sources (short reads, forward-only, failures, cancellation, live input); M1-02 re-entrant adapter use refused; M1-03 memory budget with rollback and injected failure; M1-03 work limit, cancellation and deadline; M1-03 bounded diagnostics and limit policy; M1-04 checked arithmetic; M1-04 detection of random bytes never raises |
| `Videolib.Testing.Test_Core` (M2) | M2-01 bit order, Exp-Golomb, VLC and boundaries; M2-02 plane geometry, odd sizes, maxima and aliasing; M2-02 read-only plane views and checked copies; M2-03 frames outlive their decoder, exhaustion is bounded; M2-04 decoder state machine with a delaying fake codec |
| `Videolib.Testing.Test_Recognition` | M1-02 source states, positions, leases, impossible counts and forward-only skipping; M1-04 container signatures with near misses, extension hints, probing by path, supported extensions and media types against the capability table; M4-01 AVI codec tags and unsupported DIB depths; M4-01 AVC (alone and with sound), sound only, 8-bit RGB and encrypted media refused by every way of opening, probing, playing and extracting thumbnails, with the reason, nothing held and the source given back, and one playable track among others enough; M8-01 colour code points, codec over container colour, identity, YCgCo, FCC, 240M and 2020 conversions and their refusals |
| `Videolib.Testing.Test_Robustness` | sweeps over the generated and committed files of every container up to 16 KiB: M1-02 a read failure at every call (at some 250 of them in longer files), seekable and forward-only, is an I/O error; M1-02 sources that give 5, 6 or 7 bytes at a time have the packets of the whole file; M1-03 cancellation at some 60 calls, and every memory, work, probe, index, packet, metadata, track, depth, side and scan bound at 42 sizes; M1-04 a file cut at up to 500 evenly spaced lengths gives the whole file's packets up to the cut, and damage to any field in its first 1400 and last 400 bytes a status and, when refused as damaged, a diagnostic; M4-03 and M5-03 damaged packets, memory bounds and sizes given to the MJPEG, raw and GIF decoders |
| `Videolib.Testing.Test_Y4M` (M3) | M3-01 every chroma mode, rate and odd size decodes exactly; M3-01 header metadata, interlace and high depth explicit; M3-01 forward-only partial reads; M3-02 exact samples for every raw format, stride and padding; M3-02 chroma order and odd-width rules; M3-03 counts, EOF and truncation without fabrication; M3-03 every catalogue fixture yields its frame count; M3-03 Y4M frame-index seeking; M3-04 probe bounds and capability truth |
| `Videolib.Testing.Test_AVI` (M4) | M4-01 raw DIB bottom-up/top-down, YUY2, I420, YV12 pixels and times; M4-01 MJPEG with audio: tracks, dropped frame, times, pixels; M4-01 odd RIFF padding, INFO metadata and duration; M4-02 idx1 relative/absolute and OpenDML offsets; M4-02 malformed and cyclic indexes fall back to a verified scan; M4-02 lazy scan index, index and work limits; M4-02 seeking on the index; M4-03 baseline, progressive, gray, 12-bit and 4:1:1 MJPEG; M4-03 omitted Huffman tables: Annex K or explicit refusal; M4-03 truncated pictures and unsupported fields are explicit; M4-03 capability table claims the verified AVI bindings; M4-04 logical AVI beyond 4 GiB through a sparse adapter |
| `Videolib.Testing.Test_GIF` (M5) | M5-01 global and local palettes, interlace, transparency and disposal 0 to 3, pixel exact; M5-02 zero and nonzero delays, repetition metadata and no-progress protection; M5-02 no stale canvas after reset; M5-03 truncated LZW, oversized canvas, extension flood, cancellation, bounded giflib memory; M5-04 seeking replays composed frames; final frame and end of stream; M5-04 capability table claims the verified GIF binding |
| `Videolib.Testing.Test_Matroska` (M6) | M6-01 EBML header, Segment metadata, unknown-size Segment and Clusters; invalid VINTs, sizes, nesting, essential fields, CRC and every truncation; M6-02 lacing, signed relative times, durations, tracks: packets exact and decoded; invalid blocks and lace sizes; metadata, field and track bounds; M6-03 cue validation and key-block scan fallback; cyclic SeekHead, cue and SeekHead bombs, scan limits; non-seekable sequential reading; M6-04 WebM differentiation and restrictions; encryption, compression and codec mappings explicit; capability table |
| `Videolib.Testing.Test_MP4` (M7, M17) | M7-01 hand-written sample tables (movie box first and last, `stsz`, constant size, `stz2` 4/8/16, `stco` and `co64`, 64-bit box and header sizes, two interleaved tracks, QuickTime without `ftyp`, media data to the end) and the catalogue files to exact packets (payload, offset, PTS, DTS, duration, sync, index); signed composition offsets in `ctts` v1, QuickTime v0 and MP4 v0; the 39 MPEG conformance files against the tables of their GPAC dumps, track by track, fragmented files refused. M7-02 empty and media edits in `elst` v0 and v1, five refused edit lists, variable frame rate, known and unknown durations; the eight orientation matrices, movie composition, a scaling matrix refused, `pasp`, `nclx`, display size, language, disabled and three tracks. M7-02 the packet from which a seek starts MP3 and MP2 tracks, at several rates, bit rates and near the start; M7-03 box sizes below the header, beyond the parent and the file, no and two movie boxes, `mvex`, `moof`, `cmov`, stray bytes and the QuickTime terminator, the depth limit, a track without `mdhd`, every truncation; inconsistent `stts`, `stsc`, `stco`, `stss`, `stsz`, `ctts`, `stz2`, chunks before and samples beyond the media data, external data, protected, RGB depth 32 and unknown entries; 120 000 samples read through windows within bounded memory, seek and read after it, work and track limits, forward-only sources with the movie first and last. M7-04 MOV raw RGB decoded exactly, JPEG in MOV and MP4 (and `mp4v` of object type JPEG) against jpeglib, QuickTime sound descriptions v0 to v2 and MP4 sound entries, MPEG audio via `esds` and `wave`, timed text; `avcC` kept with NAL length 1, 2 and 4 framing, length 3 refused, `avc1` and `avc3`; capability claims; a VP8 and a VP9 vector rewritten as MP4 decoded to the golden digests, seeked and played; M17-01 fragments with every default rule (trex, tfhd, per sample, first-sample-flags), explicit, movie-fragment and implicit bases, continuing runs, two tracks, signed composition offsets, sample tables followed by fragments, exact packets; M17-01 the seven fragmented conformance files against their dumps with every `tfra` entry; M17-02 forward-only fragment delivery, missing movie box and defaults, unknown track, missing `mfhd`, `duration-is-empty`, description indexes, data outside the media data, negative and overflowing offsets and times, encryption, undefined flags, a second sample description, index, work and truncation limits, data behind a `moof` on a forward-only source; M17-03 every seek mode at targets across the sample tables and six fragments with a verified and a wrong `sidx`, AVC packets in decode order with reordered presentation times across fragments and NAL framing checked, seeks to every sync sample of the fragmented conformance files |
| `Videolib.Testing.Test_Rendering` (M8) | M8-01 matrix and range vectors at 8, 10 and 12 bits against an independent implementation of the documented arithmetic and the exact formula, edge clamps; chroma siting at every H.273 location and nearest chroma, odd sizes; every native format, depth normalisation, fallback and caller override; M8-02 crop, all eight orientations, sample aspect, fit, no upscale, exact size; M8-03 straight RGBA `Imagelib.Image` (PNG round trip through imagelib), GIF and Y4M frames end to end, caller strides; M8-04 invalid geometry, HDR, interlace, unconverted matrix, limits, memory and work budgets, cancellation; M25-02 PQ and HLG against the formulas in floating point, for three sets of primaries and four peaks, every way to render an HDR frame reported, the same picture on 1 to 8 tasks and into caller storage; M25-03 16-bit pictures: values, turned, scaled |
| `Videolib.Testing.Test_Seeking` (M9) | M9-01 every seek mode at targets on, between, before and after frames, compared with an independent linear pass (pixels by plane hash, times, exactness), with forward and backward steps: Y4M (also against the generator's samples), MJPEG AVI with idx1, OpenDML, no index and a malformed index, GIF, Matroska without cues; non-seekable refusal; M9-02 thumbnails by time, nearest, fraction (also unknown duration and invalid fraction), scaling equal to `Imagelib.Scale` of the rendered frame, unknown frame time; M9-03 pre-roll bound, cancellation, read failure during pre-roll, bytes read, outside reset and seek, no stale held frame; M9-04 200 seeks over 25 open/close cycles with zero accounting after close, retained frames charged until released, a delaying fake decoder with drain and backward steps across key frames |
| `Videolib.Testing.Test_Playback` (M10) | M10-01 variable frame rate on a manual clock at exact due times, gaps, a nanosecond early, rates 2 and 1/4 and refused rates, pause and resume, timeline and clock discontinuities, frames without times and a fallback rate, drain of a delaying fake decoder; M10-02 commands before the first Poll, seeks with new generations and no frame of the old queue, seeks after the end and beyond it, paused steps both ways across sync points, track switch at the position, no loop, loop count, signalled loops, zero-duration GIF, endless loop and Stop; M10-03 bounded queue, late frames never early, the end reached by a caller whose clock stands still while Buffering, prompt Close, 1000 open/seek/close cycles with zero accounting, frames kept after Close; M10-04 identical frames, clocks, events and counters in both modes over four bindings, late drop only on request; M10-05 unsupported variants refused by Open from the first frame, damaged and later frames reported when reached, raw, AVI MJPEG, GIF and Matroska rendered end to end, audio reported, no MP4 claim, wrong states, event backpressure. `Videolib.Testing.Fake_Codecs` holds the delaying fake decoder used by M9 and M10 |
| `Videolib.Testing.Test_FFV1` (M11, M27) | M11-01 every oracle file in every sample layout and entropy mode to the generator's exact samples, times and key flags, with coverage of slices, CRCs, initial states and non-key frames; M11-02 a non-key frame without its key, resumption at the next key, context reset across key frames, `slice_size` past the frame, a missing slice, a frame without footers, a damaged slice and slice CRC, `error_status`, recovery; M11-03 Matroska seeking in every mode around every frame and synchronous and asynchronous playback sessions with session seeks, exact; M11-03 records built by the fixture range encoder with every unsupported version, depth and invalid parameter, CRC and truncation, `Max_Metadata_Field`; M11-04 work, side, pixel and memory bounds, 25 rounds of mutated and truncated frames per file, 30 mutated records with valid CRCs per file against the real frames, the capability table; M27-01 every layout in versions 0, 1 and 3 with every coder, 19 layouts of the fixture encoder and parameters that change at key frames; M27-02 seeks and playback in AVI, QuickTime and MP4 with and without a record, damaged frames of versions 0 and 1 (alpha planes, 4:1:1, 4:1:0 and deep RGB are checked by M27-01 routines of `Test_Rendering` and `Test_Filters`) |
| `Videolib.Testing.Test_VP8` (M12) | M12-01 every stream of the pinned VP8 corpus to its MD5 frame digests and sizes; M12-02 synthetic golden/altref refresh and copies, hidden frame, sign bias, probability persistence, empty partitions at three sizes and versions 1 to 3 against independently computed pictures, and the corpus vectors that use them; segmentation and loop filter vectors; dimension changes at key frames (synthetic and corpus); missing and broken references with recovery after Reset; M12-03 IVF time base, 64-bit timestamps, unknown count and longer headers; exact seeking in every mode on IVF, WebM and Matroska; forward-only reads of 1 and 7 bytes; truncated and invalid IVF headers and frames, unknown FourCC, VP8 versions 4 to 7; M12-04 cut and corrupt frames, partition bounds, size, reference and memory limits, an impossible arithmetic code start, deterministic corruption of synthetic and corpus streams, cancellation, work limits and capability claims |
| `Videolib.Testing.Test_VP9` (M15, M25) | M15-01 every stream of the pinned libvpx VP9 corpus to its MD5 frame digests, in groups that together hold all 304: key, inter and intra-only frames at every quantizer (lossless at 0) and skip streams; every frame size from 2 to 66 and 196 to 226, odd sizes and delta-q (every block and transform size); sharpness, loop filter levels and deltas, segmentation and the interpolation filters. M15-02 reference slots, droppable and hidden frames, show_existing_frame, resizing inter frames and the large-scaling stream (refused under the default Max_Side, exact with a larger one), compound-predicted streams; one picture per packet at the packet's time, pictures intact after later frames, shown existing frames not key. M15-03 tile columns and rows, frame-parallel and resizing tiles, big superframes and spatial layers; an oversized and an empty superframe frame, colour formats that a profile does not allow, a bad marker and sync code, Reset with a missing reference and exact recovery at the key frame; the 21 invalid streams end with a status and diagnostics. M25-01 the 11 streams of profiles 1 to 3. M15-04 IVF, WebM and a Matroska rewrite played in both modes to the golden digests, session seeks and navigator seeks (exact forwards and backwards, nearest, previous sync, beyond the end) to the exact pictures; work, side, pixel, reference, memory limits and cancellation; capability claims |
| `Videolib.Testing.Test_AVC` (M13) | M13-01 parameter sets, VUI, profile restrictions, damaged records, start codes, length prefixes and unit types; M13-02 to M13-04 the 95 progressive 8-bit 4:2:0 ITU-T conformance streams to their pictures' MD5, grouped as Constrained Baseline, Main and High; M13-08 the 67 interlaced ones; M13-09 the 20 of 10 bits, 4:2:2 or gray; M13-10 the 5 with slice groups, slices in any order or SP slices, a stream rewritten with a redundant copy of every slice, M13-11 and M13-12 the 20 committed streams of tests/fixtures/avc/, a gray stream rewritten as three planes coded apart, RGB pictures drawn with the source's pixels, and lost data partitions reported; M13-05 every picture once, in order and with its packet's time, reset and starts at I pictures; M13-06 MP4, QuickTime, Matroska and AVI with times and seeks, changing parameter sets, playback and session seeks, thumbnails; M13-08 and M13-09 field pairs in one packet and 10-bit 4:2:2, 4:4:4 and data-partitioned video from MP4 and Matroska, with seeks and thumbnails; M13-07 damaged streams alike on every worker count, limits, header bombs and cancellation. With `MEDIA_PATENTED_FORMATS=disabled`: M13-01 M40-01 AVC refused by the reader, probing, playback and the decoder, and reported as `Optional` |
| `Videolib.Testing.Test_Streams` (M24) | M24-01 packets of 188, 192 and 204 bytes cut anywhere, packs, several programs with clocks of their own, clocks that wrap, joined files, Layer I and AAC frames; M24-02 duration and seeks on files above 32 MiB within counted reads, forward-only sources; M24-03 lost, repeated and misplaced packets at many places, streams that move, damaged tables; M24-04 scrambled streams, limits, random damage. The streams are written by `Videolib_Fixtures.MPEG`. FFmpeg's samples and the recordings are in Test_Coded and Test_Audio, the conformance streams opened as files in Test_AVC |
| `Videolib.Testing.Test_Ogg_Flash` (M28) | M28-01 joined Ogg files, streams that fit no track or are unknown; M28-02 Screen Video 2 with palettes, rows and continued compression, random VP6 streams, VP8 by name, times beyond 24 bits; M28-03 damaged, missing and cut pages and tags, damaged pictures, limits. The files are written by `Videolib_Fixtures.Ogg` and `Videolib_Fixtures.Flash`. The files of FFmpeg and other programs are in `Test_Coded` (M28-01, M28-02), their sound in `Test_Audio`, compressed movie headers in `Test_MP4` |
| `Videolib.Testing.Test_Windows` (M29) | M29-02 ASF files with every layout of packets, both tracks to the byte with times and key marks, what the header says, seeks with each index, a wrong one and none, protected and undecodable files refused; M29-01 VC-1, WMV 7 and 8 in every container that is claimed, and streams that rarely state times; M29-03 changed, missing and cut packets and headers, limits, damaged pictures alike on every worker count. The files are written by `Videolib_Fixtures.ASF` and the other writers. The files of FFmpeg and other programs are in `Test_Coded` (M29-01, M29-02), the sound in `Test_Audio` |
| `Videolib.Testing.Test_Professional` (M30) | M30-01 the transform measured by the procedure of RDD 36, Annex A; M30-02 every VC-3 compression ID, written by `VC3_Writer`, against the standard's formulas; M30-03 damaged ProRes and VC-3 pictures alike with one task and several, limits. The files of FFmpeg and other programs are in `Test_Coded` (M30-01, M30-02), the containers too (M30-03) |
| `Videolib.Testing.Test_MXF` (M30) | M30-02 files written by `Videolib_Fixtures.MXF` with every division of the pictures, place of the index, partition, run-in and late metadata: pictures, times, sound to the byte, seeks to every picture, forward-only sources; MPEG-2, MPEG-4, VC-1 and ProRes in them; M30-03 refusals, limits, truncated and damaged files |
| `Videolib.Testing.Test_Filters` (M26) | M26-01 every filter against its definition computed by the test, in several formats and depths, with chroma siting; M26-02 a moving block without combing for each method, rate and field order, with the right times and pictures; still and progressive pictures unchanged; film restored from every phase of the pulldown, and video that is no film left alone; M26-03 a chain of ten filters equal on 1 to 5 workers, frame-rate change, memory, work and cancellation, states; sessions (both modes), players and thumbnails on MPEG-2 and MPEG-4 files whose field order FFmpeg confirms |
| `Videolib.Testing.Test_Subtitles` (M16) | M16-01 SRT order, overlap, CR/LF/CRLF, BOM, long hours, markup kept, stripped and refused, Parse_File; WebVTT header, NOTE/STYLE blocks, identifiers, settings, references, timing lines inside text; multi-byte UTF-8, NUL, overlong, surrogate, out-of-range and truncated sequences; resource-naming markup inert; invalid times under both error policies; Max_Cue_Bytes, Max_Cues and Max_Subtitle_Bytes; active cues and next change in overlap order. M16-02 Matroska S_TEXT/UTF8 and S_TEXT/WEBVTT with BlockAdditional, styled/bitmap/D_WEBVTT tracks unsupported, blocks without duration; Cue_Change exactly at cue boundaries, after seek, subtitle and video track change and clock discontinuity, in both modes; cue boundaries in Next_Due. M16-03 Matroska Opus and AVI audio packets identical to a direct read (times, payload, CodecPrivate, layout) in both modes, with a two-packet queue stopping video; flush and timing generations, stale reports refused, first packet after a seek; fake audio clock at half speed, backwards report, stall with pause and fallback policies, Video_Clock refusing reports. M16-04 video-only default with Audio_Not_Decoded, Select_Audio refusals and later selection at the presented frame, audio decoding claimed only for the M22 bindings |
| `Videolib.Testing.Test_Styled` (M31) | M31-01 the words, times, places and styles of ASS, SSA, SRT, WebVTT, TTML, 3GPP timed text, captions and picture subtitles, from this project's texts and from files FFmpeg wrote; M31-02 picture subtitles exact to the generated samples and palettes and within 2 levels of FFmpeg's drawing, text compared with libass, letters where the font's numbers put them, scaling, alpha, what a painter remembers, thumbnails and players; M31-03 damaged scripts, captions, pictures, tracks and fonts, extreme numbers, a tangle of lines, and the limits |
| `Videolib.Testing.Test_Cards` (M33) | M33-01 all 187 AVC conformance streams with `Prefer`; M33-02 no driver, videos that cards refuse, a device lost while decoding; M33-03 resets, seeks, changing streams, four decoders at once, memory limits, all under the Khronos validation layer where it is installed; M33-04 1260 random pictures against `Videolib.Rendering`, on the card and on Mesa's software driver, and images read by a second device; M33-05 processor time. Without a card that decodes, M33-01 runs a sixteenth of the streams and checks the way back to the processor, and the tests print what they could not test. On AMD with Mesa set `RADV_EXPERIMENTAL=video_decode` to test decoding |
| `Videolib.Testing.Test_Card_Encoders` (M38) | M38-01 efforts, profiles, sizes and key intervals, bit rates, times and order, frames that are on the card already; M38-02 no driver, videos that cards do not encode, a device lost after any picture, four encoders at once, limits on memory. On cards whose driver offers encoding only by a switch the tests use the processor unless the switch is set; read the warning in GRAPHICS_CARD.md first |
| `Videolib.Testing.Test_Layers` (M39) | M39-01 the 35 multiview streams of the ITU, all views paired and timed, the base view alone, copies to every container and back; M39-02 the 185 layers of the ITU's scalable streams, copies with every layer; M39-03 seeks and steps, views and layers that are missing once or always, 200 damaged streams on one and three workers, limits, reset and cancellation. `check_all` fuzzes twelve of the streams |
| `Videolib.Testing.Test_Interop` (M17) | M17-04 the 24 interoperability samples (tests/fixtures/interop/) by their digests, container, codec, verified binding and oracle (exact source, MJPEG PSNR of 38 dB, FFmpeg VP8 and AVC decoder MD5); M17-04 every required binding of §3.2 after the M14 drop verified with an independent sample, every verified binding (audio ones with their M22 samples) with one or listed as generated only (VP8 in MP4), no dropped decoder claimed |
| `Videolib.Testing.Test_Audio` (M22) | M22-01 the 126 audio interoperability samples (tests/fixtures/interop/audio/) by their digests, codec, audiolib identifier, decodability and verified binding, decoded through `Videolib.Audio` to the signal exactly (PCM, FLAC, TrueHD, MLP, ALAC, TTA, WavPack) or to the libopus, libvorbis and FFmpeg AAC output within 2**-14 (Opus stereo and 5.1, Vorbis, AAC-LC mono, stereo and 5.1, AAC Main and LTP, DTS stereo and 5.1, DTS Express, MP3 and MP2 mono and stereo, and Microsoft and QuickTime ADPCM, against FFmpeg's decoders; IMA ADPCM in WAVE blocks within 2**-8), or to FFmpeg's AC-3 output within a root mean square difference of 2**-9 (AC-3 and Enhanced AC-3, mono to 5.1), with the oracle's length, the first sample at its expected time and contiguous packets; QuickTime ADPCM tables rewritten to count frames, with the same samples, also with an incomplete packet at the end, and one whose first chunk ends inside a packet refused; hand-written MPEG Layer I frames in Matroska equal to audiolib's decode of the stream; M22-02 a hand-built Matroska PCM track at 1000 Hz with a 3 ms CodecDelay and front, end, whole-block and -2**63 DiscardPadding: exact samples and times, `Malformed`, `Packet_Info.Discard_Padding`; M22-03 every sample played to its end in both modes through `Next_Audio_Samples` equal to the reader path; a seek in every sample: Audio_Flush, new generation, the next samples within the target's window and, lossless, AAC, AC-3, MP3 or MP2, equal to the reader path at their time; AAC and AC-3 selected after opening equal to the reader path, reported to an audio-master clock; seeks in long AAC Main, LTP and LC tracks in Matroska, with and without cues: the marked lead-in packets, in a reader and in sessions of both modes; M32-02 nine published streams of DTS-ES, DTS 96/24, DTS-HD High Resolution and lossless DTS-HD (corpus `dts-samples`), wrapped by the test in Matroska, MP4, QuickTime, AVI, transport streams of 188 and 192 bytes and DVD packs: rate and channels of the whole stream, contiguous packets and every sample as in the bare stream; a published TrueHD stream (corpus `mlp-samples`) likewise in Matroska, MP4, both transport streams (beside AC-3 packets in the Blu-ray one) and the packs of HD DVDs, and an MLP stream in Matroska; M32-03 seeks to three places of a lossless DTS-HD and of the TrueHD stream in each of these, in sessions of both modes, with the samples at their time; M22-04 video, DTS, an unknown AVI format tag, ALAC without its cookie, AAC Scalable, AAC without a configuration, an `esds` cut at every byte, unidentified and header-less Opus tracks refused, AVI and four-character identifiers, every audio binding verified exactly when a sample verifies it, the audio_decoding feature; M32-03 every sample with six channels, and four with one or two: channels in mask order, and the mixes to stereo and mono against the table of ITU-R BS.775; the loudspeakers of every 5.1 sample; layout atoms and boxes of every kind, cut at each byte, with other channel counts and unknown tags; the four channel outputs through a session, after two seeks (M32-03) |
| `Videolib.Testing.Test_Unified_Audio` (M32) | Six conformance streams of ISO/IEC 23003-3 (corpus `usac-conformance`: packets of 768, 1024, 2048 and 4096 samples, music, speech, band replication, stereo), wrapped by the test in MP4, QuickTime, fragmented MP4 and Matroska with and without cues. M32-01 the decoded packets against ISO's waveforms, within 2e-5 (speech 2.5e-2), and in every file the same samples, contiguous; M32-03 seeks to four places of each file, in sessions of both modes, with the samples at their time, exactly or, where the decoder adds noise, up to that |
| `Videolib.Testing.Test_Parallel` (M18) | M18-01 VP9 tile columns and loop-filter rows (the tile, 4:4:4 and resize vectors and every invalid stream), the VP8 row wavefront (all 61 vectors) and FFV1 slices (every oracle file) decoded with 1, 2 and 4 workers to the same frame digests, layouts, times, key flags, statuses and diagnostics, also for deterministically damaged copies, with at most one part per task, parts run in parallel, helper counts, nothing retained and the helpers joined at Close; M18-01 VP8 and VP9 under work limits from too little for any frame to ample, with the same outcome for every worker count, and cancelled by another task while decoding; M18-01 MJPEG pictures decoded side by side with 1 to 4 workers to the same frames, failure and diagnostics (odd and damaged pictures at five places, twelve damaged files, 51 memory limits from too little to ample), and reset, cancellation, close, seeking and stepping with pictures under way; M18-01 the worker bound (Over_Limit beyond `Max_Workers`, also counting a session's worker), no helpers for codecs without a parallel path; M18-02 three looped asynchronous passes of a 1440x1080 tile stream with decoder helpers on a stalling clock: queue depth within `Ahead_Frames + 2` and filled, memory not growing after the first pass, within `Max_Session_Memory`, nothing charged after Close. `Videolib.Testing.Test_Rendering` adds M18-04: the direct `Render_To` path equals `Render` |

M1-04's proof part is the `check_all` lane "M1-04 SPARK proof" (docs/SPARK.md); M0 acceptance is evidenced by
the `check_all` lanes named M0-01 to M0-04.

### The network (M34)

| Test case | What it proves |
|---|---|
| `Test_Feeds` | packets of a program read, play and seek like a file; coding changes on the way; bad feeds; waiting; pictures cut from bytes; NIST's examples of AES; damaged indexes |
| `Test_Network_Files` | files over HTTP: ranges, resumption, changed files, servers without ranges, rules |
| `Test_Playlists`, `Test_Manifests` | HLS playlists, DASH manifests and XML, right and wrong |
| `Test_Network_Streams` | HLS and DASH in every form equal the file, seeks included; keys; quality; bad servers |
| `Test_Live_Streams` | live and growing streams, missed segments, an hour in fixed memory |
| `Test_RTSP` | every payload, TCP and UDP, loss and disorder, passwords, pausing, seeking, bad servers, an hour of a camera |

`Network_Servers` and `RTSP_Servers` are servers in Ada on the local machine, told by each test how to misbehave. No test
connects to another machine.

### Writing files (M35)

`Test_Writing`: M35-01 writes 251 committed samples into every container and layout and compares pictures, times and sound with
the original, with tracks added and left out, subtitles, chapters, tags and attachments; M35-02 cuts and joins, sinks that are
full or fail, cancellation, and what cannot be written. The comparison with an independent reader is recorded in
WRITING.md.

### Encoding (M36)

`Test_Encoders`: M36-01 encodes the pictures of one FFV1 sample of each layout and a scene, decodes them and compares every sample
and time, also through files; M36-02 the qualities that ENCODING.md states, transparency and times of GIF, refusals, memory and
cancellation. The streams must have the digests of `Videolib_Fixtures.Encoded`, with every number of workers. After a change
to the encoders, run `tools/bin/confirm_encoders`: it has FFmpeg decode every stream, compares the samples and prints the
digests for that table.

`Test_Lossy_Encoders` does the same for H.264, VP8 and VP9: M37-01 compares what is decoded with what the encoder expected, in every
effort, profile and many sizes, with several numbers of workers and through every container; M37-02 the qualities and bit rates
that ENCODING.md states, and refusals. `confirm_encoders` has FFmpeg decode these streams too.

`Test_Converting` (M37-03) converts a film made in memory, with a flash and a beep every second, and looks for them in the result: in every
container, cut, filtered, with holes in its sound; it checks progress, cancellation at ten places, equal files for equal
settings, and memory of a long film against a short one.

## Fixtures

All media are generated by `Videolib_Fixtures` (tests/src/shared) from closed-form formulas; expected samples
are computed by the same formulas, never read back from the library. tests/fixtures/MANIFEST.md lists the
catalogue; `check_fixtures` keeps it exact.

MJPEG pictures are encoded by jpeglib's encoder (standard Annex K tables except for 12-bit pictures); decoded
frames are compared sample for sample with jpeglib's own decode of the same picture, and a picture whose DHT
segments were removed must decode to exactly the original picture's samples. The M4-04 file is sparse: a
`Sparse_Adapter` serves a logical file of more than 5 GiB from a few kilobytes of stored segments.

Matroska and WebM files are written by `Videolib_Fixtures.Matroska`, an EBML element writer that follows
RFC 8794 and RFC 9559 independently of the demultiplexer; `Videolib_Fixtures.Matroska_Set` builds each
fixture together with the exact packet list it must yield, from the same frame bytes. Hostile variants are
composed from the same element functions.

VP8 streams are written by `Videolib_Fixtures.VP8` with the RFC 6386 bool encoder and frame syntax, using
its own copy of the RFC's probability tables (`Videolib_Fixtures.VP8_Probabilities`): flat macroblocks with
DC_PRED or ZEROMV prediction and one Y2 DC coefficient at quantiser index 0, so every picture follows from
the RFC's arithmetic without the decoder; the same frames are wrapped in IVF, WebM and Matroska.

GIF animations are written by `Videolib_Fixtures.GIF` from first principles (literal-code LZW, so no string
table is needed); their expected frames come from an independent compositor in the same package that applies
GIF89a section 23, never from giflib.

FFV1 has no corpus with clear terms, so by owner decision (2026-12-25) its fixtures come from a test-only
offline oracle (§1.1): `tools/bin/make_ffv1_oracle` writes the frames of `Videolib_Fixtures.FFV1.Pixel` (flat
blocks for run mode, gradients, noise for escape codes) as raw video and encodes them with FFmpeg 6.1.1's FFV1
encoder into Matroska, AVI, QuickTime and MP4, under tests/fixtures/ffv1/. The 105 files are committed with their SHA-256 and provenance
(tests/fixtures/MANIFEST.md); `make_ffv1_oracle --check` (a `check_all` lane) and the tests verify the digests,
and FFmpeg is needed only to regenerate them. FFV1 is lossless, so the expected samples come from the formula,
not from any FFmpeg decode. Configuration records with chosen field values are built by
`Videolib_Fixtures.FFV1.Configuration_Record`, a range encoder written as the inverse of RFC 9043 §3.8.1, and
`Encoded_Frame` writes whole frames with it in the layouts FFmpeg has no format for.

Fragmented MP4 files are written by `Videolib_Fixtures.MP4.Fragments` on top of the M7 movie writer: each
`moof` is laid out twice (once for its size, once with the real offsets) and the expected packets carry the
times and positions the fragments describe, by the rules recorded in SPECIFICATION.md, computed independently
of the demultiplexer. The fragmented conformance files are compared with an oracle built from the GPAC box
dumps (sizes, flags, defaults and runs) and the file's own top-level box headers for `moof` positions, since
the dumps group boxes by type; the `tfra` entries are checked against the delivered packets.

The M17-04 interoperability samples come from the same offline-oracle decision as FFV1:
`tools/bin/make_interop_samples` writes the frames of `Videolib_Fixtures.Interop.Raw_Frames` as raw video and
has FFmpeg 6.1.1 encode and multiplex them into tests/fixtures/interop/; the 20 files are committed with their
SHA-256 (tests/fixtures/MANIFEST.md) and `make_interop_samples --check` is a `check_all` lane. The oracle of a
lossless sample is the source formula; MJPEG is held to 38 dB PSNR per plane (JPEG decoders may differ within
the standard's accuracy); VP8 and AVC frames must equal the per-frame MD5 of FFmpeg's own decoder, pinned in the case
table when the files were made. FFmpeg is never run by the tests.

The AVC streams of M13-11 and M13-12 follow the same pattern. `tools/bin/make_avc_samples <folder of JM 19.1>` writes
the frames of `Videolib_Fixtures.AVC.Raw_Frames`, has FFmpeg (libx264) or the ITU's reference encoder JM encode them
into tests/fixtures/avc/, decodes them with FFmpeg or JM and prints the digests; `make_avc_samples --check` is a
`check_all` lane. JM's decoder rebuilds the chroma of SP slices with a wrong sign (its encoder's pictures and the
source agree with videolib there), so the switching stream is held to the encoder's reconstruction.

## Files of the later formats

`tools/bin/make_subtitle_samples` writes the 16 files of `Videolib_Fixtures.Subtitles` (tests/fixtures/subtitles/) offline:
FFmpeg 6.1.1 puts this project's texts and pictures into containers, and libass 0.17.1 and FFmpeg draw them at 320x180
with a font this project generates. The tolerance for text, over the pixels either side draws on: the mean of the largest
channel difference is at most 28 of 255 levels and at most 14 % of those pixels differ by more than 64, on the two worst
of ten pictures; 11 levels and 2.5 % on six others, and 17 levels and 8 % on two scripts of the older kind. The rest comes
from rounding to whole pixels and, on long lines, from word spaces that are a third of a pixel apart.

`tools/bin/make_coded_samples` writes the 89 files of `Videolib_Fixtures.Coded` (tests/fixtures/coded/) offline: FFmpeg
6.1.1, or Xvid through it, encodes pictures of closed-form formulas. The formats of M14 and M23 (which M24's files carry too) do not define the inverse
transform bit by bit, so the tool decodes each file with videolib and with FFmpeg and refuses it when a sample differs
by more than the case allows (2). The MD5 pinned in the case table is that of videolib's pictures. In
`h263_overlapped.avi` FFmpeg's decoder departs from its own encoder; there videolib must be at least as near to the
source. FFmpeg writes no reversible codes: `mpeg4_reversible.avi` needs an FFmpeg whose MPEG-4 encoder was changed to use
them, whose path is the tool's first argument (`none` leaves the file out). `--check` verifies the SHA-256 of the files and
is a `check_all` lane.

DTS Express has no encoder in FFmpeg. `tests/fixtures/interop/audio/express_input.dts` holds six frames that audiolib's
generator wrote (`Audiolib_Fixtures.DTS_Express`, seed 32, 192 kbit/s); `tools/bin/make_audio_samples` lets FFmpeg put
them into each container unchanged. Their decoder output (`*_dts_express.f32`) was made apart, by FFmpeg 9.1 in which the
window of the Express filter bank was replaced by the one ETSI TS 102 114 defines: FFmpeg's own is another, by which its
samples differ by up to 1 % of the peak. The tool leaves these files alone and checks their digests.

## External conformance corpora

Corpora whose terms do not allow redistribution are fetched at test time and never committed (owner decision
2026-12-25). `alr --chdir=tools exec -- ./bin/fetch_vectors` fetches each one into
`tests/fixtures/external/` (ignored by git) at the commit pinned in `Videolib_Fixtures.External` and checks
every file against its MD5 digest there; `--verify` only checks. `check_all` runs it before the suite, and the
tests that use a corpus fail when it is missing or differs. `VIDEOLIB_VP8_VECTORS`, `VIDEOLIB_VP9_VECTORS` and
`VIDEOLIB_MP4_VECTORS` may point the tests at another copy of a corpus; it is checked the same way. The VP9 corpus is not a git
repository: `fetch_vectors` downloads each listed file with curl from the WebM project's libvpx test-data
storage and re-fetches only files that are missing or differ; its MD5 digests are those of the files whose SHA-1
matched libvpx's `test/test-data.sha1` at the pinned commit.

| Corpus | Source | Pinned commit | Files |
|---|---|---|---|
| VP8 test vectors | <https://chromium.googlesource.com/webm/vp8-test-vectors> | `8afcf0579a9d5221ff892dd197af21ac3d56962d` | 61 IVF streams and their per-frame MD5 lists |
| VP9 test vectors | <https://storage.googleapis.com/downloads.webmproject.org/test_data/libvpx/>, as listed by libvpx `test/test-data.sha1` | libvpx `58d53b38c782b67b774b31a4701cfb0890aa6c40` | 304 vp90-2 and 11 vp91-2, vp92-2 and vp93-2 streams (WebM and IVF) and their per-frame MD5 lists; 21 invalid streams and 18 libvpx result files. vp91-2-04-yv444 is not in libvpx's own test list and is left out. The tos, sintel and bbb movie clips are not used |
| MPEG ISO BMFF conformance | <https://github.com/MPEGGroup/FileFormatConformance>, `data/file_features/published/isobmff/` (BSD-3-Clause-Clear), downloaded file by file from GitHub | `767a5bcb9fa4841d1b3bb0ca112a6e7d4c6bf067` | 39 ISO base media files (7 fragmented) and their GPAC box dumps (`*_gpac.json`), the M7-01 oracle |
| ITU-T H.264.1 conformance suite | <https://fate-suite.ffmpeg.org/h264-conformance/>, copies of the ITU-T's streams, downloaded file by file | MD5 of each file | 187 streams with the MD5 of the suite's decoded pictures (FFmpeg's for the 16 that the suite publishes without) |
| ITU-T multiview and scalable H.264 | <https://www.itu.int/wftp3/av-arch/>: `jvt-site/draft_conformance/MVC/` and `SVC/`, `jct3v-site/bitstream_exchange/draft_conformance/MVCD/`; of the archives only the parts with these files are downloaded | MD5 of each file | 35 and 76 streams, 138 MB, listed in `Videolib_Fixtures.Layers` |
| MPEG-4 Part 2 and Microsoft MPEG-4 | <https://fate-suite.ffmpeg.org/mpeg4/> and <https://fate-suite.ffmpeg.org/msmpeg4v1/>, downloaded file by file | MD5 of each file | 6 files, with the MD5 of videolib's pictures, compared with FFmpeg's when pinned (within 3) |
| Recordings in MPEG streams | <https://fate-suite.ffmpeg.org/mpeg2/> and <https://fate-suite.ffmpeg.org/mpegts/>, downloaded file by file | MD5 of each file | 6 files, with the MD5 of videolib's pictures, compared with FFmpeg's when pinned (within 2; H.264 exact) |
| DTS and DTS-HD | <https://fate-suite.ffmpeg.org/dts/> and its neighbours (`External.DTS_Base_URL`, `DTS_HD_Base_URL`), downloaded file by file | MD5 of each file | 9 bare streams |
| Dolby TrueHD and MLP | <https://fate-suite.ffmpeg.org/lossless-audio/>, downloaded file by file | MD5 of each file | 2 bare streams |
| Theora test files | <https://media.xiph.org/video/tests/theora/> | MD5 of each file | 16 files of the Xiph.Org Foundation |
| VP3, VP6, Flash and Theora files of other programs | <https://fate-suite.ffmpeg.org/> (`vp3/`, `vp6/`, `flash-vp6/`, `ogg/`, `flv/`) and <https://samples.mplayerhq.hu/> (`V-codecs/VP3/`, `FLV/flash_screen/`) | MD5 of each file | 18 files; the source of each is in `Videolib_Fixtures.External` |
| ProRes, VC-3, MXF | <https://fate-suite.ffmpeg.org/> (`prores/`, `dnxhd/`, `mxf/`) | MD5 of each file | 27 files, listed in `Videolib_Fixtures.External` (`Studio_*`) |
| VC-1, Windows Media | <https://fate-suite.ffmpeg.org/> (`vc1/`, `wmv8/`, `asf/`, `wmapro/`, `wmavoice/`, `lossless-audio/`) and <https://samples.mplayerhq.hu/> (`V-codecs/WMV9/`) | MD5 of each file | 22 files; the source of each is in `Videolib_Fixtures.External` |
| Extended HE-AAC (ISO/IEC 23003-3) | ISO's archive of conformance sequences (`External.USAC_Archive_URL`, 3.4 GB), of which only the parts with these files are downloaded | MD5 of each file | 6 MP4 files and their waveforms, 12 MB |

The tests and the tools are built with every format (`[gpr-set-externals]` in their `alire.toml`). `check_all` runs the whole suite a second
time as the library is by default, without the formats that patents may cover: `alr --chdir=tests build --
-XMEDIA_PATENTED_FORMATS=disabled`, then `tests/bin/plain/videolib_tests` (M40).

## Fuzzing

`tools/bin/fuzz_video [--iterations N] [--seed S]` mutates every catalogue fixture, the 105 committed FFV1
oracle files, the 24 interoperability samples, the 73 files of the later formats and a fragmented MP4 file (`Videolib_Fixtures.MP4.Fragments.Example`:
two tracks, a segment index, every base rule) twice per input and runs
the reader and decoder under `Fuzz_Limits` (the VP8 IVF and WebM fixtures included); each input is also read
packet by packet from a forward-only source, parsed
as SRT and WebVTT under every policy and its text subtitle tracks are loaded, its styled and picture subtitles are read and drawn, and five seeds (SRT, WebVTT, ASS, SCC, SUP)
are mutated the same way. Failures are saved under tests/fixtures/generated/ with the seed in the name. `check_all` runs 40 iterations per fixture (400 with `--release`).
`--workers W` decodes every input with W decoding tasks; `check_all` runs both campaigns again with three
(lane M18-04). `--vp9 DIRECTORY` mutates instead the eleven VP9 corpus streams of `Videolib_Fixtures.External.VP9_Fuzz_Seeds`
(key, inter, intra-only, superframe, compound, show_existing_frame, frame size change, segmentation and tile
streams in WebM and IVF, and one stream each of profiles 1 to 3); `check_all` runs it with the same iteration counts after `fetch_vectors`.
`--windows DIRECTORY` does the same with eleven Windows Media files of `Videolib_Fixtures.External.Windows_Fuzz_Seeds`:
VC-1 of every profile, ASF and RCV, and Windows Media Audio Pro, Lossless and Voice (lane M29-03, 20 iterations each,
200 with `--release`). `--production DIRECTORY` does it with ten ProRes and MXF files of `Studio_Fuzz_Seeds` (lane M30-03, 10
iterations each, 100 with `--release`).

## Benchmarks

`tools/bin/make_benchmark_samples` writes the M18-03 datasets to `tests/fixtures/benchmark/` (ignored by git:
28 files, 349 MiB): the pictures of `Videolib_Benchmark_Cases` as Y4M, encoded offline by FFmpeg 6.1.1 with
single-threaded bit-exact settings for the coded cases (owner decision 2026-12-25, extending the M11 offline
oracle). Regenerating them reproduces every pinned SHA-256; `--check` verifies the files present and
`--require` all of them. `tools/bin/benchmark_video --write`, in the release build, measures them and writes
docs/BENCHMARKS.md; `check_all` verifies the record (`--check-record`) and the datasets present. On a machine that is in
use, `--quiet HOURS` (Linux) starts when other programs have used at most 1.2 processors for half a minute, repeats every
run in which they used more than 2.5 in a step of five seconds, and gives up after that many hours without writing
anything; the record says how many runs were repeated:

```sh
VIDEOLIB_BUILD_MODE=release alr --chdir=tools build
VIDEOLIB_BUILD_MODE=release alr --chdir=tools exec -- ./bin/benchmark_video --write --quiet 24
```

The load is read by `Videolib_Machine_Load`, which the suite tests (M18-03). The tests
never run FFmpeg and never read these files.

## Coverage

`tools/bin/check_coverage [--minimum BASIS_POINTS]` builds the suite in coverage mode and measures line
coverage of `src/`, without exclusions. Current figure (2026-12-27, before AAC, AC-3, ALAC, MP3 and MP2 audio): **93.54 %** (20332 of 21736 lines). The
gate minimum is the release target of 90 % (M19-03). The suite runs in 64 parts, several at a time
(`videolib_tests --part K/N`), because instrumented VP8 and VP9 decoding takes minutes. The uncovered lines
are mostly failure paths of playback and the container parsers, and handlers for failed allocations and for
broken invariants of jpeglib and giflib, which valid calls do not reach.

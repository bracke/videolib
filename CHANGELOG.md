# Changelog

## 0.1.0-dev (unreleased)

### Subtitles and audio packets (M16)

- `Videolib.Subtitles`: bounded SRT and WebVTT parsing and Matroska/WebM `S_TEXT/UTF8` and `S_TEXT/WEBVTT`
  tracks into cue tracks, UTF-8 validation, markup and error policies, overlap-ordered lookup; playback
  follows the active cues (`Set_Subtitles`, `Cue_Change`). `Packets.Side_Data` exposes BlockAdditional 1.
- Playback audio boundary: a selected audio track's packets through a bounded queue with flush and timing
  generations, `Report_Audio_Clock` with stall and fallback policies, `Select_Audio`; new limits
  `Max_Subtitle_Bytes`, `Max_Cues`, `Max_Cue_Bytes`; the fuzz run parses subtitles; `play_video --subtitles`.

### Playback engine (M10)

- `Videolib.Playback`: sessions with a synchronous reference mode and a one-worker asynchronous mode sharing
  the producer, exact scheduling on `System_Clock` or `Manual_Clock`, rates, pause, seek, paused steps, track
  switching, explicit looping, late display drop, discontinuities, bounded events with backpressure,
  generation-safe queues, prompt Close; the `play_video` example and check_all lane.

### Indexing, seeking and thumbnails (M9)

- `Videolib.Seeking`: frame-exact, nearest and sync-point seeks with bounded pre-roll, forward and backward
  steps, tracked position and generation checks; `Videolib.Thumbnails` by first frame, time or fraction;
  the shared bounded index `Videolib.Internal.Indexes` (Matroska key index); fuzzing covers frame seeks and
  steps.

### Frame conversion and rendering (M8)

- `Videolib.Rendering`: frames to straight RGBA `Imagelib.Image` or caller buffers, with exact integer
  YCbCr conversion, H.273 chroma siting, crop, orientation, sample aspect, fit and scale, HDR and interlace
  refusal, bounded memory and work, cancellation; `Frame_Info.Interlaced`; the `render_frame` example.

### EBML, Matroska and WebM (M6)

- EBML reader with checked VINTs, parent bounds, unknown-size Segment and Clusters, depth bound and CRC-32
  verification; Matroska and WebM demultiplexer with Info, Tracks, Tags, Chapters, Attachments, SeekHead and
  Cues, all four lacing modes, header stripping, cue validation with a key-block scan fallback, sequential
  reading from forward-only sources, WebM restrictions and a codec map. Raw video and MJPEG in Matroska decode.

### GIF animation (M5)

- GIF87a/GIF89a demultiplexer framing one packet per image, with a frame index, sync points, repetition
  (`Media_Info.Repetition`) and comment metadata; giflib-composed RGBA frames with centisecond timing,
  reset to a fresh canvas, and giflib storage reserved from the session.

### AVI and Motion JPEG (M4)

- RIFF AVI and OpenDML demultiplexer (idx1, super/standard indexes, bounded scan fallback, files beyond
  4 GiB); raw DIB, YUY2, I420, YV12, Y800 and MJPEG through jpeglib; audio packets.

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

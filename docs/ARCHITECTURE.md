# Architecture

## Layers

```
 Application ──► Videolib.Readers ──► container demultiplexers ──► Videolib.Packets
                      │   (Videolib.Internal.Containers.*)              │
                      ▼                                                 ▼
               Videolib.Sources                         Videolib.Decoders ──► codec decoders
            (file, memory, adapter)                      (state machine)      (Videolib.Internal.Codecs.*)
                                                                │
                                                                ▼
                                                        Videolib.Frames (native planes)
```

- **Sources** (`Videolib.Sources`) turn files, memory and caller adapters into positioned, bounded reads
  with a 64 KiB window, short-read assembly, forward-only look-back and re-entrancy refusal.
- **Detection and readers** (`Videolib.Formats`, `Videolib.Readers`) detect the container from at most
  `Formats.Detect_Window` bytes, open the matching demultiplexer from
  `Videolib.Internal.Containers.Factory`, settle each track's support from `Videolib.Capabilities`, filter
  packets to the selected tracks and convert seek targets between nanoseconds and track time bases.
- **Demultiplexers** implement the abstract `Videolib.Internal.Containers.Demuxer`: `Open` (tracks and
  metadata), `Next_Packet`, `Seek` and `Close`. They read through `Read_Payload`, which enforces
  `Max_Packet_Bytes` and charges work, and sanitize text through `Clean_Text`.
- **Decoders** (`Videolib.Decoders`) run the state machine of §5.5 (Unconfigured, Ready, Decoding,
  Draining, Ended, Failed) over a codec from `Videolib.Internal.Codecs.Factory`; a bounded output queue
  gives back-pressure (`Need_Output`) without consuming the refused packet.
- **Frames and packets** are reference-counted handles over charged storage
  (`Videolib.Internal.Buffers`). Copying a handle shares; the last release returns the charge. Frames stay
  valid after their decoder, reader and source are closed.

## Resources

Every reader and decoder owns a session `Memory_Budget.Account` (a protected ledger shared by handles) and a
`Work_Budget.Budget`. Storage is reserved before it is allocated and released on every path; a failed
allocation rolls the reservation back. See SECURITY.md.

Concurrency is bounded the same way. `Videolib.Internal.Worker_Pools` keeps a fixed set of helper tasks per
decoder, started at Configure and joined at Close; a decoder hands it the independent parts of one frame
(VP9 tile columns, with loop-filter rows that follow the decoding; VP8 macroblock rows, each behind the one above
through `Progress` waits; AVC loop-filter rows; FFV1 slices) or, for MJPEG, whole pictures side by side, and runs parts
itself too. Parts are taken in increasing order and the lowest-numbered failure wins, so outcomes do
not depend on scheduling; the proofs of independence are in SPECIFICATION.md.

## Privacy of construction

Frames and packets are tagged private types. Internal units build and update them through the bridge
packages `Videolib.Internal.Frame_Bridge` and `Packet_Bridge`, whose hooks the public bodies install at
elaboration, so clients cannot fabricate a frame whose layout disagrees with its storage.

## Package map

| Package | Role |
|---|---|
| `Videolib` | bytes, ticks, ratios, `Status_Code`, track ids, container and codec enumerations |
| `Videolib.Timestamps` | time bases, exact rescaling, timestamps |
| `Videolib.Diagnostics` | stable codes, bounded lists |
| `Videolib.Limits` | limit sets, cancellation tokens |
| `Videolib.Sources` | sources and the adapter interface |
| `Videolib.Formats` | detection and probing |
| `Videolib.Capabilities` | the support table (single source of support truth) |
| `Videolib.Tracks`, `Videolib.Metadata` | track and media descriptions |
| `Videolib.Packets` | compressed packets |
| `Videolib.Pixel_Formats`, `Videolib.Colour` | plane geometry, colour description and conversion |
| `Videolib.Frames` | decoded frames |
| `Videolib.Readers` | the demultiplexing facade |
| `Videolib.Decoders` | the decoding facade |
| `Videolib.Rendering` | frames to RGBA: conversion, orientation, scaling |
| `Videolib.Filters` | chains of filters over frames: deinterlacing, film, geometry, tones, neighbourhoods, frame rate |
| `Videolib.Seeking` | frame-exact seeks and steps over a reader and a decoder |
| `Videolib.Thumbnails` | one rendered frame by time or fraction |
| `Videolib.Subtitles` | plain cues of SRT, WebVTT and every text track |
| `Videolib.Subtitles.Scripts` | text subtitles and captions with styles, places and animation |
| `Videolib.Subtitles.Pictures`, `.Bitmaps` | Blu-ray, DVD, VobSub and DVB subtitles |
| `Videolib.Subtitles.Drawing` | both kinds laid over RGBA pictures; fonts through textrender |
| `Videolib.Playback` | sessions: clock, worker task, events, audio and subtitle hand-over |
| `Videolib.Audio` | audio decoding through audiolib: track to identifier mapping, media timeline (M22) |
| `Videolib.Internal.*` | private: checked arithmetic, byte/bit readers, EBML integers, budgets, buffers, bridges, demultiplexers, codecs, worker pools, sample kernels and filters |

The AVC decoder is in `src/avc/`. The build option `VIDEOLIB_AVC=disabled` compiles `src/avc_off/` in its place
(CODEC_REVIEW.md).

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
| `Videolib.Layers` | which views and layers of a video to decode |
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
| `Videolib.Cards`, `Videolib.Card_Rendering` | the graphics card: whether to use it, what it does, rendering on it (GRAPHICS_CARD.md) |
| `Videolib.Feeds` | the interface of whatever delivers packets instead of a file |
| `Videolib.Elementary_Streams`, `Videolib.Sound_Frames` | pictures cut out of plain bytes; headers of sound frames |
| `Videolib.Network.*` | files over HTTP, HLS, DASH and RTSP, and the rules for them (NETWORK.md) |
| `Videolib.Outputs`, `Videolib.Writers`, `Videolib.Copying` | where written files go; packets into containers; copies, cuts and joins (WRITING.md) |
| `Videolib.Encoders` | pictures into packets of H.264, VP8, VP9, raw video, FFV1, Motion JPEG and GIF (ENCODING.md) |
| `Videolib.Converting` | whole files: decoding, filters, encoding of pictures and sound, writing (ENCODING.md) |
| `Videolib.Internal.*` | private: checked arithmetic, byte/bit readers, EBML integers, budgets, buffers, bridges, demultiplexers, codecs, worker pools, sample kernels and filters |

The formats that patents may cover (CODEC_REVIEW.md) are in `src/patented/`, among them the AVC decoder and encoder. A video with several views has one decoder record for each, sharing the parameter
sets; scalable video one for each `dependency_id`. `Codecs.AVC.Decode_Layers` parses the layers of a picture from the lowest on
into a store of coefficients and motion, `Codecs.AVC.Resampling` brings motion, samples and residuals to another size, and only
the highest layer is reconstructed in full. By default, with `MEDIA_PATENTED_FORMATS=disabled`, `src/patented_off/` is compiled in its place; its `Codecs.Patented_Option` and `Encoders.Patented_Option` refuse
(CODEC_REVIEW.md).

## The graphics card

`src/vulkan/` holds what uses the system's Vulkan library, which is loaded by name at run time; `VIDEOLIB_VULKAN=disabled`
compiles `src/vulkan_off/` in its place (and `src/patented/vulkan_off/` for `src/patented/vulkan/`). From the bottom up:
`Vulkan.API` and `.Calls` (records and entry points), `.Host` (loading, per system), `.Devices` (one logical device shared
by all users in the process, its queues and its loss), `.Stores` (charged memory), `.Sessions` (video sessions, the ring
of pictures being decoded, copies back), `.Kept_Pictures` (pictures that frames still use), `.Painters` with the generated
`.Shaders`, and `.Shown_Images` (images given to others). The AVC and VP9 decoders parse a stream as always and hand
the parsed picture to a session instead of reconstructing it; output order, references and errors stay theirs.

`src/patented/vulkan/` also holds the encoder of the card: `Encoders.AVC_Card_Sessions` (the video session, its queries and rate
control) and `Encoders.AVC_Card_Coding`, which chooses the order of pictures and keeps those not yet written, so that the
encoder on the processor can take over. Both encoders write their parameter sets through `Encoders.AVC_Headers`.

## The network

`src/network/` holds everything that opens connections; no other package of videolib uses it. `Network.Files` is a source
adapter: ranges of a file through `Fetches` (httpclient, with rules, limits and resumption), kept in blocks.
`Network.Streams` and `Network.RTSP_Streams` are `Videolib.Feeds.Packet_Feed`s, which `Readers.Open_Feed` turns into a
reader like that of a file, so that sessions, players and seeks work unchanged. Both have one task that owns the
connections and fills a bounded store; a feed with nothing to give answers `Need_Input`, and sessions wait.

For HLS and DASH, `Playlists` and `Manifests` (with `Markup` for XML) give the same `Presentations`, `Downloads` fetches and
chooses the quality, `Segments` reads each segment with videolib's own demultiplexers, and `File_Indexes` finds the
pieces of files that are not cut. For RTSP, `RTSP_Connections` and `RTSP_Messages` talk to the server, `Descriptions` reads
SDP, `RTP` puts packets in order and `Payloads` takes pictures and sound out of them. `Attics` keeps an engine whose task
still waits for a silent server after its stream was closed.

## Writing

`Outputs` holds the bytes and the promise that a target is whole or untouched. `Writers` has one queue per track: it brings
the packets of all tracks in the order of decoding. `Internal.Stream_Forms` turns headers and packets into one common form,
whatever container they came from (H.264 with lengths or start codes, AAC with or without ADTS, and so on), and
`Internal.Packet_Timing` works out times of decoding or presentation that the source did not tell. A `Muxing.Muxer` per container,
in `Internal.Muxing.*`, writes the packets. `Copying` drives readers and a writer, moves the times of pieces so that they
follow each other, and drops what is not shown.

## Encoding

`Encoders` keeps the times and the order; an `Internal.Encoders.Video_Encoder` per codec makes the packets. The lossy ones share
`Stills` (any frame as 8-bit 4:2:0), `Lookahead` (what a picture costs alone and predicted, on a quarter of its size: cuts and
groups), `Rate_Control`, `Measures` (differences of blocks) and `Motion` (reference planes and the search). H.264 is in
`src/patented/` (`AVC_Search` decides, `AVC_Transforms`, `AVC_Slices` writes CAVLC and CABAC). VP8 is in `Encoders.VP8*`. The VP9 encoder is
made of children of the decoder, `Codecs.VP9.Coding_*` and `.Encoding`, and uses its contexts, prediction, transforms, adaptation and
loop filter, so that both sides cannot disagree. Rows of blocks are decided side by side by the worker pool, each some
blocks behind the one above.

`Converting` has a lane for each track, which copies packets, or decodes, filters and encodes pictures, or hands sound to
`Internal.Sound_Coding`. That brings the samples of `Videolib.Audio` into one stream without gaps and gives them to audiolib's
encoder. Packets wait until every lane can describe its track to the writer, at most until five seconds of the source are read.

# Specification

The normative specification of videolib is **docs/IMPLEMENTATION_PLAN.md**, sections 1–8 and 10–14 (the
requirements), with section 9 giving the milestone order and acceptance criteria. That document is kept as
adopted on 2026-12-24 and is not edited to match the code; this file records the decisions taken where the
specification leaves a choice, and every clarification made while implementing it. A decision here never
widens a requirement.

## Decisions and clarifications

| Topic | Specification | Decision |
|---|---|---|
| Rounding of rescaled time | §5.7: exact rational arithmetic | `Videolib.Timestamps.Rescale` floors by default (`Toward_Negative`); `Toward_Positive` and `Nearest_Half_Down` (ties to the earlier tick) are selectable. Intermediates are 128-bit, products 256-bit; a result that does not fit `Tick` is `Over_Limit`, never wrapped. |
| Normalised timeline | §5.7 | Nanoseconds (`Videolib.Timestamps.Nanoseconds`); seek targets and seek results are in nanoseconds, packet and frame timestamps in their track's time base. |
| Y4M high bit depth | §3.2 lists 8-bit modes only | `C420p10` and every other unlisted chroma mode is refused with `Unsupported_Profile` and diagnostic `Y4M_Unsupported_Chroma`, at open, before any allocation. |
| Y4M interlacing | §3.2 progressive only | A header `It`, `Ib` or `Im`, or a frame parameter `I` other than `p`, is `Unsupported_Feature` (`Y4M_Interlaced`). `Ip` and `I?` are accepted as progressive. |
| Y4M frame count | not stated in the format | The format records no frame count; `Track_Info.Count_Known` is False. |
| Y4M seeking | §5.7 | Every Y4M frame is a sync point. The reader builds a frame-offset index lazily by reading only the 6-byte-or-longer `FRAME` lines; the index is charged 8 bytes per entry and bounded by `Max_Index_Entries`. |
| Odd-width YUY2 | §3.3 raw formats | A raw YUY2 track of odd width is `Malformed` (the format cannot represent it). |
| Raw payload size | §3.3 | A raw packet must be exactly the stored frame size, padding of the last row included; any other size is `Malformed` (`Raw_Size_Mismatch`). |
| Decoded frame stride | §5.6 | Decoded frames have rows aligned to 16 bytes; layouts are always reported, never assumed. |
| Reader reuse | §5.3 | `Open` requires a closed reader (`Invalid_State` otherwise); `Close` is idempotent. A failed `Open` leaves the reader closed. |
| Generation | §5.7, §5.9 | A reader's generation increases on `Open`, `Seek` and `Select_Tracks`; a decoder's on `Reset`. Frames carry the decoder generation. |
| Forward-only sources | §5.2 | Adapters without seeking keep a 64 KiB look-back window; reads before the window are `Not_Seekable`, never fabricated. |
| AVI index choice | §M4 task 2 | OpenDML indexes when every data stream has one, else `idx1` unless a RIFF `AVIX` follows, else a lazy scan. The idx1 offset base is the one under which the first data entry names its own chunk header (relative to `movi` first, then absolute). Entries are charged 48 bytes each and bounded by `Max_Index_Entries`. |
| AVI dropped frames | AVI RIFF reference | A zero-length video chunk advances the stream tick and yields no packet. |
| AVI PTS | §5.4 | PTS equals DTS only for intra-only codecs (raw, MJPEG) and audio; other video codecs carry DTS only, as AVI records no reordering. |
| AVI audio | §5.8 | Audio tracks are inspectable and their packets are delivered when selected (`Support = Ok`); nothing is decoded. |
| MJPEG output | §5.6 | Native planar output when the JPEG sampling maps onto a `Pixel_Format`; otherwise jpeglib converts to RGB_24. Format and size are fixed by the first picture and the track; a change is `Unsupported_Feature`. |
| jpeglib memory | §5.6, §7 | Before each picture, `8 x pixels x components + 1 MiB` (capped by what the account has left) is reserved and given to jpeglib as its allocation, coefficient and output limit; released after the picture. |
| jpeglib cancellation | §5.5 | jpeglib's `Continue` callback checks the calling task's work budget (token and deadline) through a task attribute. |
| GIF packets | §M5 task 1 | One packet per image: the extension blocks before it and the image through its data terminator. The header, logical screen descriptor and global colour table are the codec private data, fed to giflib before the first packet and after each reset. |
| GIF sync points | §M5 task 3 | Frame 0, and any frame covering the whole logical screen without a transparent index and without disposal 3. Seeking lands on one; the decoder must be reset, and refuses a non-sync frame on a fresh canvas (`Codec_Missing_Reference`). |
| GIF background | GIF89a §23, giflib canvas policy | The canvas starts as the background colour, opaque, when the global table holds the background index, else transparent black; disposal 2 restores that colour. Browsers that clear to transparent differ; this follows the specification. |
| GIF zero delays | §M5 task 2 | Kept as zero durations, reported once (`Gif_Zero_Delay`); no clamping. Repetition is reported, never performed; `Repetition.Progresses` is False when the total duration is zero. |
| GIF plain text | GIF89a §25 | Not rendered; the graphic control before it is consumed by it, as the specification says, and its delay is not added to the timeline (`Gif_Plain_Text_Not_Rendered`). |
| GIF strictness | giflib `Strict` | Reserved disposal values, out-of-bounds images and other violations giflib reports in strict mode are `Malformed`; a missing trailer after a complete image is tolerated with a warning. |
| Playback scheduling | §5.9 | Due = Anchor_Clock + ⌈(PTS − Anchor_Media) × D / N⌉ ns for rate N / D. Anchors are set by Play (first frame now), resume (paused media time), Set_Rate (media time now), seeks (the found frame now), a timeline jump back or a clock going back (continue from the media time reached), a repetition (the end of the last frame's duration) and late arrival after buffering. |
| Playback events | §5.9 | Progress and Frame_Dropped events replace a queued event of the same kind at the tail; every other kind is essential. Commands and Poll answer Need_Output while Max_Events (≤ 256) events wait, so essential events are never lost; the array keeps a reserve of 8 for the events one command adds. |
| Playback modes | §5.9 | One worker task owns the reader, the decoder and the navigator in asynchronous mode; it runs the same producer code as Poll in synchronous mode (`Produce`, `Execute`), so frames, times and order are identical. Commands wait for the worker's reply; a refused asynchronous command puts production back after the presented frame, since the queue was dropped. |
| Stop and loop target | §5.9 | Stop and repetitions seek Exact_At_Or_After to the first frame produced (before any, Previous_Sync to 0). A repetition needs a seekable input whose frames advance time; a GIF Finite_Repetition count is taken as repetitions after the first showing. |
| Untimed frames | §5.9 | Frames without a PTS are scheduled only with a fallback rate (index × D / N s from the last reposition); without one, Poll pauses the session with Timestamp_Unavailable and steps still work. |
| Frame seek | §5.7 | `Videolib.Seeking.Navigator` over a caller-owned reader and decoder, not a new session type: playback (M10) and thumbnails share it. The reader always moves to the previous random-access point for the exact modes; Next_Sync uses the next one. |
| Nearest tie | §5.7 | Target − A ≤ B − Target selects A, compared exactly in the frames' time base (2·Target against A + B). Beyond the last frame the last frame is nearest; before the first, the first. |
| Backward step | §5.7 | Seek to the previous random-access point before the frame (target = frame time − 1 ns), decode forward and keep the last earlier frame; when the point's first frame is not earlier, retry from the point before it, while the sync times strictly decrease. At the first frame the answer is End_Of_Stream with the position kept. The frame decoded after the result is held for the next forward step. |
| Failed seek state | §5.7 | Refusals before the reader moved (Invalid_Argument, Not_Seekable, Timestamp_Unavailable, Invalid_State, cancellation seen first) keep the position; every later failure is Unknown_Position. A frame without a time is delivered but also leaves the position unknown. |
| Thumbnail fraction | §5.6 | Duration × N / D floored to nanoseconds, computed exactly as a rescale from a time base of N / (D × 10^9) s. Unknown or negative durations are Timestamp_Unavailable; N > D is Invalid_Argument. |
| Shared index | §5.7 | `Videolib.Internal.Indexes` (generic over the position type) records validated sync points with per-entry charges and Max_Index_Entries; binary search while times are ordered. Matroska's lazy key index uses it; AVI, GIF and Y4M keep their container-specific tables, which hold more than sync points. |
| Render order | §7 | Visible rectangle, colour conversion in stored orientation, orientation, then one scale to the output size. Scaling after orientation, so an axis-aligned area average sees the displayed picture. |
| Sample aspect | §7 | The width carries the sample aspect ratio: display width = stored width x N / D rounded half up (at least 1), height kept; a quarter turn swaps the sides. Aspect correction may enlarge the width even without `Upscale`, which governs only fitting into a box. |
| Fit rounding | §7 | `Fit_Within` compares DW x BH with BW x DH: the limited side takes the box side, the other is rounded half up and capped by the box. A picture inside the box is kept unless `Upscale`. |
| Chroma siting | H.273 §8.7 | Chroma sample C sits at luma 2C (co-sited), 2C + 1/2 (centred) or 2C + 1 (bottom) per axis, from chroma_sample_loc_type; unsignalled is type 0. Linear interpolation weights are quarters; the 2-D sum is rounded half up once; edges clamp to the outermost sample. |
| Gray rendering | §7 | Only the range applies to gray formats: the matrix, signalled or not, is ignored. |
| Matroska time base | RFC 9559 §11 | Packets are in nanoseconds: (Cluster Timestamp + relative) x TimestampScale, exactly. Laced frames after the first are timed with the track's DefaultDuration, else unknown; BlockDuration applies to unlaced blocks. DTS equals PTS only for intra-only codecs, audio and subtitles. |
| Matroska unknown sizes | RFC 8794 §6.2, RFC 9559 | Only the Segment and Clusters may have an unknown size; an unknown-size Cluster ends at an element that is Segment-level or top-level. Any other unknown size is `Malformed`. |
| Matroska metadata | §M6 task 2 | Each metadata element kind is parsed once, before the first Cluster or through the SeekHead (seekable sources only); a SeekHead position is visited once, so cycles end. Nested SimpleTags and nested ChapterAtoms are not reported; attachment data is never read. DocType and CodecID are never cut by `Max_Metadata_Field`: longer than 128 bytes or not printable ASCII is `Malformed`. |
| Matroska CRC-32 | RFC 8794 §11.3.1 | Verified for metadata masters within `Max_Metadata_Bytes` and Clusters within `Max_Packet_Bytes`; a mismatch is `Integrity_Error`. Larger elements are noted as not verified. |
| Matroska seeking | §M6 task 4 | A cue is used only when its Cluster holds a key block of the track at or after the cue time; otherwise cues are dropped for the session (`Mkv_Cue_Invalid`) and key blocks are scanned and indexed lazily. Previous_Sync before every key lands on the first. |
| Matroska content encoding | §M6 task 4 | One ContentEncoding with header stripping (ContentCompAlgo 3) of frames (scope 1) is applied; any other encoding refuses the track, so its packets are not delivered. |
| WebM | WebM guidelines | DocType `webm` restricts tracks to VP8, VP9, AV1, Vorbis, Opus and WebVTT and forbids content compression and Attachments; a violation refuses the track or ignores the attachments, with `Mkv_Webm_Violation`. |
| GIF forward-only | §5.2 | Only the extensions before the first image (within 32 KiB) are inspected at open; frames are framed while read; duration and count are unknown; seeking is `Not_Seekable`. |
| Support vocabulary | §12 | `Planned`, `Implemented_Unverified`, `Verified`, `Unsupported`; only `Verified` is advertised. |

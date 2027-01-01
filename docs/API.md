# API overview

Every public declaration carries a GNATdoc comment; `alr exec -- gnatdoc -P docs/public_docs.gpr --style
leading --generate public --backend html -O obj/docs/html` renders them. This page gives the contracts that
span packages.

## Statuses

Operations report a `Videolib.Status_Code` through an `out` parameter and do not raise for bad input.
`Control_Status` values (`Ok`, `End_Of_Stream`, `Need_Input`, `Need_Output`, `Would_Block`) describe progress;
`Unsupported_Status` values say what is not supported; `Damage_Status` values say the input is damaged;
the rest are limits, I/O, state and cancellation. ERRORS.md lists all of them and all diagnostic codes.
Exceptions signal programming errors (a violated precondition), never media problems.

## Ownership

- A `Source` opened by the caller stays the caller's; a reader opened on it holds a lease, and `Close` of
  the source is `Invalid_State` while leased. `Open_File`/`Open_Memory` of a reader own their source.
- An adapter must outlive the source it is opened on and must not call back into it (that is refused with
  `Invalid_State`).
- `Packet` and `Frame` are reference-counted: assignment shares, `Release` drops one reference, the last
  reference frees the storage and returns its memory charge. They remain valid after the reader, decoder
  and source are closed.

## Supported file types

`Videolib.Formats.Supported_Extensions` and `Supported_Media_Types` list the video file types videolib reads, for file
dialogs and associations; `Is_Supported_Extension` answers for one extension. They follow `Videolib.Capabilities`, which
answers for containers, codecs in a container and features. A listed type is no promise for a given file, since its
codec decides: `Formats.Probe_File` opens the file and says whether it has a playable video track.

## Reading

`Videolib.Readers.Open*` detects the container, opens it within `Max_Probe_Read_Bytes`, and selects by
default the first supported video track (audio and subtitles only when `Reader_Options` asks).
`Next_Packet` returns packets of selected tracks in file order, `End_Of_Stream` at the end (stable), or a
failure after which the reader is `Failed`. Media without a playable video track (HEVC video, encrypted video, sound
or subtitles only) do not open: the status is the first video track's reason, or `Unsupported_Codec` without video, and
`Diagnostics` names it. `Formats.Probe_*` and `Subtitles.Load_*` behave the same. `Seek` takes nanoseconds and lands on a sync point
(`Previous_Sync`/`Next_Sync`).

Readers never repeat an animation: after the last frame they return `End_Of_Stream`. The repetition a GIF
signals is reported in `Media_Info.Repetition` (kind and stored count, unchanged); `Repetition.Progresses` is
False when the animation's total duration is zero, and a caller that repeats must not loop it. Zero frame
durations (GIF delays of 0) are delivered as zero; how long to show such a frame is the caller's policy, and the
library applies none.

MPEG transport streams with several programs give the tracks of all of them; `Select_Tracks` chooses. The reader goes
on after lost or damaged data and says so in `Diagnostics`.

## Decoding

`Videolib.Decoders.Configure` takes a `Track_Info` (from `Readers.Inspect`) and the container kind.
`Submit` decodes one packet in decode order (`Need_Output` when the output queue is full — receive, then
resubmit the same packet); `Receive` returns frames in presentation order (`Need_Input` when none is ready);
`Drain` flushes delayed frames, after which `Receive` ends with `End_Of_Stream`; `Reset` discards state and
starts a new generation; a fatal error leaves the decoder `Failed` until `Reset`. `Configure (..., Workers)`
gives VP8, VP9, AVC, FFV1 and MJPEG `Workers - 1` helper tasks (at most `Max_Workers`), started at
Configure and joined at Close; both are 4 by default. The frames, statuses and diagnostics are those of one
worker. For transport and program streams a damaged picture is not a fatal error: it is dropped, decoding goes on at the
next access point, and `Damaged_Pictures` counts. AVC frames leave in display order, so some come only with later packets or `Drain`. MJPEG decodes whole
pictures side by side, so up to `Workers - 1` frames come only with later packets, `Catch_Up`
(which completes the pictures under way) or `Drain`.

`Configure (..., Layers)` chooses among the versions that H.264 can hold (`Videolib.Layers`): `Views => All_Views` gives every view of
3D video, one frame for each with the same time (`Frame_Info.View`, `View_Id`, `View_Count`); `Max_Dependency`, `Max_Quality` and
`Max_Temporal` lower the size, the quality or the frame rate of scalable video and save the work of the layers left out.
`Videolib.Playback` has no such choice: it shows the base view and the highest layer.

## Frames

`Videolib.Frames.Info` gives the layout (`Videolib.Pixel_Formats.Frame_Layout`: format, depth, planes with
width, height, row bytes, stride and offset), visible size, sample aspect, colour description, timestamps,
generation and sequence. `Read_Plane` passes a read-only view of one plane; `Copy_Plane` copies into caller
storage with a caller stride; `Sample` reads one sample (16-bit formats little-endian). A format with planar alpha
(`Pixel_Formats.Has_Alpha`) has it, straight, in its last plane: `Is_Alpha` and `Is_Chroma` tell what a plane holds. `Interlaced` says
the picture holds two interleaved fields, as signalled, and `Top_First` which of them is the earlier one;
`Videolib.Filters` deinterlaces.

## Rendering

`Videolib.Rendering.Render` turns a frame into an `Imagelib.Image` (R, G, B, A bytes, straight alpha,
top-left row-major, no row padding); `Render_To` writes the same rows into caller storage at a caller
stride, after checking the storage before doing any work; `Output_Size` predicts the size. The steps are
fixed: visible rectangle, colour conversion (frame metadata, overridden by `Render_Options.Colour`, then the
documented fallback), chroma interpolation at the signalled siting (`Linear_Chroma`) or replication
(`Nearest_Chroma`), display orientation (`Orient`), sample aspect on the width (`Correct_Aspect`), then the
output size of `Mode` (`Display_Size`, `Fit_Within` a box, enlarging only with `Upscale`, or `Exact_Size`)
made by `Imagelib.Scale`. The report gives the size, the colour description used and the diagnostics. HDR
pictures (PQ or HLG) are tone mapped to standard range, always with a `Render_HDR` diagnostic; `Render_Options.HDR`
can refuse them (`Refuse_HDR`) or keep their code values (`Keep_HDR`). `Render_Deep` gives a frame of 16 bits a
channel (`RGBA_64`) in the picture's own transfer and primaries, without a tone curve, for a program that has an
HDR output; `Frame_Info.Light` and `Video_Description.Light` carry the mastering display and the content light
levels. Interlaced pictures are rendered with both fields
interleaved and a `Render_Interlaced` warning (moving edges look combed); `Refuse_Interlaced` refuses them, for
callers that want to deinterlace first (`Videolib.Filters`). Primaries are reported, and converted only by tone mapping.

## Filters

`Videolib.Filters.Chain` changes frames between decoding and rendering. `Configure` gives it a `Filter_List` of up to
16 filters, applied in order; then `Push` a frame, `Pull` results until `Need_Input`, and `Finish` after the last
frame until `Pull` answers `End_Of_Stream`. `Reset` starts anew, after a seek for example. Frames keep their pixel
format, and their times unless a filter is there to change them.

| Filter | What it does |
|---|---|
| `Deinterlace` | `One_Field`, `Blend` or `Adaptive` (moving parts only), one picture a frame or, at `Field_Rate`, one a field; progressive frames pass |
| `Restore_Film` | takes back the 2:3 pulldown of film in 60-field video; other video passes |
| `Crop`, `Scale` | a rectangle; a new size, bilinear, bicubic or Lanczos |
| `Rotate`, `Mirror` | quarter turns, left-right or top-bottom |
| `Adjust` | brightness, contrast, saturation, gamma |
| `Sharpen`, `Blur`, `Denoise` | the neighbourhood of each sample, or the frames before |
| `Overlay`, `Fade` | a picture with alpha on top; from or to black |
| `Change_Rate` | a steady frame rate, by repeating and leaving out frames |

`Session_Options.Filters` applies a list in a playback session, `Players.Play_File` and `Thumbnail_Request` take one
too. Players and thumbnails deinterlace by default (`Filters.Deinterlaced`); sessions do nothing unless asked. In a
session a step back goes to the first picture made of the frame before, and `Change_Rate` counts anew after a seek.
A thumbnail's filters see that one frame only.

## The graphics card

`Card => Prefer` or `Require` in `Decoders.Configure`, `Session_Options` and `Players` lets the graphics card decode;
in `Encoders.Configure` and as `Encoding_Card` in `Converting.Convert_Options` it lets the card encode H.264, and
`Videolib.Card_Rendering` renders on it. The default is `Off`. [GRAPHICS_CARD.md](GRAPHICS_CARD.md) has the contract, the
limits and measurements.

## Seeking and stepping

`Videolib.Seeking.Navigator` tracks the presentation position of a reader and a decoder the caller opened
and configured. `Seek_Frame` takes a time in nanoseconds and a mode: `Previous_Sync` and `Next_Sync` give
the frame of a random-access point; `Exact_At_Or_After` the first frame at or after the time;
`Nearest_Frame` the nearest frame (a tie gives the earlier, beyond the end the last frame). It moves the
reader to the previous random-access point, resets the decoder, decodes the pre-roll in decode order and
discards earlier frames. `Step_Forward` gives the next frame; `Step_Backward` the previous one, by seeking
to earlier random-access points (never by decoding backwards). The result reports the requested time, the
random-access point, the frame's time and exactness. A refusal before anything moved keeps the position;
any later failure leaves `Unknown_Position`, from which only a new seek (or a reopen when the reader failed)
continues. Pre-roll is bounded by `Max_Seek_Scan_Packets` and `Max_Seek_Scan_Bytes` per call and checks
the cancellation token at every packet. Frames of an older reader or decoder generation are never
delivered; one frame decoded ahead (after a backward step or a nearest-frame seek) is held by the
navigator, charged to the decoder, until the next forward step or `Forget`.

## Thumbnails

`Videolib.Thumbnails.Extract` (over an open navigator, reader and decoder), `Extract_Memory` and
`Extract_File` decode one frame chosen by the caller's policy (`First_Frame`, the default; `At_Time`;
`At_Fraction` of the known duration) and seek mode, and render it with `Videolib.Rendering` (by default
fitted within 256 x 256 without enlargement). The report gives the requested and actual times, a
`Time_Status` of `Timestamp_Unavailable` when the frame has no time, exactness and the rendering report.
There is no content heuristic and no separate decoding path.

## Playback

`Videolib.Playback.Session` opens a file or bytes with one video track (the default one or
`Session_Options.Video`) and presents its frames on a `Clock` (`System_Clock` by default; `Manual_Clock` for
deterministic use). Opening decodes the first frame, which the first `Poll` presents: a variant of the codec that is
not supported and that only the video data shows is refused at once (`Unsupported_Profile`, `Unsupported_Feature`),
while damaged data is reported when it is reached. `Formats.Probe_File` and `Readers` decode nothing and cannot tell.
The caller calls `Poll` on its own thread: it answers `Ok` with the frame that became
due, `Would_Block` when none is due (`Next_Due` says when), `End_Of_Stream` once Ended. Commands: `Play`,
`Pause`, `Stop`, `Seek`, `Set_Rate` (1/4 to 4), `Step_Forward` and `Step_Backward` while paused, and
`Select_Video`. Events (`Next_Event`) report state changes, format changes, seeks, failures, progress
(coalesced), track changes, audio not decoded, discontinuities, dropped displays, repetitions and the end;
when Max_Events essential events wait, commands answer `Need_Output`. Looping and late-frame dropping happen
only when the options ask. In `Asynchronous` mode one worker task decodes up to `Ahead_Frames` ahead; the
frames and their order are those of the synchronous mode. `Decode_Workers` (4 by default) gives the
decoder helper tasks; the worker and the helpers together are at most `Max_Workers` (`Tasks`). `Close` cancels and joins the worker; frames the
caller kept stay valid. `Accounting` reports the memory still charged.

Audio is a packet boundary (M16) with an optional decoder (M22). `Session_Options.Audio` (or `Select_Audio` later, on
seekable input) names an audio track; its compressed packets, with exact times and the track's
`Codec_Private`, come from `Next_Audio` together with an audio generation. `Audio_Flush` events (seek, Stop,
track change, loop) start a new generation: the consumer drops what it holds of the old one. `Audio_Timing`
events (Play, Pause, a rate change) carry the current generation too. A bounded queue
(`Max_Packet_Queue`, `Max_Compressed_Queue_Bytes`) holds the packets the consumer has not taken; while it is
full, video production stops and `Poll` answers `Need_Output`. With `Audio_Clock` set to
`Audio_Master_Pause` or `Audio_Master_Fallback` the consumer drives the presentation by
`Report_Audio_Clock (Generation, Position)`: frames are due by the reported media position. Without a report
for `Audio_Stall`, the first policy holds the presentation in Buffering until the next report; the second
continues on the session's clock and reports `Audio_Clock_Lost`. A report going back is a clock
discontinuity. `Video_Clock` (the default) ignores the consumer's clock and refuses reports. Without
`Audio`, playback is video-only and the audio tracks are reported (`Audio_Not_Decoded`).

`Next_Audio_Samples` takes the same packets and decodes them (`Videolib.Audio`, through audiolib) into an
`Audiolib.Buffers.Buffer`, with the media time of its first sample and the audio generation; `Audio_Format`
describes the samples once known (rate, channels, sample kind, speaker positions). The decoder restarts at
each `Audio_Flush` generation, with the samples at the frame presented. A consumer uses `Next_Audio` or `Next_Audio_Samples`, not both. Outside
playback, `Videolib.Audio.Audio_Decoder` decodes a track's packets from a `Reader`: `Configure` with the
track's `Track_Info`, then `Decode` each packet; `Decodable` tells beforehand whether a track is accepted. The
samples lie on the media timeline: the track's CodecDelay and the packets' `Discard_Padding` are removed and
nothing before time 0 is returned. After a seek call `Reset`, then `Start_At` with the time reached to leave out what a
long packet holds from before it. Channels come in each codec's own order, with their loudspeakers in
`Description.Positions`; `Set_Output` asks for the order of a WAVE channel mask (`Mask_Order`) or for a mix to stereo or mono
(`Stereo_Mix`, `Mono_Mix`); `Session_Options.Audio_Output` does the same for `Next_Audio_Samples`. Sound output is the
application's; `Videolib.Players` plays surround sound as stereo.

## Video over the network

`Videolib.Network.Files.File` is a source adapter for a file over HTTP or HTTPS: open it, give it to `Sources.Open_Adapter`, and
that source to `Readers.Open` or `Playback.Open_Source`. `Videolib.Network.Streams.Stream` (HLS, DASH) and
`Videolib.Network.RTSP_Streams.Stream` are packet feeds for `Readers.Open_Feed`, `Playback.Open_Feed` and `Players.Play_Feed`. Every
`Open` takes the rules that say which addresses are allowed (NETWORK.md).

A program can write a feed of its own by implementing `Videolib.Feeds.Packet_Feed`: `Describe` gives the tracks, `Next_Packet`
the packets in decoding order, `Seek` moves. `Need_Input` means that there is nothing yet: a reader passes it on, a
session waits and goes on by itself, and a seek waits at most a minute without anything new before `Timed_Out`. The feed or source belongs to the caller, who keeps it until
the reader, session or player is closed.
`Packets.Set_New_Headers` announces that the coding changes with a packet. `Videolib.Elementary_Streams` cuts pictures out of
plain MPEG video bytes, and `Videolib.Sound_Frames` reads the headers of AAC and MPEG audio frames, for feeds that get no more
than bytes.

## Writing files

`Videolib.Copying.Copy_File` brings a file, or a part of it, into the container that the target's extension names.
`Copying.Copy` does more: `Strand_Vectors` hold strands that run beside each other, each a list of pieces that follow each
other, and `Copy_Options` the title, tags, chapters, attachments and subtitles, limits, a cancellation token and an observer
that is told the progress. The `Copy_Report` says what became of each track and where each piece began.

`Videolib.Writers.Writer` takes packets: `Open` on an open `Videolib.Outputs.Output`, `Add_Track`, `Write` for each packet with the
track number that `Add_Track` gave, `Finish`. `Abandon`, or finalization before `Finish`, leaves the target as it was. An
`Output` is a file, memory (`Contents` after `Commit`) or a program's `Output_Adapter`. See WRITING.md.

## Encoding

`Videolib.Encoders.Encoder` takes frames: `Configure` with the `Frame_Info` of the first, `Track` for `Writers.Add_Track`, `Submit`
for each frame, `Receive` until `Need_Input`, and at the end `Drain` and `Receive` until `End_Of_Stream`. `Encoder_Settings` names
the codec, quality or bit rate, effort, key pictures and what a codec may leave out. Packets of H.264 come in the order of
decoding, with their times; the lossy encoders give the first ones only after some frames. See ENCODING.md.

`Videolib.Converting.Convert_File` converts a whole file, and `Convert` a source into an output: `Convert_Options` choose the tracks,
codecs, qualities, filters, channels, beginning and end, and carry limits, a cancellation token and an observer. The
`Convert_Report` says what became of each track, how many pictures were encoded or left out, and the most memory it took.

## Subtitles

`Videolib.Subtitles` parses SRT and WebVTT text (`Parse`, `Parse_File`) and loads the text subtitle tracks of
Matroska and WebM files (`Load_Memory`, `Load_File`, `Load_Track` over an open reader) into a `Cue_Track`:
cues with identifier, start and end in nanoseconds, text and settings, sorted by start and then by source
order. Text is validated UTF-8; NUL becomes U+FFFD. `Parse_Options` choose the markup policy (strip tags and
decode character references, the default; keep the text as written; refuse markup with
`Unsupported_Feature`) and the error policy (refuse the input, the default; or skip a bad cue and count it in
`Skipped`). Markup and settings are never interpreted: nothing they name is opened or fetched. `Active`
returns the cues active at a time in that order, `Next_Change` the next start or end. A playback session with
`Set_Subtitles` follows the presentation: `Active_Cues`, `Cue_Generation` and coalesced `Cue_Change` events
(at cue boundaries, which `Next_Due` includes, and after a seek, a track change or a discontinuity).

### Subtitles with their looks

`Subtitles.Scripts` keeps styles, places and animation: `Parse` reads ASS, SSA, TTML and SCC files, `From_Cues` takes SRT
and WebVTT cues parsed with `Keep_Markup`, and `Load_Track` and `Load_File` read a text track, or the
captions carried in a video track (`Service` 1 to 4 for CEA-608 channels, from 5 on for CEA-708 services). `Resolve` gives
an event as it looks at a time, `Plain_Text` its words and `To_Cues` a `Cue_Track`. `Subtitles.Pictures` does the same for
Blu-ray (`Parse_SUP`), VobSub (`Parse_VobSub`), DVD and DVB pictures; copy a `Picture` before you look at its `Parts`.

`Subtitles.Drawing.Painter` draws either kind:

```ada
Painter.Load_File ("film.mkv", Track => 3, Status => Status);  --  With the fonts attached to the file.
Painter.Add_System_Fonts;                                      --  Only when you want them.
Painter.Draw (Time, Image, Drawn, Status);                     --  Image is any RGBA picture.
```

`Changes_Between` says whether two times may look different. A painter remembers its last drawing, so the pictures that
follow cost little. `Over_Limit` means the drawing would take too much work; the picture is then as it was.

A player takes its first position, track, speed (in quarters, 1 to 16), volume, output device and sound settings in `Play_File`,
and `Players.Apply` changes them later: pause, resume, exact seek, single steps, video and audio track, speed, volume, device and
`Sound_Settings` (balance, delay, pitch kept or not). `Apply` waits until the player has done it, five seconds at most; call it
from a task that may wait. After `Timed_Out` the player has failed: stop it. Call `Check_Output` now and then to notice a sound
device that hangs; a device lost while playing ends in `Failed` rather than in silence. `Metrics`, `Audio_Position` and
`Audio_Track` say what is going on, and `Subtitle_Text` gives the words shown, for a screen reader.

```ada
Player.Apply (Videolib.Players.Seek_Exact, Status, Position => 90_000_000_000);
Player.Apply (Videolib.Players.Change_Rate, Status, Speed => 6);  --  One and a half times as fast.
```

`Drawing_Options.Text` puts the viewer's own font, colour and background box in place of those of text subtitles.

`Players.Show_Subtitles` reads a track of the file played on a task of its own (`Subtitles` is `Loading`, then `Shown` or
`Unavailable`), or takes a script or pictures from elsewhere; `Draw_Subtitles` lays what belongs to the current frame
over your picture. `Thumbnail_Request.Subtitles` names a track to draw on a thumbnail; when that fails the thumbnail
comes without them and `Thumbnail_Report.Subtitles` says why. Reading a track goes through the whole file.


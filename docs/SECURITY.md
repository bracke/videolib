# Security, resources and limits

Input bytes are untrusted, whatever their source; caller adapters are trusted code whose data is untrusted
(§6). videolib parses inert data only: no scripting, no external references, no attachment extraction, no
file access other than the source the caller opened, and no network access but through `Videolib.Network`.

## Limits

`Videolib.Limits.Limit_Set` holds every bound; `Default_Limits` are the values of §6, `Fuzz_Limits` the
fuzz profile, `Hard_Maxima` the largest values `Is_Valid` accepts. `Tighten` takes the field-wise minimum.
File content never raises a limit.

| Field | Default | Fuzz | Enforced by |
|---|---:|---:|---|
| `Regular_Only` | off | off | `Sources.Open_File`: when on, a path must lead to a regular file, asked of the opened file itself; a symbolic link as its last part, a directory or a pipe is `Unreadable`. `Tighten` keeps it on when either side asks for it |
| `Max_Side` | 8192 | 1024 | demultiplexers at open, raw decoder at configure |
| `Max_Frame_Pixels` | 33,177,600 | 1,048,576 | same |
| `Max_Session_Memory` | 512 MiB | 64 MiB | the session account of every reader and decoder |
| `Max_Packet_Bytes` | 32 MiB | 8 MiB | `Containers.Read_Payload`, `Packets.Create` |
| `Max_Compressed_Queue_Bytes` | 32 MiB | 8 MiB | the audio packet queue of a playback session (M16) |
| `Max_Output_Queue_Frames` | 4 | 4 | decoder output queue (`Need_Output`) |
| `Max_Reference_Frames` | 16 | 16 | codecs with references: VP8 keeps three (M12), VP9 eight slots (M15; below 8 is `Over_Limit`), AVC as many as the sequence asks for, at most 16 (M13; more than the limit is `Over_Limit`) |
| `Max_Packet_Queue` | 64 | 64 | the audio packet queue of a playback session (M16): full stops video production |
| `Max_Subtitle_Bytes` | 16 MiB | 1 MiB | one subtitle file or the packets of one text track (M16) |
| `Max_Picture_Subtitle_Bytes` | 256 MiB | 8 MiB | one file or track of picture subtitles (M31) |
| `Max_Font_Bytes` | 128 MiB | 8 MiB | the fonts that one source of subtitles brings along (M31) |
| `Max_Cues`, `Max_Cue_Bytes` | 100,000, 16 KiB | 10,000, 16 KiB | cues per track; bytes of one cue text, identifier or settings (M16) |
| `Max_Tracks` | 64 | 64 | demultiplexers |
| `Max_Metadata_Bytes`, `Max_Metadata_Field` | 4 MiB, 64 KiB | same | `Containers.Clean_Text` and metadata parsers |
| `Max_Parse_Depth` | 32 | 32 | nested containers (M4+) |
| `Max_Index_Entries` | 1,000,000 | same | every index (Y4M frame index now) |
| `Max_Probe_Read_Bytes` | 64 MiB | 16 MiB | added to the reader's work budget for opening |
| `Max_Seek_Scan_Bytes`, `Max_Seek_Scan_Packets` | 128 MiB, 8192 | 16 MiB, 8192 | packet scans while seeking without an index (M4+); packets and bytes of frame pre-roll per `Videolib.Seeking` call, all backward-step attempts together (M9) |
| `Max_Workers`, `Max_Events` | 4, 256 | same | tasks (M10, M18): an asynchronous session's worker plus a decoder's `Workers - 1` helper tasks (VP8, VP9, AVC, FFV1, MJPEG), all started at Open or Configure and joined by Close, never one per frame or block; Over_Limit beyond it; queued events (at most 256; Progress and Frame_Dropped coalesced, essential events refuse commands with Need_Output) |
| `Max_Work_Units` | 250 million | 1 million | every operation's work budget |

## Memory accounting

Every allocation that depends on input is reserved on the session account before it is made and released
when the last handle to it goes: buffers are charged their length plus 64 bytes of overhead, index entries 8
bytes each. A failed reservation is `Over_Limit`; a failed allocation (`Storage_Error`, or a failure injected
by tests) rolls the reservation back and is `Out_Of_Memory`. `Accounting` of readers and decoders returns
live and peak charge.

Upstream decoders allocate their own working storage, which videolib bounds and charges in advance:

- jpeglib (MJPEG): before each picture `8 x pixels x components + 1 MiB`, capped by what the account has left,
  is reserved and passed as jpeglib's allocation, coefficient and output limit; released after the picture. With
  helper tasks each picture under way reserves in advance the most it can need (this, the packet, its planes and its
  frame); without room for another, the pictures before it are finished first.
- audiolib (audio tracks): it applies its own default limits, 64 MiB of decoder memory among them, outside the
  session account.
- giflib (GIF): while the decoder exists, `13 x canvas pixels + 1 MiB` is reserved (giflib's RGBA canvas and
  restore snapshot, its indexed frame buffer, LZW tables and the output canvas), and giflib's
  `Max_Allocation_Bytes`, canvas, snapshot and output limits are set within it. A logical screen beyond
  `Max_Side` or `Max_Frame_Pixels` is refused before anything is allocated.
- Theora and VP3 reserve four pictures' samples and working data per coded block at the first picture, VP6 its reference
  pictures and one record per macroblock, Screen Video 3 bytes per pixel (12 and 8 bytes per block for version 2).
- Ogg keeps one packet under way per stream, charged as it grows; FLV one cache of 256 KiB. Both are limited to 4,096
  joined parts, and opening them reads at most 4 MiB (Ogg) or 9 MiB (FLV) ahead of the media. Script data of FLV are read
  to 16 levels and 65,536 values, and kept as text within `Max_Metadata_Bytes`.
- ASF keeps one packet, of at most 16 MiB, and one media object per track, within `Max_Packet_Bytes`; it reads at most 10,000
  header objects, and a seek without an index at most `Max_Seek_Scan_Bytes`. VC-1 and Windows Media Video reserve their
  reference pictures and one record per macroblock at the first picture.
- MXF keeps the metadata of one partition within `Max_Metadata_Bytes`, at most 20,000 sets of them, and its index within
  `Max_Index_Entries`; every length and offset is checked against the file. ProRes and VC-3 reserve one picture, after its
  size was checked against the limits.
- A compressed QuickTime movie header is unpacked to at most `Max_Metadata_Bytes`, whatever size it states.
- Indexes are charged per entry: AVI 48 bytes, GIF 48 bytes, Matroska cues and key blocks 48 bytes, Y4M 8
  bytes. Matroska tags, chapters and attachment descriptions are charged their text plus 64 bytes against
  `Max_Metadata_Bytes`.
- Rendering charges a memory account of `Max_Session_Memory` for the converted picture (4 bytes a pixel), the
  oriented copy, and for scaling the source and output pictures again (imagelib's premultiplied copy and its
  result), before each is made; every picture is within `Max_Side` and `Max_Frame_Pixels`. The one
  `Imagelib.Scale` call is charged in advance and is not interruptible; conversion and orientation check
  cancellation every row.
- MP4 and QuickTime: each track reserves `6 x 4096 + 1024` bytes for its sample-table windows and state
  before it is parsed; sample tables are never loaded whole, so a table of any length costs the same memory.
  Tracks beyond `Max_Tracks` are ignored with `Track_Limit`. Codec configurations are within
  `Max_Metadata_Field`.
- MPEG-1 and MPEG-2: three frames of 384 bytes per macroblock (512 for 4:2:2) and one byte per macroblock that notes
  whether it was decoded, reserved when the first picture or a new size comes.
- MPEG transport and program streams: each stream collects one picture or sound frame, at most `Max_Packet_Bytes`;
  programs, streams (`Max_Tracks`) and table sections are bounded, a table is used only when its check value is right,
  and the pictures held back for their sound are within 16 MiB. Opening reads at most 8 MiB from the start and 16 MiB
  from the end, a seek at most `Max_Seek_Scan_Bytes`.
- MPEG-4 Part 2, H.263 and Microsoft MPEG-4: four pictures of 384 bytes per macroblock with its motion and prediction
  state, and with data partitions one more record per macroblock, reserved when the first picture or a new size comes.
- AVC: each picture of the decoded picture buffer (at most 16, and the one being decoded) reserves 384 bytes (256 for gray and 512 for
  4:2:2 video, and twice as much above 8 bits) of
  samples and its motion data per macroblock; the macroblock state, the parameter sets and the unescaped NAL unit are
  reserved too. All of it is released when the decoder is closed.
- FFV1: the configured decoder reserves 2 bytes per sample of its planes (4 for 16-bit RGB) and 64 bytes per slice raster cell,
  plus 32 bytes per context of coded initial states, within `Max_Side`, `Max_Frame_Pixels` and a configuration
  record within `Max_Metadata_Field`; each key frame reserves per slice 32 bytes (range coder) or 16 bytes
  (Golomb-Rice) per context of its two table sets, at most 32768 contexts each, released at the next key
  frame or when the decoder is closed. Every output frame is charged its picture.
- H.264, VP8 and VP9 encoders reserve at Configure all that they keep: the pictures that wait for their group, the references
  and the state of each block, together about 95, 37 and 108 MiB at 1920x1080. A coded picture is charged when it is complete.
- GIF comments kept as tags are charged their length plus 64 bytes against `Max_Metadata_Bytes`.

## Work units

A work budget is charged before work is done and is never charged zero for a step that makes progress:

| Work | Units |
|---|---|
| Reading from a source through a demultiplexer | bytes read + 1 per read call |
| Raw decode | stored frame bytes |
| Index construction (Y4M) | the bytes of each `FRAME` line read |
| AVI chunk walk and index | 1 per chunk header and index entry, plus bytes read |
| MJPEG picture | packet bytes + pixels |
| GIF block walk | 1 + size per data sub-block (extension floods are charged per block) |
| GIF frame | packet bytes + canvas pixels, + 1 per giflib event |
| Rendering | visible pixels for conversion, again for orientation, source + output pixels for scaling |
| EBML element walk | 1 per element header, plus bytes read; CRC-32 verification charges the bytes covered |
| MP4 box walk and tables | 1 per box header and per sample entry and edit, 1 per table entry validated at open (`stts`, `ctts`, `stsc`, `stss`), plus bytes read; per packet 1, plus 1 per sample skipped inside a chunk and per time run crossed; a seek 1 per sync sample examined |
| IVF frame walk | bytes read, as for every demultiplexer; the key-frame scan for seeking is bounded by `Max_Seek_Scan_Bytes` and `Max_Seek_Scan_Packets` |
| VP8 frame | 384 per macroblock of each row decoded, 256 per macroblock of each row loop-filtered |
| VP9 frame | 6144 per 64x64 superblock of each tile row decoded, 4096 per superblock of each row loop-filtered |
| AVC picture | 768 per macroblock, in every view, and in every size and quality layer that is decoded |
| Encoding a picture in H.264 | 256 per macroblock, and again once, twice or four times that by effort; 256 more each time a picture is encoded again for its bit rate |
| Encoding a picture in VP8 | 512, 768 or 1280 per macroblock by effort; 512 more each time again |
| Encoding a picture in VP9 | 4096 per 64x64 superblock, and again twice, four or eight times that by effort; 8192 more each time again |
| MPEG-1 and MPEG-2 picture | 384 per macroblock of the frame or field; 256 per macroblock when the picture size changes |
| MPEG-4 Part 2, H.263 and Microsoft MPEG-4 picture | 384 per macroblock, 768 with a second (PB) picture; 256 per macroblock when the picture size changes |
| FFV1 | 32 per coded initial-state context of the configuration record; per frame, the line width plus 1 for every line of every plane of every slice |

A reader's budget, `Max_Probe_Read_Bytes + Max_Work_Units`, covers opening and is restarted for each
`Next_Packet` and each `Seek`; a decoder's, `Max_Work_Units`, is restarted for each `Submit` and `Drain`. So
long playback is not charged forever against one operation, while a single hostile operation is bounded.
Exhaustion is `Over_Limit` (diagnostic `Work_Limit`). Codec milestones add their units (symbols, blocks,
filter operations) to this table before they are implemented.

## Cancellation and deadlines

`Cancellation_Token` is a shared atomic flag; budgets check it on every charge, so cancellation is seen at
the next read or decode step. An optional monotonic deadline (`Work_Budget.Start`) is checked at most every
4096 charges. A caller adapter that never returns cannot be interrupted: adapters must cooperate.

Inside upstream decoders: jpeglib calls back through its `Continue` hook, which checks the token and the
deadline, so a picture is interrupted mid-decode. giflib has no callback: videolib checks between giflib calls
(each extension block, each image), so one image's decode is bounded by the packet size and giflib's limits but
is not interrupted (§5.5 "bounded but not immediately cancellable").

## Validation rules

Every size and offset is checked before use with explicit arithmetic (`Videolib.Internal.Checked`, 256-bit
products for time); overflow is a status, never wrap-around. Text is validated UTF-8 (invalid sequences
replaced by U+FFFD), bounded and cut at character boundaries. Readers never return bytes they did not read:
a short source is `Truncated`, never zero-filled. Unknown optional syntax is skipped only with a validated
length; unsupported mandatory syntax is refused before any frame is marked decoded.

## Verification

Malformed and truncated cases of every format have named tests; `fuzz_video` mutates every fixture (bit
flips, boundary bytes, truncation, insertion, deletion, duplication, size-field corruption) under
`Fuzz_Limits`, reads each input from memory and from a forward-only source, and fails on any exception or an
input slower than 5 seconds; `check_all` runs it.

Movie fragments (M17) are bounded like sample tables: every `moof` and `mdat` and every fragment sample counts
against `Max_Index_Entries`, each sample costs one work unit when it is scanned or delivered, and the
per-fragment summaries (128 bytes) and loaded samples (64 bytes each, one fragment per track at a time) are
charged to the session memory budget. Sample counts are checked against their run box before any entry is
read, offsets and times against the file size and the 2^61 tick range before any arithmetic, and every sample
must lie inside a media data box.

## Playback tasks (M10)

An asynchronous session creates exactly one worker task at Open and none in synchronous mode. The worker is
the only user of the session's reader and decoder while it runs; the caller and the worker share one
protected object (a bounded frame queue of `Ahead_Frames` ≤ 64 entries, one command slot, one reply slot).
No caller code runs inside a protected action or on the worker. Every repositioning command starts a new
generation in the same protected action that posts it, so a frame decoded for an older position is
rejected and released, never shown. Queued frames are charged to the decoder's memory account
(`Max_Session_Memory`). Close cancels the session token (checked at every packet of pre-roll), stops the
queue, waits for the worker's exit and joins it; a caller-supplied source adapter that never returns is the
one case Close cannot bound. An exception in the worker is a programming error: it is kept and raised again
on the caller's next operation, never turned into a status.

## The graphics card (M33, M38)

Off unless the application asks. It adds the system's Vulkan loader and the card's driver, which run in the process and are
not written in Ada, to what must be trusted with a video's data. videolib's parser checks parameter sets, headers and
references before the driver sees a picture, and refuses what the driver does not list; the entropy-coded slice data goes
to the card unchecked. Memory on the card and shared with it is charged to `Max_Session_Memory` before it is allocated.
Every wait has a time limit, after which the device counts as lost. No setting of a driver or loader is changed. For
untrusted files where the driver is not trusted, leave the card off or build with `VIDEOLIB_VULKAN=disabled`.
Faults of the card's video unit can reach other programs; one card did so while encoding (GRAPHICS_CARD.md).

## The network (M34)

Connections are opened only by `Videolib.Network.*`, to the address the caller gives and to those that a playlist, manifest
or redirect opened from it names. Each one is checked against `Videolib.Network.Rules.Rule_Set` first, redirects
included. By default other hosts and plain HTTP are allowed; from HTTPS nothing may lead back to plain HTTP. **The rules
compare names, not the machines they resolve to:** a program on a server that opens addresses of strangers must list the
hosts it trusts, or a manifest could make it ask machines of its own network. Addresses with a name or password in them
are refused.

Documents, segments, keys, redirects, retries, waiting times and the least speed have limits in the same record, and what is
loaded ahead has limits of time and bytes in the options of a stream. Playlists and manifests have limits on their
length, depth and entries; XML with a document type is refused, so no entity is expanded. AES-128 (HLS) decrypts what the
publisher's key opens; streams under a protection system are refused with `Protected_Content`. Certificates are checked by
httpclient and ssllib. A password for RTSP goes only to the host and port that the caller named, not where a redirect leads,
and only as a digest unless `Allow_Plain_Password` says otherwise; RTSP
itself is not encrypted. RTP over UDP is accepted only from the server of the connection.

`Close` returns at once. A task that waits for a silent server ends within `Stall_Limit`; looking up a name cannot be
interrupted.

## Writing (M35)

A file is made only where the caller says, under a name of its own beside the target that no other file has, and renamed when
complete. `Copy_File` replaces a file only with `Replace => True`. Paths, names of attachments and tags of an input are never used
as paths. Inputs are read within the same limits as for playing; packets waiting in memory have limits in `Writer_Options`,
attachments in `Copy_Options.Max_Attachment`, and memory outputs in `Open_Memory`.

Encoders work on frames that the program gives and take no bytes from outside. Their storage and the packets that wait are charged
to `Max_Session_Memory`, their work to `Max_Work_Units`.

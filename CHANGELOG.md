# Changelog

## 0.1.0-dev (unreleased)

### Controls for players

- `Players.Apply` pauses, seeks, steps, and changes tracks, speed, volume, output device and sound settings while playing, and waits
  until it is done. `Play_File` takes the first values of most of them.
- New in `Players`: `Metrics`, `Audio_Position`, `Audio_Track`, `Subtitle_Text`, `Check_Output`, and `Current_Frame` with the
  picture's number. New elsewhere: `Playback.Set_Lookahead`, `Tracks.Profile`, a video track for thumbnails.
- **A sound device that is lost or hangs while playing ends in `Failed`**; before, the video went on silently.
- Viewers can choose font, colour and background of text subtitles (`Drawing_Options.Text`).
- The limit `Regular_Only` refuses paths that lead to a symbolic link, a directory or a pipe.
- Large 8-bit pictures are converted to RGBA by several tasks.
- hostkit is a direct dependency now.

### Formats that patents may cover are left out by default

- By owner decision of 2027-01-01 H.264 (3D and scalable included), VP9, VC-1, ProRes, DNxHD and DNxHR, AAC in every form, Opus, DTS-HD
  and DTS Express, Dolby TrueHD, AMR-WB, Windows Media Audio Pro, Lossless and Voice, and coding pictures on the graphics card are part of
  the library only with the new build variable `MEDIA_PATENTED_FORMATS=enabled`; the default is `disabled` (docs/CODEC_REVIEW.md).
- **This changes what the default build plays:** most MP4 and WebM files of today are refused with `Unsupported_Codec`. A file whose sound
  alone needs such a format plays without it, and DTS-HD plays with its core.
- `Videolib.Converting` then makes VP8, for QuickTime and AVI Motion JPEG, with sound that the build can encode; MPEG transport streams
  need a build with the formats.
- New: `Capabilities.Patented_Formats` and `Capabilities.Is_Patented_Format`. The lists of file extensions and media types in
  `Videolib.Formats` leave out `.h264`, `.vc1` and their like when the build cannot play them.
- The variable replaces `VIDEOLIB_AVC`, which no longer has an effect.
- Corrected on the way: sound after lost data starts afresh, MPEG-4 headers that change during a stream take effect, and MXF files that
  name FFV1 by its own label are read with the wrapping they state.

### Corrections after a review

- **An RTSP password goes only to the host and port that the caller named**, not to a server that the first one redirects to.
- RTSP: blank lines before a packet are accepted, and a seek ends when the server refuses to play.
- A program that reads slowly is no longer taken for a slow server, and cancelled transfers of a stream end properly.
- Damaged or hostile files can no longer make these cost much time or memory: compressed Matroska frames, MXF tables, VobSub
  tracks, TTML styles and times, FLAC headers in Ogg, dates in playlists, long recordings with `Videolib.Writers`.
- MP4: plain sound keeps its length and its gaps, also in fragments; an empty `dvc1` and short sound entries end in a status.
- Playlists: a protection system named after a key counts for the segments that follow only.
- Ogg: a page that has come only in part from a live source is waited for.
- Sound goes on after headers that the decoder refuses.
- Conversions with `Restore_Film` or field-rate deinterlacing keep the times when only a part of the video is film.
- Files that are joined with another time base keep the right amount of discarded sound.

### 3D and scalable H.264

- New `Videolib.Layers.Layer_Choice`, the parameter `Layers` of `Decoders.Configure`: all views of Multiview High and Stereo High
  video, and the sizes, qualities and frame rates of scalable video. `Frames.Frame_Info` has `View`, `View_Id` and `View_Count`.
- **Scalable H.264 now gives its highest layer** where it gave the base layer before; `Max_Dependency => 0, Max_Quality => 0`
  gives the base layer.
- Copies to MP4, QuickTime and Matroska keep the other views and layers and describe them (`mvcC`, `svcC`).
- Bare H.264 streams that begin with supplemental information are recognised, and pictures that exist only in a higher layer
  are cut out of streams as pictures of their own.
- Copying H.264 is corrected: field-coded pictures from bare streams, streams that change a parameter set and later return to it,
  pictures whose order restarts, and picture order count type 1, which was refused.

### Encoding

- New `Videolib.Encoders`: H.264 (Baseline, Main and High), VP8, VP9, raw video, FFV1, Motion JPEG and GIF from frames of every pixel format; the example `encode_video`.
- New `Videolib.Converting`: whole files with other codecs and containers, filtered, cut or mixed down; sound in AAC, Opus, Vorbis, FLAC,
  ALAC or PCM by audiolib; the example `convert_video`.
- `Videolib.Writers` writes GIF files.
- `Capabilities.Feature` has `Writing` and `Encoding`.

### Writing files

- New `Videolib.Copying`, `Videolib.Writers` and `Videolib.Outputs`: Matroska, WebM, MP4 (tables last, first or in fragments),
  QuickTime, AVI, MPEG transport stream, IVF and Y4M files without encoding; copies between containers, cuts, joins, added and
  removed tracks, subtitles, chapters, tags and attachments; the example `copy_video`.
- Titles, tags and Nero chapters of MP4 and QuickTime files are read, and sound follows the beginning and end of the edit list to
  the sample.
- Matroska and WebM files whose pictures are turned or mirrored (`Projection`) are shown upright.
- AVI files with VP8, VP9 and ProRes are supported, and sound in AVI is timed by its block size.

### Video over the network

- `Videolib.Network` plays files over HTTP and HTTPS, HTTP Live Streaming, MPEG-DASH and RTSP cameras, recorded and live, with a
  quality that follows the connection. Every address is checked against the program's rules.
- `Videolib.Feeds.Packet_Feed` lets a program supply packets of its own; `Readers.Open_Feed`, `Playback.Open_Feed` and
  `Players.Play_Feed` play them, and `Playback.Open_Source` a source.
- New `Videolib.Elementary_Streams` and `Videolib.Sound_Frames`, `Metadata.Media_Info.Origin`, `Packets.Set_Info` and
  `Set_New_Headers`; the example `play_stream`.
- videolib now depends on httpclient, ssllib and truststores. A shared videolib needs two switches more
  (docs/DEPENDENCIES.md).

### ProRes, DNxHD, DNxHR and MXF

- ProRes (all profiles, interlaced, transparency) and DNxHD and DNxHR (all compression IDs) play from QuickTime, MP4,
  Matroska and MXF, in 10, 12 or 16 bits where they were coded so.
- MXF files (`.mxf`) play, with ProRes, DNxHD, DNxHR, MPEG-2, MPEG-4 Part 2, H.264, VC-1, FFV1 and uncompressed pictures
  and uncompressed sound.
- FFV1 files end with Ok instead of End_Of_Stream when their decoder is drained, like every other codec.
- Codecs that Matroska files name in the QuickTime way (`V_QUICKTIME`) play.
- Bare VC-1 streams give the pictures before a key picture their times after a seek.
- `Video_Description` has `Shown_Left`, `Shown_Top`, `Shown_Width` and `Shown_Height`; `Container_Kind`, `Codec_Id` and the
  diagnostics have new values, which a `case` without `others` has to name.

### Windows Media

- Windows Media files (`.wmv`, `.asf`) play: Windows Media Video 7, 8 and 9 and VC-1 with all three profiles, interlaced
  included, Microsoft MPEG-4, MPEG-4 Part 2, Motion JPEG and H.264; with Windows Media Audio 1, 2, Pro, Lossless and
  Voice, MP3, MP2, AAC, AC-3, PCM and ADPCM. Protected files are refused with `Protected_Content`.
- VC-1 plays from AVI, Matroska, MP4, transport and program streams, RCV files and bare streams (`.vc1`); Windows Media
  Video 7 and 8 and Windows Media Audio from AVI and Matroska too.
- `Videolib.Audio.Drain` gives the sound a decoder still holds at the end of a track; sessions play it.
- New `Container_Kind`, `Codec_Id` and diagnostic values; code with a `case` over them without `others` has to name them.

### Ogg, Theora and Flash video

- Ogg files with Theora or VP8 pictures and Vorbis, Opus, FLAC or Speex sound play, joined files included.
- Flash video files (`.flv`) play: Sorenson H.263, H.264, VP6 with and without alpha, Screen Video 1 and 2, and by the
  names of Enhanced RTMP VP8, VP9 and H.264, several tracks included; with every sound format of FLV.
- VP3.1 plays from AVI, Matroska and QuickTime; VP6 and Screen Video from AVI and Matroska too.
- QuickTime files whose movie header is compressed (`cmov`) open; they were refused.
- MP3 and MP2 sound in old QuickTime files, whose tables count frames in another way, plays at the right times.
- A seek or a thumbnail before the first picture gives the first picture; it failed in files whose pictures begin later
  than time 0.
- A seek to the time of a picture as videolib reported it, which is rounded to nanoseconds, lands on that picture and not
  on the one beside it.
- New `Container_Kind`, `Codec_Kind` and diagnostic values; code with a `case` over them without `others` has to name them.

### FFV1 completed

- FFV1 of versions 0 and 1, of 9 to 16 bits a sample, with an alpha plane and with any chroma subsampling decodes, and
  FFV1 plays from AVI, MP4 and QuickTime files as from Matroska. Version 4 is refused until it is published as a standard.
- New planar formats: `Gray_Alpha_8`, `Gray_Alpha_16`, `YUV411_8`, `YUV410_8`, `YUVA420_8` to `YUVA444_16`, `GBR_16`,
  `GBRA_8` and `GBRA_16`, which are rendered, with their alpha, and filtered. Code with a `case` over `Pixel_Format`
  without `others` has to name them; `Is_Alpha` and `Is_Chroma` tell what a plane holds.
- In FFV1 pictures of some odd sizes cut into slices, the last chroma column or row is in no slice; it now repeats its
  neighbour, where it was zero or left from an earlier picture.

### Graphics card

- H.264 can be decoded and pictures rendered on the graphics card through the system's Vulkan library: `Card` in
  `Decoders.Configure`, `Session_Options` and `Players`, and `Videolib.Card_Rendering`. Off by default; `Prefer` falls
  back to the processor, `Require` refuses with the reason. `Videolib.Cards.Report` describes the card.
- Rendered images can be handed to another Vulkan device of the program without copying them through memory.
- H.264 can be encoded on the graphics card: `Card` in `Encoders.Configure` and `Encoding_Card` in
  `Converting.Convert_Options`, off by default. After a lost device the processor finishes the stream. On some systems encoding
  on the card disturbs other programs; docs/GRAPHICS_CARD.md says what was seen.
- `Capabilities.Card_Encoding` is a new `Feature` value.
- VP9 on the graphics card is written for drivers that offer it, but unverified.
- The build option `VIDEOLIB_VULKAN=disabled` leaves all of it out.
- VP9: error-resilient pictures that are not key frames use the sign biases of their header; they were taken as zero.

### More audio formats

- Extended HE-AAC (xHE-AAC, ISO/IEC 23003-3) plays in MP4, QuickTime and Matroska: speech and music coding, band
  replication and stereo. Most of its packets need the ones before them, so a seek goes back to one that needs none.
  Loudness and dynamic range data are not applied; streams with time warping are refused, and so is the format in
  transport streams.
- Surround sound can be had in the order of a WAVE channel mask or mixed down to stereo or mono with the gains of ITU-R
  BS.775: `Audio_Decoder.Set_Output` and `Session_Options.Audio_Output`. Players play surround sound as stereo; before,
  its channels went to the output in the codec's order, so that of AAC the centre came from the left.
- `Audio_Description.Positions` says which loudspeaker each channel is for, from the channel layouts of MP4 (`chnl`) and
  QuickTime (`chan`) files; PCM and WavPack sound with a channel mask is described by it.
- HE-AAC and HE-AAC v2 play in full, with the upper frequencies and in stereo, in MP4, QuickTime, Matroska, AVI and MPEG
  streams; before, they were refused or played without them.
- `Audio_Decoder.Configure` takes the first packet as well: a track whose configuration does not announce HE-AAC is
  recognised by it. Sessions and players do this by themselves.
- DTS plays in full where only its core did: DTS-ES (6.1 and 7.1), DTS 96/24, DTS-HD High Resolution, DTS-HD Master Audio
  bit for bit, and DTS Express, which was refused, in Matroska, MP4, QuickTime, AVI, transport and program streams. A
  track's rate and channels are those of the whole stream.
- Dolby TrueHD plays bit for bit from Matroska, MP4, Blu-ray transport streams and HD DVD program streams, and MLP from
  Matroska. Of a TrueHD track of a Blu-ray disc the AC-3 frames for older players were heard before.
- An AVI sound packet followed by chunks without data lasts until the next one with data, so a seek no longer passes over
  it.
- AMR and AMR-WB sound in 3GP, MP4, QuickTime, AVI and Matroska (`Codec_Id` values `AMR_NB`, `AMR_WB`).
- TTA, WavPack and Speex sound in Matroska, and Speex in AVI (`Codec_Id` values `TTA`, `WavPack`, `Speex`).
- After a seek or a step, `Playback.Next_Audio_Samples` starts with the samples at the frame presented, not with the
  start of the packet that holds them, which can lie seconds earlier. `Audio_Decoder.Start_At` does the same for
  programs that decode sound themselves.

### Styled and picture subtitles

- New package `Videolib.Subtitles.Scripts`: ASS and SSA (styles, places, clips, karaoke, animation, drawings), WebVTT
  with its settings, SRT with its tags, TTML, 3GPP timed text (`tx3g`), and CEA-608 and CEA-708 captions from `.scc`
  files, QuickTime tracks and MPEG-2 and H.264 video. `To_Cues` gives the plain words.
- New package `Videolib.Subtitles.Pictures`: Blu-ray (`.sup` files too), DVD, VobSub (`.idx` and `.sub`) and DVB
  subtitles as palette pictures with their places and times.
- New package `Videolib.Subtitles.Drawing`: a `Painter` lays either kind over an RGBA picture of any size, with the
  fonts a Matroska file brings along, fonts and folders you name, or those of the system.
- `Players.Show_Subtitles`, `Hide_Subtitles` and `Draw_Subtitles`; `Thumbnail_Request.Subtitles`. Both are off unless
  asked for.
- Changed: tracks of these kinds have `Support = Ok` and codecs of their own (`Styled_Subtitle`, `Timed_Text`,
  `TTML_Subtitle`, `Closed_Captions`, `PGS_Subtitle`, `DVD_Subtitle`, `DVB_Subtitle`). `Subtitles.Load_*` gives the
  words of every text track, also of files without video.
- Matroska tracks compressed with zlib are read. `Readers.Read_Attachment` reads an attached file, and
  `Reader_Options.Require_Video => False` opens files that have only subtitles or sound.
- New limits `Max_Picture_Subtitle_Bytes` and `Max_Font_Bytes`. textrender and zlib are direct dependencies now.

### Deinterlacing and picture filters

- New package `Videolib.Filters`: a chain of up to 16 filters over frames: deinterlacing (one field, blending, or
  adapting to motion, at the frame or field rate), film restored from 2:3 pulldown, crop, scale, rotate, mirror,
  brightness, contrast, saturation, gamma, sharpen, blur, denoise, overlay, fade and frame-rate change.
- Changed: `Players` and thumbnails deinterlace interlaced video by default; pass `Filters.No_Filters` for the pictures
  as they are stored. `Playback.Session_Options.Filters` does the same for sessions, where the default is none.
- `Frame_Info.Top_First` and `Video_Description.Top_First` tell which field is the earlier one.

### VP9 with 10 and 12 bits, and HDR

- VP9 profiles 1 to 3 are decoded: 10 and 12 bits, 4:2:2, 4:4:0, 4:4:4 and RGB. New pixel formats `YUV440_8`,
  `YUV440_16` and `RGBA_64`.
- HDR pictures (PQ and HLG) of every codec are tone mapped to standard range when rendered, in thumbnails too; before,
  they were refused. `Render_Options.HDR` replaces `Allow_HDR`: `Tone_Map_HDR` (the default), `Refuse_HDR`, `Keep_HDR`.
- `Rendering.Render_Deep` renders to 16 bits a channel without a tone curve.
- The mastering display and content light levels of MP4, Matroska, WebM and H.264 are in `Video_Description.Light` and
  `Frame_Info.Light`.
- Large pictures of more than 8 bits are rendered by up to four tasks (`Render_Options.Workers`).

### Playing a video with its sound

- `Videolib.Players.Player` plays a video on its own task with its first audio track heard through the system's
  sound output (`Audiolib.Playback`), the pictures timed by the frames heard: pause, resume, seek, the end and the
  picture to show. Without a sound output, or with `Sound => False`, it plays silently on elapsed time. hostkit
  comes in through audiolib; tested with PipeWire on Linux, compile-checked only on Windows and macOS.
- The first picture no longer waits for the sound output to open, which can take a while on macOS, and the pictures wait
  for the first sound to be heard, so that they do not run ahead of it.

### Transport streams, DVD and Blu-ray stream files

- MPEG transport streams (`.ts`, `.m2ts`, `.mts`) and program streams (`.mpg`, `.vob`) open, play and seek, with H.264,
  MPEG-1, MPEG-2 or MPEG-4 Part 2 pictures and MPEG audio, AAC, AC-3, Enhanced AC-3, DTS or PCM sound; so do files of
  H.264, MPEG-1 and MPEG-2 pictures without a container. New container kinds `MPEG_TS`, `MPEG_PS` and
  `Elementary_Video`, and diagnostics `Mpeg_*`.
- After lost or damaged data in such streams the decoder goes on at the next access point;
  `Videolib.Decoders.Damaged_Pictures` counts the pictures dropped.

### MPEG-1 and MPEG-2 video

- MPEG-1 video and MPEG-2 video of the Main and 4:2:2 profiles are decoded, progressive and interlaced, with pictures of
  frames and of fields, from AVI, Matroska, MP4 and QuickTime. Frames repeated for television keep their longer time.
- The names that cameras and editing programs give MPEG-2 in QuickTime files (HDV, XDCAM, IMX) are recognised.

### Older video: Xvid, DivX, H.263

- MPEG-4 Part 2 is decoded (Simple and Advanced Simple profiles, as Xvid and DivX 4 to 6 write it), with B pictures packed
  into other packets, global and quarter-sample motion, interlacing, data partitions and reversible codes.
- H.263 with the annexes that files use, Sorenson H.263 and Microsoft's MPEG-4 versions 1 to 3 (DivX 3) are decoded.
- They play from AVI, Matroska, MP4 (3GP too, whose extensions `Supported_Extensions` now lists) and QuickTime.
- New `Codec_Id` values: `H263`, `Sorenson_H263`, `MS_MPEG4_V1`, `MS_MPEG4_V2` and `MS_MPEG4_V3`.
- `Seeking.Seek_Frame` goes to an earlier random-access point when a file marks one where decoding cannot start, or when
  the first picture there is later than the target.

### AVC / H.264: every sample format, interlaced and lossless video

- Interlaced AVC is decoded: field pictures, macroblock-adaptive frames and any mixture with frame pictures.
- AVC of 9 and 10 bits is decoded, and gray and 4:2:2 AVC of 8 to 10 bits (High 10 and High 4:2:2 profiles).
- AVC of the Baseline and Extended profiles with slice groups, slices in any order, redundant slices or SP slices is
  decoded.
- AVC in 4:4:4 (YCbCr and RGB, also with planes coded apart), of up to 14 bits, with different depths for luma and
  chroma, and lossless AVC are decoded (High 4:4:4 Predictive and CAVLC 4:4:4 Intra profiles).
- AVC with data partitions, SI slices or switching SP slices is decoded (Extended profile).
- Changed: `Rendering.Render_Options.Interlace` is `Interleaved_Fields` by default, so that interlaced video plays and
  gets thumbnails. It was `Refuse_Interlaced`, which is still there for callers that deinterlace themselves.

### AC-3, ALAC, MP3 and MP2 audio, and Opus in MP4

- AC-3 and Enhanced AC-3 audio in MP4, QuickTime and Matroska, and Opus in MP4, are decoded through audiolib. No patent
  licence is included (docs/CODEC_REVIEW.md).
- MP3, MP2, AC-3 and AAC audio in AVI is decoded, also when the chunks cut frames anywhere. An AVI seek also gives the
  audio chunks that play at the landing and those their decoders need before them.
- MP3 and MP2 audio in Matroska, MP4 and QuickTime is decoded through audiolib. A seek starts
  these tracks as many packets earlier as their decoder needs.
- AAC Main and LTP audio is decoded, and AAC with coupling channels. After a seek their decoder gets the 360 or 128 blocks
  it needs to be exact, in every container; Matroska reads them from an earlier cluster.
- AAC audio above 48 kHz, with 960-sample frames, and in the SSR profile is decoded.
- MP4 and QuickTime: after a seek, sound above 65.5 kHz starts exactly, although the sample entry cannot state the rate.
- `Packets.Packet_Info.Lead_In` marks packets of other tracks that end before the time a seek reached: they are there for
  their decoder only.
- DTS audio is decoded in Matroska, MP4, QuickTime and AVI: the core, up to 5.1 channels at 48 kHz, which DTS-ES, DTS 96/24 and
  most DTS-HD tracks play as. DTS-HD tracks without a core are refused. `Videolib.DTS` is a new enumeration value.
- ADPCM audio is decoded: Microsoft and IMA in AVI, Matroska and QuickTime, and QuickTime's `ima4`, also in files whose
  tables count single frames. `Videolib.ADPCM` is a new enumeration value.
- Fixed: MP3 in a QuickTime entry that names its WAVE format (`ms` and 0x0055) was refused.
- A-law and mu-law audio in AVI, QuickTime and Matroska is decoded.
- Matroska tracks described by a WAVE format (`A_MS/ACM`) are decoded with every format AVI sound has; they were refused.
- MPEG audio Layer I in Matroska (`A_MPEG/L1`) is decoded. `Videolib.MP1` is a new enumeration value.
- Enhanced AC-3 with enhanced coupling is decoded; it was refused.
- ALAC (Apple Lossless) audio in MP4, QuickTime and Matroska is decoded through audiolib, exactly.
- A seek in MP4 and QuickTime starts AC-3 one packet earlier, as it does AAC.

### Reading

- Fixed: an MP4 or IVF file was read as if it ended early when a box or frame header lay across the end of the
  64 KiB read buffer, or when a source gave its bytes in small pieces. Fragmented MP4 files were the most exposed.

### AAC audio

- AAC-LC audio in MP4, QuickTime and Matroska is decoded through audiolib, mono to 7.1. HE-AAC is not. No patent
  licence is included (docs/CODEC_REVIEW.md).
- The first sample of an audio track is no longer lost when its start time rounds to a nanosecond before 0.
- A seek in MP4 and QuickTime starts AAC one block earlier, and the decoder uses that block only to lead in, so the
  sound after a seek equals a linear decode.

### AVC (H.264) decoding

- Progressive 8-bit 4:2:0 AVC of the Constrained Baseline, Main and High profiles in MP4, QuickTime, Matroska and AVI
  is decoded. No patent licence comes with the decoder; `VIDEOLIB_AVC=disabled` leaves it out (now `MEDIA_PATENTED_FORMATS`)
  (docs/CODEC_REVIEW.md).
- `Capabilities.Support_Level` has the new value `Optional`: implemented and tested, but left out of this build.

### Supported file types

- `Formats.Supported_Extensions`, `Supported_Media_Types` and `Is_Supported_Extension` tell applications which file
  types videolib reads, from the capability table.

### Media that cannot be played do not open

- `Readers.Open`, `Open_File` and `Open_Memory` refuse media without a playable video track, with the reason of the
  first enabled video track (`Unsupported_Codec`, `Protected_Content`, ...) and a diagnostic; `Unsupported_Codec` when
  there is no video at all. `Formats.Probe_*` and `Subtitles.Load_File`/`Load_Memory` open through a reader and
  refuse them too. Such files used to open for inspection. Playback and thumbnails already refused them.

- `Playback.Open_File` and `Open_Memory` decode the first frame and refuse video in a variant of its codec that is not
  supported and that only the video data shows (`Unsupported_Profile`, `Unsupported_Feature`). It used to open and fail
  at the first `Poll`. The frame is kept and presented first; damaged data is still reported when playing.
- `Playback.Select_Video` before the first frame is presented starts the new track at its beginning. An asynchronous
  session could skip the frames its worker had read past.

### Faster decoding and rendering

- Rendering, VP8 and VP9 inter prediction and loop filters, and the VP9 inverse DCT work on short runs of samples
  of fixed length, whose bounds are checked once per run and which the compiler turns into vector instructions
  (`Videolib.Internal.Row_Kernels`, `Sample_Filters`, `Edge_Filters`). Every check stays enabled and the samples
  are unchanged.
- With `Workers` above 1, MJPEG pictures are decoded side by side: up to `Workers` at a time, delivered in order
  with at most `Workers` - 1 delayed. `Decoders.Catch_Up` completes the pictures under way without ending the input.
- With `Workers` above 1, the VP8 and VP9 loop filters run while the frame is still being decoded, and VP8
  reconstructs macroblock rows in parallel. A VP8 frame's work is charged before it is decoded.
- `Limits.Max_Workers` is 4 by default; it was 2. Decoders and playback sessions use four tasks by
  default (`Workers` of `Decoders.Configure` and `Session_Options.Decode_Workers`, which were 1).
- An asynchronous session leaves `Buffering` when the end of the stream arrives while the last frame is shown. A
  caller that stopped its clock while `Buffering`, such as the `play_video` self-test, waited for ever.
- Seeking and playback deliver the frames a decoder had queued before a failure found by `Submit` or `Drain`.
- VP9 blocks without coefficients are no longer transformed, and those with only a first one take a short path.
- The FFV1 range decoder selects its next state without branches, and samples need no division.
- `Colour.Has_Rows` and `Colour.To_RGBA` convert rows; they replace the type `Colour.Lookup`, `Prepare_Lookup`
  and the `To_RGB` that used it.

### Robustness and coverage

- A track fragment of a track ignored beyond `Max_Tracks` ends an MP4 with `Over_Limit` and a `Track_Limit`
  diagnostic; it was reported as `Malformed`.
- `Colour.Prepare` refuses a bit depth below 8 with `Invalid_Argument`, as it does one above 16; it raised
  `Constraint_Error`.
- New sweeps over every container (M1-02, M1-03, M1-04): read failures and cancellation throughout the calls,
  every bound at 42 sizes, truncation throughout the file and damage to the header and index fields; damaged packets for the
  MJPEG, raw and GIF decoders (M4-03, M5-03). New tests of signatures, extensions, AVI codec tags, colour codes
  and conversions, and source states.
- `check_coverage` runs the suite in parallel parts (`videolib_tests --part K/N`) and requires 90 %.
- Unused internal bit and byte reader operations are removed.

### Library kinds

- The `static-pic` and `relocatable` kinds of `VIDEOLIB_LIBRARY_KIND` build, now that jpeglib and giflib select
  their kind; `check_all` builds both in a relocated tree and runs the smoke consumer (docs/DEPENDENCIES.md).

### Audio decoding through audiolib (M22)

- videolib depends on [audiolib](https://github.com/bracke/audiolib) (owner decision 2026-12-26) and decodes
  audio tracks: new `Videolib.Audio` (`Audio_Decoder`: `Configure` from a `Track_Info`, `Decode` per packet,
  `Reset`; `Decodable`, `Identifier`) and `Playback.Next_Audio_Samples`, `Audio_Format_Known`,
  `Audio_Format`, `Audio_Diagnostics`. PCM, FLAC, Vorbis and Opus from Matroska, WebM, AVI, MP4 and
  QuickTime; the capability `Audio_Decoding` and the audio bindings are verified. Sound output stays the
  application's.
- Samples are placed on the media timeline: CodecDelay removed, nothing before time 0, Matroska
  `DiscardPadding` (new `Packet_Info.Discard_Padding`, signed) trims a block's end or start.
- AVI audio tracks now carry the whole WAVEFORMATEX as `Codec_Private` (before: only the bytes after
  `cbSize`). MP4 and QuickTime keep `pcmC`, `enda` and the version 2 `lpcm` flags as `Codec_Private`; `fpcm`
  is PCM audio (it was `Other_Audio`).
- MP4 and QuickTime seeking starts the other selected tracks at the sample that covers the landing time,
  where it started at the first one after it: the audio that plays at the landing is no longer skipped.
- `make_audio_samples` writes 22 audio interoperability samples and the libopus/libvorbis decoder outputs
  offline with FFmpeg (pinned SHA-256, `--check` in `check_all`); `fuzz_video` decodes the audio tracks of
  every mutated input and uses the samples as seeds. Tests M22-01..M22-04.
- `play_video --audio-wav OUT.wav` decodes the first audio track while playing and writes it on the media
  timeline as 32-bit float WAV.

### Performance, concurrency and memory (M18)

- `Decoders.Configure` takes `Workers`: VP9 decodes tile columns and filters superblock phases in parallel,
  VP8 filters macroblock rows as a wavefront, FFV1 decodes chroma-aligned slices in parallel, on
  `Workers - 1` helper tasks started at Configure and joined at Close. Results, statuses and diagnostics are
  those of the serial path, which stays the reference; work is charged before the parts start.
  `Decoders.Helper_Tasks` and `Peak_Parallel_Parts` report them. The new capability `Parallel_Decoding` is
  verified.
- `Session_Options.Decode_Workers` and `Playback.Tasks`: a session's worker and its decoder's helpers count
  against `Max_Workers` together (`Over_Limit` at Open).
- Faster serial paths: VP9 unscaled inter prediction, tabulated transform angles and bit reversals, skipped
  all-zero transform rows, block-wise coefficient clearing, the wide loop filter and output copies; VP8 inter
  prediction fast paths; FFV1 line decoding and an inlined range coder; `Render_To` writes 8-bit planar frames directly with exact
  separable chroma interpolation and conversion of whole rows (equal to `Render`). Release builds
  inline across units (`-gnatn`); every check stays on.
- `make_benchmark_samples` (28 reproducible datasets, FFmpeg offline, pinned SHA-256) and a new
  `benchmark_video` (demux, decode, render, end-to-end, first frame, seek, real-time drops, queue and memory
  peaks; medians; targets; `--write`, `--json`, `--check-record`); docs/BENCHMARKS.md.
- Tests M18-01..M18-04 and `check_all` lanes: repeated parallel runs, fuzzing with three workers, checks
  kept in every build mode.

### Fragmented MP4 and compatibility closure (M17)

- Movie fragments: `mvex`/`trex`/`mehd`, then `moof`, `mfhd`, `traf`, `tfhd`, `tfdt` and `trun` (versions 0
  and 1, every defined flag) with per-sample, `tfhd` and `trex` defaults, first-sample-flags, signed
  composition offsets, explicit, movie-fragment and implicit base data offsets and continuing runs. Fragment
  samples follow the sample tables in file order with exact times and positions and must lie in a media data
  box. Seekable sources scan every fragment at open (bounded, counts known) and seek to any sync sample,
  parsing only the fragments around the target; `sidx` is verified (`Mp4_Bad_Segment_Index`) and never relied
  on. Forward-only sources deliver fragment by fragment.
- Damaged fragments end delivery with `Malformed` (`Mp4_Bad_Fragment`); undefined flags are
  `Unsupported_Feature` (`Mp4_Fragmented`), encrypted fragment samples `Protected_Content`, a second sample
  description `Unsupported_Feature`. `Fragmented_MP4` is now verified.
- The seven fragmented MPEG conformance files are compared with their reference dumps and `tfra` boxes.
  Owner decision on M17-03: with AVC decoding dropped, AVC packets of fragmented files are checked in decode
  order with their presentation times, not decoded.
- M17-04: 16 interoperability samples written offline by FFmpeg from fixture frames (`make_interop_samples`,
  committed with their digests, a `check_all` lane) give every remaining required binding an independent
  sample, decoded exactly, within 38 dB PSNR (MJPEG) or to FFmpeg's VP8 decoder MD5; a test reconciles the
  required matrix, `Videolib.Capabilities` and the samples.
- `fuzz_video` also mutates the interoperability samples and a fragmented file, and reads every input from a
  forward-only source.

### FFV1 version 3 (M11)

- An FFV1 decoder written from RFC 9043: version 3 (micro_version 4 and later), 8-bit YCbCr 4:2:0, 4:2:2,
  4:4:4, gray and RGB (JPEG 2000 RCT, as `GBR_8`), Golomb-Rice with run mode and both range coder transition
  tables, quantization table sets and coded initial states, slices with CRCs and `error_status`, key and
  dependent frames; bound to Matroska as `V_FFV1` and as `V_MS/VFW/FOURCC` 'FFV1' (the configuration record
  after the BITMAPINFOHEADER). Other versions, depths, transparency planes and subsamplings are
  `Unsupported_Profile`; every invalid record or frame is explicit.
- Owner decision: no FFV1 corpus with clear terms exists, so a test-only offline oracle provides the fixtures.
  `make_ffv1_oracle` encodes generator frames with FFmpeg's FFV1 encoder (never run by `check_all` or the
  tests); its 15 files are committed with their digests, and the expected samples are the generator's.
  `check_fixtures` and a `check_all` lane verify them; `fuzz_video` mutates them. A fixture range encoder
  derived from RFC 9043 builds configuration records with chosen invalid values.
- Four points RFC 9043 leaves open were settled against the oracle and recorded in docs/SPECIFICATION.md:
  quantization table states start fresh per table, the stream's transition table applies from the keyframe
  bit on, initial-state deltas use per-k states, and a slice starting between chroma samples codes the shared
  chroma column.

### ISO BMFF, MP4 and QuickTime (M7)

- An MP4 and QuickTime demultiplexer for non-fragmented files: 32-bit, 64-bit and to-the-end box sizes,
  movie box before or after the media, sample tables read lazily through bounded windows (`stsz`, `stz2`,
  `stco`, `co64`, signed composition offsets), edit lists with leading empty edits and one media edit,
  orientation matrices, aspect ratio, colour, QuickTime and MP4 video, sound and text sample entries, `avcC`
  configuration and NAL length framing. Packets of every selected track come in file order with exact times.
  Fragmented files, compressed movie headers, external data, protected entries and other edit lists are
  refused with their diagnostics.
- Decoded: MJPEG, VP8 and VP9 in MP4; raw RGB and MJPEG in QuickTime.
- The specification comes from the QuickTime File Format and the box syntax and conformance files of the MPEG
  File Format Conformance framework, which `fetch_vectors` now downloads with its GPAC box dumps; every
  delivered sample of its 39 files matches the dumps. Three MP4/MOV files join the fixture catalogue and the
  fuzz run. Opening beyond the work budget now also reports the `Work_Limit` diagnostic.

### VP9 profile 0 (M15)

- A VP9 decoder written from the VP9 Bitstream and Decoding Process Specification v0.7: profile 0 key, inter
  and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound
  and scaled prediction, every block and transform size including lossless, segmentation, loop filter, tiles
  and probability adaptation, bound to IVF, WebM and Matroska. Profiles 1 to 3 are `Unsupported_Profile`.
- `fetch_vectors` downloads the libvpx VP9 test vectors listed at a pinned libvpx commit and verifies every
  file; all 304 vp90-2 streams decode to their frame digests and the 20 invalid streams end with a status.
  `fuzz_video --vp9` mutates eight of them, and `check_all` runs it. Fixed: a finite Matroska Duration whose
  scaled value overflows raised a validity check instead of being ignored (found by that fuzz run).

### VP8 and IVF (M12)

- IVF demultiplexer (DKIF version 0, 64-bit timestamps in scale / rate units, lazy key-frame index for
  seeking) and a VP8 decoder written from RFC 6386 (versions 0 to 3, every frame type and tool, hidden frames,
  dimension changes, references with copies and sign bias), bound to IVF, WebM and Matroska.
- `fetch_vectors` fetches the VP8 test vectors at a pinned commit and verifies every file; the conformance
  test decodes all 61 to their frame digests. `Videolib_Fixtures.VP8` writes synthetic VP8 streams with
  independently computed pictures; two VP8 fixtures join the catalogue and the fuzz run.
- IVF detection accepts any version and a header length of at least 32, so the demultiplexer reports other
  versions. Fixed: a non-finite EBML float raised a validity check instead of being ignored (found by the fuzz
  run).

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

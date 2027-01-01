# videolib

Native Ada 2022 library for reading, inspecting, demultiplexing and decoding video, and for copying, cutting and joining it. It is the video
counterpart of [imagelib](https://github.com/bracke/imagelib): bounded, with explicit statuses
and diagnostics. It holds no C, uses no platform decoder but Vulkan when asked, and starts no other program; what its
dependencies bring is in [DEPENDENCIES.md](docs/DEPENDENCIES.md).

**Status: 0.1.0-dev (milestones M0–M18, M22–M40 of
[docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md)).**
What is verified today is exactly what [docs/FORMAT_SUPPORT.md](docs/FORMAT_SUPPORT.md) lists, and that list
is checked against `Videolib.Capabilities` by the quality gate: YUV4MPEG2 with raw video; AVI with raw video,
Motion JPEG, FFV1, AVC (H.264), MPEG-1, MPEG-2, MPEG-4 Part 2 (Xvid, DivX), H.263 and Microsoft MPEG-4 (DivX 3); GIF animations; Matroska with raw video, Motion JPEG, VP8, VP9, FFV1 and AVI's other codecs; WebM and IVF
with VP8 and VP9; MP4 with Motion JPEG, FFV1, VP8, VP9, AVC, MPEG-1, MPEG-2, MPEG-4 Part 2 and H.263 (also 3GP); QuickTime with raw RGB and AVI's other codecs; MPEG transport and
program streams (`.ts`, `.m2ts`, `.mpg`, `.vob`) and bare picture files with AVC, MPEG-1, MPEG-2 and MPEG-4 Part 2; Ogg with Theora and VP8; Flash video with Sorenson H.263, H.264, VP6, Screen Video, VP8 and VP9; Windows Media files (`.wmv`, `.asf`) with Windows Media Video 7, 8 and 9 (VC-1), Microsoft MPEG-4 and other codecs, and VC-1 in AVI, Matroska, MP4, MPEG streams, RCV and bare files; MXF with ProRes, DNxHD, DNxHR, MPEG-2, AVC, VC-1, FFV1 and uncompressed pictures, and ProRes, DNxHD and DNxHR in QuickTime, MP4 and Matroska. Audio tracks
(PCM, A-law, mu-law, ADPCM, FLAC, ALAC, TTA, WavPack, Vorbis, Opus, Speex, AMR, AAC (LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC), Windows Media Audio (1, 2, Pro, Lossless, Voice), Nellymoser, AC-3, E-AC-3, DTS and DTS-HD (Master Audio, High Resolution, Express), Dolby TrueHD, MLP, MP3, MP2, MP1) are decoded too, and there are RGBA rendering, frame-exact seeking and stepping,
thumbnails, headless playback, subtitles and fragmented MP4.

**This describes a build with every format.** The default build leaves out those that patents may cover, among them H.264, VP9, AAC and Opus:
see [below](#formats-that-patents-may-cover).
HEVC and AV1 are not decoded yet; [docs/ROADMAP.md](docs/ROADMAP.md) lists what is planned.

## What it does now

- Opens only media with a playable video track. Anything else (HEVC or encrypted video, sound or subtitles only) is
  refused with the reason, for reading, probing, playback and thumbnails alike. `Videolib.Formats` lists the supported
  file extensions and media types.
- Reads television recordings, camcorder files, and the stream files of DVDs and Blu-ray discs: several programs,
  clocks that wrap or jump, seeking without an index, and decoding that goes on after lost data. Scrambled streams
  are refused.
- Reads Ogg files (`.ogv`), files joined together included, and Flash video (`.flv`) in the classic and the enhanced form
  with several tracks; both go on after damaged pages and tags.
- Reads ASF files (`.wmv`, `.asf`) with their indexes or without, and goes on after missing packets. Files protected by
  digital rights management are refused.
- Detects Y4M, IVF, AVI, GIF, Matroska, WebM, MP4, QuickTime, MPEG-TS/PS, Ogg, FLV and ASF by signature, and
  reports the ones it cannot read as recognised but unsupported.
- Reads YUV4MPEG2 (8-bit progressive 4:2:0 in all three sitings, 4:2:2, 4:4:4, mono) as packets with exact
  rational timestamps, from files, memory or caller-supplied adapters (seekable or forward-only), and
  seeks by frame index.
- Reads AVI and OpenDML files (idx1, super and standard indexes, a bounded scan when they are missing or
  damaged, files beyond 4 GiB), with raw DIB, YUY2, I420, YV12 and Y800 video, Motion JPEG through
  [jpeglib](https://github.com/bracke/jpeglib), and audio packets.
- Reads GIF87a/GIF89a animations as composed RGBA frames through [giflib](https://github.com/bracke/giflib):
  palettes, interlace, transparency, disposal 0–3, centisecond timing, repetition metadata and seeking to
  sync points.
- Reads Matroska and WebM (all lacing modes, unknown-size Segments and Clusters, CRC-32, SeekHead, cues
  with a verified scan fallback, tags, chapters, attachment descriptions, header stripping, WebM
  restrictions), decoding VP8 and VP9 and, in Matroska, raw video, Motion JPEG, AVC and FFV1.
- Reads MP4 and QuickTime files, fragmented MP4 included (every `trex`/`tfhd`/`trun` default and base offset
  rule, forward-only fragment by fragment, seeking by a bounded fragment scan with `sidx` verified):
  lazy sample tables of any size, movie box first or last,
  signed composition offsets, simple edit lists, orientation, aspect and colour, and the packets of every
  track, decoding Motion JPEG, VP8, VP9 and AVC in MP4 and raw RGB, Motion JPEG and AVC in QuickTime. Tracks of other
  codecs beside a playable one (HEVC, AV1, ...) are delivered as packets with their configuration, never decoded.
- Decodes VP8 (RFC 6386, versions 0 to 3) from IVF, WebM, Matroska and MP4: every frame type and prediction mode,
  golden and altref references, hidden frames, segmentation, loop filter, token partitions and size changes,
  bit-exact on the WebM project's 61 test vectors.
- Decodes VP9 (profiles 0 to 3: 8, 10 and 12 bits, 4:2:0 to 4:4:4 and RGB) from IVF, WebM, Matroska and MP4: key, inter and intra-only frames, superframes, hidden
  and shown-again frames, compound and scaled references, every block and transform size, lossless,
  segmentation, loop filter, tiles and size changes, bit-exact on libvpx's 315 test vectors.
- Shows HDR video (PQ and HLG) on ordinary screens by tone mapping, also in thumbnails, and renders it with 16 bits a
  channel for programs with an HDR output.
- Decodes both views of 3D H.264 (Multiview High, Stereo High) when asked, and every layer of scalable H.264 (`Videolib.Layers`).
- Decodes progressive and interlaced AVC (H.264), 8 to 14 bits, gray, 4:2:0, 4:2:2, 4:4:4 or RGB, also lossless, of
  the Baseline, Main, Extended and High profiles up to High 4:4:4 from MP4, QuickTime, Matroska
  and AVI, bit-exact on 187 ITU-T conformance streams. Interlaced frames keep both fields; `Videolib.Filters` deinterlaces them, players and thumbnails by default.
- Decodes FFV1 (RFC 9043, versions 0, 1 and 3) from Matroska, AVI, MP4 and QuickTime: YCbCr, gray and RGB of 8 to
  16 bits, with or without alpha, Golomb-Rice and range coding with default or custom state tables, coded initial states, slices with CRCs and dependent
  frames, lossless and exact on an offline oracle's files.
- Plays video (`Videolib.Playback`) on a monotonic or caller clock, synchronously or with a worker task that
  decodes ahead: rates, pause, seek, steps, track switching, explicit looping and events (`examples/play_video`).
- Reads subtitles with their looks and draws them on pictures of any size (`Videolib.Subtitles.Drawing`): ASS and SSA,
  WebVTT, SRT, TTML, MP4 timed text, CEA-608 and CEA-708 captions, and the picture subtitles of Blu-ray, DVD and DVB.
  Players and thumbnails show them when asked.
- Gives the plain words of text subtitles as bounded cue tracks that playback follows
  (`Videolib.Subtitles`), and hands the packets of a selected audio track, with a caller-driven audio clock,
  to an external audio consumer.
- Decodes audio tracks through [audiolib](https://github.com/bracke/audiolib) (`Videolib.Audio`,
  `Playback.Next_Audio_Samples`): PCM, A-law, mu-law, ADPCM, FLAC, ALAC, TTA, WavPack, Vorbis, Opus, Speex, AMR, AAC (LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC), AC-3, E-AC-3, DTS and DTS-HD (Master Audio, High Resolution, Express), Dolby TrueHD, MLP, MP3, MP2 and MP1 from Matroska, WebM, AVI, MP4 and QuickTime,
  on the media timeline (codec delay and discard padding applied);
  `play_video FILE --audio-wav OUT.wav` decodes while playing and writes the audio as WAV.
- Plays a video with its sound (`Videolib.Players`): the first audio track is heard through the system's sound
  output (audiolib's `Playback`, over hostkit) and the pictures follow the sound actually heard, so a pause stops
  both and nothing drifts; the caller only takes the picture to show. Without a sound output the video plays
  silently on elapsed time.
- Seeks frame-exactly (or to the nearest frame, or a sync point), steps forward and backward, and makes
  thumbnails by time or fraction of the duration (`Videolib.Seeking`, `Videolib.Thumbnails`).
- Renders any decoded frame to straight RGBA as an `Imagelib.Image` or into a caller buffer: exact integer
  BT.601/709/2020 conversion, chroma siting, crop, orientation, sample aspect, fitting and scaling, within the
  session's limits (`examples/render_frame`).
- Decodes raw video into reference-counted native frames for every pixel format of
  `Videolib.Pixel_Formats` (planar and packed, 8- and 16-bit, bottom-up and padded rows).
- Decodes VP9 tile columns and loop-filter rows, VP8 macroblock rows, FFV1 slices and MJPEG pictures, and filters AVC
  rows, on a bounded set of helper tasks (`Workers`, `Decode_Workers`; four tasks by default)
  with exactly the serial decode's results; measured per codec and
  resolution in [BENCHMARKS.md](docs/BENCHMARKS.md), where the targets not reached are marked.
- Decodes and encodes H.264 and renders on the graphics card through Vulkan when asked (`Videolib.Cards`, off by default), with the
  processor for everything the card does not do ([GRAPHICS_CARD.md](docs/GRAPHICS_CARD.md)).
- Plays video from the network (`Videolib.Network`): files over HTTP and HTTPS, HLS, MPEG-DASH, and RTSP cameras, within
  rules on hosts and limits that the program sets ([NETWORK.md](docs/NETWORK.md)).
- Writes Matroska, WebM, MP4, QuickTime, AVI, MPEG transport stream, IVF and Y4M files without encoding: copies between
  containers, cuts, joins, added subtitles, chapters and tags (`Videolib.Copying`, `Videolib.Writers`,
  `examples/copy_video`; [WRITING.md](docs/WRITING.md)). A target appears only when it is complete.
- Encodes H.264, VP8, VP9, raw video, FFV1, Motion JPEG and GIF (`Videolib.Encoders`, `examples/encode_video`; [ENCODING.md](docs/ENCODING.md)).
- Converts whole files, with filters, cuts to the exact time and sound in AAC, Opus, Vorbis, FLAC, ALAC or PCM (`Videolib.Converting`,
  `examples/convert_video`), in memory that does not grow with their length but for the index.
- Charges every allocation and every unit of work to a per-session budget, including the working storage of
  jpeglib and giflib; malformed, truncated and hostile input ends in a status and a bounded diagnostic list,
  never an exception or unbounded work.

## Using it

```ada
with Videolib;          use Videolib;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;

procedure Show is
   Reader  : Videolib.Readers.Reader;
   Decoder : Videolib.Decoders.Decoder;
   Packet  : Videolib.Packets.Packet;
   Frame   : Videolib.Frames.Frame;
   Status  : Status_Code;
   Found   : Boolean;
begin
   Videolib.Readers.Open_File (Reader, "clip.y4m", Videolib.Readers.Default_Options,
                               Videolib.Limits.Default_Limits, Status);
   Videolib.Decoders.Configure
     (Decoder, Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (Reader),
                                             Videolib.Readers.Selected_Video (Reader), Found),
      Videolib.Readers.Container (Reader), Videolib.Limits.Default_Limits, Status);
   loop
      Videolib.Readers.Next_Packet (Reader, Packet, Status);
      exit when Status /= Ok;
      Videolib.Decoders.Submit (Decoder, Packet, Status);
      while Status = Ok loop
         Videolib.Decoders.Receive (Decoder, Frame, Status);
         --  Use Videolib.Frames.Info (Frame) and Videolib.Frames.Read_Plane here.
      end loop;
   end loop;
end Show;
```

[docs/QUICKSTART.md](docs/QUICKSTART.md) walks through the API; `examples/src/inspect_video.adb` is a
complete headless program (`alr --chdir=examples build && examples/bin/inspect_video FILE`).

## Formats that patents may cover

These formats are **left out of the default build**, because patents on them are, or may be, in force:

- pictures: H.264 (AVC), VP9, VC-1 (Windows Media Video 9), ProRes, DNxHD and DNxHR, and coding pictures on the graphics card;
- sound: AAC in every form, Opus, DTS-HD and DTS Express, Dolby TrueHD, AMR-WB and Windows Media Audio Pro, Lossless and Voice.

**Most MP4 and WebM files of today therefore do not open in the default build**: they are recognised and refused with the reason. A
file whose sound alone needs one of these formats plays without it. To build with them, set the variable in the `alire.toml` of your
program (not of videolib); audiolib reads the same one:

```toml
[gpr-set-externals]
MEDIA_PATENTED_FORMATS = "enabled"
```

or for one build: `alr build -- -XMEDIA_PATENTED_FORMATS=enabled`.
An environment variable of that name does the same for everything that is built on a computer. `Videolib.Capabilities.Patented_Formats` tells a program which build it
has; the lists of file types, the encoders and the conversions follow it.

The MIT licence covers the code, but **no patent licence** comes with videolib in either build. Read
[docs/CODEC_REVIEW.md](docs/CODEC_REVIEW.md) before you ship programs that decode or encode compressed formats.

## Building and checking

```
alr build                                   # the library (validation mode, static)
alr --chdir=tests build && tests/bin/videolib_tests [NAME-FILTER ...]
alr --chdir=tools build && tools/bin/check_all [--release]
```

`check_all` is the quality gate: builds, the suite, the public API smoke crate, the example, the tooling
self-test, support truth, public documentation, the dependency review, the SPARK proof and fuzzing. Lanes of
milestones not yet done are printed `PENDING`; `--release` fails on any of them.

## Documentation

[Architecture](docs/ARCHITECTURE.md) · [API](docs/API.md) · [Format support](docs/FORMAT_SUPPORT.md) ·
[Errors and diagnostics](docs/ERRORS.md) · [Security and limits](docs/SECURITY.md) ·
[Standards](docs/STANDARDS.md) · [Dependencies](docs/DEPENDENCIES.md) · [Testing](docs/TESTING.md) ·
[SPARK](docs/SPARK.md) · [Conformance](docs/CONFORMANCE.md) · [Codec review](docs/CODEC_REVIEW.md) · [Benchmarks](docs/BENCHMARKS.md) ·
[Roadmap](docs/ROADMAP.md) · [Release report](docs/RELEASE_REPORT.md)

## Licence

MIT; see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).

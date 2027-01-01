# Encoding

`Videolib.Encoders` turns frames into packets, which `Videolib.Writers` puts into a file. Sound is encoded by audiolib
(`Audiolib.Encoders`: PCM, FLAC, ALAC, AAC-LC, Vorbis, Opus). `Videolib.Converting` does all of it for whole files.

## Converting a file

```ada
Videolib.Converting.Convert_File ("film.wmv", "film.mp4", Report, Status);
```

The extension of the target names the container, and the container the codecs unless `Convert_Options` name others:

| Container | Pictures | Sound that must be encoded: the first that can hold it |
|---|---|---|
| MP4 | H.264 | AAC, Opus, FLAC, ALAC |
| QuickTime | H.264 | AAC, ALAC, PCM |
| Matroska | H.264 | Opus, AAC, Vorbis, FLAC, PCM |
| WebM | VP9 | Opus, Vorbis |
| MPEG-TS | H.264 | AAC |
| AVI | H.264 | AAC, PCM |
| IVF, Y4M, GIF | VP9, raw, GIF | none |

That is a build with every format. The default build leaves H.264, VP9, AAC and Opus out (`MEDIA_PATENTED_FORMATS`,
[CODEC_REVIEW.md](CODEC_REVIEW.md)): pictures then become VP8, for QuickTime and AVI Motion JPEG, sound the next codec of the list that
it has, in Matroska Vorbis, and an MPEG-TS file can't be made.

- Sound and subtitles that the container takes are copied. `Sound => Encode_Sound` encodes all sound, `Channels` mixes it down, and
  pictures can be copied beside it. Tracks that can't be converted are left out and reported, unless they were asked for by number.
- The decoded pictures go through a chain of filters (`Filters`): by default interlaced ones are deinterlaced. All others of
  `Videolib.Filters` can be added.
- `First` and `Last` cut to the exact time, since everything is encoded: a picture that is shown at `First` begins the file.
  Copied sound is cut between packets. Copied pictures can't be cut here; `Videolib.Copying` cuts at key pictures.
- Pictures keep their times, also uneven ones. One that is not later than the one before is left out and counted. A size
  that changes on the way is scaled to the first one, and H.264 loses the last column or row of an odd size.
- Sound becomes one stream without gaps: silence fills holes of up to ten seconds, and after longer ones the packets are later.
  Damaged packets become silence and are counted.
- The title, tags, chapters, languages and names of tracks and, in Matroska, attached files are kept, but not tags that count a
  track's bytes when it is encoded.
- Memory does not grow with the length but for the index of the file that is read and the tables of the one that is written,
  some 50 bytes for each entry. `Report.Peak_Memory` tells what reading, pictures and waiting packets took.
- A cancelled or failed conversion leaves no target, and a file that was there stays.
- The same settings give the same file on the same system with any number of workers.

`examples/convert_video TARGET SOURCE [KEY=VALUE ...]` does it from the command line. A format of pictures that changes in
mid-file ends the conversion with `Unsupported_Feature`. Sound has the rate of the source, but for Opus, which has 48 kHz.

## Frame by frame

```ada
Videolib.Encoders.Configure (Encoder, Picture.Info, (Codec => FFV1, others => <>), Bounds, Status);
Videolib.Writers.Add_Track (Writer, Videolib.Encoders.Track (Encoder), Id, Status);
--  for each picture
Videolib.Encoders.Submit (Encoder, Picture, Status);
Videolib.Encoders.Receive (Encoder, Packet, Status);   --  until Need_Input; then Writers.Write
--  at the end
Videolib.Encoders.Drain (Encoder, Status);             --  Receive until End_Of_Stream; then Writers.Finish
```

`examples/encode_video TARGET SOURCE CODEC [QUALITY | RATEk]` does this for a whole file and copies its sound.

## Codecs

| Codec | Pictures | What changes |
|---|---|---|
| H.264 (Baseline, Main, High) | every pixel format of even width and height; alpha only with `Drop_Alpha` | 8 bits in 4:2:0; RGB becomes BT.709, below 720 rows BT.601; losses by `Quality` or `Bit_Rate` |
| VP8, VP9 (profile 0) | every pixel format; alpha only with `Drop_Alpha` | the same |
| Raw video | every pixel format | nothing; packed tightly. 8-bit planar RGB becomes BGR 24, 4:2:2 of 8 bits and even width YUYV |
| FFV1 (version 3) | every pixel format, 8 to 16 bits, with alpha | nothing |
| Motion JPEG | every pixel format; alpha only with `Drop_Alpha` | 8 bits, full range, matrix of BT.601, as JFIF prescribes; RGB becomes 4:4:4 and 4:1:0 becomes 4:2:0; losses by `Quality` |
| GIF | every pixel format | displayed size, sRGB, 256 colours for each picture, pixels transparent or not |

Which container takes which codec is told by `Writers.Can_Store`. H.264 fits MP4, QuickTime, Matroska, MPEG-TS and AVI,
which cannot tell the order of display, so that some players show it a little late unless `Between` is off; VP8 and VP9 fit WebM, Matroska and IVF, and VP9 MP4. Matroska, AVI, QuickTime and MP4 take FFV1 and Motion JPEG.
Raw video fits Matroska and AVI in the usual 8-bit formats and Y4M in 8-bit planar ones without alpha; other raw formats have
no name in any container that videolib writes. GIF goes into GIF files.

## Settings

- `Effort`: for FFV1, `Fast` uses Golomb-Rice codes for 8-bit samples, `Normal` the range coder, `Best` more contexts. On noisy
  pictures `Best` may be larger. For Motion JPEG `Best` makes tables for each picture and keeps them when they help. For GIF it
  stores only the pixels that change and chooses colours with more care.
  For H.264, VP8 and VP9 see the tables below.
- `Slices` is for FFV1, in which every picture is a key picture unless `Key_Interval` says otherwise. H.264, VP8 and VP9 make a key
  picture after 250 pictures at the latest and where the scene changes.
- `Bit_Rate`, instead of `Quality`, makes H.264, VP8 and VP9 keep to a number of bits per second. Over six seconds they are tested
  to be within a tenth of it (M37-02). A picture that would take far more than its share is encoded again.
- `Profile` is for H.264. `Between` lets H.264 use pictures that are shown later, whose packets then come earlier, and VP9 hidden
  pictures, which come in the packet of another.
- `Loops` and `Dither` are for GIF.
- `Workers`: how many tasks encode. The packets are the same for every number. FFV1 encodes the slices of a picture at the same
  time, Motion JPEG several pictures, H.264, VP8 and VP9 the rows of a picture; raw video and GIF use one task.

## Quality

Measured on the scene of `Videolib_Fixtures.Encoded` (320x240, 4:2:0, fine grain and a moving striped disc) as least
peak signal-to-noise ratio of a picture as it is displayed. M36-02 tests that no picture falls below.

| Motion JPEG quality | 10 | 50 | 75 | 90 | 95 | 100 |
|---|---|---|---|---|---|---|
| dB, at least | 26 | 32 | 35 | 40 | 42 | 49 |

GIF: 41.5 dB, with dithering 40.5 dB. Pictures of at most 256 colours are exact (255 beside transparent pixels).

Peak signal-to-noise ratio over all pictures of the scene that each effort of H.264, VP8 and VP9 reaches at least (M37-02):

| Quality | 30 | 50 | 75 | 90 | 100 |
|---|---|---|---|---|---|
| dB, at least | 30.0 | 34.0 | 39.5 | 41.0 | 49.5 |

## H.264, VP8 and VP9 beside x264 and libvpx

How many more bytes videolib needs for the same peak signal-to-noise ratio of the luma / the same structural similarity
(Bjøntegaard's mean over four qualities; negative is smaller). Measured on 2026-12-30 with FFmpeg 6.1.1's libx264 and libvpx, one
thread, tuned for PSNR; libvpx ran in two passes with `-cpu-used 1` and hidden pictures. The sources are two pieces of camera
video, decoded from published test streams: a face close up (HPCAQ2LQ_BRCM_B of the ITU, 352x288, 60 pictures) and a football
scene (src19td.IBP of the ITU, scaled to 720x480, 40 pictures). Two clips say little about other material.

| videolib | beside | 352x288 | 720x480 |
|---|---|---|---|
| H.264 Fast | x264 veryfast | +6.7 % / +6.1 % | +3.3 % / -0.9 % |
| H.264 Normal | x264 veryfast | -13.7 % / -11.1 % | -8.7 % / -7.2 % |
| H.264 Normal | x264 medium | +9.2 % / +10.4 % | +2.9 % / +1.9 % |
| H.264 Best | x264 medium | +4.5 % / +5.8 % | +0.5 % / -0.8 % |
| VP8 Fast | libvpx | +14.9 % / +34.3 % | +10.7 % / +12.2 % |
| VP8 Normal | libvpx | -3.1 % / +13.6 % | -2.3 % / -0.6 % |
| VP8 Best | libvpx | -6.2 % / +9.9 % | -3.3 % / -1.2 % |
| VP9 Fast | libvpx | +7.8 % / +17.5 % | +14.6 % / +9.5 % |
| VP9 Normal | libvpx | -8.7 % / +2.9 % | +2.5 % / -0.8 % |
| VP9 Best | libvpx | -11.6 % / -0.2 % | +0.4 % / -2.7 % |

x264 and libvpx are much faster: videolib is Ada without assembler and with every check on.

## Limits

- H.264 is written as whole progressive pictures with one slice and one quantiser each, VP8 as version 0 without hidden pictures,
  VP9 without segments and with one row of tiles. Interlaced sources are encoded as whole pictures.
- 10-bit sources lose two bits. HDR pictures keep their transfer curve and primaries in the description of the track and lose
  precision; they are not converted to SDR.

- All frames must be like the first in size, format, colours and time base, and their times must rise. A frame that isn't is
  refused, and the encoder goes on.
- Pictures are as large as `Max_Side` and `Max_Frame_Pixels` allow; memory and work are charged as in decoding.
- GIF shows a picture for at least two hundredths of a second: at more than 50 pictures a second some are left out, which
  `Diagnostics` tells. Times are rounded to hundredths. Equal pictures become one.
- Motion JPEG is always baseline with 8 bits and progressive pictures; interlaced sources are encoded as whole pictures.
- HDR pictures become SDR in GIF; Motion JPEG keeps the transfer curve, which JFIF cannot tell.

## Evidence

M36-01 encodes one source of each of 38 sample layouts, with FFV1 in three ways and as raw video, and gets every sample back.
`tools/bin/confirm_encoders` had FFmpeg 6.1.1 decode the same streams on 2026-12-30: 114 files of FFV1 and 3 of raw video of the
layouts and 5 of the scene gave exactly the source. The raw form of 35 layouts has no name in Matroska and was checked by videolib alone. Of the lossy
streams, FFmpeg gives the same pixels as videolib for GIF and samples at most 2 apart for Motion JPEG, where two inverse
transforms may differ. The digests of all of them are in the tests, which compare them with 1, 2 and 5 workers.

H.264 on the graphics card (M38) is described in [GRAPHICS_CARD.md](GRAPHICS_CARD.md).

M37-01 compares, sample for sample, what videolib's decoders show with what the encoders expected: 17 settings on the scene, seven
sizes from 1x1 to 66x450 with a cut in each effort, and pictures wide enough for tiles. The decoders are the ones that decode
the ITU's and libvpx's conformance streams exactly. FFmpeg 6.1.1 decoded the 17 streams of the scene to the same samples
(`tools/bin/confirm_encoders`), and, while the encoders were written, several thousand random combinations of size, effort,
quality, bit rate, profile, key interval and number of tasks. There are no digests of lossy streams: the encoders calculate in
floating point, so that another processor or system may write other packets.

M37-03 converts a film whose pictures flash and whose sound beeps at every second into 15 combinations of container and codecs, cuts
it at ten places, and finds each flash within 1 ms and each beep within 4 ms of its place (12 ms in AVI, whose sound has no
times). A film of five minutes needs no more memory than one of 25 seconds. By hand, on 2026-12-30, 11 of the test files of other
projects (Windows Media, MPEG-2, Theora, VP3, VC-3, H.264, VP9 and Microsoft MPEG-4) were converted into seven containers and decoded by
FFmpeg 6.1.1 without errors, as was a film like the one above, in 18 ways; there beeps and flashes were at most 1 ms further apart
than in the source, and 7 ms in AVI.

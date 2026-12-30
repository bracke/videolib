# Encoding

`Videolib.Encoders` turns frames into packets, which `Videolib.Writers` puts into a file. Sound is encoded by audiolib
(`Audiolib.Encoders`: PCM, FLAC, ALAC).

```ada
Videolib.Encoders.Configure (Encoder, Picture.Info, (Codec => FFV1, others => <>), Bounds, Status);
Videolib.Writers.Add_Track (Writer, Videolib.Encoders.Track (Encoder), Id, Status);
--  for each picture
Videolib.Encoders.Submit (Encoder, Picture, Status);
Videolib.Encoders.Receive (Encoder, Packet, Status);   --  until Need_Input; then Writers.Write
--  at the end
Videolib.Encoders.Drain (Encoder, Status);             --  Receive until End_Of_Stream; then Writers.Finish
```

`examples/encode_video TARGET SOURCE CODEC [QUALITY]` does this for a whole file and copies its sound.

## Codecs

| Codec | Pictures | What changes |
|---|---|---|
| Raw video | every pixel format | nothing; packed tightly. 8-bit planar RGB becomes BGR 24, 4:2:2 of 8 bits and even width YUYV |
| FFV1 (version 3) | every pixel format, 8 to 16 bits, with alpha | nothing |
| Motion JPEG | every pixel format; alpha only with `Drop_Alpha` | 8 bits, full range, matrix of BT.601, as JFIF prescribes; RGB becomes 4:4:4 and 4:1:0 becomes 4:2:0; losses by `Quality` |
| GIF | every pixel format | displayed size, sRGB, 256 colours for each picture, pixels transparent or not |

Which container takes which codec is told by `Writers.Can_Store`. Matroska, AVI, QuickTime and MP4 take FFV1 and Motion JPEG.
Raw video fits Matroska and AVI in the usual 8-bit formats and Y4M in 8-bit planar ones without alpha; other raw formats have
no name in any container that videolib writes. GIF goes into GIF files.

## Settings

- `Effort`: for FFV1, `Fast` uses Golomb-Rice codes for 8-bit samples, `Normal` the range coder, `Best` more contexts. On noisy
  pictures `Best` may be larger. For Motion JPEG `Best` makes tables for each picture and keeps them when they help. For GIF it
  stores only the pixels that change and chooses colours with more care.
- `Slices` and `Key_Interval` are for FFV1. Every picture is a key picture unless told otherwise.
- `Loops` and `Dither` are for GIF.
- `Workers`: how many tasks encode. The packets are the same for every number. FFV1 encodes the slices of a picture at the same
  time, Motion JPEG several pictures; raw video and GIF use one task.

## Quality

Measured on the scene of `Videolib_Fixtures.Encoded` (320x240, 4:2:0, fine grain and a moving striped disc) as least
peak signal-to-noise ratio of a picture as it is displayed. M36-02 tests that no picture falls below.

| Motion JPEG quality | 10 | 50 | 75 | 90 | 95 | 100 |
|---|---|---|---|---|---|---|
| dB, at least | 26 | 32 | 35 | 40 | 42 | 49 |

GIF: 41.5 dB, with dithering 40.5 dB. Pictures of at most 256 colours are exact (255 beside transparent pixels).

## Limits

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

# The graphics card

videolib can decode and encode H.264 and render pictures on the graphics card, through the system's Vulkan library
(M33, M38). It is
**off by default**, and nothing depends on it: what the card does not do, the processor does.

## Using it

| Where | How |
|---|---|
| `Decoders.Configure (…, Card => …)` | `Off` (default), `Prefer`, `Require`; `On_Card` tells whether the card is in use |
| `Playback.Session_Options.Card` | the same for a session |
| `Players.Play_File`, `Play_Memory` (`Card`) | the same for a player |
| `Encoders.Configure (…, Card => …)` | the same for an encoder; `On_Card` tells whether the card is in use |
| `Converting.Convert_Options.Encoding_Card` | the same for converting files; `convert_video` has `card=decode`, `encode` and `both` |
| `Videolib.Card_Rendering.Renderer` | converts, scales and tone maps frames; `Render_To` gives RGBA bytes, `Render_Image` an image that stays on the card |
| `Videolib.Cards.Report` | the card, its driver, what it does, and why it does not decode |
| `Capabilities.Card_Support`, `Card_Profile` | the codecs, apart from those of the processor |

`Prefer` decodes on the card what it can and everything else on the processor; the diagnostic `codec_card_not_used`
says why. `Require` refuses instead, with `Unsupported_Feature` and the same reason. For H.264 and VP9 the reason may show
only with the first picture, since the stream has to say what it needs. Frames from the card are ordinary frames: their
samples are copied to memory when something reads them, and they stay valid after the decoder is closed.

`Render_Image` gives a picture to another Vulkan device of the same card, for example that of a user interface.
`Facts` describes the image and `Export_Memory` and `Export_Semaphore` give handles to it, which belong to the caller; import
each image once, by its `Identity`. `Drawn_Until` promises the semaphore value that the drawing will reach. An image is
rendered to again only when it was released and its promises are kept; when all eight are in use, `Would_Block` is the
answer.

To leave it out of the build set `VIDEOLIB_VULKAN = "disabled"` under `[gpr-set-externals]` in the `alire.toml` of your
crate.

## What it decodes

- H.264, 4:2:0, progressive and interlaced, of the profiles, depths and sizes that the driver offers. Not on any card:
  4:2:2, 4:4:4, gray, the Extended profile, slice groups and redundant slices.
- VP9 profiles 0 and 2, where the driver has `VK_KHR_video_decode_vp9`. **This is not verified:** no card that offers it
  was at hand, so `Capabilities` does not claim it.
- HEVC and AV1 are not decoded, on the card or off it.

Drivers decide. Mesa's driver for the AMD card tested here offers decoding only when the user sets
`RADV_EXPERIMENTAL=video_decode`; videolib never sets it. macOS has no
Vulkan video decoding.

## What it encodes

- H.264, 8-bit 4:2:0, progressive, Baseline, Main and High, of the sizes that the driver offers; everything else is encoded
  on the processor, or refused with `Require`.
- With a quality or an average bit rate. Key pictures come at `Key_Interval` only: cuts are not looked for.
- Frames from memory, and frames that the card decoded, which are not copied to memory in between.
- The stream carries two sets of parameters from the start: the second is for the encoder on the processor, which goes on
  with a key picture when the device is lost (`codec_card_lost`). No picture is missing then. With `Require` it stops with
  `Io_Error`.
- Mesa's driver for the AMD card tested here offers encoding only when the user sets
  `RADV_EXPERIMENTAL=video_encode`; videolib never sets it.

**Encoding on the card can disturb the whole desktop on some systems.** On the AMD card named below, Linux 7.0 logged page
faults of the card's video unit in every run with four encoders at once, and once with a single encoder, while a browser had
that unit in use as well. The encoded streams were right, but in the same minutes the unit hung once, and the desktop lost its
connection to the card once and closed other programs' windows. FFmpeg's VAAPI encoder, which shares no code with videolib,
caused the same faults when four of them ran, and the validation layer found nothing wrong in videolib's calls. The cause is
therefore thought to be the driver or the firmware when several programs use the unit; this is not proven. Save open work before
trying it on such a card, and look at the system's log.

## Limits

- After a lost device the decoder goes on by itself on the processor (`codec_card_lost`), from the next picture that decoding
  can start at; the pictures up to there are missing. With `Require` it stops with `Io_Error`.
- Damage inside the slice data of a picture is noticed only on cards that report the result of a decode. On others the
  picture may look wrong without a diagnostic. Everything outside the slice data is checked by videolib's own parser first.
- Pictures smaller than the card's smallest size are decoded on the processor.
- Rendering equals `Videolib.Rendering` exactly at the original size and within 1 of 255 when scaled. Packed RGB frames and
  frames with alpha are rendered on the processor.
- Thumbnails are always decoded on the processor.
- Memory on the card counts against `Max_Session_Memory`, all of it reserved when decoding starts.
- Handles to images are tested on Linux. On Windows they are written to the specification and untested.

## Recorded results

**M38**, the same card and software, 2026-12-30, with `RADV_EXPERIMENTAL=video_decode,video_encode`: 20 of 20 streams of the
settings test were encoded on the card; bit rates of 300, 1000 and 3000 kbit/s came out between 277 and 314, 914 and 981, 2756
and 2851; the device was lost 19 times on purpose without a missing picture; the validation layer reported nothing.
On one clip of 352x288 the card needed 19 % more bits than `Videolib.Encoders` with `Normal` effort for the same PSNR and
10 % more for the same SSIM. Further settings were not compared, because of the faults described above.

**M33:**

AMD Radeon 780M (RADV PHOENIX), Mesa 26.1.6, Linux, 2026-12-30, with `RADV_EXPERIMENTAL=video_decode`:

- **M33-01:** of the 187 streams of the ITU-T H.264.1 suite, 154 were decoded on the card and 33 on the processor (profiles and
  tools named above, and intra-only streams of High 10, which this card refuses). All 187 give the ITU's pictures bit for bit.
- **M33-04:** 1260 random pictures painted by the card and 1260 by llvmpipe, Mesa's driver in software: no difference at the
  original size, at most 1 when scaled. 48 images were read back by a second device.
- The Khronos validation layer reported nothing in any of the tests.

**M33-05**, release build, one H.264 video of 120 pictures (`benchmark_video --file FILE 1 [--card]`), rendered to RGBA
in memory; the machine was not idle, so the figures are approximate:

| Size | | Decoding, a picture | Rendering, a picture | Processor time, whole run |
|---|---|---|---|---|
| 1920x1080 | processor, 1 task | 28.9 ms | 4.2 ms | 4.0 s |
| | processor, 4 tasks | 25.4 ms | 4.0 ms | 4.4 s |
| | card | 0.8 ms | 4.6 ms | 0.3 s |
| 3840x2160 | processor, 1 task | 128.8 ms | 16.7 ms | 17.6 s |
| | processor, 4 tasks | 115.3 ms | 16.3 ms | 18.7 s |
| | card | 2.4 ms | 18.0 ms | 0.8 s |

With the card, decoding is counted until the work is handed to it; the rendering time includes waiting for the picture. The
two together are what a picture costs.

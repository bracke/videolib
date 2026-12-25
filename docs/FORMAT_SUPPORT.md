# Format support

This page states what videolib supports **today**. The block between the markers is generated from
`Videolib.Capabilities` (`check_support --write`) and compared with it by `check_all`, so it can be neither
ahead of nor behind the library. Only `verified` entries are supported: they have passing acceptance tests
named in docs/TESTING.md. `planned` is a milestone of docs/IMPLEMENTATION_PLAN.md, not a feature.

<!-- support:begin -->

### Containers

| Container | Support |
|---|---|
| y4m | verified |
| ivf | planned |
| avi | planned |
| gif | planned |
| matroska | planned |
| webm | planned |
| mp4 | planned |
| quicktime | planned |
| ogg | unsupported |
| mpeg_ts | unsupported |
| mpeg_ps | unsupported |
| asf | unsupported |

### Verified container and codec bindings

| Container | Codec | Profile |
|---|---|---|
| y4m | raw_video | 8-bit Y4M planar 4:2:0, 4:2:2, 4:4:4 and mono, progressive |

### Features

| Feature | Support |
|---|---|
| packet_reading | verified |
| packet_seeking | verified |
| frame_seeking | planned |
| thumbnails | planned |
| rgba_rendering | planned |
| synchronous_playback | planned |
| asynchronous_playback | planned |
| subtitle_cues | planned |
| audio_packets | planned |
| fragmented_mp4 | planned |

<!-- support:end -->

## Verified subsets in detail

### YUV4MPEG2 (M3)

- Header parameters `W`, `H`, `F`, `A`, `I` (`p` and `?`), `C`, and `X` (`XCOLORRANGE=FULL|LIMITED` is used;
  other `X` parameters are ignored); unknown parameters are ignored with a warning.
- Chroma `420jpeg`, `420`, `420mpeg2` (left siting), `420paldv` (top-left siting), `422`, `444`, `mono`, all 8-bit
  progressive. Other chroma modes (high depth, alpha, `411`) are `Unsupported_Profile`; interlaced headers
  or frames are `Unsupported_Feature`.
- Frame rate gives the track time base (one tick per frame); without `F` timestamps are unknown.
- Truncated payloads are never returned as packets; a damaged `FRAME` tag is `Malformed`.
- Seeking to any frame (each frame is a sync point) on seekable sources.

### Raw video (M3)

Every `Videolib.Pixel_Formats.Pixel_Format`: gray 8/16-bit, planar YCbCr 4:2:0/4:2:2/4:4:4 8 and 16-bit
storage (depth 9–16 declared by the track), planar GBR, packed RGB/BGR 24, RGBX/BGRX/RGBA/BGRA 32 and YUY2;
source rows aligned to a power of two up to 64 bytes, top-down or bottom-up, YV12 plane order. Payloads of
any other size are `Malformed`. Raw video reaches the decoder through containers (Y4M now; AVI DIB/YUY2 with
M4) or directly through `Videolib.Packets.Create`.

## Detected but not supported

Ogg, MPEG transport and program streams and ASF are detected and reported as `Unsupported_Container`;
they are outside the 0.1 scope (§3.2).

# Format support

This page states what videolib supports **today**. The block between the markers is generated from
`Videolib.Capabilities` (`check_support --write`) and compared with it by `check_all`, so it can be neither
ahead of nor behind the library. Only `verified` entries are supported: they have passing acceptance tests
named in docs/TESTING.md. `planned` is a milestone of docs/IMPLEMENTATION_PLAN.md, not a feature. Media without a
playable video track do not open (`Videolib.Readers`); other tracks beside one are described.

The tables are those of a build with every format. Bindings marked `patented` are only there with `MEDIA_PATENTED_FORMATS=enabled`, and so
are, of DTS, DTS-HD beyond its core and DTS Express; the default build leaves them out (docs/CODEC_REVIEW.md).

<!-- support:begin -->

### Containers

| Container | Support |
|---|---|
| y4m | verified |
| ivf | verified |
| avi | verified |
| gif | verified |
| matroska | verified |
| webm | verified |
| mp4 | verified |
| quicktime | verified |
| mpeg_ts | verified |
| mpeg_ps | verified |
| elementary_video | verified |
| ogg | verified |
| flv | verified |
| rcv | verified |
| asf | verified |
| mxf | verified |

### Verified container and codec bindings

| Container | Codec | Build | Profile |
|---|---|---|---|
| y4m | raw_video | every | 8-bit planar 4:2:0, 4:2:2, 4:4:4 and mono, progressive |
| ivf | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| ivf | vp9 | patented | profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound and scaled prediction, all block and transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size changes; 8 or 16-bit samples cropped to the frame size, one picture per packet |
| avi | raw_video | every | BI_RGB 24 and 32-bit (bottom-up and top-down), YUY2, I420, YV12, Y800 |
| avi | mjpeg | every | baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only) |
| avi | ffv1 | every | RFC 9043 versions 0, 1 and 3 (micro_version 4 and later), 8 to 16 bits: YCbCr of any chroma subsampling, gray and RGB (JPEG 2000 RCT), with or without alpha, as planar formats of 8 or 16 bits; Golomb-Rice and both range coder transition tables, coded initial states, slices with or without CRCs, key and dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1' in Matroska |
| avi | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| avi | vp9 | patented | profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound and scaled prediction, all block and transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size changes; 8 or 16-bit samples cropped to the frame size, one picture per packet |
| avi | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| avi | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| avi | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| avi | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| avi | h263 | every | ITU-T H.263 baseline and the extended header: custom sizes and clocks, unrestricted vectors, advanced prediction, PB and improved PB pictures, advanced intra coding, alternative inter codes, modified quantization, deblocking filter, slices, groups of blocks; the forms of Intel (I263) and ZyGo; YUV420_8 |
| avi | sorenson_h263 | every | I, P and disposable P pictures, all size codes, coefficients of 7 and 11 bits, deblocking flag accepted; YUV420_8 |
| avi | ms_mpeg4_v1 | every | I and P pictures ('MPG4', 'MP41'); YUV420_8 |
| avi | ms_mpeg4_v2 | every | I and P pictures, slices ('MP42', 'DIV2'); YUV420_8 |
| avi | ms_mpeg4_v3 | every | I and P pictures, slices, alternating rounding (DivX 3: 'DIV3' to 'DIV6', 'MP43', 'COL1' and others); YUV420_8 |
| avi | vp3 | every | VP3.1 ('VP31'): key and inter pictures, all block modes, loop filter; YUV420_8 |
| avi | vp6 | every | 'VP60', 'VP61', 'VP62', 'VP6F' and 'VP6A': simple and advanced profiles, arithmetic and Huffman codes, golden pictures, four vectors, both vector filters, interlaced macroblocks, scaling flags ignored; YUV420_8, with alpha YUVA420_8 |
| avi | screen_video | every | versions 1 and 2: blocks that change, rows of blocks, palettes, compression that goes on from the key picture's block or another; BGR_24 |
| avi | wmv1 | every | Windows Media Video 7 ('WMV1'): I and P pictures; YUV420_8 |
| avi | wmv2 | every | Windows Media Video 8 ('WMV2'): I and P pictures, both kinds of intra pictures, vectors in quarter samples, transforms of parts of blocks; YUV420_8 |
| avi | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| avi | prores | patented | 422 Proxy, LT, 422 and HQ ('apco', 'apcs', 'apcn', 'apch'): YUV422_16 with 10 bits; 4444 and 4444 XQ ('ap4h', 'ap4x'): YUV444_16 with 12 bits; progressive and interlaced; transparency of 8 and 16 bits, with 16 bits YUVA444_16 with 16 bits |
| avi | vc3 | patented | DNxHD and DNxHR ('AVdn', 'AVdh'): every compression ID of SMPTE ST 2019-1 (1235 to 1274), progressive, fields and macroblocks of both kinds, constant and variable size; 4:2:2 and 4:2:0 of 8, 10 and 12 bits, 4:4:4 and RGB of 10 and 12 bits, transparency |
| avi | pcm_audio | every | WAVEFORMATEX PCM (unsigned 8-bit, signed 16 to 32-bit) and IEEE float, A-law and mu-law (ITU-T G.711), and WAVE_FORMAT_EXTENSIBLE with its channel mask, via audiolib |
| avi | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC and HE-AAC v2 via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; format tags 0x00FF (raw blocks), 0x1600 (ADTS) and their like |
| avi | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; format tag 0x0055, chunks cut anywhere |
| avi | mp2 | every | MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; format tag 0x0050, chunks cut anywhere |
| avi | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; format tag 0x2000 |
| avi | adpcm | every | ADPCM with 4-bit codes via audiolib: Microsoft (format tag 0x0002, mono and stereo) and IMA (0x0011) |
| avi | dts | every | DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; format tag 0x2001 |
| avi | speex | every | Speex via audiolib: narrow, wide and ultra-wide band, mono and stereo, variable bit rate and silence; format tag 0xA109 |
| avi | amr_nb | every | AMR via audiolib: every bit rate, comfort noise, one channel; format tag 0x0057 or 0x0038 |
| avi | amr_wb | patented | AMR-WB via audiolib: every bit rate, comfort noise, one channel; format tag 0x0058 |
| avi | wma | every | Windows Media Audio 1 and 2 via audiolib: 8 to 48 kHz, mono and stereo; format tags 0x0160 and 0x0161 |
| gif | gif_animation | every | GIF87a and GIF89a via giflib: global and local palettes, interlace, transparency, disposal 0 to 3, composed to straight RGBA_32 with centisecond timing and repetition metadata |
| matroska | raw_video | every | V_UNCOMPRESSED with ColourSpace I420, IYUV, YV12, YUY2, Y800 or GREY |
| matroska | mjpeg | every | baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only) |
| matroska | ffv1 | every | RFC 9043 versions 0, 1 and 3 (micro_version 4 and later), 8 to 16 bits: YCbCr of any chroma subsampling, gray and RGB (JPEG 2000 RCT), with or without alpha, as planar formats of 8 or 16 bits; Golomb-Rice and both range coder transition tables, coded initial states, slices with or without CRCs, key and dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1' in Matroska |
| matroska | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| matroska | vp9 | patented | profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound and scaled prediction, all block and transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size changes; 8 or 16-bit samples cropped to the frame size, one picture per packet |
| matroska | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| matroska | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| matroska | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| matroska | theora | every | Theora I (versions 3.2.0 and 3.2.1): key and inter pictures, all block modes, four vectors, several quantizers in a picture, loop filter, repeated pictures; 4:2:0, 4:2:2 and 4:4:4 of 8 bits, cropped as signalled |
| matroska | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| matroska | h263 | every | ITU-T H.263 baseline and the extended header: custom sizes and clocks, unrestricted vectors, advanced prediction, PB and improved PB pictures, advanced intra coding, alternative inter codes, modified quantization, deblocking filter, slices, groups of blocks; the forms of Intel (I263) and ZyGo; YUV420_8 |
| matroska | sorenson_h263 | every | I, P and disposable P pictures, all size codes, coefficients of 7 and 11 bits, deblocking flag accepted; YUV420_8 |
| matroska | ms_mpeg4_v1 | every | I and P pictures ('MPG4', 'MP41'); YUV420_8 |
| matroska | ms_mpeg4_v2 | every | I and P pictures, slices ('MP42', 'DIV2'); YUV420_8 |
| matroska | ms_mpeg4_v3 | every | I and P pictures, slices, alternating rounding (DivX 3: 'DIV3' to 'DIV6', 'MP43', 'COL1' and others); YUV420_8 |
| matroska | vp3 | every | VP3.1 ('VP31'): key and inter pictures, all block modes, loop filter; YUV420_8 |
| matroska | vp6 | every | 'VP60', 'VP61', 'VP62', 'VP6F' and 'VP6A': simple and advanced profiles, arithmetic and Huffman codes, golden pictures, four vectors, both vector filters, interlaced macroblocks, scaling flags ignored; YUV420_8, with alpha YUVA420_8 |
| matroska | screen_video | every | versions 1 and 2: blocks that change, rows of blocks, palettes, compression that goes on from the key picture's block or another; BGR_24 |
| matroska | wmv1 | every | Windows Media Video 7 ('WMV1'): I and P pictures; YUV420_8 |
| matroska | wmv2 | every | Windows Media Video 8 ('WMV2'): I and P pictures, both kinds of intra pictures, vectors in quarter samples, transforms of parts of blocks; YUV420_8 |
| matroska | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| matroska | prores | patented | 422 Proxy, LT, 422 and HQ ('apco', 'apcs', 'apcn', 'apch'): YUV422_16 with 10 bits; 4444 and 4444 XQ ('ap4h', 'ap4x'): YUV444_16 with 12 bits; progressive and interlaced; transparency of 8 and 16 bits, with 16 bits YUVA444_16 with 16 bits |
| matroska | vc3 | patented | DNxHD and DNxHR ('AVdn', 'AVdh'): every compression ID of SMPTE ST 2019-1 (1235 to 1274), progressive, fields and macroblocks of both kinds, constant and variable size; 4:2:2 and 4:2:0 of 8, 10 and 12 bits, 4:4:4 and RGB of 10 and 12 bits, transparency |
| matroska | pcm_audio | every | A_PCM/INT/LIT, A_PCM/INT/BIG and A_PCM/FLOAT/IEEE via audiolib, interleaved integer and float samples; A_MS/ACM with the PCM formats of AVI |
| matroska | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; A_AAC with CodecDelay and DiscardPadding applied |
| matroska | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; A_MPEG/L3 with CodecDelay and DiscardPadding applied |
| matroska | mp2 | every | MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; A_MPEG/L2 with CodecDelay and DiscardPadding applied |
| matroska | mp1 | every | MPEG audio Layer I via audiolib: 16 to 48 kHz, mono and stereo; A_MPEG/L1 with CodecDelay and DiscardPadding applied |
| matroska | opus | patented | RFC 6716 SILK, CELT and hybrid via audiolib, mapping families 0, 1 and 255 (RFC 7845); A_OPUS with CodecDelay and DiscardPadding applied |
| matroska | flac | every | RFC 9639 via audiolib: 4 to 32-bit, 1 to 8 channels, every subframe type, frame CRCs; A_FLAC with its metadata blocks |
| matroska | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; A_AC3 |
| matroska | eac3 | every | Enhanced AC-3 via audiolib: 32, 44.1 and 48 kHz, dependent substreams for 7.1; A_EAC3 |
| matroska | alac | every | ALAC via audiolib: 16, 20, 24 and 32 bits, 1 to 8 channels, lossless; A_ALAC |
| matroska | adpcm | every | ADPCM with 4-bit codes via audiolib: Microsoft (format tag 0x0002, mono and stereo) and IMA (0x0011); A_MS/ACM |
| matroska | dts | every | DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; A_DTS |
| matroska | tta | every | TTA via audiolib: 8, 16 and 24 bits, 1 to 8 channels, lossless; A_TTA1 |
| matroska | wavpack | every | WavPack via audiolib: 8 to 32-bit integers and 32-bit float, 1 to 8 channels, lossless, and lossy without its correction; A_WAVPACK4 |
| matroska | truehd | patented | Dolby TrueHD via audiolib: 24 bits, 44.1 to 192 kHz, 1 to 8 channels, lossless; A_TRUEHD |
| matroska | mlp | every | MLP via audiolib: 16, 20 and 24 bits, 44.1 to 192 kHz, 1 to 6 channels, lossless; A_MLP |
| matroska | speex | every | Speex via audiolib: narrow, wide and ultra-wide band, mono and stereo, variable bit rate and silence; format tag 0xA109 in A_MS/ACM |
| matroska | amr_nb | every | AMR via audiolib: every bit rate, comfort noise, one channel; format tag 0x0057 or 0x0038 in A_MS/ACM |
| matroska | amr_wb | patented | AMR-WB via audiolib: every bit rate, comfort noise, one channel; format tag 0x0058 in A_MS/ACM |
| matroska | wma | every | Windows Media Audio 1 and 2 via audiolib: 8 to 48 kHz, mono and stereo; format tags 0x0160 and 0x0161 in A_MS/ACM |
| webm | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| webm | vp9 | patented | profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound and scaled prediction, all block and transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size changes; 8 or 16-bit samples cropped to the frame size, one picture per packet |
| webm | opus | patented | RFC 6716 SILK, CELT and hybrid via audiolib, mapping families 0, 1 and 255 (RFC 7845); A_OPUS with CodecDelay and DiscardPadding applied |
| webm | vorbis | every | Vorbis I via audiolib: floor 0 and 1, every residue type, 1 to 8 channels; A_VORBIS with Xiph laced headers |
| mp4 | mjpeg | every | baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only) |
| mp4 | ffv1 | every | RFC 9043 versions 0, 1 and 3 (micro_version 4 and later), 8 to 16 bits: YCbCr of any chroma subsampling, gray and RGB (JPEG 2000 RCT), with or without alpha, as planar formats of 8 or 16 bits; Golomb-Rice and both range coder transition tables, coded initial states, slices with or without CRCs, key and dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1' in Matroska |
| mp4 | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| mp4 | vp9 | patented | profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound and scaled prediction, all block and transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size changes; 8 or 16-bit samples cropped to the frame size, one picture per packet |
| mp4 | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| mp4 | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| mp4 | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| mp4 | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| mp4 | h263 | every | ITU-T H.263 baseline and the extended header: custom sizes and clocks, unrestricted vectors, advanced prediction, PB and improved PB pictures, advanced intra coding, alternative inter codes, modified quantization, deblocking filter, slices, groups of blocks; the forms of Intel (I263) and ZyGo; YUV420_8 |
| mp4 | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| mp4 | prores | patented | 422 Proxy, LT, 422 and HQ ('apco', 'apcs', 'apcn', 'apch'): YUV422_16 with 10 bits; 4444 and 4444 XQ ('ap4h', 'ap4x'): YUV444_16 with 12 bits; progressive and interlaced; transparency of 8 and 16 bits, with 16 bits YUVA444_16 with 16 bits |
| mp4 | vc3 | patented | DNxHD and DNxHR ('AVdn', 'AVdh'): every compression ID of SMPTE ST 2019-1 (1235 to 1274), progressive, fields and macroblocks of both kinds, constant and variable size; 4:2:2 and 4:2:0 of 8, 10 and 12 bits, 4:4:4 and RGB of 10 and 12 bits, transparency |
| mp4 | pcm_audio | every | ipcm and fpcm with pcmC (ISO/IEC 23003-5) via audiolib |
| mp4 | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; mp4a with its esds, the encoder delay removed by the edit list |
| mp4 | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; mp4a with an MPEG audio object type, which also covers Layer II |
| mp4 | opus | patented | RFC 6716 SILK, CELT and hybrid via audiolib, mapping families 0, 1 and 255 (RFC 7845); Opus with its dOps, the pre-skip removed by the edit list |
| mp4 | flac | every | RFC 9639 via audiolib: 4 to 32-bit, 1 to 8 channels, every subframe type, frame CRCs; fLaC with dfLa |
| mp4 | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; ac-3 with its dac3 |
| mp4 | eac3 | every | Enhanced AC-3 via audiolib: 32, 44.1 and 48 kHz, dependent substreams for 7.1; ec-3 with its dec3 |
| mp4 | alac | every | ALAC via audiolib: 16, 20, 24 and 32 bits, 1 to 8 channels, lossless; alac with its magic cookie |
| mp4 | dts | every | DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; dtsc, dtsh, dtsl and dtse, or mp4a with a DTS object type |
| mp4 | truehd | patented | Dolby TrueHD via audiolib: 24 bits, 44.1 to 192 kHz, 1 to 8 channels, lossless; mlpa |
| mp4 | amr_nb | every | AMR via audiolib: every bit rate, comfort noise, one channel; samr |
| mp4 | amr_wb | patented | AMR-WB via audiolib: every bit rate, comfort noise, one channel; sawb |
| quicktime | raw_video | every | 'raw ' 24-bit RGB, rows padded to an even length |
| quicktime | mjpeg | every | baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only) |
| quicktime | ffv1 | every | RFC 9043 versions 0, 1 and 3 (micro_version 4 and later), 8 to 16 bits: YCbCr of any chroma subsampling, gray and RGB (JPEG 2000 RCT), with or without alpha, as planar formats of 8 or 16 bits; Golomb-Rice and both range coder transition tables, coded initial states, slices with or without CRCs, key and dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1' in Matroska |
| quicktime | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| quicktime | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| quicktime | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| quicktime | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| quicktime | h263 | every | ITU-T H.263 baseline and the extended header: custom sizes and clocks, unrestricted vectors, advanced prediction, PB and improved PB pictures, advanced intra coding, alternative inter codes, modified quantization, deblocking filter, slices, groups of blocks; the forms of Intel (I263) and ZyGo; YUV420_8 |
| quicktime | sorenson_h263 | every | I, P and disposable P pictures, all size codes, coefficients of 7 and 11 bits, deblocking flag accepted; YUV420_8 |
| quicktime | ms_mpeg4_v1 | every | I and P pictures ('MPG4', 'MP41'); YUV420_8 |
| quicktime | ms_mpeg4_v2 | every | I and P pictures, slices ('MP42', 'DIV2'); YUV420_8 |
| quicktime | ms_mpeg4_v3 | every | I and P pictures, slices, alternating rounding (DivX 3: 'DIV3' to 'DIV6', 'MP43', 'COL1' and others); YUV420_8 |
| quicktime | vp3 | every | VP3.1 ('VP31'): key and inter pictures, all block modes, loop filter; YUV420_8 |
| quicktime | prores | patented | 422 Proxy, LT, 422 and HQ ('apco', 'apcs', 'apcn', 'apch'): YUV422_16 with 10 bits; 4444 and 4444 XQ ('ap4h', 'ap4x'): YUV444_16 with 12 bits; progressive and interlaced; transparency of 8 and 16 bits, with 16 bits YUVA444_16 with 16 bits |
| quicktime | vc3 | patented | DNxHD and DNxHR ('AVdn', 'AVdh'): every compression ID of SMPTE ST 2019-1 (1235 to 1274), progressive, fields and macroblocks of both kinds, constant and variable size; 4:2:2 and 4:2:0 of 8, 10 and 12 bits, 4:4:4 and RGB of 10 and 12 bits, transparency |
| quicktime | pcm_audio | every | sowt, twos, 'raw ' (unsigned 8-bit), in24, in32, fl32 and fl64 (enda gives the byte order), alaw and ulaw (ITU-T G.711) via audiolib, 1 to 8 channels |
| quicktime | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; mp4a with its esds, the encoder delay removed by the edit list |
| quicktime | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; .mp3, 'ms' 0x0055, or mp4a with an MPEG audio object type |
| quicktime | mp2 | every | MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; .mp2 |
| quicktime | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; ac-3 with its dac3 |
| quicktime | eac3 | every | Enhanced AC-3 via audiolib: 32, 44.1 and 48 kHz, dependent substreams for 7.1; ec-3 with its dec3 |
| quicktime | alac | every | ALAC via audiolib: 16, 20, 24 and 32 bits, 1 to 8 channels, lossless; alac with its magic cookie |
| quicktime | adpcm | every | ADPCM with 4-bit codes via audiolib: ima4 (IMA), and Microsoft and IMA ADPCM in 'ms' entries with a WAVEFORMATEX |
| quicktime | dts | every | DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; dtsc, dtsh, dtsl and dtse |
| quicktime | amr_nb | every | AMR via audiolib: every bit rate, comfort noise, one channel; samr |
| quicktime | amr_wb | patented | AMR-WB via audiolib: every bit rate, comfort noise, one channel; sawb |
| mpeg_ts | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| mpeg_ts | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| mpeg_ts | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| mpeg_ts | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| mpeg_ts | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| mpeg_ts | pcm_audio | every | LPCM of Blu-ray discs, 16 to 24-bit, 1 to 8 channels, via audiolib |
| mpeg_ts | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC and HE-AAC v2 via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; ADTS and LATM |
| mpeg_ts | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; whole frames cut out of the stream |
| mpeg_ts | mp2 | every | MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; whole frames cut out of the stream |
| mpeg_ts | mp1 | every | MPEG audio Layer I via audiolib: 16 to 48 kHz, mono and stereo; whole frames cut out of the stream |
| mpeg_ts | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; stream types 0x81 and 0x06 |
| mpeg_ts | eac3 | every | Enhanced AC-3 via audiolib: 32, 44.1 and 48 kHz, dependent substreams for 7.1; stream types 0x84, 0x87 and 0x06 |
| mpeg_ts | dts | every | DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; stream types 0x82, 0x85, 0x86, 0x8A, 0x06 |
| mpeg_ts | truehd | patented | Dolby TrueHD via audiolib: 24 bits, 44.1 to 192 kHz, 1 to 8 channels, lossless; stream type 0x83 of Blu-ray discs |
| mpeg_ps | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| mpeg_ps | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| mpeg_ps | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| mpeg_ps | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| mpeg_ps | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| mpeg_ps | pcm_audio | every | LPCM of DVDs, 16 to 24-bit, 1 to 8 channels, via audiolib |
| mpeg_ps | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC and HE-AAC v2 via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; ADTS |
| mpeg_ps | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; whole frames cut out of the stream |
| mpeg_ps | mp2 | every | MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; whole frames cut out of the stream |
| mpeg_ps | mp1 | every | MPEG audio Layer I via audiolib: 16 to 48 kHz, mono and stereo; whole frames cut out of the stream |
| mpeg_ps | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; private stream 1 |
| mpeg_ps | dts | every | DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; private stream 1 |
| mpeg_ps | truehd | patented | Dolby TrueHD via audiolib: 24 bits, 44.1 to 192 kHz, 1 to 8 channels, lossless; private stream 1 of HD DVDs |
| elementary_video | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| elementary_video | mpeg1_video | every | ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows; YUV420_8 |
| elementary_video | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| elementary_video | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| ogg | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| ogg | theora | every | Theora I (versions 3.2.0 and 3.2.1): key and inter pictures, all block modes, four vectors, several quantizers in a picture, loop filter, repeated pictures; 4:2:0, 4:2:2 and 4:4:4 of 8 bits, cropped as signalled |
| ogg | opus | patented | RFC 6716 SILK, CELT and hybrid via audiolib, mapping families 0, 1 and 255 (RFC 7845); RFC 7845, the pre-skip and the end of the last page applied |
| ogg | vorbis | every | Vorbis I via audiolib: floor 0 and 1, every residue type, 1 to 8 channels; with the positions of the pages |
| ogg | flac | every | RFC 9639 via audiolib: 4 to 32-bit, 1 to 8 channels, every subframe type, frame CRCs; the FLAC mapping of Ogg |
| ogg | speex | every | Speex via audiolib: narrow, wide and ultra-wide band, mono and stereo, variable bit rate and silence; the Speex mapping of Ogg |
| flv | vp8 | every | RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies, hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at key frames; YUV420_8 cropped to the frame size |
| flv | vp9 | patented | profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only frames, superframes, hidden frames and show_existing_frame, eight reference slots, compound and scaled prediction, all block and transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size changes; 8 or 16-bit samples cropped to the frame size, one picture per packet |
| flv | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| flv | sorenson_h263 | every | I, P and disposable P pictures, all size codes, coefficients of 7 and 11 bits, deblocking flag accepted; YUV420_8 |
| flv | vp6 | every | 'VP60', 'VP61', 'VP62', 'VP6F' and 'VP6A': simple and advanced profiles, arithmetic and Huffman codes, golden pictures, four vectors, both vector filters, interlaced macroblocks, scaling flags ignored; YUV420_8, with alpha YUVA420_8 |
| flv | screen_video | every | versions 1 and 2: blocks that change, rows of blocks, palettes, compression that goes on from the key picture's block or another; BGR_24 |
| flv | pcm_audio | every | 8 and 16-bit, A-law and mu-law, 1 and 2 channels, via audiolib |
| flv | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC and HE-AAC v2 via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; sound format 10 and 'mp4a' |
| flv | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; sound formats 2 and 14, and '.mp3' (Enhanced RTMP) |
| flv | opus | patented | RFC 6716 SILK, CELT and hybrid via audiolib, mapping families 0, 1 and 255 (RFC 7845); 'Opus' (Enhanced RTMP), the pre-skip applied |
| flv | flac | every | RFC 9639 via audiolib: 4 to 32-bit, 1 to 8 channels, every subframe type, frame CRCs; 'fLaC' (Enhanced RTMP) |
| flv | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; 'ac-3' (Enhanced RTMP) |
| flv | eac3 | every | Enhanced AC-3 via audiolib: 32, 44.1 and 48 kHz, dependent substreams for 7.1; 'ec-3' (Enhanced RTMP) |
| flv | adpcm | every | Flash ADPCM via audiolib: codes of 2 to 5 bits, mono and stereo; sound format 1 |
| flv | speex | every | Speex via audiolib: narrow, wide and ultra-wide band, mono and stereo, variable bit rate and silence; sound format 11 |
| flv | nellymoser | every | Nellymoser Asao via audiolib: 5.5 to 44.1 kHz, one channel |
| rcv | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| asf | mjpeg | every | baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only) |
| asf | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| asf | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| asf | ms_mpeg4_v2 | every | I and P pictures, slices ('MP42', 'DIV2'); YUV420_8 |
| asf | ms_mpeg4_v3 | every | I and P pictures, slices, alternating rounding (DivX 3: 'DIV3' to 'DIV6', 'MP43', 'COL1' and others); YUV420_8 |
| asf | wmv1 | every | Windows Media Video 7 ('WMV1'): I and P pictures; YUV420_8 |
| asf | wmv2 | every | Windows Media Video 8 ('WMV2'): I and P pictures, both kinds of intra pictures, vectors in quarter samples, transforms of parts of blocks; YUV420_8 |
| asf | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| asf | pcm_audio | every | WAVEFORMATEX PCM (unsigned 8-bit, signed 16 to 32-bit) and IEEE float, A-law and mu-law (ITU-T G.711), and WAVE_FORMAT_EXTENSIBLE with its channel mask, via audiolib |
| asf | aac | patented | AAC-LC, Main, SSR, LTP, HE-AAC and HE-AAC v2 via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; format tags 0x00FF (raw blocks), 0x1600 (ADTS) and their like |
| asf | mp3 | every | MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; format tag 0x0055, chunks cut anywhere |
| asf | mp2 | every | MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; format tag 0x0050, chunks cut anywhere |
| asf | ac3 | every | AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; format tag 0x2000 |
| asf | adpcm | every | ADPCM with 4-bit codes via audiolib: Microsoft (format tag 0x0002, mono and stereo) and IMA (0x0011) |
| asf | wma | every | Windows Media Audio 1 and 2 via audiolib: 8 to 48 kHz, mono and stereo; format tags 0x0160 and 0x0161 |
| asf | wma_pro | patented | Windows Media Audio 9 and 10 Professional via audiolib: 16 and 24 bits, 1 to 8 channels; format tag 0x0162 |
| asf | wma_lossless | patented | Windows Media Audio 9 Lossless via audiolib: 16 and 24 bits; format tag 0x0163 |
| asf | wma_voice | patented | Windows Media Audio 9 Voice via audiolib: speech, one channel; format tag 0x000A |
| mxf | raw_video | every | SMPTE ST 384, 8 bits: 4:2:0 in planes, UYVY, YUY2, RGB with or without transparency, and gray, whole pictures or fields one after the other |
| mxf | ffv1 | every | RFC 9043 versions 0, 1 and 3 (micro_version 4 and later), 8 to 16 bits: YCbCr of any chroma subsampling, gray and RGB (JPEG 2000 RCT), with or without alpha, as planar formats of 8 or 16 bits; Golomb-Rice and both range coder transition tables, coded initial states, slices with or without CRCs, key and dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1' in Matroska |
| mxf | avc | patented | Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices, slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices, long-term references, all views of the Multiview High and Stereo High profiles, all layers of the Scalable Baseline and Scalable High profiles, frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420, YUV422 and YUV444 of 8 or 16 bits, cropped as signalled |
| mxf | mpeg2_video | every | ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables, loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused |
| mxf | mpeg4_part2 | every | Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures, four vectors, quarter-sample and global motion, both quantization methods, video packets, data partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8 |
| mxf | vc1 | patented | VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8 |
| mxf | prores | patented | 422 Proxy, LT, 422 and HQ ('apco', 'apcs', 'apcn', 'apch'): YUV422_16 with 10 bits; 4444 and 4444 XQ ('ap4h', 'ap4x'): YUV444_16 with 12 bits; progressive and interlaced; transparency of 8 and 16 bits, with 16 bits YUVA444_16 with 16 bits |
| mxf | vc3 | patented | DNxHD and DNxHR ('AVdn', 'AVdh'): every compression ID of SMPTE ST 2019-1 (1235 to 1274), progressive, fields and macroblocks of both kinds, constant and variable size; 4:2:2 and 4:2:0 of 8, 10 and 12 bits, 4:4:4 and RGB of 10 and 12 bits, transparency |
| mxf | pcm_audio | every | SMPTE ST 382, 16 to 32-bit, 1 to 8 channels, A-law, and the AES3 elements of type D-10 (ST 331), via audiolib |

### On the graphics card

| Codec | Support | Profile |
|---|---|---|
| vp9 | implemented_unverified | profiles 0 and 2; written from the interface's specification and not tested, for want of a card that decodes VP9 through Vulkan |
| avc | verified | Constrained Baseline, Main, High and High 10 profiles without slice groups, 4:2:0, 8 and 10 bits, progressive and interlaced, as far as the card goes |

### Features

| Feature | Support |
|---|---|
| packet_reading | verified |
| packet_seeking | verified |
| frame_seeking | verified |
| thumbnails | verified |
| rgba_rendering | verified |
| synchronous_playback | verified |
| asynchronous_playback | verified |
| subtitle_cues | verified |
| styled_subtitles | verified |
| picture_subtitles | verified |
| subtitle_drawing | verified |
| audio_packets | verified |
| audio_decoding | verified |
| fragmented_mp4 | verified |
| parallel_decoding | verified |
| card_decoding | verified |
| card_rendering | verified |
| card_images | verified |
| card_encoding | verified |
| writing | verified |
| encoding | verified |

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
any other size are `Malformed`. Raw video reaches the decoder through containers (Y4M, AVI) or directly
through `Videolib.Packets.Create`.

### AVI (M4)

- RIFF `AVI ` with `hdrl` (`avih`, one `strl` per stream with `strh`, `strf`, optional `strn`, `vprp`, `indx`),
  `LIST odml`, `LIST INFO` (tags, `INAM` as title), `JUNK`, `LIST movi` with optional `rec` lists, and RIFF
  `AVIX` extensions. Every chunk size is checked against its parent; odd sizes are followed by a pad byte.
- Indexes, in order of preference: OpenDML super and standard indexes; `idx1` (offsets from the `movi`
  identifier or absolute, whichever names the first chunk; refused when RIFF `AVIX` follows); a bounded lazy
  scan of the movi lists. A defective index (entry outside the movi list, decreasing offsets, a standard index
  reached twice, a field index, an unknown index type) is abandoned with a diagnostic for the scan. Each
  packet's own chunk header must name its stream and size.
- Streams: `vids` (raw DIB `BI_RGB` 24/32-bit bottom-up or top-down, `YUY2`, `I420`, `YV12`, `Y800`, `MJPG`,
  AVC; other FourCCs are inspected and mapped to a codec name but not decoded), `auds` (WAVEFORMATEX and
  WAVE_FORMAT_EXTENSIBLE; packets delivered on selection, decoding by M22), `txts` (inspected only).
- Time: `dwScale / dwRate` seconds per tick from `dwStart`; a zero-length video chunk is a dropped frame that
  advances time. Audio chunks of streams with `dwSampleSize > 0` last `size / dwSampleSize` ticks.
  `vprp` gives the sample aspect ratio and field count.
- Packets of more than `Max_Packet_Bytes`, index entries beyond `Max_Index_Entries` and scans beyond the work
  limit are `Over_Limit`. Files beyond 4 GiB are read through 64-bit offsets without loading the file.
- Not supported: palettised or 16-bit DIBs (`Unsupported_Feature`), palette-change chunks (ignored).

### MJPEG (M4)

- One JPEG picture per packet, decoded by jpeglib after a bounded marker walk. Baseline, extended and
  progressive (and jpeglib's other processes) up to 12 bits.
- Gray and YCbCr 4:4:4, 4:2:2 and 4:2:0 are delivered natively (8-bit, or 16-bit little-endian for 9 to 12
  bits), marked full-range BT.601 with centred chroma (JFIF); other samplings are converted to RGB by jpeglib.
- A sequential Huffman picture without DHT gets the T.81 Annex K.3 tables (the MJPEG convention); a
  progressive or lossless picture without tables is `Unsupported_Feature` (`Jpeg_Missing_Huffman_Tables`).
- Field pairs (AVI1 polarity 1 or 2, or two pictures in a packet), DNL-defined heights, a size other than the
  track's and a format change mid-stream are `Unsupported_Feature`; CMYK/YCCK and precisions over 12 bits are
  refused. A truncated picture is `Truncated`.

### GIF (M5)

- GIF87a and GIF89a: global and local colour tables, interlaced images, transparency, disposal 0 to 3, partial
  and overlapping images. giflib composes every frame to the whole logical screen as straight `RGBA_32`, after
  the image is drawn and before its disposal. The canvas starts (and disposal 2 restores) to the background
  colour when the global table holds the background index, otherwise transparent black.
- One video track in centiseconds; a frame's duration is its delay. Zero delays are kept and reported
  (`Gif_Zero_Delay`). Repetition (NETSCAPE2.0, ANIMEXTS1.0) is reported in `Media_Info.Repetition`; readers
  never repeat. Comments become `comment` tags within `Max_Metadata_Bytes`.
- Sync points are the first frame and full, opaque frames without disposal 3; seeking needs a seekable source
  and lands on one. Forward-only sources are read sequentially.
- Bounds: the logical screen within `Max_Side` and `Max_Frame_Pixels`, frames within `Max_Packet_Bytes`, the
  frame index within `Max_Index_Entries`, giflib's storage reserved from the session. Truncated streams give
  the complete frames, then `Truncated`.
- Not supported: plain text extensions are not rendered (`Gif_Plain_Text_Not_Rendered`); application
  extensions other than the repetition count are skipped, never interpreted; violations giflib's strict mode
  reports (reserved disposal values, images outside the screen) are `Malformed`.

### Matroska and WebM (M6)

- EBML (RFC 8794): element IDs of 1 to 4 bytes and sizes of 1 to 8 bytes, checked against their parent; the
  EBML header (EBMLReadVersion 1, DocTypeReadVersion 1 to 4, MaxIDLength at most 4, MaxSizeLength at most 8)
  and DocType `matroska` or `webm`. Unknown sizes are accepted only for the Segment and Clusters; an
  unknown-size Cluster ends at the next Segment-level or top-level element. Nesting is bounded by
  `Max_Parse_Depth`. A CRC-32 first child is verified for Segment metadata within `Max_Metadata_Bytes` and for
  Clusters within `Max_Packet_Bytes` (`Integrity_Error`, `Ebml_Crc_Mismatch`).
- Segment (RFC 9559): Info (TimestampScale, Duration, Title), Tracks, Tags (file and track targets; nested
  SimpleTags are not reported), Chapters (top-level atoms of each edition), Attachments (described, never
  read) and Cues, before the first Cluster or reached through the SeekHead (seekable sources), each element
  kind once, SeekHead cycles and invalid entries ignored (`Mkv_Seek_Invalid`).
- Tracks: video (pixel size, display size or aspect ratio, crop, interlacing, alpha mode, Colour element),
  audio (rate, channels, bit depth, CodecDelay) and subtitles; CodecPrivate within `Max_Metadata_Field`.
- Clusters: SimpleBlock and BlockGroup (BlockDuration, ReferenceBlock), signed 16-bit relative timestamps,
  no lacing, Xiph, fixed-size and EBML lacing with every size checked against the block. Times are
  nanoseconds: (Cluster Timestamp + relative) x TimestampScale; laced frames after the first are timed with
  DefaultDuration, else unknown. DTS equals PTS for raw, MJPEG, FFV1, audio and subtitle tracks.
- Seeking uses Cues after checking that the cue leads to a key block of the track, else a bounded lazy scan
  of key blocks (`Max_Seek_Scan_Bytes`, `Max_Index_Entries`). Forward-only sources are read sequentially;
  metadata after the first Cluster is then not fetched.
- Content encodings: header stripping of frames is applied; zlib, bzlib, lzo and other scopes are
  `Unsupported_Feature` (`Mkv_Content_Encoding_Unsupported`); encryption is `Protected_Content`
  (`Mkv_Encrypted`). Tracks so marked deliver no packets.
- Codecs: `V_UNCOMPRESSED` (ColourSpace I420, IYUV, YV12, YUY2, Y800, GREY), `V_MJPEG`, `V_VP8` (M12), `V_VP9`
  (M15) and FFV1 as `V_FFV1` or `V_MS/VFW/FOURCC` 'FFV1' (M11) decode, AVC (M13), and MPEG-4 Part 2, H.263 and Microsoft
  MPEG-4 as `V_MPEG4/ISO/SP`, `V_MPEG4/ISO/ASP`, `V_MPEG4/MS/V3` or by their Windows header (M23), and MPEG-1 and
  MPEG-2 video as `V_MPEG1` and `V_MPEG2` (M14), Theora as `V_THEORA` and VP3, VP6 and Screen Video by their Windows
  header (M28). AV1 and HEVC are mapped and their packets delivered, without claiming decode; unknown CodecIDs are `Unsupported_Codec`
  (`Mkv_Unknown_Codec`).
- WebM: only VP8, VP9, AV1, Vorbis, Opus and WebVTT tracks; another codec, content compression or
  Attachments are a violation (`Mkv_Webm_Violation`): the track is refused, attachments are ignored.

### MP4 and QuickTime (M7)

- ISO base media file format box structure (`ftyp` brands; no `ftyp` or brand `qt  ` is QuickTime): 32-bit,
  64-bit (`size` 1) and to-the-end (`size` 0) sizes, `uuid` boxes, the QuickTime four-byte terminator; every
  box checked against its parent, nesting bounded by `Max_Parse_Depth`. One `moov`, before or after the media
  data; `free`, `skip`, `wide` and unknown boxes skipped. On a forward-only source the movie box must come
  first (`Not_Seekable` otherwise).
- Movie and track headers versions 0 and 1 (all-ones durations are unknown), track enabled flag, display size,
  `mdhd` language, handlers `vide`, `soun`, `text`, `sbtl`, `subt`; other handlers are reported as other tracks
  without packets.
- Sample tables: `stts`, `ctts` (version 1 signed; version 0 signed in QuickTime, unsigned in MP4), `stss`
  (absent: every sample is a sync sample), `stsc`, `stsz` and `stz2` (4, 8 and 16-bit), `stco` and `co64`. The
  tables are read through 4 KiB windows, never loaded whole; their counts, order and coverage are checked
  (`Mp4_Bad_Sample_Table`, the track becomes `Malformed`), and every sample must lie inside a media data box
  (`Mp4_Sample_Outside_Mdat`). Packets of all selected tracks come in file order with exact PTS, DTS,
  duration, sync flag, offset and sample index.
- Edit lists (`elst` versions 0 and 1): leading empty edits followed by one media edit at rate 1 shift the
  track's times and set its start and duration; any other edit list is `Unsupported_Feature`
  (`Mp4_Unsupported_Edit`).
- Orientation: the track matrix composed with the movie matrix, the eight rotations and mirrorings; any other
  matrix is noted (`Mp4_Bad_Matrix`) and not applied. `pasp` aspect ratio, `colr` (`nclx`, `nclc`) and `vpcC`
  colour, `fiel` field order.
- Sample entries: `raw ` 24-bit RGB (QuickTime), `jpeg` and `mp4v`/`mp4a` with an `esds` object type (MP4RA)
  mapped to codecs; `vp08` and `vp09` with `vpcC` (VP codec ISO media binding 1.0); `avc1`, `avc3`, `hvc1`,
  `hev1` (`avcC`/`hvcC` kept as codec configuration, NAL length sizes 1, 2 and 4 as packet framing), `av01`;
  QuickTime sound descriptions versions 0, 1 and 2, MP4 sound entries; `tx3g`, `text`, `wvtt`, `stpp`, `c608`
  and `c708` subtitles (M31).
- Decoded: MJPEG, VP8 and VP9 in MP4; raw RGB and MJPEG in QuickTime; AVC (M13) in
  both. Other codecs deliver packets without a
  decode claim.
- Movie fragments (M17): `mvex` with `trex` and `mehd`, then `moof` with `mfhd`, `traf`, `tfhd`, `tfdt` and
  `trun` (versions 0 and 1, every defined flag). Sample durations, sizes and flags come from the run, else the
  `tfhd` defaults, else `trex`; `first-sample-flags` replace the first sample's; a sample is a sync sample when
  `sample_is_non_sync_sample` is clear. The base data offset is the explicit one, else the `moof` with
  `default-base-is-moof`, else the `moof` for the first track fragment and the end of the previous track
  fragment's data for the others; a run without `data_offset` continues the previous one. Decode times start
  at `tfdt`, else continue the track. Fragment samples follow a track's sample-table samples, in file order
  across all tracks, with exact PTS (signed composition offsets of version 1 runs), DTS, duration, sync flag,
  offset and sample index; every sample must lie inside a media data box of the file
  (`Mp4_Sample_Outside_Mdat`). Seekable sources scan every `moof` at open (bounded by Max_Index_Entries and the
  work budget), so packet counts are known and seeking reaches any sync sample, parsing only the fragments that
  straddle the target. A `sidx` is checked against the fragments (`Mp4_Bad_Segment_Index` warning on any
  disagreement) and never relied on; `mfra` and sample groups (`sgpd`, `sbgp`) change nothing. Forward-only
  sources deliver fragment by fragment, counts unknown; fragment data before its `moof` is `Unsupported_Feature`
  there. Refused: a `moof` before the movie box or without `mvex`, a track fragment without `trex` defaults, of
  an unknown track, without one `tfhd`, with samples and `duration-is-empty`, a missing `mfhd`, a sample
  description index beyond the descriptions, runs beyond their box, offsets and times out of range (all
  `Malformed`, `Mp4_Bad_Fragment`; delivery ends at the damaged fragment); undefined `tfhd` or `trun` flags and
  `trun` versions above 1 (`Unsupported_Feature`, `Mp4_Fragmented`); encrypted fragment samples (`senc`,
  `saiz`, `saio`: the track becomes `Protected_Content`); a sample description other than the first
  (`Unsupported_Feature`, `Mp4_Unsupported_Sample_Entry`).
- Movie headers that QuickTime compressed with zlib (`cmov`) are unpacked, within `Max_Metadata_Bytes`.
- Not supported: movie headers compressed in another way, data in other files (`Mp4_External_Reference`), more than
  one sample description in use, protected entries (`encv`, `enca`, `sinf`: `Protected_Content`), DASH and HLS
  manifests.
- Evidence: hand-written files covering each table form and each fragment rule (forward-only and seekable,
  every base and default rule, the refusals above, seeks with a verified and a wrong `sidx`), and the 39
  published ISO BMFF files of the MPEG file format conformance framework, whose delivered samples match the
  framework's reference box dumps, the seven fragmented ones included with every `tfra` entry cross-checked
  (fetched at test time, docs/TESTING.md).

### RGBA rendering (M8)

- Every native format renders to straight RGBA (`Imagelib.Image`): gray, planar YCbCr 4:2:0, 4:2:2 and 4:4:4
  at 8 to 16 bits, planar GBR, packed RGB/BGR with or without padding or alpha, and YUYV.
- YCbCr to RGB with BT.601 (and BT.470BG), BT.709, BT.2020 non-constant luminance, FCC and SMPTE 240M
  coefficients, YCgCo and identity, in limited or full range; coefficients rounded once to 16 fractional bits,
  results rounded half up and clamped. Unsignalled range and matrix fall back to limited range and BT.601
  (576 lines or fewer) or BT.709, reported as assumed; an explicit unconverted matrix (BT.2020 constant
  luminance, reserved codes) is `Unsupported_Feature`.
- Chroma is interpolated linearly at the signalled H.273 chroma location (type 0 when unsignalled), or
  replicated on request; odd sizes are exact.
- Crop to the visible rectangle, the eight orthogonal orientations, sample aspect correction, fitting into a
  box without enlargement unless asked, and exact sizes (scaling by `Imagelib.Scale`). Caller buffers with any
  sufficient stride.
- High dynamic range (M25): PQ and HLG are tone mapped to 8-bit sRGB with BT.709 primaries, the reference white of 203
  cd/m2 becoming white. The curve is that of Report ITU-R BT.2390 §5.4.1 from the content's peak: MaxCLL, else the
  mastering display's maximum, else 1000 cd/m2 (always 1000 for HLG). A channel differs by at most one of 255 from the
  formulas. `Render_HDR` always reports it; a caller may refuse HDR or take the code values. `Render_Deep` gives 16
  bits a channel (`RGBA_64`) without a tone curve.
- Light metadata: `mdcv`, `clli`, `SmDm` and `CoLL` of MP4, the Colour element of Matroska and WebM, and the messages
  of H.264 (mastering display, content light level, preferred transfer).
- Not converted: the transfer and primaries of standard range pictures; HDR10+ and Dolby Vision metadata is ignored;
  interlaced pictures are rendered with
  their fields interleaved and a warning, or refused on request, unless a filter deinterlaced them.

### Filters (M26)

- `Videolib.Filters` works on every planar and packed frame format the decoders give, at 8 to 16 bits: deinterlacing by
  one field, blending or adaptively, at the frame or field rate; film from 2:3 pulldown; crop, scale (bilinear, bicubic,
  Lanczos), rotate, mirror; brightness, contrast, saturation, gamma; sharpen, blur, denoise; overlay, fade; frame rate.
- Players and thumbnails deinterlace by default. The field order comes from H.264, MPEG-2 and MPEG-4 pictures, else from
  the `fiel` box of MP4 and QuickTime or Matroska's `FieldOrder`, else the upper field is taken as first.
- Not done: motion-compensated deinterlacing or frame rates (new pictures repeat old ones), and 2:2 or other patterns
  than 2:3.

### Frame seeking and thumbnails (M9)

- Frame-exact seeking (`Exact_At_Or_After`, `Nearest_Frame`) and the sync-point modes over every verified
  container and binding: YUV4MPEG2, AVI (index, OpenDML index, or a verified lazy scan when the index is
  missing or malformed), GIF (replay from the last full-canvas frame) and Matroska/WebM (validated cues, or a
  lazy key-block index). Pre-roll is bounded per call; non-seekable input refuses seeks and backward steps.
- Forward and backward frame steps with a tracked position; frames delivered after a seek are never from
  an earlier generation; delayed frames are drained at the end of the stream.
- Thumbnails of the first frame, a time or a fraction of the declared duration (YUV4MPEG2 declares none),
  rendered and scaled by `Videolib.Rendering`, with the actual frame time or an explicit unknown time.

### Playback (M10)

- `Videolib.Playback` plays every verified video binding of the table above: synchronous on the caller's thread or with one worker task, with identical frames.
- Exact rational scheduling on an injectable monotonic clock, variable frame rates, gaps, rates from 1/4 to
  4, pause, seek, paused steps in both directions, video track switching, explicit looping (also as a GIF
  signals it), optional late display drop, discontinuity handling, bounded events.
- Video only by default: audio tracks are reported (Audio_Not_Decoded) until the caller selects one (M16, M22). Frames
  without timestamps are scheduled only with a caller-given fallback rate.

### IVF and VP8 (M12)

- IVF: the 32-byte little-endian DKIF header (version 0; a header length of 32 or more, the rest skipped),
  FourCC `VP80` or `VP90` (M15; another FourCC leaves the track `Unsupported_Codec` with an
  `Ivf_Bad_Header` warning), size, rate, scale and frame count (0: unknown). The time base is scale /
  rate seconds; each frame's 64-bit timestamp is its PTS and DTS and must be below 2^63 (`Malformed`). Other
  versions are `Unsupported_Feature`; a cut header or frame is `Truncated`. Key frames are indexed lazily for
  seeking (`Max_Seek_Scan_Bytes`, `Max_Seek_Scan_Packets`, `Max_Index_Entries`); forward-only sources are
  read sequentially.
- VP8 (RFC 6386) in IVF, WebM and Matroska: bitstream versions 0 to 3 (six-tap or bilinear interpolation,
  full-pixel chroma for version 3, normal or simple loop filter), key and inter frames, every intra mode,
  motion vectors with split partitions, last, golden and altref references with sign bias, refresh and copy,
  hidden frames (decoded, not emitted), segmentation, loop filter deltas and sharpness, 1 to 8 token
  partitions, coefficient probability updates with and without persistence, skipped macroblocks, and
  dimension changes at key frames (warning `Codec_Dimension_Change`).
- Output: `YUV420_8` cropped to the frame size, with the packet's time and key flag; BT.601 limited range
  unless the container signals colour. The key frame's upscaling hints are not applied. Reserved colour
  space 1 and versions 4 to 7 are `Unsupported_Profile`; an inter frame without a decoded key frame is
  `Malformed` (`Codec_Missing_Reference`), and the decoder recovers at the next key frame after `Reset`.
- Bounds: `Max_Side` and `Max_Frame_Pixels` per key frame, `Max_Reference_Frames` at least 3, the four
  picture buffers and the mode grid charged to the session, work charged per macroblock row (so cancellation
  is seen within a row).
- Evidence: the 61 streams of the WebM project's vp80-00 to vp80-05 test vectors decode to their MD5 frame
  digests (fetched at test time, docs/TESTING.md), and synthetic streams with independently computed pictures
  cover references, hidden frames, versions, times and seeking in all three containers.

### AVC / H.264 (M13)

- Only with `MEDIA_PATENTED_FORMATS=enabled`; without it AVC media are refused with
  `Unsupported_Codec`. No patent licence comes with it: see docs/CODEC_REVIEW.md.
- Video of the Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 Predictive and CAVLC 4:4:4 Intra
  profiles: I, P, B, SP and SI slices, several slices per picture, data partitions, CAVLC and CABAC, every intra and inter prediction mode, weighted and direct prediction, 4x4 and
  8x8 transforms, scaling matrices, picture order types 0 to 2, short- and long-term references, list reordering,
  frame number gaps, deblocking, cropping, colour and aspect from the VUI, parameter sets that change in the stream.
- 8 to 14 bits, as gray (4:0:0), 4:2:0, 4:2:2 or 4:4:4, the last also with its three planes coded apart. Frames have
  the formats `Gray_8`, `YUV420_8`, `YUV422_8` and `YUV444_8`, and above 8 bits the `_16` ones with their `Bit_Depth`.
  When luma and chroma have different depths, the frame has the deeper one and the other samples are shifted up to it.
- RGB video is 4:4:4 with the identity matrix (planes G, B, R), which rendering and thumbnails draw as RGB.
- Lossless coding (transform bypass), in every chroma format and depth.
- Progressive and interlaced: field pictures, frame pictures and macroblock-adaptive frames, also mixed. Both fields of a
  frame leave as one frame with alternating rows, and `Interlaced` says that a part of it was coded as fields. `Videolib.Filters`
  deinterlaces.
- In MP4 and QuickTime (`avc1`, `avc3`), Matroska and AVI, with length prefixes or start codes. Frames leave in
  presentation order.
- Slice groups of all seven map types (flexible macroblock ordering), and in the Baseline and Extended profiles slices
  in any order. Redundant slices are skipped; they do not stand in for lost ones.
- A slice whose data partition B or C is missing ends the decode with `Malformed`: nothing is concealed.
- 3D video (Multiview High and Stereo High, up to 16 views): decoders give the base view, and all views when asked
  (`Videolib.Layers`). Playback, thumbnails and conversion use the base view. Views must be in the track of the base view
  or, in transport streams, in a stream beside it; a second track of an MP4 file and the interleaved files of Blu-ray 3D
  discs are not joined to it. Depth maps, views coded only with them, and the MFC High profile are not decoded.
- Scalable video (Scalable Baseline and Scalable High, 8-bit 4:2:0): spatial, quality and temporal layers. The highest
  one is given unless `Videolib.Layers` names a lower one. The size that a track is described with is that of the base layer;
  each frame has its own. After the loss of a picture that others of its layer need, the layer pauses until its next key
  picture, or a lower layer that begins anew takes its place.
- The graphics card decodes only the base view or layer.
- The ITU publishes no stream with data partitions or SI slices. These rest on streams made with its reference encoder,
  see docs/CONFORMANCE.md. This is no claim of conformance to a full profile.

### VP9 (M15, M25)

- VP9 (VP9 Bitstream and Decoding Process Specification v0.7) in IVF, WebM, Matroska and MP4, profile 0
  (8-bit 4:2:0) and since M25 profiles 1 to 3 (4:2:2, 4:4:0, 4:4:4 and RGB, 10 and 12 bits): key, inter and intra-only frames; superframes (Annex B), hidden frames and `show_existing_frame`;
  the eight reference slots with sign bias, single and compound prediction, references scaled from half to
  sixteen times the frame size, the four interpolation filters; every partition, block and transform size,
  DCT, ADST and lossless Walsh-Hadamard transforms, transform size selection; segmentation (tree and
  temporal prediction, quantizer, loop filter, reference and skip features); loop filter levels, sharpness
  and deltas; tile columns and rows; the four probability contexts with forward updates, backward
  adaptation, reset and refresh; frame size changes on any frame (warning `Codec_Dimension_Change`).
- Output: planar pictures of the stream's chroma format, `YUV420_8` in profile 0 and 16-bit samples for 10 and 12
  bits, cropped to the frame size; colour space and range from the bitstream (BT.601, BT.709,
  SMPTE 170M, SMPTE 240M, BT.2020, limited or full range) unless the container signals colour. A packet presents
  at most one picture, the last shown frame of its superframe, with the packet's time; a shown existing frame
  is not a key frame. The render size is not applied.
- Refused: sRGB in profiles 0 and 2, 4:2:0 in profiles 1 and 3, a reserved bit, a bad
  frame marker or sync code, a set marker bit, an empty compressed header, a tile or superframe frame larger
  than its chunk, more than 64 tile columns, no reference within the scaling range, and a skip segment
  feature on blocks below 8x8 are `Malformed` (`Codec_Bad_Bitstream`); an inter frame or
  `show_existing_frame` naming an empty slot is `Malformed` (`Codec_Missing_Reference`), recovered at the next
  key frame after `Reset`.
- Bounds: `Max_Side` and `Max_Frame_Pixels` per frame, `Max_Reference_Frames` at least 8, the nine picture
  buffers (to whole 64x64 superblocks) and the block state charged to the session, work charged per
  superblock row decoded and filtered.
- Evidence: the 304 vp90-2 streams of the libvpx test data and its 11 vp91-2, vp92-2 and vp93-2 streams
  decode to their MD5 frame digests, on every worker count, and its 21
  invalid streams end with a status (fetched at test time, docs/TESTING.md); playback and exact seeking in all
  three containers match the same digests.

### FFV1 (M11, M27)

- FFV1 (RFC 9043) versions 0, 1 and 3 (micro_version 4 and later) in Matroska, AVI, MP4 and QuickTime, 8 to 16 bits a
  sample: YCbCr of any chroma subsampling up to one sample for 16 columns or rows, and gray (`colorspace_type` 0), and
  RGB through the JPEG 2000 RCT (`colorspace_type` 1), each with or without an alpha plane; Golomb-Rice
  (`coder_type` 0) and the range coder with the default (1) or a coded (2) state transition table; small and
  large context models, any number of quantization table sets, coded initial states; the slice raster with
  per-slice CRCs and `error_status` when `ec` is set; key frames and the dependent frames that continue their
  context state. The configuration record of version 3 comes from `V_FFV1` CodecPrivate, after the BITMAPINFOHEADER of
  AVI and of `V_MS/VFW/FOURCC` 'FFV1', or from the `glbl` box of MP4 and QuickTime; versions 0 and 1 have their
  parameters in the key frames.
- Output: planar formats, exact (FFV1 is lossless): `Gray_8`, `YUV420_8`, `YUV422_8`, `YUV440_8`, `YUV444_8`, `YUV411_8`,
  `YUV410_8`, `GBR_8`, those with alpha (`Gray_Alpha_8`, `YUVA420_8`, `YUVA422_8`, `YUVA444_8`, `GBRA_8`), and their
  16-bit forms above 8 bits. A subsampling without a format of its own comes in the next finer one with repeated chroma
  samples (docs/SPECIFICATION.md). Colour comes from the container, as FFV1 does not signal it. A slice starting between
  two chroma samples (an odd luma position in a subsampled direction) codes the chroma column or row its neighbour codes
  too; one that no slice codes repeats its neighbour.
- Refused, `Unsupported_Profile`: version 2, which was never finished, and version 4, which is not published as a
  standard yet; micro_version below 4; fewer than 8 or more than 16 bits a sample; `colorspace_type` above 1. `Malformed`
  (`Codec_Bad_Configuration`): `coder_type` above 2, RGB with chroma subsampling, no or more than eight table
  sets, table runs past 128 entries, more than 32768 contexts, `ec` or `intra` above 1, more slices than
  pixels. A record CRC mismatch is `Integrity_Error`. In frames: a slice CRC mismatch is `Integrity_Error`
  (`Codec_Checksum_Mismatch`); a nonzero `error_status`, a `slice_size` past the frame start, overlapping or
  missing slices, a slice outside the raster, a non-key slice that differs from its key slice, contexts beyond
  the context count, nonzero Golomb padding and content beyond a slice are `Malformed`
  (`Codec_Bad_Bitstream`); a non-key frame without its key frame is `Malformed` (`Codec_Missing_Reference`),
  recovered at the next key frame.
- Bounds: `Max_Side` and `Max_Frame_Pixels` per frame, `Max_Metadata_Field` for the record; the planes, the
  initial states and every slice's context state charged to the session; work charged per decoded line and per
  coded initial-state context.
- Evidence: 11 files of an offline FFmpeg oracle (owner decision, tests/fixtures/MANIFEST.md) covering every
  layout and entropy mode, 1 to 9 slices, CRCs, two-pass initial states and key intervals up to 4, decode to the
  generator's exact samples; seeking in every mode and playback sessions present the same samples; four
  refused files and 30 encoded invalid records fail as listed above.

### Subtitles and audio packets (M16)

- Subtitle cues from SRT and WebVTT files (UTF-8; CR, LF and CRLF line ends; identifiers, settings kept
  as inert text, NOTE, STYLE and REGION blocks recognised and not applied) and from Matroska and WebM
  `S_TEXT/UTF8` and `S_TEXT/WEBVTT` tracks (BlockDuration end times; WebVTT settings and identifier from
  BlockAdditional 1). Markup stripped, kept or refused by policy; cue lookup in overlap order; playback
  follows the active cues through seeks, track changes and discontinuities.
- The words of every other text track since M31 (next section). Pictures have no cues: `Unsupported_Codec`.
- Audio packets of a selected track delivered by playback (Matroska, WebM, AVI) with exact times, the codec
  configuration, flush and timing generations, backpressure and a caller-driven audio clock with stall and
  fallback policies. No audio device is used; decoding is M22's.

### Compatibility closure (M17)

- Fragmented MP4: see the MP4 section above.
- Every required binding of IMPLEMENTATION_PLAN.md §3.2 is verified and has an independent sample: the libvpx test vectors (IVF VP8 and VP9, fetched at
  test time), the FFV1 offline oracle (FFV1 in Matroska, AVI, MP4 and QuickTime) and 20 interoperability samples written offline by
  FFmpeg 6.1.1 from this project's frames (tests/fixtures/interop/): raw video in YUV4MPEG2 (4:2:0, mono),
  AVI (BGR 24-bit, YUY2), Matroska and QuickTime (RGB 24-bit); MJPEG in AVI, Matroska, MP4 (`mp4v` with the
  JPEG object type) and QuickTime; GIF; VP8 in Matroska and WebM; lossless VP9 in Matroska, WebM and MP4; AVC in
  AVI, Matroska, MP4 and QuickTime.
  Lossless samples decode exactly to their source, MJPEG within 38 dB PSNR per plane, VP8 and AVC exactly to
  FFmpeg's own decoder.
- Every verified binding of the table above has such a sample except VP8 in MP4, which FFmpeg cannot write and
  for which no independent sample with clear terms is known: it stays verified by this project's generated
  files and the M7-04 golden digests only. The formats of M14, M23 and M24 have theirs in tests/fixtures/coded/ (H.263 in MP4 as a
  3GP file); Microsoft's first MPEG-4, which no encoder writes any more, has a fetched AVI file, whose pictures the
  tests put into Matroska and QuickTime. MPEG audio Layer I in Matroska has none either, because FFmpeg has no
  encoder for it: generated frames check the container (M22-01), and audiolib checks its decoder against the ISO
  Layer I streams.

### MPEG streams (M24)

- Transport streams have packets of 188, 192 (Blu-ray, camcorders) or 204 bytes and may start anywhere in a packet.
  Every program's streams are tracks; the first playable video track is chosen by default. Tables may change: a
  stream of the same kind that moves to another identifier goes on as the same track.
- Program streams are MPEG-1 or MPEG-2 packs, DVD's VOB files included, with or without a stream map. Files of H.264,
  MPEG-1 or MPEG-2 pictures without a container get their times from the stream's picture rate.
- Times start at zero with the first picture or sound. A clock that wraps or jumps goes on without a gap; clocks are
  followed for about 26 hours without a break.
- There is no index: duration comes from the times at the end of the file, and a seek halves the file until it is
  near and goes on from a key picture. Forward-only sources play from the start.
- Lost or damaged data drops the pictures it touches; decoding goes on at the next access point, the reader warns
  (`Mpeg_Packets_Lost`, `Mpeg_Bad_Unit`, `Mpeg_Sync_Lost`), and `Decoders.Damaged_Pictures` counts.
- Scrambled streams are `Protected_Content` (`Mpeg_Scrambled`). H.264 that never sends a key picture but refreshes
  piece by piece has no point to start at and gives no picture.
- Sound: MP1, MP2, MP3, AAC in ADTS and (transport streams) LATM, AC-3, Enhanced AC-3, DTS with its extensions,
  Dolby TrueHD (Blu-ray, HD DVD) and the PCM of DVD and Blu-ray. A TrueHD track plays its channels, not the sound
  objects of Dolby Atmos, and the AC-3 frames beside it are passed over. A change of an AAC stream's configuration is
  not followed.
- The menus, chapters and title lists of discs (IFO files, the BDMV folder) are not read.

### Styled and picture subtitles (M31)

- Text with its looks (`styled_subtitles`): ASS and SSA files and Matroska tracks; SRT with `b`, `i`, `u`, `s` and `font`;
  WebVTT with position, line, size, alignment, vertical text, ruby, colours and its MP4 (`wvtt`) and both WebM layouts;
  TTML files and MP4 `stpp` tracks with styles and regions; `tx3g` and QuickTime `text`; CEA-608 and CEA-708 captions in
  SCC files, `c608` and `c708` tracks, and MPEG-2 and H.264 video in every container.
- Pictures (`picture_subtitles`): Blu-ray in `.sup`, Matroska and transport streams; DVD in Matroska, MP4, program streams
  and VobSub files; DVB (EN 300 743, 2 to 8-bit and progressive objects) in Matroska and transport streams.
- Drawing (`subtitle_drawing`): outlines, shadows, boxes, blur, rotation in space, shear, clips, karaoke, movement, fades,
  right-to-left text and joined Arabic letters, vertical text, fonts of the file, of folders or of the system. Pictures
  are exact at their own size and interpolated at others.
- Not done: letter shaping for the scripts of India and South-East Asia, ligatures, kerning and explicit direction
  characters; colour fonts (drawn in one colour); USF; bzip2 and LZO compressed Matroska tracks; DVB character objects
  and disparity; VobSub custom colours; window effects, borders and row locks of CEA-708; styles changing within a
  WebVTT cue; flashing. DVD subtitles in a bare program stream have no palette and are shown in greys.

### Audio decoding through audiolib (M22)

- `audio_decoding`: `Videolib.Audio` decodes an audio track's packets through audiolib (the owner's native Ada
  audio crate; owner decision 2026-12-26), and `Playback.Next_Audio_Samples` gives a session's decoded audio
  instead of its packets. Sound output stays the caller's.
- A Matroska `A_MS/ACM` track holds a WAVEFORMATEX, as AVI does, and decodes with every format tag that AVI has: PCM, IEEE
  float, A-law, mu-law, ADPCM, MP3, MP2, AC-3, DTS and AAC (M22-01).
- Codecs, as audiolib verifies them: PCM with A-law and mu-law (ITU-T G.711), FLAC (RFC 9639), Vorbis I, Opus (RFC 6716 SILK, CELT and hybrid,
  channel mapping families 0, 1 and 255), AAC with HE-AAC and xHE-AAC, AC-3, Enhanced AC-3, DTS and DTS-HD, Dolby TrueHD, MLP, ALAC, TTA, WavPack, Speex, AMR, MP3, MP2 and ADPCM (Microsoft, IMA in WAVE blocks and
  `ima4`). Bindings: the `pcm_audio`, `flac`, `opus`,
  `vorbis`, `aac`, `ac3`, `eac3`, `dts`, `alac`, `tta`, `wavpack`, `speex`, `amr_nb`, `amr_wb`, `mp3`, `mp2` and `adpcm` rows of the table above. Each has an independent sample written offline by FFmpeg 6.1.1, those of HE-AAC by FFmpeg 9.1 with libfdk-aac 2.0.2 (93 files in
  tests/fixtures/interop/audio/): PCM, FLAC, ALAC, TTA and WavPack decode exactly to the source signal, Opus and Vorbis within
  2**-14 of libopus 1.4 and libvorbis 1.3.7, with the same length, AAC, DTS and
  Microsoft and QuickTime ADPCM within 2**-14 of FFmpeg's decoders, and IMA ADPCM in WAVE blocks within 2**-8: FFmpeg
  multiplies where the IMA document shifts and adds.
- QuickTime counts `ima4` sound in single frames, other writers in packets; both are read (M22-01).
  AC-3 decoders each draw random noise for coefficients without bits, so those samples are compared by the root mean
  square difference, within 2**-9.
- AAC: the encoder's delay is removed by the edit list or the CodecDelay; the padding of the last block stays.
  The Main and LTP profiles predict from earlier blocks: a seek gives their decoder 360 or 128 of them before the time
  reached, so the sound after it is that of a linear decode; SSR needs 2.
  HE-AAC and HE-AAC v2 are found from the configuration or, where it says nothing, from the first packet; the lag of
  their filters, 962 samples, is taken off the times. After a seek the noise they add may differ from that of a linear
  decode. The track description gives the rate and channels the container states, which may be those of the coded
  part; `Audio_Decoder.Description` gives those of the sound. No patent licence is included (docs/CODEC_REVIEW.md).
  xHE-AAC (ISO/IEC 23003-3) decodes to ISO's reference waveforms within 2e-5, speech within 2.5e-2, in MP4, also
  fragmented, QuickTime and Matroska. Decoding starts at certain packets only, and a seek goes back to one. Loudness and
  dynamic range data are not applied, a change of rate, channels or packet length within a track and time warping are
  refused, and so is xHE-AAC in transport streams. No published stream with more than two channels was found to test.
- DTS: DTS-ES, DTS 96/24, DTS-HD High Resolution and Master Audio and DTS Express are decoded in full, not only their
  core. In MP4 and QuickTime the first frame, not the sample entry, says how many channels there are. AVI and WAVE
  sound that holds DTS under the format tag of PCM is taken for PCM. The dynamic range gain is not applied. A seek gives
  the decoder 32 frames before the time reached, since some streams predict from frame to frame.
- AC-3: the dynamic range words are applied, dialogue normalisation is not. The encoder's delay is removed as for AAC.
  A track without its `dac3` or `dec3` (Matroska has none) is described by the container.
- Timeline: a buffer's first sample is at the packet's time less the track's CodecDelay, or where the previous
  samples end when the packet's (rounded) time is within 1 ms and one sample of it; samples before time 0
  are decoded but not returned; Matroska `DiscardPadding` trims a block's end (positive) or start (negative)
  and is delivered as `Packet_Info.Discard_Padding`. The Opus samples come out exactly as long as the signal
  (9600 frames at 48 kHz). Vorbis in Matroska and WebM states no pre-skip: its first samples come from the
  second packet, at that packet's time (3 ms in the WebM sample), as FFmpeg places them; its last packet is
  not trimmed without a `DiscardPadding`.
- Playback: the decoder restarts at every `Audio_Flush` (seek, stop, track change) and keeps its state across
  `Audio_Timing`; after a seek the samples lie at their media time, and every container starts the audio at
  the packet that plays at the landing time (MP4 and QuickTime included).
- After a seek in MP4 or QuickTime, an MP3 track starts as many packets earlier as its bit reservoir reaches back, and
  the samples at the landing time are those of a linear decode. In Matroska, whose blocks are read from the landing on,
  and in fragmented MP4, MP3 can start later: by up to about 110 ms at usual bit rates, and more at very low ones.
- Not decoded (`Unsupported_Codec`): any
  codec not listed above; Vorbis in plain Matroska has no sample and is not advertised. Version 2 QuickTime
  `lpcm` sound descriptions are mapped but not advertised: FFmpeg does not write them and no independent
  sample is known.

### Ogg (M28)

- Pages with checked CRCs, packets across pages, any number of streams side by side, and files joined one after the
  other: the times of the later ones go on where the last ended. A stream of a later part continues the track it fits;
  one that fits none is ignored (`Ogg_Stream_Ignored`). Skeleton streams are read past.
- Video: Theora and VP8. Audio: Vorbis, Opus, FLAC and Speex. An Ogg file without video is refused like any other.
- Times come from the granule positions; seeking divides the file by them, within `Max_Seek_Scan_Bytes`.
- Not supported: OGM (other codecs in Ogg), Dirac, Kate and CMML text, and streams that begin with another mapping.

### Theora and VP3 (M28)

- Theora I in 4:2:0, 4:2:2 and 4:4:4; repeated pictures are delivered as pictures of their own. VP3.1 (`VP31`) in AVI,
  Matroska and QuickTime. VP3.0, VP4 and VP5 are not supported.

### Flash video (M28)

- Tags of picture, sound and script data; the metadata are read as inert values within limits. Joined files, cut files,
  and files whose tags are damaged go on at the next good tag. Seeking divides the file by the tags' times and needs no
  key frame list; the lists that some programs write are not trusted.
- Video: Sorenson H.263, Screen Video 1 and 2, VP6, VP6 with alpha, H.264, and by the names of Enhanced RTMP also VP8,
  VP9 and H.264, with several tracks and times in nanoseconds. HEVC and AV1 are recognised only.
- Audio: PCM, A-law, mu-law, Flash ADPCM, MP3, AAC, Speex and Nellymoser, and by name Opus, FLAC, AC-3 and E-AC-3.
- A track that begins after the opening probe (8 MiB or 30 s), and a change of codec, rate or channels within the file,
  are left out with `Flv_Track_Ignored`. Encrypted tags are refused.
- VP6 pictures with alpha are delivered as stored, which by Adobe's text is multiplied with the alpha already.

### ASF and RCV (M29)

- ASF files (`.wmv`, `.asf`) with one or more payloads in a packet, payloads in compressed form, media objects over many
  packets, error correction data, sound spread over packets, extended stream properties, several tracks, titles,
  markers, and simple and common indexes. A file without an index, or with a wrong one, seeks by its packets.
- Times are those of the file less its preroll. Files with B pictures state decoding times only.
- Live recordings, whose header was never completed, play to their end.
- Protected files (all four kinds of encryption header) are refused with `Protected_Content`.
- Left out: script commands, still pictures and embedded files, which are other tracks; the sound-only `.wma` files are
  refused as every file without video. `.wma` sound inside WAVE files is not read.
- RCV files, versions 1 and 2, hold one VC-1 stream of the Simple or Main profile.

### VC-1 and Windows Media Video (M29)

- Simple, Main and Advanced profiles: I, P, B, BI and skipped pictures, progressive, frame and field pictures, slices,
  one or four vectors, intensity compensation, range reduction, overlap smoothing, loop filter, every table.
- Pictures of half the resolution (RESPIC) are enlarged with bilinear interpolation. Interpolation frames of the
  Windows Media encoder and its hints for post-processing are ignored.
- In Transport and Program Streams that rarely state times and never the rate, the distance of the pictures is worked out
  from the times there are, or taken as 1/25 s.
- Refused: Windows Media Video 9 Image (`WMVP`, `WVP2`) and Screen (`MSS1`, `MSS2`), and the interlaced variant of
  Windows Media Video 9 (`WMVA` streams that follow VC-1 play).
- Windows Media Video 7 and 8: every kind of picture, the intra pictures of Windows Media Video 9 (`X8`) included.
- Windows Media Audio Pro: up to 8 channels, no frames of 16,384 samples. Lossless: 16 and 24 bits, no arithmetic coding.
  Voice: without music sections; its last filter only comes near Microsoft's, which is not published.

### ProRes, DNxHD and DNxHR (M30)

- ProRes 422 Proxy, LT, 422 and HQ, 4444 and 4444 XQ, progressive and interlaced, with transparency of 8 or 16 bits, of
  any size. The transform is as exact as SMPTE RDD 36, Annex A, asks. 10 bits are delivered for 4:2:2, 12 for 4:4:4, and
  16 where there is transparency. ProRes RAW is another format and not supported.
- DNxHD and DNxHR (SMPTE ST 2019-1, VC-3): every compression ID, from 145 Mbit/s HD to DNxHR 444, 8, 10 and 12 bits.
- Both decode slices or rows in parallel. Pictures are delivered in the bit depth they were coded in.

### MXF (M30)

- Files with one piece for every picture, one for all (OP-Atom), or pieces cut anywhere; index tables in any partition,
  or none; metadata at the start or only at the end; separate fields; several sound tracks. Up to 4 KiB may come before
  the first partition; the standard allows 64 KiB, but a file with more than 4 KiB there isn't recognised.
- Without an index, seeks read through the file up to `Max_Seek_Scan_Bytes`. Pictures of varying size that lie in one
  piece without an index can't be told apart and are refused.
- Times start at the first picture that the file shows. Earlier ones are delivered with times below zero.
- Refused: encrypted tracks (`Protected_Content`) and tracks whose data lie in other files (`Mxf_External_Essence`).
  Several OP-Atom files that belong together are not joined.
- A track that is edited from several parts is played as it is stored, with the warning `Mxf_Edits_Ignored`.
- Not supported: DV, JPEG 2000, HEVC, AVC-Intra whose parameter sets are not in the stream, uncompressed pictures of 10
  bits, compressed sound (MP2, AC-3, AAC, Dolby E), timecode and ancillary data tracks. Files with sound only are refused
  like every file without video.
- From a source that can't go back, one stream with a piece for every picture plays.

### Parallel decoding and performance (M18)

- `parallel_decoding`: with `Workers` > 1 (`Decoders.Configure`, `Session_Options.Decode_Workers`), VP9 decodes
  tile columns and filters superblock rows behind them on helper tasks, VP8 decodes and filters macroblock rows as a wavefront and
  FFV1 decodes slices that start on chroma samples in parallel. MJPEG decodes up to `Workers` pictures at the
  same time, with up to `Workers` - 1 frames delayed until later packets or `Drain`.
  Verified on the VP9 and VP8 corpora, the FFV1 oracle files and generated MJPEG files, damaged copies included,
  against the serial decode: same pictures, times, statuses and diagnostics with 1, 2 and 4 workers (for MJPEG
  a failure is reported when the damaged picture's turn comes). FFV1 slices that start between chroma samples (for example FFmpeg's
  four slices of an 854-wide picture) are decoded serially. GIF and raw video have no parallel path.
- Measured performance per dataset and the 480p30, 720p30, 1080p30 and 1080p60 targets met and missed:
  docs/BENCHMARKS.md.

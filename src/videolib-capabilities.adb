with Ada.Characters.Handling;
with Videolib.Internal.Build_Options;
with Videolib.Internal.Card_Option;

package body Videolib.Capabilities is

   --  The support matrix. Keep it in step with docs/FORMAT_SUPPORT.md (check_support compares them).
   type Binding_Entry is record
      Kind  : Container_Kind;
      Codec : Codec_Id;
      Level : Support_Level;
   end record;

   --  The formats that patents may cover are a build option (docs/CODEC_REVIEW.md).
   Patented_Level : constant Support_Level :=
     (if Videolib.Internal.Build_Options.Patented_Formats then Verified else Optional);

   --  So is the graphics card.
   Card_Level : constant Support_Level :=
     (if Videolib.Internal.Card_Option.Enabled then Verified else Optional);

   Bindings : constant array (Positive range <>) of Binding_Entry :=
     [(Y4M, Raw_Video, Verified), (AVI, Raw_Video, Verified), (AVI, MJPEG, Verified),
      (GIF, GIF_Animation, Verified), (Matroska, Raw_Video, Verified), (Matroska, MJPEG, Verified),
      (IVF, VP8, Verified), (WebM, VP8, Verified), (Matroska, VP8, Verified), (IVF, VP9, Verified),
      (WebM, VP9, Verified), (Matroska, VP9, Verified), (MP4, MJPEG, Verified), (MP4, VP8, Verified),
      (MP4, VP9, Verified), (QuickTime, Raw_Video, Verified), (QuickTime, MJPEG, Verified), (Matroska, FFV1, Verified),
      (AVI, FFV1, Verified), (MP4, FFV1, Verified), (QuickTime, FFV1, Verified),
      (Matroska, PCM_Audio, Verified), (Matroska, FLAC, Verified), (Matroska, Opus, Verified),
      (WebM, Opus, Verified), (WebM, Vorbis, Verified), (AVI, PCM_Audio, Verified), (MP4, PCM_Audio, Verified),
      (MP4, FLAC, Verified), (QuickTime, PCM_Audio, Verified),
      (MP4, AAC, Verified), (QuickTime, AAC, Verified), (Matroska, AAC, Verified),
      (MP4, AC3, Verified), (QuickTime, AC3, Verified), (Matroska, AC3, Verified), (MP4, EAC3, Verified),
      (QuickTime, EAC3, Verified), (Matroska, EAC3, Verified), (MP4, Opus, Verified),
      (MP4, ALAC, Verified), (QuickTime, ALAC, Verified), (Matroska, ALAC, Verified),
      (Matroska, TTA, Verified), (Matroska, WavPack, Verified), (Matroska, Speex, Verified), (AVI, Speex, Verified),
      (MP4, AMR_NB, Verified), (MP4, AMR_WB, Verified), (QuickTime, AMR_NB, Verified), (QuickTime, AMR_WB, Verified),
      (Matroska, AMR_NB, Verified), (Matroska, AMR_WB, Verified), (AVI, AMR_NB, Verified), (AVI, AMR_WB, Verified),
      (MP4, MP3, Verified), (QuickTime, MP3, Verified), (Matroska, MP3, Verified), (QuickTime, MP2, Verified),
      (Matroska, MP2, Verified), (Matroska, MP1, Verified), (AVI, MP3, Verified),
      (AVI, MP2, Verified), (AVI, AC3, Verified), (AVI, AAC, Verified),
      (AVI, DTS, Verified), (MP4, DTS, Verified), (QuickTime, DTS, Verified), (Matroska, DTS, Verified),
      (MP4, TrueHD, Verified), (Matroska, TrueHD, Verified), (MPEG_TS, TrueHD, Verified), (MPEG_PS, TrueHD, Verified),
      (Matroska, MLP, Verified),
      (AVI, ADPCM, Verified), (QuickTime, ADPCM, Verified), (Matroska, ADPCM, Verified),
      (AVI, AVC, Verified), (Matroska, AVC, Verified), (MP4, AVC, Verified), (QuickTime, AVC, Verified),
      (AVI, MPEG4_Part2, Verified), (Matroska, MPEG4_Part2, Verified), (MP4, MPEG4_Part2, Verified),
      (QuickTime, MPEG4_Part2, Verified), (AVI, H263, Verified), (Matroska, H263, Verified), (MP4, H263, Verified),
      (QuickTime, H263, Verified), (AVI, Sorenson_H263, Verified), (Matroska, Sorenson_H263, Verified),
      (QuickTime, Sorenson_H263, Verified),
      (AVI, MS_MPEG4_V1, Verified), (AVI, MS_MPEG4_V2, Verified), (AVI, MS_MPEG4_V3, Verified),
      (Matroska, MS_MPEG4_V1, Verified), (Matroska, MS_MPEG4_V2, Verified), (Matroska, MS_MPEG4_V3, Verified),
      (QuickTime, MS_MPEG4_V1, Verified), (QuickTime, MS_MPEG4_V2, Verified), (QuickTime, MS_MPEG4_V3, Verified),
      (AVI, MPEG1_Video, Verified), (Matroska, MPEG1_Video, Verified), (MP4, MPEG1_Video, Verified),
      (QuickTime, MPEG1_Video, Verified), (AVI, MPEG2_Video, Verified), (Matroska, MPEG2_Video, Verified),
      (MP4, MPEG2_Video, Verified), (QuickTime, MPEG2_Video, Verified),
      (MPEG_TS, AVC, Verified), (MPEG_TS, MPEG1_Video, Verified), (MPEG_TS, MPEG2_Video, Verified),
      (MPEG_TS, MPEG4_Part2, Verified), (MPEG_PS, AVC, Verified), (MPEG_PS, MPEG1_Video, Verified),
      (MPEG_PS, MPEG2_Video, Verified), (MPEG_PS, MPEG4_Part2, Verified), (Elementary_Video, AVC, Verified),
      (Elementary_Video, MPEG1_Video, Verified), (Elementary_Video, MPEG2_Video, Verified),
      (MPEG_TS, MP1, Verified), (MPEG_TS, MP2, Verified), (MPEG_TS, MP3, Verified), (MPEG_TS, AAC, Verified),
      (MPEG_TS, AC3, Verified), (MPEG_TS, EAC3, Verified), (MPEG_TS, DTS, Verified), (MPEG_TS, PCM_Audio, Verified),
      (MPEG_PS, MP1, Verified), (MPEG_PS, MP2, Verified), (MPEG_PS, MP3, Verified), (MPEG_PS, AAC, Verified),
      (MPEG_PS, AC3, Verified), (MPEG_PS, DTS, Verified), (MPEG_PS, PCM_Audio, Verified),
      (Ogg, Theora, Verified), (Ogg, VP8, Verified), (Matroska, Theora, Verified),
      (AVI, VP3, Verified), (Matroska, VP3, Verified),
      (QuickTime, VP3, Verified),
      (FLV, AVC, Verified), (FLV, Sorenson_H263, Verified), (FLV, VP6, Verified), (FLV, Screen_Video, Verified),
      (FLV, VP8, Verified), (FLV, VP9, Verified), (AVI, VP8, Verified), (AVI, VP9, Verified),
      (AVI, ProRes, Verified),
      (AVI, VP6, Verified), (Matroska, VP6, Verified), (AVI, Screen_Video, Verified),
      (Matroska, Screen_Video, Verified),
      (ASF, MPEG4_Part2, Verified), (ASF, MS_MPEG4_V2, Verified), (ASF, MS_MPEG4_V3, Verified),
      (ASF, MJPEG, Verified), (ASF, AVC, Verified),
      (ASF, WMV1, Verified), (ASF, WMV2, Verified), (ASF, VC1, Verified), (AVI, WMV1, Verified),
      (AVI, WMV2, Verified), (AVI, VC1, Verified), (Matroska, WMV1, Verified), (Matroska, WMV2, Verified),
      (Matroska, VC1, Verified), (MP4, VC1, Verified), (MPEG_TS, VC1, Verified), (MPEG_PS, VC1, Verified),
      (Elementary_Video, VC1, Verified), (RCV, VC1, Verified),
      (QuickTime, ProRes, Verified), (MP4, ProRes, Verified), (Matroska, ProRes, Verified),
      (QuickTime, VC3, Verified), (MP4, VC3, Verified), (Matroska, VC3, Verified), (AVI, VC3, Verified),
      (MXF, ProRes, Verified), (MXF, VC3, Verified), (MXF, MPEG2_Video, Verified), (MXF, MPEG4_Part2, Verified),
      (MXF, AVC, Verified), (MXF, VC1, Verified), (MXF, Raw_Video, Verified), (MXF, FFV1, Verified),
      (MXF, PCM_Audio, Verified),
      (ASF, WMA, Verified), (ASF, WMA_Pro, Verified), (ASF, WMA_Lossless, Verified), (ASF, WMA_Voice, Verified),
      (ASF, MP3, Verified), (ASF, MP2, Verified), (ASF, AAC, Verified), (ASF, AC3, Verified),
      (ASF, PCM_Audio, Verified), (ASF, ADPCM, Verified), (AVI, WMA, Verified), (Matroska, WMA, Verified),
      (Ogg, Vorbis, Verified), (Ogg, Opus, Verified), (Ogg, FLAC, Verified), (Ogg, Speex, Verified),
      (FLV, MP3, Verified), (FLV, AAC, Verified), (FLV, ADPCM, Verified), (FLV, PCM_Audio, Verified),
      (FLV, Speex, Verified), (FLV, Nellymoser, Verified), (FLV, Opus, Verified), (FLV, FLAC, Verified),
      (FLV, AC3, Verified), (FLV, EAC3, Verified)];

   function Patented_Formats return Boolean is (Videolib.Internal.Build_Options.Patented_Formats);

   function Is_Patented_Format (Codec : Codec_Id) return Boolean is
     (Codec in AVC | VP9 | VC1 | ProRes | VC3 | AAC | Opus | TrueHD | AMR_WB | WMA_Pro | WMA_Lossless | WMA_Voice);

   function Container_Support (Kind : Container_Kind) return Support_Level is
     (case Kind is
         --  Nothing but VC-1 is stored in these files.
         when RCV => Patented_Level,
         when Unknown_Container => Unsupported,
         when others => Verified);

   function Binding_Support (Kind : Container_Kind; Codec : Codec_Id) return Support_Level is
   begin
      for B of Bindings loop
         if B.Kind = Kind and then B.Codec = Codec then
            return (if Is_Patented_Format (Codec) and then B.Level = Verified then Patented_Level else B.Level);
         end if;
      end loop;
      return (if Kind in Demuxed_Container and then Codec in Video_Codec then Planned else Unsupported);
   end Binding_Support;

   function Feature_Support (Item : Feature) return Support_Level is
     (case Item is
         when Packet_Reading | Packet_Seeking | Frame_Seeking | Thumbnails | RGBA_Rendering | Synchronous_Playback
            | Asynchronous_Playback | Subtitle_Cues | Styled_Subtitles | Picture_Subtitles | Subtitle_Drawing
            | Audio_Packets | Audio_Decoding | Fragmented_MP4 | Parallel_Decoding | Writing | Encoding => Verified,
         when Card_Decoding | Card_Rendering | Card_Images => Card_Level,
         when Card_Encoding => Card_Support (AVC));

   function Card_Support (Codec : Codec_Id) return Support_Level is
     (case Codec is
         when AVC    => (if Patented_Formats then Card_Level else Optional),
         when VP9    => (if not Patented_Formats then Optional
                         elsif Card_Level = Verified then Implemented_Unverified else Card_Level),
         when others => Unsupported);

   function Card_Profile (Codec : Codec_Id) return String is
     (case Codec is
         when AVC    =>
           "Constrained Baseline, Main, High and High 10 profiles without slice groups, 4:2:0, 8 and 10 bits,"
           & " progressive and interlaced, as far as the card goes",
         when VP9    =>
           "profiles 0 and 2; written from the interface's specification and not tested, for want of a card that"
           & " decodes VP9 through Vulkan",
         when others => "");

   function Verified_Profile (Kind : Container_Kind; Codec : Codec_Id) return String is
     (if Binding_Support (Kind, Codec) /= Verified then ""
      else
        (case Codec is
            when Raw_Video =>
              (case Kind is
                  when Y4M => "8-bit planar 4:2:0, 4:2:2, 4:4:4 and mono, progressive",
                  when AVI => "BI_RGB 24 and 32-bit (bottom-up and top-down), YUY2, I420, YV12, Y800",
                  when Matroska => "V_UNCOMPRESSED with ColourSpace I420, IYUV, YV12, YUY2, Y800 or GREY",
                  when QuickTime => "'raw ' 24-bit RGB, rows padded to an even length",
                  when MXF =>
                    "SMPTE ST 384, 8 bits: 4:2:0 in planes, UYVY, YUY2, RGB with or without transparency, and gray,"
                    & " whole pictures or fields one after the other",
                  when others => ""),
            when MJPEG =>
              "baseline, extended and progressive JPEG via jpeglib: gray and YCbCr 4:4:4, 4:2:2, 4:2:0 native"
              & " (8 to 12-bit), other samplings as RGB; omitted DHT gets the Annex K tables (sequential only)",
            when GIF_Animation =>
              "GIF87a and GIF89a via giflib: global and local palettes, interlace, transparency, disposal 0 to 3,"
              & " composed to straight RGBA_32 with centisecond timing and repetition metadata",
            when VP8 =>
              "RFC 6386 bitstream versions 0 to 3: key and inter frames, golden and altref refresh and copies,"
              & " hidden frames, segmentation, loop filter deltas, 1 to 8 token partitions, dimension changes at"
              & " key frames; YUV420_8 cropped to the frame size",
            when VP9 =>
              "profiles 0 to 3 (8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:0, 4:4:4 and RGB): key, inter and intra-only"
              & " frames, superframes, hidden frames and"
              & " show_existing_frame, eight reference slots, compound and scaled prediction, all block and"
              & " transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size"
              & " changes; 8 or 16-bit samples cropped to the frame size, one picture per packet",
            when FFV1 =>
              "RFC 9043 versions 0, 1 and 3 (micro_version 4 and later), 8 to 16 bits: YCbCr of any chroma"
              & " subsampling, gray and RGB (JPEG 2000 RCT), with or without alpha, as planar formats of 8 or 16 bits;"
              & " Golomb-Rice and both"
              & " range coder transition tables, coded initial states, slices with or without CRCs, key and"
              & " dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1' in Matroska",
            when AVC =>
              "Baseline, Main, Extended, High, High 10, High 4:2:2, High 4:4:4 and CAVLC 4:4:4 profiles: progressive"
              & " and interlaced, 8 to 14 bits, gray, 4:2:0, 4:2:2 and 4:4:4 (YCbCr or RGB, also with planes coded"
              & " apart), lossless coding; CAVLC and CABAC, I, P, B, SP and SI slices,"
              & " slice groups, data partitions, weighted and direct prediction, 8x8 transform and scaling matrices,"
              & " long-term references, all views of the Multiview High and Stereo High profiles, all layers of the"
              & " Scalable Baseline and Scalable High profiles,"
              & " frame reordering, deblocking; avcC, length-prefixed and Annex B; Gray, YUV420,"
              & " YUV422 and YUV444 of 8 or 16 bits, cropped as signalled",
            when MPEG1_Video =>
              "ISO/IEC 11172-2: I, P, B and D pictures, vectors in whole and half samples, slices over several rows;"
              & " YUV420_8",
            when MPEG2_Video =>
              "ITU-T H.262 Main and 4:2:2 profiles at every size, progressive and interlaced: I, P and B pictures as"
              & " frames and as fields, frame, field, 16x8 and dual-prime prediction, both scans and code tables,"
              & " loaded matrices; YUV420_8 and YUV422_8; the scalable profiles are refused",
            when MPEG4_Part2 =>
              "Simple and Advanced Simple profiles, 8-bit 4:2:0, progressive and interlaced: I, P, B and S pictures,"
              & " four vectors, quarter-sample and global motion, both quantization methods, video packets, data"
              & " partitions and reversible codes; packed B pictures (DivX, Xvid) are unpacked; YUV420_8",
            when H263 =>
              "ITU-T H.263 baseline and the extended header: custom sizes and clocks, unrestricted vectors, advanced"
              & " prediction, PB and improved PB pictures, advanced intra coding, alternative inter codes, modified"
              & " quantization, deblocking filter, slices, groups of blocks; the forms of Intel (I263) and ZyGo;"
              & " YUV420_8",
            when Sorenson_H263 =>
              "I, P and disposable P pictures, all size codes, coefficients of 7 and 11 bits, deblocking flag"
              & " accepted; YUV420_8",
            when MS_MPEG4_V1 =>
              "I and P pictures ('MPG4', 'MP41'); YUV420_8",
            when MS_MPEG4_V2 =>
              "I and P pictures, slices ('MP42', 'DIV2'); YUV420_8",
            when MS_MPEG4_V3 =>
              "I and P pictures, slices, alternating rounding (DivX 3: 'DIV3' to 'DIV6', 'MP43', 'COL1' and others);"
              & " YUV420_8",
            when Theora =>
              "Theora I (versions 3.2.0 and 3.2.1): key and inter pictures, all block modes, four vectors, several"
              & " quantizers in a picture, loop filter, repeated pictures; 4:2:0, 4:2:2 and 4:4:4 of 8 bits, cropped"
              & " as signalled",
            when VP3 =>
              "VP3.1 ('VP31'): key and inter pictures, all block modes, loop filter; YUV420_8",
            when VP6 =>
              "'VP60', 'VP61', 'VP62', 'VP6F' and 'VP6A': simple and advanced profiles, arithmetic and Huffman codes,"
              & " golden pictures, four vectors, both vector filters, interlaced macroblocks, scaling flags ignored;"
              & " YUV420_8, with alpha YUVA420_8",
            when Screen_Video =>
              "versions 1 and 2: blocks that change, rows of blocks, palettes, compression that goes on from the key"
              & " picture's block or another; BGR_24",
            when WMV1 =>
              "Windows Media Video 7 ('WMV1'): I and P pictures; YUV420_8",
            when WMV2 =>
              "Windows Media Video 8 ('WMV2'): I and P pictures, both kinds of intra pictures, vectors in quarter"
              & " samples, transforms of parts of blocks; YUV420_8",
            when VC1 =>
              "VC-1, which Windows Media Video 9 is ('WMV3', 'WVC1'): Simple, Main and Advanced profiles, progressive"
              & " and interlaced frames and fields, I, P, B and BI pictures, slices; YUV420_8",
            when ProRes =>
              "422 Proxy, LT, 422 and HQ ('apco', 'apcs', 'apcn', 'apch'): YUV422_16 with 10 bits; 4444 and 4444 XQ"
              & " ('ap4h', 'ap4x'): YUV444_16 with 12 bits; progressive and interlaced; transparency of 8 and 16 bits,"
              & " with 16 bits YUVA444_16 with 16 bits",
            when VC3 =>
              "DNxHD and DNxHR ('AVdn', 'AVdh'): every compression ID of SMPTE ST 2019-1 (1235 to 1274), progressive,"
              & " fields and macroblocks of both kinds, constant and variable size; 4:2:2 and 4:2:0 of 8, 10 and 12"
              & " bits, 4:4:4 and RGB of 10 and 12 bits, transparency",
            when WMA =>
              "Windows Media Audio 1 and 2 via audiolib: 8 to 48 kHz, mono and stereo; format tags 0x0160 and 0x0161"
              & (if Kind = Matroska then " in A_MS/ACM" else ""),
            when WMA_Pro =>
              "Windows Media Audio 9 and 10 Professional via audiolib: 16 and 24 bits, 1 to 8 channels; format tag"
              & " 0x0162",
            when WMA_Lossless =>
              "Windows Media Audio 9 Lossless via audiolib: 16 and 24 bits; format tag 0x0163",
            when WMA_Voice =>
              "Windows Media Audio 9 Voice via audiolib: speech, one channel; format tag 0x000A",
            when Nellymoser =>
              "Nellymoser Asao via audiolib: 5.5 to 44.1 kHz, one channel",
            when PCM_Audio =>
              (case Kind is
                  when Matroska =>
                    "A_PCM/INT/LIT, A_PCM/INT/BIG and A_PCM/FLOAT/IEEE via audiolib, interleaved integer and"
                    & " float samples; A_MS/ACM with the PCM formats of AVI",
                  when AVI | ASF =>
                    "WAVEFORMATEX PCM (unsigned 8-bit, signed 16 to 32-bit) and IEEE float, A-law and"
                    & " mu-law (ITU-T G.711), and WAVE_FORMAT_EXTENSIBLE with its channel mask, via audiolib",
                  when MP4 => "ipcm and fpcm with pcmC (ISO/IEC 23003-5) via audiolib",
                  when QuickTime =>
                    "sowt, twos, 'raw ' (unsigned 8-bit), in24, in32, fl32 and fl64 (enda gives the byte order),"
                    & " alaw and ulaw (ITU-T G.711) via audiolib, 1 to 8 channels",
                  when MPEG_TS => "LPCM of Blu-ray discs, 16 to 24-bit, 1 to 8 channels, via audiolib",
                  when MPEG_PS => "LPCM of DVDs, 16 to 24-bit, 1 to 8 channels, via audiolib",
                  when MXF =>
                    "SMPTE ST 382, 16 to 32-bit, 1 to 8 channels, A-law, and the AES3 elements of type D-10"
                    & " (ST 331), via audiolib",
                  when FLV => "8 and 16-bit, A-law and mu-law, 1 and 2 channels, via audiolib",
                  when others => ""),
            when FLAC =>
              "RFC 9639 via audiolib: 4 to 32-bit, 1 to 8 channels, every subframe type, frame CRCs; "
              & (if Kind = MP4 then "fLaC with dfLa" elsif Kind = Ogg then "the FLAC mapping of Ogg"
                 elsif Kind = FLV then "'fLaC' (Enhanced RTMP)" else "A_FLAC with its metadata blocks"),
            when Opus =>
              "RFC 6716 SILK, CELT and hybrid via audiolib, mapping families 0, 1 and 255 (RFC 7845); "
              & (if Kind = MP4 then "Opus with its dOps, the pre-skip removed by the edit list"
                 elsif Kind = Ogg then "RFC 7845, the pre-skip and the end of the last page applied"
                 elsif Kind = FLV then "'Opus' (Enhanced RTMP), the pre-skip applied"
                 else "A_OPUS with CodecDelay and DiscardPadding applied"),
            when Vorbis =>
              "Vorbis I via audiolib: floor 0 and 1, every residue type, 1 to 8 channels; "
              & (if Kind = Ogg then "with the positions of the pages" else "A_VORBIS with Xiph laced headers"),
            when AAC =>
              (if Kind in MP4 | QuickTime | Matroska then "AAC-LC, Main, SSR, LTP, HE-AAC, HE-AAC v2 and xHE-AAC"
               else "AAC-LC, Main, SSR, LTP, HE-AAC and HE-AAC v2")
              & " via audiolib: 7.35 to 96 kHz, 1 to 8 channels, coupling channels; "
              & (if Kind = Matroska then "A_AAC with CodecDelay and DiscardPadding applied"
                 elsif Kind in AVI | ASF then "format tags 0x00FF (raw blocks), 0x1600 (ADTS) and their like"
                 elsif Kind = MPEG_TS then "ADTS and LATM"
                 elsif Kind = MPEG_PS then "ADTS"
                 elsif Kind = FLV then "sound format 10 and 'mp4a'"
                 else "mp4a with its esds, the encoder delay removed by the edit list"),
            when AC3 =>
              "AC-3 via audiolib: 32, 44.1 and 48 kHz, 1 to 5.1 channels, dynamic range words applied; "
              & (if Kind = Matroska then "A_AC3" elsif Kind in AVI | ASF then "format tag 0x2000"
                 elsif Kind = MPEG_TS then "stream types 0x81 and 0x06"
                 elsif Kind = MPEG_PS then "private stream 1"
                 elsif Kind = FLV then "'ac-3' (Enhanced RTMP)" else "ac-3 with its dac3"),
            when EAC3 =>
              "Enhanced AC-3 via audiolib: 32, 44.1 and 48 kHz, dependent substreams for 7.1; "
              & (if Kind = Matroska then "A_EAC3" elsif Kind = MPEG_TS then "stream types 0x84, 0x87 and 0x06"
                 elsif Kind = FLV then "'ec-3' (Enhanced RTMP)"
                 else "ec-3 with its dec3"),
            when DTS =>
              "DTS via audiolib: the core with DTS-ES and DTS 96/24, DTS-HD High Resolution, lossless DTS-HD Master"
              & " Audio and DTS Express, 8 to 192 kHz, 1 to 8 channels; "
              & (if Kind = Matroska then "A_DTS" elsif Kind = AVI then "format tag 0x2001"
                 elsif Kind = QuickTime then "dtsc, dtsh, dtsl and dtse"
                 elsif Kind = MPEG_TS then "stream types 0x82, 0x85, 0x86, 0x8A, 0x06"
                 elsif Kind = MPEG_PS then "private stream 1"
                 else "dtsc, dtsh, dtsl and dtse, or mp4a with a DTS object type"),
            when TrueHD =>
              "Dolby TrueHD via audiolib: 24 bits, 44.1 to 192 kHz, 1 to 8 channels, lossless; "
              & (case Kind is when Matroska => "A_TRUEHD", when MPEG_TS => "stream type 0x83 of Blu-ray discs",
                    when MPEG_PS => "private stream 1 of HD DVDs", when others => "mlpa"),
            when MLP =>
              "MLP via audiolib: 16, 20 and 24 bits, 44.1 to 192 kHz, 1 to 6 channels, lossless; A_MLP",
            when ALAC =>
              "ALAC via audiolib: 16, 20, 24 and 32 bits, 1 to 8 channels, lossless; "
              & (if Kind = Matroska then "A_ALAC" else "alac with its magic cookie"),
            when TTA => "TTA via audiolib: 8, 16 and 24 bits, 1 to 8 channels, lossless; A_TTA1",
            when WavPack =>
              "WavPack via audiolib: 8 to 32-bit integers and 32-bit float, 1 to 8 channels, lossless, and lossy"
              & " without its correction; A_WAVPACK4",
            when Speex =>
              "Speex via audiolib: narrow, wide and ultra-wide band, mono and stereo, variable bit rate and silence;"
              & (case Kind is
                    when Ogg      => " the Speex mapping of Ogg",
                    when FLV      => " sound format 11",
                    when Matroska => " format tag 0xA109 in A_MS/ACM",
                    when others   => " format tag 0xA109"),
            when AMR_NB | AMR_WB =>
              "AMR" & (if Codec = AMR_WB then "-WB" else "")
              & " via audiolib: every bit rate, comfort noise, one channel; "
              & (case Kind is
                    when Matroska => "format tag " & (if Codec = AMR_WB then "0x0058" else "0x0057 or 0x0038")
                                     & " in A_MS/ACM",
                    when AVI      => "format tag " & (if Codec = AMR_WB then "0x0058" else "0x0057 or 0x0038"),
                    when others   => (if Codec = AMR_WB then "sawb" else "samr")),
            when ADPCM =>
              (if Kind = FLV then "Flash ADPCM via audiolib: codes of 2 to 5 bits, mono and stereo; sound format 1"
               else "ADPCM with 4-bit codes via audiolib: ")
              & (if Kind = FLV then "" elsif Kind = QuickTime
                 then "ima4 (IMA), and Microsoft and IMA ADPCM in 'ms' entries with a WAVEFORMATEX"
                 else "Microsoft (format tag 0x0002, mono and stereo) and IMA (0x0011)")
              & (if Kind = Matroska then "; A_MS/ACM" else ""),
            when MP3 =>
              "MPEG audio Layer III via audiolib: 8 to 48 kHz, mono and stereo, constant and variable bit rate; "
              & (case Kind is
                    when Matroska  => "A_MPEG/L3 with CodecDelay and DiscardPadding applied",
                    when QuickTime => ".mp3, 'ms' 0x0055, or mp4a with an MPEG audio object type",
                    when AVI | ASF => "format tag 0x0055, chunks cut anywhere",
                    when FLV       => "sound formats 2 and 14, and '.mp3' (Enhanced RTMP)",
                    when MPEG_TS | MPEG_PS => "whole frames cut out of the stream",
                    when others    => "mp4a with an MPEG audio object type, which also covers Layer II"),
            when MP2 =>
              "MPEG audio Layer II via audiolib: 16 to 48 kHz, mono and stereo; "
              & (if Kind = Matroska then "A_MPEG/L2 with CodecDelay and DiscardPadding applied"
                 elsif Kind in AVI | ASF then "format tag 0x0050, chunks cut anywhere"
                 elsif Kind in MPEG_TS | MPEG_PS then "whole frames cut out of the stream" else ".mp2"),
            when MP1 =>
              "MPEG audio Layer I via audiolib: 16 to 48 kHz, mono and stereo; "
              & (if Kind = Matroska then "A_MPEG/L1 with CodecDelay and DiscardPadding applied"
                 else "whole frames cut out of the stream"),
            when others => ""));

   function Level_Image (Level : Support_Level) return String is
     (Ada.Characters.Handling.To_Lower (Support_Level'Image (Level)));

end Videolib.Capabilities;

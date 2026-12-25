with Ada.Characters.Handling;

package body Videolib.Capabilities is

   --  The support matrix. Keep it in step with docs/FORMAT_SUPPORT.md (check_support compares them).
   type Binding_Entry is record
      Kind  : Container_Kind;
      Codec : Codec_Id;
      Level : Support_Level;
   end record;

   Bindings : constant array (Positive range <>) of Binding_Entry :=
     [(Y4M, Raw_Video, Verified), (AVI, Raw_Video, Verified), (AVI, MJPEG, Verified),
      (GIF, GIF_Animation, Verified), (Matroska, Raw_Video, Verified), (Matroska, MJPEG, Verified),
      (IVF, VP8, Verified), (WebM, VP8, Verified), (Matroska, VP8, Verified), (IVF, VP9, Verified),
      (WebM, VP9, Verified), (Matroska, VP9, Verified), (MP4, MJPEG, Verified), (MP4, VP8, Verified),
      (MP4, VP9, Verified), (QuickTime, Raw_Video, Verified), (QuickTime, MJPEG, Verified), (Matroska, FFV1, Verified)];

   function Container_Support (Kind : Container_Kind) return Support_Level is
     (case Kind is
         when Y4M | AVI | GIF | Matroska | WebM | IVF | MP4 | QuickTime => Verified,
         when Unknown_Container | Ogg | MPEG_TS | MPEG_PS | ASF => Unsupported);

   function Binding_Support (Kind : Container_Kind; Codec : Codec_Id) return Support_Level is
   begin
      for B of Bindings loop
         if B.Kind = Kind and then B.Codec = Codec then
            return B.Level;
         end if;
      end loop;
      return (if Kind in Demuxed_Container and then Codec in Video_Codec then Planned else Unsupported);
   end Binding_Support;

   function Feature_Support (Item : Feature) return Support_Level is
     (case Item is
         when Packet_Reading | Packet_Seeking | Frame_Seeking | Thumbnails | RGBA_Rendering | Synchronous_Playback
            | Asynchronous_Playback | Subtitle_Cues | Audio_Packets | Fragmented_MP4 | Parallel_Decoding => Verified);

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
              "profile 0 (8-bit 4:2:0): key, inter and intra-only frames, superframes, hidden frames and"
              & " show_existing_frame, eight reference slots, compound and scaled prediction, all block and"
              & " transform sizes, lossless, segmentation, loop filter, tiles, probability adaptation, frame size"
              & " changes; YUV420_8 cropped to the frame size, one picture per packet",
            when FFV1 =>
              "RFC 9043 version 3 (micro_version 4 and later), 8-bit: YCbCr 4:2:0, 4:2:2, 4:4:4 and gray as"
              & " YUV420_8, YUV422_8, YUV444_8 and Gray_8, RGB (JPEG 2000 RCT) as GBR_8; Golomb-Rice and both"
              & " range coder transition tables, coded initial states, slices with or without CRCs, key and"
              & " dependent frames; V_FFV1 and V_MS/VFW/FOURCC 'FFV1'",
            when others => ""));

   function Level_Image (Level : Support_Level) return String is
     (Ada.Characters.Handling.To_Lower (Support_Level'Image (Level)));

end Videolib.Capabilities;

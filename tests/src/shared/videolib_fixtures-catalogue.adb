with Videolib_Fixtures.AVI_Set;
with Videolib_Fixtures.GIF;
with Videolib_Fixtures.GIF_Set;
with Videolib_Fixtures.Matroska_Set;
with Videolib_Fixtures.MP4_Set;
with Videolib_Fixtures.VP8;

package body Videolib_Fixtures.Catalogue is

   type Kind is
     (Y4M_Bars_420, Y4M_Gradient_444, Y4M_Block_422_Odd, Y4M_Mono_1x1, Y4M_NTSC_420, Y4M_Full_Range_420, Y4M_QVGA_420,
      AVI_RGB24, AVI_RGB32, AVI_YUY2, AVI_I420, AVI_YV12, AVI_MJPEG_Audio, AVI_MJPEG_ODML, AVI_MJPEG_No_Tables,
      GIF_Disposal, GIF_87a, GIF_Local_Palettes, GIF_Keyframes,
      MKV_Raw_Laced, MKV_MJPEG_Unknown, WebM_VP8_Opus,
      IVF_VP8_References, WebM_VP8_Plain,
      MOV_Raw_RGB, MP4_MJPEG_Audio, MP4_VP8_Plain);

   function Count return Positive is (Kind'Pos (Kind'Last) + 1);

   function Item (Index : Positive) return Kind is (Kind'Val (Index - 1));

   function Name (Index : Positive) return String is
     (case Item (Index) is
         when Y4M_Bars_420       => "y4m_bars_420_32x24.y4m",
         when Y4M_Gradient_444   => "y4m_gradient_444_16x16.y4m",
         when Y4M_Block_422_Odd  => "y4m_block_422_33x17.y4m",
         when Y4M_Mono_1x1       => "y4m_mono_1x1.y4m",
         when Y4M_NTSC_420       => "y4m_ntsc_420_64x48.y4m",
         when Y4M_Full_Range_420 => "y4m_fullrange_420_8x6.y4m",
         when Y4M_QVGA_420       => "y4m_block_420_320x240.y4m",
         when AVI_RGB24          => "avi_rgb24_bottomup_5x3.avi",
         when AVI_RGB32          => "avi_rgb32_topdown_4x2.avi",
         when AVI_YUY2           => "avi_yuy2_noindex_8x4.avi",
         when AVI_I420           => "avi_i420_5x3.avi",
         when AVI_YV12           => "avi_yv12_5x3.avi",
         when AVI_MJPEG_Audio    => "avi_mjpeg_audio_32x16.avi",
         when AVI_MJPEG_ODML     => "avi_mjpeg_progressive_opendml_24x16.avi",
         when AVI_MJPEG_No_Tables => "avi_mjpeg_notables_16x16.avi",
         when GIF_Disposal       => "gif_disposal_12x8.gif",
         when GIF_87a            => "gif87a_global_5x5.gif",
         when GIF_Local_Palettes => "gif_local_transparent_7x5.gif",
         when GIF_Keyframes      => "gif_keyframes_16x8.gif",
         when MKV_Raw_Laced      => "mkv_raw_laced_8x6.mkv",
         when MKV_MJPEG_Unknown  => "mkv_mjpeg_unknown_sizes_16x16.mkv",
         when WebM_VP8_Opus      => "webm_vp8_opus_32x16.webm",
         when IVF_VP8_References => "ivf_vp8_references_44x30.ivf",
         when WebM_VP8_Plain     => "webm_vp8_plain_48x32.webm",
         when MOV_Raw_RGB        => "mov_raw_rgb24_5x3.mov",
         when MP4_MJPEG_Audio    => "mp4_mjpeg_pcm_edit_32x16.mp4",
         when MP4_VP8_Plain      => "mp4_vp8_plain_48x32.mp4");

   function Description (Index : Positive) return String is
     (case Item (Index) is
         when Y4M_Bars_420       => "eight colour bars, 4:2:0 jpeg siting, 25 fps, 10 frames",
         when Y4M_Gradient_444   => "per-plane gradients that change per frame, 4:4:4, 24 fps, 8 frames",
         when Y4M_Block_422_Odd  => "moving block, odd 33x17 size, 4:2:2, 60 fps, 12 frames",
         when Y4M_Mono_1x1       => "smallest picture, monochrome, 1 fps, 3 frames",
         when Y4M_NTSC_420       => "gradient at 30000/1001 fps, 4:2:0 mpeg2 siting, 30 frames",
         when Y4M_Full_Range_420 => "XCOLORRANGE=FULL with unknown X parameters, 2 frames",
         when Y4M_QVGA_420       => "moving block, 320x240 4:2:0, 25 fps, 20 frames (benchmark size)",
         when AVI_RGB24          => "BI_RGB 24-bit bottom-up, padded rows, odd JUNK, INFO title, idx1, 3 frames",
         when AVI_RGB32          => "BI_RGB 32-bit top-down, 30000/1001 fps, absolute idx1 offsets, 2 frames",
         when AVI_YUY2           => "YUY2 in rec lists without an index (scanned), 3 frames",
         when AVI_I420           => "I420 odd size, idx1, 2 frames",
         when AVI_YV12           => "YV12 odd size, idx1, 2 frames",
         when AVI_MJPEG_Audio    => "MJPEG 4:2:0 with dwStart, a dropped frame, vprp 16:9, interleaved PCM",
         when AVI_MJPEG_ODML     => "progressive 4:2:2 MJPEG over RIFF AVI and AVIX with OpenDML indexes",
         when AVI_MJPEG_No_Tables => "baseline MJPEG without DHT segments (Annex K tables), 3 frames",
         when GIF_Disposal       => "disposal 1, 2, 3 and 0, transparency, interlace, a local palette, endless loop",
         when GIF_87a            => "GIF87a without extensions, global palette, 2 frames",
         when GIF_Local_Palettes => "no global table, local palettes, comment, plain text, application, 3 loops",
         when GIF_Keyframes      => "full and partial frames with sync points at frames 0 and 3, 8 frames",
         when MKV_Raw_Laced      => "I420, PCM with all lacings, subtitle, AVC, CRC, SeekHead, cues, tags, chapters",
         when MKV_MJPEG_Unknown  => "MJPEG with header stripping in unknown-size Segment and Clusters, no cues",
         when WebM_VP8_Opus      => "WebM VP8 key and delta frames, Opus with CodecPrivate and CodecDelay, cues",
         when IVF_VP8_References =>
           "VP8 golden and altref refresh and copies, a hidden frame, 2 and 4 partitions, prob updates, 12 packets",
         when WebM_VP8_Plain     => "VP8 two groups of pictures in two Clusters with Cues, discardable frames",
         when MOV_Raw_RGB        => "QuickTime 'raw ' 24-bit RGB with even-padded rows, movie box last, 4 frames",
         when MP4_MJPEG_Audio    =>
           "JPEG and PCM: empty and media edit, ctts v1, co64, stz2, rotation matrix, pasp, 5 frames",
         when MP4_VP8_Plain      => "vp08 with vpcC, the plain VP8 sequence, movie box first, 12 frames");

   function Build (Index : Positive) return Byte_Array is
     (case Item (Index) is
         when Y4M_Bars_420       => Y4M_Stream (32, 24, "420jpeg", 25, 1, 10, Bars),
         when Y4M_Gradient_444   => Y4M_Stream (16, 16, "444", 24, 1, 8, Gradient),
         when Y4M_Block_422_Odd  => Y4M_Stream (33, 17, "422", 60, 1, 12, Moving_Block),
         when Y4M_Mono_1x1       => Y4M_Stream (1, 1, "mono", 1, 1, 3, Gradient),
         when Y4M_NTSC_420       => Y4M_Stream (64, 48, "420mpeg2", 30000, 1001, 30, Gradient),
         when Y4M_Full_Range_420 =>
           Y4M_Stream (8, 6, "420jpeg", 25, 1, 2, Bars, Extra => " XCOLORRANGE=FULL Xvendor=test"),
         when Y4M_QVGA_420       => Y4M_Stream (320, 240, "420jpeg", 25, 1, 20, Moving_Block),
         when AVI_RGB24          => AVI_Set.RGB24_Bottom_Up,
         when AVI_RGB32          => AVI_Set.RGB32_Top_Down,
         when AVI_YUY2           => AVI_Set.YUY2_No_Index,
         when AVI_I420           => AVI_Set.Planar_420 (Swap => False),
         when AVI_YV12           => AVI_Set.Planar_420 (Swap => True),
         when AVI_MJPEG_Audio    => AVI_Set.MJPEG_With_Audio,
         when AVI_MJPEG_ODML     => AVI_Set.MJPEG_Progressive_OpenDML,
         when AVI_MJPEG_No_Tables => AVI_Set.MJPEG_Without_Tables,
         when GIF_Disposal       => GIF.Encode (GIF_Set.Disposal_Animation),
         when GIF_87a            => GIF.Encode (GIF_Set.GIF87_Animation),
         when GIF_Local_Palettes => GIF.Encode (GIF_Set.Local_Palette_Animation),
         when GIF_Keyframes      => GIF.Encode (GIF_Set.Keyframe_Animation),
         when MKV_Raw_Laced      => To_Array (Matroska_Set.Raw_Laced.File),
         when MKV_MJPEG_Unknown  => To_Array (Matroska_Set.MJPEG_Unknown_Sizes.File),
         when WebM_VP8_Opus      => To_Array (Matroska_Set.WebM_VP8_Opus.File),
         when IVF_VP8_References => VP8.IVF_File (VP8.References, 44, 30),
         when WebM_VP8_Plain     => VP8.Matroska_File (VP8.Plain, 48, 32, "webm"),
         when MOV_Raw_RGB        => To_Array (MP4_Set.MOV_Raw_RGB.File),
         when MP4_MJPEG_Audio    => To_Array (MP4_Set.MP4_MJPEG_Audio.File),
         when MP4_VP8_Plain      => To_Array (MP4_Set.MP4_VP8_Plain.File));

   function Frame_Count (Index : Positive) return Natural is
     (case Item (Index) is
         when Y4M_Bars_420       => 10,
         when Y4M_Gradient_444   => 8,
         when Y4M_Block_422_Odd  => 12,
         when Y4M_Mono_1x1       => 3,
         when Y4M_NTSC_420       => 30,
         when Y4M_Full_Range_420 => 2,
         when Y4M_QVGA_420       => 20,
         when AVI_RGB24 | AVI_YUY2 | AVI_MJPEG_ODML | AVI_MJPEG_No_Tables => 3,
         when AVI_RGB32 | AVI_I420 | AVI_YV12 => 2,
         when AVI_MJPEG_Audio    => 4,
         when GIF_Disposal       => 5,
         when GIF_87a            => 2,
         when GIF_Local_Palettes => 3,
         when GIF_Keyframes      => 8,
         when MKV_Raw_Laced      => 5,
         when MKV_MJPEG_Unknown  => 6,
         when WebM_VP8_Opus      => 3,
         when IVF_VP8_References => 11,
         when WebM_VP8_Plain     => 12,
         when MOV_Raw_RGB        => 4,
         when MP4_MJPEG_Audio    => 5,
         when MP4_VP8_Plain      => 12);

   function Find (Fixture_Name : String) return Natural is
   begin
      for I in 1 .. Count loop
         if Name (I) = Fixture_Name then
            return I;
         end if;
      end loop;
      return 0;
   end Find;

end Videolib_Fixtures.Catalogue;

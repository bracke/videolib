with Videolib_Fixtures.AVI_Set;

package body Videolib_Fixtures.Catalogue is

   type Kind is
     (Y4M_Bars_420, Y4M_Gradient_444, Y4M_Block_422_Odd, Y4M_Mono_1x1, Y4M_NTSC_420, Y4M_Full_Range_420, Y4M_QVGA_420,
      AVI_RGB24, AVI_RGB32, AVI_YUY2, AVI_I420, AVI_YV12, AVI_MJPEG_Audio, AVI_MJPEG_ODML, AVI_MJPEG_No_Tables);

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
         when AVI_MJPEG_No_Tables => "avi_mjpeg_notables_16x16.avi");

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
         when AVI_MJPEG_No_Tables => "baseline MJPEG without DHT segments (Annex K tables), 3 frames");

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
         when AVI_MJPEG_No_Tables => AVI_Set.MJPEG_Without_Tables);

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
         when AVI_MJPEG_Audio    => 4);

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

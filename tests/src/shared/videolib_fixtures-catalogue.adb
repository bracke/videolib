package body Videolib_Fixtures.Catalogue is

   type Kind is
     (Y4M_Bars_420, Y4M_Gradient_444, Y4M_Block_422_Odd, Y4M_Mono_1x1, Y4M_NTSC_420, Y4M_Full_Range_420, Y4M_QVGA_420);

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
         when Y4M_QVGA_420       => "y4m_block_420_320x240.y4m");

   function Description (Index : Positive) return String is
     (case Item (Index) is
         when Y4M_Bars_420       => "eight colour bars, 4:2:0 jpeg siting, 25 fps, 10 frames",
         when Y4M_Gradient_444   => "per-plane gradients that change per frame, 4:4:4, 24 fps, 8 frames",
         when Y4M_Block_422_Odd  => "moving block, odd 33x17 size, 4:2:2, 60 fps, 12 frames",
         when Y4M_Mono_1x1       => "smallest picture, monochrome, 1 fps, 3 frames",
         when Y4M_NTSC_420       => "gradient at 30000/1001 fps, 4:2:0 mpeg2 siting, 30 frames",
         when Y4M_Full_Range_420 => "XCOLORRANGE=FULL with unknown X parameters, 2 frames",
         when Y4M_QVGA_420       => "moving block, 320x240 4:2:0, 25 fps, 20 frames (benchmark size)");

   function Build (Index : Positive) return Byte_Array is
     (case Item (Index) is
         when Y4M_Bars_420       => Y4M_Stream (32, 24, "420jpeg", 25, 1, 10, Bars),
         when Y4M_Gradient_444   => Y4M_Stream (16, 16, "444", 24, 1, 8, Gradient),
         when Y4M_Block_422_Odd  => Y4M_Stream (33, 17, "422", 60, 1, 12, Moving_Block),
         when Y4M_Mono_1x1       => Y4M_Stream (1, 1, "mono", 1, 1, 3, Gradient),
         when Y4M_NTSC_420       => Y4M_Stream (64, 48, "420mpeg2", 30000, 1001, 30, Gradient),
         when Y4M_Full_Range_420 =>
           Y4M_Stream (8, 6, "420jpeg", 25, 1, 2, Bars, Extra => " XCOLORRANGE=FULL Xvendor=test"),
         when Y4M_QVGA_420       => Y4M_Stream (320, 240, "420jpeg", 25, 1, 20, Moving_Block));

   function Frame_Count (Index : Positive) return Natural is
     (case Item (Index) is
         when Y4M_Bars_420       => 10,
         when Y4M_Gradient_444   => 8,
         when Y4M_Block_422_Odd  => 12,
         when Y4M_Mono_1x1       => 3,
         when Y4M_NTSC_420       => 30,
         when Y4M_Full_Range_420 => 2,
         when Y4M_QVGA_420       => 20);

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

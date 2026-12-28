package body Videolib_Fixtures.AVC is

   type Text is not null access constant String;

   --  Allocated once, for the case table below.
   function S (Value : String) return Text is (new String'(Value));

   --  The options of JM start with the configuration they change: "high" for its encoder.cfg, "extended" for its
   --  encoder_extended.cfg, "switch" for the latter with the coefficients of two streams to switch between.
   Table : constant Case_List :=
     [(S ("avc_444_cabac.264"), X264, Full, False, 8, 8,
       S ("-preset slow -crf 18"),
       S ("4:4:4, CABAC, B pictures"),
       S ("4ef87cdf9888207a22980c211178ad18e4128949336dd5fe7e0a6ed744f394f6"),
       S ("fae83b83157ff776616870f9ddec2eef")),
      (S ("avc_444_mbaff_cabac.264"), X264, Full, True, 8, 8,
       S ("-preset slow -crf 18 -flags +ildct+ilme -x264-params interlaced=1"),
       S ("4:4:4, CABAC, frame and field macroblocks"),
       S ("d24f0ff1557d42e8ba1e3509b055e104ecf885c5dde6840d988be31d95926040"),
       S ("f74dff595ccd3696f0b7efa5a6940c6d")),
      (S ("avc_444_10bit_mbaff_cavlc.264"), X264, Full, True, 10, 10,
       S ("-preset slow -crf 14 -flags +ildct+ilme -x264-params interlaced=1:cabac=0"),
       S ("10-bit 4:4:4, CAVLC, frame and field macroblocks"),
       S ("2163ae8d7d1ddd9dbb2e4afc6d8f762217f47adc8399dc3c82fa62fb9311f7c5"),
       S ("34857c2590a046cfdf48100ae0be5a24")),
      (S ("avc_gray_mbaff_cavlc.264"), X264, Alone, True, 8, 8,
       S ("-preset slow -crf 14 -flags +ildct+ilme -x264-params interlaced=1:cabac=0"),
       S ("gray, CAVLC, frame and field macroblocks"),
       S ("0bb0c9c65497d7259ef1d9405aad2c0a6f2c4852618e88addf70ef5304710013"),
       S ("9b920f7aadea21918a31d0d5f169b878")),
      (S ("avc_rgb.264"), X264, Green_First, False, 8, 8,
       S ("-preset slow -crf 14"),
       S ("RGB as 4:4:4 with the identity matrix, CABAC"),
       S ("e69cc4350c6744338aa9d5cb5fc2962445479e4aecb268ee19f08a914834e444"),
       S ("dd3d2306b5e7bdf629d2d05fdf2b780a")),
      (S ("avc_rgb_lossless.264"), X264_Lossless, Green_First, False, 8, 8,
       S ("-preset slow -qp 0"),
       S ("lossless RGB, CABAC"),
       S ("24fd8282d5918d4d041a767e426e41b67903598cac6f85ec61d12b756b7d0832"),
       S ("85f6957b3d0d8710ae9f6182a36d792f")),
      (S ("avc_444_lossless_mbaff_cavlc.264"), X264_Lossless, Full, True, 8, 8,
       S ("-preset slow -qp 0 -flags +ildct+ilme -x264-params interlaced=1:cabac=0"),
       S ("lossless 4:4:4, CAVLC, frame and field macroblocks"),
       S ("8610d94b17b1e648c6a4ebb6e7123f0c71aa9838eeab6c21b4895e5bbf3334d8"),
       S ("68d3857dbb52d57c3f8106e070203981")),
      (S ("avc_422_lossless.264"), X264_Lossless, Wide, False, 8, 8,
       S ("-preset slow -qp 0"),
       S ("lossless 4:2:2, CABAC"),
       S ("ea541188793a96c88ccaf653a3fbbe70b4113b1faa2f4e68c395520615ed88c8"),
       S ("1116eb8e942942c0069b18dcf5581d48")),
      (S ("avc_420_lossless_cavlc.264"), X264_Lossless, Halved, False, 8, 8,
       S ("-preset slow -qp 0 -x264-params cabac=0"),
       S ("lossless 4:2:0, CAVLC"),
       S ("3bce68a2fda834a45cd36e679b8838d5b19a9734cbee3009b18944b3a8124da9"),
       S ("e4ff0cb377445308c70f364c7fd22bc8")),
      (S ("avc_444_planes_apart.264"), JM_Decoder, Full, False, 8, 8,
       S ("high -p ProfileIDC=244 -p NumberBFrames=1 -p HierarchicalCoding=0 -p ReferenceReorder=0 -p "
          & "PocMemoryManagement=0 -p SeparateColourPlane=1 -p IntraPeriod=1 -p NumberBFrames=0 -p QPISlice=20"),
       S ("4:4:4 with planes coded apart, intra pictures"),
       S ("20ca3b2c941462761a878a4d82fed2e96c3b81beb96ca209ee115ec33895f9e3"),
       S ("f35d47bd32ab3461dd05e8f2431cc920")),
      (S ("avc_444_14_9bit.264"), JM_Decoder, Full, False, 14, 9,
       S ("high -p ProfileIDC=244 -p NumberBFrames=1 -p HierarchicalCoding=0 -p ReferenceReorder=0 -p "
          & "PocMemoryManagement=0"),
       S ("4:4:4, luma of 14 bits and chroma of 9, CABAC"),
       S ("a568836a2608ebd40de691d69c1b54d39e805729cc52156f8583b3ea5cb8c5b9"),
       S ("cd6d6a83f8d80e127ca65b2fdfccd17f")),
      (S ("avc_420_12_9bit_mbaff.264"), JM_Decoder, Halved, True, 12, 9,
       S ("high -p ProfileIDC=244 -p NumberBFrames=1 -p HierarchicalCoding=0 -p ReferenceReorder=0 -p "
          & "PocMemoryManagement=0 -p MbInterlace=1"),
       S ("4:2:0, luma of 12 bits and chroma of 9, frame and field macroblocks"),
       S ("0ffbfded53adffe2c9ad0c92ea70e493b042e6d44483f5204abac3c123182585"),
       S ("8b6282ab29b854a6485c66b9b0f86cb9")),
      (S ("avc_420_8_12bit_cavlc.264"), JM_Decoder, Halved, False, 8, 12,
       S ("high -p ProfileIDC=244 -p NumberBFrames=1 -p HierarchicalCoding=0 -p ReferenceReorder=0 -p "
          & "PocMemoryManagement=0 -p SymbolMode=0"),
       S ("4:2:0, luma of 8 bits and chroma of 12, CAVLC"),
       S ("bcd3333bbcf3d347bfde2046707260cc8883a1bda650a5f77c4095ee6ac93e6f"),
       S ("d2e77bb45ab8e3a4a1ee46dc05aa973b")),
      (S ("avc_422_9_14bit_lossless.264"), JM_Lossless, Wide, False, 9, 14,
       S ("high -p ProfileIDC=244 -p NumberBFrames=1 -p HierarchicalCoding=0 -p ReferenceReorder=0 -p "
          & "PocMemoryManagement=0 -p LosslessCoding=1 -p QPISlice=0 -p QPPSlice=0 -p QPBSlice=0"),
       S ("lossless 4:2:2, luma of 9 bits and chroma of 14"),
       S ("a36606e3a227c318feb9606c14cbcb5c18a131e1a92c40b9fde7fee22d3146f3"),
       S ("2beedb2984d54da3eed83604e7b75393")),
      (S ("avc_444_fields_lossless.264"), JM_Lossless, Full, True, 8, 8,
       S ("high -p ProfileIDC=244 -p NumberBFrames=1 -p HierarchicalCoding=0 -p ReferenceReorder=0 -p "
          & "PocMemoryManagement=0 -p LosslessCoding=1 -p QPISlice=0 -p QPPSlice=0 -p QPBSlice=0 -p "
          & "PicInterlace=1 -p SymbolMode=0"),
       S ("lossless 4:4:4 field pictures, CAVLC"),
       S ("c8fffd9428ee8be3edff5fdf473731b92572c7504a7412453495c538a6311614"),
       S ("68d3857dbb52d57c3f8106e070203981")),
      (S ("avc_partitions.264"), JM_Decoder, Halved, False, 8, 8,
       S ("extended -p QPISlice=22 -p QPPSlice=22 -p QPBSlice=22 -p PartitionMode=1 -p SliceMode=1 -p "
          & "SliceArgument=5 -p RandomIntraMBRefresh=3"),
       S ("data partitions, 4 slices a picture, intra macroblocks in P pictures, B pictures"),
       S ("02c8896d3cf64614eee24007c4b27372d85ef533b2d8240b2a3145582a4746d8"),
       S ("70a73496c0d9fb3aca9c9fbae1aa4545")),
      (S ("avc_partitions_fields.264"), JM_Decoder, Halved, True, 8, 8,
       S ("extended -p QPISlice=22 -p QPPSlice=22 -p QPBSlice=22 -p PartitionMode=1 -p PicInterlace=1"),
       S ("data partitions, field pictures"),
       S ("0659977d1588ce6fb5be1527549b328ccbc56c033c8e5b32a06c7b87346d9dec"),
       S ("49302ef2f5f1e40529564dd4eb481187")),
      (S ("avc_si.264"), JM_Decoder, Halved, False, 8, 8,
       S ("extended -p QPISlice=22 -p QPPSlice=22 -p QPBSlice=22 -p SPPicturePeriodicity=1 -p NumberBFrames=0"
          & " -p SI_FRAMES=1 -p QPSISlice=20 -p QPSPSlice=20 -p QPSP2Slice=24"),
       S ("SI slices"),
       S ("be772cebe3db3a00edb7abc87a2e50a423c96857d8fecc48f3b42d9b79f9440c"),
       S ("44b1155a257c8c5c3cb1545b4eac3e20")),
      (S ("avc_si_partitions.264"), JM_Decoder, Halved, False, 8, 8,
       S ("extended -p QPISlice=22 -p QPPSlice=22 -p QPBSlice=22 -p SPPicturePeriodicity=1 -p NumberBFrames=0"
          & " -p SI_FRAMES=1 -p PartitionMode=1 -p SliceMode=1 -p SliceArgument=6 -p QPSISlice=30 -p "
          & "QPSPSlice=30 -p QPSP2Slice=30"),
       S ("SI slices in data partitions"),
       S ("f1414756e815bd55dea60224490870e23ba1f9f4c1cb201c6b753599f770488e"),
       S ("d302ba27aed61264ad85eb2f0b459d12")),
      (S ("avc_switching.264"), JM_Encoder, Halved, False, 8, 8,
       S ("switch -p QPISlice=22 -p QPPSlice=22 -p QPBSlice=22 -p SPPicturePeriodicity=1 -p NumberBFrames=0 "
          & "-p SP2_FRAMES=1 -p SPSwitchPeriod=1 -p QPSPSlice=30 -p QPSP2Slice=28"),
       S ("switching SP slices"),
       S ("9c3af1c39a9f1a14605ad44feddaae7a10c1cfe4684c2783309195c3d27faebc"),
       S ("5c617ab9c7de1d98822bf8ec2025bc07"))];

   function Cases return Case_List is (Table);

   function Rows (Format : Planes; Plane : Positive) return Positive is
     (if Plane > 1 and then Format = Halved then Height / 2 else Height);

   function Row_Length (Format : Planes; Plane : Positive) return Positive is
     (if Plane > 1 and then Format in Halved | Wide then Width / 2 else Width);

   function Plane_Size (Format : Planes; Plane : Positive) return Positive is
     (Rows (Format, Plane) * Row_Length (Format, Plane));

   --  A soft slope and a texture that move at different speeds, and a bright square that crosses them.
   function Value (Plane, X, Y, F : Natural) return Natural is
      Column  : constant Natural := X + 3 * F;
      Texture : constant Natural :=
        ((Column * (5 + 2 * Plane) + Y * 11) mod 64 + (Column * Y / 8) mod 32) / (1 + Y / 24);
      Slope   : constant Natural := 40 + 30 * Plane + Column + Y / 2;
      In_Square : constant Boolean := X in 5 * F + 8 .. 5 * F + 27 and then Y in 2 * F + 12 .. 2 * F + 33;
   begin
      return Natural'Min (235, (if In_Square then 210 - 40 * Plane + (X + Y) mod 5 else Slope + Texture));
   end Value;

   function Raw_Frames (Format : Planes; Woven : Boolean := False) return Byte_Array is
      B : Builder;
   begin
      for F in 0 .. Frames - 1 loop
         for P in 1 .. Plane_Count (Format) loop
            for Y in 0 .. Rows (Format, P) - 1 loop
               for X in 0 .. Row_Length (Format, P) - 1 loop
                  B.U8 (Value (P - 1, X * Width / Row_Length (Format, P), Y * Height / Rows (Format, P),
                               (if Woven then 2 * F + Y mod 2 else F)));
               end loop;
            end loop;
         end loop;
      end loop;
      return B.To_Array;
   end Raw_Frames;

   function Image (N : Natural) return String is
      Text : constant String := N'Image;
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | AVC byte stream, " & Item.Content.all
      & ", " & Image (Width) & "x" & Image (Height) & ", " & Image (Frames) & " frames, oracle: "
      & (case Item.By is
            when X264 => "FFmpeg decoder MD5",
            when X264_Lossless | JM_Lossless => "exact",
            when JM_Decoder => "JM decoder MD5",
            when JM_Encoder => "JM encoder reconstruction MD5")
      & " | MIT (videolib_fixtures frames; encoded offline by "
      & (if Item.By in X264 | X264_Lossless then "FFmpeg 6.1.1" else "JM 19.1") & ") |");

end Videolib_Fixtures.AVC;

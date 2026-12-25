package body Videolib_Fixtures.FFV1 is

   use Interfaces;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;

   N_YUV420_Rice    : aliased constant String := "ffv1_yuv420_rice_32x24.mkv";
   N_YUV420_Range   : aliased constant String := "ffv1_yuv420_range_crc_slices4_gop2_33x17.mkv";
   N_YUV422_Custom  : aliased constant String := "ffv1_yuv422_custom_crc_slices6_gop3_40x30.mkv";
   N_YUV444_Rice    : aliased constant String := "ffv1_yuv444_rice_large_slices9_24x18.mkv";
   N_Gray_Custom    : aliased constant String := "ffv1_gray_custom_large_31x19.mkv";
   N_RGB_Rice       : aliased constant String := "ffv1_rgb_rice_crc_slices4_gop2_20x12.mkv";
   N_RGB_Custom     : aliased constant String := "ffv1_rgb_custom_large_slices6_36x20.mkv";
   N_RGB_Range      : aliased constant String := "ffv1_rgb_range_crc_16x16.mkv";
   N_YUV420_Rice_G  : aliased constant String := "ffv1_yuv420_rice_crc_slices4_gop4_48x32.mkv";
   N_YUV420_Two     : aliased constant String := "ffv1_yuv420_custom_large_twopass_gop2_40x24.mkv";
   N_RGB_Two        : aliased constant String := "ffv1_rgb_range_twopass_slices4_24x16.mkv";
   N_YUV411         : aliased constant String := "ffv1_yuv411_refused_32x16.mkv";
   N_YUV420_10      : aliased constant String := "ffv1_yuv420p10_refused_16x16.mkv";
   N_YUVA420        : aliased constant String := "ffv1_yuva420_refused_16x16.mkv";
   N_Version_1      : aliased constant String := "ffv1_version1_refused_16x16.mkv";

   D_YUV420_Rice    : aliased constant String := "240fd3c0a1a87c398f9230c76c64730455f579d452c30d6496be57d699f7d476";
   D_YUV420_Range   : aliased constant String := "063edf2df54649a7d15c62cf48a85ddc633833d76030e0dde9e6475fa87f4d13";
   D_YUV422_Custom  : aliased constant String := "8b6930ee3d96d41e6e70dd86056603958c10a5061cf03da6e390f0dbe5b08df4";
   D_YUV444_Rice    : aliased constant String := "8e5713df90b3c9d473e5467fad92a47d012196023866d289ddf15a578198c7c0";
   D_Gray_Custom    : aliased constant String := "9afab9563e8f7a4242b153ee542a9eabe81c16b9f2be2c19bbdf02f2a636fd67";
   D_RGB_Rice       : aliased constant String := "7a03f61b0913dbeffb364a8835c383ab3174d6332e1f1e457abf4c4be3a3fde1";
   D_RGB_Custom     : aliased constant String := "359040e715e17ce9b7b1ef2e1969379253c61a191e8d9e619deb91414b892010";
   D_RGB_Range      : aliased constant String := "8d04fbb7312de54f412677be1a7862c59110699fdf882d134bf9c353318aeea9";
   D_YUV420_Rice_G  : aliased constant String := "4380b402bc51b10b6b01e96915cfb153abdd87497338df43c87de2d5ec2aa00b";
   D_YUV420_Two     : aliased constant String := "7d7272f7cde264e729a538ef4e36d666216ecb42ee9d222154c55345c97ff06a";
   D_RGB_Two        : aliased constant String := "beb1f93a63822528832c057644acb14b097ba4a23b89b61279a1c90d9eab585a";
   D_YUV411         : aliased constant String := "38ac942ad9433f8122173b70fd68a10ec133c4d37e4b21f3b221a2c7c99255ec";
   D_YUV420_10      : aliased constant String := "df9c23ffa7893e22b4fcca5b23934e2c169c0e03a74761234b9ea13a1fa574ed";
   D_YUVA420        : aliased constant String := "36bcbf9eb958942a5d491dac908530fff4862ac008a78102f29db526928fdffa";
   D_Version_1      : aliased constant String := "d5737eb541a05e994175ec89bf2c6d29c361bd69ae89e2cd86c630b2bc069f94";

   function Cases return Case_List is
     [(N_YUV420_Rice'Access, YUV420, 32, 24, 3, Rice, False, 1, False, 1, 3, False, D_YUV420_Rice'Access),
      (N_YUV420_Range'Access, YUV420, 33, 17, 4, Range_Default, True, 4, True, 2, 3, False, D_YUV420_Range'Access),
      (N_YUV422_Custom'Access, YUV422, 40, 30, 5, Range_Custom, False, 6, True, 3, 3, False, D_YUV422_Custom'Access),
      (N_YUV444_Rice'Access, YUV444, 24, 18, 3, Rice, True, 9, False, 1, 3, False, D_YUV444_Rice'Access),
      (N_Gray_Custom'Access, Gray, 31, 19, 3, Range_Custom, True, 1, False, 1, 3, False, D_Gray_Custom'Access),
      (N_RGB_Rice'Access, RGB, 20, 12, 4, Rice, False, 4, True, 2, 3, False, D_RGB_Rice'Access),
      (N_RGB_Custom'Access, RGB, 36, 20, 3, Range_Custom, True, 6, False, 1, 3, False, D_RGB_Custom'Access),
      (N_RGB_Range'Access, RGB, 16, 16, 2, Range_Default, False, 1, True, 1, 3, False, D_RGB_Range'Access),
      (N_YUV420_Rice_G'Access, YUV420, 48, 32, 8, Rice, False, 4, True, 4, 3, False, D_YUV420_Rice_G'Access),
      (N_YUV420_Two'Access, YUV420, 40, 24, 4, Range_Custom, True, 1, True, 2, 3, True, D_YUV420_Two'Access),
      (N_RGB_Two'Access, RGB, 24, 16, 3, Range_Default, False, 4, False, 1, 3, True, D_RGB_Two'Access),
      (N_YUV411'Access, YUV411, 32, 16, 1, Range_Default, False, 1, False, 1, 3, False, D_YUV411'Access),
      (N_YUV420_10'Access, YUV420_10, 16, 16, 1, Range_Default, False, 1, False, 1, 3, False, D_YUV420_10'Access),
      (N_YUVA420'Access, YUVA420, 16, 16, 1, Range_Default, False, 1, False, 1, 3, False, D_YUVA420'Access),
      (N_Version_1'Access, YUV420, 16, 16, 1, Range_Default, False, 1, False, 1, 1, False, D_Version_1'Access)];

   function Plane_Count (Kind : Layout) return Positive is
     (case Kind is
         when Gray => 1,
         when YUVA420 => 4,
         when others => 3);

   function Plane_Width (Kind : Layout; Plane : Positive; Width : Positive) return Positive is
     (if Plane in 2 .. 3 then
        (case Kind is
            when YUV420 | YUV422 | YUV420_10 | YUVA420 => (Width + 1) / 2,
            when YUV411 => (Width + 3) / 4,
            when others => Width)
      else Width);

   function Plane_Height (Kind : Layout; Plane : Positive; Height : Positive) return Positive is
     (if Plane in 2 .. 3 and then Kind in YUV420 | YUV420_10 | YUVA420 then (Height + 1) / 2 else Height);

   function Pixel (Kind : Layout; Plane : Positive; X, Y : Natural; Frame : Natural) return Natural is
      Hash  : constant Unsigned_32 :=
        (Unsigned_32 (X) * 7_919 + Unsigned_32 (Y) * 104_729 + Unsigned_32 (Frame) * 1_000_003
         + Unsigned_32 (Plane) * 65_537) * 2_654_435_761;
      Value : Natural;
   begin
      if (X / 8 + Y / 4 + Frame) mod 3 = 0 then
         --  Flat blocks: long runs of equal samples.
         Value := (40 + 60 * Plane + 10 * Frame) mod 256;
      elsif ((X + Y) / 5) mod 2 = 0 then
         --  Smooth gradients: small residuals.
         Value := (X * 9 + Y * 5 + Frame * 3 + Plane * 50) mod 256;
      else
         --  Noise: large residuals and escape codes.
         Value := Natural (Shift_Right (Hash, 24));
      end if;
      return (if Kind = YUV420_10 then Value * 4 + Natural (Shift_Right (Hash, 8) and 3) else Value);
   end Pixel;

   function Raw_Frames (Item : Case_Info) return Byte_Array is
      B : Builder;
   begin
      for F in 0 .. Item.Frames - 1 loop
         if Item.Kind = RGB then
            --  bgr0: B, G, R and a zero byte per pixel; planes 1 to 3 are G, B, R.
            for Y in 0 .. Item.Height - 1 loop
               for X in 0 .. Item.Width - 1 loop
                  U8 (B, Pixel (RGB, 2, X, Y, F));
                  U8 (B, Pixel (RGB, 1, X, Y, F));
                  U8 (B, Pixel (RGB, 3, X, Y, F));
                  U8 (B, 0);
               end loop;
            end loop;
         else
            for P in 1 .. Plane_Count (Item.Kind) loop
               for Y in 0 .. Plane_Height (Item.Kind, P, Item.Height) - 1 loop
                  for X in 0 .. Plane_Width (Item.Kind, P, Item.Width) - 1 loop
                     if Item.Kind = YUV420_10 then
                        U16_LE (B, Pixel (Item.Kind, P, X, Y, F));
                     else
                        U8 (B, Pixel (Item.Kind, P, X, Y, F));
                     end if;
                  end loop;
               end loop;
            end loop;
         end if;
      end loop;
      return To_Array (B);
   end Raw_Frames;

   function Image (N : Natural) return String is
      S : constant String := N'Image;
   begin
      return S (S'First + 1 .. S'Last);
   end Image;

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | FFV1 version " & Image (Item.Level)
      & ", " & Pixel_Format_Name (Item.Kind) & ", "
      & (case Item.Entropy is
            when Rice => "Golomb-Rice", when Range_Default => "range coder", when Range_Custom => "custom table")
      & (if Item.Large_Context then ", large contexts" else "") & ", " & Image (Item.Slices) & " slice"
      & (if Item.Slices > 1 then "s" else "") & (if Item.Slice_CRC then " with CRCs" else "")
      & (if Item.GOP > 1 then ", key every" & Item.GOP'Image else "") & (if Item.Two_Pass then ", two-pass" else "")
      & ", " & Image (Item.Frames) & " frames"
      & (if Supported (Item.Kind) and then Item.Level = 3 then "" else " (refused)")
      & " | MIT (videolib_fixtures frames; encoded offline by FFmpeg 6.1.1) |");

   function Pixel_Format_Name (Kind : Layout) return String is
     (case Kind is
         when YUV420    => "yuv420p",
         when YUV422    => "yuv422p",
         when YUV444    => "yuv444p",
         when Gray      => "gray",
         when RGB       => "bgr0",
         when YUV411    => "yuv411p",
         when YUV420_10 => "yuv420p10le",
         when YUVA420   => "yuva420p");

   ----------------------------------------------------------------------------------------------------------
   --  A range encoder: the inverse of the decoder of RFC 9043 section 3.8.1.

   type Transition is array (0 .. 255) of Natural;

   --  RFC 9043 section 3.8.1.5.
   Default_Transition : constant Transition := [
        0,   0,   0,   0,   0,   0,   0,   0,  20,  21,  22,  23,  24,  25,  26,  27,
       28,  29,  30,  31,  32,  33,  34,  35,  36,  37,  37,  38,  39,  40,  41,  42,
       43,  44,  45,  46,  47,  48,  49,  50,  51,  52,  53,  54,  55,  56,  56,  57,
       58,  59,  60,  61,  62,  63,  64,  65,  66,  67,  68,  69,  70,  71,  72,  73,
       74,  75,  75,  76,  77,  78,  79,  80,  81,  82,  83,  84,  85,  86,  87,  88,
       89,  90,  91,  92,  93,  94,  94,  95,  96,  97,  98,  99, 100, 101, 102, 103,
      104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 114, 115, 116, 117, 118,
      119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133, 133,
      134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147, 148, 149,
      150, 151, 152, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163, 164,
      165, 166, 167, 168, 169, 170, 171, 171, 172, 173, 174, 175, 176, 177, 178, 179,
      180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 190, 191, 192, 194, 194,
      195, 196, 197, 198, 199, 200, 201, 202, 202, 204, 205, 206, 207, 208, 209, 209,
      210, 211, 212, 213, 215, 215, 216, 217, 218, 219, 220, 220, 222, 223, 224, 225,
      226, 227, 227, 229, 229, 230, 231, 232, 234, 234, 235, 236, 237, 238, 239, 240,
      241, 242, 243, 244, 245, 246, 247, 248, 248,   0,   0,   0,   0,   0,   0,   0];

   type State_Array is array (Natural range <>) of Natural;

   Max_Record : constant := 4_096;

   type Encoder is record
      Data  : Byte_Array (1 .. Max_Record) := [others => 0];
      Count : Natural := 0;
      Low   : Natural := 0;
      Span  : Natural := 16#FF00#;
      One   : Transition := Default_Transition;
      Zero  : Transition := [others => 0];
   end record;

   procedure Set_Transitions (E : in out Encoder; One : Transition) is
   begin
      E.One := One;
      E.Zero := [others => 0];
      for I in 1 .. 255 loop
         E.Zero (I) := (256 - One (256 - I)) mod 256;
      end loop;
   end Set_Transitions;

   procedure Put_Rac (E : in out Encoder; State : in out Natural; Bit : Boolean) is
      Off : constant Natural := E.Span * State / 256;
   begin
      if Bit then
         E.Low := E.Low + (E.Span - Off);
         E.Span := Off;
         State := E.One (State);
      else
         E.Span := E.Span - Off;
         State := E.Zero (State);
      end if;
      if E.Low >= 16#1_0000# then
         --  The carry runs into the bytes already written.
         E.Low := E.Low - 16#1_0000#;
         declare
            I : Natural := E.Count;
         begin
            loop
               if E.Data (Ada.Streams.Stream_Element_Offset (I)) = 255 then
                  E.Data (Ada.Streams.Stream_Element_Offset (I)) := 0;
                  I := I - 1;
               else
                  E.Data (Ada.Streams.Stream_Element_Offset (I)) := E.Data (Ada.Streams.Stream_Element_Offset (I)) + 1;
                  exit;
               end if;
            end loop;
         end;
      end if;
      while E.Span < 256 loop
         E.Span := E.Span * 256;
         E.Count := E.Count + 1;
         E.Data (Ada.Streams.Stream_Element_Offset (E.Count)) := Ada.Streams.Stream_Element (E.Low / 256);
         E.Low := (E.Low mod 256) * 256;
      end loop;
   end Put_Rac;

   --  The inverse of Figure 21.
   procedure Put_Symbol (E : in out Encoder; States : in out State_Array; Value : Integer; Signed : Boolean) is
      A   : constant Natural := abs Value;
      Exp : Natural := 0;
   begin
      Put_Rac (E, States (States'First), Value = 0);
      if Value = 0 then
         return;
      end if;
      while 2 ** (Exp + 1) <= A loop
         Exp := Exp + 1;
      end loop;
      for I in 0 .. Exp - 1 loop
         Put_Rac (E, States (States'First + 1 + Natural'Min (I, 9)), True);
      end loop;
      Put_Rac (E, States (States'First + 1 + Natural'Min (Exp, 9)), False);
      for I in reverse 0 .. Exp - 1 loop
         Put_Rac (E, States (States'First + 22 + Natural'Min (I, 9)), (A / 2 ** I) mod 2 = 1);
      end loop;
      if Signed then
         Put_Rac (E, States (States'First + 11 + Natural'Min (Exp, 10)), Value < 0);
      end if;
   end Put_Symbol;

   --  The value of the coded number, so that a decoder reading zeros beyond it finds every symbol.
   procedure Finish (E : in out Encoder) is
   begin
      E.Count := E.Count + 1;
      E.Data (Ada.Streams.Stream_Element_Offset (E.Count)) := Ada.Streams.Stream_Element (E.Low / 256);
      E.Count := E.Count + 1;
      E.Data (Ada.Streams.Stream_Element_Offset (E.Count)) := Ada.Streams.Stream_Element (E.Low mod 256);
   end Finish;

   --  MSB-first CRC-32 with polynomial 16#04C1_1DB7# and initial value 0 (RFC 9043 section 4.9.3).
   function CRC (Data : Byte_Array) return Unsigned_32 is
      R : Unsigned_32 := 0;
   begin
      for B of Data loop
         R := R xor Shift_Left (Unsigned_32 (B), 24);
         for Bit in 1 .. 8 loop
            R := (if (R and 16#8000_0000#) /= 0 then Shift_Left (R, 1) xor 16#04C1_1DB7# else Shift_Left (R, 1));
         end loop;
      end loop;
      return R;
   end CRC;

   function Configuration_Record (Item : Parameters) return Byte_Array is
      E      : Encoder;
      States : State_Array (0 .. 31) := [others => 128];

      procedure U (Value : Natural) is
      begin
         Put_Symbol (E, States, Value, False);
      end U;

      procedure B (Value : Boolean) is
      begin
         Put_Rac (E, States (0), Value);
      end B;

      --  One QuantizationTable as runs of len - 1 (section 4.1), with its own states.
      procedure Table (Runs : State_Array) is
         Table_States : State_Array (0 .. 31) := [others => 128];
      begin
         for R of Runs loop
            Put_Symbol (E, Table_States, R - 1, False);
         end loop;
      end Table;

      Custom : Transition := Default_Transition;
   begin
      Set_Transitions (E, Default_Transition);
      U (Item.Version);
      U (Item.Micro_Version);
      U (Item.Coder_Type);
      if Item.Coder_Type = 2 then
         for I in 1 .. 255 loop
            if Default_Transition (I) < 200 then
               Custom (I) := Default_Transition (I) + 1;
            end if;
            Put_Symbol (E, States, Custom (I) - Default_Transition (I), True);
         end loop;
      end if;
      U (Item.Colorspace);
      U (Item.Bits);
      B (Item.Chroma_Planes);
      U (Item.Log2_H);
      U (Item.Log2_V);
      B (Item.Extra_Plane);
      U (Item.Num_H - 1);
      U (Item.Num_V - 1);
      U (Item.Set_Count);
      for I in 1 .. Item.Set_Count loop
         if Item.Overlong_Run then
            Table ([100, 100]);
         elsif Item.Many_Contexts then
            Table ([1 .. 128 => 1]);
         else
            Table ([1, 1, 1, 1, 1, 123]);
         end if;
         if Item.Many_Contexts then
            Table ([1 .. 128 => 1]);
         else
            Table ([1, 1, 126]);
         end if;
         if Item.Many_Contexts then
            --  255 x 255 x 255 / 2 contexts.
            Table ([1 .. 128 => 1]);
         else
            Table ([1 => 128]);
         end if;
         for J in 4 .. 5 loop
            Table ([1 => 128]);
         end loop;
      end loop;
      for I in 1 .. Item.Set_Count loop
         B (False);
      end loop;
      U (Item.EC);
      U (Item.Intra);
      Finish (E);
      declare
         Body_Bytes : constant Byte_Array := E.Data (1 .. Ada.Streams.Stream_Element_Offset (E.Count));
         Check      : constant Unsigned_32 := CRC (Body_Bytes) xor (if Item.Bad_CRC then 1 else 0);
      begin
         return Body_Bytes & [Ada.Streams.Stream_Element (Shift_Right (Check, 24)),
                              Ada.Streams.Stream_Element (Shift_Right (Check, 16) and 255),
                              Ada.Streams.Stream_Element (Shift_Right (Check, 8) and 255),
                              Ada.Streams.Stream_Element (Check and 255)];
      end;
   end Configuration_Record;

end Videolib_Fixtures.FFV1;

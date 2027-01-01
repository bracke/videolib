with Ada.Numerics.Long_Elementary_Functions;
with Ada.Streams;
with Interfaces;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Internal.Fine_Transforms;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Testing.Support;
with Videolib.Testing.VC3_Writer;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.MP4;

package body Videolib.Testing.Test_Professional is

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element_Offset;
   use type VC3_Writer.Sampling;
   use type VC3_Writer.Transparency;

   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Readers renames Videolib.Readers;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   overriding function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("Production formats: ProRes, VC-3, MXF"));

   --  A QuickTime file of one picture.
   function QuickTime_Of (Packet : Videolib_Fixtures.Builder; Tag : String; Width, Height : Positive) return Byte_Array
   is
      package F4 renames Videolib_Fixtures.MP4;
      V : F4.Track_Spec;
      M : F4.Movie_Spec;
   begin
      V.Sample_Entry := F4.Visual_Entry (Tag, Width, Height);
      V.Samples.Append (F4.Sample'(Data => Packet, Duration => 40, Sync => True, others => <>));
      M.Brand := "qt  ";
      M.Tracks.Append (V);
      return Videolib_Fixtures.To_Array (F4.Build (M).File);
   end QuickTime_Of;

   --  Where the file of a coded case is.
   function Coded_Path (Name : String) return String is ("fixtures/coded/" & Name);

   --  Whether two pictures have the same samples.
   function Same_Pictures (Left, Right : Frames.Frame) return Boolean is
      use type Ada.Streams.Stream_Element_Array;
      use type Videolib.Pixel_Formats.Pixel_Format;
      Result : Boolean := Frames.Info (Left).Layout.Format = Frames.Info (Right).Layout.Format;

      procedure Compare_Planes (Plane : Videolib.Pixel_Formats.Plane_Number) is
         procedure With_Left (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
            procedure With_Right (Other : Byte_Array; Its_Layout : Videolib.Pixel_Formats.Plane_Layout) is
               A, B : Byte_Offset;
            begin
               for Y in 0 .. Layout.Height - 1 loop
                  A := Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride);
                  B := Other'First + Byte_Offset (Byte_Count (Y) * Its_Layout.Stride);
                  Result := Result
                    and then Data (A .. A + Byte_Offset (Layout.Width * Layout.Element_Bytes) - 1)
                             = Other (B .. B + Byte_Offset (Its_Layout.Width * Its_Layout.Element_Bytes) - 1);
               end loop;
            end With_Right;
         begin
            Frames.Read_Plane (Right, Plane, With_Right'Access);
         end With_Left;
      begin
         Frames.Read_Plane (Left, Plane, With_Left'Access);
      end Compare_Planes;
   begin
      if Result then
         for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (Left).Layout.Format) loop
            Compare_Planes (P);
         end loop;
      end if;
      return Result;
   end Same_Pictures;

   --  The first picture of a file.
   procedure First_Picture
     (Data : Byte_Array; Workers : Positive; Picture : out Frames.Frame; Status : out Status_Code)
   is
      R : Readers.Reader;
      D : Decoders.Decoder;
      P : Videolib.Packets.Packet;
   begin
      Picture := Frames.Null_Frame;
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, Status);
      if Status = Ok then
         Decoders.Configure (D, Readers.Inspect (R).Tracks (1), Readers.Container (R), Defaults, Status,
                             Workers => Workers);
      end if;
      if Status = Ok then
         Readers.Next_Packet (R, P, Status);
      end if;
      if Status = Ok then
         Decoders.Submit (D, P, Status);
      end if;
      if Status = Ok then
         Decoders.Receive (D, Picture, Status);
      end if;
      Decoders.Close (D);
      Readers.Close (R);
   end First_Picture;

   ------------------------------------------------------------------------------------------------------------
   --  VC-3

   procedure VC3_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use VC3_Writer;

      procedure Check_Spec (Item : Spec) is
         Label  : constant String :=
           "VC-3" & Item.Id'Image & Item.Width'Image & " x" & Item.Height'Image & Item.Bits'Image & " bits "
           & Item.Chroma'Image & (if Item.RGB then " RGB" else "") & " " & Item.Alpha'Image
           & (if Item.Mixed then " mixed" else "");
         Packet : Videolib_Fixtures.Builder;
         Want   : Picture;
         Got    : Frames.Frame;
         S      : Status_Code;
         Worst  : Long_Float := 0.0;
         Plane_At : Positive := 1;

         procedure Compare (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
            At_B  : Byte_Offset;
            Value : Natural;
         begin
            for Y in 0 .. Layout.Height - 1 loop
               for X in 0 .. Layout.Width - 1 loop
                  At_B :=
                    Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride + Byte_Count (X * Layout.Element_Bytes));
                  Value := Natural (Data (At_B));
                  if Layout.Element_Bytes = 2 then
                     Value := Value + 256 * Natural (Data (At_B + 1));
                  end if;
                  Worst := Long_Float'Max (Worst, abs (Long_Float (Value) - Sample (Want, Plane_At, X, Y)));
               end loop;
            end loop;
         end Compare;
      begin
         Write (Item, Packet, Want);
         for Workers in 1 .. 2 loop
            First_Picture (QuickTime_Of (Packet, "AVdn", Item.Width, Item.Height), Workers, Got, S);
            Check_Status (S, Ok, Label);
            if S = Ok then
               for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (Got).Layout.Format) loop
                  Plane_At := Positive (P);
                  Worst := 0.0;
                  Frames.Read_Plane (Got, P, Compare'Access);
                  --  Colours computed from rounded YCbCr are farther from those computed without rounding.
                  Check (Worst < (if Item.RGB and then Plane_At < 4 then 2.0 else 0.51),
                         Label & " plane" & P'Image & Worst'Image);
               end loop;
               Check (Frames.Info (Got).Visible_Height = Item.Height, Label & ": height");
            end if;
         end loop;
         Free (Want);
      end Check_Spec;

      type Fixed is record
         Id, Width, Height, Bits, Unit, Fill : Natural;
      end record;
      type Fixed_List is array (Positive range <>) of Fixed;

      --  The IDs whose frames, and fields, have one size only.
      Fixed_Sizes : constant Fixed_List :=
        [(1235, 1920, 1080, 10, 917_504, 9), (1237, 1920, 1080, 8, 606_208, 6), (1238, 1920, 1080, 8, 917_504, 9),
         (1241, 1920, 1080, 10, 458_752, 9), (1242, 1920, 1080, 8, 303_104, 6), (1243, 1920, 1080, 8, 458_752, 9),
         (1244, 1440, 1080, 8, 303_104, 6), (1250, 1280, 720, 10, 458_752, 9), (1251, 1280, 720, 8, 458_752, 9),
         (1252, 1280, 720, 8, 303_104, 6), (1253, 1920, 1080, 8, 188_416, 1), (1256, 1920, 1080, 10, 1_835_008, 9),
         (1258, 960, 720, 8, 212_992, 6), (1259, 1440, 1080, 8, 417_792, 6), (1260, 1440, 1080, 8, 835_584, 9)];
   begin
      for F of Fixed_Sizes loop
         Check_Spec
           ((Id => F.Id, Width => F.Width, Height => F.Height, Bits => F.Bits, Unit_Bytes => F.Unit, Fill => F.Fill,
             Chroma => (if F.Id = 1256 then Full else Half), Checksum => F.Id mod 2 = 0, others => <>));
      end loop;
      Check_Spec ((Id => 1260, Width => 1440, Height => 1080, Unit_Bytes => 835_584, Mixed => True, Seed => 2,
                   others => <>));
      Check_Spec ((Id => 1256, Width => 1920, Height => 1080, Bits => 10, Unit_Bytes => 1_835_008, Chroma => Full,
                   RGB => True, Seed => 2, others => <>));
      --  Those for every size.
      for Id in 1271 .. 1274 loop
         for Seed in 1 .. 3 loop
            Check_Spec ((Id => Id, Width => 272, Height => 130 + 6 * Seed,
                         Bits => (if Id = 1271 then 8 + 2 * (Seed - 1) else 8),
                         Seed => Seed, others => <>));
         end loop;
         Check_Spec ((Id => Id, Width => 256, Height => 120, Bits => (if Id = 1271 then 12 else 8), Chroma => Quarter,
                      Checksum => True, Seed => 4, others => <>));
      end loop;
      for Seed in 1 .. 3 loop
         for Colours in Boolean loop
            Check_Spec ((Id => 1270, Width => 256, Height => 144, Bits => 6 + 2 * Seed, Chroma => Full, RGB => Colours,
                         Seed => Seed, others => <>));
         end loop;
      end loop;
      --  Transparency.
      for Bits in 4 .. 6 loop
         Check_Spec ((Id => 1270, Width => 256, Height => 128, Bits => 2 * Bits, Chroma => Full, Alpha => Coded,
                      Seed => Bits, others => <>));
         for Plain_Bit in 0 .. 1 loop
            Check_Spec ((Id => 1270, Width => 260, Height => 128, Bits => 2 * Bits, Chroma => Full,
                         RGB => Plain_Bit = 1, Alpha => Exact, Plain_Bit => Plain_Bit, Seed => Bits, others => <>));
         end loop;
         Check_Spec ((Id => (if Bits = 4 then 1272 else 1271), Width => 256, Height => 128, Bits => 2 * Bits,
                      Alpha => Coded, Seed => Bits, others => <>));
         Check_Spec ((Id => (if Bits = 4 then 1273 else 1271), Width => 256, Height => 128, Bits => 2 * Bits,
                      Chroma => Quarter, Alpha => Coded, Seed => Bits, others => <>));
      end loop;
   end VC3_Pictures;

   ------------------------------------------------------------------------------------------------------------
   --  The transform

   --  SMPTE RDD 36, Annex A: the errors of the inverse transform against one in floating point.
   procedure Transform_Accuracy (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Transforms renames Videolib.Internal.Fine_Transforms;
      use type Interfaces.Unsigned_32;

      type Matrix is array (0 .. 7, 0 .. 7) of Long_Float;

      --  The orthogonal cosine transform.
      Basis : constant Matrix :=
        [for F in 0 .. 7 =>
           [for X in 0 .. 7 =>
              (if F = 0 then Ada.Numerics.Long_Elementary_Functions.Sqrt (0.125)
               else 0.5 * Ada.Numerics.Long_Elementary_Functions.Cos
                            (Long_Float ((2 * X + 1) * F) * Ada.Numerics.Pi / 16.0))]];

      function "*" (Left, Right : Matrix) return Matrix is
         Result : Matrix := [others => [others => 0.0]];
      begin
         for R in 0 .. 7 loop
            for K in 0 .. 7 loop
               for C in 0 .. 7 loop
                  Result (R, C) := Result (R, C) + Left (R, K) * Right (K, C);
               end loop;
            end loop;
         end loop;
         return Result;
      end "*";

      Turned : constant Matrix := [for F in 0 .. 7 => [for X in 0 .. 7 => Basis (X, F)]];
      State  : Interfaces.Unsigned_32;

      --  The generator of IEEE Std 1180-1990.
      function Next (Low, High : Natural) return Integer is
         Part : Interfaces.Unsigned_32;
      begin
         State := State * 1_103_515_245 + 12_345;
         Part := State and 16#7FFF_FFFE#;
         return Integer (Long_Float'Truncation
                           (Long_Float (Part) / Long_Float (16#7FFF_FFFF#) * Long_Float (Low + High + 1))) - Low;
      end Next;

      function Clipped (Value : Long_Float) return Long_Float is
        (Long_Float'Max (-256.0, Long_Float'Min (256.0, Value)));

      Blocks : constant := 10_000;
      --  What a value of the transform is divided by: the coefficients are in eighths, and 8 digits are kept.
      Unit   : constant := 8.0 * 256.0;

      procedure Measure (Low, High : Natural; Sign : Integer) is
         Peak, All_Mean, All_Square : Long_Float := 0.0;
         Mean, Square               : Matrix := [others => [others => 0.0]];
         Pixels, Wanted             : Matrix;
         Item                       : Transforms.Block;
         Error                      : Long_Float;
         Label                      : constant String := "range" & Low'Image & High'Image & Sign'Image & ":";
      begin
         State := 1;
         for Number in 1 .. Blocks loop
            for R in 0 .. 7 loop
               for C in 0 .. 7 loop
                  Pixels (R, C) := Long_Float (Sign * Next (Low, High)) / 8.0;
               end loop;
            end loop;
            Pixels := Basis * Pixels * Turned;
            for R in 0 .. 7 loop
               for C in 0 .. 7 loop
                  Pixels (R, C) := Long_Float'Max
                    (-2_048.0, Long_Float'Min (2_047.75, Long_Float'Rounding (4.0 * Pixels (R, C)) / 4.0));
                  Item (8 * R + C) := Interfaces.Integer_32 (8.0 * Pixels (R, C));
               end loop;
            end loop;
            Wanted := Turned * Pixels * Basis;
            Transforms.Inverse (Item, -8);
            for R in 0 .. 7 loop
               for C in 0 .. 7 loop
                  Error := Clipped (Long_Float (Item (8 * R + C)) / Unit) - Clipped (Wanted (R, C));
                  Peak := Long_Float'Max (Peak, abs Error);
                  Mean (R, C) := Mean (R, C) + Error;
                  Square (R, C) := Square (R, C) + Error ** 2;
               end loop;
            end loop;
         end loop;
         for R in 0 .. 7 loop
            for C in 0 .. 7 loop
               All_Mean := All_Mean + Mean (R, C) / (64.0 * Long_Float (Blocks));
               All_Square := All_Square + Square (R, C) / (64.0 * Long_Float (Blocks));
               Check (abs Mean (R, C) / Long_Float (Blocks) <= 0.0015, Label & " the mean error of a pixel");
               Check (Square (R, C) / Long_Float (Blocks) <= 0.002, Label & " the mean square error of a pixel");
            end loop;
         end loop;
         Check (Peak <= 0.15, Label & " the largest error" & Peak'Image);
         Check (abs All_Mean <= 0.000_15, Label & " the mean error" & All_Mean'Image);
         Check (All_Square <= 0.001, Label & " the mean square error" & All_Square'Image);
      end Measure;
   begin
      for Sign in Integer range -1 .. 1 when Sign /= 0 loop
         Measure (2_048, 2_047, Sign);
         Measure (40, 40, Sign);
         Measure (2_400, 2_400, Sign);
      end loop;
   end Transform_Accuracy;

   ------------------------------------------------------------------------------------------------------------
   --  Damage and limits

   --  Damaged pictures give a status or a picture, the same with one task and with several, and leave no memory.
   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Coded renames Videolib_Fixtures.Coded;
      use type Coded.Group;
      use type Interfaces.Unsigned_64;
      Random       : Interfaces.Unsigned_64 := 16#2545_F491_4F6C_DD1D#;
      Failed, Runs : Natural := 0;

      function Next (Bound : Positive) return Natural is
      begin
         Random := Random xor Interfaces.Shift_Left (Random, 13);
         Random := Random xor Interfaces.Shift_Right (Random, 7);
         Random := Random xor Interfaces.Shift_Left (Random, 17);
         return Natural (Interfaces.Shift_Right (Random, 16) mod Interfaces.Unsigned_64 (Bound));
      end Next;

      --  The first picture of a file.
      function First_Packet (Name : String) return Byte_Array is
         R : Readers.Reader;
         P : Videolib.Packets.Packet;
         S : Status_Code;
      begin
         Readers.Open_File (R, Coded_Path (Name), Readers.Default_Options, Defaults, S);
         if S = Ok then
            Readers.Next_Packet (R, P, S);
         end if;
         Check_Status (S, Ok, Name);
         return Videolib.Packets.Payload (P);
      end First_Packet;
   begin
      for Item of Coded.Cases
        when Item.Kind in Coded.Studio | Coded.Deep_Studio | Coded.Full_Studio
          and then Item.Name (1 .. 3) /= "mxf"
      loop
         declare
            Whole : constant Byte_Array := First_Packet (Item.Name.all);
            Tag   : constant String := (if Item.Name (1 .. 3) = "dnx" then "AVdh" else "apcn");
            Bad   : Byte_Array (1 .. Whole'Length);
            Last  : Byte_Offset;
         begin
            for Round in 1 .. 40 loop
               Bad := Whole;
               Last := Bad'Last;
               if Round mod 8 = 0 then
                  Last := 1 + Byte_Offset (Next (Positive (Bad'Last)));
               else
                  for Change in 1 .. 1 + Round mod 4 loop
                     --  The headers every second time.
                     Bad (1 + Byte_Offset (Next (if Round mod 2 = 0 then Integer'Min (700, Bad'Length)
                                                 else Bad'Length))) := Byte (Next (256));
                  end loop;
               end if;
               declare
                  B     : Videolib_Fixtures.Builder;
                  Got   : array (1 .. 2) of Frames.Frame;
                  S     : array (1 .. 2) of Status_Code;
                  Label : constant String := Item.Name.all & " round" & Round'Image;
               begin
                  B.Bytes (Bad (1 .. Last));
                  for W in Got'Range loop
                     First_Picture
                       (QuickTime_Of (B, Tag, Item.Width, Item.Height), 1 + 2 * (W - 1), Got (W), S (W));
                  end loop;
                  Runs := Runs + 1;
                  Failed := Failed + Boolean'Pos (S (1) /= Ok);
                  Check (S (1) = S (2), Label & ": one task and several agree" & S (1)'Image & S (2)'Image);
                  Check (S (1) in Ok | Malformed | Truncated | Unsupported_Feature | Unsupported_Codec | Over_Limit
                                  | Need_Input,
                         Label & ": " & S (1)'Image);
                  if S (1) = Ok and then S (2) = Ok then
                     Check (Same_Pictures (Got (1), Got (2)), Label & ": the same picture");
                  end if;
               end;
            end loop;
         end;
      end loop;
      Check (Failed > Runs / 4 and then Failed < Runs,
             "the damage was noticed" & Failed'Image & " times of" & Runs'Image);
   end Damage;

   --  Pictures beyond the limits are refused before memory is taken.
   procedure Bounds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (Name : String) is
         R      : Readers.Reader;
         D      : Decoders.Decoder;
         P      : Videolib.Packets.Packet;
         F      : Frames.Frame;
         S      : Status_Code;
         Small  : Videolib.Limits.Limit_Set := Defaults;
         Live   : Byte_Count;
         Peak   : Byte_Count;
      begin
         for Way in 1 .. 3 loop
            Small := Defaults;
            case Way is
               when 1      => Small.Max_Side := 100;
               when 2      => Small.Max_Session_Memory := 20_000;
               when others => Small.Max_Frame_Pixels := 5_000;
            end case;
            Readers.Open_File (R, Coded_Path (Name), Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, Name);
            Decoders.Configure (D, Readers.Inspect (R).Tracks (1), Readers.Container (R), Small, S, Workers => 2);
            if S = Ok then
               Readers.Next_Packet (R, P, S);
               Decoders.Submit (D, P, S);
            end if;
            if S = Ok then
               Decoders.Receive (D, F, S);
            end if;
            Check (S in Over_Limit | Out_Of_Memory, Name & " beyond limit" & Way'Image & ": " & S'Image);
            Decoders.Close (D);
            Decoders.Accounting (D, Live, Peak);
            Check (Live = 0 and then Peak <= Small.Max_Session_Memory, Name & ": memory" & Live'Image & Peak'Image);
            Readers.Close (R);
         end loop;
      end Check_File;
   begin
      Check_File ("prores_hq.mov");
      Check_File ("dnxhr_hqx.mov");
      Check_File ("dnxhr_hq.mxf");
   end Bounds;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Transform_Accuracy'Access, "M30-01 the transform is as exact as SMPTE RDD 36 asks");
      Register_Routine (T, Damage'Access, "M30-03 ProRes and VC-3: damaged pictures");
      Register_Routine (T, Bounds'Access, "M30-03 ProRes and VC-3: limits");
      Register_Routine (T, VC3_Pictures'Access, "M30-02 VC-3: every compression ID, against the standard's formulas");
   end Register_Tests;

end Videolib.Testing.Test_Professional;

with Interfaces;
with Videolib.Internal.Codecs.MPEG4_Samples;

package body Videolib.Internal.Codecs.MPEG4_Headers is

   use Interfaces;
   use MPEG4_Bits;
   use MPEG4_Pictures;
   use MPEG4_Samples;

   subtype Reason_Text is String (1 .. 40);

   function Padded (Text : String) return Reason_Text is
     (Text & [1 .. Reason_Text'Length - Text'Length => ' ']);

   --  The bits that hold a value below Limit.
   function Bits_For (Limit : Positive) return Positive is
      Count : Positive := 1;
   begin
      while 2 ** Count < Limit loop
         Count := Count + 1;
      end loop;
      return Count;
   end Bits_For;

   ---------------------------------------------------------------------------------------------------------------

   procedure Read_Matrix (S : in out Bit_Source; Matrix : in out MPEG4_Tables.Weight_Matrix) is
      Value : Natural;
      Last  : Natural := 0;
      Ended : Boolean := False;
   begin
      for Place of MPEG4_Tables.Zigzag_Scan loop
         if not Ended then
            Value := Read (S, 8);
            Ended := Value = 0;
            if not Ended then
               Last := Value;
            end if;
         end if;
         Matrix (Place) := Last;
      end loop;
   end Read_Matrix;

   --  define_vop_complexity_estimation_header.
   procedure Read_Estimation (S : in out Bit_Source; Item : in out Layer) is
      Method : constant Natural := Read (S, 2);

      procedure Count (Into : in out Natural; Flags : Positive; Bits : Positive := 8) is
      begin
         for I in 1 .. Flags loop
            if Flag (S) then
               Into := Into + Bits;
            end if;
         end loop;
      end Count;
   begin
      if Method >= 2 then
         return;
      end if;
      if not Flag (S) then
         Count (Item.Estimate_All, 6);
      end if;
      if not Flag (S) then
         Count (Item.Estimate_All, 1);
         Count (Item.Estimate_Inter, 2);
         Count (Item.Estimate_All, 1);
      end if;
      Skip (S, 1);
      if not Flag (S) then
         Count (Item.Estimate_All, 3);
         Count (Item.Estimate_All, 1, Bits => 4);
      end if;
      if not Flag (S) then
         Count (Item.Estimate_Inter, 2);
         Count (Item.Estimate_B, 1);
         Count (Item.Estimate_Inter, 3);
      end if;
      Skip (S, 1);
      if Method = 1 then
         Count (Item.Estimate_All, 1);
         Count (Item.Estimate_Inter, 1);
      end if;
   end Read_Estimation;

   procedure Read_Layer (S : in out Bit_Source; Item : in out Layer; Report : out Fault_Report) is
      Next    : Layer;
      Version : Natural := 1;
      Code    : Natural;

      procedure Refuse (Text : String) is
      begin
         Report := (Not_Supported, Padded (Text));
      end Refuse;
   begin
      Report := (None, Padded (""));
      Skip (S, 1);
      Next.Kind := Read (S, 8);
      if Next.Kind in 14 | 15 then
         Refuse ("studio profile");
         return;
      end if;
      if Flag (S) then
         Version := Read (S, 4);
         Skip (S, 3);
      end if;
      Code := Read (S, 4);
      Next.Aspect_Known := Code in 1 .. 5 | 15;
      case Code is
         when 2 => Next.Aspect_Width := 12; Next.Aspect_Height := 11;
         when 3 => Next.Aspect_Width := 10; Next.Aspect_Height := 11;
         when 4 => Next.Aspect_Width := 16; Next.Aspect_Height := 11;
         when 5 => Next.Aspect_Width := 40; Next.Aspect_Height := 33;
         when 15 =>
            declare
               Across : constant Natural := Read (S, 8);
               Down   : constant Natural := Read (S, 8);
            begin
               Next.Aspect_Known := Across > 0 and then Down > 0;
               if Next.Aspect_Known then
                  Next.Aspect_Width := Across;
                  Next.Aspect_Height := Down;
               end if;
            end;
         when others => null;
      end case;
      Next.Control_Known := Flag (S);
      if Next.Control_Known then
         Skip (S, 2);
         Next.Low_Delay := Flag (S);
         if Flag (S) then
            --  Buffer sizes and rates with their markers.
            Skip (S, 79);
         end if;
      end if;
      if Read (S, 2) /= Natural'(0) then
         Refuse ("shapes other than rectangles");
         return;
      end if;
      Skip (S, 1);
      Code := Read (S, 16);
      if Code = 0 then
         Report := (Damaged, Padded ("time resolution 0"));
         return;
      end if;
      Next.Resolution := Code;
      Next.Increment_Bits := Bits_For (Code);
      Skip (S, 1);
      if Flag (S) then
         Skip (S, Next.Increment_Bits);
      end if;
      Skip (S, 1);
      Next.Width := Read (S, 13);
      Skip (S, 1);
      Next.Height := Read (S, 13);
      Skip (S, 1);
      Next.Interlaced := Flag (S);
      --  obmc_disable: encoders are known to clear it without using the tool, which no object type has.
      Skip (S, 1);
      Code := Read (S, (if Version = 1 then 1 else 2));
      if Code = 1 then
         Refuse ("static sprites");
         return;
      elsif Code = 2 then
         Next.Global_Motion := True;
         Code := Read (S, 6);
         if Code > 3 then
            Report := (Damaged, Padded ("more than three warping points"));
            return;
         end if;
         Next.Points := Code;
         Next.Accuracy := Read (S, 2);
         if Flag (S) then
            Refuse ("brightness change of sprites");
            return;
         end if;
      elsif Code = 3 then
         Report := (Damaged, Padded ("reserved sprite mode"));
         return;
      end if;
      if Flag (S) then
         --  The fields may state what holds without them.
         declare
            Precision : constant Natural := Read (S, 4);
            Depth     : constant Natural := Read (S, 4);
         begin
            if Precision /= 5 or else Depth /= 8 then
               Refuse ("samples of more than 8 bits");
               return;
            end if;
         end;
      end if;
      Next.MPEG_Quantization := Flag (S);
      if Next.MPEG_Quantization then
         if Flag (S) then
            Read_Matrix (S, Next.Intra_Matrix);
         end if;
         if Flag (S) then
            Read_Matrix (S, Next.Inter_Matrix);
         end if;
      end if;
      Next.Quarter_Sample := Version /= 1 and then Flag (S);
      if not Flag (S) then
         Read_Estimation (S, Next);
      end if;
      Next.Resync := not Flag (S);
      Next.Partitioned := Flag (S);
      Next.Reversible := Next.Partitioned and then Flag (S);
      if Version /= 1 then
         if Flag (S) then
            Refuse ("NEWPRED");
            return;
         elsif Flag (S) then
            Refuse ("reduced resolution");
            return;
         end if;
      end if;
      if Flag (S) then
         --  Some encoders write this bit without a meaningful header after it: sampling factors of 0.
         declare
            Probe : Bit_Source := S;
            Zeros : Boolean := False;
         begin
            Skip (Probe, 6);
            for I in 1 .. 4 loop
               Zeros := Zeros or Read (Probe, 5) = Natural'(0);
            end loop;
            if not Zeros then
               Refuse ("enhancement layers");
               return;
            end if;
         end;
      end if;
      if S.Overrun or else Next.Width = 0 or else Next.Height = 0 then
         Report := (Damaged, Padded ("layer header"));
         return;
      end if;
      Next.Known := True;
      Item := Next;
   end Read_Layer;

   ---------------------------------------------------------------------------------------------------------------

   procedure Read_Marks (S : in out Bit_Source; Item : in out Encoder_Marks) is
      Text   : String (1 .. 255);
      Length : Natural := 0;

      --  The number at Place, which moves past it; -1 if there is none.
      procedure Number (Place : in out Positive; Value : out Integer) is
      begin
         Value := -1;
         while Place <= Length and then Text (Place) in '0' .. '9' and then Value < 10_000_000 loop
            Value := 10 * Integer'Max (0, Value) + Character'Pos (Text (Place)) - Character'Pos ('0');
            Place := Place + 1;
         end loop;
      end Number;

      function Starts (Prefix : String; At_Place : Positive := 1) return Boolean is
        (At_Place + Prefix'Length - 1 <= Length and then Text (At_Place .. At_Place + Prefix'Length - 1) = Prefix);

      Place : Positive;
      Value : Integer;
   begin
      while Length < Text'Last and then Left (S) >= 8 and then Peek (S, 23) /= 0 loop
         Length := Length + 1;
         Text (Length) := Character'Val (Natural'(Read (S, 8)));
      end loop;
      if Starts ("DivX") then
         Place := 5;
         Number (Place, Value);
         if Value >= 0 and then (Starts ("Build", Place) or else Starts ("b", Place)) then
            Item.DivX_Version := Value;
            Place := Place + (if Starts ("Build", Place) then 5 else 1);
            Number (Place, Item.DivX_Build);
         end if;
      elsif Starts ("XviD") then
         Place := 5;
         Number (Place, Item.Xvid_Build);
      elsif Starts ("Lavc") then
         declare
            Parts : array (1 .. 3) of Integer := [others => 0];
         begin
            Place := 5;
            for P of Parts loop
               Number (Place, Value);
               P := Integer'Min (255, Integer'Max (0, Value));
               exit when not Starts (".", Place);
               Place := Place + 1;
            end loop;
            Item.Lavc_Build := 65_536 * Parts (1) + 256 * Parts (2) + Parts (3);
         end;
      elsif Starts ("FFmpeg") then
         --  "FFmpeg0.4.6b4718" or "FFmpeg v0.4.6 / libavcodec build: 4718": the number at the end.
         Place := Length + 1;
         while Place > 7 and then Text (Place - 1) in '0' .. '9' loop
            Place := Place - 1;
         end loop;
         Number (Place, Item.Lavc_Build);
      elsif Text (1 .. Length) = "ffmpeg" then
         Item.Lavc_Build := 4_600;
      end if;
   end Read_Marks;

   function Known_Errors (Item : Encoder_Marks; Tag : String; Current : Layer) return Workarounds is
      Marks    : Encoder_Marks := Item;
      Unmarked : constant Boolean := Item.Xvid_Build < 0 and then Item.DivX_Version < 0 and then Item.Lavc_Build < 0;
      Result   : Workarounds;
   begin
      if Unmarked and then Tag in "XVID" | "XVIX" | "RMP4" | "ZMP4" | "SIPP" then
         Marks.Xvid_Build := 0;
      elsif Unmarked and then Tag = "DIVX" and then Current.Kind = 0 and then not Current.Control_Known then
         Marks.DivX_Version := 400;
      end if;
      --  Xvid writes a DivX mark too, for players that look for one.
      if Marks.Xvid_Build >= 0 and then Marks.DivX_Version >= 0 then
         Marks.DivX_Version := -1;
         Marks.DivX_Build := -1;
      end if;

      Result.Always_Field_Flag := Tag = "XVIX";
      Result.Time_Steps_Back := Tag = "UMP4";
      Result.Short_Trajectory := Marks.DivX_Version = 500 and then Marks.DivX_Build = 413;
      Result.Field_Chroma := Marks.DivX_Version >= 0;
      if Marks.DivX_Version > 502 and then Marks.DivX_Build < 1_814 then
         Result.Chroma := Tabled;
      elsif (Marks.DivX_Version >= 500 and then Marks.DivX_Build < 1_814) or else Marks.Xvid_Build in 0 .. 1 then
         Result.Chroma := Sticky;
      end if;
      Result.True_Edges :=
        Marks.Xvid_Build in 0 .. 12 or else Marks.Lavc_Build in 0 .. 4_669 or else Marks.DivX_Version in 0 .. 499;
      Result.Wide_DC := Marks.Xvid_Build in 0 .. 32 or else Marks.Lavc_Build in 0 .. 4_712;
      Result.Whole_Direct := Marks.Lavc_Build in 0 .. 4_654 or else Marks.DivX_Version >= 0;
      return Result;
   end Known_Errors;

   ---------------------------------------------------------------------------------------------------------------
   --  Global motion (clause 7.8).

   type Trajectory is array (0 .. 2) of Vector;

   procedure Read_Trajectory
     (S : in out Bit_Source; Points : Point_Count; Errors : Workarounds; Item : out Trajectory; Valid : out Boolean)
   is
      --  dmv_length: 00 is 0, 010 to 110 are 1 to 5, then each further 1 adds one, up to 14.
      procedure Read_Part (Value : out Component) is
         Length : Natural;
         Bits   : Natural;
      begin
         Value := 0;
         if Peek (S, 2) = 0 then
            Skip (S, 2);
            return;
         elsif Peek (S, 3) < 7 then
            Length := Read (S, 3);
            Length := Length - 1;
         else
            Skip (S, 3);
            Length := 6;
            while Length < 14 and then Flag (S) loop
               Length := Length + 1;
            end loop;
            if Length = 14 and then Flag (S) then
               Valid := False;
               return;
            end if;
         end if;
         Bits := Read (S, Length);
         Value := (if Bits >= 2 ** (Length - 1) then Bits else Bits - 2 ** Length + 1);
      end Read_Part;
   begin
      Item := [others => Zero];
      Valid := True;
      for I in 0 .. Points - 1 loop
         Read_Part (Item (I).X);
         if not Errors.Short_Trajectory then
            Skip (S, 1);
         end if;
         Read_Part (Item (I).Y);
         Skip (S, 1);
         exit when not Valid;
      end loop;
   end Read_Trajectory;

   function Warping (Move : Trajectory; Current : Layer; Errors : Workarounds) return Global_Motion is

      type Pair is array (1 .. 2) of Integer_64;

      function "+" (V : Vector) return Pair is ([Integer_64 (V.X), Integer_64 (V.Y)]);

      --  Rounded to the nearest, halves away from zero.
      function Divide (A, B : Integer_64) return Integer_64 is
        (if A >= 0 then (A + B / 2) / B else (A - B / 2) / B);

      W : constant Integer_64 := Integer_64 (Current.Width);
      H : constant Integer_64 := Integer_64 (Current.Height);
      --  Units of a sample's position, and what makes 16ths of them.
      A : constant Integer_64 := 2 ** (Current.Accuracy + 1);
      R : constant Integer_64 := 16 / A;

      Alpha, Beta : Natural := 0;
      Moves       : array (Trajectory'Range) of Pair;
      Corner      : array (Trajectory'Range) of Pair := [others => [0, 0]];
      Result      : Global_Motion;

      --  The virtual corner at a distance of Size, a power of two, on the axis of Point and on the other one.
      function Extended (Point : Positive; Length, Size : Integer_64) return Pair is
         V : Pair;
      begin
         for Axis in Pair'Range loop
            declare
               Along : constant Integer_64 := (if Axis = Point then 16 * Length else 0);
               Base  : constant Integer_64 := (if Axis = Point then 16 * Size else 0);
            begin
               V (Axis) :=
                 Base + Divide ((Length - Size) * R * Corner (0) (Axis) + Size * (R * Corner (Point) (Axis) - Along),
                                Length);
            end;
         end loop;
         return V;
      end Extended;
   begin
      for I in Trajectory'Range loop
         Moves (I) := +Move (I);
         for Axis in Pair'Range loop
            Corner (I) (Axis) :=
              (if I = Axis then A * (if Axis = 1 then W else H) else 0)
              + (if Errors.Short_Trajectory then 1 else A / 2)
                * (Moves (0) (Axis) + (if I > 0 then Moves (I) (Axis) else 0));
         end loop;
      end loop;
      Result.Luma.Accuracy := Current.Accuracy + 1;
      Result.Chroma.Accuracy := Current.Accuracy + 1;

      if Current.Points <= 1 then
         Result.Luma :=
           (X | Y => 0, Dxx | Dyy => A, Dxy | Dyx => 0, Shift => 0, Accuracy => Current.Accuracy + 1);
         Result.Chroma := Result.Luma;
         if Current.Points = 1 then
            Result.Luma.X := Corner (0) (1);
            Result.Luma.Y := Corner (0) (2);
            --  Half of it, its fraction kept.
            Result.Chroma.X := MPEG4_Samples.Floor (Corner (0) (1), 1);
            Result.Chroma.Y := MPEG4_Samples.Floor (Corner (0) (2), 1);
            if Corner (0) (1) mod 4 = 1 then
               Result.Chroma.X := Result.Chroma.X + 1;
            end if;
            if Corner (0) (2) mod 4 = 1 then
               Result.Chroma.Y := Result.Chroma.Y + 1;
            end if;
         end if;
         return Result;
      end if;

      Alpha := 1;
      while 2 ** Alpha < Current.Width loop
         Alpha := Alpha + 1;
      end loop;
      while 2 ** Beta < Current.Height loop
         Beta := Beta + 1;
      end loop;
      declare
         W2     : constant Integer_64 := 2 ** Alpha;
         H2     : constant Integer_64 := 2 ** Beta;
         Rho    : constant Natural := 3 - Current.Accuracy;
         Across : constant Pair := Extended (1, W, W2);
         Down   : constant Pair := Extended (2, H, H2);
         X0     : constant Integer_64 := R * Corner (0) (1);
         Y0     : constant Integer_64 := R * Corner (0) (2);
         M      : constant Natural := Natural'Min (Alpha, Beta);
         W3     : constant Integer_64 := 2 ** (Alpha - M);
         H3     : constant Integer_64 := 2 ** (Beta - M);
         Shift  : constant Natural := (if Current.Points = 2 then Alpha + Rho else Alpha + Beta + Rho - M);
         Scale  : constant Integer_64 := (if Current.Points = 2 then W2 else W2 * H3);
         G      : Warp_Position renames Result.Luma;
      begin
         if Current.Points = 2 then
            --  Rotation and zoom: the second axis is at a right angle to the first.
            G.Dxx := Across (1) - X0;
            G.Dyx := Across (2) - Y0;
            G.Dxy := -G.Dyx;
            G.Dyy := G.Dxx;
         else
            G.Dxx := (Across (1) - X0) * H3;
            G.Dxy := (Down (1) - X0) * W3;
            G.Dyx := (Across (2) - Y0) * H3;
            G.Dyy := (Down (2) - Y0) * W3;
         end if;
         G.Shift := Shift;
         G.X := Corner (0) (1) * 2 ** Shift + 2 ** (Shift - 1);
         G.Y := Corner (0) (2) * 2 ** Shift + 2 ** (Shift - 1);
         --  Chroma samples lie between four luma samples: twice the distances and half a luma sample more.
         Result.Chroma :=
           (X        => G.Dxx + G.Dxy + 2 * Scale * X0 - 16 * Scale + 2 ** (Shift + 1),
            Y        => G.Dyx + G.Dyy + 2 * Scale * Y0 - 16 * Scale + 2 ** (Shift + 1),
            Dxx      => 4 * G.Dxx, Dxy => 4 * G.Dxy, Dyx => 4 * G.Dyx, Dyy => 4 * G.Dyy,
            Shift    => Shift + 2,
            Accuracy => Current.Accuracy + 1);
      end;
      return Result;
   end Warping;

   function Mean_Vector
     (From           : Global_Motion;
      Column, Row    : Natural;
      Quarter_Sample : Boolean;
      Forward_Code   : Positive;
      Errors         : Workarounds) return Vector
   is
      Quarter : constant Natural := (if Quarter_Sample then 1 else 0);
      G     : Warp_Position renames From.Luma;
      Unit  : constant Integer_64 := 2 ** (G.Shift + G.Accuracy);
      Limit : constant Integer_64 := 2 ** (Forward_Code + 4);
      Fine  : constant Natural := G.Accuracy + 7 - Quarter;

      --  The mean over the macroblock of how far the warped position lies from the sample.
      function Mean (Start, By_Column, By_Row : Integer_64) return Component is
         First : constant Integer_64 := Start + By_Column * Integer_64 (16 * Column) + By_Row * Integer_64 (16 * Row);
         Sum   : Integer_64 := 0;
      begin
         for J in Integer_64 range 0 .. 15 loop
            for I in Integer_64 range 0 .. 15 loop
               Sum := Sum + MPEG4_Samples.Floor (First + By_Column * I + By_Row * J, G.Shift);
            end loop;
         end loop;
         Sum := MPEG4_Samples.Floor (Sum + 2 ** (Fine - 1) - (if Sum > 0 then 0 else 1), Fine);
         return Component (Integer_64'Max (-Limit, Integer_64'Min (Limit - 1, Sum)));
      end Mean;

      --  The offset of a mere translation, rounded towards zero.
      function Offset (Start : Integer_64) return Component is
         Value : constant Integer_64 := MPEG4_Samples.Floor (Start, G.Shift) / 2 ** (G.Accuracy - 1 - Quarter);
      begin
         return Component (Integer_64'Max (-Limit, Integer_64'Min (Limit - 1, Value)));
      end Offset;
   begin
      if Errors.Short_Trajectory and then G.Dxx = Unit and then G.Dyy = Unit and then G.Dxy = 0 and then G.Dyx = 0
        and then G.Accuracy > Quarter
      then
         return (X => Offset (G.X), Y => Offset (G.Y));
      end if;
      return (X => Mean (G.X, G.Dxx - Unit, G.Dxy), Y => Mean (G.Y, G.Dyx, G.Dyy - Unit));
   end Mean_Vector;

   ---------------------------------------------------------------------------------------------------------------

   procedure Read_Group (S : in out Bit_Source; Seconds : out Natural) is
      Hours   : constant Natural := Read (S, 5);
      Minutes : constant Natural := Read (S, 6);
      Mark    : constant Natural := Read (S, 1) with Unreferenced;
   begin
      Seconds := 3_600 * Hours + 60 * Minutes + Read (S, 6);
   end Read_Group;

   procedure Read_Plane
     (S : in out Bit_Source; Current : in out Layer; Errors : Workarounds; Item : out Plane_Header;
      Report : out Fault_Report)
   is
      Thresholds : constant array (0 .. 7) of Natural range 0 .. 99 := [99, 13, 15, 17, 19, 21, 23, 0];
      Move       : Trajectory;
      Valid      : Boolean;
      Picture    : Plane_Header;

      --  Find the number of time bits after which there are a marker, a coded picture and threshold 0.
      procedure Correct_Time_Bits is
         Rounded : constant Boolean :=
           Picture.Kind = Predicted or else (Picture.Kind = Sprite and then Current.Global_Motion);
      begin
         for Bits in 1 .. 16 loop
            if (Rounded and then (Peek (S, Bits + 6) and 2#11_0111#) = 2#11_0000#)
              or else (not Rounded and then (Peek (S, Bits + 5) and 2#1_1111#) = 2#1_1000#)
            then
               Current.Increment_Bits := Bits;
               return;
            end if;
         end loop;
      end Correct_Time_Bits;
   begin
      Item := (others => <>);
      Report := (None, Padded (""));
      Picture.Kind := Picture_Kind'Val (Natural'(Read (S, 2)));
      while Picture.Seconds < 100_000 and then Flag (S) loop
         Picture.Seconds := Picture.Seconds + 1;
      end loop;
      Skip (S, 1);
      if (Peek (S, Current.Increment_Bits + 1) and 1) = 0 then
         Correct_Time_Bits;
      end if;
      Picture.Increment := Read (S, Current.Increment_Bits);
      Skip (S, 1);
      Picture.Coded := Flag (S);
      if S.Overrun then
         Report := (Damaged, Padded ("picture header"));
         return;
      elsif not Picture.Coded then
         Item := Picture;
         return;
      end if;
      if Picture.Kind = Predicted or else (Picture.Kind = Sprite and then Current.Global_Motion) then
         Picture.Rounding := Read (S, 1);
      end if;
      Skip (S, Current.Estimate_All + (if Picture.Kind = Intra then 0 else Current.Estimate_Inter)
               + (if Picture.Kind = Bidirectional then Current.Estimate_B else 0));
      Picture.DC_Threshold := Thresholds (Read (S, 3));
      if Current.Interlaced then
         Picture.Top_First := Flag (S);
         Picture.Alternate := Flag (S);
      end if;
      if Picture.Kind = Sprite and then Current.Global_Motion then
         Read_Trajectory (S, Current.Points, Errors, Move, Valid);
         if not Valid then
            Report := (Damaged, Padded ("global motion"));
            return;
         end if;
         Picture.Global := Warping (Move, Current, Errors);
      end if;
      Picture.Quantizer := Read (S, 5);
      if Picture.Kind /= Intra then
         Picture.Forward_Code := Read (S, 3);
      end if;
      if Picture.Kind = Bidirectional then
         Picture.Backward_Code := Read (S, 3);
      end if;
      if S.Overrun or else Picture.Quantizer = 0 or else Picture.Forward_Code = 0 or else Picture.Backward_Code = 0
      then
         Report := (Damaged, Padded ("picture header"));
         return;
      end if;
      Item := Picture;
   end Read_Plane;

   procedure Skip_Extension
     (S : in out Bit_Source; Current : Layer; Errors : Workarounds; Kind : Picture_Kind)
   is
      Move  : Trajectory;
      Valid : Boolean;
   begin
      while not S.Overrun and then Flag (S) loop
         null;
      end loop;
      Skip (S, 1 + Current.Increment_Bits + 1 + 2 + 3);
      if Kind = Sprite and then Current.Global_Motion then
         Read_Trajectory (S, Current.Points, Errors, Move, Valid);
      end if;
      if Kind /= Intra then
         Skip (S, 3);
      end if;
      if Kind = Bidirectional then
         Skip (S, 3);
      end if;
   end Skip_Extension;

end Videolib.Internal.Codecs.MPEG4_Headers;

separate (Videolib.Internal.Codecs.AVC)
procedure Decode_Slice
  (Codec  : in out AVC_Decoder;
   Source : in out Bit_Source;
   Header : Slice_Header;
   Lists  : Reference_Lists;
   Parts  : in out Partition_Set;
   Result : out Outcome)
is
   use type AVC_Layers.Transform_Kind;
   use AVC_Entropy;
   use Samples;

   PPS       : Picture_Parameters renames Codec.Picture_Sets (Header.Picture_Set);
   Pic       : Picture renames Codec.Pool (Codec.Current);
   --  The plane that the slice belongs to when the planes are coded apart, else 0. Within the slice, planes and
   --  components are numbered from it.
   Colour    : constant Plane_Index := Header.Colour_Plane;
   MBs       : Macroblock_Array renames Codec.Grids (Colour).Macroblocks.all;
   Contexts  : Context_Array renames Codec.Grids (Colour).Contexts.all;
   Motions   : Motion_Array renames Pic.Motions (Colour).all;
   Width     : constant Positive := Codec.Active.Width_MBs;
   Total     : constant Positive := Width * Codec.Active.Height_MBs / (if Header.Field then 2 else 1);
   Slice     : constant Positive := Codec.Slices;
   Arithmetic    : constant Boolean := PPS.Arithmetic;
   --  QpBdOffset of luma.
   QP_Offset     : constant Natural := 6 * (Codec.Active.Bit_Depth - 8);
   --  4:4:4 video codes Cb and Cr as it does luma: planes 0 .. Last_Luma are coded so, and planes
   --  1 .. Last_Chroma as subsampled chroma is.
   Full          : constant Boolean := Codec.Active.Chroma_Format = 3;
   Last_Luma     : constant Plane_Index := (if Full then 2 else 0);
   --  Rows of 4x4 blocks in the chroma of a macroblock, which are two blocks wide, and the last plane.
   Chroma_Rows   : constant Natural := (if Full then 0 else 2 * Codec.Active.Chroma_Format);
   Last_Chroma   : constant Plane_Index := (if Chroma_Rows = 0 then 0 else 2);
   subtype Chroma_Block is Natural range 0 .. 7;

   Engine    : Arithmetic_Decoder;

   --  The coefficients that the slice has, in scanning order; of 8x8 blocks, four times as many.
   Sent_Scan : constant Scan_Range :=
     (if Work = Parsing then (Header.Layer.Scan_First, Header.Layer.Scan_Last) else Whole_Scan);
   --  Whether it belongs to a layer above the lowest one.
   Upper     : constant Boolean := Work = Parsing and then Header.Layer.Scalable;

   function Depth_Of (P : Plane_Index) return Positive is
     (if P = 0 then Codec.Active.Bit_Depth else Codec.Active.Chroma_Depth);

   ---------------------------------------------------------------------------------------------------------------
   --  Block geometry.

   --  6.4.3: luma4x4BlkIdx to raster order and back; the mapping is its own inverse.
   type Block_Map is array (Block_Index) of Block_Index;
   Raster : constant Block_Map := [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15];

   --  Clauses 8.5.6 and 8.5.7: scanning order to raster order. Scaling lists always use the zig-zag scans.
   Zig_Zag_4x4 : AVC_Tables.Small_List renames AVC_Tables.Zig_Zag_4x4;
   Zig_Zag_8x8 : AVC_Tables.Small_List renames AVC_Tables.Zig_Zag_8x8;

   ---------------------------------------------------------------------------------------------------------------
   --  Scaling (8.5.9).

   type Scale_4x4 is array (Natural range 0 .. 5, Natural range 0 .. 5, Block_Index) of Natural;
   type Scale_8x8 is array (Natural range 0 .. 5, Natural range 0 .. 5, Natural range 0 .. 63) of Natural;
   Level_Scale_4x4 : Scale_4x4;
   Level_Scale_8x8 : Scale_8x8;

   procedure Prepare_Scales is
      Weights : constant Scaling_Lists := Active_Lists (Codec.Active, PPS);
      type Small_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 2) of Positive;
      Adjust_4x4 : constant Small_Adjust :=
        [[10, 16, 13], [11, 18, 14], [13, 20, 16], [14, 23, 18], [16, 25, 20], [18, 29, 23]];
      type Large_Adjust is array (Natural range 0 .. 5, Natural range 0 .. 5) of Positive;
      Adjust_8x8 : constant Large_Adjust :=
        [[20, 18, 32, 19, 25, 24], [22, 19, 35, 21, 28, 26], [26, 23, 42, 24, 33, 31], [28, 25, 45, 26, 35, 33],
         [32, 28, 51, 30, 40, 38], [36, 32, 58, 34, 46, 43]];
      I, J, Kind : Natural;
   begin
      for K in Block_Index loop
         I := Zig_Zag_4x4 (K) / 4;
         J := Zig_Zag_4x4 (K) mod 4;
         Kind := (if I mod 2 = 0 and then J mod 2 = 0 then 0 elsif I mod 2 = 1 and then J mod 2 = 1 then 1 else 2);
         for List in 0 .. 5 loop
            for M in 0 .. 5 loop
               Level_Scale_4x4 (List, M, Zig_Zag_4x4 (K)) := Weights (List) (K) * Adjust_4x4 (M, Kind);
            end loop;
         end loop;
      end loop;
      for K in 0 .. 63 loop
         I := Zig_Zag_8x8 (K) / 8;
         J := Zig_Zag_8x8 (K) mod 8;
         Kind :=
           (if I mod 4 = 0 and then J mod 4 = 0 then 0
            elsif I mod 2 = 1 and then J mod 2 = 1 then 1
            elsif I mod 4 = 2 and then J mod 4 = 2 then 2
            elsif (I mod 4 = 0 and then J mod 2 = 1) or else (I mod 2 = 1 and then J mod 4 = 0) then 3
            elsif (I mod 4 = 0 and then J mod 4 = 2) or else (I mod 4 = 2 and then J mod 4 = 0) then 4
            else 5);
         for List in 0 .. (if Is_Full (Codec.Active) then 5 else 1) loop
            for M in 0 .. 5 loop
               Level_Scale_8x8 (List, M, Zig_Zag_8x8 (K)) := Weights (6 + List) (K) * Adjust_8x8 (M, Kind);
            end loop;
         end loop;
      end loop;
   end Prepare_Scales;

   --  Value / 2 ** Bits, rounded down.
   function Floor_Shift (Value : Integer_64; Bits : Natural) return Integer_64 is
     ((Value - Value mod 2 ** Bits) / 2 ** Bits);

   --  Level * Scale * 2 ** (QP / 6) / 2 ** Bits, rounded: the form of equations 8-321, 8-322, 8-336, 8-337,
   --  8-356 and 8-357.
   function Scaled (Level : Integer; Scale, QP, Bits : Natural) return Coefficient is
      Product : constant Integer_64 := Integer_64 (Level) * Integer_64 (Scale);
      Up      : constant Integer := QP / 6 - Bits;
   begin
      if Up >= 0 then
         return Confined (Product * 2 ** Up);
      else
         declare
            Rounded : constant Integer_64 := Product + 2 ** (-Up - 1);
         begin
            return Confined ((Rounded - Rounded mod 2 ** (-Up)) / 2 ** (-Up));
         end;
      end if;
   end Scaled;

   ---------------------------------------------------------------------------------------------------------------
   --  The macroblock being decoded.

   --  Serial is mbAddr. Address is the place of the macroblock in every array of them: arrays are laid out as
   --  the frame is, where the macroblock rows of the two fields of a field picture, and the top and bottom
   --  macroblocks of the pairs of an adaptive frame, alternate.
   Adaptive   : constant Boolean := Header.Adaptive;
   Own_Parity : constant Parity := (if Header.Bottom then 1 else 0);
   First_Serial : constant Natural := (if Header.Adaptive then 2 else 1) * Header.First_MB;
   Serial     : Natural := (if Work = Rebuilding then Codec.Layer.First else First_Serial);
   Address    : Natural := 0;
   Grouped    : constant Boolean := PPS.Groups.Count > 1;
   Decoded    : Natural := 0;
   --  The place in units of macroblocks of the field for field macroblocks, else of the frame.
   MB_X, MB_Y : Natural := 0;
   --  Whether it is a field macroblock, and of which field.
   MB_Field   : Boolean := Header.Field;
   MB_Parity  : Parity := Own_Parity;
   Luma_Stride   : Positive := Pic.Planes (0).Stride;
   Chroma_Stride : Positive := Pic.Planes (1).Stride;

   --  mbAddr of the macroblock at a place.
   function Serial_Of (Place : Natural) return Natural is
     (if Adaptive then 2 * ((Place / (2 * Width)) * Width + Place mod Width) + (Place / Width) mod 2
      elsif Header.Field then (Place / (2 * Width)) * Width + Place mod Width
      else Place);

   function Scan_4x4 (Position : Natural) return Natural is
     (if MB_Field then AVC_Tables.Field_Scan_4x4 (Position) else AVC_Tables.Zig_Zag_4x4 (Position));
   function Scan_8x8 (Position : Natural) return Natural is
     (if MB_Field then AVC_Tables.Field_Scan_8x8 (Position) else AVC_Tables.Zig_Zag_8x8 (Position));

   --  Neighbouring macroblocks (6.4.12). In an adaptive frame the left one depends on the row of 4x4 blocks:
   --  Left_MB holds it for each row, with the row of its blocks in Left_Row, and Corner_MB and Corner_Row the
   --  neighbour of the sample above and to the left of the first sample of each row.
   Has_A, Has_B, Has_C, Has_D : Boolean := False;
   Index_B, Index_C : Integer := 0;
   subtype Block_Row is Natural range 0 .. 3;
   type Row_Indices is array (Block_Row) of Integer;
   type Row_Rows is array (Block_Row) of Block_Row;
   Left_MB, Corner_MB   : Row_Indices := [others => 0];
   Left_Row, Corner_Row : Row_Rows := [others => 0];
   QP         : Integer range -36 .. 51 := Header.QP;
   Changed_QP : Boolean := False;

   --  256 values for each plane coded as luma is.
   Coefficients : Residual (0 .. 256 * (Last_Luma + 1) - 1) := [others => 0];
   Chroma_Coefficients : Residual (0 .. 255) := [others => 0];
   --  The blocks of Coefficients (16 for each plane by raster order, or 0, 4, 8, 12 for 8x8 blocks) and of
   --  Chroma_Coefficients (Cb then Cr) that hold anything.
   type Block_Flags is array (Natural range <>) of Boolean;
   Luma_Filled   : Block_Flags (0 .. 16 * (Last_Luma + 1) - 1) := [others => False];
   Chroma_Filled : Block_Flags (0 .. 15) := [others => False];

   Block : Coefficient_Block;

   procedure Bad (Detail : String; Kind : Verdict := Malformed) is
   begin
      if Result.Kind = Fine then
         Result := Failure (Kind, Detail & " in macroblock" & Address'Image);
      end if;
   end Bad;

   --  In a layer that is rebuilt, the macroblocks of other layers' slices count that a slice like this one would hold
   --  (F.8.3.2).
   function In_Slice (Other : Integer) return Boolean is
     (Other >= 0
      and then
        (if Work = Rebuilding
         then MBs (Other).Slice /= 0 and then Serial_Of (Other) >= First_Serial
              and then (not Grouped or else Codec.Groups (Serial_Of (Other)) = Codec.Groups (Serial))
         else MBs (Other).Slice = Slice));

   --  Find the macroblock and its neighbours from Serial and, in an adaptive frame, MB_Field.
   procedure Locate is
      Pair, Above, Row : Natural;

      --  The macroblock and block row that hold a luma line of the pair at First.
      procedure Find (First : Natural; Line : Natural; MB : out Integer; Block : out Block_Row) is
      begin
         if MBs (First).Field then
            MB := First + (Line mod 2) * Width;
            Block := Line / 8;
         else
            MB := First + (Line / 16) * Width;
            Block := (Line mod 16) / 4;
         end if;
      end Find;
   begin
      if not Adaptive then
         MB_X := Serial mod Width;
         MB_Y := Serial / Width;
         Address := (if Header.Field then (2 * MB_Y + Own_Parity) * Width + MB_X else Serial);
         Row := (if Header.Field then 2 * Width else Width);
         Has_A := MB_X > 0 and then In_Slice (Address - 1);
         Has_B := In_Slice (Address - Row);
         Has_C := MB_X < Width - 1 and then In_Slice (Address - Row + 1);
         Has_D := MB_X > 0 and then In_Slice (Address - Row - 1);
         Index_B := Address - Row;
         Index_C := Address - Row + 1;
         Left_MB := [others => Address - 1];
         Left_Row := [0, 1, 2, 3];
         Corner_MB := [0 => Address - Row - 1, others => Address - 1];
         Corner_Row := [3, 0, 1, 2];
         return;
      end if;
      MB_X := (Serial / 2) mod Width;
      Row := (Serial / 2) / Width;
      MB_Parity := Serial mod 2;
      Pair := 2 * Row * Width + MB_X;
      Address := Pair + MB_Parity * Width;
      MB_Y := (if MB_Field then Row else 2 * Row + MB_Parity);
      Luma_Stride := Pic.Planes (0).Stride * (if MB_Field then 2 else 1);
      Chroma_Stride := Pic.Planes (1).Stride * (if MB_Field then 2 else 1);
      Has_A := MB_X > 0 and then In_Slice (Pair - 1);
      if Has_A then
         for I in Block_Row loop
            Find (Pair - 1, (if MB_Field then 8 * I + MB_Parity else 16 * MB_Parity + 4 * I),
                  Left_MB (I), Left_Row (I));
            if I > 0 then
               Find (Pair - 1, (if MB_Field then 8 * I - 2 + MB_Parity else 16 * MB_Parity + 4 * I - 1),
                     Corner_MB (I), Corner_Row (I));
            end if;
         end loop;
      end if;
      if not MB_Field and then MB_Parity = 1 then
         Has_B := True;
         Index_B := Pair;
         Has_C := False;
         Has_D := Has_A;
         if Has_D then
            Find (Pair - 1, 15, Corner_MB (0), Corner_Row (0));
         end if;
         return;
      end if;
      Has_B := In_Slice (Integer (Pair) - 2 * Width);
      Has_C := MB_X < Width - 1 and then In_Slice (Integer (Pair) - 2 * Width + 1);
      Has_D := MB_X > 0 and then In_Slice (Integer (Pair) - 2 * Width - 1);
      if Row = 0 then
         return;
      end if;
      Above := Pair - 2 * Width;
      declare
         --  The last line above, of the same field for a field macroblock.
         Line   : constant Natural := (if MB_Field then 30 + MB_Parity else 31);
         Unused : Block_Row;
      begin
         Find (Above, Line, Index_B, Unused);
         if Has_C then
            Find (Above + 1, Line, Index_C, Unused);
         end if;
         if Has_D then
            Find (Above - 1, Line, Corner_MB (0), Corner_Row (0));
         end if;
      end;
   end Locate;

   procedure Begin_Macroblock is
   begin
      Locate;
      MBs (Address) :=
        (Slice        => Slice,
         SP           => Header.SP or else Header.SI,
         Field        => MB_Field,
         QP           => QP,
         Filter       => Header.Deblocking,
         Alpha_Offset => Header.Alpha_Offset,
         Beta_Offset  => Header.Beta_Offset,
         Cb_Offset    => PPS.Cb_Offset,
         Cr_Offset    => PPS.Cr_Offset,
         others       => <>);
      if Arithmetic then
         Contexts (Address) := (others => <>);
      end if;
   end Begin_Macroblock;

   --  The first sample of the macroblock in a plane.
   function Place_Of (P : Plane_Index) return Natural is
     (if P = 0 or else Full
      then (if MB_Field and then MB_Parity = 1 then Pic.Planes (0).Stride else 0)
                    + MB_Y * 16 * Luma_Stride + MB_X * 16
      else (if MB_Field and then MB_Parity = 1 then Pic.Planes (P).Stride else 0)
           + MB_Y * 4 * Chroma_Rows * Chroma_Stride + MB_X * 8);

   function Bit (Value : Unsigned_64; Index : Natural) return Natural is
     (Natural (Shift_Right (Value, Index) and 1));

   ---------------------------------------------------------------------------------------------------------------
   --  Layers above the lowest one (F.7.3.6): what the macroblock takes from the layer below.

   --  Whether it lies where the layer below is (InCropWindow), base_mode_flag and residual_prediction_flag.
   In_Window      : Boolean := False;
   Inherits       : Boolean := False;
   Keeps_Residual : Boolean := False;
   --  The motion that the layer below gives it; intra when that has none.
   Below          : Motion;
   Mode_16x16     : Natural range 0 .. 3 := 0;
   Scales         : AVC_Layers.Scale_Set;

   --  A flag of the macroblock that is given for the slice or sent.
   function Layer_Flag (Origin : Flag_Origin; Context : Context_Index) return Boolean is
     (In_Window
      and then (case Origin is
                   when Off  => False,
                   when On   => True,
                   when Sent => (if Arithmetic then Decision (Engine, Context) = 1 else Read_Flag (Source))));

   procedure Begin_Layer_Macroblock is
      Area   : Layer_Placement renames Header.Layer.Placement;
      Unit   : constant Positive := (if Header.Field then 32 else 16);
      Double : constant Positive := (if Codec.Active.Frames_Only then 1 else 2);
      Column : constant Natural := Address mod Width;
      Row    : constant Natural :=
        (if Adaptive then 2 * (Address / (2 * Width)) elsif Header.Field then Address / (2 * Width)
         else Address / Width);
   begin
      Inherits := False;
      Keeps_Residual := False;
      In_Window := Upper and then not Header.Layer.Head.Independent
        and then Column * 16 >= Area.Left and then Column * 16 + 16 <= Width * 16 - Area.Right
        and then Row * Unit >= Area.Top * Double
        and then (Row + (if Adaptive then 2 else 1)) * Unit
                 <= Codec.Active.Height_MBs * 16 - Area.Bottom * Double;
      if not In_Window then
         Below := (others => <>);
      elsif Codec.Layer.Resized then
         Resampling.Take_Motion (Codec, Address, MB_Field, Header.Kind = B_Slice, Lists, Below);
      else
         Below := Motions (Address);
      end if;
   end Begin_Layer_Macroblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion prediction (8.4.1). References and vectors of the macroblock and its neighbours, for both lists:
   --  row and column -1 hold blocks of A, B, C (column 4) and D, scaled where a frame and a field
   --  macroblock meet (8.4.1.3.1).

   Not_Available : constant := -2;

   --  Column -2 holds the blocks above and to the left of those in column 0.
   subtype Near is Integer range -2 .. 4;
   type Near_References is array (List_Id, Near range -1 .. 3, Near) of Integer range -2 .. 31;
   type Near_Vectors is array (List_Id, Near range -1 .. 3, Near) of Motion_Vector;
   Refs    : Near_References;
   Vectors : Near_Vectors;

   procedure Load_Neighbours (Last_List : List_Id) is

      procedure Load (List : List_Id; Row, Column : Near; There : Boolean; Other : Integer; B : Block_Index) is
         Reference : Integer;
         Vector    : Motion_Vector;
      begin
         if not There then
            Refs (List, Row, Column) := Not_Available;
            Vectors (List, Row, Column) := (0, 0);
         else
            Reference := Integer (Motions (Other).References (List, (B / 8) * 2 + (B mod 4) / 2));
            Vector := Motions (Other).Vectors (List, B);
            if Adaptive and then Reference >= 0 and then MBs (Other).Field /= MB_Field then
               if MB_Field then
                  Reference := 2 * Reference;
                  Vector.Y := Vector.Y / 2;
               else
                  Reference := Reference / 2;
                  Vector.Y := 2 * Vector.Y;
               end if;
            end if;
            Refs (List, Row, Column) := Reference;
            Vectors (List, Row, Column) := Vector;
         end if;
      end Load;
   begin
      for List in 0 .. Last_List loop
         for I in 0 .. 3 loop
            Load (List, I, -1, Has_A, Left_MB (I), Left_Row (I) * 4 + 3);
            Load (List, -1, I, Has_B, Index_B, 12 + I);
            if I > 0 then
               Load (List, I - 1, -2, Has_A, Corner_MB (I), Corner_Row (I) * 4 + 3);
            end if;
            for J in 0 .. 4 loop
               Refs (List, I, J) := Not_Available;
            end loop;
         end loop;
         Load (List, -1, 4, Has_C, Index_C, 12);
         Load (List, -1, -1, Has_D, Corner_MB (0), Corner_Row (0) * 4 + 3);
      end loop;
   end Load_Neighbours;

   function Middle (A, B, C : Integer_16) return Integer_16 is
     (Integer_16'Max (Integer_16'Min (A, B), Integer_16'Min (Integer_16'Max (A, B), C)));

   type Neighbour is record
      Reference : Integer := Not_Available;
      Vector    : Motion_Vector;
   end record;

   function At_Block (List : List_Id; Row, Column : Near) return Neighbour is
     ((Reference => Refs (List, Row, Column), Vector => Vectors (List, Row, Column)));

   --  Neighbour C, or D in its place (8.4.1.3.2).
   function Corner (List : List_Id; X, Y : Block_Index; W : Positive) return Neighbour is
     (if Refs (List, Y - 1, X + W) /= Not_Available then At_Block (List, Y - 1, X + W)
      elsif X = 0 and then Y > 0 then At_Block (List, Y - 1, -2)
      else At_Block (List, Y - 1, X - 1));

   --  Median prediction for the partition at block (X, Y), W blocks wide (8.4.1.3.1).
   function Predicted (List : List_Id; X, Y : Block_Index; W : Positive; Reference : Integer) return Motion_Vector
   is
      A : constant Neighbour := At_Block (List, Y, X - 1);
      B : constant Neighbour := At_Block (List, Y - 1, X);
      C : constant Neighbour := Corner (List, X, Y, W);
      Same_A : constant Boolean := A.Reference = Reference;
      Same_B : constant Boolean := B.Reference = Reference;
      Same_C : constant Boolean := C.Reference = Reference;
   begin
      if B.Reference = Not_Available and then C.Reference = Not_Available and then A.Reference /= Not_Available
      then
         return A.Vector;
      elsif Same_A and then not Same_B and then not Same_C then
         return A.Vector;
      elsif Same_B and then not Same_A and then not Same_C then
         return B.Vector;
      elsif Same_C and then not Same_A and then not Same_B then
         return C.Vector;
      else
         return (Middle (A.Vector.X, B.Vector.X, C.Vector.X), Middle (A.Vector.Y, B.Vector.Y, C.Vector.Y));
      end if;
   end Predicted;

   --  Give the blocks of a partition their reference and vector.
   procedure Assign
     (List : List_Id; X, Y : Block_Index; W, H : Positive; Reference : Integer; Vector : Motion_Vector) is
   begin
      for Row in Y .. Y + H - 1 loop
         for Column in X .. X + W - 1 loop
            Refs (List, Row, Column) := Reference;
            Vectors (List, Row, Column) := Vector;
            Motions (Address).Vectors (List, Row * 4 + Column) := Vector;
         end loop;
      end loop;
   end Assign;

   ---------------------------------------------------------------------------------------------------------------
   --  Direct prediction (8.4.1.2).

   type Reference_Pair is array (List_Id) of Integer;
   type Quarter_References is array (Quarter_Index) of Reference_Pair;
   Direct_References : Quarter_References;
   Direct_Vectors    : Vector_Set;
   --  8x8 blocks whose co-located block refers to a picture that is not in list 0.
   Direct_Lost       : array (Quarter_Index) of Boolean := [others => False];

   --  A macroblock refers to the entries of the lists or, as a field macroblock of an adaptive frame, to the
   --  fields of their entries, two for each, the one of its own parity first (8.4.2.1).
   type Point_Of_View is (As_Listed, From_Top, From_Bottom);

   function View return Point_Of_View is
     (if not (Adaptive and then MB_Field) then As_Listed elsif MB_Parity = 0 then From_Top else From_Bottom);

   function Entry_Of (From : Point_Of_View; List : List_Id; Index : Reference_Index) return Reference_Picture is
     (if From = As_Listed then Lists (List, Index)
      else (Index => Lists (List, Index / 2).Index,
            Part  => (if (Index mod 2 = 0) = (From = From_Top) then Top_Field else Bottom_Field)));

   --  PicOrderCnt of a reference and of the current picture or field.
   function Order_Of (Which : Reference_Picture) return Integer is
     (case Which.Part is
         when Whole        => Frame_Order (Codec.Pool (Which.Index)),
         when Top_Field    => Codec.Pool (Which.Index).Orders (0),
         when Bottom_Field => Codec.Pool (Which.Index).Orders (1));

   function Own_Order (From : Point_Of_View) return Integer is
     (case From is
         when From_Top    => Pic.Orders (0),
         when From_Bottom => Pic.Orders (1),
         when As_Listed   => (if Header.Field then Pic.Orders (Own_Parity) else Frame_Order (Pic)));

   function Is_Marked (Which : Reference_Picture; Kind : Reference_Marking) return Boolean is
     (case Which.Part is
         when Whole        => Is_Frame (Codec.Pool (Which.Index), Kind),
         when Top_Field    => Codec.Pool (Which.Index).Markings (0) = Kind,
         when Bottom_Field => Codec.Pool (Which.Index).Markings (1) = Kind);

   --  A number that tells frames and single fields apart; that of a frame is a multiple of 4.
   function Identity_Of (Which : Reference_Picture) return Integer_32 is
     (4 * Codec.Pool (Which.Index).Identity + Picture_Part'Pos (Which.Part));

   type Scale_Factors is array (Point_Of_View, Reference_Index) of Integer;
   Distance_Scale    : Scale_Factors := [others => [others => 256]];
   type Reference_Flags is array (Point_Of_View, Reference_Index) of Boolean;
   Long_Reference    : Reference_Flags := [others => [others => False]];

   function Bounded (Low, High, Value : Integer) return Integer is
     (Integer'Max (Low, Integer'Min (High, Value)));

   --  DistScaleFactor (8-197, 8-201, 8-202) between list 0 picture First and list 1 picture Second.
   function Scale_Factor (Own : Integer; First, Second : Reference_Picture) return Integer is
      POC_0 : constant Integer := Order_Of (First);
      T_B   : constant Integer := Bounded (-128, 127, Own - POC_0);
      T_D   : constant Integer := Bounded (-128, 127, Order_Of (Second) - POC_0);
      T_X   : Integer;
      Value : Integer;
   begin
      if T_D = 0 then
         return 256;
      end if;
      T_X := (16_384 + abs (T_D / 2)) / T_D;
      Value := T_B * T_X + 32;
      return Bounded (-1_024, 1_023, (Value - Value mod 64) / 64);
   end Scale_Factor;

   --  How the vertical motion of the co-located macroblock relates to the current one (Table 8-8).
   type Vertical_Scale is (One_To_One, Frame_To_Field, Field_To_Frame);

   procedure Prepare_Direct is
      Col_Entry : constant Reference_Picture := Entry_Of (View, 1, 0);
      Col_Index : constant Slot_Count := Col_Entry.Index;
      Inference : constant Boolean := Codec.Active.Direct_8x8;
      Scale     : Vertical_Scale := One_To_One;
      --  The co-located macroblock for the upper and for the lower half of the current one.
      Col_MB    : array (Natural range 0 .. 1) of Natural := [others => Address];
      Pair      : Natural := 0;
      Half      : Parity := 0;

      function Lowest (A, B : Integer) return Integer is
        (if A >= 0 and then B >= 0 then Integer'Min (A, B) else Integer'Max (A, B));

      --  The block whose motion stands for block B.
      function Source_Block (B : Block_Index) return Block_Index is
        (if not Inference then B
         else
           (case Scale is
               when One_To_One     => (B / 8) * 12,
               when Frame_To_Field => (B / 8) * 8,
               when Field_To_Frame => 8 * Half + 4 * (B / 8)) + ((B mod 4) / 2) * 3);

      --  The list whose motion the co-located block gives.
      function Used_List (Col : Motion; Quarter : Quarter_Index) return List_Id is
        (if Col.References (0, Quarter) >= 0 then 0 else 1);

      --  The reference index of the current macroblock for the picture that a co-located block refers to
      --  (MapColToList0), or -1.
      function Mapped (Identity : Integer_32) return Integer is
         Frame : constant Integer_32 := Identity / 4;
         Part  : constant Integer_32 := Identity mod 4;
         Wanted : constant Integer_32 :=
           (if not Header.Field then 4 * Frame
            elsif Scale = Frame_To_Field then 4 * Frame + 1 + Integer_32 (Own_Parity)
            else Identity);
      begin
         for I in 0 .. Header.Active (0) - 1 loop
            if Lists (0, I).Index /= No_Picture and then Identity_Of (Lists (0, I)) = Wanted then
               return
                 (if View = As_Listed then I
                  elsif Scale = One_To_One and then Part /= 1 + Integer_32 (MB_Parity) then 2 * I + 1
                  else 2 * I);
            end if;
         end loop;
         return -1;
      end Mapped;
   begin
      Direct_Lost := [others => False];
      if Col_Index = No_Picture or else Codec.Pool (Col_Index).Motions (Colour) = null
        or else Codec.Pool (Col_Index).Non_Existing
      then
         Bad ("direct prediction without its reference picture", Missing_Reference);
         Direct_References := [others => [0, 0]];
         Direct_Vectors := [others => [others => (0, 0)]];
         return;
      end if;
      if not Codec.Active.Frames_Only then
         --  Tables 8-6 and 8-8. The two macroblocks of a pair, or of the same place in two fields, are fields
         --  or frames together.
         declare
            Col      : Picture renames Codec.Pool (Col_Index);
            Place    : constant Natural := Address mod Width;
            Row      : constant Natural := Address / Width;
            Col_Field : Boolean;
         begin
            Pair := (Row / 2) * 2 * Width + Place;
            Half := Row mod 2;
            Col_Field := Col.Motions (Colour) (Pair + (if Col_Entry.Part = Bottom_Field then Width else 0)).Field;
            if MB_Field and then Col_Field then
               Col_MB := [others => Pair + Width * (if Col.Fields then (if Col_Entry.Part = Bottom_Field then 1 else 0)
                                                    elsif Header.Field then Own_Parity else MB_Parity)];
            elsif MB_Field then
               Scale := Frame_To_Field;
               Col_MB := [Pair, Pair + Width];
            elsif Col_Field then
               Scale := Field_To_Frame;
               Col_MB :=
                 [others => Pair
                              + (if abs (Col.Orders (0) - Own_Order (As_Listed))
                                    < abs (Col.Orders (1) - Own_Order (As_Listed)) then 0 else Width)];
            end if;
         end;
      end if;
      if Header.Spatial_Direct then
         declare
            Reference : Reference_Pair;
            Vector    : array (List_Id) of Motion_Vector := [others => (0, 0)];
            Both_Zero : Boolean := False;
            Still     : constant Boolean :=
              Is_Marked (Col_Entry, Short_Term)
              or else (Col_Entry.Index > Max_Pictures and then Codec.Views.With_Depth);
         begin
            for List in List_Id loop
               Reference (List) :=
                 Lowest (Refs (List, 0, -1),
                         Lowest (Refs (List, -1, 0), Corner (List, 0, 0, 4).Reference));
            end loop;
            if Reference (0) < 0 and then Reference (1) < 0 then
               Reference := [0, 0];
               Both_Zero := True;
            else
               for List in List_Id loop
                  if Reference (List) >= 0 then
                     Vector (List) := Predicted (List, 0, 0, 4, Reference (List));
                  else
                     Reference (List) := No_Reference;
                  end if;
               end loop;
            end if;
            Direct_References := [others => Reference];
            for B in Block_Index loop
               declare
                  Col     : Motion renames Codec.Pool (Col_Index).Motions (Colour) (Col_MB (B / 8));
                  C       : constant Block_Index := Source_Block (B);
                  Quarter : constant Quarter_Index := (C / 8) * 2 + (C mod 4) / 2;
                  Used    : constant List_Id := Used_List (Col, Quarter);
                  Zero    : constant Boolean :=
                    Still and then not Col.Intra and then Col.References (Used, Quarter) = 0
                    and then Col.Vectors (Used, C).X in -1 .. 1 and then Col.Vectors (Used, C).Y in -1 .. 1;
               begin
                  for List in List_Id loop
                     Direct_Vectors (List, B) :=
                       (if Both_Zero or else Reference (List) < 0 or else (Reference (List) = 0 and then Zero)
                        then (0, 0) else Vector (List));
                  end loop;
               end;
            end loop;
         end;
      else
         for B in Block_Index loop
            declare
               Col     : Motion renames Codec.Pool (Col_Index).Motions (Colour) (Col_MB (B / 8));
               C       : constant Block_Index := Source_Block (B);
               Quarter : constant Quarter_Index := (C / 8) * 2 + (C mod 4) / 2;
               Used    : constant List_Id := Used_List (Col, Quarter);
               Target  : Integer := 0;
               V       : Motion_Vector;
               Down    : Motion_Vector;

               function Stretched (Value : Integer_16) return Integer_16 is
                  Product : constant Integer := Distance_Scale (View, Target) * Integer (Value) + 128;
               begin
                  return Integer_16 (Bounded (-32_768, 32_767, (Product - Product mod 256) / 256));
               end Stretched;

               function Minus (A, B : Integer_16) return Integer_16 is
                 (Integer_16 (Bounded (-32_768, 32_767, Integer (A) - Integer (B))));
            begin
               if not Col.Intra then
                  V := Col.Vectors (Used, C);
                  if Scale = Frame_To_Field then
                     V.Y := V.Y / 2;
                  elsif Scale = Field_To_Frame then
                     V.Y := Integer_16 (Bounded (-32_768, 32_767, 2 * Integer (V.Y)));
                  end if;
                  Target := Mapped (Col.Identities (Used, Quarter));
                  if Target < 0 then
                     Direct_Lost ((B / 8) * 2 + (B mod 4) / 2) := True;
                     Target := 0;
                  end if;
               end if;
               Direct_References ((B / 8) * 2 + (B mod 4) / 2) := [Target, 0];
               if Long_Reference (View, Target) then
                  Direct_Vectors (0, B) := V;
                  Direct_Vectors (1, B) := (0, 0);
               else
                  Down := (Stretched (V.X), Stretched (V.Y));
                  Direct_Vectors (0, B) := Down;
                  Direct_Vectors (1, B) := (Minus (Down.X, V.X), Minus (Down.Y, V.Y));
               end if;
            end;
         end loop;
      end if;
   end Prepare_Direct;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction (8.4.2).

   type Implicit_Table is
     array (Point_Of_View, Reference_Index, Reference_Index) of Integer range -1_023 .. 1_023;
   Implicit_Weights : Implicit_Table;
   Explicit : constant Boolean :=
     (Header.Kind = P_Slice and then PPS.Weighted_P) or else (Header.Kind = B_Slice and then PPS.Weighted_B = 1);
   Implicit : constant Boolean := Header.Kind = B_Slice and then PPS.Weighted_B = 2;

   --  The entries of a list as seen from a point of view.
   function Length (From : Point_Of_View; List : List_Id) return Natural is
     (Integer'Min (32, Header.Active (List) * (if From = As_Listed then 1 else 2)));

   procedure Prepare_References is
      Factor        : Integer;
      First, Second : Reference_Picture;
   begin
      if Header.Kind /= B_Slice or else Lists (1, 0).Index = No_Picture then
         return;
      end if;
      for From in As_Listed .. (if Adaptive then From_Bottom else As_Listed) loop
         for I in 0 .. Length (From, 0) - 1 loop
            First := Entry_Of (From, 0, I);
            if First.Index /= No_Picture then
               Second := Entry_Of (From, 1, 0);
               Distance_Scale (From, I) := Scale_Factor (Own_Order (From), First, Second);
               Long_Reference (From, I) := Is_Marked (First, Long_Term) or else Order_Of (Second) = Order_Of (First);
            end if;
            if Implicit then
               for J in 0 .. Length (From, 1) - 1 loop
                  Second := Entry_Of (From, 1, J);
                  Implicit_Weights (From, I, J) := 32;
                  if First.Index /= No_Picture and then Second.Index /= No_Picture
                    and then Order_Of (Second) /= Order_Of (First)
                    and then Is_Marked (First, Short_Term) and then Is_Marked (Second, Short_Term)
                  then
                     Factor := Scale_Factor (Own_Order (From), First, Second);
                     Factor := (Factor - Factor mod 4) / 4;
                     if Factor in -64 .. 128 then
                        Implicit_Weights (From, I, J) := Factor;
                     end if;
                  end if;
               end loop;
            end if;
         end loop;
      end loop;
   end Prepare_References;

   type Window_Pair is array (List_Id) of Samples.Window;
   Windows : Window_Pair;

   --  Predict the partition at block (X, Y) of W x H blocks, whose blocks share one motion.
   procedure Predict_Partition (X, Y : Block_Index; W, H : Positive) is
      M       : Motion renames Motions (Address);
      B       : constant Block_Index := Y * 4 + X;
      Quarter : constant Quarter_Index := (Y / 2) * 2 + X / 2;
      Used    : array (List_Id) of Boolean;
      Ref     : array (List_Id) of Natural := [0, 0];

      --  The entry of the list that a reference index belongs to, which has its weights (8.4.2.3).
      function Listed (List : List_Id) return Reference_Index is
        (if View = As_Listed then Ref (List) else Ref (List) / 2);

      procedure Combine (P : Plane_Index; Width, Height : Samples.Block_Width; At_Sample : Natural) is
         Target : Plane renames Pic.Planes (Colour + P);
         Depth  : constant Positive := Depth_Of (P);
         Stride : constant Positive := (if P = 0 then Luma_Stride else Chroma_Stride);
         Log_WD : constant Natural := (if P = 0 then Header.Luma_Denominator else Header.Chroma_Denominator);
      begin
         if Used (0) and then Used (1) then
            if Explicit then
               declare
                  W_0 : Weight_Entry renames Header.Weights (0, Listed (0), P);
                  W_1 : Weight_Entry renames Header.Weights (1, Listed (1), P);
               begin
                  Store_Weighted (Windows (0), Windows (1), W_0.Weight, W_1.Weight, W_0.Offset * 2 ** (Depth - 8),
                                  W_1.Offset * 2 ** (Depth - 8), Log_WD, Width, Height, Data_Of (Target).all,
                                  At_Sample, Stride, Depth);
               end;
            elsif Implicit and then Implicit_Weights (View, Ref (0), Ref (1)) /= 32 then
               Store_Weighted (Windows (0), Windows (1), 64 - Implicit_Weights (View, Ref (0), Ref (1)),
                               Implicit_Weights (View, Ref (0), Ref (1)), 0, 0, 5, Width, Height,
                               Data_Of (Target).all, At_Sample, Stride, Depth);
            else
               Store_Average (Windows (0), Windows (1), Width, Height, Data_Of (Target).all, At_Sample, Stride);
            end if;
         else
            declare
               List : constant List_Id := (if Used (0) then 0 else 1);
            begin
               if Explicit then
                  Store_Weighted (Windows (List), Header.Weights (List, Listed (List), P).Weight,
                                  Header.Weights (List, Listed (List), P).Offset * 2 ** (Depth - 8), Log_WD,
                                  Width, Height, Data_Of (Target).all, At_Sample, Stride, Depth);
               else
                  Store (Windows (List), Width, Height, Data_Of (Target).all, At_Sample, Stride);
               end if;
            end;
         end if;
      end Combine;
   begin
      for List in List_Id loop
         Used (List) := M.References (List, Quarter) >= 0;
         if Used (List) then
            Ref (List) := Natural (M.References (List, Quarter));
         end if;
      end loop;
      for P in 0 .. Integer'Max (Last_Luma, Last_Chroma) loop
         declare
            As_Luma : constant Boolean := P <= Last_Luma;
            --  Samples of a block across and down.
            Size  : constant Positive := (if As_Luma then 4 else 2);
            Tall  : constant Positive := (if As_Luma then 4 else Chroma_Rows);
         begin
            for List in List_Id loop
               if Used (List) then
                  declare
                     Which     : constant Reference_Picture := Entry_Of (View, List, Ref (List));
                     Reference : Plane renames Codec.Pool (Which.Index).Planes (Colour + P);
                     Fields    : constant Positive := (if Which.Part = Whole then 1 else 2);
                     Source    : constant Plane_View :=
                       (Data   => Data_Of (Reference),
                        First  => (if Which.Part = Bottom_Field then Reference.Stride else 0),
                        Stride => Fields * Reference.Stride,
                        Width  => Width * 4 * Size,
                        Height => Codec.Active.Height_MBs * 4 * Tall / Fields);
                     --  Table 8-10: 4:2:0 chroma lines of fields of different parity lie a quarter of a line apart.
                     Shift  : constant Integer :=
                       (if Tall = 4 or else Which.Part = Whole
                          or else Which.Part = Part_Of (MB_Parity) then 0
                        elsif MB_Parity = 0 then -2 else 2);
                     --  Quarter samples for luma, eighths for chroma.
                     Column : constant Integer :=
                       (MB_X * 4 + X) * Size * (if As_Luma then 4 else 8) + Integer (M.Vectors (List, B).X);
                     Line   : constant Integer :=
                       (MB_Y * 4 + Y) * Tall * (if As_Luma then 4 else 8)
                       + Integer (M.Vectors (List, B).Y) * (if not As_Luma and then Tall = 4 then 2 else 1) + Shift;
                  begin
                     if As_Luma then
                        Interpolate_Luma (Source, Column, Line, W * Size, H * Tall, Depth_Of (P), Windows (List));
                     else
                        Interpolate_Chroma (Source, Column, Line, W * Size, H * Tall, Windows (List));
                     end if;
                  end;
               end if;
            end loop;
            Combine (P, W * Size, H * Tall,
                     Place_Of (P) + Y * Tall * (if P = 0 then Luma_Stride else Chroma_Stride) + X * Size);
         end;
      end loop;
   end Predict_Partition;

   --  Whether the blocks (X, Y) .. (X + Side - 1, Y + Side - 1) share their vectors in both lists.
   function Uniform (X, Y : Block_Index; Side : Positive) return Boolean is
      M : Motion renames Motions (Address);
   begin
      for List in List_Id loop
         for Row in Y .. Y + Side - 1 loop
            for Column in X .. X + Side - 1 loop
               if M.Vectors (List, Row * 4 + Column) /= M.Vectors (List, Y * 4 + X) then
                  return False;
               end if;
            end loop;
         end loop;
      end loop;
      return True;
   end Uniform;

   --  Check the references of the macroblock and note the pictures they are.
   procedure Identify_References is
      M : Motion renames Motions (Address);
   begin
      for List in List_Id loop
         for Quarter in Quarter_Index loop
            if M.References (List, Quarter) >= 0 then
               declare
                  Index : constant Natural := Natural (M.References (List, Quarter));
                  Which : Reference_Picture;
               begin
                  if Index < Length (View, List) then
                     Which := Entry_Of (View, List, Index);
                  end if;
                  if Which.Index = No_Picture or else Codec.Pool (Which.Index).Non_Existing then
                     Bad ("reference to a picture that is not there", Missing_Reference);
                     return;
                  end if;
                  M.Identities (List, Quarter) := Identity_Of (Which);
               end;
            else
               M.Identities (List, Quarter) := No_Reference;
            end if;
         end loop;
      end loop;
   end Identify_References;

   type Partition_Shape is (Whole, Rows, Columns, Quarters);
   type Sub_Shape is (Whole, Rows, Columns, Blocks, Direct);
   type Sub_Shapes is array (Quarter_Index) of Sub_Shape;

   procedure Predict_Inter (Shape : Partition_Shape; Subs : Sub_Shapes) is
   begin
      Identify_References;
      if Result.Kind /= Fine or else Work = Parsing then
         return;
      end if;
      case Shape is
         when Whole =>
            Predict_Partition (0, 0, 4, 4);
         when Rows =>
            Predict_Partition (0, 0, 4, 2);
            Predict_Partition (0, 2, 4, 2);
         when Columns =>
            Predict_Partition (0, 0, 2, 4);
            Predict_Partition (2, 0, 2, 4);
         when Quarters =>
            for Q in Quarter_Index loop
               declare
                  X : constant Block_Index := 2 * (Q mod 2);
                  Y : constant Block_Index := (Q / 2) * 2;
               begin
                  case Subs (Q) is
                     when Whole =>
                        Predict_Partition (X, Y, 2, 2);
                     when Rows =>
                        Predict_Partition (X, Y, 2, 1);
                        Predict_Partition (X, Y + 1, 2, 1);
                     when Columns =>
                        Predict_Partition (X, Y, 1, 2);
                        Predict_Partition (X + 1, Y, 1, 2);
                     when Direct | Blocks =>
                        if Subs (Q) = Direct and then Uniform (X, Y, 2) then
                           Predict_Partition (X, Y, 2, 2);
                        else
                           for I in 0 .. 3 loop
                              Predict_Partition (X + I mod 2, Y + I / 2, 1, 1);
                           end loop;
                        end if;
                  end case;
               end;
            end loop;
      end case;
   end Predict_Inter;

   --  The motion of a partition of W x W blocks with direct prediction in a layer above the lowest one (F.8.4.1.2).
   procedure Assign_Upper_Direct (X, Y : Block_Index; W : Positive) is

      function Lowest (A, B : Integer) return Integer is
        (if A >= 0 and then B >= 0 then Integer'Min (A, B) else Integer'Max (A, B));

      References : array (List_Id) of Integer;
   begin
      for List in List_Id loop
         References (List) :=
           Lowest (Refs (List, Y, X - 1), Lowest (Refs (List, Y - 1, X), Corner (List, X, Y, W).Reference));
      end loop;
      if References (0) < 0 and then References (1) < 0 then
         References := [0, 0];
      end if;
      for List in List_Id loop
         for Q in Quarter_Index loop
            if W = 4 or else Q = (Y / 2) * 2 + X / 2 then
               Motions (Address).References (List, Q) := Integer_8 (Integer'Max (No_Reference, References (List)));
            end if;
         end loop;
         Assign (List, X, Y, W, W, Integer'Max (No_Reference, References (List)),
                 (if References (List) < 0 then (0, 0) else Predicted (List, X, Y, W, References (List))));
      end loop;
   end Assign_Upper_Direct;

   --  Take the motion of 8x8 block Q in List from direct prediction.
   procedure Assign_Direct (List : List_Id; Q : Quarter_Index) is
      X : constant Block_Index := 2 * (Q mod 2);
      Y : constant Block_Index := (Q / 2) * 2;
   begin
      if Direct_Lost (Q) then
         Bad ("temporal direct prediction from a picture that is not in list 0", Missing_Reference);
      end if;
      Motions (Address).References (List, Q) := Integer_8 (Direct_References (Q) (List));
      for I in 0 .. 3 loop
         Assign (List, X + I mod 2, Y + I / 2, 1, 1, Direct_References (Q) (List),
                 Direct_Vectors (List, (Y + I / 2) * 4 + X + I mod 2));
      end loop;
   end Assign_Direct;

   --  B_Skip and B_Direct_16x16.
   procedure Predict_Direct_Macroblock is
   begin
      Motions (Address) := (Intra => False, Field => MB_Field, others => <>);
      Load_Neighbours (1);
      if Upper then
         Assign_Upper_Direct (0, 0, 4);
         Identify_References;
         return;
      end if;
      Prepare_Direct;
      for List in List_Id loop
         for Q in Quarter_Index loop
            Assign_Direct (List, Q);
         end loop;
      end loop;
      if Uniform (0, 0, 4)
        and then (for all Q in Quarter_Index => Direct_References (Q) = Direct_References (0))
      then
         Predict_Inter (Whole, [others => Whole]);
      else
         Predict_Inter (Quarters, [others => Direct]);
      end if;
   end Predict_Direct_Macroblock;

   --  P_Skip (8.4.1.1).
   procedure Predict_Skipped is
      M      : Motion renames Motions (Address);
      Vector : Motion_Vector := (0, 0);
   begin
      M := (Intra => False, Field => MB_Field, others => <>);
      M.References := [0 => [others => 0], 1 => [others => No_Reference]];
      Load_Neighbours (0);
      if Refs (0, 0, -1) /= Not_Available and then Refs (0, -1, 0) /= Not_Available
        and then not (Refs (0, 0, -1) = 0 and then Vectors (0, 0, -1) = (0, 0))
        and then not (Refs (0, -1, 0) = 0 and then Vectors (0, -1, 0) = (0, 0))
      then
         Vector := Predicted (0, 0, 0, 4, 0);
      end if;
      M.Vectors := [0 => [others => Vector], 1 => [others => (0, 0)]];
      Predict_Inter (Whole, [others => Whole]);
   end Predict_Skipped;

   ---------------------------------------------------------------------------------------------------------------
   --  Syntax elements with CABAC (9.3.2.5 and 9.3.3.1).

   function Next (Context : Context_Index) return Natural is (Decision (Engine, Context));

   function Skip_Flag return Boolean is
      Increment : constant Natural :=
        Boolean'Pos (Has_A and then not MBs (Left_MB (0)).Skipped)
        + Boolean'Pos (Has_B and then not MBs (Index_B).Skipped);
   begin
      return Next ((if Header.Kind = P_Slice then 11 else 24) + Increment) = 1;
   end Skip_Flag;

   --  The bins of an I macroblock type after the first (Table 9-36): 1 .. 25. The contexts are First + 1 for
   --  the third bin and so on; Suffix says that they are those of a suffix in P and B slices.
   function Intra_Type_Rest (First : Context_Index; Suffix : Boolean) return Natural is
      Value : Natural := 1;
      Two   : constant Natural := (if Suffix then 1 else 3);
   begin
      if Terminate_Bin (Engine) then
         return 25;
      end if;
      if Next (First + Two) = 1 then
         Value := Value + 12;
      end if;
      if Next (First + Two + 1) = 1 then
         Value := Value + 4 + 4 * Next (First + (if Suffix then 2 else 5));
         Value := Value + 2 * Next (First + (if Suffix then 3 else 6));
         return Value + Next (First + (if Suffix then 3 else 7));
      end if;
      Value := Value + 2 * Next (First + (if Suffix then 3 else 6));
      return Value + Next (First + (if Suffix then 3 else 7));
   end Intra_Type_Rest;

   --  mb_type with the numbers of tables 7-11, 7-13 and 7-14; intra types follow the inter types.
   function Macroblock_Type_CABAC return Natural is
      Increment : Natural;
      Value     : Natural;
   begin
      case Header.Kind is
         when I_Slice =>
            Increment := Boolean'Pos (Has_A and then MBs (Left_MB (0)).Kind /= Intra_NxN)
              + Boolean'Pos (Has_B and then MBs (Index_B).Kind /= Intra_NxN);
            return (if Next (3 + Increment) = 0 then 0 else Intra_Type_Rest (3, False));
         when P_Slice =>
            if Next (14) = 1 then
               return 5 + (if Next (17) = 0 then 0 else Intra_Type_Rest (17, True));
            elsif Next (15) = 0 then
               return (if Next (16) = 0 then 0 else 3);
            else
               return (if Next (17) = 0 then 2 else 1);
            end if;
         when B_Slice =>
            Increment := Boolean'Pos (Has_A and then not MBs (Left_MB (0)).Direct)
              + Boolean'Pos (Has_B and then not MBs (Index_B).Direct);
            if Next (27 + Increment) = 0 then
               return 0;
            elsif Next (30) = 0 then
               return 1 + Next (32);
            end if;
            Value := Next (31);
            for I in 1 .. 3 loop
               Value := Value * 2 + Next (32);
            end loop;
            case Value is
               when 0 .. 7  => return 3 + Value;
               when 13      => return 23 + (if Next (32) = 0 then 0 else Intra_Type_Rest (32, True));
               when 14      => return 11;
               when 15      => return 22;
               when others  => return 12 + (Value - 8) * 2 + Next (32);
            end case;
      end case;
   end Macroblock_Type_CABAC;

   function Sub_Type_CABAC return Natural is
      Value : Natural;
   begin
      if Header.Kind = P_Slice then
         if Next (21) = 1 then
            return 0;
         elsif Next (22) = 0 then
            return 1;
         else
            return (if Next (23) = 1 then 2 else 3);
         end if;
      end if;
      if Next (36) = 0 then
         return 0;
      elsif Next (37) = 0 then
         return 1 + Next (39);
      elsif Next (38) = 0 then
         Value := 2 * Next (39);
         return 3 + Value + Next (39);
      elsif Next (39) = 1 then
         return 11 + Next (39);
      else
         Value := 2 * Next (39);
         return 7 + Value + Next (39);
      end if;
   end Sub_Type_CABAC;

   function Reference_CABAC (List : List_Id; Q : Quarter_Index) return Natural is
      Here : Coding_Context renames Contexts (Address);

      --  Whether the reference index of a neighbour counts as above 0 (9-12 and 9-13).
      function Beyond (Other : Natural; List : List_Id; Quarter : Quarter_Index) return Boolean is
        (Contexts (Other).Beyond_Zero (List, Quarter)
         and then not (Adaptive and then not MB_Field and then MBs (Other).Field
                       and then Motions (Other).References (List, Quarter) <= 1));

      A    : constant Boolean :=
        (if Q mod 2 = 1 then Here.Beyond_Zero (List, Q - 1)
         else Has_A and then Beyond (Left_MB (Q / 2 * 2), List, Left_Row (Q / 2 * 2) / 2 * 2 + 1));
      B    : constant Boolean :=
        (if Q >= 2 then Here.Beyond_Zero (List, Q - 2)
         else Has_B and then Beyond (Index_B, List, Q + 2));
      Value : Natural := 0;
   begin
      if Next (54 + Boolean'Pos (A) + 2 * Boolean'Pos (B)) = 1 then
         Value := 1;
         if Next (58) = 1 then
            Value := 2;
            while Value < 32 and then Next (59) = 1 loop
               Value := Value + 1;
            end loop;
         end if;
      end if;
      return Value;
   end Reference_CABAC;

   --  One component of mvd_lX (UEG3, signed, uCoff 9); Sum is that of the magnitudes of A and B.
   function Difference_CABAC (First : Context_Index; Sum : Natural) return Integer is
      Value    : Natural := 0;
      Exponent : Natural := 3;
   begin
      if Next (First + (if Sum > 32 then 2 elsif Sum > 2 then 1 else 0)) = 0 then
         return 0;
      end if;
      Value := 1;
      while Value < 9 and then Next (First + Natural'Min (6, 2 + Value)) = 1 loop
         Value := Value + 1;
      end loop;
      if Value = 9 then
         while Exponent < 16 and then Bypass (Engine) = 1 loop
            Value := Value + 2 ** Exponent;
            Exponent := Exponent + 1;
         end loop;
         for B in reverse 0 .. Exponent - 1 loop
            Value := Value + Bypass (Engine) * 2 ** B;
         end loop;
      end if;
      return (if Bypass (Engine) = 1 then -Value else Value);
   end Difference_CABAC;

   function Coded_Pattern_CABAC return Natural is
      Luma_Bits : Natural := 0;
      Pattern_A : constant Natural := (if Has_A then MBs (Left_MB (0)).Coded_Pattern else 15);
      Pattern_B : constant Natural := (if Has_B then MBs (Index_B).Coded_Pattern else 15);

      function Unset (Pattern, Index : Natural) return Natural is (1 - (Pattern / 2 ** Index) mod 2);

      Chroma_A  : constant Natural := (if Has_A then Pattern_A / 16 else 0);
      Chroma_B  : constant Natural := (if Has_B then Pattern_B / 16 else 0);
      A, B      : Natural;
   begin
      for Q in Quarter_Index loop
         A := (if Q mod 2 = 1 then Unset (Luma_Bits, Q - 1) elsif not Has_A then 0
               else Unset (MBs (Left_MB (Q)).Coded_Pattern, Left_Row (Q) / 2 * 2 + 1));
         B := (if Q >= 2 then Unset (Luma_Bits, Q - 2) else Unset (Pattern_B, Q + 2));
         Luma_Bits := Luma_Bits + Next (73 + A + 2 * B) * 2 ** Q;
      end loop;
      if Chroma_Rows = 0 then
         return Luma_Bits;
      end if;
      if Next (77 + Boolean'Pos (Chroma_A > 0) + 2 * Boolean'Pos (Chroma_B > 0)) = 0 then
         return Luma_Bits;
      end if;
      return Luma_Bits + 16 + 16 * Next (81 + Boolean'Pos (Chroma_A = 2) + 2 * Boolean'Pos (Chroma_B = 2));
   end Coded_Pattern_CABAC;

   function QP_Delta_CABAC return Integer is
      Value : Natural := 0;
   begin
      if Next (60 + Boolean'Pos (Changed_QP)) = 1 then
         Value := 1;
         if Next (62) = 1 then
            Value := 2;
            while Value < 128 and then Next (63) = 1 loop
               Value := Value + 1;
            end loop;
         end if;
      end if;
      return (if Value mod 2 = 1 then Value / 2 + 1 else -(Value / 2));
   end QP_Delta_CABAC;

   ---------------------------------------------------------------------------------------------------------------
   --  Syntax elements of either kind.

   function Truncated (Max : Positive) return Natural is
     (if Max = 1 then 1 - Read (Source, 1) else Read_UE (Source, Max));

   --  Read ref_idx_lX for the 8x8 blocks First .. First + Span - 1 step Step.
   procedure Read_Reference (List : List_Id; Q : Quarter_Index; Value : out Natural) is
      Active : constant Natural := Length (View, List);
   begin
      if Active <= 1 then
         Value := 0;
      elsif Arithmetic then
         Value := Reference_CABAC (List, Q);
         if Value >= Active then
            Bad ("reference index out of range");
            Value := 0;
         end if;
      else
         Value := Truncated (Active - 1);
      end if;
   end Read_Reference;

   --  Take over from the layer below the reference index that a partition with block Q refers to.
   procedure Inherit_Reference (List : List_Id; Q : Quarter_Index; Value : out Natural) is
   begin
      Value := 0;
      if Below.References (List, Q) < 0 or else Natural (Below.References (List, Q)) >= Length (View, List) then
         Bad ("motion prediction from a layer that has none");
      else
         Value := Natural (Below.References (List, Q));
      end if;
   end Inherit_Reference;

   --  Read mvd_lX of the partition at (X, Y) of W x H blocks.
   procedure Read_Difference (List : List_Id; X, Y : Block_Index; W, H : Positive; Across, Down : out Integer) is
      Here   : Coding_Context renames Contexts (Address);
   begin
      if Arithmetic then
         declare
            B     : constant Block_Index := Y * 4 + X;

            --  The difference of a neighbour in the units of this macroblock (9-15 to 9-17).
            function Seen (Other : Natural; List : List_Id; Block : Block_Index) return Difference is
               D : Difference := Contexts (Other).Differences (List, Block);
            begin
               if Adaptive and then MBs (Other).Field /= MB_Field then
                  D.Y := (if MB_Field then D.Y / 2 else 2 * Unsigned_8'Min (D.Y, 127));
               end if;
               return D;
            end Seen;

            Left  : constant Difference :=
              (if X > 0 then Here.Differences (List, B - 1)
               elsif Has_A then Seen (Left_MB (Y), List, Left_Row (Y) * 4 + 3) else (0, 0));
            Above : constant Difference :=
              (if Y > 0 then Here.Differences (List, B - 4)
               elsif Has_B then Seen (Index_B, List, X + 12) else (0, 0));
            Kept  : Difference;
         begin
            Across := Difference_CABAC (40, Natural (Left.X) + Natural (Above.X));
            Down := Difference_CABAC (47, Natural (Left.Y) + Natural (Above.Y));
            Kept := (Unsigned_8 (Integer'Min (255, abs Across)), Unsigned_8 (Integer'Min (255, abs Down)));
            for Row in Y .. Y + H - 1 loop
               for Column in X .. X + W - 1 loop
                  Here.Differences (List, Row * 4 + Column) := Kept;
               end loop;
            end loop;
         end;
      else
         Across := Read_SE (Source, -65_536, 65_536);
         Down := Read_SE (Source, -65_536, 65_536);
      end if;
   end Read_Difference;

   --  Give a partition the vector that differs from Prediction as told.
   procedure Give_Vector (List : List_Id; X, Y : Block_Index; W, H : Positive; Reference : Natural;
                          Prediction : Motion_Vector; Across, Down : Integer)
   is
      New_X, New_Y : Integer;
   begin
      New_X := Integer (Prediction.X) + Across;
      New_Y := Integer (Prediction.Y) + Down;
      if New_X not in -16_384 .. 16_383 or else New_Y not in -16_384 .. 16_383 then
         Bad ("motion vector out of range");
         New_X := 0;
         New_Y := 0;
      end if;
      Assign (List, X, Y, W, H, Reference, (Integer_16 (New_X), Integer_16 (New_Y)));
   end Give_Vector;

   procedure Read_Vector (List : List_Id; X, Y : Block_Index; W, H : Positive; Reference : Natural;
                          Prediction : Motion_Vector)
   is
      Across, Down : Integer;
   begin
      Read_Difference (List, X, Y, W, H, Across, Down);
      Give_Vector (List, X, Y, W, H, Reference, Prediction, Across, Down);
   end Read_Vector;

   ---------------------------------------------------------------------------------------------------------------
   --  Macroblocks predicted between pictures (7.3.5.1 and 7.3.5.2).

   type List_Use is array (List_Id) of Boolean;
   type Use_Table is array (Natural range <>) of List_Use;
   First_Only  : constant List_Use := [True, False];
   Second_Only : constant List_Use := [False, True];
   Both        : constant List_Use := [True, True];

   --  Table 7-14, types 4 .. 21, which come in pairs of 16x8 and 8x16.
   Upper_Use : constant Use_Table (0 .. 8) :=
     [First_Only, Second_Only, First_Only, Second_Only, First_Only, Second_Only, Both, Both, Both];
   Lower_Use : constant Use_Table (0 .. 8) :=
     [First_Only, Second_Only, Second_Only, First_Only, Both, Both, First_Only, Second_Only, Both];
   --  Table 7-18.
   Sub_Use : constant Use_Table (0 .. 12) :=
     [Both, First_Only, Second_Only, Both, First_Only, First_Only, Second_Only, Second_Only, Both, Both, First_Only,
      Second_Only, Both];
   type Shape_Table is array (Natural range <>) of Sub_Shape;
   Sub_Shape_B : constant Shape_Table (0 .. 12) :=
     [Direct, Whole, Whole, Whole, Rows, Columns, Rows, Columns, Rows, Columns, Blocks, Blocks, Blocks];
   Sub_Shape_P : constant Shape_Table (0 .. 3) := [Whole, Rows, Columns, Blocks];

   Shape     : Partition_Shape := Whole;
   Subs      : Sub_Shapes := [others => Whole];

   procedure Read_Partitions (Uses : Use_Table; Count : Positive) is
      M : Motion renames Motions (Address);
      type Partition_References is array (List_Id, Natural range 0 .. 1) of Natural;
      Chosen : Partition_References := [others => [others => 0]];
      --  motion_prediction_flag_lX.
      Inherited : array (List_Id, Natural range 0 .. 1) of Boolean := [others => [others => False]];

      procedure Mark (List : List_Id; Part : Natural) is
      begin
         for Q in Quarter_Index loop
            if (case Shape is
                   when Rows    => Q / 2 = Part,
                   when Columns => Q mod 2 = Part,
                   when others  => True)
            then
               M.References (List, Q) := Integer_8 (Chosen (List, Part));
               if Arithmetic and then not Inherited (List, Part) then
                  Contexts (Address).Beyond_Zero (List, Q) := Chosen (List, Part) > 0;
               end if;
            end if;
         end loop;
      end Mark;
   begin
      if Upper then
         for List in List_Id loop
            for Part in 0 .. Count - 1 loop
               Inherited (List, Part) :=
                 Uses (Part) (List) and then Layer_Flag (Header.Layer.Motion_Prediction, Motion_Context + List);
            end loop;
         end loop;
      end if;
      for List in List_Id loop
         for Part in 0 .. Count - 1 loop
            if Uses (Part) (List) then
               if Inherited (List, Part) then
                  Inherit_Reference (List, (if Shape = Rows then 2 * Part else Part), Chosen (List, Part));
               else
                  Read_Reference (List, (if Shape = Rows then 2 * Part else Part), Chosen (List, Part));
               end if;
               Mark (List, Part);
            end if;
         end loop;
      end loop;
      for List in List_Id loop
         for Part in 0 .. Count - 1 loop
            declare
               X : constant Block_Index := (if Shape = Columns then 2 * Part else 0);
               Y : constant Block_Index := (if Shape = Rows then 2 * Part else 0);
               W : constant Positive := (if Shape = Columns then 2 else 4);
               H : constant Positive := (if Shape = Rows then 2 else 4);
               Reference : constant Natural := Chosen (List, Part);
               --  The neighbour that predicts a 16x8 or 8x16 partition alone (8.4.1.3).
               Guide : Neighbour;
            begin
               if Uses (Part) (List) then
                  case Shape is
                     when Rows =>
                        Guide := (if Part = 0 then At_Block (List, -1, 0) else At_Block (List, 2, -1));
                     when Columns =>
                        Guide := (if Part = 0 then At_Block (List, 0, -1) else Corner (List, 2, 0, 2));
                     when others =>
                        null;
                  end case;
                  Read_Vector (List, X, Y, W, H, Reference,
                               (if Inherited (List, Part) then Below.Vectors (List, 4 * Y + X)
                                elsif Guide.Reference = Reference then Guide.Vector
                                else Predicted (List, X, Y, W, Reference)));
               else
                  Assign (List, X, Y, W, H, No_Reference, (0, 0));
               end if;
            end;
         end loop;
      end loop;
   end Read_Partitions;

   procedure Read_Quarters (Zero_References : Boolean) is
      M      : Motion renames Motions (Address);
      Types  : array (Quarter_Index) of Natural := [others => 0];
      Limit  : constant Natural := (if Header.Kind = P_Slice then 3 else 12);
      Chosen : array (List_Id, Quarter_Index) of Natural := [others => [others => 0]];

      Inherited : array (List_Id, Quarter_Index) of Boolean := [others => [others => False]];

      function Used (Q : Quarter_Index; List : List_Id) return Boolean is
        (if Header.Kind = P_Slice then List = 0 else Sub_Use (Types (Q)) (List));

      --  In a layer above the lowest one, the motion of direct blocks depends on both lists of the blocks before them:
      --  all differences are read before any vector is known.
      procedure Read_Upper_Vectors is
         type Step is record
            Across, Down : Integer := 0;
         end record;
         Steps : array (List_Id, Block_Index) of Step;

         generic
            with procedure Visit (List : List_Id; X, Y : Block_Index; W, H : Positive);
         procedure Visit_Parts (List : List_Id; Q : Quarter_Index);

         procedure Visit_Parts (List : List_Id; Q : Quarter_Index) is
            X : constant Block_Index := 2 * (Q mod 2);
            Y : constant Block_Index := (Q / 2) * 2;
         begin
            case Subs (Q) is
               when Whole =>
                  Visit (List, X, Y, 2, 2);
               when Rows =>
                  Visit (List, X, Y, 2, 1);
                  Visit (List, X, Y + 1, 2, 1);
               when Columns =>
                  Visit (List, X, Y, 1, 2);
                  Visit (List, X + 1, Y, 1, 2);
               when Blocks =>
                  for I in 0 .. 3 loop
                     Visit (List, X + I mod 2, Y + I / 2, 1, 1);
                  end loop;
               when Direct =>
                  null;
            end case;
         end Visit_Parts;

         procedure Read_Step (List : List_Id; X, Y : Block_Index; W, H : Positive) is
         begin
            Read_Difference (List, X, Y, W, H, Steps (List, 4 * Y + X).Across, Steps (List, 4 * Y + X).Down);
         end Read_Step;

         procedure Settle (List : List_Id; X, Y : Block_Index; W, H : Positive) is
            Q : constant Quarter_Index := (Y / 2) * 2 + X / 2;
         begin
            Give_Vector
              (List, X, Y, W, H, Chosen (List, Q),
               (if Inherited (List, Q) then Below.Vectors (List, 4 * Y + X)
                else Predicted (List, X, Y, W, Chosen (List, Q))),
               Steps (List, 4 * Y + X).Across, Steps (List, 4 * Y + X).Down);
         end Settle;

         procedure Read_Steps is new Visit_Parts (Read_Step);
         procedure Settle_Parts is new Visit_Parts (Settle);
      begin
         for List in List_Id loop
            for Q in Quarter_Index loop
               if Subs (Q) /= Direct and then Used (Q, List) then
                  Read_Steps (List, Q);
               end if;
            end loop;
         end loop;
         for Q in Quarter_Index loop
            if Subs (Q) = Direct then
               Assign_Upper_Direct (2 * (Q mod 2), (Q / 2) * 2, 2);
            else
               for List in List_Id loop
                  if Used (Q, List) then
                     Settle_Parts (List, Q);
                  else
                     Assign (List, 2 * (Q mod 2), (Q / 2) * 2, 2, 2, No_Reference, (0, 0));
                  end if;
               end loop;
            end if;
         end loop;
      end Read_Upper_Vectors;
   begin
      for Q in Quarter_Index loop
         Types (Q) := (if Arithmetic then Sub_Type_CABAC else Read_UE (Source, Limit));
         Subs (Q) := (if Header.Kind = P_Slice then Sub_Shape_P (Types (Q)) else Sub_Shape_B (Types (Q)));
      end loop;
      if Upper then
         for List in List_Id loop
            for Q in Quarter_Index loop
               Inherited (List, Q) :=
                 Subs (Q) /= Direct and then Used (Q, List)
                 and then Layer_Flag (Header.Layer.Motion_Prediction, Motion_Context + List);
            end loop;
         end loop;
      elsif (for some Q in Quarter_Index => Subs (Q) = Direct) then
         Prepare_Direct;
      end if;
      for List in List_Id loop
         for Q in Quarter_Index loop
            if Subs (Q) /= Direct and then Used (Q, List) then
               if Inherited (List, Q) then
                  Inherit_Reference (List, Q, Chosen (List, Q));
               elsif not Zero_References then
                  Read_Reference (List, Q, Chosen (List, Q));
               end if;
               M.References (List, Q) := Integer_8 (Chosen (List, Q));
               if Arithmetic and then not Inherited (List, Q) then
                  Contexts (Address).Beyond_Zero (List, Q) := Chosen (List, Q) > 0;
               end if;
            end if;
         end loop;
      end loop;
      if Upper then
         Read_Upper_Vectors;
         return;
      end if;
      for List in List_Id loop
         for Q in Quarter_Index loop
            declare
               X : constant Block_Index := 2 * (Q mod 2);
               Y : constant Block_Index := (Q / 2) * 2;
               R : constant Natural := Chosen (List, Q);

               procedure Part (Right, Down : Natural; W, H : Positive) is
               begin
                  Read_Vector (List, X + Right, Y + Down, W, H, R, Predicted (List, X + Right, Y + Down, W, R));
               end Part;
            begin
               if Subs (Q) = Direct then
                  Assign_Direct (List, Q);
               elsif not Used (Q, List) then
                  Assign (List, X, Y, 2, 2, No_Reference, (0, 0));
               else
                  case Subs (Q) is
                     when Whole =>
                        Part (0, 0, 2, 2);
                     when Rows =>
                        Part (0, 0, 2, 1);
                        Part (0, 1, 2, 1);
                     when Columns =>
                        Part (0, 0, 1, 2);
                        Part (1, 0, 1, 2);
                     when Blocks | Direct =>
                        for I in 0 .. 3 loop
                           Part (I mod 2, I / 2, 1, 1);
                        end loop;
                  end case;
               end if;
            end;
         end loop;
      end loop;
   end Read_Quarters;

   ---------------------------------------------------------------------------------------------------------------
   --  Residuals (7.3.5.3).

   --  QP'c of the macroblock for a chroma plane.
   function Plane_QP (P : Positive) return Natural is
     (Chroma_QP (MBs (Address).QP, (if P = 1 then PPS.Cb_Offset else PPS.Cr_Offset), Depth_Of (P))
      + 6 * (Depth_Of (P) - 8));

   --  The quantiser of a plane that is coded as luma is.
   function Component_QP (C : Plane_Index) return Natural is
     (if C = 0 then MBs (Address).QP + QP_Offset else Plane_QP (C));

   --  Whether the levels of the macroblock are the residual itself (TransformBypassModeFlag).
   function Bypass_Transform return Boolean is
     (Codec.Active.Lossless and then MBs (Address).QP + QP_Offset = 0);

   --  Whether they stay as they are, for a prediction that is transformed itself (8.6).
   function Is_Raw return Boolean is
     (Work = Parsing or else MBs (Address).SI or else (Header.SP and then MBs (Address).Kind = Inter));

   --  The row of 4x4 luma blocks that a chroma block lies beside, and the block of the macroblock to the left.
   function Beside (Q : Chroma_Block) return Block_Row is ((Q / 2) * (4 / Chroma_Rows));
   function Left_Chroma (Q : Chroma_Block) return Chroma_Block is
     (Left_Row (Beside (Q)) / (4 / Chroma_Rows) * 2 + 1);

   --  nC for a luma block and a chroma AC block (9.2.1).
   function Average_Total (There_A, There_B : Boolean; A, B : Unsigned_8) return Natural is
     (if There_A and then There_B then (Natural (A) + Natural (B) + 1) / 2
      elsif There_A then Natural (A) elsif There_B then Natural (B) else 0);

   --  Whether the totals of a neighbour count: with data partitions they may be missing for inter macroblocks,
   --  on which intra macroblocks must not depend then.
   function Counts (There : Boolean; Other : Integer) return Boolean is
     (There and then not (Header.Partitioned and then PPS.Constrained_Intra and then MBs (Address).Kind /= Inter
                          and then MBs (Other).Kind = Inter));

   function Luma_Total_Context (C : Plane_Index; B : Block_Index) return Natural is
      A_There : constant Boolean := B mod 4 = 0 and then Counts (Has_A, Left_MB (B / 4));
      B_There : constant Boolean := B < 4 and then Counts (Has_B, Index_B);
   begin
      return Average_Total
        (B mod 4 > 0 or else A_There,
         B >= 4 or else B_There,
         (if B mod 4 > 0 then MBs (Address).Totals (C, B - 1)
          elsif A_There then MBs (Left_MB (B / 4)).Totals (C, Left_Row (B / 4) * 4 + 3) else 0),
         (if B >= 4 then MBs (Address).Totals (C, B - 4)
          elsif B_There then MBs (Index_B).Totals (C, B + 12) else 0));
   end Luma_Total_Context;

   function Chroma_Total_Context (P : Positive; Q : Chroma_Block) return Natural is
      A_There : constant Boolean := Q mod 2 = 0 and then Counts (Has_A, Left_MB (Beside (Q)));
      B_There : constant Boolean := Q < 2 and then Counts (Has_B, Index_B);
   begin
      return Average_Total
        (Q mod 2 > 0 or else A_There,
         Q >= 2 or else B_There,
         (if Q mod 2 > 0 then MBs (Address).Totals (P, Q - 1)
          elsif A_There then MBs (Left_MB (Beside (Q))).Totals (P, Left_Chroma (Q)) else 0),
         (if Q >= 2 then MBs (Address).Totals (P, Q - 2)
          elsif B_There then MBs (Index_B).Totals (P, Q + 2 * Chroma_Rows - 2) else 0));
   end Chroma_Total_Context;

   --  Read a block of levels (CAVLC) from the slice, or from the data partition that has the residuals of the
   --  macroblock.
   procedure Read_Levels (Size : Positive; Context : Natural; Part : Scan_Range := Whole_Scan) is
      Id : constant Partition_Id := (if MBs (Address).Kind = Inter then 2 else 1);
   begin
      if not Header.Partitioned then
         Read_Block (Source, Size, Context, Block, Part);
      elsif Parts (Id).Present then
         Read_Block (Parts (Id).Source, Size, Context, Block);
         if Parts (Id).Source.Failed then
            Bad ("invalid or truncated data partition");
         end if;
      else
         Block.Count := 0;
         Bad ("data partition is missing");
      end if;
   end Read_Levels;

   --  coded_block_flag with its context (9.3.3.1.1.9): Flag is the bit of the block in Macroblock.Coded,
   --  Left and Above the bits of its neighbours, in this macroblock when Inside_A or Inside_B.
   --  Row is the row of 4x4 blocks that the block starts at.
   function Is_Coded
     (Category : Block_Category; Flag, Left, Above : Natural; Inside_A, Inside_B : Boolean; Row : Block_Row := 0)
      return Boolean
   is
      Here    : Macroblock renames MBs (Address);
      Missing : constant Natural := Boolean'Pos (Here.Kind /= Inter);
      A : constant Natural :=
        (if Inside_A then Bit (Here.Coded, Left)
         elsif Has_A then Bit (MBs (Left_MB (Row)).Coded, Left) else Missing);
      B : constant Natural :=
        (if Inside_B then Bit (Here.Coded, Above)
         elsif Has_B then Bit (MBs (Index_B).Coded, Above) else Missing);
   begin
      if Next (Coded_Context (Category) + A + 2 * B) = 0 then
         return False;
      end if;
      Here.Coded := Here.Coded or Shift_Left (1, Flag);
      return True;
   end Is_Coded;

   --  The same for the 8x8 block Q of plane C in 4:4:4 video, which notes it for each of its 4x4 blocks. Blocks of
   --  neighbours that are not 8x8 ones count as not coded.
   function Is_Coded_8x8 (C : Plane_Index; Q : Quarter_Index) return Boolean is
      Here  : Macroblock renames MBs (Address);
      B     : constant Block_Index := Raster (4 * Q);
      First : constant Natural := 16 * C;

      function Seen (There : Boolean; Other : Integer; Bit_Index : Natural) return Natural is
        (if not There then Boolean'Pos (Here.Kind /= Inter)
         elsif MBs (Other).Kind = Intra_PCM then 1
         elsif MBs (Other).Transform_8x8 then Bit (MBs (Other).Coded, Bit_Index) else 0);

      Left  : constant Natural :=
        (if Q mod 2 = 1 then Bit (Here.Coded, First + B - 1)
         else Seen (Has_A, Left_MB (B / 4), First + Left_Row (B / 4) * 4 + 3));
      Above : constant Natural :=
        (if Q >= 2 then Bit (Here.Coded, First + B - 4) else Seen (Has_B, Index_B, First + B + 12));
   begin
      if Next (Coded_Context (Category_In (C, Luma_8x8)) + Left + 2 * Above) = 0 then
         return False;
      end if;
      for I in 0 .. 3 loop
         Here.Coded := Here.Coded or Shift_Left (1, First + Raster (4 * Q + I));
      end loop;
      return True;
   end Is_Coded_8x8;

   --  Read a luma block of the category, or the like of plane C, into Block; Block.Count is 0 when nothing is coded.
   procedure Read_Luma (Category : Block_Category; C : Plane_Index; B : Block_Index) is
      First : constant Natural := 16 * C;
      DC    : constant Natural := 48 + C;
   begin
      if not Arithmetic then
         Read_Levels
           ((if Category = Luma_AC then 15 else 16), Luma_Total_Context (C, B),
            (if Category = Luma_DC then Whole_Scan else Sent_Scan));
         MBs (Address).Totals (C, B) := (if Category = Luma_DC then 0 else Total_Count (Block.Count));
      elsif Category = Luma_DC then
         Block.Count := 0;
         if Is_Coded (Category_In (C, Luma_DC), DC, DC, DC, False, False) then
            Read_Block (Engine, Category_In (C, Luma_DC), MB_Field, Block);
         end if;
      else
         Block.Count := 0;
         if Is_Coded (Category_In (C, Category), First + B,
                      First + (if B mod 4 > 0 then B - 1 else Left_Row (B / 4) * 4 + 3),
                      First + (if B >= 4 then B - 4 else B + 12), B mod 4 > 0, B >= 4, B / 4)
         then
            Read_Block (Engine, Category_In (C, Category), MB_Field, Block, Part => Sent_Scan);
         end if;
      end if;
   end Read_Luma;

   --  Transform and scale the chroma DC coefficients in Block (8.5.11).
   procedure Keep_Chroma_DC (P : Positive) is
      List  : constant Natural := P + (if MBs (Address).Kind = Inter then 3 else 0);
      First : constant Natural := 128 * (P - 1);
      C     : array (Chroma_Block) of Integer := [others => 0];
      --  Where the levels of 4:2:2 video belong (8-305).
      Order : constant array (Chroma_Block) of Chroma_Block := [0, 2, 1, 4, 6, 3, 5, 7];
   begin
      if Is_Raw or else Bypass_Transform then
         for K in 1 .. Block.Count loop
            Chroma_Coefficients
              (First + 16 * (if Chroma_Rows = 2 then Block.Positions (K) else Order (Block.Positions (K)))) :=
                Confined (Integer_64 (Block.Levels (K)));
         end loop;
      elsif Chroma_Rows = 2 then
         declare
            QP_C  : constant Natural := Plane_QP (P);
            Scale : constant Natural := Level_Scale_4x4 (List, QP_C mod 6, 0);

            --  Equation 8-326.
            function DC (F : Integer) return Coefficient is
               Product : constant Integer_64 := Integer_64 (F) * Integer_64 (Scale) * 2 ** (QP_C / 6);
            begin
               return Confined ((Product - Product mod 32) / 32);
            end DC;
         begin
            for K in 1 .. Block.Count loop
               C (Block.Positions (K)) := Block.Levels (K);
            end loop;
            Chroma_Coefficients (First) := DC (C (0) + C (1) + C (2) + C (3));
            Chroma_Coefficients (First + 16) := DC (C (0) - C (1) + C (2) - C (3));
            Chroma_Coefficients (First + 32) := DC (C (0) + C (1) - C (2) - C (3));
            Chroma_Coefficients (First + 48) := DC (C (0) - C (1) - C (2) + C (3));
         end;
      else
         declare
            --  Equations 8-325 and 8-327 to 8-329.
            QP_DC : constant Natural := Plane_QP (P) + 3;
            Scale : constant Natural := Level_Scale_4x4 (List, QP_DC mod 6, 0);
            S, D, S_2, D_2 : Integer;
         begin
            for K in 1 .. Block.Count loop
               C (Order (Block.Positions (K))) := Block.Levels (K);
            end loop;
            for J in 0 .. 1 loop
               S := C (J) + C (2 + J);
               D := C (J) - C (2 + J);
               S_2 := C (4 + J) + C (6 + J);
               D_2 := C (4 + J) - C (6 + J);
               C (J) := S + S_2;
               C (2 + J) := S - S_2;
               C (4 + J) := D - D_2;
               C (6 + J) := D + D_2;
            end loop;
            for I in 0 .. 3 loop
               Chroma_Coefficients (First + 32 * I) := Scaled (C (2 * I) + C (2 * I + 1), Scale, QP_DC, 6);
               Chroma_Coefficients (First + 32 * I + 16) := Scaled (C (2 * I) - C (2 * I + 1), Scale, QP_DC, 6);
            end loop;
         end;
      end if;
      Chroma_Filled (8 * (P - 1) .. 8 * (P - 1) + 2 * Chroma_Rows - 1) := [others => True];
   end Keep_Chroma_DC;

   --  The part of residual_luma (7.3.5.3.1) for plane C.
   procedure Read_Luma_Residual (C : Plane_Index) is
      Here    : Macroblock renames MBs (Address);
      Pattern : constant Natural := Here.Coded_Pattern;
      Plain   : constant Boolean := Is_Raw or else Bypass_Transform;
      Is_Inter : constant Natural := Boolean'Pos (Here.Kind = Inter);
      --  The scaling lists of the plane (8.5.9).
      List    : constant Natural := Colour + C + 3 * Is_Inter;
      Large_List : constant Natural := 2 * (Colour + C) + Is_Inter;
      Own_QP  : constant Natural := Component_QP (C);
      M       : constant Natural := Own_QP mod 6;
      Start   : constant Natural := 256 * C;
      B       : Block_Index;

      procedure Note (B : Block_Index) is
      begin
         if C = 0 then
            Here.Nonzero := Here.Nonzero or Shift_Left (Unsigned_16 (1), B);
         end if;
      end Note;
   begin
      if Here.Kind = Intra_16x16 and then Sent_Scan.First = 0 then
         Read_Luma (Luma_DC, C, 0);
         if Block.Count > 0 then
            declare
               D : array (Block_Index) of Integer := [others => 0];
               S : array (Block_Index) of Integer;
               P, Q : Integer;
            begin
               for K in 1 .. Block.Count loop
                  D (Scan_4x4 (Block.Positions (K))) := Block.Levels (K);
               end loop;
               --  Equation 8-320.
               if not Plain then
                  for I in 0 .. 3 loop
                     P := D (4 * I) + D (4 * I + 1);
                     Q := D (4 * I + 2) + D (4 * I + 3);
                     S (4 * I) := P + Q;
                     S (4 * I + 1) := P - Q;
                     P := D (4 * I) - D (4 * I + 1);
                     Q := D (4 * I + 2) - D (4 * I + 3);
                     S (4 * I + 2) := P - Q;
                     S (4 * I + 3) := P + Q;
                  end loop;
                  for J in 0 .. 3 loop
                     P := S (J) + S (4 + J);
                     Q := S (8 + J) + S (12 + J);
                     D (J) := P + Q;
                     D (4 + J) := P - Q;
                     P := S (J) - S (4 + J);
                     Q := S (8 + J) - S (12 + J);
                     D (8 + J) := P - Q;
                     D (12 + J) := P + Q;
                  end loop;
               end if;
               for K in Block_Index loop
                  --  dcY is laid out as the blocks are (6.4.3 with Figure 6-10).
                  Coefficients (Start + 16 * K) :=
                    (if Plain then Confined (Integer_64 (D (K)))
                     else Scaled (D (K), Level_Scale_4x4 (List, M, 0), Own_QP, 6));
                  Luma_Filled (16 * C + K) := Coefficients (Start + 16 * K) /= 0;
               end loop;
            end;
         end if;
      end if;
      for Q in Quarter_Index loop
         if (Pattern / 2 ** Q) mod 2 = 1 and then (Here.Kind /= Intra_16x16 or else Sent_Scan.Last > 0) then
            if Here.Transform_8x8 then
               declare
                  First : constant Natural := Start + 64 * Q;

                  procedure Keep (Position : Natural; Level : Integer) is
                     Place : constant Natural := Scan_8x8 (Position);
                  begin
                     Coefficients (First + Place) :=
                       (if Plain then Confined (Integer_64 (Level))
                        else Scaled (Level, Level_Scale_8x8 (Large_List, M, Place), Own_QP, 6));
                  end Keep;

                  Any : Boolean := False;
               begin
                  if Arithmetic then
                     if Full then
                        Any := Is_Coded_8x8 (C, Q);
                     else
                        --  coded_block_flag is not sent and counts as 1.
                        Any := True;
                        for I in 0 .. 3 loop
                           Here.Coded := Here.Coded or Shift_Left (1, Raster (4 * Q + I));
                        end loop;
                     end if;
                     if Any then
                        Read_Block (Engine, Category_In (C, Luma_8x8), MB_Field, Block, Part => Sent_Scan);
                        for K in 1 .. Block.Count loop
                           Keep (Block.Positions (K), Block.Levels (K));
                        end loop;
                     end if;
                  else
                     for I in 0 .. 3 loop
                        Read_Luma (Luma_4x4, C, Raster (4 * Q + I));
                        for K in 1 .. Block.Count loop
                           Keep (4 * Block.Positions (K) + I, Block.Levels (K));
                        end loop;
                        Any := Any or else Block.Count > 0;
                     end loop;
                  end if;
                  if Any then
                     Luma_Filled (16 * C + 4 * Q) := True;
                     for I in 0 .. 3 loop
                        Note (Raster (4 * Q + I));
                     end loop;
                  end if;
               end;
            else
               for I in 0 .. 3 loop
                  B := Raster (4 * Q + I);
                  Read_Luma ((if Here.Kind = Intra_16x16 then Luma_AC else Luma_4x4), C, B);
                  if Block.Count > 0 then
                     Luma_Filled (16 * C + B) := True;
                     Note (B);
                     for K in 1 .. Block.Count loop
                        declare
                           Place : constant Block_Index :=
                             Scan_4x4 (Block.Positions (K) + (if Here.Kind = Intra_16x16 then 1 else 0));
                        begin
                           Coefficients (Start + 16 * B + Place) :=
                             (if Plain then Confined (Integer_64 (Block.Levels (K)))
                              else Scaled (Block.Levels (K), Level_Scale_4x4 (List, M, Place), Own_QP, 4));
                        end;
                     end loop;
                  end if;
               end loop;
            end if;
         end if;
      end loop;
   end Read_Luma_Residual;

   procedure Read_Residual is
      Here    : Macroblock renames MBs (Address);
      Plain   : constant Boolean := Is_Raw or else Bypass_Transform;
      Pattern : constant Natural := Here.Coded_Pattern;
      List    : constant Natural := (if Here.Kind = Inter then 3 else 0);
   begin
      for C in 0 .. Last_Luma loop
         Read_Luma_Residual (C);
      end loop;

      if Pattern >= 16 and then Chroma_Rows > 0 and then Sent_Scan.First = 0 then
         for P in 1 .. 2 loop
            Block.Count := 0;
            if not Arithmetic then
               Read_Levels (2 * Chroma_Rows, 0);
            elsif Is_Coded (Chroma_DC, 48 + P, 48 + P, 48 + P, False, False) then
               Read_Block (Engine, Chroma_DC, MB_Field, Block, Tall => Chroma_Rows = 4);
            end if;
            if Block.Count > 0 then
               Keep_Chroma_DC (P);
            end if;
         end loop;
      end if;
      if Pattern >= 32 and then Chroma_Rows > 0 and then Sent_Scan.Last > 0 then
         for P in 1 .. 2 loop
            for Q in 0 .. 2 * Chroma_Rows - 1 loop
               Block.Count := 0;
               if not Arithmetic then
                  Read_Levels (15, Chroma_Total_Context (P, Q), Sent_Scan);
                  Here.Totals (P, Q) := Total_Count (Block.Count);
               else
                  declare
                     First : constant Natural := 16 * P;
                  begin
                     if Is_Coded (Chroma_AC, First + Q,
                                  First + (if Q mod 2 = 1 then Q - 1 else Left_Chroma (Q)),
                                  First + (if Q >= 2 then Q - 2 else Q + 2 * Chroma_Rows - 2), Q mod 2 = 1, Q >= 2,
                                  Beside (Q))
                     then
                        Read_Block (Engine, Chroma_AC, MB_Field, Block, Part => Sent_Scan);
                     end if;
                  end;
               end if;
               if Block.Count > 0 then
                  declare
                     QP_C  : constant Natural := Plane_QP (P);
                     First : constant Natural := 128 * (P - 1) + 16 * Q;
                     Place : Block_Index;
                  begin
                     Chroma_Filled (8 * (P - 1) + Q) := True;
                     for K in 1 .. Block.Count loop
                        Place := Scan_4x4 (Block.Positions (K) + 1);
                        Chroma_Coefficients (First + Place) :=
                          (if Plain then Confined (Integer_64 (Block.Levels (K)))
                           else Scaled (Block.Levels (K), Level_Scale_4x4 (List + P, QP_C mod 6, Place), QP_C, 4));
                     end loop;
                  end;
               end if;
            end loop;
         end loop;
      end if;
   end Read_Residual;

   function Luma_Place (X, Y : Natural) return Natural is
     (Place_Of (0) + Y * Luma_Stride + X);

   --  Turn the residual of a lossless macroblock into the sums that vertical or horizontal prediction from sample to
   --  sample makes of it (8.5.15): Wide x High values from First, in 4x4 blocks or, for an 8x8 block, in raster order.
   procedure Accumulate
     (Values : in out Residual; First : Natural; Wide, High : Positive; Across : Boolean; In_Blocks : Boolean)
   is
      function Place (X, Y : Natural) return Natural is
        (First + (if In_Blocks then 16 * ((Y / 4) * (Wide / 4) + X / 4) + (Y mod 4) * 4 + X mod 4 else Y * Wide + X));
   begin
      for Y in 0 .. High - 1 loop
         for X in 0 .. Wide - 1 loop
            if Across and then X > 0 then
               Values (Place (X, Y)) := Values (Place (X, Y)) + Values (Place (X - 1, Y));
            elsif not Across and then Y > 0 then
               Values (Place (X, Y)) := Values (Place (X, Y)) + Values (Place (X, Y - 1));
            end if;
         end loop;
      end loop;
   end Accumulate;

   --  Add the residual of 4x4 block B, or of 8x8 block B / 4, of plane C to the prediction.
   procedure Add_Luma_Block (C : Plane_Index; B : Block_Index; Bypass : Boolean) is
      Target : Sample_Array renames Data_Of (Pic.Planes (Colour + C)).all;
      First  : constant Natural := 256 * C + 16 * B;
   begin
      if MBs (Address).Transform_8x8 then
         declare
            Place : constant Natural := Luma_Place (8 * ((B / 4) mod 2), (B / 8) * 8);
         begin
            if Bypass then
               Add_Plain (Coefficients, First, 8, Target, Place, Luma_Stride, Depth_Of (C));
            else
               Add_8x8 (Coefficients, First, Target, Place, Luma_Stride, Depth_Of (C));
            end if;
         end;
      elsif Bypass then
         Add_Plain
           (Coefficients, First, 4, Target, Luma_Place ((B mod 4) * 4, (B / 4) * 4), Luma_Stride, Depth_Of (C));
      else
         Add_4x4 (Coefficients, First, Target, Luma_Place ((B mod 4) * 4, (B / 4) * 4), Luma_Stride, Depth_Of (C));
      end if;
      Luma_Filled (16 * C + B) := False;
   end Add_Luma_Block;

   procedure Add_Luma is
      Bypass : constant Boolean := Bypass_Transform;
   begin
      for C in 0 .. Last_Luma loop
         for B in Block_Index loop
            if Luma_Filled (16 * C + B) then
               Add_Luma_Block (C, B, Bypass);
            end if;
         end loop;
      end loop;
   end Add_Luma;

   procedure Add_Chroma is
      Bypass : constant Boolean := Bypass_Transform;
      P      : Plane_Index;
      Place  : Natural;
   begin
      for B in Chroma_Filled'Range loop
         if Chroma_Filled (B) then
            P := 1 + B / 8;
            Place := Place_Of (P) + ((B mod 8) / 2) * 4 * Chroma_Stride + 4 * (B mod 2);
            if Bypass then
               Add_Plain (Chroma_Coefficients, 16 * B, 4, Data_Of (Pic.Planes (P)).all, Place, Chroma_Stride,
                          Depth_Of (P));
            else
               Add_4x4 (Chroma_Coefficients, 16 * B, Data_Of (Pic.Planes (P)).all, Place, Chroma_Stride,
                        Depth_Of (P));
            end if;
            Chroma_Filled (B) := False;
         end if;
      end loop;
   end Add_Chroma;

   --  8.6: the residual of an SI macroblock, or of an inter macroblock of an SP slice, whose levels were kept
   --  unscaled, joins the transformed prediction in the picture; the sums are quantised with QS and replace it.
   package Switching is
      --  One 4x4 luma block, and all of chroma.
      procedure Rebuild_Luma (B : Block_Index);
      procedure Rebuild_Chroma;
   end Switching;

   package body Switching is
      type Small_Quantiser is array (Natural range 0 .. 5, Natural range 0 .. 2) of Positive;
      --  LevelScale2 (8-419).
      Quantiser : constant Small_Quantiser :=
        [[13_107, 5_243, 8_066], [11_916, 4_660, 7_490], [10_082, 4_194, 6_554], [9_362, 3_647, 5_825],
         [8_192, 3_355, 5_243], [7_282, 2_893, 4_559]];
      --  A (8-417).
      Gain : constant array (Natural range 0 .. 2) of Positive := [16, 25, 20];
      type Block_Values is array (Block_Index) of Integer_64;

      function Kind_Of (Place : Block_Index) return Natural is
        (if (Place / 4) mod 2 = 0 and then Place mod 2 = 0 then 0
         elsif (Place / 4) mod 2 = 1 and then Place mod 2 = 1 then 1 else 2);

      --  The prediction at First of Data, transformed (8-415), and zeros in its place.
      procedure Take (Data : in out Sample_Array; First, Stride : Natural; Values : out Block_Values) is
         procedure Turn (A, B, C, D : Block_Index) is
            Outer : constant Integer_64 := Values (A) + Values (D);
            Inner : constant Integer_64 := Values (B) + Values (C);
            Wide  : constant Integer_64 := Values (A) - Values (D);
            Close : constant Integer_64 := Values (B) - Values (C);
         begin
            Values (A) := Outer + Inner;
            Values (B) := 2 * Wide + Close;
            Values (C) := Outer - Inner;
            Values (D) := Wide - 2 * Close;
         end Turn;
      begin
         for I in Block_Index loop
            Values (I) := Integer_64 (Data (First + (I / 4) * Stride + I mod 4));
            Data (First + (I / 4) * Stride + I mod 4) := 0;
         end loop;
         for I in 0 .. 3 loop
            Turn (4 * I, 4 * I + 1, 4 * I + 2, 4 * I + 3);
         end loop;
         for J in 0 .. 3 loop
            Turn (J, 4 + J, 8 + J, 12 + J);
         end loop;
      end Take;

      --  Value divided by the quantiser step QS; More is 1 for chroma DC, whose values are twice as large.
      function Quantised (Value : Integer_64; QS, Kind : Natural; More : Natural := 0) return Integer is
         Shift : constant Natural := 15 + More + QS / 6;
         Size  : constant Integer_64 :=
           (abs Value * Integer_64 (Quantiser (QS mod 6, Kind)) + 2 ** (Shift - 1)) / 2 ** Shift;
      begin
         return Integer (if Value < 0 then -Size else Size);
      end Quantised;

      --  The level that stands for the prediction's coefficient Value and the coded Level.
      function Joined (Value : Integer_64; Level : Coefficient; List, QP_Here, QS : Natural; Place : Block_Index)
         return Integer
      is
         Kind : constant Natural := Kind_Of (Place);
      begin
         if Header.Switching or else MBs (Address).SI then
            return Quantised (Value, QS, Kind) + Integer (Level);
         end if;
         return Quantised
           (Value + Floor_Shift (Integer_64 (Level) * Integer_64 (Level_Scale_4x4 (List, QP_Here mod 6, Place))
                                 * Integer_64 (Gain (Kind)) * 2 ** (QP_Here / 6), 10),
            QS, Kind);
      end Joined;

      procedure Rebuild_Luma (B : Block_Index) is
         Values : Block_Values;
      begin
         Take (Data_Of (Pic.Planes (0)).all, Luma_Place ((B mod 4) * 4, (B / 4) * 4), Luma_Stride, Values);
         for K in Block_Index loop
            Coefficients (16 * B + K) :=
              Scaled (Joined (Values (K), Coefficients (16 * B + K), 3, MBs (Address).QP, Header.QS, K),
                      Level_Scale_4x4 (3, Header.QS mod 6, K), Header.QS, 4);
         end loop;
         Add_Luma_Block (0, B, Bypass => False);
      end Rebuild_Luma;

      procedure Rebuild_Chroma is
         Values : Block_Values;
      begin
         for P in 1 .. 2 loop
            declare
               Offset : constant Integer := (if P = 1 then PPS.Cb_Offset else PPS.Cr_Offset);
               QP_C   : constant Natural := Plane_QP (P);
               QS_C   : constant Natural := Chroma_QP (Header.QS, Offset, 8);
               Scale  : constant Natural := Level_Scale_4x4 (3 + P, QS_C mod 6, 0);
               First  : constant Natural := 128 * (P - 1);
               type Quad is array (Natural range 0 .. 3) of Integer_64;
               D      : Quad;

               function Turned (V : Quad) return Quad is
                 [V (0) + V (1) + V (2) + V (3), V (0) - V (1) + V (2) - V (3),
                  V (0) + V (1) - V (2) - V (3), V (0) - V (1) - V (2) + V (3)];
            begin
               for Q in Quad'Range loop
                  Take (Data_Of (Pic.Planes (P)).all, Place_Of (P) + (Q / 2) * 4 * Chroma_Stride + 4 * (Q mod 2),
                        Chroma_Stride, Values);
                  D (Q) := Values (0);
                  for K in 1 .. 15 loop
                     Chroma_Coefficients (First + 16 * Q + K) :=
                       Scaled (Joined (Values (K), Chroma_Coefficients (First + 16 * Q + K), 3 + P, QP_C, QS_C, K),
                               Level_Scale_4x4 (3 + P, QS_C mod 6, K), QS_C, 4);
                  end loop;
               end loop;
               D := Turned (D);
               for Q in Quad'Range loop
                  declare
                     Level : constant Integer_64 := Integer_64 (Chroma_Coefficients (First + 16 * Q));
                  begin
                     D (Q) := Integer_64
                       (if Header.Switching or else MBs (Address).SI
                         then Quantised (D (Q), QS_C, 0, 1) + Integer (Level)
                        else Quantised
                          (D (Q) + Floor_Shift (Level * Integer_64 (Level_Scale_4x4 (3 + P, QP_C mod 6, 0)) * 16
                                                * 2 ** (QP_C / 6), 9), QS_C, 0, 1));
                  end;
               end loop;
               D := Turned (D);
               for Q in Quad'Range loop
                  --  Equation 8-431, which switching pictures need as well.
                  Chroma_Coefficients (First + 16 * Q) :=
                    Confined (Floor_Shift (D (Q) * Integer_64 (Scale) * 2 ** (QS_C / 6), 5));
                  Chroma_Filled (8 * (P - 1) + Q) := True;
               end loop;
            end;
         end loop;
         Add_Chroma;
      end Rebuild_Chroma;
   end Switching;

   procedure Rebuild_SP is
   begin
      for B in Block_Index loop
         Switching.Rebuild_Luma (B);
      end loop;
      Switching.Rebuild_Chroma;
   end Rebuild_SP;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra macroblocks (8.3).

   function Usable (There : Boolean; Other : Integer) return Boolean is
     (There and then not (PPS.Constrained_Intra
                          and then (MBs (Other).Kind = Inter
                                    or else (MBs (Other).SI and then not MBs (Address).SI))));

   --  Whether all samples to the left of the upper or the lower half may be used. Lines of a frame macroblock
   --  next to a field pair belong to both of its macroblocks by turns.
   function Left_Usable (Half : Natural) return Boolean is
     (Usable (Has_A, Left_MB (2 * Half))
      and then (not Adaptive or else not Has_A or else MB_Field or else not MBs (Left_MB (0)).Field
                or else Usable (True, Left_MB (0) + Width)));

   type Mode_List is array (Block_Index) of Directional_Mode;
   Modes : Mode_List := [others => 2];

   procedure Read_Intra_Modes (Large : Boolean) is
      Here      : Macroblock renames MBs (Address);
      Step      : constant Positive := (if Large then 4 else 1);
      B         : Block_Index;
      A_There, B_There : Boolean;
      A_Mode, B_Mode, Mode : Natural;
      Rest      : Natural;

      procedure Look (Inside, There : Boolean; Other : Integer; Inner, Outer : Integer; Mode : out Natural;
                      Usable_Mode : out Boolean) is
      begin
         Mode := 2;
         Usable_Mode := True;
         if Inside then
            Mode := Natural (Here.Intra_Modes (Inner));
         elsif not There then
            Usable_Mode := False;
         elsif Upper then
            --  F.8.3.1: macroblocks count as what they are with what they take from below.
            declare
               Own : Layer_Macroblock renames Codec.Layer.Macroblocks (Other);
            begin
               if PPS.Constrained_Intra
                 and then (Own.Kind in Intra_Base | Inter
                           or else (Own.Kind = Intra_PCM and then Own.Base_Mode
                                    and then not Header.Layer.Level_Prediction))
               then
                  Usable_Mode := False;
               elsif Own.Kind in Intra_4x4 | Intra_8x8 then
                  Mode := Natural (Own.Modes (Outer));
               end if;
            end;
         elsif PPS.Constrained_Intra and then MBs (Other).Kind = Inter then
            Usable_Mode := False;
         else
            Mode := Natural (MBs (Other).Intra_Modes (Outer));
         end if;
      end Look;

      Use_Predicted : Boolean;
      Count : constant Natural := 16 / Step;
   begin
      for I in 0 .. Count - 1 loop
         B := Raster (I * Step);
         Look (B mod 4 > 0, Has_A, Left_MB (B / 4), B - 1, Left_Row (B / 4) * 4 + 3, A_Mode, A_There);
         Look (B >= 4, Has_B, Index_B, B - 4, (B + 12) mod 16, B_Mode, B_There);
         Mode := (if A_There and then B_There then Natural'Min (A_Mode, B_Mode) else 2);
         Use_Predicted := (if Arithmetic then Next (68) = 1 else Read_Flag (Source));
         if not Use_Predicted then
            if Arithmetic then
               Rest := Next (69);
               Rest := Rest + 2 * Next (69);
               Rest := Rest + 4 * Next (69);
            else
               Rest := Read (Source, 3);
            end if;
            Mode := (if Rest < Mode then Rest else Rest + 1);
         end if;
         Modes (I) := Mode;
         for K in 0 .. Step - 1 loop
            Here.Intra_Modes (Raster (I * Step + K)) := Integer_8 (Mode);
         end loop;
      end loop;
   end Read_Intra_Modes;

   procedure Reconstruct_NxN (C : Plane_Index) is
      Here  : Macroblock renames MBs (Address);
      Luma  : Sample_Array renames Data_Of (Pic.Planes (Colour + C)).all;
      Bypass : constant Boolean := Bypass_Transform;
      Large : constant Boolean := Here.Transform_8x8;
      Size  : constant Positive := (if Large then 8 else 4);
      Edge  : Edge_Samples := [others => 128];
      From_B : constant Boolean := Usable (Has_B, Index_B);
      From_C : constant Boolean := Usable (Has_C, Index_C);
      From_D : constant Boolean := Usable (Has_D, Corner_MB (0));
   begin
      for I in 0 .. (if Large then 3 else 15) loop
         declare
            B : constant Block_Index := (if Large then (I / 2) * 8 + 2 * (I mod 2) else Raster (I));
            X : constant Natural := (B mod 4) * 4;
            Y : constant Natural := (B / 4) * 4;
            P : constant Natural := Luma_Place (X, Y);
            Left   : constant Boolean := X > 0 or else Left_Usable (Y / 8);
            Above  : constant Boolean := Y > 0 or else From_B;
            Corner : constant Boolean :=
              (if X > 0 and then Y > 0 then True elsif X > 0 then From_B
               elsif Y > 0 then Usable (Has_A, Corner_MB (Y / 4)) else From_D);
            --  Whether the blocks above and to the right are decoded already.
            Right  : constant Boolean :=
              (if Y = 0 then (if X + Size < 16 then From_B else From_C)
               elsif X + Size >= 16 then False
               elsif Large then True
               else Raster (B - 3) < I);
            Mode   : constant Directional_Mode := Modes (I);
            Filled : constant Natural := (if Large then 4 * I else B);
         begin
            if (Mode in 0 | 3 .. 7 and then not Above) or else (Mode in 1 | 4 .. 6 | 8 and then not Left)
              or else (Mode in 4 .. 6 and then not Corner)
            then
               Bad ("intra prediction from samples that are not available");
               return;
            end if;
            if Left then
               for K in 0 .. Size - 1 loop
                  Edge (Size - 1 - K) := Natural (Luma (P + K * Luma_Stride - 1));
               end loop;
            end if;
            if Corner then
               Edge (Size) := Natural (Luma (P - Luma_Stride - 1));
            end if;
            if Above then
               for K in 0 .. Size - 1 loop
                  Edge (Size + 1 + K) := Natural (Luma (P - Luma_Stride + K));
               end loop;
               for K in Size .. 2 * Size - 1 loop
                  Edge (Size + 1 + K) :=
                    (if Right then Natural (Luma (P - Luma_Stride + K)) else Edge (2 * Size));
               end loop;
            end if;
            if Large then
               Smooth_Edge (Edge, Left, Above, Corner);
            end if;
            Predict_Directional (Mode, Size, Edge, Left, Above, Luma, P, Luma_Stride, Depth_Of (C));
            if Here.SI then
               Switching.Rebuild_Luma (B);
            elsif Luma_Filled (16 * C + Filled) then
               if Bypass and then Mode in 0 | 1 then
                  Accumulate (Coefficients, 256 * C + 16 * Filled, Size, Size, Across => Mode = 1,
                              In_Blocks => not Large);
               end if;
               Add_Luma_Block (C, Filled, Bypass);
            end if;
         end;
      end loop;
   end Reconstruct_NxN;

   --  A block mode that uses samples that are not there.
   function Impossible (Mode : Block_Mode; Left, Above, Corner : Boolean) return Boolean is
     (case Mode is
         when Vertical   => not Above,
         when Horizontal => not Left,
         when DC         => False,
         when Planar     => not (Left and then Above and then Corner));

   procedure Reconstruct_Intra_Blocks (Mode_16x16 : Natural) is
      Here  : Macroblock renames MBs (Address);
      Upper : constant Boolean := Left_Usable (0);
      Lower : constant Boolean := Left_Usable (1);
      Left  : constant Boolean := Upper and then Lower;
      Above : constant Boolean := Usable (Has_B, Index_B);
      Corner : constant Boolean := Usable (Has_D, Corner_MB (0));
      Luma_Mode : constant Block_Mode :=
        (case Mode_16x16 is when 0 => Vertical, when 1 => Horizontal, when 2 => DC, when others => Planar);
      Chroma_Mode : constant Block_Mode :=
        (case Here.Chroma_Mode is when 0 => DC, when 1 => Horizontal, when 2 => Vertical, when 3 => Planar);
   begin
      if (Here.Kind = Intra_16x16 and then Impossible (Luma_Mode, Left, Above, Corner))
        or else Impossible (Chroma_Mode, Left, Above, Corner)
      then
         Bad ("intra prediction from samples that are not available");
         return;
      end if;
      for C in 0 .. Last_Luma loop
         if Here.Kind = Intra_16x16 then
            Predict_Block (Luma_Mode, 16, 16, Left, Above, Data_Of (Pic.Planes (Colour + C)).all, Luma_Place (0, 0),
                           Luma_Stride, Has_Lower_Left => Left, Depth => Depth_Of (C));
            if Bypass_Transform and then Luma_Mode in Vertical | Horizontal then
               Accumulate (Coefficients, 256 * C, 16, 16, Across => Luma_Mode = Horizontal, In_Blocks => True);
               Luma_Filled (16 * C .. 16 * C + 15) := [others => True];
            end if;
         else
            Reconstruct_NxN (C);
         end if;
      end loop;
      if Here.Kind = Intra_16x16 then
         Add_Luma;
      end if;
      for P in 1 .. Last_Chroma loop
         Predict_Block (Chroma_Mode, 8, 4 * Chroma_Rows, (if Chroma_Mode = DC then Upper else Left), Above,
                        Data_Of (Pic.Planes (P)).all, Place_Of (P), Chroma_Stride, Has_Lower_Left => Lower,
                        Depth => Depth_Of (P));
         if Bypass_Transform and then Chroma_Mode in Vertical | Horizontal then
            Accumulate (Chroma_Coefficients, 128 * (P - 1), 8, 4 * Chroma_Rows, Across => Chroma_Mode = Horizontal,
                        In_Blocks => True);
            Chroma_Filled (8 * (P - 1) .. 8 * (P - 1) + 2 * Chroma_Rows - 1) := [others => True];
         end if;
      end loop;
      if Here.SI then
         Switching.Rebuild_Chroma;
      else
         Add_Chroma;
      end if;
   end Reconstruct_Intra_Blocks;

   --  Samples come from Source, which is the slice or its data partition B.
   procedure Read_PCM (Source : in out Bit_Source) is
      Here : Macroblock renames MBs (Address);
      Bits : constant Natural :=
        256 * Codec.Active.Bit_Depth
        + (if Full then 512 else 64 * Chroma_Rows) * Codec.Active.Chroma_Depth;
   begin
      if Arithmetic then
         Source.Position := Natural_64'Min (Source.Stop, Consumed (Engine, Source));
      end if;
      if Source.Position mod 8 /= 0 then
         Skip (Source, Natural (8 - Source.Position mod 8));
      end if;
      if Source.Stop - Source.Position < Natural_64 (Bits) then
         Bad ("pcm samples run past the slice");
         return;
      end if;
      if Work = Parsing then
         for K in 0 .. 255 loop
            Coefficients (K) := Coefficient (Read (Source, 8));
         end loop;
         for K in 0 .. 127 loop
            Chroma_Coefficients ((K / 64) * 128 + K mod 64) := Coefficient (Read (Source, 8));
         end loop;
      end if;
      for C in 0 .. (if Work = Parsing then -1 else Last_Luma) loop
         for Y in 0 .. 15 loop
            for X in 0 .. 15 loop
               Data_Of (Pic.Planes (Colour + C)) (Luma_Place (X, Y)) := Sample (Read (Source, Depth_Of (C)));
            end loop;
         end loop;
      end loop;
      for P in 1 .. (if Work = Parsing then 0 else Last_Chroma) loop
         for Y in 0 .. 4 * Chroma_Rows - 1 loop
            for X in 0 .. 7 loop
               Data_Of (Pic.Planes (P)) (Place_Of (P) + Y * Chroma_Stride + X) := Sample (Read (Source, Depth_Of (P)));
            end loop;
         end loop;
      end loop;
      Here.QP := 0;
      Here.Coded_Pattern := 47;
      Here.Totals := [others => [others => 16]];
      Here.Coded := Unsigned_64'Last;
      Changed_QP := False;
      if Arithmetic then
         AVC_Entropy.Start (Engine, Source);
      end if;
   end Read_PCM;

   ---------------------------------------------------------------------------------------------------------------
   --  macroblock_layer (7.3.5).

   procedure Read_Transform_Flag is
      Here : Macroblock renames MBs (Address);
   begin
      Here.Transform_8x8 :=
        (if Arithmetic
         then Next (399 + Boolean'Pos (Has_A and then MBs (Left_MB (0)).Transform_8x8)
                    + Boolean'Pos (Has_B and then MBs (Index_B).Transform_8x8)) = 1
         else Read_Flag (Source));
   end Read_Transform_Flag;

   --  The pattern of a neighbour, of which skipped and I_PCM macroblocks have none.
   function Neighbour_Pattern (Other : Natural) return Natural is
     (if MBs (Other).Kind = Intra_PCM then 0 else MBs (Other).Coded_Pattern);

   procedure Read_Pattern_And_Residual (Transform_Choice : Boolean) is
      Here  : Macroblock renames MBs (Address);
      Change : Integer;
   begin
      if Upper then
         if Header.Kind /= I_Slice and then Here.Kind = Inter then
            Keeps_Residual :=
              Layer_Flag (Header.Layer.Residual_Prediction, Residual_Context + Boolean'Pos (not Inherits));
         end if;
         if Header.Layer.Skipped or else Header.Layer.Scan_Last < Header.Layer.Scan_First then
            Here.Coded_Pattern := 0;
            Changed_QP := False;
            return;
         end if;
      end if;
      if Here.Kind /= Intra_16x16 then
         if Arithmetic then
            Here.Coded_Pattern := Coded_Pattern_CABAC;
         else
            declare
               Code : Integer := Read_UE (Source, (if Chroma_Rows = 0 then 15 elsif Upper then 48 else 47));
            begin
               if Upper and then Header.Layer.Below >= 0
                 and then Header.Layer.Scan_Last - Header.Layer.Scan_First < 15
               then
                  --  F.7.4.6: another value stands for that of a neighbour.
                  Code := Code - 1;
               end if;
               if Code < 0 then
                  Here.Coded_Pattern :=
                    (if Has_A then Neighbour_Pattern (Left_MB (0)) elsif Has_B then Neighbour_Pattern (Index_B) else 0);
               elsif Code = 48 then
                  Bad ("coded block pattern out of range");
               else
                  Here.Coded_Pattern :=
                    (if Chroma_Rows = 0 then
                      (if Here.Kind = Inter then AVC_Tables.Inter_Luma_Pattern (Code)
                       else AVC_Tables.Intra_Luma_Pattern (Code))
                     elsif Here.Kind = Inter then AVC_Tables.Inter_Coded_Block_Pattern (Code)
                     else AVC_Tables.Intra_Coded_Block_Pattern (Code));
               end if;
            end;
         end if;
         if Transform_Choice and then Here.Coded_Pattern mod 16 > 0 then
            Read_Transform_Flag;
         end if;
      end if;
      if Here.Coded_Pattern > 0 or else Here.Kind = Intra_16x16 then
         Change := (if Arithmetic then QP_Delta_CABAC else Read_SE (Source));
         if Change not in -26 - QP_Offset / 2 .. 25 + QP_Offset / 2 then
            Bad ("quantiser change out of range");
            return;
         end if;
         Changed_QP := Change /= 0;
         QP := (QP + Change + 52 + 2 * QP_Offset) mod (52 + QP_Offset) - QP_Offset;
         Here.QP := QP;
         Read_Residual;
      else
         Changed_QP := False;
      end if;
   end Read_Pattern_And_Residual;

   procedure Read_Intra_Macroblock (Kind : Natural) is
      Here : Macroblock renames MBs (Address);
   begin
      Motions (Address) := (Intra => True, Field => MB_Field, others => <>);
      if Kind > 25 then
         Bad ("reserved macroblock type");
         return;
      elsif Kind = 25 then
         Here.Kind := Intra_PCM;
         if not Header.Partitioned then
            Read_PCM (Source);
         elsif Parts (1).Present then
            Read_PCM (Parts (1).Source);
         else
            Bad ("data partition is missing");
         end if;
         return;
      end if;
      Here.Kind := (if Kind = 0 then Intra_NxN else Intra_16x16);
      if Kind = 0 then
         if PPS.Transform_8x8 and then not Here.SI then
            Read_Transform_Flag;
         end if;
         Read_Intra_Modes (Here.Transform_8x8);
      else
         Here.Coded_Pattern := (((Kind - 1) / 4) mod 3) * 16 + (if Kind >= 13 then 15 else 0);
      end if;
      if Chroma_Rows = 0 then
         null;
      elsif Arithmetic then
         if Next (64 + Boolean'Pos (Has_A and then MBs (Left_MB (0)).Chroma_Mode > 0)
                  + Boolean'Pos (Has_B and then MBs (Index_B).Chroma_Mode > 0)) = 1
         then
            Here.Chroma_Mode := 1;
            while Here.Chroma_Mode < 3 and then Next (67) = 1 loop
               Here.Chroma_Mode := Here.Chroma_Mode + 1;
            end loop;
         end if;
      else
         Here.Chroma_Mode := Read_UE (Source, 3);
      end if;
      Read_Pattern_And_Residual (False);
      Mode_16x16 := (if Kind = 0 then 0 else (Kind - 1) mod 4);
      if Result.Kind = Fine and then Work /= Parsing then
         Reconstruct_Intra_Blocks (Mode_16x16);
      end if;
   end Read_Intra_Macroblock;

   procedure Read_Inter_Macroblock (Kind : Natural) is
      Here  : Macroblock renames MBs (Address);
      Small : Boolean := False;
   begin
      Shape := Whole;
      Subs := [others => Whole];
      if Header.Kind = B_Slice and then Kind = 0 then
         Here.Direct := True;
         Predict_Direct_Macroblock;
         if Result.Kind = Fine then
            Read_Pattern_And_Residual (PPS.Transform_8x8 and then Codec.Active.Direct_8x8);
         end if;
      else
         Motions (Address) := (Intra => False, Field => MB_Field, others => <>);
         Load_Neighbours (1);
         if Header.Kind = P_Slice then
            case Kind is
               when 0 =>
                  Read_Partitions ([0 => First_Only], 1);
               when 1 | 2 =>
                  Shape := (if Kind = 1 then Rows else Columns);
                  Read_Partitions ([0 .. 1 => First_Only], 2);
               when others =>
                  Shape := Quarters;
                  Read_Quarters (Zero_References => Kind = 4);
            end case;
         else
            case Kind is
               when 1 .. 3 =>
                  Read_Partitions
                    ([0 => (if Kind = 1 then First_Only elsif Kind = 2 then Second_Only else Both)], 1);
               when 22 =>
                  Shape := Quarters;
                  Read_Quarters (Zero_References => False);
               when others =>
                  Shape := (if Kind mod 2 = 0 then Rows else Columns);
                  Read_Partitions ([Upper_Use ((Kind - 4) / 2), Lower_Use ((Kind - 4) / 2)], 2);
            end case;
         end if;
         if Shape = Quarters then
            Small := (for some Q in Quarter_Index =>
                        Subs (Q) in Rows | Columns | Blocks
                        or else (Subs (Q) = Direct and then not Codec.Active.Direct_8x8));
         end if;
         if Result.Kind /= Fine then
            return;
         end if;
         Predict_Inter (Shape, Subs);
         if Result.Kind = Fine then
            Read_Pattern_And_Residual (PPS.Transform_8x8 and then not Small);
         end if;
      end if;
      if Result.Kind /= Fine then
         return;
      elsif Work = Parsing then
         null;
      elsif Header.SP then
         Rebuild_SP;
      else
         Add_Luma;
         Add_Chroma;
      end if;
   end Read_Inter_Macroblock;

   procedure Read_Macroblock is
      Kind        : Natural;
      First_Intra : constant Natural :=
        (case Header.Kind is when I_Slice => 0, when P_Slice => 5, when B_Slice => 23);
   begin
      if Upper then
         Begin_Layer_Macroblock;
         Inherits := Header.Layer.Skipped
           or else Layer_Flag
                     (Header.Layer.Base_Mode,
                      Base_Mode_Context + Boolean'Pos (not (Has_A and then MBs (Left_MB (0)).Inherits))
                      + Boolean'Pos (not (Has_B and then MBs (Index_B).Inherits)));
         if Inherits then
            if not In_Window then
               Bad ("macroblock taken from the layer below where that has none");
               return;
            end if;
            --  Mb_Inferred: neither an intra nor a direct macroblock for the syntax. Its motion is there already.
            MBs (Address).Inherits := True;
            Motions (Address) := Below;
            Motions (Address).Field := MB_Field;
            if not Motions (Address).Intra then
               Identify_References;
            end if;
            if Result.Kind = Fine then
               Read_Pattern_And_Residual (PPS.Transform_8x8);
            end if;
            return;
         end if;
      end if;
      if Header.SI then
         Kind := Read_UE (Source, 26);
         MBs (Address).SI := Kind = 0;
         Read_Intra_Macroblock (Integer'Max (0, Kind - 1));
         return;
      end if;
      Kind := (if Arithmetic then Macroblock_Type_CABAC else Read_UE (Source, First_Intra + 25));
      if Kind >= First_Intra then
         Read_Intra_Macroblock (Kind - First_Intra);
      else
         Read_Inter_Macroblock (Kind);
      end if;
   end Read_Macroblock;

   procedure Skip_Macroblock is
      Here : Macroblock renames MBs (Address);
   begin
      Here.Skipped := True;
      Changed_QP := False;
      if Upper then
         Begin_Layer_Macroblock;
         Keeps_Residual := In_Window and then Header.Layer.Residual_Prediction = On;
      end if;
      if Header.Kind = P_Slice then
         Predict_Skipped;
         if Header.SP and then Result.Kind = Fine then
            Rebuild_SP;
         end if;
      else
         Here.Direct := True;
         Predict_Direct_Macroblock;
      end if;
   end Skip_Macroblock;

   ---------------------------------------------------------------------------------------------------------------
   --  Pairs of macroblocks in an adaptive frame (7.3.4 and 7.4.4).

   --  mb_field_decoding_flag where it is not sent: that of the pair to the left or above in the same slice.
   procedure Infer_Field is
      Pair : constant Integer := 2 * ((Serial / 2) / Width) * Width + (Serial / 2) mod Width;
   begin
      MB_Field :=
        (if (Serial / 2) mod Width > 0 and then In_Slice (Pair - 1) then MBs (Pair - 1).Field
         elsif In_Slice (Pair - 2 * Width) then MBs (Pair - 2 * Width).Field
         else False);
   end Infer_Field;

   procedure Read_Field_Flag is
      Pair : constant Integer := 2 * ((Serial / 2) / Width) * Width + (Serial / 2) mod Width;
   begin
      if Arithmetic then
         MB_Field :=
           Next (70 + Boolean'Pos ((Serial / 2) mod Width > 0 and then In_Slice (Pair - 1)
                                   and then MBs (Pair - 1).Field)
                 + Boolean'Pos (In_Slice (Pair - 2 * Width) and then MBs (Pair - 2 * Width).Field)) = 1;
      else
         MB_Field := Read_Flag (Source);
      end if;
   end Read_Field_Flag;

   --  Whether the macroblock at Serial, and with it the slice, lies inside the picture and is not decoded yet.
   function Inside return Boolean is
      Row : constant Natural := Serial / Width;
   begin
      if Serial >= Total then
         Bad ("slice runs past the picture");
         return False;
      end if;
      Address :=
        (if Adaptive then 2 * ((Serial / 2) / Width) * Width + (Serial / 2) mod Width + (Serial mod 2) * Width
         elsif Header.Field then (2 * Row + Own_Parity) * Width + Serial mod Width
         else Serial);
      if (if Work = Parsing then Codec.Layer.Macroblocks (Address).Slice > Codec.Layer.First
          else MBs (Address).Slice /= 0)
      then
         Bad ("slices overlap");
         return False;
      end if;
      return True;
   end Inside;

   --  Go on to the next macroblock of the slice group: NextMbAddress (8.2.2); a pair stays together.
   procedure Advance is
      Last : constant Natural := Serial;
   begin
      Decoded := Decoded + 1;
      Serial := Serial + 1;
      if Grouped and then not (Adaptive and then Serial mod 2 = 1) then
         while Serial < Total and then Codec.Groups (Serial) /= Codec.Groups (Last) loop
            Serial := Serial + 1;
         end loop;
      end if;
   end Advance;

   ---------------------------------------------------------------------------------------------------------------
   --  Keeping a macroblock of a layer (F.8.1.5.1 to F.8.1.5.3), and rebuilding it.

   --  Set the residual kept of the macroblock to zero.
   procedure Drop_Residual is
      Stride : Positive;
   begin
      for P in Plane_Index loop
         Stride := (if P = 0 then Luma_Stride else Chroma_Stride);
         for Y in 0 .. (if P = 0 then 15 else 7) loop
            for X in 0 .. (if P = 0 then 15 else 7) loop
               Codec.Layer.Residuals (P) (Place_Of (P) + Y * Stride + X) := 0;
            end loop;
         end loop;
      end loop;
   end Drop_Residual;

   --  The 4x4 luma block, in raster order, that values 16 * B .. 16 * B + 15 belong to.
   function Block_Of (B : Block_Index; Transform : AVC_Layers.Transform_Kind) return Block_Index is
     (if Transform = AVC_Layers.Of_8x8 then Raster (B) else B);

   procedure Keep_Layer is
      Own     : Layer_Macroblock renames Codec.Layer.Macroblocks (Address);
      Here    : Macroblock renames MBs (Address);
      Same    : constant Boolean := not Codec.Layer.Resized;
      Adds    : constant Boolean := Header.Layer.Level_Prediction;
      Pattern : constant Natural := Here.Coded_Pattern;
      Before  : constant Layer_Mode := Own.Kind;
      Old_QP  : constant AVC_Layers.QP_Set := Own.QP;
      Turned  : constant AVC_Layers.Transform_Kind := Own.Transform;
      --  resPredFlag where the layer below has the same size.
      Joins   : constant Boolean := Same and then Keeps_Residual and then Before = Inter;
      Refines : Boolean;
      Sent    : AVC_Layers.Value_Set;
   begin
      Own.Kind :=
        (if not Inherits then
           (case Here.Kind is
               when Intra_NxN   => (if Here.Transform_8x8 then Intra_8x8 else Intra_4x4),
               when Intra_16x16 => Intra_16x16,
               when Intra_PCM   => Intra_PCM,
               when Inter       => Inter)
         elsif not Below.Intra then Inter
         elsif Same and then Before = Intra_PCM and then Pattern = 0 then Intra_PCM
         elsif Same and then Adds then Before
         else Intra_Base);
      Own.Slice := Slice;
      Own.Field := MB_Field;
      Own.Base_Mode := Inherits;
      Own.Skipped := Here.Skipped;
      if not (Same and then Pattern = 0 and then Here.Kind /= Intra_16x16 and then Here.Kind /= Intra_PCM
              and then (if Own.Kind = Inter then Keeps_Residual else Inherits))
      then
         Own.QP (0) := Here.QP;
      end if;
      for P in 1 .. 2 loop
         Own.QP (P) := Chroma_QP (Own.QP (0), (if P = 1 then PPS.Cb_Offset else PPS.Cr_Offset), 8);
      end loop;
      Own.Transform :=
        (if Own.Kind = Intra_PCM then AVC_Layers.Of_PCM
         elsif Own.Kind = Intra_16x16 then AVC_Layers.Of_16x16
         elsif Own.Kind = Intra_8x8 or else Here.Transform_8x8 then AVC_Layers.Of_8x8
         elsif Same and then Pattern mod 16 = 0 and then Turned = AVC_Layers.Of_8x8
           and then (Joins or else (Inherits and then Own.Kind = Intra_Base))
         then AVC_Layers.Of_8x8
         else AVC_Layers.Of_4x4);
      if not Inherits then
         Own.Modes := Here.Intra_Modes;
         Own.Mode_16x16 := Mode_16x16;
         Own.Chroma_Mode := Here.Chroma_Mode;
      end if;

      Refines :=
        (case Own.Kind is
            when Coded_Intra => Inherits,
            when Intra_Base  => Same and then Before = Intra_Base,
            when Inter       => Joins);
      if Refines and then Adds then
         AVC_Layers.Rescale (Own.Levels, Old_QP, Own.QP);
      end if;
      if Own.Kind /= Inter or else not Keeps_Residual or else (Same and then not Joins) then
         Drop_Residual;
      elsif not Same then
         Resampling.Take_Residual (Codec, Address, MB_Field);
      end if;
      if not Same and then (Own.Kind = Intra_Base or else (Inherits and then Codec.Layer.Map.Mixes)) then
         Resampling.Take_Intra (Codec, Address, MB_Field, Header.Layer.Constrained);
      end if;
      for K in 0 .. 255 loop
         Sent (K) := Integer_32 (Coefficients (K));
      end loop;
      for K in 0 .. 127 loop
         Sent (256 + K) := Integer_32 (Chroma_Coefficients ((K / 64) * 128 + K mod 64));
      end loop;
      Own.Sent := 0;
      for B in Block_Index loop
         declare
            Size : constant Positive := (if Own.Transform = AVC_Layers.Of_8x8 then 64 else 16);
            K    : constant Natural := (B * 16 / Size) * Size;
         begin
            if (for some Value of Sent (K .. K + Size - 1) => Value /= 0) then
               Own.Sent := Own.Sent or Shift_Left (Unsigned_16 (1), Block_Of (B, Own.Transform));
            end if;
         end;
      end loop;
      AVC_Layers.Refine
        (Own.Levels, Own.Values, Sent, Own.Transform, Own.Kind /= Inter, Own.QP, Scales, Refines, Adds, Inherits);
      Coefficients := [others => 0];
      Chroma_Coefficients := [others => 0];
      Luma_Filled := [others => False];
      Chroma_Filled := [others => False];
   end Keep_Layer;

   --  Samples predicted from intra macroblocks of the layer below, in a macroblock that has others as well.
   type Kept_Samples is array (Plane_Index, Natural range 0 .. 15, Natural range 0 .. 15) of Sample;
   Mixed : Boolean := False;
   Kept  : Kept_Samples;
   Mask  : Resampling.Sample_Mask;

   procedure Keep_Samples is
      Stride : Positive;
   begin
      Mask := Resampling.Intra_Below (Codec, Address, MB_Field);
      for P in Plane_Index loop
         Stride := (if P = 0 then Luma_Stride else Chroma_Stride);
         for Y in 0 .. (if P = 0 then 15 else 7) loop
            for X in 0 .. (if P = 0 then 15 else 7) loop
               Kept (P, Y, X) := Data_Of (Pic.Planes (P)) (Place_Of (P) + Y * Stride + X);
            end loop;
         end loop;
      end loop;
   end Keep_Samples;

   --  Sum up the residual of the macroblock and of the layers below in what is kept for the next one (F.8.5.3).
   procedure Gather_Residual is
      Own    : Layer_Macroblock renames Codec.Layer.Macroblocks (Address);
      Change : AVC_Layers.Residual_Set;
      Stride : Positive;
      Side   : Positive;
      First  : Natural;
      Place  : Natural;
   begin
      AVC_Layers.Transform (Own.Values, Own.Transform, Change);
      for P in Plane_Index loop
         Stride := (if P = 0 then Luma_Stride else Chroma_Stride);
         Side := (if P = 0 then 16 else 8);
         First := (if P = 0 then 0 else 192 + 64 * P);
         for Y in 0 .. Side - 1 loop
            for X in 0 .. Side - 1 loop
               Place := Place_Of (P) + Y * Stride + X;
               Codec.Layer.Residuals (P) (Place) :=
                 Integer_16 (Integer_32'Max
                               (-255, Integer_32'Min (255, Change (First + Y * Side + X)
                                                           + Integer_32 (Codec.Layer.Residuals (P) (Place)))));
            end loop;
         end loop;
      end loop;
   end Gather_Residual;

   --  Add the residual of the macroblock, with what the layers below left of it when With_Below, to its samples.
   --  Where Mixed, the samples of Kept that Mask shows are put back instead.
   procedure Add_Layer_Residual (With_Below : Boolean) is
      Own    : Layer_Macroblock renames Codec.Layer.Macroblocks (Address);
      Here   : Macroblock renames MBs (Address);
      Change : AVC_Layers.Residual_Set;
      Stride : Positive;
      Side   : Positive;
      First  : Natural;
      Value  : Integer_32;
   begin
      AVC_Layers.Transform (Own.Values, Own.Transform, Change);
      for P in Plane_Index loop
         Stride := (if P = 0 then Luma_Stride else Chroma_Stride);
         Side := (if P = 0 then 16 else 8);
         First := (if P = 0 then 0 else 192 + 64 * P);
         declare
            Target : Sample_Array renames Data_Of (Pic.Planes (P)).all;
            Start  : constant Natural := Place_Of (P);
         begin
            for Y in 0 .. Side - 1 loop
               for X in 0 .. Side - 1 loop
                  Value := Change (First + Y * Side + X);
                  if With_Below then
                     if Mixed and then Mask (Y * (16 / Side), X * (16 / Side)) then
                        --  F.8.4.2.2: intra samples of the layer below stay, and its residual does not count there.
                        Target (Start + Y * Stride + X) := Kept (P, Y, X);
                     else
                        Value := Value + Integer_32 (Codec.Layer.Residuals (P) (Start + Y * Stride + X));
                     end if;
                     Value := Integer_32'Max (-255, Integer_32'Min (255, Value));
                     if P = 0 and then Value /= 0 then
                        Here.Nonzero := Here.Nonzero or Shift_Left (Unsigned_16 (1), Y / 4 * 4 + X / 4);
                     end if;
                  end if;
                  Target (Start + Y * Stride + X) :=
                    Sample (Integer_32'Max
                              (0, Integer_32'Min (255, Value + Integer_32 (Target (Start + Y * Stride + X)))));
               end loop;
            end loop;
         end;
      end loop;
   end Add_Layer_Residual;

   procedure Rebuild_Macroblock is
      --  The first 4x4 blocks of the 8x8 blocks.
      Corners : constant array (Quarter_Index) of Block_Index := [0, 2, 8, 10];

      --  With 8x8 transform blocks, what one 4x4 block has holds for all four.
      procedure Spread (Flags : in out Unsigned_16) is
      begin
         for Corner of Corners loop
            if (Flags and Shift_Left (Unsigned_16 (16#33#), Corner)) /= 0 then
               Flags := Flags or Shift_Left (Unsigned_16 (16#33#), Corner);
            end if;
         end loop;
      end Spread;

      Own  : Layer_Macroblock renames Codec.Layer.Macroblocks (Address);
      Here : Macroblock renames MBs (Address);

      procedure Load_Values is
         DC : array (Natural range 0 .. 3) of Integer_32;
         First : Natural;
      begin
         for K in 0 .. 255 loop
            Coefficients (K) := Coefficient (Own.Values (K));
         end loop;
         for B in Block_Index loop
            Luma_Filled (B) :=
              (if Here.Transform_8x8 then B mod 4 = 0
               else (for some K in 16 * B .. 16 * B + 15 => Own.Values (K) /= 0));
         end loop;
         for P in 0 .. 1 loop
            First := 256 + 64 * P;
            for B in DC'Range loop
               DC (B) := Own.Values (First + 16 * B);
            end loop;
            DC := [DC (0) + DC (1) + DC (2) + DC (3), DC (0) - DC (1) + DC (2) - DC (3),
                   DC (0) + DC (1) - DC (2) - DC (3), DC (0) - DC (1) - DC (2) + DC (3)];
            for K in 0 .. 63 loop
               Chroma_Coefficients (128 * P + K) :=
                 Coefficient (if K mod 16 = 0 then (DC (K / 16) - DC (K / 16) mod 32) / 32 else Own.Values (First + K));
            end loop;
            Chroma_Filled (8 * P .. 8 * P + 3) := [others => True];
         end loop;
      end Load_Values;

      Step    : constant Positive := (if Own.Kind = Intra_8x8 then 4 else 1);
   begin
      Here.Kind :=
        (case Own.Kind is
            when Intra_4x4 | Intra_8x8 => Intra_NxN,
            when Intra_16x16           => Intra_16x16,
            when Intra_PCM             => Intra_PCM,
            when Intra_Base | Inter    => Inter);
      Here.Based := Own.Kind = Intra_Base;
      Here.Inherits := Own.Base_Mode;
      Here.Skipped := Own.Skipped;
      Here.QP := (if Own.Kind = Intra_PCM then 0 else Own.QP (0));
      Here.Transform_8x8 := Own.Transform = AVC_Layers.Of_8x8;
      Here.Intra_Modes := Own.Modes;
      Here.Chroma_Mode := Own.Chroma_Mode;
      if (if Own.Kind in Coded_Intra then not Codec.Layer.Any_Intra else Codec.Layer.Only_Intra) then
         return;
      end if;
      case Own.Kind is
         when Intra_4x4 | Intra_8x8 | Intra_16x16 =>
            for I in 0 .. 16 / Step - 1 loop
               Modes (I) := Natural (Own.Modes (Raster (I * Step)));
            end loop;
            Load_Values;
            Reconstruct_Intra_Blocks (Own.Mode_16x16);
         when Intra_PCM =>
            for P in Plane_Index loop
               declare
                  Side   : constant Positive := (if P = 0 then 16 else 8);
                  Stride : constant Positive := (if P = 0 then Luma_Stride else Chroma_Stride);
                  First  : constant Natural := (if P = 0 then 0 else 192 + 64 * P);
               begin
                  for Y in 0 .. Side - 1 loop
                     for X in 0 .. Side - 1 loop
                        Data_Of (Pic.Planes (P)) (Place_Of (P) + Y * Stride + X) :=
                          Sample (Own.Values (First + Y * Side + X));
                     end loop;
                  end loop;
               end;
            end loop;
         when Intra_Base =>
            Add_Layer_Residual (With_Below => False);
            Here.Nonzero := Own.Sent;
         when Inter =>
            if Codec.Layer.Settling then
               Gather_Residual;
               return;
            end if;
            Mixed := Codec.Layer.Resized and then Codec.Layer.Map.Mixes and then Own.Base_Mode;
            if Mixed then
               Keep_Samples;
            end if;
            if Uniform (0, 0, 4)
              and then (for all List in List_Id =>
                          (for all Q in Quarter_Index =>
                             Motions (Address).References (List, Q) = Motions (Address).References (List, 0)))
            then
               Predict_Inter (Whole, [others => Whole]);
            else
               Predict_Inter (Quarters, [others => Direct]);
            end if;
            if Result.Kind = Fine then
               Add_Layer_Residual (With_Below => True);
               Here.Residual := Here.Nonzero;
               if Codec.Layer.Baseline and then not Codec.Layer.Resized then
                  for B in Block_Index loop
                     if (for some Value of Own.Values (16 * B .. 16 * B + 15) => Value /= 0) then
                        Here.Nonzero := Here.Nonzero or Shift_Left (Unsigned_16 (1), Block_Of (B, Own.Transform));
                     end if;
                  end loop;
               end if;
               if Codec.Layer.Slices (Slice).Header.Layer.Head.Dependency = 0
                 and then Codec.Layer.Slices (Slice).Header.Layer.Head.Quality = 0
               then
                  Here.Nonzero := Here.Nonzero or Own.Sent;
               end if;
               if Here.Transform_8x8 then
                  Spread (Here.Nonzero);
                  Spread (Here.Residual);
               end if;
            end if;
      end case;
   end Rebuild_Macroblock;

   procedure Rebuild_Run is
   begin
      while Serial <= Codec.Layer.Last loop
         Address :=
           (if Adaptive then 2 * ((Serial / 2) / Width) * Width + (Serial / 2) mod Width + (Serial mod 2) * Width
            elsif Header.Field then (2 * (Serial / Width) + Own_Parity) * Width + Serial mod Width
            else Serial);
         MB_Field := Codec.Layer.Macroblocks (Address).Field;
         Begin_Macroblock;
         Rebuild_Macroblock;
         exit when Result.Kind /= Fine;
         Serial := Serial + 1;
      end loop;
   end Rebuild_Run;

   --  The macroblocks of a slice that skips them all (slice_skip_flag).
   procedure Skip_Slice is
   begin
      for I in 1 .. Header.Layer.Skipped_MBs loop
         exit when not Inside;
         if Adaptive and then Serial mod 2 = 0 then
            Infer_Field;
         end if;
         Begin_Macroblock;
         Read_Macroblock;
         exit when Result.Kind /= Fine;
         Keep_Layer;
         Advance;
      end loop;
   end Skip_Slice;

   procedure Decode_Arithmetic is
      Skipped     : Boolean := False;
      --  The bottom macroblock of the pair is skipped, as was read ahead.
      Next_Known  : Boolean := False;
      Next_Skipped : Boolean := False;
      Flag_Known  : Boolean := False;
   begin
      loop
         exit when not Inside;
         if Adaptive and then Serial mod 2 = 0 then
            Infer_Field;
            Flag_Known := False;
            Next_Known := False;
            if Header.Kind = I_Slice then
               Read_Field_Flag;
               Flag_Known := True;
            end if;
         end if;
         Begin_Macroblock;
         if Header.Kind = I_Slice then
            Skipped := False;
         elsif Next_Known then
            Skipped := Next_Skipped;
         else
            Skipped := Skip_Flag;
         end if;
         if Adaptive and then Header.Kind /= I_Slice and then Serial mod 2 = 0 then
            if Skipped then
               --  The motion of this macroblock depends on the flag of the pair, which follows the skip flag of
               --  the bottom macroblock unless that is skipped, too.
               MBs (Address).Skipped := True;
               Serial := Serial + 1;
               Begin_Macroblock;
               Next_Skipped := Skip_Flag;
               Next_Known := True;
               MBs (Address).Slice := 0;
               if not Next_Skipped then
                  Read_Field_Flag;
                  Flag_Known := True;
               end if;
               Serial := Serial - 1;
            else
               Read_Field_Flag;
               Flag_Known := True;
            end if;
            Begin_Macroblock;
         elsif Adaptive and then not Skipped and then not Flag_Known then
            Bad ("macroblock pair without its field flag");
         end if;
         if Skipped then
            Skip_Macroblock;
         else
            Read_Macroblock;
         end if;
         if Work = Parsing and then Result.Kind = Fine then
            Keep_Layer;
         end if;
         if Exhausted (Engine) or else Source.Failed then
            Bad ("slice data ends early");
         end if;
         exit when Result.Kind /= Fine;
         Advance;
         if not Adaptive or else Serial mod 2 = 0 then
            exit when Terminate_Bin (Engine);
         end if;
      end loop;
   end Decode_Arithmetic;

   procedure Decode_Variable_Length is
      Run        : Natural;
      Flag_Known : Boolean := False;
   begin
      Macroblocks : loop
         if Header.Kind /= I_Slice then
            Run := Read_UE (Source, Integer'Max (0, Total - Serial));
            for I in 1 .. Run loop
               exit Macroblocks when not Inside;
               if Adaptive and then Serial mod 2 = 0 then
                  Infer_Field;
                  Flag_Known := False;
                  if I = Run and then More_Data (Source) then
                     --  The bottom macroblock is not skipped: its flag, which comes next, holds for both.
                     MB_Field := Natural (Shift_Right (Peek (Source), 31)) = 1;
                  end if;
               end if;
               Begin_Macroblock;
               Skip_Macroblock;
               exit Macroblocks when Result.Kind /= Fine;
               if Work = Parsing then
                  Keep_Layer;
               end if;
               Advance;
            end loop;
            exit Macroblocks when Run > 0 and then not More_Data (Source);
         end if;
         exit Macroblocks when not Inside;
         if Adaptive and then (Serial mod 2 = 0 or else not Flag_Known) then
            Read_Field_Flag;
            Flag_Known := Serial mod 2 = 0;
         end if;
         Begin_Macroblock;
         Read_Macroblock;
         if Source.Failed then
            Bad ("invalid or truncated slice data");
         end if;
         exit Macroblocks when Result.Kind /= Fine;
         if Work = Parsing then
            Keep_Layer;
         end if;
         Advance;
         exit Macroblocks when not More_Data (Source);
      end loop Macroblocks;
      if Source.Failed then
         Bad ("invalid or truncated slice data");
      end if;
   end Decode_Variable_Length;
begin
   Result := (others => <>);
   if Header.Field then
      Luma_Stride := 2 * Luma_Stride;
      Chroma_Stride := 2 * Chroma_Stride;
   end if;
   if Work = Parsing then
      Scales := AVC_Layers.Scales_Of (Codec.Active, PPS);
   elsif Work = Decoding then
      Prepare_Scales;
   end if;
   Prepare_References;
   if Work = Rebuilding then
      Rebuild_Run;
      return;
   elsif Upper and then Header.Layer.Skipped then
      Skip_Slice;
   elsif Arithmetic then
      if Source.Position mod 8 /= 0 then
         Skip (Source, Natural (8 - Source.Position mod 8));
      end if;
      AVC_Entropy.Set_Contexts (Engine, Header.Init_Column, Natural'Max (0, Header.QP), Full);
      if Upper then
         Set_Layer_Contexts (Engine, Header.Kind = I_Slice, Natural'Max (0, Header.QP));
      end if;
      AVC_Entropy.Start (Engine, Source);
      Decode_Arithmetic;
   else
      Decode_Variable_Length;
   end if;
   if Adaptive and then Serial mod 2 = 1 then
      Bad ("slice ends inside a pair of macroblocks");
   end if;
   Codec.Grids (Colour).Next_MB := Serial;
   Codec.Decoded_MBs := Codec.Decoded_MBs + Decoded;
end Decode_Slice;

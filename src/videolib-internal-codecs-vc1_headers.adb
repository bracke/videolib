with Ada.Streams;
with Interfaces;

package body Videolib.Internal.Codecs.VC1_Headers is

   use Interfaces;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use MPEG4_Bits;
   use MPEG4_Headers;

   --  A report of what is wrong, with its reason.
   function Problem (Fault : Header_Fault; Reason : String) return Fault_Report is
     (Fault => Fault, Reason => Reason & [1 .. 40 - Reason'Length => ' ']);

   --  The number of 1 bits before a 0 bit, at most Limit.
   function Read_Unary (S : in out Bit_Source; Limit : Positive) return Natural is
      Count : Natural := 0;
   begin
      while Count < Limit and then Flag (S) loop
         Count := Count + 1;
      end loop;
      return Count;
   end Read_Unary;

   --  The number of 0 bits before a 1 bit, at most Limit.
   function Read_Zeros (S : in out Bit_Source; Limit : Positive) return Natural is
      Count : Natural := 0;
   begin
      while Count < Limit and then not Flag (S) loop
         Count := Count + 1;
      end loop;
      return Count;
   end Read_Zeros;

   ---------------------------------------------------------------------------------------------------------------
   --  Sequences.

   procedure Read_Structure (S : in out Bit_Source; Item : out Sequence; Report : out Fault_Report) is
      Profile     : Natural;
      Other_Table : Boolean;
   begin
      Report := (others => <>);
      Item := (others => <>);
      Profile := Read (S, 4);
      if Profile = 12 then
         Item.Profile := Advanced;
         Report := Problem (Damaged, "missing sequence header");
         return;
      elsif Profile not in 0 | 4 | 8 then
         --  The low bits mark the old interlaced mode and still images with effects. 8 is the complex profile, which
         --  the standard left out: the main profile with the flags of older files.
         Report := Problem (Not_Supported, "WMV 9 interlaced or image variant");
         return;
      end if;
      Item.Profile := (if Profile = 0 then Simple else Main);
      --  FRMRTQ_POSTPROC and BITRTQ_POSTPROC only advise on post-processing.
      Skip (S, 8);
      Item.Loop_Filter := Flag (S);
      Item.Old_Intra := Flag (S);
      Item.Multiple_Sizes := Flag (S);
      Item.Old_Transform := not Flag (S);
      Item.Fast_Chroma := Flag (S);
      Item.Extended_Vectors := Flag (S);
      Item.Quantizer_Changes := Read (S, 2);
      Item.Variable_Transform := Flag (S);
      Other_Table := Flag (S);
      Item.Overlap := Flag (S);
      Item.Sync_Markers := Flag (S);
      Item.Range_Reduction := Flag (S);
      Item.Bidirectional := Read (S, 3);
      Item.Quantizer := Quantizer_Choice'Val (Natural'(Read (S, 2)));
      Item.Interpolation := Flag (S);
      Item.First_Version := not Flag (S);
      Item.Known := True;
      Item.Entry_Known := True;
      if S.Overrun or else Item.Quantizer_Changes = 3 then
         Item.Known := False;
         Report := Problem (Damaged, "damaged sequence header");
      elsif Other_Table then
         Item.Known := False;
         Report := Problem (Not_Supported, "reserved WMV 9 transform table");
      end if;
   end Read_Structure;

   --  The parameters of the reference decoder's buffer, which decoding does not need.
   procedure Skip_Buckets (S : in out Bit_Source; Item : in out Sequence) is
   begin
      Item.Buckets := Read (S, 5);
      Skip (S, 8);
      for K in 1 .. Item.Buckets loop
         Skip (S, 32);
      end loop;
   end Skip_Buckets;

   procedure Read_Sequence (S : in out Bit_Source; Item : out Sequence; Report : out Fault_Report) is

      --  ASPECT_RATIO (Table 7).
      type Ratio is record
         Width, Height : Natural;
      end record;
      Ratios : constant array (Natural range 0 .. 13) of Ratio :=
        [(0, 0), (1, 1), (12, 11), (10, 11), (16, 11), (40, 33), (24, 11), (20, 11), (32, 11), (80, 33), (18, 11),
         (15, 11), (64, 33), (160, 99)];

      --  FRAMERATENR (Table 8), in frames in a second.
      Rates : constant array (Positive range 1 .. 7) of Positive := [24, 25, 30, 50, 60, 48, 72];

      Chroma, Code, Divisor : Natural;
   begin
      Report := (others => <>);
      Item := (others => <>);
      Item.Profile := Advanced;
      Code := Read (S, 2);
      if Code /= 3 then
         --  A width that large does not occur.
         Code := Code * 2 ** 14 + Read (S, 14);
         Divisor := Read (S, 16);
         Read_Structure (S, Item, Report);
         Item.Width := Code;
         Item.Height := Divisor;
         Item.Max_Width := Code;
         Item.Max_Height := Divisor;
         if Report.Fault = MPEG4_Headers.None and then (Code = 0 or else Divisor = 0) then
            Item.Known := False;
            Report := Problem (Damaged, "damaged sequence header");
         end if;
         return;
      end if;
      Skip (S, 3);
      Chroma := Read (S, 2);
      Skip (S, 8);
      Item.Post_Processing := Flag (S);
      Item.Max_Width := 2 * Read (S, 12) + 2;
      Item.Max_Height := 2 * Read (S, 12) + 2;
      Item.Pulldown := Flag (S);
      Item.Interlaced := Flag (S);
      Item.Counter := Flag (S);
      Item.Interpolation := Flag (S);
      Skip (S, 1);
      Item.Segmented := Flag (S);
      if Flag (S) then
         Item.Display_Width := Read (S, 14) + 1;
         Item.Display_Height := Read (S, 14) + 1;
         if Flag (S) then
            Code := Read (S, 4);
            if Code = 15 then
               Item.Aspect_Width := Read (S, 8) + 1;
               Item.Aspect_Height := Read (S, 8) + 1;
            elsif Code in Ratios'Range then
               Item.Aspect_Width := Ratios (Code).Width;
               Item.Aspect_Height := Ratios (Code).Height;
            end if;
         end if;
         if Flag (S) then
            if Flag (S) then
               Item.Rate_Numerator := Read (S, 16) + 1;
               Item.Rate_Denominator := 32;
            else
               Code := Read (S, 8);
               Divisor := Read (S, 4);
               if Code in Rates'Range and then Divisor in 1 .. 2 then
                  Item.Rate_Numerator := 1_000 * Rates (Code);
                  Item.Rate_Denominator := 999 + Divisor;
               end if;
            end if;
         end if;
         if Flag (S) then
            Item.Has_Colour := True;
            Item.Primaries := Read (S, 8);
            Item.Transfer := Read (S, 8);
            Item.Matrix := Read (S, 8);
         end if;
      end if;
      Item.Has_Buckets := Flag (S);
      if Item.Has_Buckets then
         Skip_Buckets (S, Item);
      end if;
      Item.Width := Item.Max_Width;
      Item.Height := Item.Max_Height;
      if S.Overrun then
         Report := Problem (Damaged, "damaged sequence header");
      elsif Chroma /= 1 then
         Report := Problem (Not_Supported, "VC-1 chroma format");
      else
         Item.Known := True;
      end if;
   end Read_Sequence;

   procedure Read_Entry (S : in out Bit_Source; Item : in out Sequence; Report : out Fault_Report) is
      Next : Sequence := Item;
   begin
      Report := (others => <>);
      Next.Broken_Link := Flag (S);
      Next.Closed_Entry := Flag (S);
      Next.Pan_Scan := Flag (S);
      Next.Reference_Distance := Flag (S);
      Next.Loop_Filter := Flag (S);
      Next.Fast_Chroma := Flag (S);
      Next.Extended_Vectors := Flag (S);
      Next.Quantizer_Changes := Read (S, 2);
      Next.Variable_Transform := Flag (S);
      Next.Overlap := Flag (S);
      Next.Quantizer := Quantizer_Choice'Val (Natural'(Read (S, 2)));
      if Next.Has_Buckets then
         Skip (S, 8 * Next.Buckets);
      end if;
      Next.Width := Next.Max_Width;
      Next.Height := Next.Max_Height;
      if Flag (S) then
         Next.Width := 2 * Read (S, 12) + 2;
         Next.Height := 2 * Read (S, 12) + 2;
      end if;
      Next.Extended_Changes := Next.Extended_Vectors and then Flag (S);
      Next.Luma_Range := (if Flag (S) then Read (S, 3) else -1);
      Next.Chroma_Range := (if Flag (S) then Read (S, 3) else -1);
      Next.Entry_Known := True;
      if S.Overrun or else Next.Quantizer_Changes = 3 or else Next.Width > Next.Max_Width
        or else Next.Height > Next.Max_Height
      then
         Report := Problem (Damaged, "damaged entry point header");
      else
         Item := Next;
      end if;
   end Read_Entry;

   ---------------------------------------------------------------------------------------------------------------
   --  Bitplanes.

   --  The tiles of six flags with at most two set (Table 81): first the codes of four bits from 2 on, then those of
   --  eight bits from 0 on.
   Single_Tiles : constant array (Natural range 2 .. 7) of Unsigned_32 := [1, 2, 4, 8, 16, 32];
   Double_Tiles : constant array (Natural range 0 .. 14) of Unsigned_32 :=
     [3, 5, 6, 9, 10, 12, 17, 18, 20, 24, 33, 34, 36, 40, 48];

   procedure Read_Bitplane
     (S : in out Bit_Source; Columns, Rows : Positive; Item : in out Bitplane; Valid : out Boolean)
   is
      Base   : constant Byte_Offset := Item.Bits'First;
      Invert : Boolean;

      function Place (Column, Row : Natural) return Byte_Offset is (Base + Byte_Offset (Row * Columns + Column));

      procedure Put (Column, Row : Natural; Value : Boolean) is
      begin
         Item.Bits (Place (Column, Row)) := Boolean'Pos (Value);
      end Put;

      function Get (Column, Row : Natural) return Boolean is (Item.Bits (Place (Column, Row)) = 1);

      procedure Read_Pairs is
         Total : constant Positive := Columns * Rows;
         Index : Natural := 0;

         procedure Add (Value : Boolean) is
         begin
            Put (Index mod Columns, Index / Columns, Value);
            Index := Index + 1;
         end Add;

         Second : Boolean;
      begin
         if Total mod 2 = 1 then
            Add (Flag (S));
         end if;
         while Index < Total and then not S.Overrun loop
            if not Flag (S) then
               Add (False);
               Add (False);
            elsif Flag (S) then
               Add (True);
               Add (True);
            else
               Second := Flag (S);
               Add (not Second);
               Add (Second);
            end if;
         end loop;
      end Read_Pairs;

      --  A tile with at most two flags set, or Valid becomes False.
      function Read_Sparse_Tile return Unsigned_32 is
         Code : Natural;
      begin
         if Flag (S) then
            return 0;
         end if;
         Code := Read (S, 3);
         if Code in Single_Tiles'Range then
            return Single_Tiles (Code);
         elsif Code = 0 then
            Code := Read (S, 4);
            if Code in Double_Tiles'Range then
               return Double_Tiles (Code);
            end if;
         end if;
         Valid := False;
         return 0;
      end Read_Sparse_Tile;

      function Read_Tile return Unsigned_32 is
         Value : Unsigned_32;
         Set   : Natural := 0;
      begin
         if Peek (S, 5) = 3 then
            Skip (S, 5);
            return 63 - Read_Sparse_Tile;
         elsif Peek (S, 5) /= 2 then
            return Read_Sparse_Tile;
         end if;
         --  Three flags are set; the sixth is not stated.
         Skip (S, 5);
         Value := Read (S, 5);
         for K in 0 .. 4 loop
            Set := Set + Natural (Shift_Right (Value, K) and 1);
         end loop;
         if Set not in 2 .. 3 then
            Valid := False;
         end if;
         return (if Set = 2 then Value + 32 else Value);
      end Read_Tile;

      procedure Read_Column (Column : Natural) is
         Present : constant Boolean := Flag (S);
      begin
         for Row in 0 .. Rows - 1 loop
            Put (Column, Row, Present and then Flag (S));
         end loop;
      end Read_Column;

      procedure Read_Row (Row, First : Natural) is
         Present : constant Boolean := Flag (S);
      begin
         for Column in First .. Columns - 1 loop
            Put (Column, Row, Present and then Flag (S));
         end loop;
      end Read_Row;

      procedure Read_Tiles is
         Upright      : constant Boolean := Rows mod 3 = 0 and then Columns mod 3 /= 0;
         Wide         : constant Positive := (if Upright then 2 else 3);
         High         : constant Positive := (if Upright then 3 else 2);
         First_Column : constant Natural := Columns mod Wide;
         First_Row    : constant Natural := Rows mod High;
         Tile         : Unsigned_32;
      begin
         for Down in 0 .. Rows / High - 1 loop
            for Across in 0 .. Columns / Wide - 1 loop
               exit when S.Overrun or else not Valid;
               Tile := Read_Tile;
               for K in 0 .. 5 loop
                  Put (First_Column + Across * Wide + K mod Wide, First_Row + Down * High + K / Wide,
                       (Shift_Right (Tile, K) and 1) = 1);
               end loop;
            end loop;
         end loop;
         for Column in 0 .. First_Column - 1 loop
            Read_Column (Column);
         end loop;
         if First_Row > 0 then
            Read_Row (0, First_Column);
         end if;
      end Read_Tiles;

      --  Undo the prediction of each flag from its neighbours (8.7.3.8).
      procedure Undo_Differences is
         Left, Above, Expected : Boolean;
      begin
         for Row in 0 .. Rows - 1 loop
            for Column in 0 .. Columns - 1 loop
               if Row = 0 then
                  Expected := (if Column = 0 then Invert else Get (Column - 1, 0));
               elsif Column = 0 then
                  Expected := Get (0, Row - 1);
               else
                  Left := Get (Column - 1, Row);
                  Above := Get (Column, Row - 1);
                  Expected := (if Left = Above then Left else Invert);
               end if;
               Put (Column, Row, Get (Column, Row) xor Expected);
            end loop;
         end loop;
      end Undo_Differences;

      Differences : Boolean := False;
   begin
      Valid := True;
      Item.Raw := False;
      Item.Bits (Base .. Base + Byte_Offset (Columns * Rows) - 1) := [others => 0];
      Invert := Flag (S);
      --  IMODE (Table 69).
      if Flag (S) then
         if Flag (S) then
            Read_Tiles;
         else
            Read_Pairs;
         end if;
      elsif Flag (S) then
         if Flag (S) then
            for Column in 0 .. Columns - 1 loop
               Read_Column (Column);
            end loop;
         else
            for Row in 0 .. Rows - 1 loop
               Read_Row (Row, 0);
            end loop;
         end if;
      elsif Flag (S) then
         Differences := True;
         Read_Pairs;
      elsif Flag (S) then
         Differences := True;
         Read_Tiles;
      else
         Item.Raw := True;
         Valid := not S.Overrun;
         return;
      end if;
      Valid := Valid and then not S.Overrun;
      if not Valid then
         return;
      elsif Differences then
         Undo_Differences;
      elsif Invert then
         for Row in 0 .. Rows - 1 loop
            for Column in 0 .. Columns - 1 loop
               Put (Column, Row, not Get (Column, Row));
            end loop;
         end loop;
      end if;
   end Read_Bitplane;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   --  PQUANT for PQINDEX if the quantizer is implicit (Table 36).
   Implicit_Quantizers : constant array (Natural range 0 .. 31) of Natural :=
     [0, 1, 2, 3, 4, 5, 6, 7, 8, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 27, 29,
      31];

   type Fraction is record
      Top, Bottom : Positive;
   end record;
   Short_Fractions : constant array (Natural range 0 .. 6) of Fraction :=
     [(1, 2), (1, 3), (2, 3), (1, 4), (3, 4), (1, 5), (2, 5)];
   Long_Fractions  : constant array (Natural range 0 .. 13) of Fraction :=
     [(3, 5), (4, 5), (1, 6), (5, 6), (1, 7), (2, 7), (3, 7), (4, 7), (5, 7), (6, 7), (1, 8), (3, 8), (5, 8),
      (7, 8)];

   --  BFRACTION. All_Intra: the code by which the main profile marks a BI picture.
   procedure Read_Fraction
     (S : in out Bit_Source; Frame : in out Frame_Header; All_Intra : out Boolean; Valid : in out Boolean)
   is
      Code  : Natural := Read (S, 3);
      Value : Fraction := (1, 2);
   begin
      All_Intra := False;
      if Code < 7 then
         Value := Short_Fractions (Code);
      else
         Code := Read (S, 4);
         if Code in Long_Fractions'Range then
            Value := Long_Fractions (Code);
         elsif Code = 15 then
            All_Intra := True;
         else
            Valid := False;
         end if;
      end if;
      Frame.Fraction_Top := Value.Top;
      Frame.Fraction_Bottom := Value.Bottom;
   end Read_Fraction;

   --  PQINDEX, HALFQP and PQUANTIZER.
   procedure Read_Quantizer
     (S : in out Bit_Source; Stream : Sequence; Coding : in out Coding_Header; Valid : in out Boolean) is
   begin
      Coding.Quantizer_Index := Read (S, 5);
      if Coding.Quantizer_Index = 0 then
         Valid := False;
         return;
      end if;
      Coding.Half := Coding.Quantizer_Index <= 8 and then Flag (S);
      Coding.Quantizer :=
        (if Stream.Quantizer = Implicit then Implicit_Quantizers (Coding.Quantizer_Index)
         else Coding.Quantizer_Index);
      Coding.Uniform :=
        (case Stream.Quantizer is
            when Implicit           => Coding.Quantizer_Index <= 8,
            when By_Picture         => Flag (S),
            when Always_Non_Uniform => False,
            when Always_Uniform     => True);
   end Read_Quantizer;

   --  VOPDQUANT (Table 24).
   procedure Read_Quantizer_Changes
     (S : in out Bit_Source; Stream : Sequence; Coding : in out Coding_Header; Valid : in out Boolean)
   is
      Code : Natural;
   begin
      case Stream.Quantizer_Changes is
         when 0      =>
            return;
         when 2      =>
            Coding.Scope := At_Edges;
            Coding.Edges := [others => True];
         when others =>
            if not Flag (S) then
               return;
            end if;
            Coding.Scope := At_Edges;
            case Natural'(Read (S, 2)) is
               when 0      =>
                  Coding.Edges := [others => True];
               when 1      =>
                  --  Two neighbouring edges.
                  Code := Read (S, 2);
                  Coding.Edges (Edge_Kind'Val (Code)) := True;
                  Coding.Edges (Edge_Kind'Val ((Code + 1) mod 4)) := True;
               when 2      =>
                  Coding.Edges (Edge_Kind'Val (Natural'(Read (S, 2)))) := True;
               when others =>
                  Coding.Scope := (if Flag (S) then By_Flag else By_Value);
                  if Coding.Scope = By_Value then
                     return;
                  end if;
            end case;
      end case;
      Code := Read (S, 3);
      Code := (if Code = 7 then Read (S, 5) else Coding.Quantizer + Code + 1);
      if Code in 1 .. 31 then
         Coding.Other_Quantizer := Code;
      else
         Valid := False;
      end if;
   end Read_Quantizer_Changes;

   --  TTMBF and TTFRM.
   procedure Read_Transform (S : in out Bit_Source; Stream : Sequence; Coding : in out Coding_Header) is
   begin
      if Stream.Variable_Transform then
         Coding.Transform_Fixed := Flag (S);
         if Coding.Transform_Fixed then
            Coding.Transform := Read (S, 2);
         end if;
      end if;
   end Read_Transform;

   --  TRANSACFRM, in intra pictures also TRANSACFRM2, and TRANSDCTAB.
   procedure Read_Coding_Sets (S : in out Bit_Source; Coding : in out Coding_Header) is
   begin
      Coding.Inter_Set := Read_Unary (S, 2);
      Coding.Intra_Set :=
        (if Coding.Kind in Intra | Intra_Bidirectional then Read_Unary (S, 2) else Coding.Inter_Set);
      Coding.Other_DC_Table := Flag (S);
   end Read_Coding_Sets;

   --  MVMODE without intensity compensation, after Zeros 0 bits (Tables 46 to 50, 107 and 108).
   function Mode_Of (Zeros : Natural; Quantizer : Natural) return Vector_Mode is
     (if Quantizer > 12
      then (case Zeros is when 0 => One_Half_Bilinear, when 1 => One_Vector, when 2 => One_Half, when others => Mixed)
      else (case Zeros is
               when 0      => One_Vector,
               when 1      => Mixed,
               when 2      => One_Half,
               when others => One_Half_Bilinear));

   --  MVMODE of a predicted picture. Fades: it has intensity compensation, and MVMODE2 gave the mode.
   procedure Read_Vector_Mode (S : in out Bit_Source; Coding : in out Coding_Header; Fades : out Boolean) is
      Zeros : Natural := Read_Zeros (S, 3);
   begin
      Fades := False;
      if Zeros = 3 then
         Fades := Flag (S);
         if Fades then
            Zeros := Read_Zeros (S, 3);
         end if;
      end if;
      Coding.Vectors := Mode_Of (Zeros, Coding.Quantizer);
   end Read_Vector_Mode;

   procedure Read_Fading (S : in out Bit_Source; Item : out Fading) is
      Scale : constant Natural := Read (S, 6);
      Shift : constant Natural := Read (S, 6);
   begin
      Item := (Used => True, Scale => Scale, Shift => Shift);
   end Read_Fading;

   --  DMVRANGE (Table 97).
   procedure Read_Change_Range (S : in out Bit_Source; Stream : Sequence; Coding : in out Coding_Header) is
      Code : Natural;
   begin
      if Stream.Extended_Changes then
         Code := Read_Unary (S, 3);
         Coding.Wide_Changes := Code in 1 | 3;
         Coding.Tall_Changes := Code in 2 | 3;
      end if;
   end Read_Change_Range;

   --  The flags for prediction and overlapping, the coding sets and quantizer changes that end the header of an
   --  intra picture of the advanced profile.
   procedure Read_Intra_End
     (S : in out Bit_Source; Stream : Sequence; Columns, Rows : Positive; Coding : in out Coding_Header;
      Planes : in out Plane_Set; Valid : in out Boolean)
   is
      Good : Boolean;
   begin
      Read_Bitplane (S, Columns, Rows, Planes (Prediction_Flags), Good);
      Valid := Valid and then Good;
      if Stream.Overlap and then Coding.Quantizer <= 8 then
         Coding.Overlap := Overlap_Condition'Val (Read_Unary (S, 2));
         if Coding.Overlap = By_Macroblock then
            Read_Bitplane (S, Columns, Rows, Planes (Overlap_Flags), Good);
            Valid := Valid and then Good;
         end if;
      end if;
      Read_Coding_Sets (S, Coding);
      Read_Quantizer_Changes (S, Stream, Coding, Valid);
   end Read_Intra_End;

   --  A progressive predicted or bidirectional picture from the vector mode on.
   procedure Read_Progressive_Inter
     (S : in out Bit_Source; Stream : Sequence; Columns, Rows : Positive; Coding : in out Coding_Header;
      Planes : in out Plane_Set; Valid : in out Boolean)
   is
      Good, Fades : Boolean;
   begin
      if Coding.Kind = Bidirectional then
         Coding.Vectors := (if Flag (S) then One_Vector else One_Half_Bilinear);
         Read_Bitplane (S, Columns, Rows, Planes (Direct_Flags), Good);
         Valid := Valid and then Good;
      else
         Read_Vector_Mode (S, Coding, Fades);
         if Fades then
            Read_Fading (S, Coding.Fades (0));
         end if;
         if Coding.Vectors = Mixed then
            Read_Bitplane (S, Columns, Rows, Planes (Vector_Flags), Good);
            Valid := Valid and then Good;
         end if;
      end if;
      Read_Bitplane (S, Columns, Rows, Planes (Skip_Flags), Good);
      Valid := Valid and then Good;
      Coding.Vector_Table := Read (S, 2);
      Coding.Pattern_Table := Read (S, 2);
      Read_Quantizer_Changes (S, Stream, Coding, Valid);
      Read_Transform (S, Stream, Coding);
      Read_Coding_Sets (S, Coding);
   end Read_Progressive_Inter;

   --  An interlaced predicted or bidirectional frame from the vector range on.
   procedure Read_Interlaced_Inter
     (S : in out Bit_Source; Stream : Sequence; Columns, Rows : Positive; Coding : in out Coding_Header;
      Planes : in out Plane_Set; Valid : in out Boolean)
   is
      Good : Boolean;
   begin
      Coding.Vector_Range := (if Stream.Extended_Vectors then Read_Unary (S, 3) else 0);
      Read_Change_Range (S, Stream, Coding);
      if Coding.Kind = Predicted then
         Coding.Four_Vectors := Flag (S);
         if Flag (S) then
            Read_Fading (S, Coding.Fades (0));
         end if;
      else
         --  INTCOMP, always 0.
         Skip (S, 1);
         Read_Bitplane (S, Columns, Rows, Planes (Direct_Flags), Good);
         Valid := Valid and then Good;
      end if;
      Read_Bitplane (S, Columns, Rows, Planes (Skip_Flags), Good);
      Valid := Valid and then Good;
      Coding.Mode_Table := Read (S, 2);
      Coding.Vector_Table := Read (S, 2);
      Coding.Pattern_Table := Read (S, 3);
      Coding.Two_Vector_Table := Read (S, 2);
      if Coding.Four_Vectors or else Coding.Kind = Bidirectional then
         Coding.Four_Vector_Table := Read (S, 2);
      end if;
      Read_Quantizer_Changes (S, Stream, Coding, Valid);
      Read_Transform (S, Stream, Coding);
      Read_Coding_Sets (S, Coding);
   end Read_Interlaced_Inter;

   procedure Read_Field
     (S : in out Bit_Source; Stream : Sequence; Kind : Picture_Kind; Columns, Rows : Positive;
      Coding : out Coding_Header; Planes : in out Plane_Set; Report : out Fault_Report)
   is
      Valid : Boolean := True;
      Good  : Boolean;
      Fades : Boolean;
   begin
      Report := (others => <>);
      Coding := (Kind => Kind, others => <>);
      Read_Quantizer (S, Stream, Coding, Valid);
      if Stream.Post_Processing then
         Coding.Post_Processing := Read (S, 2);
      end if;
      if Kind in Intra | Intra_Bidirectional then
         Read_Intra_End (S, Stream, Columns, Rows, Coding, Planes, Valid);
      else
         if Kind = Predicted then
            Coding.Two_References := Flag (S);
            Coding.Second_Reference := not Coding.Two_References and then Flag (S);
         end if;
         Coding.Vector_Range := (if Stream.Extended_Vectors then Read_Unary (S, 3) else 0);
         Read_Change_Range (S, Stream, Coding);
         if Kind = Predicted then
            Read_Vector_Mode (S, Coding, Fades);
            if Fades then
               --  INTCOMPFIELD: both fields, the top or the bottom one.
               if Flag (S) then
                  Read_Fading (S, Coding.Fades (0));
                  Read_Fading (S, Coding.Fades (1));
               elsif Flag (S) then
                  Read_Fading (S, Coding.Fades (1));
               else
                  Read_Fading (S, Coding.Fades (0));
               end if;
            end if;
         else
            Coding.Two_References := True;
            Coding.Vectors := Mode_Of (Read_Zeros (S, 3), Coding.Quantizer);
            Read_Bitplane (S, Columns, Rows, Planes (Forward_Flags), Good);
            Valid := Valid and then Good;
         end if;
         Coding.Mode_Table := Read (S, 3);
         Coding.Vector_Table := Read (S, (if Coding.Two_References then 3 else 2));
         Coding.Pattern_Table := Read (S, 3);
         if Coding.Vectors = Mixed then
            Coding.Four_Vector_Table := Read (S, 2);
         end if;
         Read_Quantizer_Changes (S, Stream, Coding, Valid);
         Read_Transform (S, Stream, Coding);
         Read_Coding_Sets (S, Coding);
      end if;
      if S.Overrun or else not Valid then
         Report := Problem (Damaged, "damaged field header");
      end if;
   end Read_Field;

   --  The start of a picture header of the simple or main profile, up to the picture's type.
   procedure Read_Short_Start
     (S : in out Bit_Source; Stream : Sequence; Frame : in out Frame_Header; Valid : in out Boolean)
   is
      All_Intra : Boolean;
   begin
      if Stream.Interpolation then
         Skip (S, 1);
      end if;
      Frame.Counter := Read (S, 2);
      Frame.Reduced_Range := Stream.Range_Reduction and then Flag (S);
      if Flag (S) then
         Frame.Kind := Predicted;
      elsif Stream.Bidirectional = 0 or else Flag (S) then
         Frame.Kind := Intra;
      else
         Read_Fraction (S, Frame, All_Intra, Valid);
         Frame.Kind := (if All_Intra then Intra_Bidirectional else Bidirectional);
      end if;
      Frame.Second_Kind := Frame.Kind;
      if Frame.Kind in Intra | Intra_Bidirectional then
         --  BF, how full the encoder's buffer was.
         Skip (S, 7);
      end if;
   end Read_Short_Start;

   --  The start of a picture header of the advanced profile, up to what belongs to the frame or a field.
   procedure Read_Long_Start
     (S : in out Bit_Source; Stream : Sequence; Frame : in out Frame_Header; Valid : in out Boolean)
   is
      type Kind_Pair is array (Natural range 0 .. 1) of Picture_Kind;

      --  FPTYPE (Table 105).
      Field_Kinds : constant array (Natural range 0 .. 7) of Kind_Pair :=
        [[Intra, Intra], [Intra, Predicted], [Predicted, Intra], [Predicted, Predicted],
         [Bidirectional, Bidirectional], [Bidirectional, Intra_Bidirectional], [Intra_Bidirectional, Bidirectional],
         [Intra_Bidirectional, Intra_Bidirectional]];

      --  PTYPE (Table 35), by the number of 1 bits.
      Kinds : constant array (Natural range 0 .. 4) of Picture_Kind :=
        [Predicted, Bidirectional, Intra, Intra_Bidirectional, Skipped];

      By_Frames : constant Boolean := not Stream.Interlaced or else Stream.Segmented;
      Pair      : Kind_Pair;
      Windows   : Natural;
      All_Intra : Boolean;
   begin
      if Stream.Interlaced then
         Frame.Mode := Coding_Mode'Val (Read_Unary (S, 2));
      end if;
      if Frame.Mode = Interlaced_Fields then
         Pair := Field_Kinds (Read (S, 3));
         Frame.Kind := Pair (0);
         Frame.Second_Kind := Pair (1);
      else
         Frame.Kind := Kinds (Read_Unary (S, 4));
         Frame.Second_Kind := Frame.Kind;
      end if;
      if Stream.Counter and then Frame.Kind /= Skipped then
         Frame.Counter := Read (S, 8);
      end if;
      if Stream.Pulldown then
         if By_Frames then
            Frame.Repeats := Read (S, 2);
         else
            Frame.Top_First := Flag (S);
            Frame.Repeat_First := Flag (S);
         end if;
      end if;
      if Stream.Pan_Scan and then Flag (S) then
         Windows := (if By_Frames then 1 + Frame.Repeats else 2 + Boolean'Pos (Frame.Repeat_First));
         Skip (S, 64 * Windows);
      end if;
      if Frame.Kind = Skipped then
         return;
      end if;
      Frame.Rounding := Flag (S);
      if Stream.Interlaced then
         --  UVSAMP: 1 if the chroma of a progressive picture is sampled as one frame.
         Frame.Fields_Chroma := not Flag (S);
      end if;
      case Frame.Mode is
         when Progressive       =>
            if Stream.Interpolation then
               Skip (S, 1);
            end if;
            if Frame.Kind = Bidirectional then
               Read_Fraction (S, Frame, All_Intra, Valid);
               Valid := Valid and then not All_Intra;
            end if;
         when Interlaced_Frame  =>
            --  A bidirectional frame states its fraction later.
            null;
         when Interlaced_Fields =>
            if Frame.Kind in Intra | Predicted then
               if Stream.Reference_Distance then
                  Frame.Distance := Read (S, 2);
                  if Frame.Distance = 3 then
                     Frame.Distance := 3 + Read_Unary (S, 13);
                  end if;
               end if;
            else
               Read_Fraction (S, Frame, All_Intra, Valid);
               Valid := Valid and then not All_Intra;
            end if;
      end case;
   end Read_Long_Start;

   procedure Read_Start
     (S : in out Bit_Source; Stream : Sequence; Frame : out Frame_Header; Valid : out Boolean) is
   begin
      Frame := (others => <>);
      Valid := True;
      if Stream.Profile = Advanced then
         Read_Long_Start (S, Stream, Frame, Valid);
      else
         Read_Short_Start (S, Stream, Frame, Valid);
      end if;
   end Read_Start;

   procedure Read_Picture
     (S : in out Bit_Source; Stream : Sequence; Columns, Rows : Positive; Frame : out Frame_Header;
      Coding : in out Coding_Header; Planes : in out Plane_Set; Report : out Fault_Report)
   is
      Valid     : Boolean := True;
      Good      : Boolean;
      All_Intra : Boolean;
   begin
      Report := (others => <>);
      Frame := (others => <>);
      if Stream.Profile = Advanced then
         Read_Long_Start (S, Stream, Frame, Valid);
      else
         Read_Short_Start (S, Stream, Frame, Valid);
      end if;
      if Valid and then not S.Overrun and then Frame.Kind /= Skipped and then Frame.Mode /= Interlaced_Fields then
         Coding := (Kind => Frame.Kind, others => <>);
         Read_Quantizer (S, Stream, Coding, Valid);
         if Stream.Profile = Advanced then
            if Stream.Post_Processing then
               Coding.Post_Processing := Read (S, 2);
            end if;
            if Coding.Kind in Intra | Intra_Bidirectional then
               if Frame.Mode = Interlaced_Frame then
                  Read_Bitplane (S, Columns, Rows, Planes (Field_Flags), Good);
                  Valid := Valid and then Good;
               end if;
               Read_Intra_End (S, Stream, Columns, Rows, Coding, Planes, Valid);
            elsif Frame.Mode = Interlaced_Frame then
               if Coding.Kind = Bidirectional then
                  Read_Fraction (S, Frame, All_Intra, Valid);
                  Valid := Valid and then not All_Intra;
               end if;
               Read_Interlaced_Inter (S, Stream, Columns, Rows, Coding, Planes, Valid);
            else
               Coding.Vector_Range := (if Stream.Extended_Vectors then Read_Unary (S, 3) else 0);
               Read_Progressive_Inter (S, Stream, Columns, Rows, Coding, Planes, Valid);
            end if;
         else
            Coding.Vector_Range := (if Stream.Extended_Vectors then Read_Unary (S, 3) else 0);
            if Stream.Multiple_Sizes and then Coding.Kind in Intra | Predicted then
               Coding.Resolution := Read (S, 2);
            end if;
            if Coding.Kind in Intra | Intra_Bidirectional then
               Coding.Old_Intra := Stream.Old_Intra and then Flag (S);
               if not Coding.Old_Intra then
                  Read_Coding_Sets (S, Coding);
               end if;
            else
               Read_Progressive_Inter (S, Stream, Columns, Rows, Coding, Planes, Valid);
            end if;
         end if;
      end if;
      if S.Overrun or else not Valid then
         Report := Problem (Damaged, "damaged picture header");
      end if;
   end Read_Picture;

end Videolib.Internal.Codecs.VC1_Headers;

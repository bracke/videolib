with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Codecs.MPEG2_Tables;

package body Videolib.Internal.Codecs.MPEG2_Pictures is

   use Interfaces;
   use MPEG2_Headers;
   use MPEG2_Tables;
   use MPEG4_Bits;

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Mark_List, Mark_Access);

   procedure Release (Item : in out Store; Account : Memory_Budget.Account) is
   begin
      for P of Item.Pool loop
         for Data of P loop
            Free (Data);
         end loop;
      end loop;
      Free (Item.Marks);
      if Item.Reserved > 0 then
         Memory_Budget.Release (Account, Item.Reserved);
      end if;
      Item := (others => <>);
   end Release;

   procedure Allocate
     (Item        : in out Store;
      Account     : Memory_Budget.Account;
      Width       : Positive;
      Height      : Positive;
      Progressive : Boolean;
      Half_Chroma : Boolean;
      Status      : out Status_Code)
   is
      Columns : constant Positive := (Width + 15) / 16;
      Rows    : constant Positive := (if Progressive then (Height + 15) / 16 else 2 * ((Height + 31) / 32));
      Count   : constant Positive := Columns * Rows;
      Chroma  : constant Positive := (if Half_Chroma then 128 else 64);
      Need    : constant Byte_Count :=
        Byte_Count (Count) * (Byte_Count (Item.Pool'Length) * Byte_Count (256 + 2 * Chroma) + 1);
   begin
      Release (Item, Account);
      Memory_Budget.Reserve (Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Item.Reserved := Need;
      begin
         for P of Item.Pool loop
            P (1) := new Pixel_Array'(0 .. 256 * Count - 1 => 0);
            P (2) := new Pixel_Array'(0 .. Chroma * Count - 1 => 128);
            P (3) := new Pixel_Array'(0 .. Chroma * Count - 1 => 128);
         end loop;
         Item.Marks := new Mark_List'(0 .. Count - 1 => False);
      exception
         when Storage_Error =>
            Release (Item, Account);
            Status := Out_Of_Memory;
            return;
      end;
      Item.Width := Width;
      Item.Height := Height;
      Item.Columns := Columns;
      Item.Rows := Rows;
      Item.Half_Chroma := Half_Chroma;
   end Allocate;

   ---------------------------------------------------------------------------------------------------------------

   function Coded_Rows (Item : Store; Setup : Picture_Setup) return Natural is
     (if Setup.Header.Structure = Whole_Frame then Item.Rows else Item.Rows / 2);

   procedure Start (Item : in out Store) is
   begin
      Item.Marks.all := [others => False];
   end Start;

   function Complete (Item : Store; Setup : Picture_Setup) return Boolean is
     (for all I in 0 .. Item.Columns * Coded_Rows (Item, Setup) - 1 => Item.Marks (I));

   function Row_Of (S : Bit_Source; Setup : Picture_Setup; Code : Positive) return Natural is
     (if Setup.Tall and then Setup.Header.Extended then Code - 1 + 128 * Natural (Peek (S, 3)) else Code - 1);

   procedure Fill_Field (Item : in out Store; Target : Slot; From : Parity) is
   begin
      for P in Plane_Number loop
         declare
            Data   : Pixel_Array renames Item.Pool (Target) (P).all;
            Stride : constant Positive := (if P = 1 then 16 else 8) * Item.Columns;
            Lines  : constant Positive := Data'Length / Stride;
         begin
            for Pair in 0 .. Lines / 2 - 1 loop
               declare
                  Source : constant Natural := (2 * Pair + From) * Stride;
                  Copy   : constant Natural := (2 * Pair + 1 - From) * Stride;
               begin
                  Data (Copy .. Copy + Stride - 1) := Data (Source .. Source + Stride - 1);
               end;
            end loop;
         end;
      end loop;
   end Fill_Field;

   ---------------------------------------------------------------------------------------------------------------
   --  Slices.

   --  Vectors in half samples.
   subtype Component is Integer range -2 ** 15 .. 2 ** 15;
   type Vector is array (Natural range 0 .. 1) of Component;
   Zero : constant Vector := [0, 0];

   --  First or second vector of a macroblock, forward or backward.
   type Vector_Pair is array (Natural range 0 .. 1) of Vector;
   type Predictor_Set is array (Direction) of Vector_Pair;

   type Prediction_Set is array (Plane_Number) of Prediction;

   --  Tables 6-17 and 6-18. Whole: of the picture that is coded, frame or field. Halves: the fields of a frame, or
   --  the upper and the lower half of a field's macroblock.
   type Motion_Shape is (Whole, Halves, Dual_Prime);

   type Parity_Pair is array (Natural range 0 .. 1) of Parity;

   type Motion is record
      Used    : Boolean := False;
      Vectors : Vector_Pair := [others => Zero];
      Fields  : Parity_Pair := [others => 0];
   end record;
   type Motion_Set is array (Direction) of Motion;

   subtype Block_Number is Natural range 0 .. 7;
   type Block_Flags is array (Block_Number) of Boolean;
   type Block_List is array (Block_Number) of Coefficient_Block;

   type DC_Set is array (Plane_Number) of Integer range -2 ** 16 .. 2 ** 16;

   --  macroblock_type (Tables B.2 to B.4). Length is 0 for an illegal code.
   type Macroblock_Kind is record
      Length   : Natural range 0 .. 6 := 0;
      Quant    : Boolean := False;
      Forward  : Boolean := False;
      Backward : Boolean := False;
      Pattern  : Boolean := False;
      Intra    : Boolean := False;
   end record;

   type Kind_Table is array (Unsigned_32 range 0 .. 63) of Macroblock_Kind;

   Intra_Kinds : constant Kind_Table :=
     [32 .. 63 => (1, Intra => True, others => False),
      16 .. 31 => (2, Quant | Intra => True, others => False),
      others   => <>];

   Predicted_Kinds : constant Kind_Table :=
     [32 .. 63 => (1, Forward | Pattern => True, others => False),
      16 .. 31 => (2, Pattern => True, others => False),
      8 .. 15  => (3, Forward => True, others => False),
      6 .. 7   => (5, Intra => True, others => False),
      4 .. 5   => (5, Quant | Forward | Pattern => True, others => False),
      2 .. 3   => (5, Quant | Pattern => True, others => False),
      1        => (6, Quant | Intra => True, others => False),
      0        => <>];

   Bidirectional_Kinds : constant Kind_Table :=
     [32 .. 47 => (2, Forward | Backward => True, others => False),
      48 .. 63 => (2, Forward | Backward | Pattern => True, others => False),
      16 .. 23 => (3, Backward => True, others => False),
      24 .. 31 => (3, Backward | Pattern => True, others => False),
      8 .. 11  => (4, Forward => True, others => False),
      12 .. 15 => (4, Forward | Pattern => True, others => False),
      6 .. 7   => (5, Intra => True, others => False),
      4 .. 5   => (5, Quant | Forward | Backward | Pattern => True, others => False),
      3        => (6, Quant | Forward | Pattern => True, others => False),
      2        => (6, Quant | Backward | Pattern => True, others => False),
      1        => (6, Quant | Intra => True, others => False),
      0        => <>];

   function Look_Up (S : in out Bit_Source; Table : Symbol_Lookup; Bits : Positive; Valid : in out Boolean)
     return Natural with Inline;

   function Look_Up (S : in out Bit_Source; Table : Symbol_Lookup; Bits : Positive; Valid : in out Boolean)
     return Natural
   is
      Found : constant Symbol := Table (Peek (S, Bits));
   begin
      Skip (S, Natural (Found.Length));
      Valid := Valid and then Found.Length > 0;
      return Natural (Found.Value);
   end Look_Up;

   --  A level with its weight, before the control of mismatch.
   function Weighted (Level : Natural; Inter : Boolean; Factor : Natural) return Natural is
     ((2 * Level + (if Inter then 1 else 0)) * Factor / 32);

   --  Read the coefficients of a block after its DC value, or all of a block that is not intra, into Block, which
   --  holds zeros.
   procedure Read_Coefficients
     (S      : in out Bit_Source;
      Header : Picture_Header;
      Table  : Event_Table;
      Intra  : Boolean;
      Matrix : Weight_Matrix;
      Scale  : Positive;
      Block  : in out Coefficient_Block;
      Valid  : in out Boolean)
   is
      Next   : Natural := (if Intra then 1 else 0);
      Bits   : Unsigned_32;
      Found  : Event;
      Run    : Natural;
      Level  : Integer;
      Place  : Block_Position;
      Value  : Integer;
      Odd    : Boolean := Intra and then Block (0) mod 2 = 1;
   begin
      loop
         Bits := Peek (S, 16);
         if Next = 0 and then not Intra and then Bits >= 16#8000# then
            --  The first coefficient has a shorter code for a level of one.
            Run := 0;
            Level := (if (Bits and 16#4000#) /= 0 then -1 else 1);
            Skip (S, 2);
         else
            Found := (if Bits >= 2 ** Long_Bits then Table.Short (Shift_Right (Bits, 16 - Short_Bits))
                      else Table.Long (Bits));
            if Found.Length = 0 then
               Valid := False;
               return;
            end if;
            Skip (S, Natural (Found.Length));
            if Found.Level > 0 then
               Run := Natural (Found.Run);
               Level := Integer (Found.Level);
               if Flag (S) then
                  Level := -Level;
               end if;
            elsif Found.Run = End_Run then
               exit;
            else
               Run := Read (S, 6);
               if Header.Extended then
                  Level := Read_Signed (S, 12);
                  Valid := Valid and then Level not in 0 | -2_048;
               else
                  Level := Read_Signed (S, 8);
                  if Level = 0 then
                     Level := Read (S, 8);
                     Valid := Valid and then Level >= 128;
                  elsif Level = -128 then
                     Level := Read (S, 8) - 256;
                     Valid := Valid and then Level in -255 .. -128;
                  end if;
               end if;
            end if;
         end if;
         Next := Next + Run;
         if Next > 63 or else not Valid then
            Valid := False;
            return;
         end if;
         Place := (if Header.Other_Scan then Alternate_Scan (Next) else Zigzag_Scan (Next));
         Value := Weighted (abs Level, not Intra, Matrix (Place) * Scale);
         if not Header.Extended and then Value > 0 and then Value mod 2 = 0 then
            Value := Value - 1;
         end if;
         Value := (if Level < 0 then Integer'Max (-Value, -2_048) else Integer'Min (Value, 2_047));
         Block (Place) := Coefficient (Value);
         Odd := Odd xor (Value mod 2 = 1);
         Next := Next + 1;
      end loop;
      if Header.Extended and then not Odd then
         --  Mismatch control: the sum of all coefficients is made odd.
         Block (63) := (if Block (63) mod 2 = 1 then Block (63) - 1 else Block (63) + 1);
      end if;
   end Read_Coefficients;

   --  Predict Rows luma lines of a macroblock and the chroma lines that belong to them, into Result from luma line
   --  To on. Column is the macroblock's; Line is the first luma line, in the frame, or in the field if Of_Field.
   procedure Fetch
     (Item     : Store;
      From     : Slot;
      Of_Field : Boolean;
      Field    : Parity;
      Column   : Natural;
      Line     : Natural;
      Rows     : Positive;
      V        : Vector;
      Result   : in out Prediction_Set;
      To       : Natural := 0)
   is
      Part   : constant Positive := 16 / Chroma_Lines (Item);
      Luma   : constant Plane_View :=
        (Stride => 16 * Item.Columns,
         Width  => 16 * Item.Columns,
         Height => 16 * Item.Rows,
         Step   => (if Of_Field then 2 else 1),
         Parity => (if Of_Field then Field else 0));
      Chroma : constant Plane_View :=
        (Luma with delta
           Stride => 8 * Item.Columns, Width => 8 * Item.Columns, Height => Chroma_Lines (Item) * Item.Rows);
   begin
      Fetch_Half
        (Item.Pool (From) (1).all, Luma, 32 * Column + V (0), 2 * Line + V (1), 16, Rows, 0, Result (1),
         To * Prediction_Stride);
      for P in 2 .. 3 loop
         Fetch_Half
           (Item.Pool (From) (P).all, Chroma, 16 * Column + V (0) / 2, 2 * (Line / Part) + V (1) / Part, 8,
            Rows / Part, 0, Result (P), To / Part * Prediction_Stride);
      end loop;
   end Fetch;

   --  Copy the first half of the lines of Source to every second line of Result.
   procedure Interleave (Item : Store; Source : Prediction_Set; Field : Parity; Result : in out Prediction_Set) is
   begin
      for P in Plane_Number loop
         for J in 0 .. (if P = 1 then 8 else Chroma_Lines (Item) / 2) - 1 loop
            declare
               A : constant Natural := J * Prediction_Stride;
               B : constant Natural := (2 * J + Field) * Prediction_Stride;
            begin
               Result (P) (B .. B + 15) := Source (P) (A .. A + 15);
            end;
         end loop;
      end loop;
   end Interleave;

   procedure Average (Item : Store; Into : in out Prediction_Set; Other : Prediction_Set) is
   begin
      for P in Plane_Number loop
         for J in 0 .. (if P = 1 then 16 else Chroma_Lines (Item)) - 1 loop
            for I in J * Prediction_Stride .. J * Prediction_Stride + (if P = 1 then 15 else 7) loop
               Into (P) (I) := Unsigned_8 ((Unsigned_16 (Into (P) (I)) + Unsigned_16 (Other (P) (I)) + 1) / 2);
            end loop;
         end loop;
      end loop;
   end Average;

   --  Half of Value * Factor, a fraction rounded away from zero.
   function Half_Of (Value, Factor : Integer) return Integer is
     (if Value * Factor >= 0 then (Value * Factor + 1) / 2 else (Value * Factor - 1) / 2);

   procedure Decode_Slice
     (S     : in out Bit_Source;
      Item  : in out Store;
      Setup : Picture_Setup;
      Code  : Positive;
      Valid : out Boolean)
   is
      Header     : Picture_Header renames Setup.Header;
      Of_Fields  : constant Boolean := Header.Structure /= Whole_Frame;
      Own        : constant Parity := (if Header.Structure = Bottom_Field then 1 else 0);
      First_Row  : constant Natural := Row_Of (S, Setup, Code);
      Total      : constant Natural := Item.Columns * Coded_Rows (Item, Setup);
      Blocks     : constant Positive := (if Item.Half_Chroma then 8 else 6);
      Kinds      : Kind_Table renames Kind_Table'(case Header.Kind is
                                                     when Intra | DC_Only => Intra_Kinds,
                                                     when Predicted       => Predicted_Kinds,
                                                     when Bidirectional   => Bidirectional_Kinds);
      Reset_DC   : constant Positive := 2 ** (7 + Header.DC_Precision);

      Scale      : Positive := 2;
      DC         : DC_Set := [others => Reset_DC];
      Predictors : Predictor_Set := [others => [others => Zero]];
      Shape      : Motion_Shape := Whole;
      Moves      : Motion_Set;
      Offset     : Vector := Zero;
      Index      : Natural := First_Row * Item.Columns;
      Increment  : Natural;
      First      : Boolean := True;
      Data       : Block_List;
      Coded      : Block_Flags;

      procedure Read_Scale is
         Value : constant Natural := Read (S, 5);
      begin
         if Value = 0 then
            Valid := False;
         else
            Scale := Scales (Header.Other_Scale) (Value);
         end if;
      end Read_Scale;

      --  motion_vector (R, D), 7.6.3.1. In_Field: a field's vector in a frame.
      procedure Read_Vector (R : Natural; D : Direction; In_Field : Boolean; Dual : Boolean; Result : out Vector) is
      begin
         Result := Zero;
         for T in Vector'Range loop
            declare
               Size  : constant Natural := Header.Codes (D) (T);
               Halve : constant Boolean := In_Field and then T = 1;
               Range_Size, Change, Value : Integer;
            begin
               if Size not in 1 .. 9 then
                  Valid := False;
                  return;
               end if;
               Range_Size := 16 * 2 ** (Size - 1);
               Change := Look_Up (S, Motion_Lookup, Motion_Bits, Valid);
               if Change > 0 then
                  declare
                     Negative : constant Boolean := Flag (S);
                  begin
                     Change := (Change - 1) * 2 ** (Size - 1) + Read (S, Size - 1) + 1;
                     Change := (if Negative then -Change else Change);
                  end;
               end if;
               Value := Predictors (D) (R) (T);
               if Halve then
                  Value := (Value - Value mod 2) / 2;
               end if;
               Value := Value + Change;
               if Value < -Range_Size then
                  Value := Value + 2 * Range_Size;
               elsif Value >= Range_Size then
                  Value := Value - 2 * Range_Size;
               end if;
               if Value not in -Range_Size .. Range_Size - 1 then
                  Valid := False;
                  return;
               end if;
               Result (T) := Value;
               Predictors (D) (R) (T) := (if Halve then 2 * Value else Value);
               if Dual then
                  Offset (T) := (if not Flag (S) then 0 elsif Flag (S) then -1 else 1);
               end if;
            end;
         end loop;
      end Read_Vector;

      --  motion_vectors (D).
      procedure Read_Motion (D : Direction) is
         M : Motion renames Moves (D);
      begin
         M.Used := True;
         case Shape is
            when Whole =>
               if Of_Fields then
                  M.Fields (0) := (if Flag (S) then 1 else 0);
               end if;
               Read_Vector (0, D, False, False, M.Vectors (0));
               Predictors (D) (1) := Predictors (D) (0);
            when Halves =>
               for R in 0 .. 1 loop
                  M.Fields (R) := (if Flag (S) then 1 else 0);
                  Read_Vector (R, D, not Of_Fields, False, M.Vectors (R));
               end loop;
            when Dual_Prime =>
               Read_Vector (0, D, not Of_Fields, True, M.Vectors (0));
               Predictors (D) (1) := Predictors (D) (0);
         end case;
      end Read_Motion;

      ------------------------------------------------------------------------------------------------------------

      --  Predict the whole macroblock in one direction.
      procedure Predict (D : Direction; Column, Row : Natural; Result : in out Prediction_Set) is
         M : Motion renames Moves (D);

         function Scaled (V : Vector) return Vector is
           (if Header.Full_Sample (D) then [2 * V (0), 2 * V (1)] else V);

         --  A prediction from field Field of the references.
         procedure From_Field
           (Field : Parity; Line, Rows : Natural; V : Vector; Into : in out Prediction_Set; To : Natural := 0)
         is
            Source : Field_Source renames Setup.Sources (D, Field);
         begin
            if not Source.Known then
               Valid := False;
               return;
            end if;
            Fetch (Item, Source.Frame, True, Field, Column, Line, Rows, V, Into, To);
         end From_Field;

         --  The vector to the field of the other parity than that of the field being predicted, Distance fields away
         --  (7.6.3.6).
         function Opposite (Field : Parity; Distance : Positive) return Vector is
           [Half_Of (M.Vectors (0) (0), Distance) + Offset (0),
            Half_Of (M.Vectors (0) (1), Distance) + Offset (1) + (if Field = 0 then -1 else 1)];

         Lines, Others_Lines : Prediction_Set;
      begin
         case Shape is
            when Whole =>
               if Of_Fields then
                  From_Field (M.Fields (0), 16 * Row, 16, Scaled (M.Vectors (0)), Result);
               elsif not Setup.Sources (D, 0).Known then
                  Valid := False;
               else
                  Fetch (Item, Setup.Sources (D, 0).Frame, False, 0, Column, 16 * Row, 16, Scaled (M.Vectors (0)),
                         Result);
               end if;
            when Halves =>
               for R in 0 .. 1 loop
                  if Of_Fields then
                     From_Field (M.Fields (R), 16 * Row + 8 * R, 8, M.Vectors (R), Result, 8 * R);
                  else
                     From_Field (M.Fields (R), 8 * Row, 8, M.Vectors (R), Lines);
                     Interleave (Item, Lines, R, Result);
                  end if;
               end loop;
            when Dual_Prime =>
               if Of_Fields then
                  From_Field (Own, 16 * Row, 16, M.Vectors (0), Result);
                  From_Field (1 - Own, 16 * Row, 16, Opposite (Own, 1), Others_Lines);
                  if Valid then
                     Average (Item, Result, Others_Lines);
                  end if;
               else
                  for Field in Parity loop
                     From_Field (Field, 8 * Row, 8, M.Vectors (0), Lines);
                     Interleave (Item, Lines, Field, Result);
                     From_Field
                       (1 - Field, 8 * Row, 8, Opposite (Field, (if (Field = 0) = Header.Top_First then 1 else 3)),
                        Lines);
                     Interleave (Item, Lines, Field, Others_Lines);
                  end loop;
                  if Valid then
                     Average (Item, Result, Others_Lines);
                  end if;
               end if;
         end case;
      end Predict;

      --  Predict macroblock Place and write the prediction to the picture.
      procedure Write_Prediction (Place : Natural) is
         Column        : constant Natural := Place mod Item.Columns;
         Row           : constant Natural := Place / Item.Columns;
         Result, Other : Prediction_Set;
      begin
         if Moves (0).Used then
            Predict (0, Column, Row, Result);
            if Moves (1).Used and then Valid then
               Predict (1, Column, Row, Other);
               if Valid then
                  Average (Item, Result, Other);
               end if;
            end if;
         else
            Predict (1, Column, Row, Result);
         end if;
         if not Valid then
            return;
         end if;
         for P in Plane_Number loop
            declare
               Side   : constant Positive := (if P = 1 then 16 else 8);
               Lines  : constant Positive := (if P = 1 then 16 else Chroma_Lines (Item));
               Stride : constant Positive := Side * Item.Columns;
               Step   : constant Positive := (if Of_Fields then 2 else 1);
            begin
               for J in 0 .. Lines - 1 loop
                  declare
                     To   : constant Natural := ((Lines * Row + J) * Step + Own) * Stride + Side * Column;
                     From : constant Natural := J * Prediction_Stride;
                  begin
                     Item.Pool (Setup.Target) (P) (To .. To + Side - 1) := Result (P) (From .. From + Side - 1);
                  end;
               end loop;
            end;
         end loop;
      end Write_Prediction;

      --  Write the coded blocks, or add them to the prediction.
      procedure Write_Blocks (Place : Natural; Intra : Boolean; Field_DCT : Boolean) is
         Column : constant Natural := Place mod Item.Columns;
         Row    : constant Natural := Place / Item.Columns;
         Values : Difference_Block;
      begin
         for B in 0 .. Blocks - 1 loop
            if Coded (B) then
               Transform (Data (B), Values);
               declare
                  P       : constant Plane_Number := (if B < 4 then 1 elsif B mod 2 = 0 then 2 else 3);
                  Side    : constant Positive := (if P = 1 then 16 else 8);
                  Lines   : constant Positive := (if P = 1 then 16 else Chroma_Lines (Item));
                  Stride  : constant Positive := Side * Item.Columns;
                  Lower   : constant Boolean := (if P = 1 then B >= 2 else B >= 6);
                  By_Line : constant Boolean := Field_DCT and then Lines = 16;
                  Step    : constant Positive := (if Of_Fields or else By_Line then 2 else 1);
                  Line    : constant Natural :=
                    (if Of_Fields then 2 * (Lines * Row + (if Lower then 8 else 0)) + Own
                     elsif By_Line then Lines * Row + (if Lower then 1 else 0)
                     else Lines * Row + (if Lower then 8 else 0));
                  At_Sample : constant Natural :=
                    Line * Stride + Side * Column + (if P = 1 and then B mod 2 = 1 then 8 else 0);
               begin
                  if Intra then
                     Put (Values, Item.Pool (Setup.Target) (P).all, At_Sample, Step * Stride);
                  else
                     Add (Values, Item.Pool (Setup.Target) (P).all, At_Sample, Step * Stride);
                  end if;
               end;
            end if;
         end loop;
      end Write_Blocks;

      procedure Forget_Vectors is
      begin
         Predictors := [others => [others => Zero]];
      end Forget_Vectors;

      --  The prediction of a macroblock without vectors in a P picture.
      procedure Stand_Still is
      begin
         Forget_Vectors;
         Shape := Whole;
         Moves := [0 => (Used => True, Vectors => [others => Zero], Fields => [others => Own]), 1 => <>];
      end Stand_Still;

      procedure Mark (Place : Natural) is
      begin
         Valid := Valid and then not Item.Marks (Place);
         Item.Marks (Place) := True;
      end Mark;

      --  Skipped macroblocks (7.6.6). Before is the first one's.
      procedure Skip_Macroblocks (Before : Natural; Count : Natural) is
      begin
         DC := [others => Reset_DC];
         case Header.Kind is
            when Predicted =>
               Stand_Still;
            when Bidirectional =>
               if not Moves (0).Used and then not Moves (1).Used then
                  Valid := False;
                  return;
               end if;
               Shape := Whole;
               for D in Direction loop
                  Moves (D).Vectors (0) := Predictors (D) (0);
                  Moves (D).Fields (0) := Own;
               end loop;
            when Intra | DC_Only =>
               Valid := False;
               return;
         end case;
         for Place in Before .. Before + Count - 1 loop
            Mark (Place);
            Write_Prediction (Place);
            exit when not Valid;
         end loop;
      end Skip_Macroblocks;

      procedure Read_DC (B : Block_Number) is
         P      : constant Plane_Number := (if B < 4 then 1 elsif B mod 2 = 0 then 2 else 3);
         Size   : constant Natural :=
           (if P = 1 then Look_Up (S, Luma_Size_Lookup, Luma_Size_Bits, Valid)
            else Look_Up (S, Chroma_Size_Lookup, Chroma_Size_Bits, Valid));
         Change : Integer := 0;
      begin
         if Size > 0 then
            Change := Read (S, Size);
            if Change < 2 ** (Size - 1) then
               Change := Change + 1 - 2 ** Size;
            end if;
         end if;
         if DC (P) + Change not in 0 .. 2 ** (8 + Header.DC_Precision) - 1 then
            Valid := False;
            return;
         end if;
         DC (P) := DC (P) + Change;
         Data (B) (0) := Coefficient (DC (P) * 2 ** (3 - Header.DC_Precision));
      end Read_DC;

      procedure Read_Macroblock (Place : Natural) is
         Kind      : constant Macroblock_Kind := Kinds (Peek (S, 6));
         Field_DCT : Boolean := False;
         Pattern   : Natural;
      begin
         if Kind.Length = 0 or else (Header.Kind = DC_Only and then Kind.Quant) then
            Valid := False;
            return;
         end if;
         Skip (S, Kind.Length);
         Shape := Whole;
         Offset := Zero;
         if Kind.Forward or else Kind.Backward then
            if Of_Fields then
               case Natural'(Read (S, 2)) is
                  when 1      => Shape := Whole;
                  when 2      => Shape := Halves;
                  when 3      => Shape := Dual_Prime;
                  when others => Valid := False;
               end case;
            elsif not Header.Frame_Only then
               case Natural'(Read (S, 2)) is
                  when 1      => Shape := Halves;
                  when 2      => Shape := Whole;
                  when 3      => Shape := Dual_Prime;
                  when others => Valid := False;
               end case;
            end if;
            if Shape = Dual_Prime and then (Kind.Backward or else Header.Kind /= Predicted) then
               Valid := False;
            end if;
         end if;
         if not Of_Fields and then not Header.Frame_Only and then (Kind.Intra or else Kind.Pattern) then
            Field_DCT := Flag (S);
         end if;
         if Kind.Quant then
            Read_Scale;
         end if;
         if not Valid then
            return;
         end if;

         Moves := [others => <>];
         if Kind.Forward or else (Kind.Intra and then Header.Concealment) then
            Read_Motion (0);
         end if;
         if Kind.Backward and then Valid then
            Read_Motion (1);
         end if;
         if Kind.Intra then
            if Header.Concealment then
               Valid := Valid and then Flag (S);
            else
               Forget_Vectors;
            end if;
            Moves := [others => <>];
         else
            DC := [others => Reset_DC];
            if not Kind.Forward and then not Kind.Backward then
               Stand_Still;
            end if;
         end if;

         Coded := [others => Kind.Intra];
         if Kind.Pattern then
            Pattern := Look_Up (S, Pattern_Lookup, Pattern_Bits, Valid);
            for B in 0 .. 5 loop
               Coded (B) := (Pattern / 2 ** (5 - B)) mod 2 = 1;
            end loop;
            if Item.Half_Chroma then
               Coded (6) := Flag (S);
               Coded (7) := Flag (S);
            elsif Pattern = 0 then
               Valid := False;
            end if;
         end if;

         for B in 0 .. Blocks - 1 loop
            exit when not Valid;
            if Coded (B) then
               Data (B) := [others => 0];
               if Kind.Intra then
                  Read_DC (B);
                  exit when not Valid;
               end if;
               if Header.Kind /= DC_Only then
                  declare
                     Matrix : constant Matrix_Number :=
                       (if Kind.Intra then 0 else 1) + (if B >= 4 and then Item.Half_Chroma then 2 else 0);
                  begin
                     if Kind.Intra and then Header.Other_Coefficients then
                        Read_Coefficients
                          (S, Header, One_Table, True, Setup.Matrices (Matrix), Scale, Data (B), Valid);
                     else
                        Read_Coefficients
                          (S, Header, Zero_Table, Kind.Intra, Setup.Matrices (Matrix), Scale, Data (B), Valid);
                     end if;
                  end;
               end if;
            end if;
         end loop;
         if Header.Kind = DC_Only then
            Valid := Valid and then Flag (S);
         end if;
         if Valid and then not S.Overrun then
            Mark (Place);
            if not Kind.Intra then
               Write_Prediction (Place);
            end if;
            if Valid then
               Write_Blocks (Place, Kind.Intra, Field_DCT);
            end if;
         end if;
      end Read_Macroblock;

   begin
      Valid := First_Row < Coded_Rows (Item, Setup);
      if Setup.Tall and then Header.Extended then
         Skip (S, 3);
      end if;
      Read_Scale;
      while Flag (S) loop
         Skip (S, 8);
      end loop;
      while Valid loop
         Increment := 0;
         loop
            declare
               Step : constant Natural := Look_Up (S, Address_Lookup, Address_Bits, Valid);
            begin
               exit when not Valid;
               if Step = Address_Escape then
                  Increment := Increment + 33;
               elsif Step = Address_Stuffing then
                  Valid := not Header.Extended;
               else
                  Increment := Increment + Step;
                  exit;
               end if;
               Valid := Valid and then not S.Overrun and then Increment < Total;
               exit when not Valid;
            end;
         end loop;
         exit when not Valid;
         --  Index is the macroblock after the last one decoded.
         if Index + Increment > Total
           or else (Header.Extended and then Index + Increment > (First_Row + 1) * Item.Columns)
         then
            Valid := False;
            exit;
         end if;
         if Increment > 1 and then not First then
            Skip_Macroblocks (Index, Increment - 1);
            exit when not Valid;
         end if;
         First := False;
         Index := Index + Increment - 1;
         Read_Macroblock (Index);
         Index := Index + 1;
         if S.Overrun then
            Valid := False;
         end if;
         exit when not Valid or else Peek (S, 23) = 0;
      end loop;
   end Decode_Slice;

end Videolib.Internal.Codecs.MPEG2_Pictures;

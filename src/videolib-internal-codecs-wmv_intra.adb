with Interfaces;
with Videolib.Internal.Codecs.MPEG4_Tables;
with Videolib.Internal.Codecs.MS_Tables;
with Videolib.Internal.Codecs.WMV_Samples;
with Videolib.Internal.Codecs.WMV_Tables;

package body Videolib.Internal.Codecs.WMV_Intra is

   use Interfaces;
   use MPEG4_Bits;
   use MPEG4_Samples;
   use MPEG4_Tables;
   use MS_Tables;
   use WMV_Samples;
   use WMV_Tables;

   subtype Pixel is Integer range 0 .. 255;

   function Clip (Value : Integer) return Unsigned_8 is (Unsigned_8 (Integer'Max (0, Integer'Min (255, Value))));

   ---------------------------------------------------------------------------------------------------------------
   --  Prediction.

   --  The samples around a block: the second column and the first column to its left, both from the bottom to the top,
   --  the corner, the row above, how that goes on to the right, and the row above that one.
   subtype Edge_Place is Natural range 0 .. 40;
   type Edge_List is array (Edge_Place) of Pixel;
   Second_Left : constant := 0;
   First_Left  : constant := 8;
   Corner      : constant := 16;
   Above       : constant := 17;
   Right_Above : constant := 25;
   Second_Row  : constant := 33;

   --  0 mixes both sides by distance; 1 to 3 lead from the upper right; 4 goes straight down and 8 to the right;
   --  5 to 7 lead from the upper left and 9 from the lower left; 10 and 11 mix both sides by column and by row.
   subtype Direction is Natural range 0 .. 11;

   type Weight_Table is array (Natural range 0 .. 7, Natural range 0 .. 7) of Natural range 0 .. 2_000;

   --  How much the row above and the column to the left count for the samples of a block, by rows.
   From_Above : constant Weight_Table :=
     [[640, 669, 708, 748, 792, 760, 808, 772], [480, 537, 598, 661, 719, 707, 768, 745],
      [354, 416, 488, 564, 634, 642, 716, 706], [257, 316, 388, 469, 543, 571, 655, 660],
      [198, 250, 317, 395, 469, 507, 597, 616], [161, 206, 266, 340, 411, 455, 548, 576],
      [122, 159, 211, 276, 341, 389, 483, 520], [110, 144, 193, 254, 317, 366, 458, 499]];
   From_Left  : constant Weight_Table :=
     [[640, 480, 354, 257, 198, 143, 101, 72], [669, 537, 416, 316, 250, 185, 134, 97],
      [708, 598, 488, 388, 317, 241, 179, 132], [748, 661, 564, 469, 395, 311, 238, 180],
      [792, 719, 634, 543, 469, 380, 299, 231], [855, 788, 710, 623, 548, 455, 366, 288],
      [972, 914, 842, 758, 682, 584, 483, 390], [1_172, 1_107, 1_028, 932, 846, 731, 611, 499]];

   type Side_Sums is array (Natural range 0 .. 7) of Natural;

   --  The sums over a side for each place along it: every second step away halves what a sample counts.
   function Sums (Edge : Edge_List; Up : Boolean) return Side_Sums is
      Even, Odd : Side_Sums := [others => 0];

      procedure Add (Value : Pixel; Position, Place : Natural) is
         Distance : constant Natural := abs (Position - Place);
         Part     : constant Natural := 16 * Value / 2 ** (Distance / 2);
      begin
         if Distance mod 2 = 0 then
            Even (Place) := Even (Place) + Part;
         else
            Odd (Place) := Odd (Place) + Part;
         end if;
      end Add;
   begin
      for I in 0 .. 7 loop
         for J in 0 .. 7 loop
            Add (Edge (if Up then Above + I else First_Left + 7 - I), I, J);
         end loop;
      end loop;
      if Up then
         for I in 8 .. 11 loop
            for J in (if I < 10 then 5 else 7) .. 7 loop
               Add (Edge (Above + I), I, J);
            end loop;
         end loop;
      end if;
      return [for J in 0 .. 7 => Even (J) + (Odd (J) * 181 + 128) / 256];
   end Sums;

   procedure Predict (Edge : Edge_List; Way : Direction; Plane : in out Pixel_Array; First, Stride : Natural) is
      Top, Side : Side_Sums := [others => 0];

      function Sample (X, Y : Natural) return Natural is
        (case Way is
            when 0  => (Top (X) * From_Above (Y, X) + Side (Y) * From_Left (Y, X) + 16#8000#) / 2 ** 16,
            when 1  => Edge (Above + Natural'Min (2 * Y + X + 2, 15)),
            when 2  => Edge (Above + 1 + Y + X),
            when 3  => Edge (Above + (Y + 1) / 2 + X),
            when 4  => (Edge (Above + X) + Edge (Second_Row + X) + 1) / 2,
            when 5  => (if 2 * X < Y then Edge (First_Left + 9 + 2 * X - Y) else Edge (Above + X - (Y + 1) / 2)),
            when 6  => Edge (Corner - Y + X),
            when 7  => (if X > 2 * Y then (Edge (Corner - 1 + X - 2 * Y) + Edge (Corner + X - 2 * Y) + 1) / 2
                        else Edge (First_Left + 8 - Y + X / 2)),
            when 8  => (Edge (Second_Left + 7 - Y) + Edge (First_Left + 7 - Y) + 1) / 2,
            when 9  => Edge (First_Left + 6 - Natural'Min (X + Y, 6)),
            when 10 => (Edge (First_Left + 7 - Y) * (8 - X) + Edge (Above + X) * X + 4) / 8,
            when 11 => (Edge (First_Left + 7 - Y) * Y + Edge (Above + X) * (8 - Y) + 4) / 8);
   begin
      if Way = 0 then
         Top := Sums (Edge, Up => True);
         Side := Sums (Edge, Up => False);
      end if;
      for Y in 0 .. 7 loop
         for X in 0 .. 7 loop
            Plane (First + Y * Stride + X) := Clip (Sample (X, Y));
         end loop;
      end loop;
   end Predict;

   procedure Paint (Value : Unsigned_8; Plane : in out Pixel_Array; First, Stride : Natural) is
   begin
      for Y in 0 .. 7 loop
         Plane (First + Y * Stride .. First + Y * Stride + 7) := [others => Value];
      end loop;
   end Paint;

   --  Where a block lies in its plane.
   type Position is record
      Leftmost, Topmost, Rightmost : Boolean := False;
   end record;

   --  Collect the samples around a block. Range_Of is how far they lie apart, and Sum what they add up to.
   procedure Collect
     (Plane         : Pixel_Array;
      First, Stride : Natural;
      At_Edge       : Position;
      Edge          : out Edge_List;
      Range_Of, Sum : out Natural)
   is
      Low  : Integer := 256;
      High : Integer := -1;

      procedure Count (Value : Pixel) is
      begin
         Sum := Sum + Value;
         Low := Integer'Min (Low, Value);
         High := Integer'Max (High, Value);
      end Count;
   begin
      Edge := [others => 128];
      Sum := 0;
      if At_Edge.Leftmost and then At_Edge.Topmost then
         Sum := 128 * 19;
         Range_Of := 0;
         return;
      end if;
      if not At_Edge.Leftmost then
         for Y in 0 .. 7 loop
            Edge (Second_Left + 7 - Y) := Pixel (Plane (First + Y * Stride - 2));
            Edge (First_Left + 7 - Y) := Pixel (Plane (First + Y * Stride - 1));
            Count (Edge (First_Left + 7 - Y));
         end loop;
      end if;
      if not At_Edge.Topmost then
         for X in 0 .. 7 loop
            Edge (Above + X) := Pixel (Plane (First - Stride + X));
            Count (Edge (Above + X));
            Edge (Second_Row + X) := Pixel (Plane (First - 2 * Stride + X));
         end loop;
         for X in 8 .. 15 loop
            Edge (Above + X) :=
              (if At_Edge.Rightmost then Edge (Above + 7) else Pixel (Plane (First - Stride + X)));
         end loop;
      end if;
      if At_Edge.Leftmost or else At_Edge.Topmost then
         declare
            Mean : constant Pixel := (Sum + 4) / 8;
         begin
            if At_Edge.Leftmost then
               Edge (Second_Left .. Corner) := [others => Mean];
            else
               Edge (Corner .. Edge'Last) := [others => Mean];
            end if;
            Sum := Sum + 9 * Mean;
         end;
      else
         Edge (Corner) := Pixel (Plane (First - Stride - 1));
         Sum := Sum + Edge (Corner);
      end if;
      Range_Of := High - Low;
      Sum := Sum + Edge (Right_Above) + Edge (Right_Above + 1);
   end Collect;

   ---------------------------------------------------------------------------------------------------------------
   --  Smoothing.

   --  Smooth eight samples along an edge; At_Sample is the first one after it.
   procedure Filter_Edge (Plane : in out Pixel_Array; At_Sample : Natural; Across, Along : Positive; Q : Positive) is
      Close : constant Positive := (Q + 10) / 8;

      procedure Filter_Line (Start : Natural) is
         --  Five samples on either side.
         P : constant array (Natural range 0 .. 9) of Pixel :=
           [for K in 0 .. 9 => Pixel (Plane (Start + K * Across - 5 * Across))];

         function Alike (K : Natural) return Natural is (Boolean'Pos (abs (P (K) - P (K + 1)) <= Close));

         function Step (K : Natural) return Integer is
           (Integer (Shift_Right_Arithmetic (Term (2 * P (K) - 5 * P (K + 1) + 5 * P (K + 2) - 2 * P (K + 3) + 4), 3)));

         Score       : Natural := Alike (1) + Alike (2) + Alike (3) + Alike (4);
         Lower, Upper : Pixel := P (1);
      begin
         if Score > 0 then
            Score := Score + Alike (5) + Alike (6) + Alike (7) + Alike (8) + Alike (0);
            if Score >= 6 then
               for K in 2 .. 8 loop
                  Lower := Integer'Min (Lower, P (K));
                  Upper := Integer'Max (Upper, P (K));
               end loop;
               if Upper - Lower < 2 * Q then
                  Plane (Start - 2 * Across) := Unsigned_8 ((4 * P (2) + 3 * P (3) + P (7) + 4) / 8);
                  Plane (Start - Across) := Unsigned_8 ((3 * P (2) + 3 * P (4) + 2 * P (7) + 4) / 8);
                  Plane (Start) := Unsigned_8 ((2 * P (2) + 3 * P (5) + 3 * P (7) + 4) / 8);
                  Plane (Start + Across) := Unsigned_8 ((P (2) + 3 * P (6) + 4 * P (7) + 4) / 8);
                  return;
               end if;
            end if;
         end if;
         declare
            Middle : constant Integer := Step (3);
            Jump   : constant Integer := P (4) - P (5);
            Size   : Integer;
         begin
            if abs Middle < Q then
               Size := abs Middle - Integer'Min (abs Step (1), abs Step (5));
               if Size > 0 and then (Jump < 0) /= (Middle < 0) then
                  Size := Integer'Min (5 * Size / 8, abs Jump / 2);
                  Size := (if Jump < 0 then -Size else Size);
                  Plane (Start - Across) := Clip (P (4) - Size);
                  Plane (Start) := Clip (P (5) + Size);
               end if;
            end if;
         end;
      end Filter_Line;
   begin
      for K in 0 .. 7 loop
         Filter_Line (At_Sample + K * Along);
      end loop;
   end Filter_Edge;

   ---------------------------------------------------------------------------------------------------------------
   --  Codes.

   --  One level and the number of zeros before it, which take Bits more bits: those say the run or the level.
   type Long_Run is record
      Bits     : Positive range 1 .. 5;
      Is_Run   : Boolean;
      Run      : Natural range 0 .. 63;
      Level    : Natural range 0 .. 31;
   end record;
   Long_Runs : constant array (Natural range 46 .. 72) of Long_Run :=
     [(3, True, 16, 0), (3, True, 24, 0), (2, True, 4, 1), (3, True, 8, 1), (5, True, 32, 0), (4, True, 16, 1),
      (2, False, 0, 4), (2, False, 0, 8), (2, False, 0, 12), (3, False, 0, 16), (3, False, 0, 24), (2, False, 1, 3),
      (3, False, 1, 7), (2, True, 16, 0), (2, True, 20, 0), (2, True, 24, 0), (2, True, 28, 0), (4, True, 32, 0),
      (4, True, 48, 0), (2, True, 4, 1), (3, True, 8, 1), (4, True, 16, 1), (2, False, 0, 4), (3, False, 0, 8),
      (4, False, 0, 16), (2, False, 1, 3), (3, False, 1, 7)];

   type Small_List is array (Natural range 0 .. 31) of Natural range 0 .. 10;
   Mixed_Runs   : constant Small_List :=
     [2, 3, 3, 5, 2, 4, 4, 6, 2, 5, 3, 7, 2, 6, 4, 8, 2, 7, 3, 5, 2, 8, 4, 6, 2, 9, 3, 7, 2, 10, 4, 8];
   Mixed_Levels : constant Small_List :=
     [2, 2, 3, 3, 3, 2, 3, 3, 4, 2, 4, 3, 5, 2, 4, 3, 6, 2, 5, 4, 7, 2, 5, 4, 8, 2, 6, 4, 9, 2, 6, 4];

   --  The first value of each class of DC values.
   DC_Values : constant array (Natural range 0 .. 16) of Natural :=
     [0, 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193];

   --  By place in the scan, in 256ths.
   Weights : constant array (Block_Position) of Positive :=
     [256, 256, 256, 256, 256, 256, 259, 262, 265, 269, 272, 275, 278, 282, 285, 288, 292, 295, 299, 303, 306, 310,
      314, 317, 321, 325, 329, 333, 337, 341, 345, 349, 353, 358, 362, 366, 371, 375, 379, 384, 389, 393, 398, 403,
      408, 413, 417, 422, 428, 433, 438, 443, 448, 454, 459, 465, 470, 476, 482, 488, 493, 499, 505, 511];

   ---------------------------------------------------------------------------------------------------------------

   procedure Decode
     (S             : in out MPEG4_Bits.Bit_Source;
      Luma          : in out MPEG4_Samples.Pixel_Array;
      Blue, Red     : in out MPEG4_Samples.Pixel_Array;
      Columns, Rows : Positive;
      Double        : Positive;
      Offset        : Natural;
      Smooth        : Boolean;
      Valid         : out Boolean)
   is
      Q      : constant Positive := Double / 2;
      Fine   : constant Boolean := Q < 13;
      Q_Side : constant Positive := (if Q < 5 then Q else Q + (Q + 3) / 8);
      Weighted : constant Boolean := Flag (S);

      --  Lists of codes are chosen when they are first needed. No choice is -1.
      type Choices is array (Natural range <>) of Integer range -1 .. 7;
      Direction_Choice : Integer range -1 .. 3 := -1;
      Value_Choice     : Choices (0 .. 2) := [others => -1];
      Run_Choice       : Choices (0 .. 3) := [others => -1];

      --  What is remembered of the blocks to the left and above: their numbers of coefficients, at most those that
      --  matter, and whether their direction was straight down or to the right.
      type Course is (Other, Down, Right);
      type Block_Note is record
         Count : Natural range 0 .. 64 := 0;
         Way   : Course := Other;
      end record;
      type Note_Rows is array (Natural range <>, Natural range <>) of Block_Note;
      Notes : Note_Rows (0 .. 1, 0 .. 2 * Columns - 1);

      procedure Choose (Choice : in out Integer; Bits : Positive) is
      begin
         if Choice < 0 then
            Choice := Read (S, Bits);
         end if;
      end Choose;

      function Read_Direction return Direction is
         Symbol : Natural;
      begin
         Choose (Direction_Choice, (if Fine then 2 else 1));
         if Fine then
            Read_Code (S, Fine_Direction_Books (Direction_Choice), Symbol, Valid);
         else
            Read_Code (S, Coarse_Direction_Books (Direction_Choice), Symbol, Valid);
         end if;
         return Symbol;
      end Read_Direction;

      --  A DC value, and whether it is the only one.
      procedure Read_Value (Kind : Natural; Value : out Integer; Alone : out Boolean) is
         Symbol, Extra : Natural;
      begin
         Choose (Value_Choice (Kind), 3);
         Read_Code (S, Value_Books (Value_Choice (Kind) + (if Fine then 8 else 0)), Symbol, Valid);
         Alone := Symbol > 16;
         Symbol := Symbol mod 17;
         Value := 0;
         if Symbol > 0 then
            Extra := Read (S, (if Symbol < 3 then 1 else (Symbol + 1) / 2 - 1));
            Value := DC_Values (Symbol) + Extra / 2;
            if Extra mod 2 = 1 then
               Value := -Value;
            end if;
         end if;
      end Read_Value;

      --  Kind is 0 or 1 for blocks after a smooth or a chroma prediction, 2 and 3 for the others.
      procedure Read_Run (Kind : Natural; Run, Level : out Natural; Last : out Boolean) is
         Symbol, Extra : Natural;
      begin
         Choose (Run_Choice (Kind), 3);
         Read_Code
           (S, Run_Books ((if Fine then 16 else 0) + (if Kind > 1 then 8 else 0) + Run_Choice (Kind)), Symbol, Valid);
         case Symbol is
            when 0 .. 45 =>
               Last := Symbol > 22;
               Symbol := Symbol mod 23;
               case Symbol is
                  when 0 .. 15  => Run := Symbol; Level := 0;
                  when 16 .. 19 => Run := Symbol - 16; Level := 1;
                  when 20 .. 21 => Run := Symbol - 20; Level := 2;
                  when others   => Run := 0; Level := 3;
               end case;
            when 46 .. 72 =>
               declare
                  Item : constant Long_Run := Long_Runs (Symbol);
               begin
                  Extra := Read (S, Item.Bits);
                  Run := Item.Run + (if Item.Is_Run then Extra else 0);
                  Level := Item.Level + (if Item.Is_Run then 0 else Extra);
                  Last := Symbol > 58;
               end;
            when 73 | 74 =>
               Extra := Read (S, 5);
               Run := Mixed_Runs (Extra);
               Level := Mixed_Levels (Extra);
               Last := Symbol = 74;
            when others =>
               Level := Read (S, (if Symbol = 75 then 4 else 7));
               Run := Read (S, 6);
               Last := Flag (S);
         end case;
      end Read_Run;

      --  Take from the coefficients what the slope of the prediction has already brought.
      procedure Compensate (Block : in out Difference_Block; Way : Direction; DC : Integer) is
         procedure Change (Column, Row : Natural; Factor : Integer) is
            Part : constant Integer :=
              Integer (Shift_Right_Arithmetic (Term (abs Factor * DC + 16#8000#), 16));
            Item : Difference renames Block (8 * Row + Column);
         begin
            Item := Term'Max (Difference'First,
                              Term'Min (Difference'Last, Item + Term (if Factor < 0 then -Part else Part)));
         end Change;

         procedure Change_Both (A, B : Natural; Factor : Integer) is
         begin
            Change (A, B, Factor);
            Change (B, A, Factor);
         end Change_Both;
      begin
         case Way is
            when 0 | 5 | 6 | 7 =>
               Change_Both (1, 0, -3_811);
               Change_Both (2, 0, -487);
               Change_Both (3, 0, -506);
               Change_Both (4, 0, -135);
               Change_Both (2, 1, 135);
               Change_Both (3, 1, 135);
               Change_Both (5, 0, -173);
               Change_Both (6, 0, -61);
               Change_Both (5, 1, 61);
               Change_Both (7, 0, -42);
               Change_Both (4, 1, 42);
               Change (4, 4, 42);
               Change (1, 1, 1_084);
            when 3 | 4 | 11 =>
               Change (0, 1, -6_269);
               Change (0, 3, -708);
               Change (0, 5, -172);
               Change (0, 7, -73);
            when 8 | 9 | 10 =>
               Change (1, 0, -6_269);
               Change (3, 0, -708);
               Change (5, 0, -172);
               Change (7, 0, -73);
            when 1 | 2 =>
               null;
         end case;
      end Compensate;

      --  Decode a block. Ahead is the direction to expect, and Expected the number of coefficients of a luma block.
      procedure Decode_Block
        (Plane         : in out Pixel_Array;
         First, Stride : Natural;
         Place         : Position;
         Chroma        : Boolean;
         Expected      : Natural;
         Ahead         : Course;
         Note          : out Block_Note)
      is
         Step      : constant Positive := (if Chroma then Q_Side else Q);
         Edge      : Edge_List;
         Spread    : Natural;
         Sum       : Natural;
         Way       : Direction;
         Symbol    : Direction := 0;
         Flat      : Boolean := False;
         Flat_Value : Natural := 0;
         Painted   : Boolean := False;
         Value     : Integer;
         Alone     : Boolean;
         Bare      : Boolean;
         Block     : Difference_Block := [others => 0];
         Result    : Difference_Block;
         Count     : Natural := 0;
      begin
         Note := (others => <>);
         Collect (Plane, First, Stride, Place, Edge, Spread, Sum);
         if Spread < 3 then
            Flat := True;
            Flat_Value := (Sum + 9) * 6_899 / 2 ** 17;
         end if;
         if Chroma then
            Way := (if Spread < Step or else Spread < 3 then 0
                    else (case Ahead is when Other => 0, when Down => 4, when Right => 8));
         elsif Spread < 2 * Q then
            --  Expected directions count in a picture's smooth parts only as mixtures.
            if Spread < Q or else Spread < 3 or else Place.Leftmost or else Place.Topmost then
               Way := 0;
            else
               Way := (case Ahead is when Other => 0, when Down => 11, when Right => 10);
            end if;
         else
            declare
               type Ranking is array (Direction) of Direction;
               Rankings : constant array (Course) of Ranking :=
                 [Other => [0, 8, 4, 10, 11, 2, 6, 9, 1, 3, 5, 7],
                  Down  => [4, 0, 8, 11, 10, 3, 5, 2, 6, 9, 1, 7],
                  Right => [8, 0, 4, 10, 11, 1, 7, 2, 6, 9, 3, 5]];
            begin
               Symbol := Read_Direction;
               if not Valid then
                  return;
               end if;
               Way := Rankings (if Spread < 3 then Other else Ahead) (Symbol);
            end;
         end if;

         Read_Value ((if Chroma then 2 elsif Expected > 0 then 1 else 0), Value, Alone);
         if not Valid then
            return;
         end if;
         Bare := Alone and then Value = 0;
         if Alone then
            if Flat and then Value in -1 .. 1 then
               declare
                  Inverse : constant Positive := (2 ** 16 + Step / 2) / Step;
               begin
                  Value := Value + (Flat_Value * Inverse + 2 ** 12) / 2 ** 13;
                  Paint (Clip (Integer (Shift_Right_Arithmetic (Term (Value * Step + 4), 3))), Plane, First, Stride);
                  Painted := True;
                  Bare := False;
               end;
            end if;
         else
            declare
               Scan     : constant Scan_Table :=
                 (case Way is
                     when 0 | 2 | 6 | 9  => Inter_Scan,
                     when 3 | 4 | 5 | 10 => Across_Scan,
                     when 1 | 7 | 8 | 11 => Down_Scan);
               Change   : constant Natural := (if not Chroma and then Symbol <= 4 and then Expected > 1 then Expected
                                               else 64);
               Kind     : Natural :=
                 (if Chroma then 1 elsif Symbol > 4 then 0 elsif Expected > 1 then 2 else 3);
               Weigh    : constant Boolean := Weighted and then (Chroma or else Symbol >= 3);
               At_Place : Natural := 0;
               Run      : Natural;
               Level    : Integer;
               Last     : Boolean := False;
            begin
               while not Last loop
                  Count := Count + 1;
                  if Count >= Change then
                     Kind := 3;
                  end if;
                  Read_Run (Kind, Run, Level, Last);
                  At_Place := At_Place + Run + 1;
                  if not Valid or else S.Overrun or else At_Place > 63 then
                     Valid := False;
                     return;
                  end if;
                  Level := (Level + 1) * Double + Offset;
                  if Flag (S) then
                     Level := -Level;
                  end if;
                  if Weigh then
                     Level := Integer (Shift_Right_Arithmetic (Term (Level * Weights (At_Place)), 8));
                  end if;
                  Block (Scan (At_Place)) :=
                    Term (Integer'Max (Integer (Difference'First), Integer'Min (Integer (Difference'Last), Level)));
               end loop;
            end;
         end if;

         if not Painted then
            Value := Value * Step;
            Block (0) :=
              Term (Integer'Max (Integer (Difference'First), Integer'Min (Integer (Difference'Last), Value)));
            if abs Value > Step and then not (Place.Leftmost and then Place.Topmost) then
               Compensate (Block, Way, Value);
            end if;
            if Flat then
               Paint (Unsigned_8 (Flat_Value), Plane, First, Stride);
            else
               Predict (Edge, Way, Plane, First, Stride);
            end if;
            if not Bare then
               Transform_Eight (Block, Result);
               Add_Part (Result, 8, 8, Plane, First, Stride);
            end if;
         end if;
         Note := (Count, (case Way is when 4 => Down, when 8 => Right, when others => Other));

         if Smooth then
            if not Place.Topmost and then not (Bare and then Way in 0 | 4) then
               Filter_Edge (Plane, First, Across => Stride, Along => 1, Q => Q);
            end if;
            if not Place.Leftmost and then not (Bare and then Way in 0 | 8) then
               Filter_Edge (Plane, First, Across => 1, Along => Stride, Q => Q);
            end if;
         end if;
      end Decode_Block;

      --  What the blocks around lead to expect of the luma block in a column and row.
      procedure Look_Around (Column, Row : Natural; Expected : out Natural; Ahead : out Course) is
         Here : constant Natural := Row mod 2;
         A, B, C : Block_Note;
      begin
         if Column = 0 and then Row = 0 then
            Expected := 16;
            Ahead := Other;
         elsif Column = 0 then
            Expected := Notes (1 - Here, 0).Count;
            Ahead := Down;
         elsif Row = 0 then
            Expected := Notes (Here, Column - 1).Count;
            Ahead := Right;
         else
            A := Notes (Here, Column - 1);
            B := Notes (1 - Here, Column);
            C := Notes (1 - Here, Column - 1);
            Expected := Natural'Min (A.Count, B.Count);
            --  Not a rule one would expect, but it is the format's.
            if (Unsigned_32 (Column) and Unsigned_32 (Row)) /= 0 then
               Expected := Natural'Min (Expected, C.Count);
            end if;
            if A.Way = Right then
               Ahead := Right;
            elsif B.Way = Other or else (B.Way = Right and then A.Way = Other) then
               Ahead := Other;
            elsif B.Way = Down then
               Ahead := Down;
            elsif Q > 12 then
               Ahead := Right;
            else
               Ahead := (case C.Way is when Other => Other, when Down => Right, when Right => Down);
            end if;
         end if;
      end Look_Around;

      Luma_Stride : constant Positive := 16 * Columns;
      Side_Stride : constant Positive := 8 * Columns;
      Expected    : Natural;
      Ahead       : Course;
      Unused      : Block_Note;
   begin
      Valid := True;
      for Row in 0 .. 2 * Rows - 1 loop
         for Column in 0 .. 2 * Columns - 1 loop
            Look_Around (Column, Row, Expected, Ahead);
            Decode_Block
              (Luma, 8 * (Row * Luma_Stride + Column), Luma_Stride,
               (Leftmost => Column = 0, Topmost => Row = 0, Rightmost => Column = 2 * Columns - 1),
               False, Expected, Ahead, Notes (Row mod 2, Column));
            if Column mod 2 = 1 and then Row mod 2 = 1 and then Valid then
               declare
                  First : constant Natural := 8 * (Row / 2 * Side_Stride + Column / 2);
                  Place : constant Position :=
                    (Leftmost => Column = 1, Topmost => Row = 1, Rightmost => Column = 2 * Columns - 1);
               begin
                  --  Chroma follows the third luma block, or the edge of the picture.
                  Ahead :=
                    (if Column = 1 and then Row > 1 then Down
                     elsif Row = 1 then Right
                     else Notes (0, Column - 1).Way);
                  Decode_Block (Blue, First, Side_Stride, Place, True, 0, Ahead, Unused);
                  if Valid then
                     Decode_Block (Red, First, Side_Stride, Place, True, 0, Ahead, Unused);
                  end if;
               end;
            end if;
            if not Valid then
               return;
            end if;
         end loop;
      end loop;
   end Decode;

end Videolib.Internal.Codecs.WMV_Intra;

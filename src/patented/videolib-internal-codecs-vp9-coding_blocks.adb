with Ada.Numerics.Elementary_Functions;

package body Videolib.Internal.Codecs.VP9.Coding_Blocks is

   use Interfaces;
   use VP9_Transforms;

   procedure Subtract
     (Source     : Pixel_Array;
      At_S       : Natural;
      Stride_S   : Positive;
      Prediction : Pixel_Array;
      At_P       : Natural;
      Stride_P   : Positive;
      Tx         : Tx_Range;
      Result     : in out Residual_Block)
   is
      Size : constant Positive := 4 * 2 ** Tx;
      subtype Run is Pixel_Array (0 .. 3);
      subtype Part is Residual (0 .. 3);
   begin
      for Row in 0 .. Size - 1 loop
         for K in 0 .. Size / 4 - 1 loop
            declare
               S : constant Natural := At_S + Row * Stride_S + 4 * K;
               P : constant Natural := At_P + Row * Stride_P + 4 * K;
               A : constant Run := Source (S .. S + 3);
               B : constant Run := Prediction (P .. P + 3);
               R : Part;
            begin
               for I in Run'Range loop
                  R (I) := Float (Integer_32 (A (I)) - Integer_32 (B (I)));
               end loop;
               Result (Row * Size + 4 * K .. Row * Size + 4 * K + 3) := R;
            end;
         end loop;
      end loop;
   end Subtract;

   ---------------------------------------------------------------------------------------------------------------
   --  Transforms: each pass transforms the columns, with rows as vectors, and transposes. The even coefficients of a
   --  DCT are the DCT of half the size of the sums of samples opposite each other, the odd ones come from a matrix.

   type Matrix is array (Natural range <>, Natural range <>) of Float;

   function Cosines (Size : Positive) return Matrix is
      use Ada.Numerics.Elementary_Functions;
      Scale : constant Float := Sqrt (2.0 / Float (Size));
   begin
      return
        [for K in 0 .. Size - 1 =>
           [for N in 0 .. Size - 1 =>
              (if K = 0 then Scale * Sqrt (0.5)
               else Scale * Cos (Ada.Numerics.Pi * Float ((2 * N + 1) * K) / Float (2 * Size)))]];
   end Cosines;

   function Sines (Size : Positive) return Matrix is
      use Ada.Numerics.Elementary_Functions;
   begin
      if Size = 4 then
         return
           [for K in 0 .. 3 =>
              [for N in 0 .. 3 =>
                 2.0 / 3.0 * Sin (Ada.Numerics.Pi * Float ((N + 1) * (2 * K + 1)) / 9.0)]];
      end if;
      return
        [for K in 0 .. Size - 1 =>
           [for N in 0 .. Size - 1 =>
              Sqrt (2.0 / Float (Size))
              * Sin (Ada.Numerics.Pi * Float ((2 * N + 1) * (2 * K + 1)) / Float (4 * Size))]];
   end Sines;

   generic
      Size : Positive;
   package Transforms is
      procedure Run (Block : in out Residual_Block; Kind : Transform_Type; Scale : Float);
   end Transforms;

   package body Transforms is

      subtype Line is Residual (0 .. Size - 1);
      type Lines is array (0 .. Size - 1) of Line;

      C : constant Matrix (0 .. Size - 1, 0 .. Size - 1) := Cosines (Size);
      S : constant Matrix (0 .. Size - 1, 0 .. Size - 1) := Sines (Size);

      Log_Size : constant Positive := (case Size is when 4 => 2, when 8 => 3, when 16 => 4, when others => 5);

      --  To := To + By * From.
      procedure Add_Scaled (To : in out Line; From : Line; By : Float) with Inline;
      procedure Add_Scaled (To : in out Line; From : Line; By : Float) is
      begin
         for I in Line'Range loop
            To (I) := To (I) + By * From (I);
         end loop;
      end Add_Scaled;

      --  The transform of Count values is one of Count / 2 sums and one of as many differences, each difference
      --  times twice a cosine: the first gives the even coefficients, and the second the sums of neighbouring odd
      --  ones (B. G. Lee, 1984). Coefficient K ends in line Place (K), whose number is that of K with its bits in
      --  the reverse order.
      type Place_List is array (0 .. Size - 1) of Natural;
      type Factor_List is array (0 .. Size - 1) of Float;       --  for Count from Count / 2 to Count - 1

      function Places return Place_List is
         Rest : Natural;
      begin
         return Result : Place_List := [others => 0] do
            for K in Result'Range loop
               Rest := K;
               for Bit in 1 .. Log_Size loop
                  Result (K) := 2 * Result (K) + Rest mod 2;
                  Rest := Rest / 2;
               end loop;
            end loop;
         end return;
      end Places;

      function Factors return Factor_List is
         Half : Positive := 1;
      begin
         return Result : Factor_List := [others => 0.0] do
            while Half < Size loop
               for N in 0 .. Half - 1 loop
                  Result (Half + N) := 2.0 * Ada.Numerics.Elementary_Functions.Cos
                    (Ada.Numerics.Pi * Float (2 * N + 1) / Float (4 * Half));
               end loop;
               Half := 2 * Half;
            end loop;
         end return;
      end Factors;

      Place  : constant Place_List := Places;
      Factor : constant Factor_List := Factors;

      procedure Cosine (X : in out Lines) is
         Half : Positive := Size / 2;
         Work : Lines;
      begin
         loop
            for Part in 0 .. Size / (2 * Half) - 1 loop
               for N in 0 .. Half - 1 loop
                  declare
                     First  : constant Natural := 2 * Half * Part;
                     A      : constant Line := X (First + N);
                     B      : constant Line := X (First + 2 * Half - 1 - N);
                     By     : constant Float := Factor (Half + N);
                     Sum, Rest : Line;
                  begin
                     for I in Line'Range loop
                        Sum (I) := A (I) + B (I);
                     end loop;
                     for I in Line'Range loop
                        Rest (I) := By * (A (I) - B (I));
                     end loop;
                     Work (First + N) := Sum;
                     Work (First + Half + N) := Rest;
                  end;
               end loop;
            end loop;
            X := Work;
            exit when Half = 1;
            Half := Half / 2;
         end loop;
         while Half < Size loop
            --  Part by part: the odd coefficients of each from their sums.
            for Part in 0 .. Size / (2 * Half) - 1 loop
               declare
                  First : constant Natural := 2 * Half * Part + Half;
                  Known : Line := X (First);
               begin
                  for I in Line'Range loop
                     Known (I) := 0.5 * Known (I);
                  end loop;
                  X (First) := Known;
                  for K in 1 .. Half - 1 loop
                     declare
                        Here : Line renames X (First + Place (K) * Half / Size);
                     begin
                        for I in Line'Range loop
                           Known (I) := Here (I) - Known (I);
                        end loop;
                        Here := Known;
                     end;
                  end loop;
               end;
            end loop;
            Half := 2 * Half;
         end loop;
         for K in Lines'Range loop
            declare
               From : constant Line := X (Place (K));
               Gain : constant Float :=
                 (if K = 0 then C (0, 0) else C (0, 0) * Ada.Numerics.Elementary_Functions.Sqrt (2.0));
            begin
               for I in Line'Range loop
                  Work (K) (I) := Gain * From (I);
               end loop;
            end;
         end loop;
         X := Work;
      end Cosine;

      procedure Sine (X : in out Lines) is
         Result : Lines;
      begin
         for K in Lines'Range loop
            declare
               Sum : Line := [others => 0.0];
            begin
               for N in Lines'Range loop
                  Add_Scaled (Sum, X (N), S (K, N));
               end loop;
               Result (K) := Sum;
            end;
         end loop;
         X := Result;
      end Sine;

      procedure Run (Block : in out Residual_Block; Kind : Transform_Type; Scale : Float) is
         X, Y : Lines;
      begin
         for Row in Lines'Range loop
            X (Row) := Block (Row * Size .. Row * Size + Size - 1);
         end loop;
         if Kind in ADST_DCT | ADST_ADST then
            Sine (X);
         else
            Cosine (X);
         end if;
         for Row in Lines'Range loop
            for Column in Line'Range loop
               Y (Column) (Row) := X (Row) (Column);
            end loop;
         end loop;
         if Kind in DCT_ADST | ADST_ADST then
            Sine (Y);
         else
            Cosine (Y);
         end if;
         for Row in Lines'Range loop
            for Column in Line'Range loop
               Block (Row * Size + Column) := Scale * Y (Column) (Row);
            end loop;
         end loop;
      end Run;
   end Transforms;

   package Transforms_4 is new Transforms (4);
   package Transforms_8 is new Transforms (8);
   package Transforms_16 is new Transforms (16);
   package Transforms_32 is new Transforms (32);

   procedure Forward (Block : in out Residual_Block; Tx : Tx_Range; Kind : Transform_Type) is
   begin
      case Tx is
         when 0 => Transforms_4.Run (Block, Kind, 8.0);
         when 1 => Transforms_8.Run (Block, Kind, 8.0);
         when 2 => Transforms_16.Run (Block, Kind, 8.0);
         when 3 => Transforms_32.Run (Block, Kind, 4.0);
      end case;
   end Forward;

   ---------------------------------------------------------------------------------------------------------------

   function Position_Of (Tx : Tx_Range; Kind : Transform_Type; Count : Natural) return Natural is
     (case Tx is
         when 0 => (case Kind is
                       when ADST_DCT => Row_Scan_4x4 (Count),
                       when DCT_ADST => Col_Scan_4x4 (Count),
                       when others   => Default_Scan_4x4 (Count)),
         when 1 => (case Kind is
                       when ADST_DCT => Row_Scan_8x8 (Count),
                       when DCT_ADST => Col_Scan_8x8 (Count),
                       when others   => Default_Scan_8x8 (Count)),
         when 2 => (case Kind is
                       when ADST_DCT => Row_Scan_16x16 (Count),
                       when DCT_ADST => Col_Scan_16x16 (Count),
                       when others   => Default_Scan_16x16 (Count)),
         when 3 => Default_Scan_32x32 (Count));

   function New_Scan (Tx : Tx_Range; Kind : Transform_Type) return not null Scan_Access is
      N      : constant Positive := 4 * 2 ** Tx;
      Result : Scan_Order;
      Row, Column, Above, Left : Natural;
   begin
      for Count in 0 .. N * N - 1 loop
         Result.Position (Count) := Unsigned_16 (Position_Of (Tx, Kind, Count));
         Row := Natural (Result.Position (Count)) / N;
         Column := Natural (Result.Position (Count)) mod N;
         Above := (if Row > 0 then (Row - 1) * N + Column else 0);
         Left := (if Column > 0 then Row * N + Column - 1 else 0);
         if Row > 0 and then Column > 0 then
            case Kind is
               when DCT_ADST => Left := Above;
               when ADST_DCT => Above := Left;
               when others   => null;
            end case;
         elsif Row > 0 then
            Left := Above;
         else
            Above := Left;
         end if;
         Result.First (Count) := Unsigned_16 (Above);
         Result.Second (Count) := Unsigned_16 (Left);
      end loop;
      return new Scan_Order'(Result);
   end New_Scan;

   type Scan_Table is array (Tx_Range, Transform_Type) of not null Scan_Access;
   Scans : constant Scan_Table := [for T in Tx_Range => [for K in Transform_Type => New_Scan (T, K)]];

   function Scan_Of (Tx : Tx_Range; Kind : Transform_Type) return not null Scan_Access is (Scans (Tx, Kind));

   function Pareto (Node : Natural; Value : Prob) return Prob is
      X : constant Natural := (Value - 1) / 2;
   begin
      return (if Value mod 2 = 1 then Pareto_Table (X, Node - 2)
              else (Pareto_Table (X, Node - 2) + Pareto_Table (X + 1, Node - 2)) / 2);
   end Pareto;

   --  The bits after a token, without the sign.
   function Extra_Cost (Magnitude : Natural) return Natural is
      T        : constant Token := Token_Of (Magnitude);
      Category : constant Natural := Extra_Bits (T, 0);
      Count    : constant Natural := Extra_Bits (T, 1);
      Rest     : constant Natural := Magnitude - Extra_Bits (T, 2);
      Sum      : Natural := 0;
   begin
      for K in 0 .. Count - 1 loop
         Sum := Sum + Bool_Writing.Cost ((Rest / 2 ** (Count - 1 - K)) mod 2, Cat_Probs (Category, K));
      end loop;
      return Sum;
   end Extra_Cost;

   --  With the sign, for magnitudes that are found often.
   type Magnitude_Costs is array (Natural range 0 .. 1_023) of Unsigned_16;
   Value_Costs : constant Magnitude_Costs :=
     [for K in Magnitude_Costs'Range => (if K = 0 then 0 else Unsigned_16 (256 + Extra_Cost (K)))];

   function Value_Cost (Magnitude : Natural) return Natural is
     (if Magnitude in Value_Costs'Range then Natural (Value_Costs (Magnitude)) else 256 + Extra_Cost (Magnitude))
     with Inline;

   procedure Set_Costs (P : Prob_Context; Costs : out Token_Costs) is
      use Bool_Writing;
      Sums : array (0 .. 11) of Natural;

      --  The leaves below a node of Token_Tree, as in Shared.Token_Tree.
      procedure Set (More, One, Two : Prob) is
         Q     : constant array (2 .. 9) of Prob := [for K in 2 .. 9 => Pareto (K, Two)];
         Nought : constant Natural := Cost (0, One);
         Some_1 : constant Natural := Cost (1, One);
         Low, High : Natural;
      begin
         Sums (11) := Cost (0, More);
         Sums (0) := Nought;
         Sums (1) := Some_1 + Cost (0, Two);
         Low := Some_1 + Cost (1, Two);
         High := Low + Cost (1, Q (2));
         Low := Low + Cost (0, Q (2));
         Sums (2) := Low + Cost (0, Q (3));
         Low := Low + Cost (1, Q (3));
         Sums (3) := Low + Cost (0, Q (4));
         Sums (4) := Low + Cost (1, Q (4));
         Low := High + Cost (0, Q (5));
         High := High + Cost (1, Q (5));
         Sums (5) := Low + Cost (0, Q (6));
         Sums (6) := Low + Cost (1, Q (6));
         Low := High + Cost (0, Q (7));
         High := High + Cost (1, Q (7));
         Sums (7) := Low + Cost (0, Q (8));
         Sums (8) := Low + Cost (1, Q (8));
         Sums (9) := High + Cost (0, Q (9));
         Sums (10) := High + Cost (1, Q (9));
      end Set;
      More : Natural;
   begin
      for Tx in Costs'Range (1) loop
         for Kind in Costs'Range (2) loop
            for Ref in Costs'Range (3) loop
               for Band in Costs'Range (4) loop
                  for Ctx in 0 .. (if Band = 0 then 2 else 5) loop
                     Set (P.Coef (Tx, Kind, Ref, Band, Ctx, 0), P.Coef (Tx, Kind, Ref, Band, Ctx, 1),
                          P.Coef (Tx, Kind, Ref, Band, Ctx, 2));
                     More := Cost (1, P.Coef (Tx, Kind, Ref, Band, Ctx, 0));
                     for T in 0 .. 11 loop
                        Costs (Tx, Kind, Ref, Band, Ctx, False, T) := Unsigned_16 (Sums (T));
                        Costs (Tx, Kind, Ref, Band, Ctx, True, T) :=
                          Unsigned_16 (if T = 11 then Sums (T) else Sums (T) + More);
                     end loop;
                  end loop;
                  for Ctx in (if Band = 0 then 3 else 6) .. 5 loop
                     for B in Boolean loop
                        for T in 0 .. 11 loop
                           Costs (Tx, Kind, Ref, Band, Ctx, B, T) := 0;
                        end loop;
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
   end Set_Costs;

   ---------------------------------------------------------------------------------------------------------------

   procedure Quantise
     (Block   : Residual_Block;
      Tx      : Tx_Range;
      Scan    : Scan_Order;
      Costs   : Token_Costs;
      Chroma  : Boolean;
      Inter   : Boolean;
      Start   : Natural;
      Q       : Quantiser;
      Levels  : in out Level_List;
      First   : Natural;
      Ending  : out Natural;
      Error   : out Float;
      Bits    : out Natural)
   is
      Count  : constant Positive := 16 * 4 ** Tx;
      Kind   : constant Natural := Boolean'Pos (Chroma);
      Ref    : constant Natural := Boolean'Pos (Inter);
      Share  : constant Float := (if Tx = 3 then 0.5 else 1.0);     --  of a step in the scale of Block
      Least  : constant Float := 0.5 * Share * Float (Q.AC);
      Step   : Float := Share * Float (Q.DC);
      Whole  : Integer := Q.DC;
      Total  : Float := 0.0;
      Last   : Integer := -1;
      Energy : array (0 .. Count - 1) of Unsigned_8 := [others => 0];
      Here   : Float;        --  what all up to now would cost if the block went on
      Ctx    : Natural := Start;
      Check  : Boolean := True;
      Best   : Float;
      Ends   : Natural := 0;
      Spent  : Natural := 0;       --  bits up to here
      At_Best : Natural;
   begin
      for K in 0 .. Count - 1 loop
         Total := Total + Block (K) * Block (K);
      end loop;
      for K in reverse 0 .. Count - 1 loop
         if abs Block (Natural (Scan.Position (K))) >= Least then
            Last := K;
            exit;
         end if;
      end loop;
      At_Best := Natural (Costs (Tx, Kind, Ref, 0, Start, True, 11));
      Best := Total + Q.Lambda * Float (At_Best);
      Here := Total;
      for K in 0 .. Last loop
         declare
            Position : constant Natural := Natural (Scan.Position (K));
            Value    : constant Float := abs Block (Position);
            Band     : constant Natural := Band_Of (Tx, K);
            Low, T   : Natural;
            Change, This : Float;
            Cost, Chosen_Cost : Natural;
            Chosen   : Natural := 0;
         begin
            if K > 0 then
               Ctx := (1 + Natural (Energy (Natural (Scan.First (K)))) + Natural (Energy (Natural (Scan.Second (K)))))
                 / 2;
            end if;
            --  Zero, and the levels around the value.
            Chosen_Cost := Natural (Costs (Tx, Kind, Ref, Band, Ctx, Check, 0));
            if Value >= 0.4 * Step then
               Low := Natural'Min (Most_Level, Natural (Float'Floor (Value / Step + 0.5)));
               This := Q.Lambda * Float (Chosen_Cost);
               for L in reverse Natural'Max (1, Low - 1) .. Natural'Max (1, Low) loop
                  T := Token_Of (L);
                  Cost := Natural (Costs (Tx, Kind, Ref, Band, Ctx, Check, T)) + Value_Cost (L);
                  Change := Value - (if Tx = 3 then Float (L * Whole / 2) else Float (L * Whole));
                  Change := Change * Change - Value * Value + Q.Lambda * Float (Cost);
                  --  A level that is not zero makes those that follow dearer.
                  if Change < This then
                     This := Change;
                     Chosen := L;
                     Chosen_Cost := Cost;
                  end if;
               end loop;
               if Chosen > 0 then
                  Here := Here + This - Q.Lambda * Float (Chosen_Cost);
               end if;
            end if;
            Spent := Spent + Chosen_Cost;
            Energy (Position) := Unsigned_8 (Energy_Class (Token_Of (Chosen)));
            Levels (First + K) := (if Block (Position) < 0.0 then -Level (Chosen) else Level (Chosen));
            Check := Chosen > 0;
            if Chosen > 0 then
               --  If the block ended here.
               Cost := Spent;
               if K < Count - 1 then
                  declare
                     Next : constant Natural :=
                       (1 + Natural (Energy (Natural (Scan.First (K + 1))))
                        + Natural (Energy (Natural (Scan.Second (K + 1))))) / 2;
                  begin
                     Cost := Cost + Natural (Costs (Tx, Kind, Ref, Band_Of (Tx, K + 1), Next, True, 11));
                  end;
               end if;
               This := Here + Q.Lambda * Float (Cost);
               if This < Best then
                  Best := This;
                  At_Best := Cost;
                  Ends := K + 1;
               end if;
            end if;
         end;
         Step := Share * Float (Q.AC);
         Whole := Q.AC;
      end loop;
      Ending := Ends;
      Bits := At_Best;
      Error := Float'Max (0.0, Best - Q.Lambda * Float (At_Best));
   end Quantise;

   procedure Add
     (Levels : Level_List;
      First  : Natural;
      Ending : Positive;
      Tx     : Tx_Range;
      Kind   : Transform_Type;
      Scan   : Scan_Order;
      DC, AC : Positive;
      Pixels : in out Pixel_Array;
      At_P   : Natural;
      Stride : Positive)
   is
      N        : constant Positive := 4 * 2 ** Tx;
      Work     : VP9_Transforms.Block (0 .. N * N - 1) := [others => 0];
      Rows     : Positive := 1;
      Position : Natural;
      Value    : Integer;
   begin
      for K in 0 .. Ending - 1 loop
         if Levels (First + K) /= 0 then
            Position := Natural (Scan.Position (K));
            Value := Integer (Levels (First + K)) * (if Position = 0 then DC else AC);
            Work (Position) := Integer_64 (if Tx = 3 then Value / 2 else Value);
            Rows := Positive'Max (Rows, Position / N + 1);
         end if;
      end loop;
      Add_Inverse_2D (Work, 2 + Tx, Kind, False, Rows, Pixels, At_P, Stride);
   end Add;

end Videolib.Internal.Codecs.VP9.Coding_Blocks;

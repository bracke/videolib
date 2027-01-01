with Interfaces;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Codecs.AVC_Tables;

package body Videolib.Internal.Encoders.AVC_Slices is

   use Interfaces;
   use AVC_Writing;
   use Videolib.Internal.Codecs;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion prediction

   procedure Load (N : out Neighbourhood; S : Slice; Address : Natural) is
      MBs    : Macroblock_Array renames S.Current.Macroblocks.all;
      Width  : constant Positive := S.Current.Width_MBs;
      Column : constant Natural := Address mod Width;
      Upper  : constant Boolean := Address >= Width;

      procedure Take (List : List_Id; Row, Place : Integer; Other : Natural; B : Block_Index) is
      begin
         N.References (List, Row, Place) := Integer (MBs (Other).References (List) (Quarter_Of (B)));
         N.Vectors (List, Row, Place) := MBs (Other).Vectors (List) (B);
      end Take;
   begin
      N.References := [others => [others => [others => Not_Available]]];
      N.Vectors := [others => [others => [others => (0, 0)]]];
      for List in 0 .. (if S.Kind = B_Slice then 1 else 0) loop
         if Column > 0 then
            for I in 0 .. 3 loop
               Take (List, I, -1, Address - 1, 4 * I + 3);
            end loop;
            if Upper then
               Take (List, -1, -1, Address - Width - 1, 15);
            end if;
         end if;
         if Upper then
            for I in 0 .. 3 loop
               Take (List, -1, I, Address - Width, 12 + I);
            end loop;
            if Column < Width - 1 then
               Take (List, -1, 4, Address - Width + 1, 12);
            end if;
         end if;
      end loop;
   end Load;

   procedure Assign
     (N : in out Neighbourhood; List : List_Id; X, Y : Natural; W, H : Positive; Reference : Integer; V : Vector) is
   begin
      for Row in Y .. Y + H - 1 loop
         for Column in X .. X + W - 1 loop
            N.References (List, Row, Column) := Reference;
            N.Vectors (List, Row, Column) := V;
         end loop;
      end loop;
   end Assign;

   function Middle (A, B, C : Integer_16) return Integer_16 is
     (Integer_16'Max (Integer_16'Min (A, B), Integer_16'Min (Integer_16'Max (A, B), C)));

   function Median (N : Neighbourhood; List : List_Id; X, Y : Natural; W : Positive; Reference : Integer) return Vector
   is
      --  Neighbour C, or D in its place.
      C_Column : constant Integer := (if N.References (List, Y - 1, X + W) /= Not_Available then X + W else X - 1);
      R_A : constant Integer := N.References (List, Y, X - 1);
      R_B : constant Integer := N.References (List, Y - 1, X);
      R_C : constant Integer := N.References (List, Y - 1, C_Column);
      V_A : constant Vector := N.Vectors (List, Y, X - 1);
      V_B : constant Vector := N.Vectors (List, Y - 1, X);
      V_C : constant Vector := N.Vectors (List, Y - 1, C_Column);
   begin
      if R_B = Not_Available and then R_C = Not_Available and then R_A /= Not_Available then
         return V_A;
      elsif R_A = Reference and then R_B /= Reference and then R_C /= Reference then
         return V_A;
      elsif R_B = Reference and then R_A /= Reference and then R_C /= Reference then
         return V_B;
      elsif R_C = Reference and then R_A /= Reference and then R_B /= Reference then
         return V_C;
      else
         return (Middle (V_A.X, V_B.X, V_C.X), Middle (V_A.Y, V_B.Y, V_C.Y));
      end if;
   end Median;

   function Predicted
     (N : Neighbourhood; List : List_Id; Shape : Partition_Shape; X, Y : Natural; W : Positive; Reference : Natural)
      return Vector
   is
      G_X, G_Y : Integer;   --  of the neighbour that predicts a 16x8 or 8x16 partition alone
   begin
      case Shape is
         when Rows =>
            G_X := (if Y = 0 then 0 else -1);
            G_Y := (if Y = 0 then -1 else 2);
         when Columns =>
            if X = 0 then
               G_X := -1;
               G_Y := 0;
            else
               G_X := (if N.References (List, -1, 4) /= Not_Available then 4 else 1);
               G_Y := -1;
            end if;
         when others =>
            return Median (N, List, X, Y, W, Reference);
      end case;
      if N.References (List, G_Y, G_X) = Reference then
         return N.Vectors (List, G_Y, G_X);
      end if;
      return Median (N, List, X, Y, W, Reference);
   end Predicted;

   function Skip_Vector (N : Neighbourhood) return Vector is
      function Holds_Still (Row, Column : Integer) return Boolean is
        (N.References (0, Row, Column) = Not_Available
         or else (N.References (0, Row, Column) = 0 and then N.Vectors (0, Row, Column) = (0, 0)));
   begin
      return (if Holds_Still (0, -1) or else Holds_Still (-1, 0) then (0, 0) else Median (N, 0, 0, 0, 4, 0));
   end Skip_Vector;

   procedure Predict_Direct
     (N : Neighbourhood; S : Slice; Address : Natural; References : out Reference_Pair; Vectors : out Quarter_Vectors)
   is
      function Lowest (A, B : Integer) return Integer is
        (if A >= 0 and then B >= 0 then Integer'Min (A, B) else Integer'Max (A, B));

      Beside : Macroblock renames S.Later (0).Macroblocks (Address);
      Common : Vector_Pair := [others => (0, 0)];
   begin
      Vectors := [others => [others => (0, 0)]];
      for List in List_Id loop
         References (List) :=
           Lowest (N.References (List, 0, -1),
                   Lowest (N.References (List, -1, 0),
                           N.References
                             (List, -1, (if N.References (List, -1, 4) /= Not_Available then 4 else -1))));
      end loop;
      if References (0) < 0 and then References (1) < 0 then
         References := [0, 0];
         return;
      end if;
      for List in List_Id loop
         if References (List) >= 0 then
            Common (List) := Median (N, List, 0, 0, 4, References (List));
         else
            References (List) := No_Reference;
         end if;
      end loop;
      for Q in Quarter_Index loop
         declare
            --  The corner block of the quarter in the picture that follows, and the list it uses.
            Corner : constant Block_Index := 12 * (Q / 2) + 3 * (Q mod 2);
            Used   : constant List_Id := (if Beside.References (0) (Q) >= 0 then 0 else 1);
            Still  : constant Boolean :=
              Beside.Kind = Inter and then Beside.References (Used) (Q) = 0
              and then Beside.Vectors (Used) (Corner).X in -1 .. 1
              and then Beside.Vectors (Used) (Corner).Y in -1 .. 1;
         begin
            for List in List_Id loop
               if References (List) >= 0 and then not (References (List) = 0 and then Still) then
                  Vectors (Q) (List) := Common (List);
               end if;
            end loop;
         end;
      end loop;
   end Predict_Direct;

   --  The partitions of a macroblock in the order that their differences are sent in.
   type Partition is record
      X, Y   : Natural range 0 .. 3 := 0;
      W, H   : Positive range 1 .. 4 := 4;
      Direct : Boolean := False;
   end record;
   type Partitions is array (Positive range 1 .. 16) of Partition;

   procedure List_Partitions (M : Macroblock; Into : out Partitions; Count : out Natural) is
      procedure Add (X, Y : Natural; W, H : Positive; Direct : Boolean := False) is
      begin
         Count := Count + 1;
         Into (Count) := (X, Y, W, H, Direct);
      end Add;
   begin
      Count := 0;
      case M.Shape is
         when Whole =>
            Add (0, 0, 4, 4);
         when Rows =>
            Add (0, 0, 4, 2);
            Add (0, 2, 4, 2);
         when Columns =>
            Add (0, 0, 2, 4);
            Add (2, 0, 2, 4);
         when Quarters =>
            for Q in Quarter_Index loop
               declare
                  X : constant Natural := 2 * (Q mod 2);
                  Y : constant Natural := 2 * (Q / 2);
               begin
                  case M.Subs (Q) is
                     when Whole | Direct =>
                        Add (X, Y, 2, 2, M.Subs (Q) = Direct);
                     when Rows =>
                        Add (X, Y, 2, 1);
                        Add (X, Y + 1, 2, 1);
                     when Columns =>
                        Add (X, Y, 1, 2);
                        Add (X + 1, Y, 1, 2);
                     when Blocks =>
                        for I in 0 .. 3 loop
                           Add (X + I mod 2, Y + I / 2, 1, 1);
                        end loop;
                  end case;
               end;
            end loop;
      end case;
   end List_Partitions;

   procedure Settle (M : in out Macroblock; S : Slice; Address : Natural) is
      N     : Neighbourhood;
      Parts : Partitions;
      Count : Natural;
   begin
      M.Differences := [others => [others => (0, 0)]];
      if M.Kind /= Inter or else M.Skipped or else M.Direct then
         return;
      end if;
      Load (N, S, Address);
      List_Partitions (M, Parts, Count);
      for List in 0 .. (if S.Kind = B_Slice then 1 else 0) loop
         for P of Parts (1 .. Count) loop
            declare
               B : constant Block_Index := 4 * P.Y + P.X;
               R : constant Integer := Integer (M.References (List) (Quarter_Of (B)));
               V : constant Vector := M.Vectors (List) (B);
               G : Vector;
            begin
               if R >= 0 and then not P.Direct then
                  G := Predicted (N, List, M.Shape, P.X, P.Y, P.W, R);
                  G := (V.X - G.X, V.Y - G.Y);
                  for Row in P.Y .. P.Y + P.H - 1 loop
                     for Column in P.X .. P.X + P.W - 1 loop
                        M.Differences (List) (4 * Row + Column) := G;
                     end loop;
                  end loop;
               end if;
               Assign (N, List, P.X, P.Y, P.W, P.H, R, V);
            end;
         end loop;
      end loop;
   end Settle;

   ---------------------------------------------------------------------------------------------------------------
   --  Syntax

   function Predicted_Mode (S : Slice; Address : Natural; M : Macroblock; B : Block_Index) return Natural is
      MBs   : Macroblock_Array renames S.Current.Macroblocks.all;
      Width : constant Positive := S.Current.Width_MBs;
   begin
      if (B mod 4 = 0 and then Address mod Width = 0) or else (B < 4 and then Address < Width) then
         return 2;
      end if;
      return Natural
        (Integer_8'Min
           ((if B mod 4 > 0 then M.Modes (B - 1) else MBs (Address - 1).Modes (B + 3)),
            (if B >= 4 then M.Modes (B - 4) else MBs (Address - Width).Modes (B + 12))));
   end Predicted_Mode;

   function Inter_Type (S : Slice; M : Macroblock) return Natural is
      --  0 for list 0, 1 for list 1, 2 for both.
      function Lists_Of (Q : Quarter_Index) return Natural is
        (if M.References (1) (Q) < 0 then 0 elsif M.References (0) (Q) < 0 then 1 else 2);

      --  Table 7-14 by the use of the first and the second partition, for 16x8; one more for 8x16.
      Pairs : constant array (Natural range 0 .. 2, Natural range 0 .. 2) of Natural :=
        [[4, 8, 12], [10, 6, 14], [16, 18, 20]];
   begin
      if S.Kind = P_Slice then
         return Partition_Shape'Pos (M.Shape);
      elsif M.Direct then
         return 0;
      end if;
      return
        (case M.Shape is
            when Whole    => 1 + Lists_Of (0),
            when Rows     => Pairs (Lists_Of (0), Lists_Of (2)),
            when Columns  => Pairs (Lists_Of (0), Lists_Of (1)) + 1,
            when Quarters => 22);
   end Inter_Type;

   function Sub_Type (S : Slice; M : Macroblock; Q : Quarter_Index) return Natural is
     (if S.Kind = P_Slice
      then (case M.Subs (Q) is when Whole | Direct => 0, when Rows => 1, when Columns => 2, when Blocks => 3)
      elsif M.Subs (Q) = Direct then 0
      elsif M.References (1) (Q) < 0 then 1 elsif M.References (0) (Q) < 0 then 2 else 3);

   --  Whether transform_size_8x8_flag is sent behind the pattern.
   function Has_Choice (S : Slice; M : Macroblock) return Boolean is
     (S.Large and then M.Kind = Inter and then M.Pattern mod 16 > 0
      and then (M.Shape /= Quarters or else (for all Sub of M.Subs => Sub in Whole | Direct)));

   --  The number of an I macroblock type, 0 .. 25.
   function Intra_Type (M : Macroblock) return Natural is
     (if M.Kind /= Intra_16x16 then 0
      else 1 + M.Block_Mode + 4 * (M.Pattern / 16) + (if M.Pattern mod 16 > 0 then 12 else 0));

   --  The bits of Coded.
   function Luma_Bit (B : Block_Index) return Natural is (B);
   function Chroma_Bit (P : Positive; Q : Quarter_Index) return Natural is (12 + 4 * P + Q);
   function DC_Bit (P : Natural) return Natural is (32 + P);

   procedure Note_Levels (M : in out Macroblock; Levels : Macroblock_Levels) is
      function Total (First, Length : Natural) return Natural is
         Result : Natural := 0;
      begin
         for V of Levels (First .. First + Length - 1) loop
            Result := Result + Boolean'Pos (V /= 0);
         end loop;
         return Result;
      end Total;

      AC, DC : Boolean := False;
      Count  : Natural;
   begin
      M.Pattern := 0;
      M.Filled := 0;
      M.Coded := 0;
      M.Totals := [others => 0];
      if M.Transform_8x8 then
         for Q in Quarter_Index loop
            if Total (Luma_Levels + 64 * Q, 64) > 0 then
               M.Pattern := M.Pattern + 2 ** Q;
               for I in 0 .. 3 loop
                  M.Filled := M.Filled or Shift_Left (1, Raster (4 * Q + I));
               end loop;
            end if;
         end loop;
         M.Coded := Unsigned_64 (M.Filled);
      else
         for I in Block_Index loop
            Count := Total (Luma_Levels + 16 * I, 16);
            if Count > 0 then
               M.Filled := M.Filled or Shift_Left (1, Raster (I));
               M.Totals (Raster (I)) := Unsigned_8 (Count);
               M.Pattern := Natural (Unsigned_8 (M.Pattern) or Shift_Left (Unsigned_8 (1), I / 4));
            end if;
         end loop;
         M.Coded := Unsigned_64 (M.Filled);
         if M.Kind = Intra_16x16 then
            if M.Pattern > 0 then
               M.Pattern := 15;
            end if;
            if Total (Luma_DC_Levels, 16) > 0 then
               M.Coded := M.Coded or Shift_Left (1, DC_Bit (0));
            end if;
         end if;
      end if;
      for P in 1 .. 2 loop
         if Total (Chroma_DC_Levels + 4 * (P - 1), 4) > 0 then
            DC := True;
            M.Coded := M.Coded or Shift_Left (1, DC_Bit (P));
         end if;
         for Q in Quarter_Index loop
            Count := Total (Chroma_Levels + 64 * (P - 1) + 16 * Q, 16);
            if Count > 0 then
               AC := True;
               M.Coded := M.Coded or Shift_Left (1, Chroma_Bit (P, Q));
               M.Totals (12 + 4 * P + Q) := Unsigned_8 (Count);
            end if;
         end loop;
      end loop;
      M.Pattern := M.Pattern + (if AC then 32 elsif DC then 16 else 0);
   end Note_Levels;

   ---------------------------------------------------------------------------------------------------------------
   --  CABAC (clause 9.3): the bins of a macroblock, to whatever takes them.

   generic
      with procedure Decide (C : Context_Index; V : Bin);
      with procedure Pass (V : Bin);
      with procedure Stop (V : Bin);
      with procedure Put_Block (Category : AVC_Entropy.Block_Category; First, Length : Natural);
   procedure Walk (S : Slice; Address : Natural; M : Macroblock; With_Levels : Boolean);

   procedure Walk (S : Slice; Address : Natural; M : Macroblock; With_Levels : Boolean) is
      MBs   : Macroblock_Array renames S.Current.Macroblocks.all;
      Width : constant Positive := S.Current.Width_MBs;
      Has_A : constant Boolean := Address mod Width > 0;
      Has_B : constant Boolean := Address >= Width;
      A     : constant Natural := (if Has_A then Address - 1 else Address);
      B     : constant Natural := (if Has_B then Address - Width else Address);

      function "+" (V : Boolean) return Natural is (Boolean'Pos (V))
        with Inline;

      procedure Put_Intra_Rest (First : Context_Index; Suffix : Boolean) is
         Two : constant Natural := (if Suffix then 1 else 3);
      begin
         Stop (0);
         Decide (First + Two, +(M.Pattern mod 16 > 0));
         Decide (First + Two + 1, +(M.Pattern >= 16));
         if M.Pattern >= 16 then
            Decide (First + (if Suffix then 2 else 5), +(M.Pattern >= 32));
         end if;
         Decide (First + (if Suffix then 3 else 6), M.Block_Mode / 2);
         Decide (First + (if Suffix then 3 else 7), M.Block_Mode mod 2);
      end Put_Intra_Rest;

      procedure Put_Intra_Suffix (First : Context_Index) is
      begin
         Decide (First, +(M.Kind = Intra_16x16));
         if M.Kind = Intra_16x16 then
            Put_Intra_Rest (First, True);
         end if;
      end Put_Intra_Suffix;

      procedure Put_Type is
         Number : Natural;

         procedure Put_Four (Value : Natural) is
         begin
            Decide (31, Value / 8);
            Decide (32, (Value / 4) mod 2);
            Decide (32, (Value / 2) mod 2);
            Decide (32, Value mod 2);
         end Put_Four;
      begin
         case S.Kind is
            when I_Slice =>
               Decide (3 + (+(Has_A and then MBs (A).Kind not in Intra_4x4 | Intra_8x8))
                       + (+(Has_B and then MBs (B).Kind not in Intra_4x4 | Intra_8x8)), +(M.Kind = Intra_16x16));
               if M.Kind = Intra_16x16 then
                  Put_Intra_Rest (3, False);
               end if;
            when P_Slice =>
               Decide (14, +(M.Kind /= Inter));
               if M.Kind /= Inter then
                  Put_Intra_Suffix (17);
               elsif M.Shape in Rows | Columns then
                  Decide (15, 1);
                  Decide (17, +(M.Shape = Rows));
               else
                  Decide (15, 0);
                  Decide (16, +(M.Shape = Quarters));
               end if;
            when B_Slice =>
               Decide (27 + (+(Has_A and then not MBs (A).Direct)) + (+(Has_B and then not MBs (B).Direct)),
                       +(not M.Direct));
               if M.Direct then
                  return;
               end if;
               Number := (if M.Kind = Inter then Inter_Type (S, M) else 23);
               Decide (30, +(Number > 2));
               case Number is
                  when 0 .. 2 =>
                     Decide (32, Number - 1);
                  when 3 .. 10 =>
                     Put_Four (Number - 3);
                  when 11 =>
                     Put_Four (14);
                  when 22 =>
                     Put_Four (15);
                  when 23 =>
                     Put_Four (13);
                     Put_Intra_Suffix (32);
                  when others =>
                     Put_Four (8 + (Number - 12) / 2);
                     Decide (32, Number mod 2);
               end case;
         end case;
      end Put_Type;

      procedure Put_Sub_Type (Q : Quarter_Index) is
         Number : constant Natural := Sub_Type (S, M, Q);
      begin
         if S.Kind = P_Slice then
            Decide (21, +(Number = 0));
            if Number > 0 then
               Decide (22, +(Number > 1));
               if Number > 1 then
                  Decide (23, +(Number = 2));
               end if;
            end if;
         else
            Decide (36, +(Number > 0));
            if Number > 0 then
               Decide (37, +(Number > 2));
               if Number <= 2 then
                  Decide (39, Number - 1);
               else
                  Decide (38, 0);
                  Decide (39, 0);
                  Decide (39, 0);
               end if;
            end if;
         end if;
      end Put_Sub_Type;

      function Beyond (Other : Macroblock; List : List_Id; Q : Quarter_Index) return Boolean is
        (Other.References (List) (Q) > 0 and then not Other.Direct
         and then not (Other.Shape = Quarters and then Other.Subs (Q) = Direct));

      procedure Put_Reference (List : List_Id; Q : Quarter_Index) is
         Value : constant Natural := Natural (M.References (List) (Q));
         Left  : constant Boolean :=
           (if Q mod 2 = 1 then Beyond (M, List, Q - 1) else Has_A and then Beyond (MBs (A), List, Q + 1));
         Above : constant Boolean :=
           (if Q >= 2 then Beyond (M, List, Q - 2) else Has_B and then Beyond (MBs (B), List, Q + 2));
      begin
         Decide (54 + (+Left) + 2 * (+Above), +(Value > 0));
         if Value > 0 then
            Decide (58, +(Value > 1));
            for K in 2 .. Value loop
               Decide (59, +(K < Value));
            end loop;
         end if;
      end Put_Reference;

      procedure Put_Difference (First : Context_Index; Value : Integer; Sum : Natural) is
         Size     : constant Natural := abs Value;
         Rest     : Natural;
         Exponent : Natural := 3;
      begin
         Decide (First + (if Sum > 32 then 2 elsif Sum > 2 then 1 else 0), +(Size > 0));
         if Size = 0 then
            return;
         end if;
         for K in 1 .. Natural'Min (8, Size) loop
            Decide (First + Natural'Min (6, 2 + K), +(Size > K));
         end loop;
         if Size >= 9 then
            Rest := Size - 9;
            while Rest >= 2 ** Exponent loop
               Pass (1);
               Rest := Rest - 2 ** Exponent;
               Exponent := Exponent + 1;
            end loop;
            Pass (0);
            for K in reverse 0 .. Exponent - 1 loop
               Pass ((Rest / 2 ** K) mod 2);
            end loop;
         end if;
         Pass (+(Value < 0));
      end Put_Difference;

      procedure Put_Motion is
         Parts : Partitions;
         Count : Natural;
      begin
         if M.Shape = Quarters then
            for Q in Quarter_Index loop
               Put_Sub_Type (Q);
            end loop;
         end if;
         for List in 0 .. (if S.Kind = B_Slice then 1 else 0) loop
            if (if List = 0 then S.Count else S.Later_Count) > 1 then
               for Q in Quarter_Index loop
                  if M.References (List) (Q) >= 0
                    and then (case M.Shape is
                                 when Whole    => Q = 0,
                                 when Rows     => Q mod 2 = 0,
                                 when Columns  => Q < 2,
                                 when Quarters => M.Subs (Q) /= Direct)
                  then
                     Put_Reference (List, Q);
                  end if;
               end loop;
            end if;
         end loop;
         List_Partitions (M, Parts, Count);
         for List in 0 .. (if S.Kind = B_Slice then 1 else 0) loop
            for P of Parts (1 .. Count) loop
               declare
                  K : constant Block_Index := 4 * P.Y + P.X;
                  D : constant Vector := M.Differences (List) (K);
                  Left : constant Vector :=
                    (if P.X > 0 then M.Differences (List) (K - 1)
                     elsif Has_A then MBs (A).Differences (List) (K + 3) else (0, 0));
                  Above : constant Vector :=
                    (if P.Y > 0 then M.Differences (List) (K - 4)
                     elsif Has_B then MBs (B).Differences (List) (K + 12) else (0, 0));
               begin
                  if M.References (List) (Quarter_Of (K)) >= 0 and then not P.Direct then
                     Put_Difference (40, Integer (D.X), abs Integer (Left.X) + abs Integer (Above.X));
                     Put_Difference (47, Integer (D.Y), abs Integer (Left.Y) + abs Integer (Above.Y));
                  end if;
               end;
            end loop;
         end loop;
      end Put_Motion;

      procedure Put_Modes is
         Step : constant Positive := (if M.Kind = Intra_8x8 then 4 else 1);
         K    : Block_Index;
         Mode, Guess, Rest : Natural;
      begin
         for I in 0 .. 16 / Step - 1 loop
            K := Raster (I * Step);
            Mode := Natural (M.Modes (K));
            Guess := Predicted_Mode (S, Address, M, K);
            Decide (68, +(Mode = Guess));
            if Mode /= Guess then
               Rest := (if Mode > Guess then Mode - 1 else Mode);
               Decide (69, Rest mod 2);
               Decide (69, (Rest / 2) mod 2);
               Decide (69, Rest / 4);
            end if;
         end loop;
      end Put_Modes;

      procedure Put_Transform is
      begin
         Decide (399 + (+(Has_A and then MBs (A).Transform_8x8)) + (+(Has_B and then MBs (B).Transform_8x8)),
                 +M.Transform_8x8);
      end Put_Transform;

      procedure Put_Pattern is
         function Unset (Pattern, Q : Natural) return Natural is (1 - (Pattern / 2 ** Q) mod 2);
         Left, Above : Natural;
         Chroma_A : constant Natural := (if Has_A then MBs (A).Pattern / 16 else 0);
         Chroma_B : constant Natural := (if Has_B then MBs (B).Pattern / 16 else 0);
      begin
         for Q in Quarter_Index loop
            Left := (if Q mod 2 = 1 then Unset (M.Pattern, Q - 1) elsif Has_A then Unset (MBs (A).Pattern, Q + 1)
                     else 0);
            Above := (if Q >= 2 then Unset (M.Pattern, Q - 2) elsif Has_B then Unset (MBs (B).Pattern, Q + 2) else 0);
            Decide (73 + Left + 2 * Above, (M.Pattern / 2 ** Q) mod 2);
         end loop;
         Decide (77 + (+(Chroma_A > 0)) + 2 * (+(Chroma_B > 0)), +(M.Pattern >= 16));
         if M.Pattern >= 16 then
            Decide (81 + (+(Chroma_A = 2)) + 2 * (+(Chroma_B = 2)), +(M.Pattern >= 32));
         end if;
      end Put_Pattern;

      function Bit (Set : Unsigned_64; Index : Natural) return Natural is (Natural (Shift_Right (Set, Index) and 1))
        with Inline;

      --  coded_block_flag and the block, whose neighbours have the bits Left and Above.
      procedure Put_Coded
        (Category : AVC_Entropy.Block_Category; First, Length : Natural; Own, Left, Above : Natural;
         Inside_A, Inside_B : Boolean)
      is
         Missing : constant Natural := +(M.Kind /= Inter);
         From_A  : constant Natural :=
           (if Inside_A then Bit (M.Coded, Left) elsif Has_A then Bit (MBs (A).Coded, Left) else Missing);
         From_B  : constant Natural :=
           (if Inside_B then Bit (M.Coded, Above) elsif Has_B then Bit (MBs (B).Coded, Above) else Missing);
      begin
         Decide (AVC_Entropy.Coded_Context (Category) + From_A + 2 * From_B, Bit (M.Coded, Own));
         if Bit (M.Coded, Own) = 1 then
            Put_Block (Category, First, Length);
         end if;
      end Put_Coded;

      procedure Put_Residual is
         K : Block_Index;
      begin
         if M.Kind = Intra_16x16 then
            Put_Coded (AVC_Entropy.Luma_DC, Luma_DC_Levels, 16, DC_Bit (0), DC_Bit (0), DC_Bit (0), False, False);
         end if;
         for Q in Quarter_Index loop
            if (M.Pattern / 2 ** Q) mod 2 = 1 then
               if M.Transform_8x8 then
                  Put_Block (AVC_Entropy.Luma_8x8, Luma_Levels + 64 * Q, 64);
               else
                  for I in 4 * Q .. 4 * Q + 3 loop
                     K := Raster (I);
                     Put_Coded
                       ((if M.Kind = Intra_16x16 then AVC_Entropy.Luma_AC else AVC_Entropy.Luma_4x4),
                        Luma_Levels + 16 * I + (+(M.Kind = Intra_16x16)),
                        (if M.Kind = Intra_16x16 then 15 else 16), Luma_Bit (K),
                        Luma_Bit (if K mod 4 > 0 then K - 1 else K + 3), Luma_Bit (if K >= 4 then K - 4 else K + 12),
                        K mod 4 > 0, K >= 4);
                  end loop;
               end if;
            end if;
         end loop;
         if M.Pattern >= 16 then
            for P in 1 .. 2 loop
               Put_Coded (AVC_Entropy.Chroma_DC, Chroma_DC_Levels + 4 * (P - 1), 4, DC_Bit (P), DC_Bit (P),
                          DC_Bit (P), False, False);
            end loop;
         end if;
         if M.Pattern >= 32 then
            for P in 1 .. 2 loop
               for Q in Quarter_Index loop
                  Put_Coded
                    (AVC_Entropy.Chroma_AC, Chroma_Levels + 64 * (P - 1) + 16 * Q + 1, 15, Chroma_Bit (P, Q),
                     Chroma_Bit (P, (if Q mod 2 = 1 then Q - 1 else Q + 1)),
                     Chroma_Bit (P, (if Q >= 2 then Q - 2 else Q + 2)), Q mod 2 = 1, Q >= 2);
               end loop;
            end loop;
         end if;
      end Put_Residual;
   begin
      if S.Kind /= I_Slice then
         Decide ((if S.Kind = P_Slice then 11 else 24) + (+(Has_A and then not MBs (A).Skipped))
                 + (+(Has_B and then not MBs (B).Skipped)), +M.Skipped);
         if M.Skipped then
            return;
         end if;
      end if;
      Put_Type;
      if M.Kind = Inter then
         if not M.Direct then
            Put_Motion;
         end if;
      else
         if M.Kind /= Intra_16x16 then
            if S.Large then
               Put_Transform;
            end if;
            Put_Modes;
         end if;
         Decide (64 + (+(Has_A and then MBs (A).Chroma_Mode > 0)) + (+(Has_B and then MBs (B).Chroma_Mode > 0)),
                 +(M.Chroma_Mode > 0));
         if M.Chroma_Mode > 0 then
            Decide (67, +(M.Chroma_Mode > 1));
            if M.Chroma_Mode > 1 then
               Decide (67, +(M.Chroma_Mode > 2));
            end if;
         end if;
      end if;
      if not With_Levels then
         return;
      end if;
      if M.Kind /= Intra_16x16 then
         Put_Pattern;
         if Has_Choice (S, M) then
            Put_Transform;
         end if;
      end if;
      if M.Pattern > 0 or else M.Kind = Intra_16x16 then
         Decide (60, 0);
         Put_Residual;
      end if;
   end Walk;

   function Count_Costs
     (S : Slice; Address : Natural; M : Macroblock; Levels : Macroblock_Levels; Costs : Bin_Costs;
      With_Levels : Boolean) return Cost
   is
      Sum : Cost := 0;

      procedure Decide (C : Context_Index; V : Bin)
        with Inline;
      procedure Decide (C : Context_Index; V : Bin) is
      begin
         Sum := Sum + Costs (C, V);
      end Decide;

      procedure Pass (Unused_V : Bin)
        with Inline;
      procedure Pass (Unused_V : Bin) is
      begin
         Sum := Sum + One_Bit;
      end Pass;

      procedure Stop (V : Bin) is null;

      procedure Put_Block (Category : AVC_Entropy.Block_Category; First, Length : Natural) is
      begin
         Sum := Sum + Level_Costs (Costs, Category, Levels (First .. First + Length - 1));
      end Put_Block;

      procedure Count is new Walk (Decide, Pass, Stop, Put_Block);
   begin
      Count (S, Address, M, With_Levels);
      return Sum;
   end Count_Costs;

   function Cost_Of
     (S : Slice; Address : Natural; M : Macroblock; Levels : Macroblock_Levels; Costs : Bin_Costs) return Cost is
     (Count_Costs (S, Address, M, Levels, Costs, True));

   No_Levels : constant Macroblock_Levels := [others => 0];

   function Header_Cost (S : Slice; Address : Natural; M : Macroblock; Costs : Bin_Costs) return Cost is
     (Count_Costs (S, Address, M, No_Levels, Costs, False));

   procedure Write_Arithmetic
     (S : Slice; Levels : Level_Store; E : in out Arithmetic_Encoder; W : in out Bit_Writer)
   is
      Here : Natural := 0;

      procedure Decide (C : Context_Index; V : Bin)
        with Inline;
      procedure Decide (C : Context_Index; V : Bin) is
      begin
         Encode (E, W, C, V);
      end Decide;

      procedure Pass (V : Bin) is
      begin
         Bypass (E, W, V);
      end Pass;

      procedure Stop (V : Bin) is
      begin
         Encode_End (E, W, V);
      end Stop;

      procedure Put_Block (Category : AVC_Entropy.Block_Category; First, Length : Natural) is
      begin
         Put_Levels (E, W, Category, Levels (Here) (First .. First + Length - 1));
      end Put_Block;

      procedure Put is new Walk (Decide, Pass, Stop, Put_Block);
   begin
      Align_With_Ones (W);
      Start (E);
      for Address in S.Current.Macroblocks'Range loop
         Reserve (W, 8_192);
         Here := Address;
         Put (S, Address, S.Current.Macroblocks (Address), True);
         Encode_End (E, W, Boolean'Pos (Address = S.Current.Macroblocks'Last));
      end loop;
   end Write_Arithmetic;

   ---------------------------------------------------------------------------------------------------------------
   --  CAVLC

   type Code_Table is array (Natural range 0 .. 47) of Natural range 0 .. 47;

   function Inverse (Table : AVC_Tables.Small_List) return Code_Table is
      Result : Code_Table := [others => 0];
   begin
      for Code in Table'Range loop
         Result (Table (Code)) := Code;
      end loop;
      return Result;
   end Inverse;

   Intra_Codes : constant Code_Table := Inverse (AVC_Tables.Intra_Coded_Block_Pattern);
   Inter_Codes : constant Code_Table := Inverse (AVC_Tables.Inter_Coded_Block_Pattern);

   procedure Write_Variable (S : Slice; Levels : Level_Store; W : in out Bit_Writer) is
      MBs   : Macroblock_Array renames S.Current.Macroblocks.all;
      Width : constant Positive := S.Current.Width_MBs;
      Run   : Natural := 0;

      procedure Put_One (Address : Natural) is
         M     : Macroblock renames MBs (Address);
         Has_A : constant Boolean := Address mod Width > 0;
         Has_B : constant Boolean := Address >= Width;

         procedure Put_Motion is
            Parts : Partitions;
            Count : Natural;
            R     : Natural;
         begin
            Put_UE (W, Inter_Type (S, M));
            if M.Shape = Quarters then
               for Q in Quarter_Index loop
                  Put_UE (W, Sub_Type (S, M, Q));
               end loop;
            end if;
            if S.Count > 1 then
               for Q in Quarter_Index loop
                  if (case M.Shape is
                         when Whole => Q = 0, when Rows => Q mod 2 = 0, when Columns => Q < 2, when Quarters => True)
                  then
                     R := Natural (M.References (0) (Q));
                     if S.Count = 2 then
                        Put (W, 1 - R, 1);
                     else
                        Put_UE (W, R);
                     end if;
                  end if;
               end loop;
            end if;
            List_Partitions (M, Parts, Count);
            for P of Parts (1 .. Count) loop
               Put_SE (W, Integer (M.Differences (0) (4 * P.Y + P.X).X));
               Put_SE (W, Integer (M.Differences (0) (4 * P.Y + P.X).Y));
            end loop;
         end Put_Motion;

         procedure Put_Modes is
            Mode, Guess : Natural;
         begin
            for I in Block_Index loop
               Mode := Natural (M.Modes (Raster (I)));
               Guess := Predicted_Mode (S, Address, M, Raster (I));
               Put_Flag (W, Mode = Guess);
               if Mode /= Guess then
                  Put (W, (if Mode > Guess then Mode - 1 else Mode), 3);
               end if;
            end loop;
         end Put_Modes;

         --  nC for the block at Own of Totals, whose neighbours are at Left and Above.
         function Context (Left, Above : Natural; Inside_A, Inside_B : Boolean) return Natural is
            A : constant Natural :=
              (if Inside_A then Natural (M.Totals (Left)) elsif Has_A then Natural (MBs (Address - 1).Totals (Left))
               else 0);
            B : constant Natural :=
              (if Inside_B then Natural (M.Totals (Above))
               elsif Has_B then Natural (MBs (Address - Width).Totals (Above)) else 0);
         begin
            return (if (Inside_A or else Has_A) and then (Inside_B or else Has_B) then (A + B + 1) / 2 else A + B);
         end Context;

         procedure Put_Block (First, Length, Nearby : Natural) is
            Unused : Natural;
         begin
            Put_Levels (W, Levels (Address) (First .. First + Length - 1), Nearby, Unused);
         end Put_Block;

         function Luma_Context (K : Block_Index) return Natural is
           (Context ((if K mod 4 > 0 then K - 1 else K + 3), (if K >= 4 then K - 4 else K + 12), K mod 4 > 0, K >= 4));

         Skip : constant Natural := Boolean'Pos (M.Kind = Intra_16x16);
      begin
         if M.Kind = Inter then
            Put_Motion;
         else
            Put_UE (W, Intra_Type (M) + (if S.Kind = P_Slice then 5 else 0));
            if M.Kind /= Intra_16x16 then
               Put_Modes;
            end if;
            Put_UE (W, M.Chroma_Mode);
         end if;
         if M.Kind /= Intra_16x16 then
            Put_UE (W, (if M.Kind = Inter then Inter_Codes (M.Pattern) else Intra_Codes (M.Pattern)));
            if M.Pattern = 0 then
               return;
            end if;
         end if;
         Put_SE (W, 0);
         if M.Kind = Intra_16x16 then
            Put_Block (Luma_DC_Levels, 16, Luma_Context (0));
         end if;
         for I in Block_Index loop
            if (M.Pattern / 2 ** (I / 4)) mod 2 = 1 then
               Put_Block (Luma_Levels + 16 * I + Skip, 16 - Skip, Luma_Context (Raster (I)));
            end if;
         end loop;
         if M.Pattern >= 16 then
            Put_Block (Chroma_DC_Levels, 4, 0);
            Put_Block (Chroma_DC_Levels + 4, 4, 0);
         end if;
         if M.Pattern >= 32 then
            for P in 1 .. 2 loop
               for Q in Quarter_Index loop
                  Put_Block
                    (Chroma_Levels + 64 * (P - 1) + 16 * Q + 1, 15,
                     Context (12 + 4 * P + (if Q mod 2 = 1 then Q - 1 else Q + 1),
                              12 + 4 * P + (if Q >= 2 then Q - 2 else Q + 2), Q mod 2 = 1, Q >= 2));
               end loop;
            end loop;
         end if;
      end Put_One;
   begin
      for Address in MBs'Range loop
         if MBs (Address).Skipped then
            Run := Run + 1;
         else
            Reserve (W, 8_192);
            if S.Kind /= I_Slice then
               Put_UE (W, Run);
               Run := 0;
            end if;
            Put_One (Address);
         end if;
      end loop;
      if Run > 0 then
         Put_UE (W, Run);
      end if;
      Finish (W);
   end Write_Variable;

   procedure Write
     (S : Slice; Levels : Level_Store; E : in out Arithmetic_Encoder; W : in out Bit_Writer) is
   begin
      if S.Arithmetic then
         Write_Arithmetic (S, Levels, E, W);
      else
         Write_Variable (S, Levels, W);
      end if;
   end Write;

end Videolib.Internal.Encoders.AVC_Slices;

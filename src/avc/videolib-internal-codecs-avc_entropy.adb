with Ada.Streams;
package body Videolib.Internal.Codecs.AVC_Entropy is

   use type Ada.Streams.Stream_Element_Offset;

   use AVC_Tables;
   use type AVC_Syntax.Bit_Source;

   ---------------------------------------------------------------------------------------------------------------
   --  Look-up tables, built once from the tables of the Recommendation.

   type Transition_Table is array (Context_State) of Context_State;

   After_MPS : constant Transition_Table :=
     [for S in Context_State => (if S / 2 >= 62 then S else S + 2)];

   function LPS_Successor (S : Context_State) return Context_State is
      State : constant Natural := Natural (S / 2);
      MPS   : constant Natural := Natural (S mod 2);
   begin
      return Context_State (Next_State_LPS (State) * 2 + (if State = 0 then 1 - MPS else MPS));
   end LPS_Successor;

   After_LPS : constant Transition_Table := [for S in Context_State => LPS_Successor (S)];

   type Range_Row is array (Natural range 0 .. 3) of Unsigned_8;
   type Range_Table is array (Context_State) of Range_Row;

   LPS_Span : constant Range_Table :=
     [for S in Context_State => [for Q in 0 .. 3 => Unsigned_8 (LPS_Range (Natural (S / 2), Q))]];

   --  The shift that brings an LPS range back to 256 .. 510.
   type Shift_Table is array (Natural range 0 .. 255) of Natural range 0 .. 8;
   function Shift_For (Span : Natural) return Natural is
     (if Span >= 128 then 1 elsif Span >= 64 then 2 elsif Span >= 32 then 3 elsif Span >= 16 then 4
      elsif Span >= 8 then 5 elsif Span >= 4 then 6 elsif Span >= 2 then 7 else 8);
   Normal_Shift : constant Shift_Table := [for S in 0 .. 255 => Shift_For (S)];

   --  A symbol and the length of its code; 0 bits means that no code begins so.
   type Symbol is record
      Bits     : Natural range 0 .. 16 := 0;
      Total    : Natural range 0 .. 16 := 0;
      Trailing : Natural range 0 .. 3 := 0;
   end record;

   function Code_Length (Code : Code_Word) return Natural is
      Length : Natural := 0;
   begin
      while Length < Code'Length and then Code (Length + 1) /= ' ' loop
         Length := Length + 1;
      end loop;
      return Length;
   end Code_Length;

   --  coeff_token codes have at most three bits after their first 1: index them by the number of leading
   --  zeros and those bits.
   type Token_Table is array (Token_Class, Natural range 0 .. 127) of Symbol;

   function Build_Tokens return Token_Table is
      Result : Token_Table;

      function Matches (Code : Code_Word; Index : Natural) return Boolean is
         Zeros : constant Natural := Index / 8;
         Text  : String (1 .. 20) := [others => '0'];
         Size  : constant Natural := Code_Length (Code);
      begin
         Text (Zeros + 1) := '1';
         for B in 0 .. 2 loop
            Text (Zeros + 2 + B) := (if (Index / 2 ** (2 - B)) mod 2 = 1 then '1' else '0');
         end loop;
         return Size > 0 and then Text (1 .. Size) = Code (1 .. Size);
      end Matches;
   begin
      for Class in Token_Class loop
         for Index in 0 .. 127 loop
            for Total in 0 .. 16 loop
               for Trailing in 0 .. 3 loop
                  if Matches (Coeff_Token (Class, Total, Trailing), Index) then
                     Result (Class, Index) :=
                       (Bits     => Code_Length (Coeff_Token (Class, Total, Trailing)),
                        Total    => Total,
                        Trailing => Trailing);
                  end if;
               end loop;
            end loop;
         end loop;
      end loop;
      return Result;
   end Build_Tokens;

   Tokens : constant Token_Table := Build_Tokens;

   --  Codes of at most Depth bits, indexed by the next Depth bits.
   function Prefix_Matches (Code : Code_Word; Index : Natural; Depth : Positive) return Boolean is
      Size  : constant Natural := Code_Length (Code);
      Value : Natural := 0;
   begin
      for I in 1 .. Size loop
         Value := Value * 2 + (if Code (I) = '1' then 1 else 0);
      end loop;
      return Size > 0 and then Index / 2 ** (Depth - Size) = Value;
   end Prefix_Matches;

   type Short_Symbol is record
      Bits  : Natural range 0 .. 9 := 0;
      Value : Natural range 0 .. 15 := 0;
   end record;

   type Zeros_Table is array (Positive range 1 .. 15, Natural range 0 .. 511) of Short_Symbol;
   type Chroma_Zeros_Table is array (Positive range 1 .. 3, Natural range 0 .. 7) of Short_Symbol;
   type Tall_Zeros_Table is array (Positive range 1 .. 7, Natural range 0 .. 31) of Short_Symbol;
   type Run_Table is array (Positive range 1 .. 6, Natural range 0 .. 7) of Short_Symbol;

   function Build_Zeros return Zeros_Table is
      Result : Zeros_Table;
   begin
      for Total in 1 .. 15 loop
         for Index in 0 .. 511 loop
            for Zeros in 0 .. 15 loop
               if Prefix_Matches (Total_Zeros (Total, Zeros), Index, 9) then
                  Result (Total, Index) := (Code_Length (Total_Zeros (Total, Zeros)), Zeros);
               end if;
            end loop;
         end loop;
      end loop;
      return Result;
   end Build_Zeros;

   function Build_Chroma_Zeros return Chroma_Zeros_Table is
      Result : Chroma_Zeros_Table;
   begin
      for Total in 1 .. 3 loop
         for Index in 0 .. 7 loop
            for Zeros in 0 .. 3 loop
               if Prefix_Matches (Chroma_Total_Zeros (Total, Zeros), Index, 3) then
                  Result (Total, Index) := (Code_Length (Chroma_Total_Zeros (Total, Zeros)), Zeros);
               end if;
            end loop;
         end loop;
      end loop;
      return Result;
   end Build_Chroma_Zeros;

   function Build_Tall_Zeros return Tall_Zeros_Table is
      Result : Tall_Zeros_Table;
   begin
      for Total in 1 .. 7 loop
         for Index in 0 .. 31 loop
            for Zeros in 0 .. 7 loop
               if Prefix_Matches (Tall_Total_Zeros (Total, Zeros), Index, 5) then
                  Result (Total, Index) := (Code_Length (Tall_Total_Zeros (Total, Zeros)), Zeros);
               end if;
            end loop;
         end loop;
      end loop;
      return Result;
   end Build_Tall_Zeros;

   function Build_Runs return Run_Table is
      Result : Run_Table;
   begin
      for Left in 1 .. 6 loop
         for Index in 0 .. 7 loop
            for Run in 0 .. 6 loop
               if Prefix_Matches (Run_Before (Left, Run), Index, 3) then
                  Result (Left, Index) := (Code_Length (Run_Before (Left, Run)), Run);
               end if;
            end loop;
         end loop;
      end loop;
      return Result;
   end Build_Runs;

   Zeros_Codes        : constant Zeros_Table := Build_Zeros;
   Chroma_Zeros_Codes : constant Chroma_Zeros_Table := Build_Chroma_Zeros;
   Tall_Zeros_Codes   : constant Tall_Zeros_Table := Build_Tall_Zeros;
   Run_Codes          : constant Run_Table := Build_Runs;

   function Leading_Zeros (Value : Unsigned_32) return Natural is
      V     : Unsigned_32 := Value;
      Count : Natural := 0;
   begin
      if V = 0 then
         return 32;
      end if;
      for Step in reverse 0 .. 4 loop
         if Shift_Right (V, 32 - 2 ** Step) = 0 then
            Count := Count + 2 ** Step;
            V := Shift_Left (V, 2 ** Step);
         end if;
      end loop;
      return Count;
   end Leading_Zeros;

   ---------------------------------------------------------------------------------------------------------------
   --  The arithmetic decoder.

   --  Equation 9-5; the shift rounds down.
   function Initial_State (M, N : Integer; QP : Natural) return Context_State is
      Product : constant Integer := M * QP;
      Pre     : constant Integer :=
        Integer'Max (1, Integer'Min (126, (Product - Product mod 16) / 16 + N));
   begin
      return Context_State (if Pre <= 63 then (63 - Pre) * 2 else (Pre - 64) * 2 + 1);
   end Initial_State;

   procedure Set_Layer_Contexts (D : in out Arithmetic_Decoder; Intra : Boolean; QP : Natural) is
   begin
      --  Tables F-12 and F-13.
      D.States (1_024) := (if Intra then Initial_State (-14, 138, QP) else Initial_State (0, 75, QP));
      D.States (1_025) := (if Intra then Initial_State (-22, 140, QP) else Initial_State (2, 65, QP));
      D.States (1_026) := (if Intra then Initial_State (-11, 99, QP) else Initial_State (2, 59, QP));
      D.States (1_027 .. 1_028) := [others => Initial_State (-6, 67, QP)];
      D.States (1_029) := Initial_State (-23, 104, QP);
      D.States (1_030) := Initial_State (-35, 106, QP);
   end Set_Layer_Contexts;

   procedure Set_Contexts
     (D : in out Arithmetic_Decoder; Column : Init_Column; QP : Natural; Full : Boolean)
   is
      function Initial (V : Context_Values) return Context_State is (Initial_State (V.M, V.N, QP));
   begin
      for I in Listed_Context loop
         D.States (I) := Initial (Initial_Contexts (Column, I));
      end loop;
      if Full then
         for R of Repeated_Contexts loop
            D.States (R.First .. R.First + R.Count - 1) := D.States (R.Model .. R.Model + R.Count - 1);
         end loop;
         for I in 0 .. 11 loop
            D.States (First_Coded_8x8 + I) := Initial (Coded_8x8_Contexts (Column, I mod 4));
         end loop;
      end if;
   end Set_Contexts;

   procedure Refill (D : in out Arithmetic_Decoder) is
   begin
      while D.Fill <= 40 loop
         if D.Next <= D.Last then
            D.Value := Shift_Left (D.Value, 8) or Unsigned_64 (D.Data (D.Next));
            D.Next := D.Next + 1;
         else
            D.Value := Shift_Left (D.Value, 8);
            D.Beyond := D.Beyond + 1;
         end if;
         D.Fill := D.Fill + 8;
      end loop;
   end Refill;

   procedure Start (D : in out Arithmetic_Decoder; Source : AVC_Syntax.Bit_Source) is
   begin
      D.Data := Source.Data;
      D.Next := Source.First + Byte_Offset (Source.Position / 8);
      D.Last := Source.First + Byte_Offset (Source.Stop / 8);
      D.Beyond := 0;
      D.Span := 510;
      D.Value := 0;
      for I in 1 .. 2 loop
         D.Value := Shift_Left (D.Value, 8);
         if D.Next <= D.Last then
            D.Value := D.Value or Unsigned_64 (D.Data (D.Next));
            D.Next := D.Next + 1;
         else
            D.Beyond := D.Beyond + 1;
         end if;
      end loop;
      D.Fill := 7;
      Refill (D);
   end Start;

   function Consumed (D : Arithmetic_Decoder; Source : AVC_Syntax.Bit_Source) return Natural_64 is
     (Natural_64 (D.Next - Source.First) * 8 + Natural_64 (D.Beyond) * 8 - Natural_64 (D.Fill));

   function Decision (D : in out Arithmetic_Decoder; Context : Context_Index) return Natural is
      State  : constant Context_State := D.States (Context);
      LPS    : constant Natural := Natural (LPS_Span (State) ((D.Span / 64) mod 4));
      Split  : constant Natural := D.Span - LPS;
      Scaled : constant Unsigned_64 := Shift_Left (Unsigned_64 (Split), D.Fill);
      Shift  : Natural;
      Bin    : constant Natural := Natural (State mod 2);
   begin
      if D.Value < Scaled then
         D.States (Context) := After_MPS (State);
         if Split < 256 then
            D.Span := Split * 2;
            D.Fill := D.Fill - 1;
            if D.Fill < 16 then
               Refill (D);
            end if;
         else
            D.Span := Split;
         end if;
         return Bin;
      end if;
      D.Value := D.Value - Scaled;
      Shift := Normal_Shift (LPS);
      D.Span := LPS * 2 ** Shift;
      D.Fill := D.Fill - Shift;
      D.States (Context) := After_LPS (State);
      if D.Fill < 16 then
         Refill (D);
      end if;
      return 1 - Bin;
   end Decision;

   function Bypass (D : in out Arithmetic_Decoder) return Natural is
      Scaled : Unsigned_64;
   begin
      D.Fill := D.Fill - 1;
      if D.Fill < 16 then
         Refill (D);
      end if;
      Scaled := Shift_Left (Unsigned_64 (D.Span), D.Fill);
      if D.Value >= Scaled then
         D.Value := D.Value - Scaled;
         return 1;
      end if;
      return 0;
   end Bypass;

   function Terminate_Bin (D : in out Arithmetic_Decoder) return Boolean is
   begin
      D.Span := D.Span - 2;
      if D.Value >= Shift_Left (Unsigned_64 (D.Span), D.Fill) then
         --  The engine stops here, or starts again after pcm samples.
         return True;
      end if;
      if D.Span < 256 then
         D.Span := D.Span * 2;
         D.Fill := D.Fill - 1;
         if D.Fill < 16 then
            Refill (D);
         end if;
      end if;
      return False;
   end Terminate_Bin;

   ---------------------------------------------------------------------------------------------------------------

   type Category_Offsets is array (Block_Category) of Context_Index;
   type Coding_Offsets is array (Boolean) of Category_Offsets;
   --  Tables 9-34 and 9-40 together, for frame and for field coded macroblocks.
   Significant_Base : constant Coding_Offsets :=
     [False => [105, 105 + 15, 105 + 29, 105 + 44, 105 + 47, 402, 484, 484 + 15, 484 + 29, 660, 528, 528 + 15,
                528 + 29, 718],
      True  => [277, 277 + 15, 277 + 29, 277 + 44, 277 + 47, 436, 776, 776 + 15, 776 + 29, 675, 820, 820 + 15,
                820 + 29, 733]];
   Last_Base        : constant Coding_Offsets :=
     [False => [166, 166 + 15, 166 + 29, 166 + 44, 166 + 47, 417, 572, 572 + 15, 572 + 29, 690, 616, 616 + 15,
                616 + 29, 748],
      True  => [338, 338 + 15, 338 + 29, 338 + 44, 338 + 47, 451, 864, 864 + 15, 864 + 29, 699, 908, 908 + 15,
                908 + 29, 757]];
   Level_Base       : constant Category_Offsets :=
     [227, 227 + 10, 227 + 20, 227 + 30, 227 + 39, 426, 952, 952 + 10, 952 + 20, 708, 982, 982 + 10, 982 + 20, 766];

   type Category_Sizes is array (Block_Category) of Positive;
   Sizes : constant Category_Sizes := [16, 15, 16, 4, 15, 64, 16, 15, 16, 64, 16, 15, 16, 64];

   procedure Read_Block
     (D : in out Arithmetic_Decoder; Category : Block_Category; Field : Boolean; Block : out Coefficient_Block;
      Tall : Boolean := False; Part : Scan_Range := Whole_Scan)
   is
      --  The places that the block may use.
      Low         : constant Natural :=
        (case Sizes (Category) is
            when 64     => 4 * Part.First,
            when 15     => Integer'Max (0, Part.First - 1),
            when others => Part.First);
      High        : constant Natural :=
        (if Tall then 7
         else (case Sizes (Category) is
                  when 64     => 4 * Part.Last + 3,
                  when 15     => Part.Last - 1,
                  when 4      => 3,
                  when others => Part.Last));
      Significant : constant Context_Index := Significant_Base (Field) (Category);
      Last        : constant Context_Index := Last_Base (Field) (Category);
      Base        : constant Context_Index := Level_Base (Category);
      Count       : Natural range 0 .. 64 := 0;
      Ones        : Natural := 0;
      Greater     : Natural := 0;
      Ended       : Boolean := False;
   begin
      --  The significance map (7.3.5.3.3).
      if Sizes (Category) = 64 then
         for I in Low .. High - 1 loop
            if Decision
                 (D, Significant + (if Field then Significant_Field_8x8 (I) else Significant_8x8 (I))) = 1
            then
               Count := Count + 1;
               Block.Positions (Count) := I;
               if Decision (D, Last + Last_8x8 (I)) = 1 then
                  Ended := True;
                  exit;
               end if;
            end if;
         end loop;
      elsif Tall then
         for I in Low .. High - 1 loop
            --  Equation 9-22.
            if Decision (D, Significant + Natural'Min (I / 2, 2)) = 1 then
               Count := Count + 1;
               Block.Positions (Count) := I;
               if Decision (D, Last + Natural'Min (I / 2, 2)) = 1 then
                  Ended := True;
                  exit;
               end if;
            end if;
         end loop;
      else
         for I in Low .. High - 1 loop
            if Decision (D, Significant + I) = 1 then
               Count := Count + 1;
               Block.Positions (Count) := I;
               if Decision (D, Last + I) = 1 then
                  Ended := True;
                  exit;
               end if;
            end if;
         end loop;
      end if;
      if not Ended then
         Count := Count + 1;
         Block.Positions (Count) := High;
      end if;
      Block.Count := Count;

      --  The levels, last first (9.3.3.1.3 for the contexts, 9.3.2.3 for the binarization: UEG0, uCoff 14).
      for K in reverse 1 .. Count loop
         declare
            First    : constant Natural := (if Greater > 0 then 0 else Natural'Min (4, 1 + Ones));
            Others_Context : constant Context_Index :=
              Base + 5 + Natural'Min ((if Category = Chroma_DC then 3 else 4), Greater);
            Value    : Natural := 0;
            Exponent : Natural := 0;
         begin
            if Decision (D, Base + First) = 0 then
               Ones := Ones + 1;
            else
               Value := 1;
               while Value < 14 and then Decision (D, Others_Context) = 1 loop
                  Value := Value + 1;
               end loop;
               if Value = 14 then
                  while Exponent < 22 and then Bypass (D) = 1 loop
                     Value := Value + 2 ** Exponent;
                     Exponent := Exponent + 1;
                  end loop;
                  for B in reverse 0 .. Exponent - 1 loop
                     Value := Value + Bypass (D) * 2 ** B;
                  end loop;
               end if;
               Greater := Greater + 1;
            end if;
            Block.Levels (K) := (if Bypass (D) = 1 then -(Value + 1) else Value + 1);
         end;
      end loop;
   end Read_Block;

   ---------------------------------------------------------------------------------------------------------------
   --  CAVLC.

   --  Table F-10: the pairs of a coeff_token's total and its trailing ones by coeffTokenIdx, for nC of 0 and 1, of 2
   --  and 3, and of 4 to 7.
   type Token_Pair is record
      Total    : Coefficient_Total;
      Trailing : Natural range 0 .. 3;
   end record;
   subtype Token_Number is Natural range 0 .. 61;
   type Token_Order is array (Token_Number) of Token_Pair;
   type Token_Orders is array (Natural range 0 .. 2) of Token_Order;
   Orders : constant Token_Orders :=
    [0 =>
       [(0, 0), (1, 1), (2, 2), (3, 3), (1, 0), (2, 1), (4, 3), (3, 2), (5, 3), (2, 0), (3, 1), (4, 2), (6, 3),
        (3, 0), (4, 1), (5, 2), (7, 3), (4, 0), (5, 1), (6, 2), (8, 3), (5, 0), (6, 1), (7, 2), (9, 3), (6, 0),
        (7, 1), (8, 2), (10, 3), (7, 0), (8, 1), (9, 2), (8, 0), (9, 0), (9, 1), (10, 2), (11, 3), (10, 0), (10, 1),
        (11, 2), (12, 3), (11, 0), (11, 1), (12, 2), (13, 3), (12, 0), (12, 1), (13, 2), (14, 3), (13, 1), (13, 0),
        (14, 1), (14, 2), (15, 3), (14, 0), (15, 1), (15, 2), (16, 3), (15, 0), (16, 1), (16, 2), (16, 0)],
     1 =>
       [(0, 0), (1, 1), (2, 2), (3, 3), (4, 3), (2, 1), (5, 3), (1, 0), (3, 1), (3, 2), (6, 3), (2, 0), (4, 1),
        (4, 2), (7, 3), (3, 0), (5, 1), (5, 2), (8, 3), (4, 0), (6, 1), (6, 2), (5, 0), (6, 0), (7, 1), (7, 2),
        (9, 3), (7, 0), (8, 1), (8, 2), (10, 3), (8, 0), (9, 1), (9, 2), (11, 3), (9, 0), (10, 1), (10, 2), (12, 3),
        (10, 0), (11, 1), (11, 2), (11, 0), (12, 0), (12, 1), (12, 2), (13, 3), (13, 0), (13, 1), (13, 2), (14, 3),
        (14, 0), (14, 2), (15, 3), (14, 1), (15, 0), (15, 1), (15, 2), (16, 3), (16, 0), (16, 1), (16, 2)],
     2 =>
       [(0, 0), (1, 1), (2, 2), (3, 3), (4, 3), (5, 3), (6, 3), (7, 3), (2, 1), (3, 2), (8, 3), (3, 1), (4, 2),
        (4, 1), (5, 2), (5, 1), (1, 0), (6, 1), (6, 2), (9, 3), (2, 0), (7, 1), (7, 2), (3, 0), (4, 0), (8, 1),
        (8, 2), (10, 3), (5, 0), (9, 2), (6, 0), (7, 0), (8, 0), (9, 1), (10, 2), (11, 3), (9, 0), (10, 1), (11, 2),
        (12, 3), (10, 0), (11, 1), (12, 2), (13, 3), (11, 0), (12, 1), (13, 2), (12, 0), (13, 1), (13, 0), (14, 1),
        (14, 2), (14, 3), (14, 0), (15, 1), (15, 2), (15, 3), (15, 0), (16, 1), (16, 2), (16, 3), (16, 0)]];

   --  What a coeff_token stands for in a block that has Span coefficients of 16 (F.9.2.1): the codes are given to the
   --  pairs that such a block may have, in their order. Found is False when there are not as many.
   procedure Renumber (Item : in out Token_Pair; Context, Span : Natural; Found : out Boolean) is
      Order : Token_Order renames Orders (if Context < 2 then 0 elsif Context < 4 then 1 else 2);
      Left  : Natural := 0;
   begin
      Found := False;
      for K in Token_Number loop
         if Order (K) = Item then
            Left := K;
         end if;
      end loop;
      for Pair of Order loop
         if Pair.Total <= Span and then Pair.Trailing < Natural'Min (4, Span + 1) then
            if Left = 0 then
               Item := Pair;
               Found := True;
               return;
            end if;
            Left := Left - 1;
         end if;
      end loop;
   end Renumber;

   procedure Read_Block
     (Source  : in out AVC_Syntax.Bit_Source;
      Size    : Positive;
      Context : Natural;
      Block   : out Coefficient_Block;
      Part    : Scan_Range := Whole_Scan)
   is
      use AVC_Syntax;
      --  The place of the first coefficient, their number, and how many of a table for total_zeros they lack.
      Low         : constant Natural :=
        (if Part.First = 0 then 0 elsif Size = 15 then Part.First - 1 else Part.First);
      Space       : constant Positive :=
        (if Part = Whole_Scan then Size elsif Size = 15 then Part.Last - 1 - Low + 1 else Part.Last - Low + 1);
      Table_Size  : constant Positive := (if Space <= 4 then 4 elsif Space <= 8 then 8 else 16);
      Lacking     : constant Natural := (if Space = 15 then 0 else Table_Size - Space);
      Bits        : Unsigned_32 := Peek (Source);
      Total       : Coefficient_Total;
      Trailing    : Natural range 0 .. 3;
      Suffix_Size : Natural range 0 .. 6;
      Zeros_Left  : Natural;
      Position    : Integer;
   begin
      Block.Count := 0;

      --  coeff_token (9.2.1).
      if Size > 4 and then Context >= 8 and then Part = Whole_Scan then
         declare
            Code : constant Natural := Natural (Shift_Right (Bits, 26));
         begin
            Skip (Source, 6);
            if Code = 3 then
               Total := 0;
               Trailing := 0;
            else
               Total := Code / 4 + 1;
               Trailing := Code mod 4;
               if Trailing > Total then
                  Source.Failed := True;
               end if;
            end if;
         end;
      elsif Size = 4 and then Shift_Right (Bits, 25) = 0 then
         --  The one code without a 1.
         Skip (Source, 7);
         Total := 4;
         Trailing := 3;
      else
         declare
            Class : constant Token_Class :=
              (if Size = 4 then 3 elsif Size = 8 then 4 elsif Context < 2 then 0 elsif Context < 4 then 1 else 2);
            Zeros : constant Natural := Leading_Zeros (Bits);
         begin
            if Zeros > 15 then
               Source.Failed := True;
               return;
            end if;
            declare
               Token : Symbol renames
                 Tokens (Class, Zeros * 8 + Natural (Shift_Right (Bits, 28 - Zeros) and 7));
            begin
               if Token.Bits = 0 then
                  Source.Failed := True;
                  return;
               end if;
               Skip (Source, Token.Bits);
               Total := Token.Total;
               Trailing := Token.Trailing;
            end;
         end;
      end if;
      if Part /= Whole_Scan and then not Source.Failed then
         declare
            Pair  : Token_Pair := (Total, Trailing);
            Found : Boolean;
         begin
            Renumber (Pair, Natural'Min (7, Context), Part.Last - Part.First + 1, Found);
            Total := Pair.Total;
            Trailing := Pair.Trailing;
            if not Found then
               Source.Failed := True;
            end if;
         end;
      end if;
      if Total = 0 or else Source.Failed then
         return;
      elsif Total > Space then
         Source.Failed := True;
         return;
      end if;

      --  Levels, last first (9.2.2); Block.Levels (Total) is the first in the stream.
      for I in 1 .. Trailing loop
         Block.Levels (Total + 1 - I) := (if Read_Flag (Source) then -1 else 1);
      end loop;
      Suffix_Size := (if Total > 10 and then Trailing < 3 then 1 else 0);
      for I in Trailing + 1 .. Total loop
         Bits := Peek (Source);
         declare
            Prefix : constant Natural := Leading_Zeros (Bits);
            Size_Of_Suffix : Natural;
            Code   : Natural;
            Level  : Integer;
         begin
            if Prefix > 24 then
               Source.Failed := True;
               return;
            end if;
            Skip (Source, Prefix + 1);
            Size_Of_Suffix :=
              (if Prefix = 14 and then Suffix_Size = 0 then 4 elsif Prefix >= 15 then Prefix - 3 else Suffix_Size);
            Code := Natural'Min (15, Prefix) * 2 ** Suffix_Size + Read (Source, Size_Of_Suffix);
            if Prefix >= 15 and then Suffix_Size = 0 then
               Code := Code + 15;
            end if;
            if Prefix >= 16 then
               Code := Code + 2 ** (Prefix - 3) - 4_096;
            end if;
            if I = Trailing + 1 and then Trailing < 3 then
               Code := Code + 2;
            end if;
            Level := (if Code mod 2 = 0 then (Code + 2) / 2 else -((Code + 1) / 2));
            Block.Levels (Total + 1 - I) := Level;
            if Suffix_Size = 0 then
               Suffix_Size := 1;
            end if;
            if abs Level > 3 * 2 ** (Suffix_Size - 1) and then Suffix_Size < 6 then
               Suffix_Size := Suffix_Size + 1;
            end if;
         end;
      end loop;

      --  Runs of zeros (9.2.3).
      if Total = Space then
         Zeros_Left := 0;
      else
         Bits := Peek (Source);
         declare
            Code : constant Short_Symbol :=
              (if Table_Size = 4 then Chroma_Zeros_Codes (Total + Lacking, Natural (Shift_Right (Bits, 29)))
               elsif Table_Size = 8 then Tall_Zeros_Codes (Total + Lacking, Natural (Shift_Right (Bits, 27)))
               else Zeros_Codes (Total + Lacking, Natural (Shift_Right (Bits, 23))));
         begin
            if Code.Bits = 0 or else Code.Value + Total > Space then
               Source.Failed := True;
               return;
            end if;
            Skip (Source, Code.Bits);
            Zeros_Left := Code.Value;
         end;
      end if;
      Position := Low + Zeros_Left + Total - 1;
      for I in reverse 1 .. Total loop
         Block.Positions (I) := Position;
         if I > 1 and then Zeros_Left > 0 then
            Bits := Peek (Source);
            declare
               Run : Natural;
            begin
               if Zeros_Left > 6 and then Shift_Right (Bits, 29) = 0 then
                  --  Runs of 7 to 14: 3 to 10 zeros, then a 1.
                  Run := Leading_Zeros (Bits) + 4;
                  Skip (Source, Run - 3);
               elsif Zeros_Left > 6 then
                  Run := 7 - Natural (Shift_Right (Bits, 29));
                  Skip (Source, 3);
               else
                  Run := Run_Codes (Zeros_Left, Natural (Shift_Right (Bits, 29))).Value;
                  Skip (Source, Run_Codes (Zeros_Left, Natural (Shift_Right (Bits, 29))).Bits);
               end if;
               if Run > Zeros_Left then
                  Source.Failed := True;
                  return;
               end if;
               Zeros_Left := Zeros_Left - Run;
               Position := Position - Run;
            end;
         end if;
         Position := Position - 1;
      end loop;
      if not Source.Failed then
         Block.Count := Total;
      end if;
   end Read_Block;

end Videolib.Internal.Codecs.AVC_Entropy;

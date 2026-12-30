with Ada.Numerics.Elementary_Functions;
with Ada.Unchecked_Deallocation;

package body Videolib.Internal.Encoders.AVC_Writing is

   use type Byte;
   use type Byte_Offset;
   use AVC_Tables;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   overriding procedure Finalize (Item : in out Bit_Writer) is
   begin
      Free (Item.Held);
   end Finalize;

   procedure Clear (W : in out Bit_Writer) is
   begin
      W.Fill := 0;
      W.Bits := 0;
      W.Count := 0;
   end Clear;

   procedure Reserve (W : in out Bit_Writer; Bytes : Positive) is
      Need : constant Byte_Offset := W.Fill + Byte_Offset (Bytes) + 16;
      More : Bytes_Access;
   begin
      if W.Held = null then
         W.Held := new Byte_Array (1 .. Byte_Offset'Max (Need, 65_536));
      elsif W.Held'Last < Need then
         More := new Byte_Array (1 .. Byte_Offset'Max (Need, 2 * W.Held'Last));
         More (1 .. W.Fill) := W.Held (1 .. W.Fill);
         Free (W.Held);
         W.Held := More;
      end if;
   end Reserve;

   procedure Drop_Bytes (W : in out Bit_Writer) is
   begin
      while W.Count >= 8 loop
         W.Fill := W.Fill + 1;
         W.Held (W.Fill) := Byte (Shift_Right (W.Bits, W.Count - 8) and 255);
         W.Count := W.Count - 8;
      end loop;
   end Drop_Bytes;

   procedure Put (W : in out Bit_Writer; Value : Natural; Bits : Natural) is
   begin
      W.Bits := Shift_Left (W.Bits, Bits) or Unsigned_64 (Value);
      W.Count := W.Count + Bits;
      if W.Count >= 32 then
         Drop_Bytes (W);
      end if;
   end Put;

   procedure Put_Flag (W : in out Bit_Writer; Value : Boolean) is
   begin
      Put (W, Boolean'Pos (Value), 1);
   end Put_Flag;

   --  The bits of a number without its leading zeros.
   function Size_Of (Value : Positive) return Positive is
      Result : Positive := 1;
      V      : Natural := Value / 2;
   begin
      while V > 0 loop
         Result := Result + 1;
         V := V / 2;
      end loop;
      return Result;
   end Size_Of;

   function UE_Bits (Value : Natural) return Positive is (2 * Size_Of (Value + 1) - 1);

   procedure Put_UE (W : in out Bit_Writer; Value : Natural) is
      Size : constant Positive := Size_Of (Value + 1);
   begin
      Put (W, 0, Size - 1);
      Put (W, Value + 1, Size);
   end Put_UE;

   procedure Put_SE (W : in out Bit_Writer; Value : Integer) is
   begin
      Put_UE (W, (if Value > 0 then 2 * Value - 1 else (-2) * Value));
   end Put_SE;

   procedure Finish (W : in out Bit_Writer) is
   begin
      Put (W, 1, 1);
      if W.Count mod 8 > 0 then
         Put (W, 0, 8 - W.Count mod 8);
      end if;
      Drop_Bytes (W);
   end Finish;

   procedure Align_With_Ones (W : in out Bit_Writer) is
   begin
      while W.Count mod 8 > 0 loop
         Put (W, 1, 1);
      end loop;
      Drop_Bytes (W);
   end Align_With_Ones;

   function Length_In_Bits (W : Bit_Writer) return Natural is (Natural (W.Fill) * 8 + W.Count);

   procedure Add_Unit (W : Bit_Writer; Header : Unsigned_8; Prefixed : Boolean; To : in out Byte_Lists.Byte_List) is
      Result : Bytes_Access := new Byte_Array (1 .. W.Fill + W.Fill / 2 + 8);
      Fill   : Byte_Offset := 1;
      Zeros  : Natural := 0;
   begin
      Result (1) := Byte (Header);
      for B of W.Held (1 .. W.Fill) loop
         if Zeros = 2 and then B <= 3 then
            Fill := Fill + 1;
            Result (Fill) := 3;
            Zeros := 0;
         end if;
         Fill := Fill + 1;
         Result (Fill) := B;
         Zeros := (if B = 0 then Zeros + 1 else 0);
      end loop;
      To.Add_BE ((if Prefixed then Unsigned_64 (Fill) else 1), 4);
      To.Add (Result (1 .. Fill));
      Free (Result);
   end Add_Unit;

   ---------------------------------------------------------------------------------------------------------------
   --  CAVLC

   type Code is record
      Value : Natural range 0 .. 65_535 := 0;
      Bits  : Natural range 0 .. 16 := 0;
   end record;

   function Code_Of (Word : Code_Word) return Code is
      Result : Code;
   begin
      for C of Word loop
         exit when C = ' ';
         Result := (Result.Value * 2 + (if C = '1' then 1 else 0), Result.Bits + 1);
      end loop;
      return Result;
   end Code_Of;

   type Token_Table is array (Natural range 0 .. 3, Natural range 0 .. 16, Natural range 0 .. 3) of Code;
   Tokens : constant Token_Table :=
     [for C in 0 .. 3 => [for T in 0 .. 16 => [for O in 0 .. 3 => Code_Of (Coeff_Token (C, T, O))]]];

   type Zeros_Table is array (Positive range 1 .. 15, Natural range 0 .. 15) of Code;
   Zero_Codes : constant Zeros_Table :=
     [for T in 1 .. 15 => [for Z in 0 .. 15 => Code_Of (Total_Zeros (T, Z))]];

   type Chroma_Zeros_Table is array (Positive range 1 .. 3, Natural range 0 .. 3) of Code;
   Chroma_Zero_Codes : constant Chroma_Zeros_Table :=
     [for T in 1 .. 3 => [for Z in 0 .. 3 => Code_Of (Chroma_Total_Zeros (T, Z))]];

   type Run_Table is array (Positive range 1 .. 7, Natural range 0 .. 14) of Code;
   Run_Codes : constant Run_Table := [for L in 1 .. 7 => [for R in 0 .. 14 => Code_Of (Run_Before (L, R))]];

   procedure Put (W : in out Bit_Writer; C : Code) is
   begin
      Put (W, C.Value, C.Bits);
   end Put;

   procedure Put_Levels (W : in out Bit_Writer; Levels : Level_Array; Context : Natural; Total : out Natural) is
      Size      : constant Positive := Levels'Length;
      type Values is array (Positive range 1 .. 16) of Integer;
      Value     : Values := [others => 0];   --  the last level first
      Run       : Values := [others => 0];   --  the zeros before it
      Count     : Natural := 0;
      Ones      : Natural := 0;
      Zeros     : Natural := 0;
      Suffix    : Natural;
      Left      : Natural;
   begin
      for I in reverse Levels'Range loop
         if Levels (I) /= 0 then
            Count := Count + 1;
            Value (Count) := Integer (Levels (I));
         elsif Count > 0 then
            Run (Count) := Run (Count) + 1;
            Zeros := Zeros + 1;
         end if;
      end loop;
      Total := Count;
      while Ones < Natural'Min (3, Count) and then abs Value (Ones + 1) = 1 loop
         Ones := Ones + 1;
      end loop;
      if Size > 4 and then Context >= 8 then
         Put (W, (if Count = 0 then 3 else (Count - 1) * 4 + Ones), 6);
      else
         Put (W, Tokens ((if Size = 4 then 3 elsif Context < 2 then 0 elsif Context < 4 then 1 else 2), Count, Ones));
      end if;
      if Count = 0 then
         return;
      end if;
      for K in 1 .. Ones loop
         Put_Flag (W, Value (K) < 0);
      end loop;
      Suffix := (if Count > 10 and then Ones < 3 then 1 else 0);
      for K in Ones + 1 .. Count loop
         declare
            V    : constant Integer := Value (K);
            Kept : Natural := (if V > 0 then 2 * V - 2 else (-2) * V - 1);
            Unit : constant Positive := 2 ** Suffix;
         begin
            if K = Ones + 1 and then Ones < 3 then
               Kept := Kept - 2;
            end if;
            if Suffix = 0 and then Kept < 14 then
               Put (W, 1, Kept + 1);
            elsif Suffix = 0 and then Kept < 30 then
               Put (W, 1, 15);
               Put (W, Kept - 14, 4);
            elsif Suffix > 0 and then Kept < 15 * Unit then
               Put (W, 1, Kept / Unit + 1);
               Put (W, Kept mod Unit, Suffix);
            else
               Kept := Kept - 15 * Unit - (if Suffix = 0 then 15 else 0);
               if Kept < 4_096 then
                  Put (W, 1, 16);
                  Put (W, Kept, 12);
               else
                  Put (W, 1, 17);
                  Put (W, Kept - 4_096, 13);
               end if;
            end if;
            if Suffix = 0 then
               Suffix := 1;
            end if;
            if abs V > 3 * 2 ** (Suffix - 1) and then Suffix < 6 then
               Suffix := Suffix + 1;
            end if;
         end;
      end loop;
      if Count < Size then
         if Size = 4 then
            Put (W, Chroma_Zero_Codes (Count, Zeros));
         else
            Put (W, Zero_Codes (Count, Zeros));
         end if;
      end if;
      Left := Zeros;
      for K in 1 .. Count - 1 loop
         exit when Left = 0;
         Put (W, Run_Codes (Natural'Min (7, Left), Run (K)));
         Left := Left - Run (K);
      end loop;
   end Put_Levels;

   ---------------------------------------------------------------------------------------------------------------
   --  CABAC

   procedure Set_Contexts (E : in out Arithmetic_Encoder; Column : Init_Column; QP : Natural) is
      D : AVC_Entropy.Arithmetic_Decoder;
   begin
      AVC_Entropy.Set_Contexts (D, Column, QP, Full => False);
      E.States := D.States;
   end Set_Contexts;

   procedure Start (E : in out Arithmetic_Encoder) is
   begin
      E.Low := 0;
      E.Extra := -1;
      E.Span := 510;
   end Start;

   --  Move the bits above the register, 8 at a time, into the writer. A carry goes into the bytes there.
   procedure Drop (E : in out Arithmetic_Encoder; W : in out Bit_Writer) is
      Top : Unsigned_64;
      K   : Byte_Offset;
   begin
      while E.Extra >= 8 loop
         Top := Shift_Right (E.Low, E.Extra + 2);
         E.Low := E.Low - Shift_Left (Top, E.Extra + 2);
         if Top >= 256 then
            K := W.Fill;
            while W.Held (K) = 255 loop
               W.Held (K) := 0;
               K := K - 1;
            end loop;
            W.Held (K) := W.Held (K) + 1;
         end if;
         W.Fill := W.Fill + 1;
         W.Held (W.Fill) := Byte (Top and 255);
         E.Extra := E.Extra - 8;
      end loop;
   end Drop;

   type Transition_Table is array (AVC_Entropy.Context_State) of AVC_Entropy.Context_State;

   After_MPS : constant Transition_Table :=
     [for S in AVC_Entropy.Context_State => (if S / 2 >= 62 then S else S + 2)];

   function Successor (S : AVC_Entropy.Context_State) return AVC_Entropy.Context_State is
      State : constant Natural := Natural (S / 2);
      MPS   : constant Natural := Natural (S mod 2);
   begin
      return AVC_Entropy.Context_State (Next_State_LPS (State) * 2 + (if State = 0 then 1 - MPS else MPS));
   end Successor;

   After_LPS : constant Transition_Table := [for S in AVC_Entropy.Context_State => Successor (S)];

   type Shift_Table is array (Natural range 0 .. 255) of Natural range 0 .. 8;
   Normal_Shift : constant Shift_Table :=
     [for S in 0 .. 255 =>
        (if S >= 128 then 1 elsif S >= 64 then 2 elsif S >= 32 then 3 elsif S >= 16 then 4 elsif S >= 8 then 5
         elsif S >= 4 then 6 elsif S >= 2 then 7 else 8)];

   procedure Shift (E : in out Arithmetic_Encoder; W : in out Bit_Writer; By : Natural)
     with Inline;

   procedure Shift (E : in out Arithmetic_Encoder; W : in out Bit_Writer; By : Natural) is
   begin
      E.Low := Shift_Left (E.Low, By);
      E.Extra := E.Extra + By;
      if E.Extra >= 32 then
         Drop (E, W);
      end if;
   end Shift;

   procedure Encode (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Context : Context_Index; Value : Bin) is
      State : constant AVC_Entropy.Context_State := E.States (Context);
      LPS   : constant Natural := LPS_Range (Natural (State / 2), (E.Span / 64) mod 4);
      Rest  : constant Natural := E.Span - LPS;
   begin
      if Value = Natural (State mod 2) then
         E.States (Context) := After_MPS (State);
         if Rest < 256 then
            E.Span := 2 * Rest;
            Shift (E, W, 1);
         else
            E.Span := Rest;
         end if;
      else
         E.States (Context) := After_LPS (State);
         E.Low := E.Low + Unsigned_64 (Rest);
         E.Span := LPS * 2 ** Normal_Shift (LPS);
         Shift (E, W, Normal_Shift (LPS));
      end if;
   end Encode;

   procedure Bypass (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Value : Bin) is
   begin
      E.Low := 2 * E.Low + (if Value = 1 then Unsigned_64 (E.Span) else 0);
      E.Extra := E.Extra + 1;
      if E.Extra >= 32 then
         Drop (E, W);
      end if;
   end Bypass;

   procedure Encode_End (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Value : Bin) is
      Bits : Natural;
   begin
      E.Span := E.Span - 2;
      if Value = 0 then
         if E.Span < 256 then
            E.Span := 2 * E.Span;
            Shift (E, W, 1);
         end if;
         return;
      end if;
      --  Clause 9.3.4.5: the register is shifted by 7, its upper two bits follow and a 1.
      E.Low := E.Low + Unsigned_64 (E.Span);
      Shift (E, W, 7);
      E.Low := (Shift_Right (E.Low, 7) or 1);
      Bits := E.Extra + 3;
      --  Fill the last byte with zeros; what is above the register is then all that Low holds.
      if Bits mod 8 > 0 then
         E.Low := Shift_Left (E.Low, 8 - Bits mod 8);
         Bits := Bits + 8 - Bits mod 8;
      end if;
      E.Low := Shift_Left (E.Low, 10);
      E.Extra := Bits;
      Drop (E, W);
   end Encode_End;

   type Category_Offsets is array (AVC_Entropy.Block_Category range 0 .. 5) of Context_Index;
   --  Tables 9-34 and 9-40 together, for frame macroblocks.
   Significant_Base : constant Category_Offsets := [105, 105 + 15, 105 + 29, 105 + 44, 105 + 47, 402];
   Last_Base        : constant Category_Offsets := [166, 166 + 15, 166 + 29, 166 + 44, 166 + 47, 417];
   Level_Base       : constant Category_Offsets := [227, 227 + 10, 227 + 20, 227 + 30, 227 + 39, 426];

   function Significant_Context (Category : AVC_Entropy.Block_Category; Position : Natural) return Context_Index is
     (Significant_Base (Category) + (if Category = 5 then Significant_8x8 (Position) else Position));
   function Last_Context (Category : AVC_Entropy.Block_Category; Position : Natural) return Context_Index is
     (Last_Base (Category) + (if Category = 5 then Last_8x8 (Position) else Position));
   function Level_Context (Category : AVC_Entropy.Block_Category) return Context_Index is (Level_Base (Category));

   procedure Put_Levels
     (E : in out Arithmetic_Encoder; W : in out Bit_Writer; Category : AVC_Entropy.Block_Category;
      Levels : Level_Array)
   is
      First   : constant Natural := Levels'First;
      Last    : Natural := Levels'Last;
      Base    : constant Context_Index := Level_Base (Category);
      Ones    : Natural := 0;
      Greater : Natural := 0;
   begin
      while Levels (Last) = 0 loop
         Last := Last - 1;
      end loop;
      for I in First .. Natural'Min (Last, Levels'Last - 1) loop
         Encode (E, W, Significant_Context (Category, I - First), Boolean'Pos (Levels (I) /= 0));
         if Levels (I) /= 0 then
            Encode (E, W, Last_Context (Category, I - First), Boolean'Pos (I = Last));
         end if;
      end loop;
      for I in reverse First .. Last loop
         if Levels (I) /= 0 then
            declare
               Rest     : Natural := Natural (abs Levels (I)) - 1;
               Lead     : constant Context_Index := Base + (if Greater > 0 then 0 else Natural'Min (4, 1 + Ones));
               Others_Context : constant Context_Index :=
                 Base + 5 + Natural'Min ((if Category = AVC_Entropy.Chroma_DC then 3 else 4), Greater);
               Exponent : Natural := 0;
            begin
               if Rest = 0 then
                  Encode (E, W, Lead, 0);
                  Ones := Ones + 1;
               else
                  Encode (E, W, Lead, 1);
                  for K in 2 .. Natural'Min (14, Rest) loop
                     Encode (E, W, Others_Context, 1);
                  end loop;
                  if Rest < 14 then
                     Encode (E, W, Others_Context, 0);
                  else
                     Rest := Rest - 14;
                     while Rest >= 2 ** Exponent loop
                        Bypass (E, W, 1);
                        Rest := Rest - 2 ** Exponent;
                        Exponent := Exponent + 1;
                     end loop;
                     Bypass (E, W, 0);
                     for B in reverse 0 .. Exponent - 1 loop
                        Bypass (E, W, (Rest / 2 ** B) mod 2);
                     end loop;
                  end if;
                  Greater := Greater + 1;
               end if;
               Bypass (E, W, Boolean'Pos (Levels (I) < 0));
            end;
         end if;
      end loop;
   end Put_Levels;

   ---------------------------------------------------------------------------------------------------------------
   --  Costs

   type State_Costs is array (AVC_Entropy.Context_State, Bin) of Natural range 0 .. 4_095;

   --  The least probable symbol has the probability 0.5 * A ** State with A = (0.01875 / 0.5) ** (1 / 63) (9.3.1.2).
   function Build_Costs return State_Costs is
      use Ada.Numerics.Elementary_Functions;
      Result : State_Costs;
      P      : Float;
   begin
      for S in Result'Range (1) loop
         P := 0.5 * (0.01875 / 0.5) ** (Float (S / 2) / 63.0);
         for V in Bin loop
            Result (S, V) :=
              Natural (256.0 * abs Log ((if V = Natural (S mod 2) then 1.0 - P else P), 2.0));
         end loop;
      end loop;
      return Result;
   end Build_Costs;

   Cost_By_State : constant State_Costs := Build_Costs;

   function Costs_Of (States : AVC_Entropy.Context_States) return Bin_Costs is
      Result : Bin_Costs;
   begin
      for C in Context_Index loop
         Result (C, 0) := Cost_By_State (States (C), 0);
         Result (C, 1) := Cost_By_State (States (C), 1);
      end loop;
      return Result;
   end Costs_Of;

   function Level_Costs
     (Costs : Bin_Costs; Category : AVC_Entropy.Block_Category; Levels : Level_Array) return Cost
   is
      First   : constant Natural := Levels'First;
      Last    : Integer := Levels'Last;
      Base    : constant Context_Index := Level_Base (Category);
      Ones    : Natural := 0;
      Greater : Natural := 0;
      Sum     : Cost := 0;
   begin
      while Last >= First and then Levels (Last) = 0 loop
         Last := Last - 1;
      end loop;
      if Last < First then
         return 0;
      end if;
      for I in reverse First .. Last loop
         if Levels (I) = 0 then
            Sum := Sum + Costs (Significant_Context (Category, I - First), 0);
         else
            if I < Levels'Last then
               Sum := Sum + Costs (Significant_Context (Category, I - First), 1)
                 + Costs (Last_Context (Category, I - First), Boolean'Pos (I = Last));
            end if;
            declare
               Rest : constant Natural := Natural (abs Levels (I)) - 1;
               Lead : constant Context_Index := Base + (if Greater > 0 then 0 else Natural'Min (4, 1 + Ones));
               Others_Context : constant Context_Index :=
                 Base + 5 + Natural'Min ((if Category = AVC_Entropy.Chroma_DC then 3 else 4), Greater);
            begin
               if Rest = 0 then
                  Sum := Sum + Costs (Lead, 0) + One_Bit;
                  Ones := Ones + 1;
               else
                  Sum := Sum + Costs (Lead, 1) + One_Bit + (Natural'Min (14, Rest) - 1) * Costs (Others_Context, 1);
                  if Rest < 14 then
                     Sum := Sum + Costs (Others_Context, 0);
                  else
                     Sum := Sum + One_Bit * UE_Bits (Rest - 14);
                  end if;
                  Greater := Greater + 1;
               end if;
            end;
         end if;
      end loop;
      return Sum;
   end Level_Costs;

end Videolib.Internal.Encoders.AVC_Writing;

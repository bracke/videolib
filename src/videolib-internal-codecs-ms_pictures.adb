with Interfaces;
with Videolib.Diagnostics;
with Videolib.Internal.Codecs.MPEG4_Pictures;
with Videolib.Internal.Codecs.MPEG4_Tables;
with Videolib.Internal.Codecs.MPEG4_Texture;
with Videolib.Internal.Codecs.MS_Tables;

package body Videolib.Internal.Codecs.MS_Pictures is

   use Interfaces;
   use MPEG4_Bits;
   use MPEG4_Frames;
   use MPEG4_Pictures;
   use MPEG4_Tables;
   use MPEG4_Texture;
   use MS_Tables;

   --  0, 10 or 11.
   function Read_Choice (S : in out Bit_Source) return Natural is
     (if not Flag (S) then 0 elsif not Flag (S) then 1 else 2);

   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Version;
      Rows   : Positive;
      State  : in out Memory;
      Header : out Picture_Header;
      Valid  : out Boolean)
   is
      Kind, Q, Slices : Natural;
   begin
      Header := (others => <>);
      Valid := False;
      if Form = First then
         if Unsigned_32'(Read (S, 32)) /= 16#0000_0100# then
            return;
         end if;
         --  The picture's number.
         Skip (S, 5);
      end if;
      Kind := Read (S, 2);
      Q := Read (S, 5);
      if Kind > 1 or else Q = 0 then
         return;
      end if;
      Header.Intra := Kind = 0;
      Header.Quantizer := Q;
      if Header.Intra then
         Slices := Read (S, 5);
         if Form = First then
            State.Slice_Rows := Slices;
         elsif Slices > 16#16# then
            State.Slice_Rows := Rows / (Slices - 16#16#);
         else
            return;
         end if;
         if State.Slice_Rows not in 1 .. Rows then
            State.Slice_Rows := 0;
            return;
         end if;
         if Form = Third then
            Header.Chroma_Table := Read_Choice (S);
            Header.Luma_Table := Read_Choice (S);
            Header.Second_DC := Flag (S);
         end if;
         State.Rounding := 1;
      else
         Header.Skips := Form = First or else Flag (S);
         if Form = Third then
            Header.Luma_Table := Read_Choice (S);
            Header.Chroma_Table := Header.Luma_Table;
            Header.Second_DC := Flag (S);
            Header.Second_Moves := Flag (S);
         end if;
         State.Rounding := (if State.Alternating then 1 - State.Rounding else 0);
      end if;
      Valid := not S.Overrun;
   end Read_Header;

   procedure Decode
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Form   : Version;
      Header : Picture_Header;
      State  : in out Memory;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Columns : constant Positive := F.Pool.Columns;
      States  : State_Grid renames F.Pool.Pool (F.Target).States.all;
      MB      : Macroblock renames F.MB;
      Valid   : Boolean := True;

      Luma_Step   : constant Positive := (if Form = Third then Luma_Scale (Header.Quantizer) else 8);
      Chroma_Step : constant Positive := (if Form = Third then Chroma_Scale (Header.Quantizer) else 8);

      --  Version 1 predicts a DC value from the one before it in its plane.
      type Plane_Values is array (Plane_Number) of Integer;
      Last_DC : Plane_Values := [others => 128];

      function Plane_Of (Block : Block_Number) return Plane_Number is (if Block < 4 then 1 else Block - 2);

      --  Bit 5 of a pattern is for block 0.
      function Is_Set (Pattern : Natural; Block : Block_Number) return Boolean is
        ((Pattern / 2 ** (5 - Block)) mod 2 = 1);

      ------------------------------------------------------------------------------------------------------------
      --  Blocks.

      --  The difference of a DC value to its prediction.
      procedure Read_DC_Difference (Block : Block_Number; Value : out Integer) is
         Bits   : constant Positive := (if Block < 4 then 11 else 12);
         Symbol : Natural;
         Size   : Symbol_Entry;
      begin
         if Form = Third then
            if Block < 4 then
               Read_Code (S, (if Header.Second_DC then Second_Luma_Book else First_Luma_Book), Symbol, Valid);
            else
               Read_Code (S, (if Header.Second_DC then Second_Chroma_Book else First_Chroma_Book), Symbol, Valid);
            end if;
            Value := (if Symbol = 119 then Read (S, 8) else Symbol);
            if Symbol > 0 and then Flag (S) then
               Value := -Value;
            end if;
         else
            --  The codes of MPEG-4 with zeros and ones exchanged.
            Size :=
              (if Block < 4 then Luma_Size_Lookup (2 ** Bits - 1 - Peek (S, Bits))
               else Chroma_Size_Lookup (2 ** Bits - 1 - Peek (S, Bits)));
            Skip (S, Natural (Size.Length));
            Valid := Valid and then Size.Length > 0 and then Size.Symbol <= 9;
            Value := Read (S, Natural (Size.Symbol));
            if Size.Symbol > 0 and then Value < 2 ** Natural (Size.Symbol - 1) then
               Value := Value - 2 ** Natural (Size.Symbol) + 1;
            end if;
            if Size.Symbol > 8 then
               Skip (S, 1);
            end if;
         end if;
      end Read_DC_Difference;

      --  Predict a DC value, in steps; Above says whether from the block above.
      procedure Predict_Steps
        (Index : Natural; Block : Block_Number; Step : Positive; Value : out Natural; Above : out Boolean)
      is
         function DC (Right, Down : Integer; B : Block_Number) return Natural is
           (((if (Right = 0 and then Down = 0) or else Near (F, Index, Right, Down)
              then F.Pool.Edges (Index + Right + Down * Columns) (B).DC else 1_024) + Step / 2) / Step);

         A, B, C : Natural;
      begin
         case Block is
            when 0 => A := DC (-1, 0, 1); B := DC (-1, -1, 3); C := DC (0, -1, 2);
            when 1 => A := DC (0, 0, 0); B := DC (0, -1, 2); C := DC (0, -1, 3);
            when 2 => A := DC (-1, 0, 3); B := DC (-1, 0, 1); C := DC (0, 0, 0);
            when 3 => A := DC (0, 0, 2); B := DC (0, 0, 0); C := DC (0, 0, 1);
            when others => A := DC (-1, 0, Block); B := DC (-1, -1, Block); C := DC (0, -1, Block);
         end case;
         --  Unlike in MPEG-4 a tie goes to the block above.
         Above := abs (A - B) <= abs (B - C);
         Value := (if Above then C else A);
      end Predict_Steps;

      procedure Read_Intra_Block (Index : Natural; Block : Block_Number; Coded, Predicted : Boolean) is
         Step   : constant Positive := (if Block < 4 then Luma_Step else Chroma_Step);
         Style  : constant Escape_Style := (if Form = First then Short else Swapped);
         Levels : Level_Block := [others => 0];
         Above  : Boolean := False;
         Around : Natural;
         Value  : Integer;
      begin
         Read_DC_Difference (Block, Value);
         if Form = First then
            Value := Confined (Value + Last_DC (Plane_Of (Block)));
            Last_DC (Plane_Of (Block)) := Value;
         else
            Predict_Steps (Index, Block, Step, Around, Above);
            Value := Confined (Value + Around);
         end if;
         F.Pool.Edges (Index) (Block).DC := Integer'Max (0, Integer'Min (4_095, Value * Step));
         if Coded and then Valid then
            declare
               Scan : constant Scan_Table :=
                 (if not Predicted then Zigzag_Scan elsif Above then Horizontal_Scan else Vertical_Scan);
            begin
               case (if Block < 4 then Header.Luma_Table else Header.Chroma_Table + 3) is
                  when 0      => Read_Events (S, Low_Intra_Table, Style, Scan, 1, Levels, Valid);
                  when 1      => Read_Events (S, High_Intra_Table, Style, Scan, 1, Levels, Valid);
                  when 2      => Read_Events (S, Intra_Table, Style, Scan, 1, Levels, Valid);
                  when 3      => Read_Events (S, Low_Inter_Table, Style, Scan, 1, Levels, Valid);
                  when 4      => Read_Events (S, High_Inter_Table, Style, Scan, 1, Levels, Valid);
                  when others => Read_Events (S, Inter_Table, Style, Scan, 1, Levels, Valid);
               end case;
            end;
         end if;
         Levels (0) := Value;
         Predict_AC (F, Index, Block, Predicted, Above, Levels);
         Scale_H263 (Levels, F.Quantizer, Step, MB.Blocks (Block));
      end Read_Intra_Block;

      procedure Read_Inter_Blocks (Pattern : Natural) is
         Style : constant Escape_Style :=
           (case Form is when First => Short, when Second => Swapped, when Third => Swapped_Longer);
      begin
         for Block in Block_Number loop
            MB.Coded (Block) := Is_Set (Pattern, Block);
            if MB.Coded (Block) and then Valid then
               declare
                  Levels : Level_Block := [others => 0];
               begin
                  case Header.Luma_Table is
                     when 0      => Read_Events (S, Low_Inter_Table, Style, Zigzag_Scan, 0, Levels, Valid);
                     when 1      => Read_Events (S, High_Inter_Table, Style, Zigzag_Scan, 0, Levels, Valid);
                     when others => Read_Events (S, Inter_Table, Style, Zigzag_Scan, 0, Levels, Valid);
                  end case;
                  Scale_H263 (Levels, F.Quantizer, 0, MB.Blocks (Block));
               end;
            end if;
         end loop;
      end Read_Inter_Blocks;

      ------------------------------------------------------------------------------------------------------------
      --  Macroblocks.

      --  A sum of vector components is brought back into range once.
      function Wrapped (Value : Integer) return Component is
        (if Value <= -64 then Value + 64 elsif Value >= 64 then Value - 64 else Value);

      procedure Read_Vector (Index : Natural; Item : out Vector) is
         Guess  : constant Vector := Predicted_Vector (F, Index, 0, [others => Zero], Rules_H263);
         Symbol : Natural;
         X, Y   : Integer;

         function Difference return Integer is
            Size : Natural;
         begin
            Read_Symbol (S, Vector_Lookup, 12, Size, Valid);
            return (if Size > 0 and then Flag (S) then -Size else Size);
         end Difference;
      begin
         if Form = Third then
            Read_Code (S, (if Header.Second_Moves then Second_Vector_Book else First_Vector_Book), Symbol, Valid);
            declare
               Found : constant Vector_Code :=
                 (if Header.Second_Moves then Second_Vectors (Symbol) else First_Vectors (Symbol));
            begin
               X := Found.X;
               Y := Found.Y;
            end;
            if X = 0 and then Y = 0 then
               X := Read (S, 6);
               Y := Read (S, 6);
            end if;
            X := X - 32;
            Y := Y - 32;
         else
            X := Difference;
            Y := Difference;
         end if;
         Item := (Wrapped (Guess.X + X), Wrapped (Guess.Y + Y));
      end Read_Vector;

      --  Luma patterns of intra pictures are predicted from the blocks around.
      procedure Settle_Pattern (Index : Natural; Pattern : in out Natural) is
         Own : Quarter_Flags renames States (Index).Coded;

         function Coded (Right, Down : Integer; B : Quarter) return Boolean is
           ((Index mod Columns) + Right >= 0 and then Index + Right + Down * Columns >= 0
            and then States (Index + Right + Down * Columns).Coded (B));

         Left, Corner, Above : Boolean;
      begin
         for Block in Quarter loop
            case Block is
               when 0 => Left := Coded (-1, 0, 1); Corner := Coded (-1, -1, 3); Above := Coded (0, -1, 2);
               when 1 => Left := Own (0); Corner := Coded (0, -1, 2); Above := Coded (0, -1, 3);
               when 2 => Left := Coded (-1, 0, 3); Corner := Coded (-1, 0, 1); Above := Own (0);
               when 3 => Left := Own (2); Corner := Own (0); Above := Own (1);
            end case;
            Own (Block) := Is_Set (Pattern, Block) xor (if Corner = Above then Left else Above);
         end loop;
         Pattern := Pattern mod 4;
         for Block in Quarter loop
            if Own (Block) then
               Pattern := Pattern + 2 ** (5 - Block);
            end if;
         end loop;
      end Settle_Pattern;

      procedure Read_Macroblock (Index : Natural) is
         Symbol, Luma : Natural;
         Pattern      : Natural;
         Predicted    : Boolean := False;
         Item         : Vector;
      begin
         MB.Field_DCT := False;
         if Header.Skips and then not Header.Intra and then Flag (S) then
            MB.Intra := False;
            MB.Used := [Forward => True, Backward => False];
            MB.Coded := [others => False];
            MB.Movement (Forward) := (others => <>);
            Note_Motion (F, Index, MB.Movement (Forward), Skipped => True);
            Finish_Macroblock (F, Index);
            return;
         end if;
         if Form = Third then
            if Header.Intra then
               Read_Code (S, Intra_Pattern_Book, Pattern, Valid);
               MB.Intra := True;
            else
               Read_Code (S, Inter_Pattern_Book, Symbol, Valid);
               MB.Intra := Symbol < 64;
               Pattern := Symbol mod 64;
            end if;
         else
            if Form = Second then
               Read_Code (S, (if Header.Intra then Second_Intra_Type_Book else Second_Type_Book), Symbol, Valid);
            elsif Header.Intra then
               Read_Symbol (S, Intra_Type_Lookup, 9, Symbol, Valid);
               Valid := Valid and then Symbol < 4;
            else
               Read_Symbol (S, Inter_Type_Lookup, 13, Symbol, Valid);
               Valid := Valid and then Symbol < 8;
            end if;
            MB.Intra := Header.Intra or else Symbol >= 4;
            if Form = Second and then MB.Intra then
               Predicted := Flag (S);
            end if;
            Read_Symbol (S, Pattern_Lookup, 6, Luma, Valid);
            if (if MB.Intra then Form = First and then not Header.Intra
                else Form = First or else Symbol mod 4 /= 3)
            then
               Luma := 15 - Luma mod 16;
            end if;
            Pattern := 4 * Luma + Symbol mod 4;
         end if;
         if not Valid then
            return;
         end if;

         if MB.Intra then
            if Form = Third then
               Predicted := Flag (S);
            end if;
            Note_Intra (F, Index);
            if Form = Third and then Header.Intra then
               Settle_Pattern (Index, Pattern);
            end if;
            for Block in Block_Number loop
               exit when not Valid;
               Read_Intra_Block (Index, Block, Is_Set (Pattern, Block), Predicted);
            end loop;
         else
            Read_Vector (Index, Item);
            MB.Used := [Forward => True, Backward => False];
            MB.Movement (Forward) := (Vectors => [0 => Item, others => Zero], others => <>);
            Note_Motion (F, Index, MB.Movement (Forward));
            Read_Inter_Blocks (Pattern);
         end if;
         if Valid then
            Finish_Macroblock (F, Index);
         end if;
      end Read_Macroblock;

      Index : Natural := 0;
      Spare : constant := 8;
   begin
      Status := Ok;
      F.Quantizer := Header.Quantizer;
      Start_Picture (F);
      while Index < Total (F.Pool) and then Valid loop
         if Index mod Columns = 0 then
            Work_Budget.Charge (Env.Work, Natural_64 (Columns) * 384, Status);
            if Status /= Ok then
               return;
            end if;
            Last_DC := [others => 128];
            if Index > 0 and then State.Slice_Rows > 0 and then (Index / Columns) mod State.Slice_Rows = 0 then
               F.Segment := F.Segment + 1;
            end if;
         end if;
         Read_Macroblock (Index);
         Index := Index + 1;
         Valid := Valid and then not S.Overrun;
      end loop;
      if not Valid then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Codec_Bad_Bitstream,
            Detail => "Microsoft MPEG-4: damaged at macroblock" & Natural'Image (Natural'Max (Index, 1) - 1));
         Status := Malformed;
      elsif Header.Intra then
         --  An intra picture ends with the picture and bit rates and, in version 3, the kind of rounding. Longer
         --  remains say nothing.
         if Form < Third or else Left (S) < 17 then
            State.Alternating := False;
         elsif Left (S) < 17 + Spare then
            Skip (S, 16);
            State.Alternating := Flag (S);
         end if;
      end if;
   end Decode;

end Videolib.Internal.Codecs.MS_Pictures;

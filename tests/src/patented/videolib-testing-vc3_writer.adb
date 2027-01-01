with Ada.Numerics;
with Ada.Numerics.Long_Elementary_Functions;
with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Codecs.VC3_Tables;

package body Videolib.Testing.VC3_Writer is

   use Interfaces;
   use type Ada.Streams.Stream_Element_Offset;
   use Videolib.Internal.Codecs.VC3_Tables;

   procedure Release is new Ada.Unchecked_Deallocation (Plane, Plane_Access);

   type Tables_Access is access All_Tables;
   Codes : constant Tables_Access := new All_Tables'(Make_Tables);

   type Block is array (Natural range 0 .. 63) of Long_Float;

   Cosines : array (Natural range 0 .. 7, Natural range 0 .. 7) of Long_Float;

   procedure Free (Item : in out Picture) is
   begin
      Release (Item.Planes);
   end Free;

   --  The inverse transform as the standard writes it: rows, then columns.
   function Inverse (Item : Block) return Block is
      Half, Result : Block;
      Sum          : Long_Float;
   begin
      for V in 0 .. 7 loop
         for X in 0 .. 7 loop
            Sum := 0.0;
            for U in 0 .. 7 loop
               Sum := Sum + Cosines (X, U) * Item (8 * V + U);
            end loop;
            Half (8 * V + X) := Sum;
         end loop;
      end loop;
      for X in 0 .. 7 loop
         for Y in 0 .. 7 loop
            Sum := 0.0;
            for V in 0 .. 7 loop
               Sum := Sum + Cosines (Y, V) * Half (8 * V + X);
            end loop;
            Result (8 * Y + X) := Sum;
         end loop;
      end loop;
      return Result;
   end Inverse;

   --  Where the K-th coefficient of the scan is.
   function Zig_Zag (K : Natural) return Natural is
      Left : Integer := K;
      Size : Natural;
   begin
      for Diagonal in 0 .. 14 loop
         Size := (if Diagonal < 8 then Diagonal + 1 else 15 - Diagonal);
         if Left < Size then
            declare
               First : constant Natural := Natural'Max (0, Diagonal - 7);
               --  Odd diagonals go down, even ones up.
               Row   : constant Natural :=
                 (if Diagonal mod 2 = 1 then First + Left else First + Size - 1 - Left);
            begin
               return 8 * Row + Diagonal - Row;
            end;
         end if;
         Left := Left - Size;
      end loop;
      return 63;
   end Zig_Zag;

   procedure Write (Item : Spec; Packet : out Videolib_Fixtures.Builder; Want : out Picture) is
      Kind     : constant Compression := Compression_Of (Item.Id);
      Tables   : Set_Tables renames Codes (Kind.Codes);
      New_Kind : constant Boolean := Item.Id >= 1270;
      Fields   : constant Positive := (if Kind.Unit_Size > 0 then 2 else 1);
      Lines    : constant Positive := Item.Height / Fields;
      Rows     : constant Positive := (Lines + 15) / 16;
      Columns  : constant Positive := (Item.Width + 15) / 16;
      Middle   : constant Long_Float := 2.0 ** (Item.Bits - 1);
      Highest  : constant Long_Float := 2.0 ** Item.Bits - 1.0;
      Random   : Unsigned_64 := 16#9E37_79B9_7F4A_7C15# * Unsigned_64 (Item.Seed);
      Bits     : Videolib_Fixtures.Builder;
      Cache    : Unsigned_64 := 0;
      Held     : Natural := 0;

      function Next (Bound : Positive) return Natural is
      begin
         Random := Random xor Shift_Left (Random, 13);
         Random := Random xor Shift_Right (Random, 7);
         Random := Random xor Shift_Left (Random, 17);
         return Natural (Shift_Right (Random, 16) mod Unsigned_64 (Bound));
      end Next;

      procedure Put (Value, Size : Natural) is
      begin
         for K in reverse 0 .. Size - 1 loop
            Cache := 2 * Cache + (Shift_Right (Unsigned_64 (Value), K) and 1);
            Held := Held + 1;
            if Held = 8 then
               Bits.U8 (Natural (Cache));
               Cache := 0;
               Held := 0;
            end if;
         end loop;
      end Put;

      --  Put the code of a meaning.
      procedure Put_Code (Table : Short_Codes; Symbol : Natural) is
      begin
         for K in Table'Range loop
            if Table (K).Length > 0 and then Natural (Table (K).Symbol) = Symbol then
               Put (Natural (Shift_Right (K, 10 - Natural (Table (K).Length))), Natural (Table (K).Length));
               return;
            end if;
         end loop;
         raise Program_Error with "no code for" & Symbol'Image;
      end Put_Code;

      procedure Put_Amplitude (Symbol : Natural) is
      begin
         for K in Tables.Amplitude.Long'Range loop
            if Tables.Amplitude.Long (K).Length > 0 and then Natural (Tables.Amplitude.Long (K).Symbol) = Symbol then
               Put (Natural (Shift_Right (K, 16 - Natural (Tables.Amplitude.Long (K).Length))),
                    Natural (Tables.Amplitude.Long (K).Length));
               return;
            end if;
         end loop;
         Put_Code (Tables.Amplitude.Short, Symbol);
      end Put_Amplitude;

      --  Make a block, write it and give its samples.
      procedure Make_Block
        (Weights : Weight_Table; Scale : Positive; Before : in out Integer; Result : out Block)
      is
         Freq  : Block := [others => 0.0];
         --  Around the middle of the range.
         DC    : constant Integer :=
           (if Item.Fill < 6 then Integer'Max (-500, Integer'Min (500, Before + Next (60) - 30))
            else (Next (2 ** (Item.Bits + 2)) - 2 ** (Item.Bits + 1)) / (if Item.Bits = 12 then 4 else 1));
         Step  : constant Integer := DC - Before;
         Size  : Natural := 0;
         Place : Natural := 0;
      begin
         while 2 ** Size <= abs Step loop
            Size := Size + 1;
         end loop;
         Put_Code (Tables.DC, Size);
         if Size > 0 then
            Put ((if Step > 0 then Step else Step + 2 ** Size - 1), Size);
         end if;
         Before := DC;
         Freq (0) := Long_Float (DC);
         loop
            declare
               Run       : constant Natural := (if Next (3) = 0 then 1 + Next (20) else 0);
               --  Few are large.
               Amplitude : constant Positive :=
                 1 + (case Next (24) is when 0 => Next (100), when 1 .. 4 => Next (12), when others => Next (3));
               Negative  : constant Boolean := Next (2) = 1;
               Weight    : Integer;
               Level     : Integer;
            begin
               exit when Place + Run + 1 > 63 or else Next (Item.Fill) = 0;
               Put_Amplitude
                 (1 + (Amplitude - 1) mod 64 + (if Run > 0 then 64 else 0) + (if Amplitude > 64 then 128 else 0));
               Put (Boolean'Pos (Negative), 1);
               if Amplitude > 64 then
                  Put ((Amplitude - 1) / 64, (if Item.Bits = 8 then 4 else 6));
               end if;
               if Run > 0 then
                  Put_Code (Tables.Run, Run);
               end if;
               Place := Place + Run + 1;
               Weight := Integer (Weights (Zig_Zag (Place))) * Scale;
               Level := Amplitude * Weight + Weight / 2;
               if Integer (Weights (Zig_Zag (Place))) /= Integer (Kind.Divisor) then
                  Level := Level + Integer (Kind.Divisor) / 2;
               end if;
               Level := Level / Integer (Kind.Divisor);
               Freq (Zig_Zag (Place)) := Long_Float (if Negative then -Level else Level);
            end;
         end loop;
         Put_Amplitude (0);
         if Item.Bits = 12 then
            for F of Freq loop
               F := 4.0 * F;
            end loop;
         end if;
         Result := Inverse (Freq);
         for V of Result loop
            V := Long_Float'Max (0.0, Long_Float'Min (Highest, V + Middle));
         end loop;
      end Make_Block;

      procedure Set (Plane_Of, X, Y : Natural; Value : Long_Float) is
      begin
         if Y < Want.Lines and then X < Want.Pitch then
            Want.Planes ((Plane_Of - 1) * Want.Pitch * Want.Lines + Y * Want.Pitch + X) := Value;
         end if;
      end Set;

      procedure Write_Unit (Field : Natural) is
         Data    : Videolib_Fixtures.Builder;
         Starts  : array (0 .. Rows - 1) of Natural;
         Before  : array (0 .. 2) of Integer;
         Size    : constant Positive := Integer'Max (640, 16#170# + 4 * Rows);
         Scale   : Positive;
         Flag    : Natural;
         Blocks  : array (0 .. 11) of Block;
         Count   : constant Positive := (case Item.Chroma is when Half => 8, when Quarter => 6, when Full => 12);

         --  Put a block into the frame.
         procedure Show (Plane_Of, X, Line : Natural; Each : Positive; Content : Block) is
         begin
            for J in 0 .. 7 loop
               for I in 0 .. 7 loop
                  Set (Plane_Of, X + I, Field + Fields * (Line + J * Each), Content (8 * J + I));
               end loop;
            end loop;
         end Show;

         procedure Show_Macroblock (Column, Row : Natural) is
            X     : constant Natural := 16 * Column;
            Line  : constant Natural := 16 * Row;
            Apart : constant Boolean := Item.Mixed and then Flag = 1;
            Each  : constant Positive := (if Apart then 2 else 1);
            Lower : constant Natural := Line + (if Apart then 1 else 8);
         begin
            if Item.Chroma = Full then
               for K in 0 .. 3 loop
                  declare
                     At_X : constant Natural := X + 8 * (K mod 2);
                     At_Y : constant Natural := Line + 8 * (K / 2);
                     A    : Block renames Blocks (6 * (K / 2) + K mod 2);
                     B    : Block renames Blocks (6 * (K / 2) + K mod 2 + 2);
                     C    : Block renames Blocks (6 * (K / 2) + K mod 2 + 4);
                     R, G, Bl : Block;
                     --  A step of chroma of limited range, in steps of luma (Rec. ITU-R BT.709).
                     Ratio : constant Long_Float := 876.0 / 896.0;
                  begin
                     if not Item.RGB then
                        Show (1, At_X, At_Y, 1, A);
                        Show (2, At_X, At_Y, 1, B);
                        Show (3, At_X, At_Y, 1, C);
                     elsif Flag = 0 then
                        Show (3, At_X, At_Y, 1, A);
                        Show (1, At_X, At_Y, 1, B);
                        Show (2, At_X, At_Y, 1, C);
                     else
                        for P in Block'Range loop
                           R (P) := A (P) + Ratio * 1.5748 * (C (P) - Middle);
                           Bl (P) := A (P) + Ratio * 1.8556 * (B (P) - Middle);
                           G (P) := A (P) - Ratio * (1.5748 * 0.2126 * (C (P) - Middle)
                                                     + 1.8556 * 0.0722 * (B (P) - Middle)) / 0.7152;
                           R (P) := Long_Float'Max (0.0, Long_Float'Min (Highest, R (P)));
                           G (P) := Long_Float'Max (0.0, Long_Float'Min (Highest, G (P)));
                           Bl (P) := Long_Float'Max (0.0, Long_Float'Min (Highest, Bl (P)));
                        end loop;
                        Show (1, At_X, At_Y, 1, G);
                        Show (2, At_X, At_Y, 1, Bl);
                        Show (3, At_X, At_Y, 1, R);
                     end if;
                  end;
               end loop;
            else
               Show (1, X, Line, Each, Blocks (0));
               Show (1, X + 8, Line, Each, Blocks (1));
               Show (1, X, Lower, Each, Blocks (4));
               Show (1, X + 8, Lower, Each, Blocks (5));
               if Item.Chroma = Quarter then
                  Show (2, X / 2, Line / 2, 1, Blocks (2));
                  Show (3, X / 2, Line / 2, 1, Blocks (3));
               else
                  Show (2, X / 2, Line, Each, Blocks (2));
                  Show (3, X / 2, Line, Each, Blocks (3));
                  Show (2, X / 2, Lower, Each, Blocks (6));
                  Show (3, X / 2, Lower, Each, Blocks (7));
               end if;
            end if;
         end Show_Macroblock;

         --  Exact transparency of a macroblock (sections 7.3.1.2 and 8.3): smooth, so that all its codes appear.
         procedure Make_Exact (Column, Row : Natural) is
            Values : array (0 .. 255) of Natural := [others => 0];
            Modulus : constant Positive := 2 ** Item.Bits;
            Rice   : constant Positive := Item.Bits / 2 - 2;
            Older, Newer : Natural := Modulus / 2 - 1;
            Kept   : constant Boolean := Next (4) = 0;
            Slope  : Natural := 0;
         begin
            for K in Values'Range loop
               if Next (20) = 0 then
                  Slope := Next (5);
               end if;
               Values (K) :=
                 (if K = 0 or else Next (30) = 0 then Next (Modulus) else (Values (K - 1) + Slope) mod Modulus);
               Set (4, 16 * Column + (if K / 16 mod 2 = 0 then K mod 16 else 15 - K mod 16), 16 * Row + K / 16,
                    Long_Float (Values (K)));
            end loop;
            Put ((if Kept then Item.Plain_Bit else 1 - Item.Plain_Bit), 4);
            if Kept then
               for V of Values loop
                  Put (V, Item.Bits);
               end loop;
               return;
            end if;
            declare
               At_K : Natural := 0;
            begin
               while At_K < 256 loop
                  declare
                     Straight : constant Boolean := Next (2) = 0;
                     Run      : Positive := 1;
                     Zeros    : Natural := 0;
                     Step, Coded_Step : Natural;

                     function Difference (K : Natural; O, N : Natural) return Natural is
                       (if Straight then (Values (K) + Modulus * 2 - 2 * N + O) mod Modulus
                        else (Values (K) + Modulus - N) mod Modulus);
                  begin
                     Step := Difference (At_K, Older, Newer);
                     Older := Newer;
                     Newer := Values (At_K);
                     while At_K + Run < 256 and then Difference (At_K + Run, Older, Newer) = Step loop
                        Older := Newer;
                        Newer := Values (At_K + Run);
                        Run := Run + 1;
                     end loop;
                     Coded_Step := (if Step < Modulus / 2 then 2 * Step else 2 * (Modulus - 1 - Step) + 1);
                     Put (Boolean'Pos (Straight), 1);
                     while 2 ** (Zeros + 1) <= Run loop
                        Zeros := Zeros + 1;
                     end loop;
                     Put (Run, 2 * Zeros + 1);
                     if Coded_Step / 2 ** Rice < Item.Bits then
                        Put (1, 1);
                        for K in 1 .. Coded_Step / 2 ** Rice loop
                           Put (1, 1);
                        end loop;
                        Put (0, 1);
                        Put (Coded_Step mod 2 ** Rice, Rice);
                     else
                        Put (0, 1);
                        Put (Coded_Step, Item.Bits);
                     end if;
                     At_K := At_K + Run;
                  end;
               end loop;
            end;
         end Make_Exact;
      begin
         Bits := (others => <>);
         for Row in Starts'Range loop
            Starts (Row) := Bits.Length;
            Before := [others => 0];
            for Column in 0 .. Columns - 1 loop
               Scale := (case Next (3) is when 0 => 1, when 1 => 1 + Next (8), when others => 1 + Next (40));
               Flag := (if Item.Mixed or else (Item.RGB and then Item.Id = 1270) then Next (2) else 0);
               if Item.Mixed then
                  Put (Flag, 1);
                  Put (Scale, 10);
                  Put (0, 1);
               else
                  Put (Scale, 11);
                  Put (Flag, 1);
               end if;
               for K in 0 .. Count - 1 loop
                  declare
                     Part : constant Natural :=
                       (if Item.Chroma = Full then K / 2 mod 3 elsif K mod 4 < 2 then 0 else K mod 4 - 1);
                  begin
                     Make_Block
                       ((if Part = 0 then Kind.Luma.all else Kind.Chroma.all), Scale, Before (Part), Blocks (K));
                  end;
               end loop;
               Show_Macroblock (Column, Row);
            end loop;
            if Item.Alpha = Exact then
               for Column in 0 .. Columns - 1 loop
                  Make_Exact (Column, Row);
               end loop;
            elsif Item.Alpha = Coded then
               Before (0) := 0;
               for Column in 0 .. Columns - 1 loop
                  Scale := 1 + Next (30);
                  Put (Scale, 11);
                  Put (0, 1);
                  for K in 0 .. 3 loop
                     Make_Block (Weights_RGB, Scale, Before (0), Blocks (0));
                     Show (4, 16 * Column + 8 * (K mod 2), 16 * Row + 8 * (K / 2), 1, Blocks (0));
                  end loop;
               end loop;
            end if;
            --  Rows begin at a multiple of 32 bits.
            while Held > 0 or else Bits.Length mod 4 /= 0 loop
               Put (0, 1);
            end loop;
         end loop;

         --  The header (section 7.2).
         Data.U16_BE (0);
         Data.U16_BE (Size);
         Data.U8 (if New_Kind then 3 else 1);
         Data.U8 ((if Fields = 2 then 2 + Field else 1) + (if New_Kind and then Item.Unit_Bytes = 0 then 16 else 0));
         Data.U8 (128 + (if Item.Mixed then 32 else 0) + (if Item.Checksum then 16 else 0));
         Data.U8 (160 + (if Item.Alpha /= None then 1 else 0) + (if Item.Alpha = Exact then 2 else 0));
         while Data.Length < 16#18# loop
            Data.U8 (0);
         end loop;
         Data.U16_BE (Lines);
         Data.U16_BE (Item.Width);
         Data.U8 (0);
         Data.U16_BE (Lines);
         Data.U8 (0);
         Data.U8 (0);
         Data.U8 (32 * ((Item.Bits - 6) / 2) + 24);
         Data.U8 (if Item.Mixed or else Fields = 2 then 4 else 0);
         while Data.Length < 16#28# loop
            Data.U8 (0);
         end loop;
         Data.U32_BE (Unsigned_32 (Item.Id));
         Data.U8 (Boolean'Pos (Item.RGB) + (if Item.Chroma = Quarter then 32 elsif Item.Chroma = Full then 64 else 0));
         while Data.Length < 16#16C# loop
            Data.U8 (0);
         end loop;
         Data.U16_BE (Rows);
         Data.U16_BE (0);
         for Start of Starts loop
            Data.U32_BE (Unsigned_32 (Start));
         end loop;
         while Data.Length < Size loop
            Data.U8 (0);
         end loop;
         Data.Append (Bits);
         if Item.Unit_Bytes > 0 and then Data.Length > Item.Unit_Bytes - 4 then
            raise Program_Error with "the unit is too small";
         end if;
         while Data.Length < Item.Unit_Bytes - 4 loop
            Data.U8 (0);
         end loop;
         if Item.Checksum then
            declare
               V : Unsigned_32 := 0;
            begin
               for B of Byte_Array'(Data.To_Array) loop
                  V := V xor Shift_Left (Unsigned_32 (B), 24);
                  for K in 1 .. 8 loop
                     V := (if (V and 16#8000_0000#) /= 0 then Shift_Left (V, 1) xor 16#04C1_1DB7#
                           else Shift_Left (V, 1));
                  end loop;
               end loop;
               Data.U32_BE (V);
            end;
         else
            Data.U32_BE (16#600D_C0DE#);
         end if;
         Packet.Append (Data);
      end Write_Unit;
   begin
      Packet := (others => <>);
      Want.Pitch := 16 * Columns;
      Want.Lines := 16 * Rows * Fields;
      Want.Planes := new Plane'(0 .. 4 * Want.Pitch * Want.Lines - 1 => 0.0);
      for Field in 0 .. Fields - 1 loop
         Write_Unit (Field);
      end loop;
   end Write;

begin
   for X in 0 .. 7 loop
      for U in 0 .. 7 loop
         Cosines (X, U) :=
           (if U = 0 then Ada.Numerics.Long_Elementary_Functions.Sqrt (0.125)
            else 0.5 * Ada.Numerics.Long_Elementary_Functions.Cos
              (Long_Float ((2 * X + 1) * U) * Ada.Numerics.Pi / 16.0));
      end loop;
   end loop;
end Videolib.Testing.VC3_Writer;

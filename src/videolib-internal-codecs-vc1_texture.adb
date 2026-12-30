with Interfaces;
with Videolib.Internal.Codecs.MS_Tables;

package body Videolib.Internal.Codecs.VC1_Texture is

   use Interfaces;
   use MPEG4_Bits;

   procedure Read_DC
     (S          : in out MPEG4_Bits.Bit_Source;
      High       : Boolean;
      Chroma     : Boolean;
      Quantizer  : Positive;
      Difference : out Level;
      Valid      : in out Boolean)
   is
      use MS_Tables;
      Escape_Code : constant := 119;
      Value       : Natural;
   begin
      Difference := 0;
      if High then
         Read_Code (S, (if Chroma then Second_Chroma_Book else Second_Luma_Book), Value, Valid);
      else
         Read_Code (S, (if Chroma then First_Chroma_Book else First_Luma_Book), Value, Valid);
      end if;
      if not Valid or else Value = 0 then
         return;
      elsif Value = Escape_Code then
         Value := Read (S, (case Quantizer is when 1 => 10, when 2 => 9, when others => 8));
      elsif Quantizer = 1 then
         Value := 4 * Value + Read (S, 2) - 3;
      elsif Quantizer = 2 then
         Value := 2 * Value + Read (S, 1) - 1;
      end if;
      Difference := (if Flag (S) then -Value else Value);
      Valid := Valid and then not S.Overrun;
   end Read_DC;

   --  ESCLVLSZ and ESCRUNSZ (Tables 59 to 61).
   procedure Read_Sizes (S : in out Bit_Source; Escape : in out Escape_State) is
      Bits : Natural;
   begin
      if Escape.Conservative then
         Bits := Read (S, 3);
         if Bits = 0 then
            Bits := 8 + Read (S, (if Escape.Early then 1 else 2));
         end if;
      else
         Bits := 2;
         while Bits < 8 and then not Flag (S) loop
            Bits := Bits + 1;
         end loop;
      end if;
      Escape.Level_Bits := Bits;
      Escape.Run_Bits := 3 + Read (S, 2);
      Escape.Known := True;
   end Read_Sizes;

   procedure Read_Levels
     (S      : in out MPEG4_Bits.Bit_Source;
      Set    : VC1_Tables.Event_Set;
      Scan   : Place_List;
      From   : Natural;
      Escape : in out Escape_State;
      Levels : in out Level_Block;
      Valid  : in out Boolean)
   is
      use VC1_Tables;
      Place    : Natural := From;
      Run      : Natural;
      Value    : Natural;
      Last     : Boolean := False;
      Negative : Boolean;
   begin
      while not Last loop
         Read_Event (S, Set, Run, Value, Last, Valid);
         if not Valid then
            return;
         elsif Value > 0 then
            Negative := Flag (S);
         elsif Flag (S) then
            --  Mode 1: a larger level.
            Read_Event (S, Set, Run, Value, Last, Valid);
            if not Valid or else Value = 0 then
               Valid := False;
               return;
            end if;
            Value := Value + Max_Level (Set, Last, Run);
            Negative := Flag (S);
         elsif Flag (S) then
            --  Mode 2: a longer run.
            Read_Event (S, Set, Run, Value, Last, Valid);
            if not Valid or else Value = 0 then
               Valid := False;
               return;
            end if;
            Run := Run + Max_Run (Set, Last, Value) + 1;
            Negative := Flag (S);
         else
            Last := Flag (S);
            if not Escape.Known then
               Read_Sizes (S, Escape);
            end if;
            Run := Read (S, Escape.Run_Bits);
            Negative := Flag (S);
            Value := Read (S, Escape.Level_Bits);
         end if;
         Place := Place + Run;
         exit when Escape.Early and then Place = 64 and then Last and then Value = 1 and then Negative;
         if Place > Scan'Last or else S.Overrun then
            Valid := False;
            return;
         end if;
         Levels (Scan (Place)) := (if Negative then -Value else Value);
         Place := Place + 1;
      end loop;
   end Read_Levels;

   function Rescaled (Value : Level; Old, New_Step : Positive) return Level is
      Factor : constant Integer_64 := (2 ** 18 + Integer_64 (New_Step) / 2) / Integer_64 (New_Step);
      Result : Integer_64;
   begin
      if Old = New_Step then
         return Value;
      end if;
      Result := Floor (Integer_64 (Value) * Integer_64 (Old) * Factor + 16#20000#, 18);
      return Level (Integer_64'Max (Integer_64 (Level'First), Integer_64'Min (Integer_64 (Level'Last), Result)));
   end Rescaled;

   procedure Scale (Levels : Level_Block; By : Scaling; Skip_DC : Boolean; Result : out Coefficient_Block) is
      V : Integer;
   begin
      Result := [others => 0];
      for K in (if Skip_DC then 1 else 0) .. 63 loop
         V := Levels (K);
         if V > 0 then
            Result (K) := Clipped (V * By.Double + By.Offset);
         elsif V < 0 then
            Result (K) := Clipped (V * By.Double - By.Offset);
         end if;
      end loop;
   end Scale;

end Videolib.Internal.Codecs.VC1_Texture;

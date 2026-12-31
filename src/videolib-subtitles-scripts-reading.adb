with Ada.Characters.Handling;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;

package body Videolib.Subtitles.Scripts.Reading is

   use type Byte;
   use type Byte_Offset;

   function Lower (Text : String) return String renames Ada.Characters.Handling.To_Lower;

   function Is_Space (C : Character) return Boolean is (C in ' ' | ASCII.HT | ASCII.CR | ASCII.LF);

   function Trimmed (Text : String) return String is
      First : Positive := Text'First;
      Last  : Natural := Text'Last;
   begin
      while First <= Last and then Is_Space (Text (First)) loop
         First := First + 1;
      end loop;
      while Last >= First and then Is_Space (Text (Last)) loop
         Last := Last - 1;
      end loop;
      return Text (First .. Last);
   end Trimmed;

   function Starts (Text, Word : String) return Boolean is
     (Text'Length >= Word'Length
      and then Lower (Text (Text'First .. Text'First + Word'Length - 1)) = Lower (Word));

   procedure Get_Number (Text : String; Next : in out Positive; Value : out Float; Found : out Boolean) is
      I        : Positive := Next;
      Negative : Boolean := False;
      Weight   : Float := 0.1;
   begin
      Value := 0.0;
      Found := False;
      while I <= Text'Last and then Is_Space (Text (I)) loop
         I := I + 1;
      end loop;
      if I <= Text'Last and then Text (I) in '-' | '+' then
         Negative := Text (I) = '-';
         I := I + 1;
      end if;
      while I <= Text'Last and then Text (I) in '0' .. '9' loop
         Value := Float'Min (1.0E6, Value * 10.0 + Float (Character'Pos (Text (I)) - 48));
         Found := True;
         I := I + 1;
      end loop;
      if I <= Text'Last and then Text (I) = '.' then
         I := I + 1;
         while I <= Text'Last and then Text (I) in '0' .. '9' loop
            Value := Value + Weight * Float (Character'Pos (Text (I)) - 48);
            Weight := (if Weight < 1.0E-8 then 0.0 else Weight / 10.0);
            Found := True;
            I := I + 1;
         end loop;
      end if;
      if Found then
         Next := I;
         if Negative then
            Value := -Value;
         end if;
      end if;
   end Get_Number;

   function Number (Text : String; Default : Float := 0.0) return Float is
      Next  : Positive := Text'First;
      Value : Float;
      Found : Boolean;
   begin
      Get_Number (Text, Next, Value, Found);
      return (if Found then Value else Default);
   end Number;

   procedure Get_Time (Text : String; Value : out Tick; Good : out Boolean) is
      Part  : Tick := 0;
      Unit  : Tick := 1_000_000_000;
      Total : Tick := 0;
      Colons : Natural := 0;
      Any, Fraction : Boolean := False;
   begin
      Value := 0;
      Good := False;
      for C of Text loop
         case C is
            when '0' .. '9' =>
               if Fraction then
                  Unit := Unit / 10;
                  Total := Total + Unit * Tick (Character'Pos (C) - 48);
               elsif Part > 100_000 then
                  return;
               else
                  Part := Part * 10 + Tick (Character'Pos (C) - 48);
               end if;
               Any := True;
            when ':' =>
               if Fraction or else Colons = 2 or else not Any then
                  return;
               end if;
               Total := (Total + Part) * 60;
               Part := 0;
               Colons := Colons + 1;
            when '.' | ',' =>
               if Fraction then
                  return;
               end if;
               Total := (Total + Part) * 1_000_000_000;
               Fraction := True;
            when others =>
               return;
         end case;
      end loop;
      if Colons > 0 and then Any then
         Value := (if Fraction then Total else (Total + Part) * 1_000_000_000);
         Good := True;
      end if;
   end Get_Time;

   function Encoded (Code : Natural) return String is
     (case Code is
         when 0 .. 16#7F#            => [Character'Val (Code)],
         when 16#80# .. 16#7FF#      => [Character'Val (16#C0# + Code / 64), Character'Val (16#80# + Code mod 64)],
         when 16#800# .. 16#D7FF# | 16#E000# .. 16#FFFF# =>
           [Character'Val (16#E0# + Code / 4_096), Character'Val (16#80# + Code / 64 mod 64),
            Character'Val (16#80# + Code mod 64)],
         when 16#1_0000# .. 16#10_FFFF# =>
           [Character'Val (16#F0# + Code / 262_144), Character'Val (16#80# + Code / 4_096 mod 64),
            Character'Val (16#80# + Code / 64 mod 64), Character'Val (16#80# + Code mod 64)],
         when others => "");

   function To_UTF_8 (Data : Byte_Array) return String is
      Wide  : constant Boolean := Data'Length >= 2 and then
        ((Data (Data'First) = 16#FF# and then Data (Data'First + 1) = 16#FE#)
         or else (Data (Data'First) = 16#FE# and then Data (Data'First + 1) = 16#FF#));
      type Text_Access is access String;
      procedure Free is new Ada.Unchecked_Deallocation (String, Text_Access);
      I      : Byte_Offset := Data'First;
      --  Every byte gives two at most, and every pair three. Files with fonts in them are too large for a stack.
      Result : Text_Access := new String (1 .. 2 * Data'Length + 4);
      Last   : Natural := 0;

      procedure Put (Text : String) is
      begin
         Result (Last + 1 .. Last + Text'Length) := Text;
         Last := Last + Text'Length;
      end Put;

      function Unit (Index : Byte_Offset) return Natural is
        (if Data (Data'First) = 16#FF# then Natural (Data (Index)) + 256 * Natural (Data (Index + 1))
         else Natural (Data (Index + 1)) + 256 * Natural (Data (Index)));

      --  The length of a character of UTF-8, or 0.
      function Size (Index : Byte_Offset) return Byte_Offset is
         B     : constant Byte := Data (Index);
         Count : constant Byte_Offset :=
           (case B is
               when 0 .. 16#7F#       => 1,
               when 16#C2# .. 16#DF#  => 2,
               when 16#E0# .. 16#EF#  => 3,
               when 16#F0# .. 16#F4#  => 4,
               when others            => 0);
      begin
         if Count = 0 or else Data'Last - Index + 1 < Count
           or else (for some K in 1 .. Count - 1 => Data (Index + K) not in 16#80# .. 16#BF#)
           or else (B = 16#E0# and then Data (Index + 1) < 16#A0#)
           or else (B = 16#ED# and then Data (Index + 1) > 16#9F#)
           or else (B = 16#F0# and then Data (Index + 1) < 16#90#)
           or else (B = 16#F4# and then Data (Index + 1) > 16#8F#)
         then
            return 0;
         end if;
         return Count;
      end Size;

      Count : Byte_Offset;
   begin
      if Wide then
         I := I + 2;
         while Data'Last - I >= 1 loop
            declare
               First : constant Natural := Unit (I);
            begin
               I := I + 2;
               if First in 16#D800# .. 16#DBFF# and then Data'Last - I >= 1 and then Unit (I) in 16#DC00# .. 16#DFFF#
               then
                  Put (Encoded (16#1_0000# + (First - 16#D800#) * 1_024 + Unit (I) - 16#DC00#));
                  I := I + 2;
               else
                  Put (Encoded (First));
               end if;
            end;
         end loop;
      else
         if Data'Length >= 3 and then Data (I) = 16#EF# and then Data (I + 1) = 16#BB# and then Data (I + 2) = 16#BF#
         then
            I := I + 3;
         end if;
         while I <= Data'Last loop
            Count := Size (I);
            if Count = 0 then
               Put (Encoded (Natural (Data (I))));
               I := I + 1;
            else
               for K in 0 .. Count - 1 loop
                  Put ([Character'Val (Data (I + K))]);
               end loop;
               I := I + Count;
            end if;
         end loop;
      end if;
      return Text : String (1 .. Last) do
         Text := Result (1 .. Last);
         Free (Result);
      end return;
   end To_UTF_8;

   procedure Next_Line (Text : String; Next : in out Positive; First : out Positive; Last : out Natural) is
      Stop : constant Natural := Ada.Strings.Fixed.Index (Text (Next .. Text'Last), [ASCII.LF]);
   begin
      First := Next;
      Last := (if Stop = 0 then Text'Last else Stop - 1);
      Next := Last + 2;
      if Last >= First and then Text (Last) = ASCII.CR then
         Last := Last - 1;
      end if;
   end Next_Line;

end Videolib.Subtitles.Scripts.Reading;

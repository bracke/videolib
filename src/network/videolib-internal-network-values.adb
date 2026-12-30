with Ada.Strings.Fixed;

package body Videolib.Internal.Network.Values is

   use Ada.Strings.Fixed;

   procedure Get_Integer (Text : String; Value : out Natural_64; Good : out Boolean) is
   begin
      Value := 0;
      Good := Text'Length in 1 .. 20 and then (for all C of Text => C in '0' .. '9');
      if Good then
         for C of Text loop
            declare
               Digit : constant Natural_64 := Character'Pos (C) - Character'Pos ('0');
            begin
               if Value > (Natural_64'Last - Digit) / 10 then
                  Good := False;
                  return;
               end if;
               Value := Value * 10 + Digit;
            end;
         end loop;
      end if;
   end Get_Integer;

   procedure Get_Seconds (Text : String; Value : out Tick; Good : out Boolean) is
      Dot   : constant Natural := Index (Text, ".");
      Whole : Natural_64 := 0;
      Unit  : Tick := Second / 10;
   begin
      Value := 0;
      Get_Integer (Text (Text'First .. (if Dot = 0 then Text'Last else Dot - 1)), Whole, Good);
      if Dot = Text'First and then Text'Length > 1 then
         Whole := 0;
         Good := True;
      end if;
      if not Good or else Whole > Natural_64 (Longest / Second) then
         Good := False;
         return;
      end if;
      Value := Tick (Whole) * Second;
      if Dot > 0 then
         for C of Text (Dot + 1 .. Text'Last) loop
            if C not in '0' .. '9' then
               Good := False;
               return;
            end if;
            Value := Value + Unit * (Character'Pos (C) - Character'Pos ('0'));
            Unit := Unit / 10;
         end loop;
      end if;
   end Get_Seconds;

   procedure Get_Range (Text : String; Count, First : out Byte_Count; Has_First, Good : out Boolean) is
      At_Sign : constant Natural := Index (Text, "@");
      Value   : Natural_64;
   begin
      First := 0;
      Count := 0;
      Has_First := At_Sign > 0;
      Get_Integer (Text (Text'First .. (if At_Sign = 0 then Text'Last else At_Sign - 1)), Value, Good);
      if Good then
         Count := Byte_Count (Value);
         Good := Value > 0;
      end if;
      if Good and then Has_First then
         Get_Integer (Text (At_Sign + 1 .. Text'Last), Value, Good);
         if Good then
            First := Byte_Count (Value);
            Good := First <= Byte_Count'Last - Count;
         end if;
      end if;
   end Get_Range;

   procedure Get_Date (Text : String; Value : out Tick; Good : out Boolean) is
      T : constant String (1 .. Text'Length) := Text;

      function Digit_Run (First, Count : Positive) return Natural is
         Sum : Natural := 0;
      begin
         if First + Count - 1 > T'Last or else (for some C of T (First .. First + Count - 1) => C not in '0' .. '9')
         then
            Good := False;
            return 0;
         end if;
         for C of T (First .. First + Count - 1) loop
            Sum := Sum * 10 + Character'Pos (C) - Character'Pos ('0');
         end loop;
         return Sum;
      end Digit_Run;

      Year, Month, Day, Hour, Minute, Seconds, Zone : Integer;
      Next : Positive := 20;
      Unit : Tick := Second / 10;
      Part : Tick := 0;
      Days : Tick;
   begin
      Value := 0;
      Good := T'Length in 19 .. 64;
      if not Good then
         return;
      end if;
      Good := T (5) = '-' and then T (8) = '-' and then T (11) in 'T' | 't' and then T (14) = ':' and then T (17) = ':';
      Year := Digit_Run (1, 4);
      Month := Digit_Run (6, 2);
      Day := Digit_Run (9, 2);
      Hour := Digit_Run (12, 2);
      Minute := Digit_Run (15, 2);
      Seconds := Digit_Run (18, 2);
      Good := Good and then Year in 1970 .. 2200 and then Month in 1 .. 12 and then Day in 1 .. 31
        and then Hour <= 24 and then Minute <= 59 and then Seconds <= 60;
      if not Good then
         return;
      end if;
      if Next <= T'Last and then T (Next) = '.' then
         Next := Next + 1;
         while Next <= T'Last and then T (Next) in '0' .. '9' loop
            Part := Part + Unit * (Character'Pos (T (Next)) - Character'Pos ('0'));
            Unit := Unit / 10;
            Next := Next + 1;
         end loop;
      end if;
      Zone := 0;
      if Next <= T'Last then
         if T (Next) in 'Z' | 'z' then
            Good := Next = T'Last;
         elsif T (Next) in '+' | '-' then
            Zone := Digit_Run (Next + 1, 2) * 60;
            if T'Last > Next + 2 then
               Zone := Zone + Digit_Run ((if T (Next + 3) = ':' then Next + 4 else Next + 3), 2);
            end if;
            Zone := (if T (Next) = '-' then -Zone else Zone);
         else
            Good := False;
         end if;
      end if;
      if not Good then
         return;
      end if;
      --  Days since 1970, counting years from March so that the leap day comes last.
      declare
         Y : constant Tick := Tick (if Month <= 2 then Year - 1 else Year);
         M : constant Tick := Tick (if Month <= 2 then Month + 9 else Month - 3);
      begin
         Days := 365 * Y + Y / 4 - Y / 100 + Y / 400 + (153 * M + 2) / 5 + Tick (Day) - 1 - 719_468;
      end;
      Value := ((Days * 24 + Tick (Hour)) * 60 + Tick (Minute - Zone)) * 60 * Second + Tick (Seconds) * Second + Part;
   end Get_Date;

   procedure Get_Duration (Text : String; Value : out Tick; Good : out Boolean) is
      In_Time  : Boolean := False;
      First    : Positive;
      Next     : Positive := Text'First + 1;
      Last_Was : Natural := 0;
      Part     : Tick;
      Unit     : Tick;
      Rank     : Natural;
   begin
      Value := 0;
      Good := Text'Length in 3 .. 64 and then Text (Text'First) = 'P';
      while Good and then Next <= Text'Last loop
         if Text (Next) = 'T' then
            Good := not In_Time and then Next < Text'Last;
            In_Time := True;
            Next := Next + 1;
         else
            First := Next;
            while Next <= Text'Last and then Text (Next) in '0' .. '9' | '.' loop
               Next := Next + 1;
            end loop;
            Good := Next > First and then Next <= Text'Last;
            exit when not Good;
            Get_Seconds (Text (First .. Next - 1), Part, Good);
            exit when not Good;
            --  The units come in this order, each at most once.
            Unit := 0;
            Rank := 0;
            if In_Time then
               case Text (Next) is
                  when 'H'    => Unit := 3_600; Rank := 4;
                  when 'M'    => Unit := 60; Rank := 5;
                  when 'S'    => Unit := 1; Rank := 6;
                  when others => null;
               end case;
            else
               case Text (Next) is
                  when 'Y'    => Rank := 1;
                  when 'M'    => Rank := 2;
                  when 'D'    => Unit := 86_400; Rank := 3;
                  when others => null;
               end case;
            end if;
            Good := Rank > Last_Was and then (Rank > 2 or else Part = 0)
              and then (Rank = 6 or else (for all C of Text (First .. Next - 1) => C /= '.'));
            exit when not Good;
            if Unit > 0 and then Part > Longest / Unit then
               Good := False;
               exit;
            end if;
            Value := Value + Part * Unit;
            Last_Was := Rank;
            Next := Next + 1;
         end if;
      end loop;
      Good := Good and then Last_Was > 0 and then Value <= Longest;
   end Get_Duration;

end Videolib.Internal.Network.Values;

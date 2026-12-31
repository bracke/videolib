separate (Videolib.Subtitles.Pictures)
procedure Parse_VobSub
  (Index        : Byte_Array;
   Data         : Byte_Array;
   Pictures     : out Picture_Track;
   Status       : out Status_Code;
   Entry_Number : Natural := 0;
   Errors       : Error_Policy := Skip_Cue;
   Bounds       : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Token        : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
is
   B      : Builder := New_Builder (Errors, Bounds, Token);
   Plate  : DVD.Setup;

   --  The languages come after the settings, each with "id: en, index: 0" and its "timestamp: 00:02:12:499,
   --  filepos: 000001000" lines.
   Wanted  : Natural := Entry_Number;
   Number  : Natural := 0;
   Stream  : Natural := 0;
   Shift   : Tick := 0;
   Active_Language : Boolean := False;
   Is_Found        : Boolean := False;

   --  A number at a place of a line, which goes behind it.
   procedure Read_Number (Line : String; Next : in out Natural; Base : Positive; Value : out Tick; Good : out Boolean)
   is
      Digit : Natural;
   begin
      Value := 0;
      Good := False;
      while Next <= Line'Last loop
         Digit := (case Line (Next) is
                      when '0' .. '9' => Character'Pos (Line (Next)) - Character'Pos ('0'),
                      when 'a' .. 'f' => Character'Pos (Line (Next)) - Character'Pos ('a') + 10,
                      when 'A' .. 'F' => Character'Pos (Line (Next)) - Character'Pos ('A') + 10,
                      when others     => 16);
         exit when Digit >= Base;
         if Value > 2 ** 40 then
            Good := False;
            return;
         end if;
         Value := Value * Tick (Base) + Tick (Digit);
         Good := True;
         Next := Next + 1;
      end loop;
   end Read_Number;

   procedure Skip_Spaces (Line : String; Next : in out Natural) is
   begin
      while Next <= Line'Last and then Line (Next) in ' ' | ',' | ASCII.HT loop
         Next := Next + 1;
      end loop;
   end Skip_Spaces;

   --  "[-]HH:MM:SS:mmm" in nanoseconds.
   procedure Read_Time (Line : String; Next : in out Natural; Value : out Tick; Good : out Boolean) is
      Negative : Boolean := False;
      Part     : Tick;
   begin
      Value := 0;
      Good := True;
      Skip_Spaces (Line, Next);
      if Next <= Line'Last and then Line (Next) in '-' | '+' then
         Negative := Line (Next) = '-';
         Next := Next + 1;
      end if;
      for Field in 1 .. 4 loop
         Read_Number (Line, Next, 10, Part, Good);
         Good := Good and then Part < 100_000;
         exit when not Good;
         Value := (if Field = 4 then (Value * 1_000 + Part) * 1_000_000 else Value * 60 + Part);
         if Field < 4 then
            Good := Next <= Line'Last and then Line (Next) in ':' | '.';
            exit when not Good;
            Next := Next + 1;
         end if;
      end loop;
      if Negative then
         Value := -Value;
      end if;
   end Read_Time;

   --  Gather the unit that begins in the pack at a place, and decode it.
   procedure Read_Unit (From : Byte_Offset; Time : Tick) is
      Next  : Byte_Offset := From;
      Unit  : Byte_Vectors.Vector;
      Size  : Natural := Natural'Last;
      Packs : Natural := 0;
   begin
      while Status = Ok and then Data'Last - Next >= 13 and then Packs < 100_000 loop
         --  A pack header, then packets, of which those of private stream 1 with our number count.
         if Data (Next) /= 0 or else Data (Next + 1) /= 0 or else Data (Next + 2) /= 1 then
            Damage (B, "no pack at its place in the .sub file", Status);
            return;
         end if;
         if Data (Next + 3) = 16#BA# then
            Budgets.Charge (B.Work, 1, Status);
            Next := Next + (if Data (Next + 4) >= 64 then 14 + Byte_Offset (Data (Next + 13) mod 8) else 12);
         elsif Data (Next + 3) = 16#B9# then
            exit;
         else
            declare
               Stop  : constant Byte_Offset := Next + 6 + Byte_Offset (Number_At (Data, Next + 4, 2));
               First : constant Byte_Offset := Next + 9 + Byte_Offset (Data (Next + 8));
            begin
               if Stop > Data'Last + 1 then
                  exit;
               end if;
               --  Lines of the index can lead to the same packs again and again.
               Budgets.Charge (B.Work, 1 + Natural_64 (Stop - Next) / 16, Status);
               exit when Status /= Ok;
               if Data (Next + 3) = 16#BD# and then First < Stop
                 and then Natural (Data (First)) = 16#20# + Stream
               then
                  for I in First + 1 .. Stop - 1 loop
                     Unit.Append (Data (I));
                  end loop;
                  if Unit.Length >= 6 then
                     Size := Size_Said (Unit);
                  end if;
                  if Natural (Unit.Length) >= Size then
                     if Size < 6 then
                        exit;
                     end if;
                     declare
                        Whole : constant Byte_Array := Bytes_Of (Unit);
                     begin
                        DVD.Decode (B, Plate, Whole (1 .. Byte_Offset (Size)), Time, Status);
                     end;
                     return;
                  end if;
               end if;
               Next := Stop;
            end;
         end if;
         Packs := Packs + 1;
      end loop;
      if Status = Ok then
         Damage (B, "cut subpicture unit in the .sub file", Status);
      end if;
   end Read_Unit;

   procedure Read_Line (Line : String) is
      Next  : Natural;
      Value : Tick;
      Place : Tick;
      Good  : Boolean;

      function Starts (Word : String) return Boolean is
        (Line'Length > Word'Length and then Line (Line'First .. Line'First + Word'Length - 1) = Word);
   begin
      if Starts ("langidx:") then
         Next := Line'First + 8;
         Skip_Spaces (Line, Next);
         Read_Number (Line, Next, 10, Value, Good);
         --  It names the stream; entries are counted here until the one with this stream comes.
         if Good and then Entry_Number = 0 and then Value < 32 then
            Wanted := Natural (Value);
         end if;
      elsif Starts ("id:") then
         Number := Number + 1;
         Shift := 0;
         Next := Line'First + 3;
         Skip_Spaces (Line, Next);
         declare
            First : constant Natural := Next;
         begin
            while Next <= Line'Last and then Line (Next) in 'a' .. 'z' | 'A' .. 'Z' | '-' loop
               Next := Next + 1;
            end loop;
            Skip_Spaces (Line, Next);
            Stream := Number - 1;
            if Next + 5 <= Line'Last and then Line (Next .. Next + 5) = "index:" then
               Next := Next + 6;
               Skip_Spaces (Line, Next);
               Read_Number (Line, Next, 10, Value, Good);
               if Good and then Value < 32 then
                  Stream := Natural (Value);
               end if;
            end if;
            Active_Language := not Is_Found and then (if Entry_Number = 0 then Stream = Wanted else Number = Wanted);
            if Active_Language then
               Is_Found := True;
               Next := First;
               while Next <= Line'Last and then Line (Next) in 'a' .. 'z' | 'A' .. 'Z' loop
                  Next := Next + 1;
               end loop;
               B.Result.Lang := To_Unbounded_String (Line (First .. Next - 1));
            end if;
         end;
      elsif Starts ("delay:") and then Active_Language then
         Next := Line'First + 6;
         Read_Time (Line, Next, Value, Good);
         if Good then
            Shift := Shift + Value;
         end if;
      elsif Starts ("timestamp:") and then Active_Language then
         B.Number := B.Number + 1;
         Next := Line'First + 10;
         Read_Time (Line, Next, Value, Good);
         Skip_Spaces (Line, Next);
         if Good and then Next + 7 <= Line'Last and then Line (Next .. Next + 7) = "filepos:" then
            Next := Next + 8;
            Skip_Spaces (Line, Next);
            Read_Number (Line, Next, 16, Place, Good);
         else
            Good := False;
         end if;
         if not Good or else Place >= Data'Length then
            Damage (B, "bad line of the index", Status);
         else
            Read_Unit (Data'First + Byte_Offset (Place), Value + Shift);
         end if;
      end if;
   end Read_Line;
begin
   Pictures := Empty;
   if Byte_Count (Data'Length) + Byte_Count (Index'Length) > Bounds.Max_Picture_Subtitle_Bytes then
      Diag.Add (Pictures.Diag, Diag.Generic_Limit, Detail => "subtitle files larger than Max_Picture_Subtitle_Bytes");
      Status := Over_Limit;
      return;
   end if;
   declare
      Text  : constant String := Text_Of (Index);
      First : Positive := 1;
      Last  : Natural;
   begin
      DVD.Read_Setup (Text, Plate, Status);
      if Status = Ok and then Plate.Wide = 0 then
         Status := Malformed;
      end if;
      while Status = Ok and then First <= Text'Last loop
         Last := First;
         while Last <= Text'Last and then Text (Last) not in ASCII.LF | ASCII.CR loop
            Last := Last + 1;
         end loop;
         Read_Line (Text (First .. Last - 1));
         First := Last + 1;
      end loop;
   end;
   if Status = Ok and then not Is_Found then
      Status := Invalid_Argument;
   end if;
   Finish (B, Pictures, Status);
end Parse_VobSub;

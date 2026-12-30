with Ada.Characters.Handling;
with Ada.Strings.Fixed;

package body Videolib.Internal.Network.RTSP_Messages is

   use Ada.Strings.Fixed;

   Most_Headers : constant := 100;

   function Lower (Text : String) return String renames Ada.Characters.Handling.To_Lower;
   function Trimmed (Text : String) return String is (Trim (Text, Ada.Strings.Both));

   function Is_Number (Text : String; Digit_Count : Positive) return Boolean is
     (Text'Length in 1 .. Digit_Count and then (for all C of Text => C in '0' .. '9'));

   function Read (Text : String) return Message is
      Result : Message;
      First  : Positive := Text'First;
      Stop   : Natural;
      Colon  : Natural;
   begin
      while First <= Text'Last loop
         Stop := Index (Text (First .. Text'Last), [ASCII.LF]);
         Stop := (if Stop = 0 then Text'Last + 1 else Stop);
         declare
            Last : constant Natural :=
              (if Stop - 1 >= First and then Text (Stop - 1) = ASCII.CR then Stop - 2 else Stop - 1);
            Line : constant String := Text (First .. Last);
            Gap  : constant Natural := Index (Line, " ");
         begin
            if First = Text'First then
               if Line'Length >= 12 and then Line (Line'First .. Line'First + 4) = "RTSP/" then
                  if Gap = 0 or else Gap + 3 > Line'Last or else not Is_Number (Line (Gap + 1 .. Gap + 3), 3) then
                     return Result;
                  end if;
                  Result.Code := Natural'Value (Line (Gap + 1 .. Gap + 3));
                  if Result.Code < 100 then
                     return Result;
                  end if;
               elsif Gap > Line'First and then Index (Line, " RTSP/") > 0 then
                  Result.Method := To_Unbounded_String (Line (Line'First .. Gap - 1));
               else
                  return Result;
               end if;
            else
               Colon := Index (Line, ":");
               if Colon > Line'First then
                  if Natural (Result.Headers.Length) = Most_Headers then
                     return Result;
                  end if;
                  Result.Headers.Append
                    (Header'(Name  => To_Unbounded_String (Lower (Trimmed (Line (Line'First .. Colon - 1)))),
                             Value => To_Unbounded_String (Trimmed (Line (Colon + 1 .. Line'Last)))));
               end if;
            end if;
         end;
         First := Stop + 1;
      end loop;
      declare
         Size : constant String := Value (Result, "content-length");
      begin
         Result.Good := (Result.Code > 0 or else Length (Result.Method) > 0)
           and then (Size = "" or else Is_Number (Size, 9));
         if Result.Good and then Size /= "" then
            Result.Body_Bytes := Natural'Value (Size);
         end if;
      end;
      return Result;
   end Read;

   function Value (Item : Message; Name : String; Which : Positive := 1) return String is
      Seen : Natural := 0;
   begin
      for H of Item.Headers loop
         if H.Name = Name then
            Seen := Seen + 1;
            if Seen = Which then
               return To_String (H.Value);
            end if;
         end if;
      end loop;
      return "";
   end Value;

   procedure Get_Field (List, Name : String; Value : out Unbounded_String; Found : out Boolean) is
      First : Positive := List'First;
      Stop  : Natural;
      Equal : Natural;
   begin
      Value := Null_Unbounded_String;
      Found := False;
      while First <= List'Last and then not Found loop
         Stop := Index (List (First .. List'Last), ";");
         Stop := (if Stop = 0 then List'Last + 1 else Stop);
         Equal := Index (List (First .. Stop - 1), "=");
         Found := Lower (Trimmed (List (First .. (if Equal = 0 then Stop else Equal) - 1))) = Name;
         if Found and then Equal > 0 then
            Value := To_Unbounded_String (Trimmed (List (Equal + 1 .. Stop - 1)));
         end if;
         First := Stop + 1;
      end loop;
   end Get_Field;

   procedure Get_Pair (Text : String; First, Second : out Natural; Good : out Boolean) is
      Dash : constant Natural := Index (Text, "-");
      A    : constant String := (if Dash = 0 then Text else Text (Text'First .. Dash - 1));
      B    : constant String := (if Dash = 0 then "" else Text (Dash + 1 .. Text'Last));
   begin
      First := 0;
      Second := 0;
      Good := Is_Number (A, 5) and then (B = "" or else Is_Number (B, 5));
      if Good then
         First := Natural'Value (A);
         Second := (if B = "" then First + 1 else Natural'Value (B));
      end if;
   end Get_Pair;

   function Find_Start (Text, Control : String; Place, Total : Positive) return Start_Point is
      Result : Start_Point;
      First  : Positive := Text'First;
      Stop   : Natural;
      Number : Natural := 0;
      Count  : constant Natural := Ada.Strings.Fixed.Count (Lower (Text), "url=");

      procedure Take (Part : String) is
         Field : Unbounded_String;
         Found : Boolean;
      begin
         Get_Field (Part, "seq", Field, Found);
         if Found and then Is_Number (To_String (Field), 5) and then Natural'Value (To_String (Field)) < 65_536 then
            Result.Has_Sequence := True;
            Result.Sequence := Interfaces.Unsigned_16 (Natural'Value (To_String (Field)));
         end if;
         Get_Field (Part, "rtptime", Field, Found);
         if Found and then Is_Number (To_String (Field), 10)
           and then Long_Long_Integer'Value (To_String (Field)) < 2 ** 32
         then
            Result.Has_Stamp := True;
            Result.Stamp := Interfaces.Unsigned_32 (Long_Long_Integer'Value (To_String (Field)));
         end if;
      end Take;

      function Fits (Address : String) return Boolean is
        (Control'Length > 0 and then Address'Length >= Control'Length
         and then Address (Address'Last - Control'Length + 1 .. Address'Last) = Control);
   begin
      --  By the address first.
      for By_Place in Boolean loop
         exit when By_Place and then Count /= Total;
         First := Text'First;
         Number := 0;
         while First <= Text'Last loop
            Stop := Index (Text (First .. Text'Last), ",");
            Stop := (if Stop = 0 then Text'Last + 1 else Stop);
            Number := Number + 1;
            declare
               Address : Unbounded_String;
               Found   : Boolean;
            begin
               Get_Field (Text (First .. Stop - 1), "url", Address, Found);
               if (By_Place and then Number = Place) or else (not By_Place and then Fits (To_String (Address))) then
                  Take (Text (First .. Stop - 1));
                  return Result;
               end if;
            end;
            First := Stop + 1;
         end loop;
      end loop;
      return Result;
   end Find_Start;

   function Seconds_Image (Value : Videolib.Tick) return String is
      Thousandths : constant Videolib.Tick := Value / 1_000_000;
      Rest        : constant String := Trimmed (Videolib.Tick'Image (Thousandths mod 1_000 + 1_000));
   begin
      return Trimmed (Videolib.Tick'Image (Thousandths / 1_000)) & "." & Rest (Rest'First + 1 .. Rest'Last);
   end Seconds_Image;

end Videolib.Internal.Network.RTSP_Messages;

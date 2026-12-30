with Ada.Characters.Handling;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Videolib.Internal.Network.Values;

package body Videolib.Internal.Network.Descriptions is

   use Ada.Strings.Fixed;
   use type Ada.Streams.Stream_Element;
   use type Videolib.Byte_Offset;

   Most_Media : constant := 32;

   function Lower (Text : String) return String renames Ada.Characters.Handling.To_Lower;
   function Trimmed (Text : String) return String is (Trim (Text, Ada.Strings.Both));

   --  A number of few digits, or Otherwise.
   function Number (Text : String; Otherwise : Natural) return Natural is
     (if Text'Length in 1 .. 9 and then (for all C of Text => C in '0' .. '9') then Natural'Value (Text)
      else Otherwise);

   function Parameter (List, Name : String) return String is
      First : Positive := List'First;
      Stop  : Natural;
      Equal : Natural;
   begin
      while First <= List'Last loop
         Stop := Index (List (First .. List'Last), ";");
         Stop := (if Stop = 0 then List'Last + 1 else Stop);
         Equal := Index (List (First .. Stop - 1), "=");
         if Equal > 0 and then Lower (Trimmed (List (First .. Equal - 1))) = Lower (Name) then
            return Trimmed (List (Equal + 1 .. Stop - 1));
         end if;
         First := Stop + 1;
      end loop;
      return "";
   end Parameter;

   function From_Hexadecimal (Text : String) return Byte_Array is
      Result : Byte_Array (1 .. Text'Length / 2);

      function Digit (C : Character) return Byte is
        (case C is
            when '0' .. '9' => Character'Pos (C) - 48,
            when 'a' .. 'f' => Character'Pos (C) - 87,
            when 'A' .. 'F' => Character'Pos (C) - 55,
            when others     => 0);
   begin
      if Text'Length mod 2 /= 0 or else (for some C of Text => not Ada.Characters.Handling.Is_Hexadecimal_Digit (C))
      then
         return [1 .. 0 => 0];
      end if;
      for K in Result'Range loop
         Result (K) := Digit (Text (Text'First + 2 * Natural (K) - 2)) * 16
           + Digit (Text (Text'First + 2 * Natural (K) - 1));
      end loop;
      return Result;
   end From_Hexadecimal;

   function From_Base_64 (Text : String) return Byte_Array is
      Alphabet : constant String := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
      Stop     : Natural := Text'Last;
      Result   : Byte_Array (1 .. Text'Length);
      Last     : Byte_Offset := 0;
      Store    : Natural := 0;
      Bits     : Natural := 0;
      Place    : Natural;
   begin
      while Stop >= Text'First and then Text (Stop) = '=' loop
         Stop := Stop - 1;
      end loop;
      for C of Text (Text'First .. Stop) loop
         Place := Index (Alphabet, [C]);
         if Place = 0 then
            return [1 .. 0 => 0];
         end if;
         Store := (Store mod 2 ** 8) * 64 + Place - 1;
         Bits := Bits + 6;
         if Bits >= 8 then
            Bits := Bits - 8;
            Last := Last + 1;
            Result (Last) := Byte (Store / 2 ** Bits mod 256);
         end if;
      end loop;
      return Result (1 .. Last);
   end From_Base_64;

   function To_Base_64 (Text : String) return String is
      Alphabet : constant String := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
      Result   : String (1 .. (Text'Length + 2) / 3 * 4) := [others => '='];
      Place    : Positive := 1;
      Store    : Natural := 0;
      Bits     : Natural := 0;
   begin
      for C of Text loop
         Store := (Store mod 2 ** 6) * 256 + Character'Pos (C);
         Bits := Bits + 8;
         while Bits >= 6 loop
            Bits := Bits - 6;
            Result (Place) := Alphabet (Store / 2 ** Bits mod 64 + 1);
            Place := Place + 1;
         end loop;
      end loop;
      if Bits > 0 then
         Result (Place) := Alphabet ((Store * 2 ** (6 - Bits)) mod 64 + 1);
      end if;
      return Result;
   end To_Base_64;

   --  "12.5" or "1:02:03.5".
   procedure Get_Time (Text : String; Value : out Tick; Good : out Boolean) is
      First : constant Natural := Index (Text, ":");
      Next  : constant Natural := (if First = 0 then 0 else Index (Text (First + 1 .. Text'Last), ":"));
      Hours, Minutes : Natural;
   begin
      if First = 0 then
         Values.Get_Seconds (Text, Value, Good);
         return;
      end if;
      Value := 0;
      Good := Next > 0;
      if Good then
         Hours := Number (Text (Text'First .. First - 1), 10_000);
         Minutes := Number (Text (First + 1 .. Next - 1), 60);
         Values.Get_Seconds (Text (Next + 1 .. Text'Last), Value, Good);
         Good := Good and then Hours < 8_000 and then Minutes < 60 and then Value < 60 * Values.Second;
         if Good then
            Value := Value + Tick (Hours * 60 + Minutes) * 60 * Values.Second;
         end if;
      end if;
   end Get_Time;

   procedure Get_Range
     (Text : String; First : out Tick; Has_First : out Boolean; Last : out Tick; Has_Last, Good : out Boolean)
   is
      Clean : constant String := Trimmed (Text);
      Semi  : constant Natural := Index (Clean, ";");
      Stop  : constant Natural := (if Semi = 0 then Clean'Last else Semi - 1);
      Equal : constant Natural := Index (Clean, "=");
      Dash  : Natural;
   begin
      First := 0;
      Last := 0;
      Has_First := False;
      Has_Last := False;
      Good := Equal > 0 and then Lower (Trimmed (Clean (Clean'First .. Equal - 1))) = "npt";
      if not Good then
         return;
      end if;
      Dash := Index (Clean (Equal + 1 .. Stop), "-");
      declare
         A : constant String := Trimmed (Clean (Equal + 1 .. (if Dash = 0 then Stop else Dash - 1)));
         B : constant String := (if Dash = 0 then "" else Trimmed (Clean (Dash + 1 .. Stop)));
      begin
         if A'Length > 0 and then A /= "now" then
            Get_Time (A, First, Good);
            Has_First := Good;
         end if;
         if Good and then B'Length > 0 and then B /= "now" then
            Get_Time (B, Last, Good);
            Has_Last := Good and then Last > 0;
         end if;
      end;
   end Get_Range;

   procedure Read (Text : String; Result : out Description; Status : out Status_Code) is
      First : Positive := Text'First;
      Stop  : Natural;
      Seen  : Boolean := False;

      procedure Name_Form (Item : in out Medium; Value : String) is
         --  "96 H264/90000" or "97 mpeg4-generic/48000/2".
         Space : constant Natural := Index (Value, " ");
         Slash : constant Natural := Index (Value, "/");
         Again : constant Natural := (if Slash = 0 then 0 else Index (Value (Slash + 1 .. Value'Last), "/"));
      begin
         if Space = 0 or else Slash < Space
           or else Number (Value (Value'First .. Space - 1), 1_000) /= Item.Number
         then
            return;
         end if;
         declare
            Name : constant String := Lower (Trimmed (Value (Space + 1 .. Slash - 1)));
         begin
            Item.Form :=
              (if Name = "h264" then AVC
               elsif Name = "mpv" then MPEG_Video
               elsif Name = "mp4v-es" then MPEG4_Video
               elsif Name = "mpa" then MPEG_Sound
               elsif Name = "mpeg4-generic" then AAC_Units
               elsif Name = "mp4a-latm" then AAC_LATM
               elsif Name = "pcmu" then Mu_Law
               elsif Name = "pcma" then A_Law
               else Unknown);
         end;
         Item.Rate := Number (Trimmed (Value (Slash + 1 .. (if Again = 0 then Value'Last else Again - 1))), 0);
         if Again > 0 then
            Item.Channels := Number (Trimmed (Value (Again + 1 .. Value'Last)), 0);
         end if;
      end Name_Form;

      procedure Begin_Medium (Value : String) is
         --  "video 0 RTP/AVP 96 97": the first format counts.
         Item  : Medium;
         Words : array (1 .. 4) of Unbounded_String;
         From  : Natural := Value'First;
         Space : Natural;
      begin
         for W of Words loop
            exit when From > Value'Last;
            Space := Index (Value (From .. Value'Last), " ");
            Space := (if Space = 0 then Value'Last + 1 else Space);
            W := To_Unbounded_String (Value (From .. Space - 1));
            From := Space + 1;
         end loop;
         Item.Kind := (if Words (1) = "video" then Pictures elsif Words (1) = "audio" then Sound else Other);
         Item.Number := Number (To_String (Words (4)), 1_000);
         if Words (3) /= "RTP/AVP" and then Words (3) /= "RTP/AVP/TCP" and then Words (3) /= "RTP/AVPF" then
            Item.Kind := Other;
         end if;
         case Item.Number is
            when 0      =>
               Item.Form := Mu_Law;
               Item.Rate := 8_000;
               Item.Channels := 1;
            when 8      =>
               Item.Form := A_Law;
               Item.Rate := 8_000;
               Item.Channels := 1;
            when 14     =>
               Item.Form := MPEG_Sound;
               Item.Rate := 90_000;
            when 32     =>
               Item.Form := MPEG_Video;
               Item.Rate := 90_000;
            when others =>
               null;
         end case;
         Result.Media.Append (Item);
      end Begin_Medium;

      procedure Read_Attribute (Value : String) is
         Colon : constant Natural := Index (Value, ":");
         Name  : constant String := (if Colon = 0 then Value else Value (Value'First .. Colon - 1));
         Rest  : constant String := (if Colon = 0 then "" else Trimmed (Value (Colon + 1 .. Value'Last)));
         Start, Finish : Tick;
         Has_Start, Has_Finish, Good : Boolean;
      begin
         if Name = "range" then
            Get_Range (Rest, Start, Has_Start, Finish, Has_Finish, Good);
            if Good and then Has_Finish then
               Result.Has_Length := True;
               Result.Length := Tick'Max (Result.Length, Finish);
            end if;
         elsif Result.Media.Is_Empty then
            if Name = "control" then
               Result.Control := To_Unbounded_String (Rest);
            end if;
         else
            declare
               Item  : Medium := Result.Media.Last_Element;
               Space : constant Natural := Index (Rest, " ");
            begin
               if Name = "control" then
                  Item.Control := To_Unbounded_String (Rest);
               elsif Name = "rtpmap" then
                  Name_Form (Item, Rest);
               elsif Name = "fmtp" and then Space > 0
                 and then Number (Rest (Rest'First .. Space - 1), 1_000) = Item.Number
               then
                  Item.Parameters := To_Unbounded_String (Rest (Space + 1 .. Rest'Last));
               end if;
               Result.Media.Replace_Element (Result.Media.Last_Index, Item);
            end;
         end if;
      end Read_Attribute;
   begin
      Result := (others => <>);
      Status := Unknown_Format;
      while First <= Text'Last loop
         Stop := Index (Text (First .. Text'Last), [ASCII.LF]);
         Stop := (if Stop = 0 then Text'Last + 1 else Stop);
         declare
            Line : constant String := Trim
              (Text (First .. Stop - 1), Ada.Strings.Maps.Null_Set, Ada.Strings.Maps.To_Set (String'(' ' & ASCII.CR)));
         begin
            if Line'Length >= 2 and then Line (Line'First + 1) = '=' then
               declare
                  Value : constant String := Line (Line'First + 2 .. Line'Last);
               begin
                  case Line (Line'First) is
                     when 'v'    =>
                        Seen := Value = "0";
                     when 's'    =>
                        Result.Title := To_Unbounded_String (Trimmed (Value));
                     when 'm'    =>
                        if Natural (Result.Media.Length) = Most_Media then
                           Status := Over_Limit;
                           return;
                        end if;
                        Begin_Medium (Value);
                     when 'a'    =>
                        Read_Attribute (Value);
                     when others =>
                        null;
                  end case;
               end;
            end if;
         end;
         First := Stop + 1;
      end loop;
      if Seen then
         Status := Ok;
      end if;
   end Read;

end Videolib.Internal.Network.Descriptions;

with Ada.Unchecked_Conversion;
with Interfaces;

package body Videolib.Internal.FLV_Tags is

   use Interfaces;

   function To_Float is new Ada.Unchecked_Conversion (Unsigned_64, IEEE_Float_64);

   --  Levels of objects in objects, and entries of all of them, that are read.
   Max_Depth   : constant := 16;
   Max_Entries : constant := 65_536;
   Max_Tags    : constant := 256;

   function Number (Data : Byte_Array; From : Byte_Offset; Bytes : Positive) return Natural_64 is
      Result : Natural_64 := 0;
   begin
      for K in 0 .. Byte_Offset (Bytes) - 1 loop
         Result := Result * 256 + Natural_64 (Data (From + K));
      end loop;
      return Result;
   end Number;

   procedure Read_Header (Data : Byte_Array; Strict : Boolean; Item : out Tag_Header; Valid : out Boolean) is
      First : constant Byte := Data (Data'First);
      Time  : constant Natural_64 := Number (Data, Data'First + 4, 3) + Natural_64 (Data (Data'First + 7)) * 2 ** 24;
   begin
      Item :=
(Kind     =>
           (case First and 16#1F# is when 8 => Sound, when 9 => Picture, when 18 => Script, when others => Other),
         Filtered => (First and 16#20#) /= 0,
         Size     => Byte_Count (Number (Data, Data'First + 1, 3)),
         Time     => (if Time >= 2 ** 31 then Tick (Time) - 2 ** 32 else Tick (Time)));
      Valid := Item.Kind /= Other and then First < 64
        and then (not Strict or else Number (Data, Data'First + 8, 3) = 0);
   end Read_Header;

   function Codec_Of (Name : Codec_Name; Kind : Tag_Kind) return Codec_Id is
     (if Kind = Picture then
        (if Name = "2   " then Sorenson_H263
         elsif Name in "3   " | "6   " then Screen_Video
         elsif Name in "4   " | "5   " then VP6
         elsif Name in "7   " | "avc1" then AVC
         elsif Name in "12  " | "hvc1" then HEVC
         elsif Name = "vp08" then VP8
         elsif Name = "vp09" then VP9
         elsif Name = "av01" then AV1
         else Other_Video)
      else
        (if Name in "0   " | "3   " | "7   " | "8   " then PCM_Audio
         elsif Name = "1   " then ADPCM
         elsif Name in "2   " | "14  " | ".mp3" then MP3
         elsif Name in "4   " | "5   " | "6   " then Nellymoser
         elsif Name in "10  " | "mp4a" then AAC
         elsif Name = "11  " then Speex
         elsif Name = "Opus" then Opus
         elsif Name = "fLaC" then FLAC
         elsif Name = "ac-3" then AC3
         elsif Name = "ec-3" then EAC3
         else Other_Audio));

   --  A number of an older file as a name.
   function Name_Of (Value : Natural) return Codec_Name is
      Text : constant String := Value'Image;
   begin
      return Result : Codec_Name := "    " do
         Result (1 .. Text'Length - 1) := Text (Text'First + 1 .. Text'Last);
      end return;
   end Name_Of;

   procedure Read_Units
     (Data  : Byte_Array;
      Size  : Byte_Count;
      Kind  : Tag_Kind;
      Units : out Unit_Array;
      Count : out Natural;
      Whole : out Boolean;
      Valid : out Boolean)
   is
      Place : Byte_Count := 0;    --  of the next byte of the body

      --  Whether the next Bytes bytes are at hand; otherwise the reason is noted.
      function Has (Bytes : Byte_Count) return Boolean is
      begin
         if Place + Bytes > Size then
            Valid := False;
            return False;
         elsif Place + Bytes > Byte_Count (Data'Length) then
            Whole := False;
            return False;
         end if;
         return True;
      end Has;

      --  The next number, which is at hand.
      function Take (Bytes : Positive) return Natural_64 is
         Result : constant Natural_64 := Number (Data, Data'First + Byte_Offset (Place), Bytes);
      begin
         Place := Place + Byte_Count (Bytes);
         return Result;
      end Take;

      function Take_Name return Codec_Name is
         Result : Codec_Name;
      begin
         for C of Result loop
            C := Character'Val (Take (1));
         end loop;
         return Result;
      end Take_Name;

      procedure Add (Item : Unit) is
      begin
         if Count < Max_Units then
            Count := Count + 1;
            Units (Count) := Item;
         end if;
      end Add;

      --  The older tags have one track, whose codec is a number.
      procedure Read_Older (First : Natural) is
         Item : Unit;
         What : Natural_64;
      begin
         if Kind = Sound then
            Item.Name := Name_Of (First / 16);
            Item.Codec := Codec_Of (Item.Name, Kind);
            Item.Rate :=
              (case First / 4 mod 4 is when 0 => 5_512, when 1 => 11_025, when 2 => 22_050, when others => 44_100);
            Item.Bits := (if First / 2 mod 2 = 1 then 16 else 8);
            Item.Stereo := First mod 2 = 1;
            Item.Key := True;
         else
            Item.Name := Name_Of (First mod 16);
            Item.Codec := Codec_Of (Item.Name, Kind);
            Item.Key := First / 16 in 1 | 4;
            Item.Disposable := First / 16 = 3;
            if First / 16 = 5 then
               --  A command to the player.
               return;
            end if;
         end if;
         Item.Kind := Coded;
         if Item.Codec = AAC or else (Kind = Picture and then Item.Codec in AVC | HEVC) then
            if not Has (if Kind = Sound then 1 else 4) then
               return;
            end if;
            What := Take (1);
            Item.Kind := (case What is when 0 => Setup, when 1 => Coded, when 2 => Finish, when others => Skipped);
            if Kind = Picture then
               What := Take (3);
               Item.Shift := (if What >= 2 ** 23 then Tick (What) - 2 ** 24 else Tick (What));
            end if;
         end if;
         Item.First := Place;
         Item.Size := Size - Place;
         Add (Item);
      end Read_Older;

      --  The enhanced tags.
      procedure Read_Enhanced (First : Natural) is
         Item    : Unit;
         Packet  : Natural := First mod 16;
         Length  : Byte_Count;
         Stop    : Byte_Count;
         Several : Boolean := False;
         Mixed   : Boolean := False;
         Lone    : Boolean := True;

         --  What the packet types mean; those of sound and pictures share the first numbers.
         procedure Classify is
         begin
            Item.Kind :=
              (if Packet = 0 then Setup
               elsif Packet = 1 or else (Packet = 3 and then Kind = Picture) then Coded
               elsif Packet = 2 then Finish
               else Skipped);
         end Classify;
      begin
         Item.Key := Kind = Sound or else First / 16 mod 8 in 1 | 4;
         Item.Disposable := Kind = Picture and then First / 16 mod 8 = 3;
         --  Extensions of the header, which may follow each other.
         while Packet = 7 loop
            if not Has (1) then
               return;
            end if;
            Length := Byte_Count (Take (1)) + 1;
            if Length = 256 then
               if not Has (2) then
                  return;
               end if;
               Length := Byte_Count (Take (2)) + 1;
            end if;
            if not Has (Length + 1) then
               return;
            end if;
            Stop := Place + Length;
            if Length >= 3 and then Data (Data'First + Byte_Offset (Stop)) / 16 = 0 then
               Item.Nanoseconds := Natural (Natural_64'Min (Take (3), 999_999));
            end if;
            Place := Stop;
            Packet := Natural (Take (1)) mod 16;
         end loop;
         if Kind = Picture and then First / 16 mod 8 = 5 and then Packet /= 4 then
            return;
         end if;
         if Packet = (if Kind = Picture then 6 else 5) then
            if not Has (1) then
               return;
            end if;
            Several := True;
            declare
               Next : constant Natural := Natural (Take (1));
            begin
               Lone := Next / 16 = 0;
               Mixed := Next / 16 = 2;
               Packet := Next mod 16;
            end;
         end if;
         Classify;
         if not Mixed then
            if not Has (4) then
               return;
            end if;
            Item.Name := Take_Name;
         end if;
         loop
            Stop := Size;
            if Several then
               if Mixed then
                  if not Has (4) then
                     return;
                  end if;
                  Item.Name := Take_Name;
               end if;
               if not Has (1) then
                  return;
               end if;
               Item.Number := Natural (Take (1));
               if not Lone then
                  if not Has (3) then
                     return;
                  end if;
                  Length := Byte_Count (Take (3));
                  if Length > Size - Place then
                     Valid := False;
                     return;
                  end if;
                  Stop := Place + Length;
               end if;
            end if;
            Item.Codec := Codec_Of (Item.Name, Kind);
            Item.Shift := 0;
            if Kind = Picture and then Packet = 1 and then Item.Codec in AVC | HEVC then
               if Stop - Place < 3 then
                  Valid := False;
                  return;
               elsif not Has (3) then
                  return;
               end if;
               declare
                  Value : constant Natural_64 := Take (3);
               begin
                  Item.Shift := (if Value >= 2 ** 23 then Tick (Value) - 2 ** 24 else Tick (Value));
               end;
            end if;
            Item.First := Place;
            Item.Size := Stop - Place;
            Add (Item);
            Place := Stop;
            exit when not Several or else Lone or else Place >= Size;
         end loop;
      end Read_Enhanced;

      First : Natural;
   begin
      Units := [others => <>];
      Count := 0;
      Whole := True;
      Valid := True;
      --  A tag without a body is nothing.
      if Size = 0 or else not Has (1) then
         return;
      end if;
      First := Natural (Take (1));
      if (if Kind = Picture then First >= 128 else First / 16 = 9) then
         Read_Enhanced (First);
      else
         Read_Older (First);
      end if;
   end Read_Units;

   ---------------------------------------------------------------------------------------------------------------
   --  Script data are a name and a value (E.4.4).

   procedure Read_Script (Data : Byte_Array; Item : in out Script_Values; Valid : out Boolean) is
      Place   : Byte_Offset := Data'First;
      Entries : Natural := 0;

      function Has (Bytes : Byte_Offset) return Boolean is
      begin
         if Bytes > Data'Last - Place + 1 then
            Valid := False;
         end if;
         return Valid;
      end Has;

      --  A text with a length of so many bytes.
      procedure Read_Text (Length_Bytes : Positive; Text : out US.Unbounded_String) is
         Length : Byte_Offset;
      begin
         Text := US.Null_Unbounded_String;
         if not Has (Byte_Offset (Length_Bytes)) then
            return;
         end if;
         Length := Byte_Offset (Number (Data, Place, Length_Bytes));
         Place := Place + Byte_Offset (Length_Bytes);
         if Has (Length) then
            for K in Place .. Place + Length - 1 loop
               US.Append (Text, Character'Val (Data (K)));
            end loop;
            Place := Place + Length;
         end if;
      end Read_Text;

      procedure Read_Value (Name : String; Depth : Natural);

      --  Names and values up to an empty name and the mark of an end, or the end of the data, which some files lack.
      procedure Read_Members (Depth : Natural) is
         Name : US.Unbounded_String;
      begin
         loop
            exit when Place > Data'Last;
            Read_Text (2, Name);
            exit when not Valid;
            if US.Length (Name) = 0 and then Place <= Data'Last and then Data (Place) = 9 then
               Place := Place + 1;
               exit;
            end if;
            exit when not Has (1);
            Read_Value (US.To_String (Name), Depth);
            exit when not Valid;
         end loop;
      end Read_Members;

      procedure Note (Name : String; Value : Long_Float) is
         function Size return Natural is (if Value in 1.0 .. 65_535.0 then Natural (Value) else 0);
      begin
         if Name = "duration" then
            Item.Duration := Value;
         elsif Name = "width" then
            Item.Width := Size;
         elsif Name = "height" then
            Item.Height := Size;
         elsif Name = "framerate" then
            Item.Frame_Rate := Value;
         elsif Name = "filesize" then
            Item.File_Size := Value;
         elsif Name = "audiocodecid" then
            Item.Sound_Expected := True;
         elsif Name = "videocodecid" then
            Item.Pictures_Expected := True;
         end if;
      end Note;

      procedure Read_Value (Name : String; Depth : Natural) is
         Kind : Byte;
         Text : US.Unbounded_String;
      begin
         Entries := Entries + 1;
         if Depth > Max_Depth or else Entries > Max_Entries then
            Valid := False;
            return;
         elsif not Has (1) then
            return;
         end if;
         Kind := Data (Place);
         Place := Place + 1;
         case Kind is
            when 0 =>
               if Has (8) then
                  declare
                     Bits  : Unsigned_64 := 0;
                     Value : IEEE_Float_64;
                  begin
                     for K in Place .. Place + 7 loop
                        Bits := Shift_Left (Bits, 8) or Unsigned_64 (Data (K));
                     end loop;
                     Place := Place + 8;
                     --  Neither infinite nor no number.
                     if (Shift_Right (Bits, 52) and 16#7FF#) /= 16#7FF# then
                        Value := To_Float (Bits);
                        if Depth = 1 then
                           Note (Name, Long_Float (Value));
                        end if;
                     end if;
                  end;
               end if;
            when 1 =>
               if Has (1) then
                  Place := Place + 1;
               end if;
            when 2 | 12 =>
               Read_Text ((if Kind = 2 then 2 else 4), Text);
               if Valid and then Depth = 1 then
                  if Name = "audiocodecid" then
                     Item.Sound_Expected := True;
                  elsif Name = "videocodecid" then
                     Item.Pictures_Expected := True;
                  elsif US.Length (Text) > 0 and then Natural (Item.Tags.Length) < Max_Tags then
                     Item.Tags.Append
                       (Videolib.Metadata.Tag'
                          (Track => No_Track, Name => US.To_Unbounded_String (Name), Value => Text));
                  end if;
               end if;
            when 3 =>
               Read_Members (Depth + 1);
            when 5 | 6 | 9 =>
               null;
            when 7 =>
               if Has (2) then
                  Place := Place + 2;
               end if;
            when 8 =>
               if Has (4) then
                  Place := Place + 4;
                  Read_Members (Depth + 1);
               end if;
            when 10 =>
               if Has (4) then
                  --  Nameless values: an entry of depth 1 would need a name.
                  declare
                     Length : constant Natural_64 := Number (Data, Place, 4);
                  begin
                     Place := Place + 4;
                     for K in 1 .. Length loop
                        Read_Value ("", Depth + 2);
                        exit when not Valid;
                     end loop;
                  end;
               end if;
            when 11 =>
               if Has (10) then
                  Place := Place + 10;
               end if;
            when others =>
               Valid := False;
         end case;
      end Read_Value;

      Name : US.Unbounded_String;
   begin
      Valid := True;
      if not Has (1) then
         return;
      elsif Data (Place) /= 2 then
         Valid := False;
         return;
      end if;
      Place := Place + 1;
      Read_Text (2, Name);
      if Valid and then US."=" (Name, "onMetaData") and then Place <= Data'Last then
         Item.Found := True;
         Read_Value ("", 0);
      end if;
   end Read_Script;

end Videolib.Internal.FLV_Tags;

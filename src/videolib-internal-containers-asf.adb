with Ada.Strings.Unbounded;
with Videolib.Internal.Audio_Lead;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Video_Tags;
with Videolib.Internal.Wave_Formats;
with Videolib.Tracks;

package body Videolib.Internal.Containers.ASF is

   use Ada.Strings.Unbounded;
   use Videolib.Diagnostics;
   use type Byte;
   use type Byte_Array;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;

   package TS renames Videolib.Timestamps;

   ---------------------------------------------------------------------------------------------------------------
   --  Identifiers

   subtype GUID is Byte_Array (1 .. 16);

   --  An identifier as it is stored: its first three groups have their lowest bytes first.
   function Id (Text : String) return GUID is
      Order  : constant array (GUID'Range) of Positive :=
        [7, 5, 3, 1, 12, 10, 17, 15, 20, 22, 25, 27, 29, 31, 33, 35];
      Result : GUID;

      function Digit (Item : Character) return Byte is
        (if Item in '0' .. '9' then Character'Pos (Item) - Character'Pos ('0')
         else Character'Pos (Item) - Character'Pos ('A') + 10);
   begin
      for K in Result'Range loop
         Result (K) := 16 * Digit (Text (Text'First + Order (K) - 1)) + Digit (Text (Text'First + Order (K)));
      end loop;
      return Result;
   end Id;

   Header_Object        : constant GUID := Id ("75B22630-668E-11CF-A6D9-00AA0062CE6C");
   Data_Object          : constant GUID := Id ("75B22636-668E-11CF-A6D9-00AA0062CE6C");
   Simple_Index_Object  : constant GUID := Id ("33000890-E5B1-11CF-89F4-00A0C90349CB");
   Index_Object         : constant GUID := Id ("D6E229D3-35DA-11D1-9034-00A0C90349BE");
   File_Object          : constant GUID := Id ("8CABDCA1-A947-11CF-8EE4-00C00C205365");
   Stream_Object        : constant GUID := Id ("B7DC0791-A9B7-11CF-8EE6-00C00C205365");
   Extension_Object     : constant GUID := Id ("5FBF03B5-A92E-11CF-8EE3-00C00C205365");
   Marker_Object        : constant GUID := Id ("F487CD01-A951-11CF-8EE6-00C00C205365");
   Description_Object   : constant GUID := Id ("75B22633-668E-11CF-A6D9-00AA0062CE6C");
   Extended_Description : constant GUID := Id ("D2D0A440-E307-11D2-97F0-00A0C95EA850");
   Bitrate_Object       : constant GUID := Id ("7BF875CE-468D-11D1-8D82-006097C9A2B2");
   Encryption_Object    : constant GUID := Id ("2211B3FB-BD23-11D2-B4B7-00A0C955FC6E");
   Extended_Encryption  : constant GUID := Id ("298AE614-2622-4C17-B935-DAE07EE9289C");
   Advanced_Encryption  : constant GUID := Id ("43058533-6981-49E6-9B74-AD12CB86D58C");
   Extended_Stream      : constant GUID := Id ("14E6A5CB-C672-4332-8399-A96952065B5A");
   Language_Object      : constant GUID := Id ("7C4346A9-EFE0-4BFC-B229-393EDE415C85");
   Metadata_Object      : constant GUID := Id ("C5F8CBEA-5BAF-4877-8467-AA8C44FA4CCA");

   Audio_Media  : constant GUID := Id ("F8699E40-5B4D-11CF-A8FD-00805F5C442B");
   Video_Media  : constant GUID := Id ("BC19EFC0-5B4D-11CF-A8FD-00805F5C442B");
   Audio_Spread : constant GUID := Id ("BFC3CD50-618F-11CF-8BB2-00AA00B4E220");

   ---------------------------------------------------------------------------------------------------------------
   --  Objects

   --  An identifier and a size.
   Object_Head : constant := 24;

   Max_Header_Objects : constant := 10_000;
   Max_Chapters       : constant := 10_000;
   Max_Packet_Size    : constant := 16 * 1024 * 1024;

   function U16 (Data : Byte_Array; At_Place : Byte_Offset) return Natural is
     (Natural (Data (At_Place)) + 256 * Natural (Data (At_Place + 1)));

   function U32 (Data : Byte_Array; At_Place : Byte_Offset) return Natural_64 is
     (Natural_64 (U16 (Data, At_Place)) + 65_536 * Natural_64 (U16 (Data, At_Place + 2)));

   --  Larger values than fit are the largest one.
   function U64 (Data : Byte_Array; At_Place : Byte_Offset) return Natural_64 is
     (if Data (At_Place + 7) >= 128 then Natural_64'Last
      else U32 (Data, At_Place) + 2 ** 32 * U32 (Data, At_Place + 4));

   --  The text of UTF-16 units, the lower byte first, up to a NUL.
   function Text_Of (Data : Byte_Array) return String is
      Result : Unbounded_String;
      Place  : Byte_Offset := Data'First;
      Value  : Natural;

      procedure Give (Bits : Natural; First : Natural) is
      begin
         Append (Result, Character'Val (First + Value / 2 ** Bits));
         for K in reverse 0 .. Bits / 6 - 1 loop
            Append (Result, Character'Val (128 + Value / 64 ** K mod 64));
         end loop;
      end Give;
   begin
      while Place + 1 <= Data'Last loop
         Value := U16 (Data, Place);
         Place := Place + 2;
         exit when Value = 0;
         if Value in 16#D800# .. 16#DBFF# and then Place + 1 <= Data'Last
           and then U16 (Data, Place) in 16#DC00# .. 16#DFFF#
         then
            Value := 16#1_0000# + (Value - 16#D800#) * 1_024 + U16 (Data, Place) - 16#DC00#;
            Place := Place + 2;
         elsif Value in 16#D800# .. 16#DFFF# then
            Value := 16#FFFD#;
         end if;
         if Value < 128 then
            Append (Result, Character'Val (Value));
         elsif Value < 2_048 then
            Give (6, 192);
         elsif Value < 65_536 then
            Give (12, 224);
         else
            Give (18, 240);
         end if;
      end loop;
      return To_String (Result);
   end Text_Of;

   procedure Warn (Env : in out Environment; Code : Diagnostic_Code; Text : String; Offset : Byte_Count) is
   begin
      Add (Env.Diagnostics, Code, Warning, Text, Offset => Long_Long_Integer (Offset));
   end Warn;

   --  Pass over bytes. A source that cannot seek is only read onwards.
   procedure Pass
     (D : ASF_Demuxer; Env : in out Environment; Offset, Size : Byte_Count; Status : out Status_Code)
   is
      Place : Byte_Count := Offset;
      Left  : Byte_Count := Size;
      Data  : Byte_Array (1 .. 4_096);
      Count : Byte_Offset;
   begin
      Status := Ok;
      if D.Can_Seek then
         return;
      end if;
      while Left > 0 loop
         Count := Byte_Offset (Byte_Count'Min (Left, Data'Length));
         Read_Exact (Env, Place, Data (1 .. Count), Status);
         exit when Status /= Ok;
         Place := Place + Byte_Count (Count);
         Left := Left - Byte_Count (Count);
      end loop;
   end Pass;

   --  A time in hundreds of nanoseconds as milliseconds.
   function Milliseconds (Value : Natural_64) return Tick is (Tick (Value / 10_000));

   --  What the header says about a stream besides its own object.
   type Stream_Note is record
      Frame_Time : Natural_64 := 0;
      Bit_Rate   : Natural_64 := 0;
      Language   : Integer := -1;
      Name       : Unbounded_String;
      Aspect_X   : Natural_64 := 0;
      Aspect_Y   : Natural_64 := 0;
      Protected_Content : Boolean := False;
   end record;
   subtype Stream_Number is Natural range 1 .. 127;
   type Note_List is array (Stream_Number) of Stream_Note;

   package Text_Vectors is new Ada.Containers.Vectors (Natural, Unbounded_String);

   --  What is gathered while the header is read.
   type Header_State is record
      Notes     : Note_List;
      Languages : Text_Vectors.Vector;
      Known     : Boolean := False;
      Live      : Boolean := False;
      Duration  : Natural_64 := 0;
      Locked    : Boolean := False;
      Objects   : Natural := 0;
      Text_Room : Byte_Count := 0;
   end record;

   ---------------------------------------------------------------------------------------------------------------
   --  Streams

   --  Read a Stream Properties Object, whose fields begin at Data'First.
   procedure Read_Stream
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Data   : Byte_Array;
      Offset : Byte_Count;
      State  : in out Header_State;
      Info   : in out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Base   : constant Byte_Offset := Data'First;
      S      : Stream;
      T      : Videolib.Tracks.Track_Info;
      First  : constant Byte_Offset := Base + 54;
      Length : Natural_64;
      Check  : Natural_64;

      procedure Keep_Setup (From : Byte_Offset; Count : Natural_64) is
      begin
         if Byte_Count (Count) > Env.Bounds.Max_Metadata_Field then
            Add (Env.Diagnostics, Metadata_Limit, Warning, "codec private data beyond Max_Metadata_Field",
                 Track => T.Id);
            T.Support := Over_Limit;
            return;
         end if;
         T.Codec_Private.Reserve_Capacity (Ada.Containers.Count_Type (Count));
         for B of Data (From .. From + Byte_Offset (Count) - 1) loop
            T.Codec_Private.Append (B);
         end loop;
      end Keep_Setup;

      procedure Describe_Sound is
         Tag   : Natural_64;
         Extra : Natural_64 := 0;
         Align : Natural;
         Needs : Audio_Lead.Lead;
      begin
         T.Kind := Videolib.Tracks.Audio_Track;
         if Length < 16 then
            Warn (Env, Asf_Bad_Object, "ASF: a sound format that is too short", Offset);
            T.Support := Malformed;
            return;
         end if;
         S.Sound := True;
         Tag := Natural_64 (U16 (Data, First));
         T.Audio.Channels_Known := True;
         T.Audio.Channels := U16 (Data, First + 2);
         T.Audio.Rate_Known := True;
         T.Audio.Sample_Rate := U32 (Data, First + 4);
         T.Audio.Bits_Known := True;
         T.Audio.Bits_Per_Sample := U16 (Data, First + 14);
         S.Bytes_A_Second := U32 (Data, First + 8);
         Align := U16 (Data, First + 12);
         if Length >= 18 then
            Extra := Natural_64'Min (Natural_64 (U16 (Data, First + 16)), Length - 18);
            if Tag = 16#FFFE# and then Extra >= 22 then
               Tag := Natural_64 (U16 (Data, First + 24));
            end if;
         end if;
         T.Codec := Wave_Formats.Codec_Of_Tag (Tag);
         T.Codec_Tag := To_Unbounded_String ("wFormatTag" & Natural_64'Image (Tag));
         Keep_Setup (First, (if Length >= 18 then 18 + Extra else 16));
         Needs := Audio_Lead.Lead_Of
           (T.Codec, T.Audio.Sample_Rate, T.Audio.Channels = 1, Cut => True, History => Audio_Lead.History (T));
         S.Lead := 250;
         if Needs.Packets > 0 and then T.Audio.Sample_Rate > 0 then
            S.Lead := S.Lead + Tick (Needs.Packets) * 1_000
              * (if Audio_Lead.History (T) > 1 then Tick (Audio_Lead.Packet_Samples (T)) else 1_152)
              / Tick (T.Audio.Sample_Rate);
            if S.Bytes_A_Second > 0 then
               S.Lead := S.Lead
                 + Tick (Align) * 1_000 * Tick (Integer'Min (Needs.Packets, 4)) / Tick (S.Bytes_A_Second);
            end if;
         end if;
         --  Spread sound: the span, the size of a packet and that of a piece.
         if Data (Base + 16 .. Base + 31) = Audio_Spread and then Check >= 5 then
            S.Span := Natural (Data (First + Byte_Offset (Length)));
            S.Portion := U16 (Data, First + Byte_Offset (Length) + 1);
            S.Piece := U16 (Data, First + Byte_Offset (Length) + 3);
            if S.Span < 2 or else S.Portion = 0 or else S.Piece = 0 or else S.Portion mod S.Piece /= 0
              or else S.Portion / S.Piece < 2
            then
               S.Span := 1;
            end if;
         end if;
      end Describe_Sound;

      procedure Describe_Picture is
         Format : constant Byte_Offset := First + 11;
         Size   : Natural_64;
         Tag    : String (1 .. 4);
         Height : Natural_64;
      begin
         T.Kind := Videolib.Tracks.Video_Track;
         if Length < 11 + 40 then
            Warn (Env, Asf_Bad_Object, "ASF: a picture format that is too short", Offset);
            T.Support := Malformed;
            return;
         end if;
         S.Picture := True;
         --  Some files state the size of the bitmap header alone.
         Size := Natural_64'Max (40, Natural_64'Min (Length - 11, Natural_64 (U16 (Data, First + 9))));
         for K in Tag'Range loop
            Tag (K) := Character'Val (Data (Format + 15 + Byte_Offset (K)));
         end loop;
         T.Codec_Tag := To_Unbounded_String (Tag);
         T.Codec := Video_Tags.Codec_Of (Tag);
         if T.Codec = Other_Video then
            T.Support := Unsupported_Codec;
         end if;
         T.Video.Coded_Width := Natural (Natural_64'Min (U32 (Data, Format + 4), 2 ** 24));
         Height := U32 (Data, Format + 8);
         if Height >= 2 ** 31 then
            Height := 2 ** 32 - Height;
         end if;
         T.Video.Coded_Height := Natural (Natural_64'Min (Height, 2 ** 24));
         T.Video.Size_Known := T.Video.Coded_Width > 0 and then T.Video.Coded_Height > 0;
         Keep_Setup (Format + 40, Size - 40);
         --  The times of pictures that refer to later ones follow the order of the file.
         S.Ordered := T.Codec in MJPEG | WMV1 | WMV2 | MS_MPEG4_V1 .. MS_MPEG4_V3 | VP3 | VP6 | VP8 | VP9;
      end Describe_Picture;

      Number : Natural;
   begin
      Status := Ok;
      if Data'Length < 54 then
         Warn (Env, Asf_Bad_Object, "ASF: a stream description that is too short", Offset);
         return;
      end if;
      Length := U32 (Data, Base + 40);
      Check := U32 (Data, Base + 44);
      Number := U16 (Data, Base + 48) mod 128;
      if Length + Check > Natural_64 (Data'Length - 54) or else Number = 0
        or else (for some Other of D.Streams => Other.Number = Number)
      then
         Warn (Env, Asf_Bad_Object, "ASF: a damaged or repeated stream description", Offset);
         return;
      elsif Natural (D.Streams.Length) >= Env.Bounds.Max_Tracks then
         Add (Env.Diagnostics, Track_Limit, Detail => "ASF: more tracks than Max_Tracks");
         Status := Over_Limit;
         return;
      end if;
      S.Number := Number;
      S.Shift := Milliseconds (U64 (Data, Base + 32));
      T.Id := Track_Id (Natural (D.Streams.Length) + 1);
      T.Container_Number := Natural_64 (Number);
      T.Time_Base := TS.Milliseconds;
      T.Support := Ok;
      if U16 (Data, Base + 48) >= 2 ** 15 then
         State.Notes (Number).Protected_Content := True;
      end if;
      if Data (Base .. Base + 15) = Audio_Media then
         Describe_Sound;
      elsif Data (Base .. Base + 15) = Video_Media then
         Describe_Picture;
      else
         --  Commands, still pictures, files.
         T.Kind := Videolib.Tracks.Other_Track;
         T.Support := Unsupported_Codec;
      end if;
      D.Streams.Append (S);
      Info.Tracks.Append (T);
   end Read_Stream;

   ---------------------------------------------------------------------------------------------------------------
   --  The header

   --  Keep a tag, as far as there is room.
   procedure Add_Tag
     (Env   : in out Environment;
      State : in out Header_State;
      Info  : in out Videolib.Metadata.Media_Info;
      Name  : String;
      Value : String)
   is
      Text : constant String := Clean_Text (Env, Value);
      Size : constant Byte_Count := Byte_Count (Name'Length + Text'Length);
   begin
      if Text = "" or else Byte_Count (Text'Length) > Env.Bounds.Max_Metadata_Field or else Size > State.Text_Room then
         return;
      end if;
      State.Text_Room := State.Text_Room - Size;
      if Name = "title" and then Length (Info.Title) = 0 then
         Info.Title := To_Unbounded_String (Text);
      end if;
      Info.Tags.Append
        (Videolib.Metadata.Tag'(No_Track, To_Unbounded_String (Clean_Text (Env, Name)), To_Unbounded_String (Text)));
   end Add_Tag;

   --  Read the fields of an object other than a stream's. Offsets of fields are counted from Data'First. False when
   --  the object is damaged.
   function Read_Object
     (D     : in out ASF_Demuxer;
      Env   : in out Environment;
      Kind  : GUID;
      Data  : Byte_Array;
      State : in out Header_State;
      Info  : in out Videolib.Metadata.Media_Info) return Boolean
   is
      Place : Byte_Offset := Data'First;

      function Left return Natural_64 is (Natural_64 (Byte_Offset'Max (0, Data'Last - Place + 1)));

      --  The next Count bytes.
      function Take (Count : Natural_64) return Byte_Array is
         First : constant Byte_Offset := Place;
      begin
         Place := Place + Byte_Offset (Count);
         return Data (First .. Place - 1);
      end Take;

      --  A value of a described type as text; bytes and identifiers have none.
      function Image (Kind : Natural; Value : Byte_Array) return String is
         Number : Natural_64;
      begin
         case Kind is
            when 0 => return Text_Of (Value);
            when 2 .. 5 =>
               if Value'Length >= 8 then
                  Number := U64 (Value, Value'First);
               elsif Value'Length >= 4 then
                  Number := U32 (Value, Value'First);
               elsif Value'Length >= 2 then
                  Number := Natural_64 (U16 (Value, Value'First));
               else
                  return "";
               end if;
               declare
                  Text : constant String := Natural_64'Image (Number);
               begin
                  return Text (Text'First + 1 .. Text'Last);
               end;
            when others => return "";
         end case;
      end Image;

      function Read_File return Boolean is
         Flags : Natural_64;
      begin
         if Data'Length < 80 then
            return False;
         end if;
         Flags := U32 (Data, Place + 64);
         State.Known := True;
         State.Live := Flags mod 2 = 1;
         State.Duration := U64 (Data, Place + 40);
         D.Preroll := Tick (Natural_64'Min (U64 (Data, Place + 56), 2 ** 40));
         D.Packet_Size := Byte_Count (Natural_64'Max (U32 (Data, Place + 68), U32 (Data, Place + 72)));
         return True;
      end Read_File;

      function Read_Description return Boolean is
         Names  : constant array (1 .. 5) of Unbounded_String :=
           [To_Unbounded_String ("title"), To_Unbounded_String ("artist"), To_Unbounded_String ("copyright"),
            To_Unbounded_String ("comment"), To_Unbounded_String ("rating")];
         Sizes  : array (Names'Range) of Natural_64;
      begin
         if Data'Length < 10 then
            return False;
         end if;
         for K in Sizes'Range loop
            Sizes (K) := Natural_64 (U16 (Data, Place));
            Place := Place + 2;
         end loop;
         for K in Sizes'Range loop
            if Sizes (K) > Left then
               return False;
            end if;
            Add_Tag (Env, State, Info, To_String (Names (K)), Text_Of (Take (Sizes (K))));
         end loop;
         return True;
      end Read_Description;

      function Read_Descriptors return Boolean is
         Count  : Natural;
         Size   : Natural_64;
         Format : Natural;
      begin
         if Left < 2 then
            return False;
         end if;
         Count := U16 (Data, Place);
         Place := Place + 2;
         for K in 1 .. Count loop
            if Left < 2 then
               return False;
            end if;
            Size := Natural_64 (U16 (Data, Place));
            Place := Place + 2;
            if Size + 4 > Left then
               return False;
            end if;
            declare
               Name : constant String := Text_Of (Take (Size));
            begin
               Format := U16 (Data, Place);
               Size := Natural_64 (U16 (Data, Place + 2));
               Place := Place + 4;
               if Size > Left then
                  return False;
               end if;
               Add_Tag
                 (Env, State, Info,
                  (if Name = "WM/AlbumTitle" then "album" elsif Name = "WM/Genre" then "genre"
                   elsif Name = "WM/Year" then "date" elsif Name = "WM/TrackNumber" then "track" else Name),
                  Image (Format, Take (Size)));
            end;
         end loop;
         return True;
      end Read_Descriptors;

      function Read_Metadata return Boolean is
         Count, Number, Format : Natural;
         Name_Size, Size       : Natural_64;
      begin
         if Left < 2 then
            return False;
         end if;
         Count := U16 (Data, Place);
         Place := Place + 2;
         for K in 1 .. Count loop
            if Left < 12 then
               return False;
            end if;
            Number := U16 (Data, Place + 2);
            Name_Size := Natural_64 (U16 (Data, Place + 4));
            Format := U16 (Data, Place + 6);
            Size := U32 (Data, Place + 8);
            Place := Place + 12;
            if Name_Size + Size > Left then
               return False;
            end if;
            declare
               Name  : constant String := Text_Of (Take (Name_Size));
               Value : constant Byte_Array := Take (Size);
            begin
               if Name in "AspectRatioX" | "AspectRatioY" and then Format in 3 .. 5 and then Number <= 127
                 and then Value'Length in 2 | 4 | 8
               then
                  --  Zero stands for the whole file.
                  for N in (if Number = 0 then 1 else Number) .. (if Number = 0 then 127 else Number) loop
                     declare
                        Amount : constant Natural_64 :=
                          (if Value'Length = 2 then Natural_64 (U16 (Value, Value'First))
                           else U32 (Value, Value'First));
                     begin
                        if Name = "AspectRatioX" then
                           State.Notes (N).Aspect_X := Amount;
                        else
                           State.Notes (N).Aspect_Y := Amount;
                        end if;
                     end;
                  end loop;
               elsif Number = 0 then
                  Add_Tag (Env, State, Info, Name, Image (Format, Value));
               end if;
            end;
         end loop;
         return True;
      end Read_Metadata;

      function Read_Languages return Boolean is
         Count : Natural;
         Size  : Natural_64;
      begin
         if Left < 2 then
            return False;
         end if;
         Count := U16 (Data, Place);
         Place := Place + 2;
         for K in 1 .. Count loop
            if Left < 1 then
               return False;
            end if;
            Size := Natural_64 (Data (Place));
            Place := Place + 1;
            if Size > Left then
               return False;
            end if;
            State.Languages.Append (To_Unbounded_String (Clean_Text (Env, Text_Of (Take (Size)))));
         end loop;
         return True;
      end Read_Languages;

      function Read_Rates return Boolean is
         Count  : Natural;
         Number : Natural;
      begin
         if Left < 2 then
            return False;
         end if;
         Count := U16 (Data, Place);
         Place := Place + 2;
         if Natural_64 (Count) * 6 > Left then
            return False;
         end if;
         for K in 1 .. Count loop
            Number := U16 (Data, Place) mod 128;
            if Number > 0 then
               State.Notes (Number).Bit_Rate := U32 (Data, Place + 2);
            end if;
            Place := Place + 6;
         end loop;
         return True;
      end Read_Rates;

      function Read_Markers return Boolean is
         Count : Natural_64;
         Size  : Natural_64;
         Text  : Natural_64;
         Item  : Videolib.Metadata.Chapter;
      begin
         if Data'Length < 24 then
            return False;
         end if;
         Count := U32 (Data, Place + 16);
         Size := Natural_64 (U16 (Data, Place + 22));
         Place := Place + 24;
         if Size > Left then
            return False;
         end if;
         Place := Place + Byte_Offset (Size);
         for K in 1 .. Count loop
            exit when K > Max_Chapters;
            if Left < 18 then
               return False;
            end if;
            Item.Start := TS.At_Tick
              (Tick'Max (0, Tick (Natural_64'Min (U64 (Data, Place + 8), 2 ** 56)) - D.Preroll * 10_000) * 100);
            Size := Natural_64 (U16 (Data, Place + 16));
            Place := Place + 18;
            if Size < 12 or else Size > Left then
               return False;
            end if;
            --  The length counts characters or, in older files, bytes.
            Text := Natural_64'Min (2 * U32 (Data, Place + 8), Size - 12);
            Item.Title := To_Unbounded_String
              (Clean_Text (Env, Text_Of (Data (Place + 12 .. Place + 11 + Byte_Offset (Text)))));
            Place := Place + Byte_Offset (Size);
            Info.Chapters.Append (Item);
         end loop;
         return True;
      end Read_Markers;

      --  An extended stream description without the object in it.
      function Read_Extended return Boolean is
         Number : Natural;
         Names  : Natural;
         Extras : Natural;
         Size   : Natural_64;
         Result : Status_Code;
      begin
         if Data'Length < 64 then
            return False;
         end if;
         Number := U16 (Data, Place + 48);
         if Number not in Stream_Number then
            return False;
         end if;
         declare
            Note : Stream_Note renames State.Notes (Number);
         begin
            if Note.Bit_Rate = 0 then
               Note.Bit_Rate := U32 (Data, Place + 16);
            end if;
            Note.Language := U16 (Data, Place + 50);
            Note.Frame_Time := U64 (Data, Place + 52);
            Names := U16 (Data, Place + 60);
            Extras := U16 (Data, Place + 62);
            Place := Place + 64;
            for K in 1 .. Names loop
               if Left < 4 then
                  return False;
               end if;
               Size := Natural_64 (U16 (Data, Place + 2));
               Place := Place + 4;
               if Size > Left then
                  return False;
               end if;
               if K = 1 then
                  Note.Name := To_Unbounded_String (Clean_Text (Env, Text_Of (Take (Size))));
               else
                  Place := Place + Byte_Offset (Size);
               end if;
            end loop;
         end;
         for K in 1 .. Extras loop
            if Left < 22 then
               return False;
            end if;
            Size := U32 (Data, Place + 18);
            Place := Place + 22;
            if Size > Left then
               return False;
            end if;
            Place := Place + Byte_Offset (Size);
         end loop;
         if Left >= Object_Head and then Data (Place .. Place + 15) = Stream_Object then
            Size := U64 (Data, Place + 16);
            if Size not in Object_Head .. Left then
               return False;
            end if;
            Read_Stream
              (D, Env, Data (Place + Object_Head .. Place + Byte_Offset (Size) - 1), 0, State, Info, Result);
            return Result = Ok;
         end if;
         return True;
      end Read_Extended;

      --  Content encryption records, which name streams or the whole file.
      function Read_Protection return Boolean is
         Count, Names, Number : Natural;
         Size                 : Natural_64;
      begin
         if Left < 2 then
            return False;
         end if;
         Count := U16 (Data, Place);
         Place := Place + 2;
         for K in 1 .. Count loop
            if Left < 22 then
               return False;
            end if;
            Names := U16 (Data, Place + 20);
            Place := Place + 22;
            for N in 1 .. Names loop
               if Left < 4 then
                  return False;
               end if;
               Size := Natural_64 (U16 (Data, Place + 2));
               if Size + 4 > Left then
                  return False;
               end if;
               Number := (if U16 (Data, Place) = 1 and then Size >= 2 then U16 (Data, Place + 4) else 0);
               if Number in Stream_Number then
                  State.Notes (Number).Protected_Content := True;
               else
                  State.Locked := True;
               end if;
               Place := Place + 4 + Byte_Offset (Size);
            end loop;
            if Left < 4 then
               return False;
            end if;
            Size := U32 (Data, Place);
            Place := Place + 4;
            if Size > Left then
               return False;
            end if;
            Place := Place + Byte_Offset (Size);
         end loop;
         return True;
      end Read_Protection;
   begin
      if Kind = File_Object then
         return Read_File;
      elsif Kind = Description_Object then
         return Read_Description;
      elsif Kind = Extended_Description then
         return Read_Descriptors;
      elsif Kind = Metadata_Object then
         return Read_Metadata;
      elsif Kind = Language_Object then
         return Read_Languages;
      elsif Kind = Bitrate_Object then
         return Read_Rates;
      elsif Kind = Marker_Object then
         return Read_Markers;
      elsif Kind = Extended_Stream then
         return Read_Extended;
      else
         return Read_Protection;
      end if;
   end Read_Object;

   --  Read the objects between two places of the header.
   procedure Read_Objects
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      From   : Byte_Count;
      Stop   : Byte_Count;
      Inner  : Boolean;
      State  : in out Header_State;
      Info   : in out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Place : Byte_Count := From;
      Head  : Byte_Array (1 .. Object_Head);
      Kind  : GUID;
      Size  : Byte_Count;
      Body_Size : Byte_Count;
      Storage   : Buffers.Shared_Buffer;
   begin
      Status := Ok;
      while Stop - Place >= Object_Head loop
         State.Objects := State.Objects + 1;
         if State.Objects > Max_Header_Objects then
            Add (Env.Diagnostics, Generic_Limit, Detail => "ASF: more than 10000 objects in the header");
            Status := Over_Limit;
            return;
         end if;
         Read_Exact (Env, Place, Head, Status);
         if Status /= Ok then
            return;
         end if;
         Kind := Head (1 .. 16);
         Size := Byte_Count (U64 (Head, 17));
         if Size < Object_Head or else Size > Stop - Place then
            Warn (Env, Asf_Bad_Object, "ASF: an object that does not fit into the header", Place);
            Pass (D, Env, Place + Object_Head, Stop - Place - Object_Head, Status);
            return;
         end if;
         Body_Size := Size - Object_Head;
         if Kind = Extension_Object and then not Inner and then Body_Size >= 22 then
            Pass (D, Env, Place + Object_Head, 22, Status);
            if Status = Ok then
               Read_Objects
                 (D, Env, Place + Object_Head + 22, Place + Size, True, State, Info, Status);
            end if;
         elsif Kind in Encryption_Object | Extended_Encryption then
            State.Locked := True;
            Pass (D, Env, Place + Object_Head, Body_Size, Status);
         elsif Kind in File_Object | Stream_Object | Description_Object | Extended_Description | Metadata_Object
                     | Language_Object | Bitrate_Object | Marker_Object | Extended_Stream | Advanced_Encryption
         then
            if Body_Size > Env.Bounds.Max_Metadata_Bytes then
               Add (Env.Diagnostics, Metadata_Limit, Warning, "ASF: an object beyond Max_Metadata_Bytes is left out",
                    Offset => Long_Long_Integer (Place));
               Pass (D, Env, Place + Object_Head, Body_Size, Status);
            elsif Body_Size > 0 then
               Buffers.Allocate (Storage, D.Account, Body_Size, Status);
               if Status = Ok then
                  Read_Exact (Env, Place + Object_Head, Storage.Data.all, Status);
               end if;
               if Status /= Ok then
                  return;
               elsif Kind = Stream_Object then
                  Read_Stream (D, Env, Storage.Data.all, Place, State, Info, Status);
               elsif not Read_Object (D, Env, Kind, Storage.Data.all, State, Info) then
                  Warn (Env, Asf_Bad_Object, "ASF: a damaged object in the header", Place);
               end if;
               Storage.Clear;
            end if;
         else
            Pass (D, Env, Place + Object_Head, Body_Size, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
         Place := Place + Size;
      end loop;
      Pass (D, Env, Place, Stop - Place, Status);
   end Read_Objects;

   --  Look for indexes behind the packets. What is damaged there does no harm: seeks do without.
   procedure Find_Indexes (D : in out ASF_Demuxer; Env : in out Environment) is
      Place  : Byte_Count := D.Stop;
      Head   : Byte_Array (1 .. 56);
      Last   : Byte_Offset;
      Size   : Byte_Count;
      Number : Natural := 0;
      Status : Status_Code;
   begin
      for Count in 1 .. 256 loop
         exit when Place >= D.Size or else D.Size - Place < 34;
         Read_Available (Env, Place, Head, Last, Status);
         exit when Status /= Ok or else Last < 34;
         Size := Byte_Count (U64 (Head, 17));
         exit when Size < Object_Head or else Size > D.Size - Place;
         if Head (1 .. 16) = Simple_Index_Object and then Size >= 56 and then Last = Head'Last then
            --  They are for the video streams in the order of their numbers.
            declare
               Next : Natural := 0;
            begin
               for K in 1 .. D.Streams.Last_Index loop
                  if D.Streams (K).Picture and then D.Streams (K).Number > Number
                    and then (Next = 0 or else D.Streams (K).Number < D.Streams (Next).Number)
                  then
                     Next := K;
                  end if;
               end loop;
               if Next > 0 then
                  Number := D.Streams (Next).Number;
                  D.Streams (Next).Index := Place + 56;
                  D.Streams (Next).Interval := U64 (Head, 41);
                  D.Streams (Next).Entries :=
                    Natural_64'Min (U32 (Head, 53), Natural_64 ((Size - 56) / 6));
               end if;
            end;
         elsif Head (1 .. 16) = Index_Object and then D.Common = 0 then
            D.Interval := U32 (Head, 25);
            D.Columns := Natural_64 (U16 (Head, 29));
            D.Blocks := U32 (Head, 31);
            if D.Columns in 1 .. 1_024 and then D.Interval > 0 and then Size >= Byte_Count (34 + 4 * D.Columns) then
               declare
                  Names : Byte_Array (1 .. 4 * Byte_Offset (D.Columns));
                  Kind  : Natural;
               begin
                  Read_Exact (Env, Place + 34, Names, Status);
                  exit when Status /= Ok;
                  for K in 1 .. Natural (D.Columns) loop
                     --  The nearest key frame before is best, then the nearest object, then the packet.
                     Kind := U16 (Names, 4 * Byte_Offset (K) - 1);
                     for S of D.Streams loop
                        if S.Number = U16 (Names, 4 * Byte_Offset (K) - 3) mod 128
                          and then (S.Column = 0 or else Kind = 3)
                        then
                           S.Column := K;
                        end if;
                     end loop;
                  end loop;
                  D.Common := Place + 34 + 4 * Byte_Count (D.Columns);
               end;
            end if;
         end if;
         Place := Place + Size;
      end loop;
   end Find_Indexes;

   overriding procedure Open
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      Head  : Byte_Array (1 .. 50);
      Size  : Byte_Count;
      Place : Byte_Count;
      State : Header_State;

      procedure Refuse (Text : String) is
      begin
         Add (Env.Diagnostics, Asf_Bad_Header, Detail => Text);
         Status := Malformed;
      end Refuse;

      --  Of several streams of a kind, as of several bit rates, the best one is the usual.
      procedure Choose (Kind : Videolib.Tracks.Track_Kind) is
         Best : Natural := 0;
      begin
         for K in 1 .. Info.Tracks.Last_Index loop
            if Info.Tracks (K).Kind = Kind and then Info.Tracks (K).Support = Ok
              and then (Best = 0 or else State.Notes (D.Streams (K).Number).Bit_Rate
                                         > State.Notes (D.Streams (Best).Number).Bit_Rate)
            then
               Best := K;
            end if;
         end loop;
         if Best > 0 then
            Info.Tracks (Best).Default := True;
         end if;
      end Choose;

      --  Add what other objects say about a stream.
      procedure Complete (Track : in out Videolib.Tracks.Track_Info; Note : Stream_Note) is
         Aspect_X, Aspect_Y, Unit : Positive_64;
      begin
         Track.Name := Note.Name;
         if Note.Language in 0 .. State.Languages.Last_Index then
            Track.Language := State.Languages (Note.Language);
         end if;
         if State.Locked or else Note.Protected_Content then
            Track.Encrypted := True;
            Track.Support := Protected_Content;
         end if;
         if Track.Kind = Videolib.Tracks.Video_Track then
            if Note.Frame_Time in 10_000 .. 10 ** 9 then
               Unit := TS.GCD (10_000_000, Positive_64 (Note.Frame_Time));
               Track.Video.Rate_Known := True;
               Track.Video.Frame_Rate := (10_000_000 / Unit, Positive_64 (Note.Frame_Time) / Unit);
            end if;
            if Note.Aspect_X in 1 .. 65_535 and then Note.Aspect_Y in 1 .. 65_535 then
               Aspect_X := Positive_64 (Note.Aspect_X);
               Aspect_Y := Positive_64 (Note.Aspect_Y);
               Unit := TS.GCD (Aspect_X, Aspect_Y);
               Track.Video.Aspect_Known := True;
               Track.Video.Sample_Aspect := (Aspect_X / Unit, Aspect_Y / Unit);
            end if;
         end if;
      end Complete;
   begin
      Info := (others => <>);
      Close (D);
      D.Account := Env.Account;
      D.Can_Seek := Videolib.Sources.Can_Seek (Env.Source.all) and then Videolib.Sources.Size_Known (Env.Source.all);
      D.Size := (if D.Can_Seek then Videolib.Sources.Size (Env.Source.all) else Byte_Count'Last);
      State.Text_Room := Env.Bounds.Max_Metadata_Bytes;
      Read_Exact (Env, 0, Head (1 .. 30), Status);
      if Status /= Ok then
         return;
      end if;
      Size := Byte_Count (U64 (Head, 17));
      if Head (1 .. 16) /= Header_Object or else Size < 30 or else Size > D.Size then
         Refuse ("ASF: damaged header");
         return;
      end if;
      Read_Objects (D, Env, 30, Size, False, State, Info, Status);
      if Status /= Ok then
         return;
      elsif not State.Known or else D.Packet_Size not in 8 .. Max_Packet_Size then
         Refuse ("ASF: no file properties, or an impossible packet size");
         return;
      elsif D.Streams.Is_Empty then
         Refuse ("ASF: no streams");
         return;
      end if;
      --  The packets, after any other objects.
      Place := Size;
      for Count in 1 .. 64 loop
         Read_Exact (Env, Place, Head (1 .. Object_Head), Status);
         if Status /= Ok then
            return;
         end if;
         Size := Byte_Count (U64 (Head, 17));
         exit when Head (1 .. 16) = Data_Object;
         if Size < Object_Head or else Size > D.Size - Place or else Count = 64 then
            Refuse ("ASF: no data packets");
            return;
         end if;
         Pass (D, Env, Place + Object_Head, Size - Object_Head, Status);
         if Status /= Ok then
            return;
         end if;
         Place := Place + Size;
      end loop;
      Pass (D, Env, Place + Object_Head, 26, Status);
      if Status /= Ok then
         return;
      end if;
      D.First := Place + 50;
      D.Stop :=
        (if Size <= 50 or else (State.Live and then Size - 50 < D.Packet_Size) or else Size > D.Size - Place then D.Size
         else Place + Size);
      for K in 1 .. Info.Tracks.Last_Index loop
         Complete (Info.Tracks (K), State.Notes (D.Streams (K).Number));
      end loop;
      if (for some T of Info.Tracks => T.Encrypted) then
         Add (Env.Diagnostics, Asf_Protected, Warning, "ASF: protected by digital rights management");
      end if;
      Choose (Videolib.Tracks.Video_Track);
      Choose (Videolib.Tracks.Audio_Track);
      --  A length of more than 30 years is none.
      if not State.Live and then Milliseconds (State.Duration) - D.Preroll in 1 .. 10 ** 12 then
         Info.Duration := TS.At_Tick ((Milliseconds (State.Duration) - D.Preroll) * 1_000_000);
      end if;
      if D.Can_Seek then
         Find_Indexes (D, Env);
      end if;
      Info.Brand := To_Unbounded_String ("ASF");
      Info.Seekable := D.Can_Seek;
      Status := Ok;
   end Open;

   ---------------------------------------------------------------------------------------------------------------
   --  Packets

   --  The number of packets that begin before the end; the last one may be cut short.
   function Packet_Count (D : ASF_Demuxer) return Natural_64 is
     (if D.Stop <= D.First then 0 else Natural_64 ((D.Stop - D.First - 1) / D.Packet_Size) + 1);

   function Stream_Of (D : ASF_Demuxer; Number : Natural) return Natural is
   begin
      for K in 1 .. D.Streams.Last_Index loop
         if D.Streams (K).Number = Number then
            return K;
         end if;
      end loop;
      return 0;
   end Stream_Of;

   function Time_Of (D : ASF_Demuxer; S : Stream; Item : ASF_Packets.Payload) return Tick is
     (Tick (Item.Time) - D.Preroll + S.Shift);

   --  Forget an object that is not complete.
   procedure Drop (S : in out Stream) is
   begin
      S.Storage.Clear;
      S.Filled := 0;
      S.Total := 0;
   end Drop;

   --  Bring the pieces of a spread object in order: they were written column by column.
   procedure Gather (Data : in out Byte_Array; S : Stream) is
      Mixed  : constant Byte_Array := Data;
      Pieces : constant Byte_Offset := Byte_Offset (S.Portion / S.Piece);
      Size   : constant Byte_Offset := Byte_Offset (S.Piece);
      Source : Byte_Offset;
   begin
      for K in 0 .. Pieces * Byte_Offset (S.Span) - 1 loop
         Source := K / Byte_Offset (S.Span) + (K mod Byte_Offset (S.Span)) * Pieces;
         Data (Data'First + K * Size .. Data'First + (K + 1) * Size - 1) :=
           Mixed (Mixed'First + Source * Size .. Mixed'First + (Source + 1) * Size - 1);
      end loop;
   end Gather;

   --  Make the packet of a complete object.
   procedure Deliver
     (S       : in out Stream;
      Track   : Positive;
      Storage : Buffers.Shared_Buffer;
      First   : Byte_Offset;
      Last    : Byte_Offset;
      Item    : out Videolib.Packets.Packet)
   is
      Info : Videolib.Packets.Packet_Info;
      Size : constant Natural_64 := Natural_64 (Last - First + 1);
   begin
      Info.Track := Track_Id (Track);
      Info.Time_Base := TS.Milliseconds;
      Info.DTS := TS.At_Tick (S.Time);
      Info.PTS := (if S.Ordered then Info.DTS else TS.Unknown);
      if S.Sound and then S.Bytes_A_Second > 0 then
         Info.Duration := TS.At_Tick (Tick ((Size * 1_000 + S.Bytes_A_Second / 2) / S.Bytes_A_Second));
      end if;
      Info.Keyframe := S.Sound or else S.Key;
      Info.Random_Access := Info.Keyframe;
      Info.Offset_Known := True;
      Info.Source_Offset := S.Offset;
      Info.Discontinuity := S.Lost;
      S.Lost := False;
      Item := Packet_Bridge.Make (Info, Storage, First, Last);
   end Deliver;

   --  Take a payload: Item is not null when it completes an object.
   procedure Take
     (D       : in out ASF_Demuxer;
      Env     : in out Environment;
      Payload : ASF_Packets.Payload;
      Offset  : Byte_Count;
      Item    : in out Videolib.Packets.Packet;
      Status  : out Status_Code)
   is
      Track : constant Natural := Stream_Of (D, Payload.Stream);
      Size  : constant Byte_Offset := Payload.Last - Payload.First + 1;
   begin
      Status := Ok;
      if Track = 0 or else not (D.Streams (Track).Sound or else D.Streams (Track).Picture) or else Size <= 0 then
         return;
      end if;
      declare
         S : Stream renames D.Streams (Track);

         procedure Miss is
         begin
            Warn (Env, Asf_Bad_Packet, "ASF: a part of a media object is missing", Offset);
            Drop (S);
            S.Lost := True;
         end Miss;
      begin
         if Payload.Offset > 0 then
            if S.Filled > 0 and then Payload.Object = S.Object then
               if Payload.Offset < Natural_64 (S.Filled) then
                  --  The same again.
                  return;
               elsif Payload.Offset = Natural_64 (S.Filled) and then Size <= S.Total - S.Filled then
                  S.Storage.Data (S.Filled + 1 .. S.Filled + Size) := D.Storage.Data (Payload.First .. Payload.Last);
                  S.Filled := S.Filled + Size;
               else
                  Miss;
                  return;
               end if;
            else
               --  The rest of an object that was dropped, or after a seek of one before.
               if S.Filled > 0 then
                  Miss;
               end if;
               return;
            end if;
         else
            if S.Filled > 0 then
               if Payload.Object = S.Object then
                  return;
               end if;
               Miss;
            end if;
            S.Fresh := False;
            if Payload.Described and then Payload.Total < Natural_64 (Size) then
               Miss;
               return;
            end if;
            S.Object := Payload.Object;
            if Payload.Described then
               S.Time := Time_Of (D, S, Payload);
            end if;
            S.Key := Payload.Key;
            S.Offset := Offset;
            if S.Time < S.From or else (S.Picture and then S.Wait_Key and then not S.Key) then
               return;
            end if;
            S.Wait_Key := False;
            if not Payload.Described or else (Payload.Total = Natural_64 (Size) and then S.Span < 2) then
               Deliver (S, Track, D.Storage, Payload.First, Payload.Last, Item);
               return;
            elsif Byte_Count (Payload.Total) > Env.Bounds.Max_Packet_Bytes then
               if Byte_Count (Payload.Total) < D.Stop - Offset then
                  Add (Env.Diagnostics, Packet_Limit, Detail => "ASF: a media object larger than Max_Packet_Bytes",
                       Offset => Long_Long_Integer (Offset));
                  Status := Over_Limit;
               else
                  Miss;
               end if;
               return;
            end if;
            Buffers.Allocate (S.Storage, D.Account, Byte_Count (Payload.Total), Status);
            if Status /= Ok then
               return;
            end if;
            S.Storage.Data (1 .. Size) := D.Storage.Data (Payload.First .. Payload.Last);
            S.Total := Byte_Offset (Payload.Total);
            S.Filled := Size;
         end if;
         if S.Filled = S.Total then
            if S.Span > 1 and then S.Total = Byte_Offset (S.Portion) * Byte_Offset (S.Span) then
               Gather (S.Storage.Data.all, S);
            end if;
            Deliver (S, Track, S.Storage, 1, S.Total, Item);
            Drop (S);
         end if;
      end;
   end Take;

   overriding procedure Next_Packet
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code)
   is
      Payload : ASF_Packets.Payload;
      Found   : Boolean;
      Valid   : Boolean;
      Offset  : Byte_Count;

      procedure Report is
      begin
         Warn (Env, Asf_Bad_Packet, "ASF: a damaged data packet", Offset);
         for S of D.Streams loop
            S.Lost := True;
         end loop;
      end Report;
   begin
      Item := Videolib.Packets.Null_Packet;
      loop
         if D.Can_Seek and then D.Number >= Packet_Count (D) then
            Status := End_Of_Stream;
            return;
         end if;
         Offset := D.First + Byte_Count (D.Number) * D.Packet_Size;
         if not D.Loaded then
            if Offset + D.Packet_Size > D.Stop then
               Warn (Env, Asf_Truncated, "ASF: the last data packet is cut short", Offset);
               D.Number := D.Number + 1;
               Status := End_Of_Stream;
               return;
            end if;
            Read_Payload (Env, Offset, D.Packet_Size, D.Storage, Status);
            if Status = Truncated then
               Status := End_Of_Stream;
            end if;
            if Status /= Ok then
               return;
            end if;
            ASF_Packets.Open (D.Storage.Data.all, D.Reader, Valid);
            if Valid then
               D.Loaded := True;
            else
               Report;
               D.Number := D.Number + 1;
            end if;
         end if;
         while D.Loaded loop
            ASF_Packets.Next (D.Storage.Data.all, D.Reader, Payload, Found, Valid);
            if not Valid then
               Report;
            end if;
            if Found then
               Take (D, Env, Payload, Offset, Item, Status);
               if Status /= Ok or else not Videolib.Packets.Is_Null (Item) then
                  return;
               end if;
            else
               D.Loaded := False;
               D.Storage.Clear;
               D.Number := D.Number + 1;
            end if;
         end loop;
      end loop;
   end Next_Packet;

   ---------------------------------------------------------------------------------------------------------------
   --  Seeking

   --  Look at a packet: call Visit with every beginning of an object of S, until Stop is True.
   procedure Look_At
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Number : Natural_64;
      S      : Stream;
      Visit  : not null access procedure (Time : Tick; Key : Boolean; Stop : out Boolean);
      Stop   : in out Boolean;
      Status : out Status_Code)
   is
      Reader  : ASF_Packets.Packet_Reader;
      Payload : ASF_Packets.Payload;
      Found   : Boolean;
      Valid   : Boolean;
      Offset  : constant Byte_Count := D.First + Byte_Count (Number) * D.Packet_Size;
   begin
      Status := Ok;
      if Offset + D.Packet_Size > D.Stop then
         return;
      end if;
      if D.Scanned > Env.Bounds.Max_Seek_Scan_Bytes then
         Add (Env.Diagnostics, Seek_No_Sync_Point, Detail => "ASF: the seek exceeds Max_Seek_Scan_Bytes");
         Status := Over_Limit;
         return;
      end if;
      if D.Probe.Is_Null then
         Buffers.Allocate (D.Probe, D.Account, D.Packet_Size, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      D.Scanned := D.Scanned + D.Packet_Size;
      Read_Exact (Env, Offset, D.Probe.Data.all, Status);
      if Status /= Ok then
         return;
      end if;
      ASF_Packets.Open (D.Probe.Data.all, Reader, Valid);
      while Valid loop
         ASF_Packets.Next (D.Probe.Data.all, Reader, Payload, Found, Valid);
         exit when not Found;
         if Payload.Stream = S.Number and then Payload.Offset = 0 and then Payload.Described then
            Visit (Time_Of (D, S, Payload), S.Sound or else Payload.Key, Stop);
            exit when Stop;
         end if;
      end loop;
   end Look_At;

   --  A packet from which on the first object of S is not after Time, or the first packet of all.
   procedure Find_Time
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      S      : Stream;
      Time   : Tick;
      Result : out Natural_64;
      Status : out Status_Code)
   is
      Low    : Natural_64 := 0;
      High   : Natural_64 := Packet_Count (D);
      Middle : Natural_64;
      Place  : Natural_64;
      Met    : Boolean;
      Before : Boolean;

      procedure Visit (Found : Tick; Key : Boolean; Stop : out Boolean) is
         pragma Unreferenced (Key);
      begin
         Before := Found <= Time;
         Stop := True;
      end Visit;
   begin
      Status := Ok;
      while High > Low + 1 loop
         Middle := Low + (High - Low) / 2;
         Place := Middle;
         Met := False;
         Before := False;
         while Place < High and then not Met loop
            Look_At (D, Env, Place, S, Visit'Access, Met, Status);
            if Status /= Ok then
               Result := Low;
               return;
            end if;
            Place := Place + 1;
         end loop;
         if Before then
            --  Place is behind the packet with the object.
            Low := Place - 1;
         else
            High := Middle;
         end if;
      end loop;
      Result := Low;
   end Find_Time;

   --  What the indexes say: the packet with a key frame of S for Time.
   procedure Ask_Index
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      S      : Stream;
      Time   : Tick;
      Result : out Natural_64;
      Found  : out Boolean)
   is
      Goal   : constant Natural_64 := Natural_64 (Tick'Max (0, Time - S.Shift + D.Preroll));
      Data   : Byte_Array (1 .. 8);
      Status : Status_Code;
   begin
      Result := 0;
      Found := False;
      if S.Index > 0 and then S.Entries > 0 and then S.Interval > 0 and then Goal < 2 ** 48 then
         Read_Exact
           (Env, S.Index + 6 * Byte_Count (Natural_64'Min (Goal * 10_000 / S.Interval, S.Entries - 1)), Data (1 .. 6),
            Status);
         if Status = Ok then
            Result := U32 (Data, 1);
            Found := Result < Packet_Count (D);
         end if;
      elsif D.Common > 0 and then S.Column > 0 then
         declare
            Number : Natural_64 := Goal / D.Interval;
            Place  : Byte_Count := D.Common;
            Count  : Natural_64;
            Base   : Natural_64;
            Head   : constant Byte_Count := 4 + 8 * Byte_Count (D.Columns);
         begin
            for K in 1 .. Natural_64'Min (D.Blocks, 65_536) loop
               exit when Place + Head > D.Size;
               Read_Exact (Env, Place, Data (1 .. 4), Status);
               exit when Status /= Ok;
               Count := U32 (Data, 1);
               if Number < Count then
                  Read_Exact (Env, Place + 4 + 8 * Byte_Count (S.Column - 1), Data, Status);
                  exit when Status /= Ok;
                  Base := U64 (Data, 1);
                  Read_Exact
                    (Env, Place + Head + 4 * (Byte_Count (Number) * Byte_Count (D.Columns) + Byte_Count (S.Column - 1)),
                     Data (1 .. 4), Status);
                  exit when Status /= Ok or else U32 (Data, 1) = 2 ** 32 - 1 or else Base > 2 ** 60;
                  Result := (Base + U32 (Data, 1)) / Natural_64 (D.Packet_Size);
                  Found := Result < Packet_Count (D);
                  exit;
               end if;
               Number := Number - Count;
               Place := Place + Head + 4 * Byte_Count (Count) * Byte_Count (D.Columns);
            end loop;
         end;
      end if;
   end Ask_Index;

   overriding procedure Seek
     (D      : in out ASF_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code)
   is
      Found  : Boolean := False;
      Known  : Boolean;
      Number : Natural_64 := 0;
      Best   : Natural_64 := 0;
      Shown  : Tick := 0;
      Start  : Natural_64;
      High   : Natural_64;
      Step   : Natural_64;

      procedure Visit (Time : Tick; Key : Boolean; Stop : out Boolean) is
      begin
         Stop := Choice = At_Or_Before and then Time > Target;
         if not Stop and then Key and then (Choice = At_Or_Before or else Time >= Target) then
            Found := True;
            Best := Number;
            Shown := Time;
            Stop := Choice = At_Or_After;
         end if;
      end Visit;

      --  Look for the last key picture that is not after the target, or the first that is not before it.
      procedure Look (From, To : Natural_64) is
         Done : Boolean := False;
      begin
         Number := From;
         while Number < To and then not Done loop
            Look_At (D, Env, Number, D.Streams (Positive (Track)), Visit'Access, Done, Status);
            exit when Status /= Ok;
            Number := Number + 1;
         end loop;
      end Look;
   begin
      Landed := TS.Unknown;
      if Track = No_Track or else Natural (Track) > D.Streams.Last_Index
        or else not (D.Streams (Positive (Track)).Sound or else D.Streams (Positive (Track)).Picture)
      then
         Status := Invalid_Argument;
         return;
      elsif not D.Can_Seek then
         Status := Not_Seekable;
         return;
      end if;
      D.Scanned := 0;
      Status := Ok;
      Ask_Index (D, Env, D.Streams (Positive (Track)), Target, Start, Known);
      if Known then
         Look (Start, Packet_Count (D));
      end if;
      if Status = Ok and then (not Found or else Choice = At_Or_After) then
         --  No index, or a wrong one.
         Found := False;
         Find_Time (D, Env, D.Streams (Positive (Track)), Target, Start, Status);
         if Status = Ok then
            Look (Start, Packet_Count (D));
         end if;
         Step := Natural_64'Max (1, Natural_64 (1024 * 1024 / D.Packet_Size));
         High := Start;
         while Status = Ok and then not Found and then Choice = At_Or_Before and then High > 0 loop
            --  Further and further back.
            Start := High - Natural_64'Min (Step, High);
            Look (Start, High);
            High := Start;
            Step := 2 * Step;
         end loop;
      end if;
      if Status = Ok and then not Found then
         Add (Env.Diagnostics, Seek_No_Sync_Point, Warning, "ASF: no place to begin on that side of the target");
         Status := End_Of_Stream;
      end if;
      Start := Best;
      for S of D.Streams loop
         exit when Status /= Ok;
         if S.Sound then
            Find_Time (D, Env, S, Shown - S.Lead, High, Status);
            Start := Natural_64'Min (Start, High);
         end if;
      end loop;
      D.Probe.Clear;
      if Status /= Ok then
         return;
      end if;
      Landed := TS.At_Tick (Shown);
      D.Number := Start;
      D.Loaded := False;
      D.Storage.Clear;
      for S of D.Streams loop
         Drop (S);
         S.From := (if S.Sound then Shown - S.Lead else Shown);
         S.Wait_Key := S.Picture;
         S.Fresh := True;
         S.Lost := False;
      end loop;
   end Seek;

   overriding procedure Close (D : in out ASF_Demuxer) is
   begin
      D.Streams.Clear;
      D.Storage.Clear;
      D.Probe.Clear;
      D.Loaded := False;
      D.Number := 0;
      D.Preroll := 0;
      D.Packet_Size := 0;
      D.First := 0;
      D.Stop := Byte_Count'Last;
      D.Size := Byte_Count'Last;
      D.Common := 0;
      D.Columns := 0;
      D.Interval := 0;
      D.Blocks := 0;
      D.Scanned := 0;
   end Close;

end Videolib.Internal.Containers.ASF;

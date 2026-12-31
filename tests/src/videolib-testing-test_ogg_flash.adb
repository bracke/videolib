with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with GNAT.MD5;
with Interfaces;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Testing.Support;
with Videolib.Timestamps;
with Videolib_Fixtures.Flash;
with Videolib_Fixtures.Ogg;

package body Videolib.Testing.Test_Ogg_Flash is

   use Videolib.Testing.Support;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Interfaces.Unsigned_32;

   package Decoders renames Videolib.Decoders;
   package Flash renames Videolib_Fixtures.Flash;
   package Frames renames Videolib.Frames;
   package Pages renames Videolib_Fixtures.Ogg;
   package Readers renames Videolib.Readers;
   subtype Builder is Videolib_Fixtures.Builder;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   Theora_File : constant String := "fixtures/coded/theora_422.ogv";
   H263_File   : constant String := "fixtures/coded/flash_h263.flv";
   Pictures    : constant := 12;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("Ogg and Flash video files"));

   function Load (File_Path : String) return Byte_Array is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (File_Path)));
      Last   : Byte_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      Ada.Streams.Stream_IO.Read (File, Result, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result (1 .. Last);
   end Load;

   type Picture is record
      Digest : String (1 .. 32);
      Time   : Tick;
   end record;

   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Picture);
   use type Picture_Vectors.Vector;

   --  What reading and decoding a file gave.
   type Outcome is record
      Opened   : Status_Code := Ok;
      Status   : Status_Code := Ok;
      Seen     : Picture_Vectors.Vector;
      Whole    : String (1 .. 32) := [others => ' '];
      Failures : Natural := 0;
      Told     : Diagnostic_List;
      Info     : Videolib.Metadata.Media_Info;
      Live     : Byte_Count := 0;
   end record;

   --  Read a file to its end. A damaged picture is counted, and the next ones are decoded.
   function Play
     (Data          : Byte_Array;
      Bounds        : Videolib.Limits.Limit_Set := Defaults;
      Require_Video : Boolean := True) return Outcome
   is
      R       : Readers.Reader;
      D       : Decoders.Decoder;
      P       : Videolib.Packets.Packet;
      S       : Status_Code;
      Whole   : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Result  : Outcome;
      Found   : Boolean;
      Peak    : Byte_Count;

      procedure Take is
         F : Frames.Frame;
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            declare
               One  : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
               Item : Picture;

               procedure Add_Plane (Bytes : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
               begin
                  for Row in 0 .. Layout.Height - 1 loop
                     declare
                        From : constant Byte_Offset := Bytes'First + Byte_Offset (Byte_Count (Row) * Layout.Stride);
                        Line : constant Byte_Array := Bytes (From .. From + Byte_Offset (Layout.Row_Bytes) - 1);
                     begin
                        GNAT.MD5.Update (One, Line);
                        GNAT.MD5.Update (Whole, Line);
                     end;
                  end loop;
               end Add_Plane;
            begin
               for Plane in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
                  Frames.Read_Plane (F, Plane, Add_Plane'Access);
               end loop;
               Item.Digest := GNAT.MD5.Digest (One);
               Videolib.Timestamps.Rescale
                 (Frames.Info (F).PTS.Value, Frames.Info (F).Time_Base, Videolib.Timestamps.Nanoseconds, Item.Time, S);
               Result.Seen.Append (Item);
            end;
         end loop;
      end Take;
   begin
      Readers.Open_Memory
        (R, Data, (Readers.Default_Options with delta Require_Video => Require_Video), Bounds, Result.Opened);
      Result.Told := Readers.Diagnostics (R);
      Result.Status := Result.Opened;
      if Result.Opened = Ok then
         Result.Info := Readers.Inspect (R);
         if Readers.Selected_Video (R) /= No_Track then
            Decoders.Configure
              (D, Videolib.Metadata.Find_Track (Result.Info, Readers.Selected_Video (R), Found),
               Readers.Container (R), Bounds, Result.Status, Workers => 1);
            while Result.Status = Ok loop
               Readers.Next_Packet (R, P, Result.Status);
               exit when Result.Status /= Ok;
               Decoders.Submit (D, P, S);
               Result.Failures := Result.Failures + Boolean'Pos (S in Damage_Status | Over_Limit);
               Take;
               if Decoders."=" (Decoders.State (D), Decoders.Failed) then
                  Decoders.Reset (D, S);
                  Check_Status (S, Ok, "reset after a damaged picture");
               end if;
            end loop;
            if Result.Status = End_Of_Stream then
               Decoders.Drain (D, S);
               Take;
            end if;
            Decoders.Close (D);
            Decoders.Accounting (D, Result.Live, Peak);
         end if;
         Result.Told := Readers.Diagnostics (R);
      end if;
      Readers.Close (R);
      Result.Whole := GNAT.MD5.Digest (Whole);
      return Result;
   end Play;

   --  Whether the times of the pictures go up.
   function In_Order (Item : Outcome) return Boolean is
     (for all I in 2 .. Item.Seen.Last_Index => Item.Seen (I).Time > Item.Seen (I - 1).Time);

   --  Whether a file plays to its end with every picture of Want, at the same times.
   procedure Check_Same (Got, Want : Outcome; Label : String) is
   begin
      Check_Status (Got.Opened, Ok, Label & ": open");
      Check_Status (Got.Status, End_Of_Stream, Label & ": read to the end");
      Check (Got.Seen = Want.Seen, Label & ": the same pictures," & Got.Seen.Length'Image);
      Check (Got.Live = 0, Label & ": memory left");
   end Check_Same;

   --  Whether a file plays to its end with some of the pictures of Want at their times.
   procedure Check_Part (Got, Want : Outcome; Label : String; Least : Positive) is
      Known : Natural := 0;
   begin
      Check_Status (Got.Opened, Ok, Label & ": open");
      Check_Status (Got.Status, End_Of_Stream, Label & ": read to the end");
      for Item of Got.Seen loop
         Known := Known + Boolean'Pos (Want.Seen.Contains (Item));
      end loop;
      Check (Known >= Least and then Got.Seen.Last_Index < Want.Seen.Last_Index and then In_Order (Got),
             Label & ":" & Known'Image & " right pictures of" & Got.Seen.Length'Image);
      Check (Got.Live = 0, Label & ": memory left");
   end Check_Part;

   ------------------------------------------------------------------------------------------------------------
   --  Ogg

   procedure Ogg_Chains (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      File  : constant Byte_Array := Load (Theora_File);
      Want  : constant Outcome := Play (File);
      Parts : constant Pages.Page_Vectors.Vector := Pages.Split (File);
      Other : Pages.Page_Vectors.Vector;
      Got   : Outcome;
   begin
      Check (Want.Seen.Last_Index = Pictures and then Parts.Last_Index > 4, "the file and its pages");
      Check (Pages.Join (Parts) = File, "the pages with checksums computed anew are the file");
      for Item of Parts loop
         Other.Append (Pages.With_Serial (Item, Pages.Serial (Item) + 77));
      end loop;
      --  One file after another: the second goes on where the first ends.
      Got := Play (File & Pages.Join (Other));
      Check_Status (Got.Status, End_Of_Stream, "two files: read to the end");
      Check (Got.Seen.Last_Index = 2 * Pictures and then In_Order (Got), "two files: all pictures in order");
      if Got.Seen.Last_Index = 2 * Pictures then
         for I in 1 .. Pictures loop
            Check (Got.Seen (I) = Want.Seen (I) and then Got.Seen (I + Pictures).Digest = Want.Seen (I).Digest
                   and then Got.Seen (I + Pictures).Time = Want.Seen (I).Time + Pictures * 40 * Ms,
                   "two files: picture" & I'Image);
         end loop;
      end if;
      --  A second part with nothing that fits the video.
      declare
         Sound_Only : Pages.Page_Vectors.Vector;
         Number     : Interfaces.Unsigned_32 := 0;
      begin
         for Item of Pages.Split (Load ("fixtures/interop/audio/ogg_theora_speex.ogv")) loop
            if Pages.Begins (Item) and then Item (Item'First + 28) = Character'Pos ('S') then
               Number := Pages.Serial (Item);
            end if;
         end loop;
         for Item of Pages.Split (Load ("fixtures/interop/audio/ogg_theora_speex.ogv")) loop
            if Pages.Serial (Item) = Number then
               Sound_Only.Append (Item);
            end if;
         end loop;
         Check (not Sound_Only.Is_Empty, "the pages with Speex");
         Got := Play (File & Pages.Join (Sound_Only));
         Check_Same (Got, Want, "a part with sound only");
         Check (Got.Info.Tracks.Last_Index = 2 and then Got.Info.Tracks (2).Codec = Speex,
                "a part with sound only: its track is listed");
         Got := Play (Pages.Join (Sound_Only));
         Check_Status (Got.Opened, Unsupported_Codec, "sound without pictures is refused");
         Got := Play (Pages.Join (Sound_Only), Require_Video => False);
         Check_Status (Got.Opened, Ok, "sound without pictures opens on request");
      end;
      --  A stream of an unknown kind beside the pictures.
      declare
         Mixed : Pages.Page_Vectors.Vector;
         Blob  : constant Byte_Array := [1 .. 300 => 16#55#];
      begin
         Mixed.Append (Parts (1));
         Mixed.Append (Pages.Page (9_999, 0, 0, True, False, Blob));
         for I in 2 .. Parts.Last_Index loop
            Mixed.Append (Parts (I));
         end loop;
         Mixed.Append (Pages.Page (9_999, 1, 1, False, True, Blob));
         Got := Play (Pages.Join (Mixed));
         Check_Same (Got, Want, "an unknown stream beside the pictures");
         Check (Got.Info.Tracks.Last_Index = 2 and then Got.Info.Tracks (2).Support /= Ok,
                "an unknown stream is listed as not supported");
      end;
   end Ogg_Chains;

   procedure Ogg_Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      File  : constant Byte_Array := Load (Theora_File);
      Want  : constant Outcome := Play (File);
      Parts : constant Pages.Page_Vectors.Vector := Pages.Split (File);
      Waste : constant Byte_Array := [1 .. 777 => 16#4F#];
      Got   : Outcome;
   begin
      for I in 2 .. Parts.Last_Index loop
         declare
            Changed : Pages.Page_Vectors.Vector := Parts;
            Label   : constant String := "page" & I'Image;
         begin
            Changed.Insert (I, Waste);
            Got := Play (Pages.Join (Changed, Seal => False));
            Check_Same (Got, Want, "bytes before " & Label);
            Check (Contains (Got.Told, Ogg_Sync_Lost), "bytes before " & Label & ": told");
            --  Pages after the headers: what they hold is lost, and what depends on it until the next key picture.
            if I > 3 then
               Changed := Parts;
               Changed.Delete (I);
               Got := Play (Pages.Join (Changed));
               Check_Status (Got.Opened, Ok, "without " & Label & ": open");
               Check_Status (Got.Status, End_Of_Stream, "without " & Label & ": read to the end");
               Check (Got.Seen.Last_Index < Pictures and then In_Order (Got),
                      "without " & Label & ":" & Got.Seen.Length'Image);
               if I < Parts.Last_Index then
                  Check (Contains (Got.Told, Ogg_Bad_Packet), "without " & Label & ": told");
               end if;
               Changed := Parts;
               declare
                  Bad : Byte_Array := Parts (I);
               begin
                  Bad (Bad'Last) := Bad (Bad'Last) xor 1;
                  Changed.Replace_Element (I, Bad);
               end;
               declare
                  Again : constant Outcome := Play (Pages.Join (Changed, Seal => False));
               begin
                  Check (Again.Seen = Got.Seen and then Contains (Again.Told, Ogg_Sync_Lost),
                         "a wrong checksum in " & Label & " is as if the page were missing");
               end;
            end if;
         end;
      end loop;
      --  Files cut off anywhere.
      for K in 0 .. 40 loop
         Got := Play (File (1 .. Byte_Offset (K) * File'Last / 41));
         Check (Got.Opened /= Ok or else (Got.Status = End_Of_Stream and then Got.Seen.Last_Index < Pictures),
                "cut after" & K'Image & "/41: " & Got.Opened'Image & Got.Status'Image & Got.Seen.Length'Image);
      end loop;
      --  No beginning of a stream.
      declare
         Changed : Pages.Page_Vectors.Vector := Parts;
      begin
         Changed.Delete_First;
         Check_Status (Play (Pages.Join (Changed)).Opened, Malformed, "without the page that begins the stream");
      end;
      --  Limits.
      declare
         Many : Pages.Page_Vectors.Vector;
      begin
         for K in 1 .. 5 loop
            Many.Append (Pages.Page (Interfaces.Unsigned_32 (K), 0, 0, True, False, Waste));
         end loop;
         Many.Append (Parts);
         Check_Status
           (Play (Pages.Join (Many), Bounds => (Defaults with delta Max_Tracks => 4)).Opened, Over_Limit,
            "more streams than tracks are allowed");
         Check_Status (Play (Pages.Join (Many)).Opened, Ok, "as many as there are");
      end;
      --  A page that has come only in part is waited for, not passed over.
      declare
         First   : constant Byte_Array := Parts (1);
         Cut     : constant Byte_Offset := First'Length + 40;
         Adapter : aliased Chunked_Adapter (Cut);
         Source  : aliased Videolib.Sources.Source;
         Reader  : Readers.Reader;
         Status  : Status_Code;
      begin
         Adapter.Data := File (File'First .. File'First + Cut - 1);
         Adapter.Chunk := 1_000;
         Adapter.Live := True;
         Videolib.Sources.Open_Adapter (Source, Adapter'Access, (others => <>), Defaults, Status);
         Check_Status (Status, Ok, "a source that is still written");
         Readers.Open (Reader, Source, Readers.Default_Options, Defaults, Status);
         Check (Status in Need_Input | Would_Block, "half a page: " & Status'Image);
         Check (not Contains (Readers.Diagnostics (Reader), Ogg_Sync_Lost)
                and then not Contains (Readers.Diagnostics (Reader), Generic_Truncated), "half a page is no damage");
         Readers.Close (Reader);
      end;
      --  FLAC that does not say how many headers it has, and then has only empty ones.
      declare
         Head  : Byte_Array (1 .. 51) := [others => 0];
         Empty : constant Byte_Array (1 .. 0) := [];
         Many  : Builder;
      begin
         Head (1 .. 13) := [16#7F#, 16#46#, 16#4C#, 16#41#, 16#43#, 1, 0, 0, 0, 16#66#, 16#4C#, 16#61#, 16#43#];
         Head (17) := 34;
         Many.Bytes (Pages.Page (7, 0, 0, True, False, Head));
         for K in 1 .. 70_000 loop
            Many.Bytes (Pages.Page (7, Interfaces.Unsigned_32 (K), 0, False, False, Empty));
         end loop;
         Got := Play (Many.To_Array, Require_Video => False);
         Check (Got.Opened /= Invalid_State, "FLAC with empty headers: " & Got.Opened'Image);
      end;
      Got := Play (File, Bounds => (Defaults with delta Max_Side => 64));
      Check (Got.Seen.Is_Empty, "pictures larger than the limit are not decoded");
      Got := Play (File, Bounds => (Defaults with delta Max_Work_Units => 1_000));
      Check (Got.Seen.Is_Empty, "pictures that take more work than the limit are not decoded");
   end Ogg_Damage;

   ------------------------------------------------------------------------------------------------------------
   --  Flash video

   procedure Screen_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Got : constant Outcome := Play (Flash.Screen_File);
   begin
      Check_Status (Got.Status, End_Of_Stream, "Screen Video 2: read to the end");
      Check (Got.Seen.Last_Index = Flash.Screen_Frames, "Screen Video 2: pictures" & Got.Seen.Length'Image);
      Check (Got.Info.Duration.Known, "Screen Video 2: a duration");
      for I in 1 .. Got.Seen.Last_Index loop
         Check (Got.Seen (I).Digest = GNAT.MD5.Digest (Flash.Screen_Pixels (I - 1)),
                "Screen Video 2: picture" & I'Image);
         Check (Got.Seen (I).Time = Tick (I - 1) * 100 * Ms, "Screen Video 2: time" & I'Image);
      end loop;
   end Screen_Pictures;

   procedure VP6_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Pinned is record
         Seed   : Positive;
         Digest : String (1 .. 32);
      end record;
      --  The pictures are those of FFmpeg 9.1.
      Cases : constant array (Positive range <>) of Pinned :=
        [(103, "a55dc418bb7855316ded9d6bdc5fa4e4"),
         (106, "2aba1f51d1d53fd072b7da3902ed9cc8"),
         (107, "ae46cad987d76414e07c2077a7b9f323"),
         (109, "5e3ea9bfdedf88b4833d15ab01480433"),
         (111, "e17da467a8187d69e298844365ffbb4c"),
         (113, "2d43d1dd61e6f4c05855557512ac8df8"),
         (114, "82ca276b177db177c206aca59eab2329"),
         (115, "8668fac0a3c3506152aa33e682b9943a"),
         (116, "e9f5091831a17689b277deb3be572bc6"),
         (118, "8a81ad7a7579d54ecc5b5bcece92c7ba"),
         (120, "bbde43671253793a34c79995cf952624"),
         (121, "140073676b527ba44b0342c4e51e974b")];
   begin
      for Item of Cases loop
         declare
            Got : constant Outcome := Play (Flash.VP6_File (Item.Seed));
         begin
            Check (Got.Seen.Last_Index = Flash.VP6_Frames and then Got.Failures = 0,
                   "VP6 file" & Item.Seed'Image & ":" & Got.Seen.Length'Image & " pictures");
            Check (Got.Whole = Item.Digest, "VP6 file" & Item.Seed'Image & ": " & Got.Whole);
         end;
      end loop;
   end VP6_Pictures;

   --  The tags of the pictures of a Flash video file, from 1 on.
   package Body_Vectors is new Ada.Containers.Vectors (Positive, Builder, Videolib_Fixtures."=");

   function Tags_Of (File : Byte_Array) return Body_Vectors.Vector is
      Result : Body_Vectors.Vector;
      Next   : Byte_Offset := File'First + 13;
   begin
      while Next + 11 <= File'Last loop
         declare
            Size : constant Byte_Offset :=
              65_536 * Byte_Offset (File (Next + 1)) + 256 * Byte_Offset (File (Next + 2))
              + Byte_Offset (File (Next + 3));
            Item : Builder;
         begin
            if File (Next) = Flash.Picture_Tag then
               Item.Bytes (File (Next + 11 .. Next + 10 + Size));
               Result.Append (Item);
            end if;
            Next := Next + 15 + Size;
         end;
      end loop;
      return Result;
   end Tags_Of;

   procedure Named_Tags (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      --  VP8 pictures of an Ogg file in tags that name the codec.
      Source : constant Byte_Array := Load ("fixtures/coded/vp8.ogv");
      Want   : constant Outcome := Play (Source);
      File   : Builder := Flash.File_Header (Sound => False, Pictures => True);
      R      : Readers.Reader;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Count  : Natural := 0;
      --  Beyond 24 bits of milliseconds.
      Late   : constant := 2 ** 24 - 100;
      Got    : Outcome;
   begin
      Readers.Open_Memory (R, Source, Readers.Default_Options, Defaults, S);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Flash.Add_Tag (File, Flash.Picture_Tag, Late + 40 * Count,
                        Flash.Named_Picture ("vp08", Videolib.Packets.Info (P).Keyframe,
                                             Videolib.Packets.Payload (P)));
         Count := Count + 1;
      end loop;
      Readers.Close (R);
      Got := Play (File.To_Array);
      Check_Status (Got.Status, End_Of_Stream, "VP8 in Flash video: read to the end");
      Check (Got.Whole = Want.Whole and then Count = Pictures, "VP8 in Flash video: the pictures of the Ogg file");
      for I in 1 .. Got.Seen.Last_Index loop
         Check (Got.Seen (I).Time = (Late + 40 * Tick (I - 1)) * Ms,
                "VP8 in Flash video: time" & I'Image & Got.Seen (I).Time'Image);
      end loop;
   end Named_Tags;

   procedure Flash_Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Tags  : constant Body_Vectors.Vector := Tags_Of (Load (H263_File));
      Plain : Builder := Flash.File_Header (Sound => False, Pictures => True);
      Want  : Outcome;
      Got   : Outcome;
      Waste : constant Byte_Array := [1 .. 333 => 16#A5#];

      function Whole_File return Byte_Array is (Plain.To_Array);

      --  The file with something put in before picture At_Picture, or in place of it.
      generic
         with procedure Put (File : in out Builder; Time : Natural);
      function Changed (At_Picture : Positive; Replace : Boolean := False) return Byte_Array;

      function Changed (At_Picture : Positive; Replace : Boolean := False) return Byte_Array is
         File : Builder := Flash.File_Header (Sound => False, Pictures => True);
      begin
         for I in 1 .. Tags.Last_Index loop
            if I = At_Picture then
               Put (File, 40 * (I - 1));
            end if;
            if I /= At_Picture or else not Replace then
               Flash.Add_Tag (File, Flash.Picture_Tag, 40 * (I - 1), Tags (I));
            end if;
         end loop;
         return File.To_Array;
      end Changed;

      procedure Put_Waste (File : in out Builder; Time : Natural) is
         pragma Unreferenced (Time);
      begin
         File.Bytes (Waste);
      end Put_Waste;

      procedure Put_Encrypted (File : in out Builder; Time : Natural) is
         Item : Builder;
      begin
         Item.Bytes (Waste);
         Flash.Add_Tag (File, 32 + Flash.Picture_Tag, Time, Item);
      end Put_Encrypted;

      procedure Put_Script (File : in out Builder; Time : Natural) is
         Item : Builder;
      begin
         Item.U8 (2);
         Item.U16_BE (10);
         Item.Text ("onMetaData");
         Item.U8 (8);
         Item.U32_BE (3);
         Item.U16_BE (60_000);
         Flash.Add_Tag (File, Flash.Script_Tag, Time, Item);
      end Put_Script;

      procedure Put_Other_Codec (File : in out Builder; Time : Natural) is
      begin
         Flash.Add_Tag (File, Flash.Picture_Tag, Time, Flash.Picture (6, True, Waste));
      end Put_Other_Codec;

      procedure Put_Unknown (File : in out Builder; Time : Natural) is
         Item : Builder;
      begin
         Item.Bytes (Waste);
         Flash.Add_Tag (File, 15, Time, Item);
      end Put_Unknown;

      procedure Put_Damaged_Picture (File : in out Builder; Time : Natural) is
      begin
         Flash.Add_Tag (File, Flash.Picture_Tag, Time, Flash.Picture (2, False, Waste));
      end Put_Damaged_Picture;

      function With_Waste is new Changed (Put_Waste);
      function With_Encrypted is new Changed (Put_Encrypted);
      function With_Script is new Changed (Put_Script);
      function With_Other_Codec is new Changed (Put_Other_Codec);
      function With_Unknown is new Changed (Put_Unknown);
      function With_Damaged is new Changed (Put_Damaged_Picture);
   begin
      for I in 1 .. Tags.Last_Index loop
         Flash.Add_Tag (Plain, Flash.Picture_Tag, 40 * (I - 1), Tags (I));
      end loop;
      Want := Play (Whole_File);
      Check (Want.Seen.Last_Index = Pictures and then Want.Seen = Play (Load (H263_File)).Seen,
             "the same tags without metadata");
      for At_Picture in 2 .. Pictures loop
         declare
            Label : constant String := " before picture" & At_Picture'Image;
         begin
            Got := Play (With_Waste (At_Picture));
            Check_Same (Got, Want, "bytes" & Label);
            Check (Contains (Got.Told, Flv_Sync_Lost), "bytes" & Label & ": told");
            Got := Play (With_Other_Codec (At_Picture));
            Check_Same (Got, Want, "another codec" & Label);
            Check (Contains (Got.Told, Flv_Track_Ignored), "another codec" & Label & ": told");
            Check_Same (Play (With_Unknown (At_Picture)), Want, "an unknown tag" & Label);
            Check_Same (Play (With_Encrypted (At_Picture)), Want, "an encrypted tag" & Label);
            Got := Play (With_Damaged (At_Picture, Replace => True));
            Check_Part (Got, Want, "a damaged picture in place of" & At_Picture'Image, Least => 6);
         end;
      end loop;
      Got := Play (With_Script (1));
      Check_Same (Got, Want, "damaged metadata");
      Check (Contains (Got.Told, Flv_Bad_Script), "damaged metadata: told");
      --  Headers.
      declare
         Changed_File : Byte_Array := Whole_File;
      begin
         Changed_File (Changed_File'First + 5 .. Changed_File'First + 8) := [others => 16#FF#];
         Got := Play (Changed_File);
         Check_Same (Got, Want, "an impossible header size");
         Check (Contains (Got.Told, Flv_Bad_Header), "an impossible header size: told");
         --  The size of the first tag reaches beyond the file.
         Changed_File := Whole_File;
         Changed_File (Changed_File'First + 14) := 16#FF#;
         Got := Play (Changed_File);
         Check_Part (Got, Want, "a tag beyond the end", Least => 6);
         Check (Contains (Got.Told, Flv_Truncated), "a tag beyond the end: told");
      end;
      for K in 0 .. 40 loop
         Got := Play (Whole_File (1 .. Byte_Offset (K) * Byte_Offset (Plain.Length) / 41));
         Check (Got.Opened /= Ok or else (Got.Status = End_Of_Stream and then Got.Seen.Last_Index < Pictures),
                "cut after" & K'Image & "/41: " & Got.Opened'Image & Got.Status'Image & Got.Seen.Length'Image);
      end loop;
      Check_Status (Play (Flash.File_Header (True, True).To_Array).Opened, Malformed, "a header alone");
      --  Two files joined.
      Got := Play (Whole_File & Whole_File);
      Check_Status (Got.Status, End_Of_Stream, "two files: read to the end");
      Check (Got.Seen.Last_Index = 2 * Pictures and then In_Order (Got), "two files:" & Got.Seen.Length'Image);
      if Got.Seen.Last_Index = 2 * Pictures then
         for I in 1 .. Pictures loop
            Check (Got.Seen (I + Pictures).Digest = Want.Seen (I).Digest
                   and then Got.Seen (I + Pictures).Time = Want.Seen (I).Time + Pictures * 40 * Ms,
                   "two files: picture" & I'Image);
         end loop;
      end if;
      --  Limits.
      Got := Play (Whole_File, Bounds => (Defaults with delta Max_Side => 64));
      Check (Got.Seen.Is_Empty, "pictures larger than the limit are not decoded");
      Got := Play (Whole_File, Bounds => (Defaults with delta Max_Packet_Bytes => 1_000));
      Check (Got.Seen.Last_Index < Pictures, "packets larger than the limit are not read");
      Got := Play (Flash.Screen_File, Bounds => (Defaults with delta Max_Work_Units => 1_000));
      Check (Got.Seen.Is_Empty, "Screen Video that takes more work than the limit is not decoded");
      Got := Play (Flash.VP6_File (103), Bounds => (Defaults with delta Max_Work_Units => 100));
      Check (Got.Seen.Is_Empty, "VP6 that takes more work than the limit is not decoded");
   end Flash_Damage;

   --  Damaged bytes in the pictures of each format: a status, no exception, and all memory given back.
   procedure Damaged_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (Data : Byte_Array; Label : String) is
         Want : constant Outcome := Play (Data);
         Hurt : Natural := 0;
      begin
         for K in 1 .. 60 loop
            declare
               Changed : Byte_Array := Data;
               Place   : constant Byte_Offset := Data'First + 200 + Byte_Offset (K * 7_919) mod (Data'Length - 200);
               Got     : Outcome;
            begin
               Changed (Place) := Changed (Place) xor Byte (1 + K * 37 mod 255);
               Got := Play (Changed);
               Check (Got.Live = 0, Label & ": memory left after damage at" & Place'Image);
               Hurt := Hurt + Boolean'Pos (Got.Seen /= Want.Seen);
            end;
         end loop;
         Check (Hurt > 0, Label & ": damage is seen");
      end Check_File;
   begin
      Check_File (Flash.Screen_File, "Screen Video 2");
      Check_File (Flash.VP6_File (103), "VP6");
      Check_File (Load ("fixtures/interop/flv_screen_32x24.flv"), "Screen Video");
      --  In Ogg the checksums would catch it: Theora in Matroska.
      Check_File (Load ("fixtures/coded/theora.mkv"), "Theora");
   end Damaged_Pictures;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Ogg_Chains'Access, "M28-01 Ogg: files joined, streams that do not fit or are unknown");
      Register_Routine (T, Screen_Pictures'Access, "M28-02 Screen Video 2: palette, rows, continued compression");
      Register_Routine (T, VP6_Pictures'Access, "M28-02 VP6: random streams give the pictures of FFmpeg");
      Register_Routine (T, Named_Tags'Access, "M28-02 VP8 in Flash video, times beyond 24 bits");
      Register_Routine (T, Ogg_Damage'Access, "M28-03 Ogg: damaged, missing and cut pages, limits");
      Register_Routine (T, Flash_Damage'Access, "M28-03 Flash video: damaged tags, joined files, limits");
      Register_Routine (T, Damaged_Pictures'Access, "M28-03 damaged Theora, VP6 and Screen Video pictures");
   end Register_Tests;

end Videolib.Testing.Test_Ogg_Flash;

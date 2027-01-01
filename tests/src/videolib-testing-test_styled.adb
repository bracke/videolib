with Ada.Containers;
with Ada.Directories;
with Ada.Numerics.Discrete_Random;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Imagelib;
with Interfaces;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Internal.Masks;
with Videolib.Internal.Text_Order;
with Videolib.Limits;
with Videolib.Players;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Subtitles.Bitmaps;
with Videolib.Subtitles.Drawing;
with Videolib.Subtitles.Pictures;
with Videolib.Subtitles.Scripts;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib.Thumbnails;
with Videolib_Fixtures.Fonts;
with Videolib_Fixtures.Subtitles;

package body Videolib.Testing.Test_Styled is

   use Ada.Strings.Unbounded;
   use Videolib.Testing.Support;
   use type Ada.Containers.Count_Type;
   use type Byte;
   use type Byte_Offset;
   use type Videolib.Players.Player_State;
   use type Videolib.Players.Subtitle_State;

   package Bitmaps renames Videolib.Subtitles.Bitmaps;
   package Drawing renames Videolib.Subtitles.Drawing;
   package Masks renames Videolib.Internal.Masks;
   package Order renames Videolib.Internal.Text_Order;
   package Pictures renames Videolib.Subtitles.Pictures;
   package Samples renames Videolib_Fixtures.Subtitles;
   package Scripts renames Videolib.Subtitles.Scripts;
   use type Bitmaps.Palette;
   use type Scripts.Clipping;
   use type Scripts.Colour;
   use type Scripts.Karaoke_State;
   use type Scripts.Piece_Kind;
   use type Scripts.Wrapping;

   Millisecond : constant Tick := 1_000_000;

   Folder : constant String := "fixtures/subtitles/";

   function To_Bytes (Text : String) return Byte_Array is
     [for I in 1 .. Byte_Offset (Text'Length) => Character'Pos (Text (Text'First + Integer (I) - 1))];

   function Read_File (Path : String) return Byte_Array is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (Path)));
      Last   : Byte_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      Ada.Streams.Stream_IO.Read (File, Result, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result (1 .. Last);
   end Read_File;

   function Near (Left, Right : Float; By : Float := 0.01) return Boolean is (abs (Left - Right) <= By);

   function Image (Value : Tick) return String is
     (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   function Image_Of (Value : Interfaces.Unsigned_32) return String is (Value'Image);

   ------------------------------------------------------------------------------------------------------------
   --  M31-01: what is read

   --  A script as one line of text: the times in milliseconds and the words of every event.
   function Listing (Item : Scripts.Script) return String is
      Result : Unbounded_String;
   begin
      for I in 1 .. Scripts.Length (Item) loop
         declare
            Words : String := Scripts.Plain_Text (Item, I);
         begin
            for C of Words loop
               if C = ASCII.LF then
                  C := '|';
               end if;
            end loop;
            Append (Result, Image (Scripts.Start (Item, I) / Millisecond) & "-"
                    & Image (Scripts.Finish (Item, I) / Millisecond) & " " & Words & "; ");
         end;
      end loop;
      return To_String (Result);
   end Listing;

   procedure Parse (Text : String; Format : Scripts.Styled_Format; Item : out Scripts.Script) is
      Status : Status_Code;
   begin
      Scripts.Parse (To_Bytes (Text), Format, Item, Status);
      Check_Status (Status, Ok, Format'Image);
      Check (Scripts.Skipped (Item) = 0, Format'Image & " without damage");
   end Parse;

   --  The style of the first words that contain Part.
   function Look_Of (Item : Scripts.Shown_Event; Part : String) return Scripts.Look is
   begin
      for P of Item.Pieces loop
         if P.Kind = Scripts.Words and then Index (P.Text, Part) > 0 then
            return P.Style;
         end if;
      end loop;
      Check (False, "no words " & Part);
      return Item.Pieces.First_Element.Style;
   end Look_Of;

   procedure Script_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item : Scripts.Script;

      --  Event Index at so many milliseconds.
      function At_Time (Index : Positive; Time : Tick) return Scripts.Shown_Event is
        (Scripts.Resolve (Item, Index, Time * Millisecond));
   begin
      Parse (Samples.Effects, Scripts.ASS, Item);
      Check (Scripts.Length (Item) = 21 and then Scripts.Canvas_Width (Item) = 320
             and then Scripts.Canvas_Height (Item) = 180 and then Scripts.Scaled_Borders (Item), "header");
      Check (Scripts.Style_Name (Item, 1) = "Default" and then Scripts.Style_Name (Item, 2) = "Box", "styles");
      Check (Scripts.Plain_Text (Item, 2) = "A box" & ASCII.LF & "in two lines", "line break");
      Check (Scripts.Start (Item, 1) = 1_000 * Millisecond and then Scripts.Finish (Item, 1) = 2_000 * Millisecond,
             "times");
      declare
         E : constant Scripts.Shown_Event := At_Time (2, 1_500);
         L : constant Scripts.Look := Look_Of (E, "box");
      begin
         Check (E.Alignment = 8 and then Near (E.Vertical, 6.0) and then L.Box and then L.Weight = 700
                and then Near (L.Size, 14.0) and then L.Primary = (255, 255, 0, 255)
                and then L.Outline = (0, 32, 96, 191) and then Near (L.Border_X, 2.0), "the style of the box");
      end;
      declare
         E : constant Scripts.Shown_Event := At_Time (4, 2_500);
         L : constant Scripts.Look := Look_Of (E, "Turned");
      begin
         Check (E.Positioned and then Near (E.X, 160.0) and then Near (E.Y, 90.0) and then E.Alignment = 5
                and then Near (L.Angle_Z, 30.0) and then L.Primary = (0, 255, 0, 255) and then L.Weight = 400
                and then Look_Of (E, "bold").Weight = 700, "position, angle, colour and weight");
      end;
      declare
         E : constant Scripts.Shown_Event := At_Time (5, 2_500);
      begin
         Check (Near (Look_Of (E, "wide").Scale_X, 1.5) and then Near (Look_Of (E, "high").Scale_X, 0.8)
                and then Near (Look_Of (E, "high").Spacing, 3.0), "scales and spacing");
      end;
      Check (Near (Look_Of (At_Time (6, 3_500), "blurred").Blur, 2.0)
             and then Look_Of (At_Time (7, 3_500), "soft").Edge_Blur = 3
             and then Near (Look_Of (At_Time (8, 3_500), "sheared").Shear_X, 0.4)
             and then Look_Of (At_Time (8, 3_500), "pale").Primary.Alpha = 127, "blurs, shear and alpha");
      Check (Near (Look_Of (At_Time (9, 4_500), "Far").Angle_X, 45.0)
             and then Near (Look_Of (At_Time (9, 4_500), "Far").Angle_Y, 35.0)
             and then At_Time (10, 4_500).Pieces.First_Element.Kind = Scripts.Shape, "perspective and a drawing");
      declare
         E : constant Scripts.Shown_Event := At_Time (11, 5_500);
      begin
         Check (E.Clip = Scripts.Inside and then Near (E.Clip_Left, 100.0) and then Near (E.Clip_Bottom, 170.0)
                and then At_Time (12, 5_500).Clip = Scripts.Outside
                and then Length (At_Time (12, 5_500).Clip_Shape) > 0
                and then At_Time (13, 5_500).Wrap = Scripts.No_Wrapping, "clips and wrapping");
      end;
      --  Syllables of 0.2, 0.2, 0.4 and 0.2 s: at 0.6 s the third is half sung and the fourth has no outline yet.
      declare
         E : constant Scripts.Shown_Event := At_Time (14, 6_600);
      begin
         Check (Scripts.Animated (Item, 14) and then Look_Of (E, "ka").Karaoke = Scripts.No_Karaoke
                and then Look_Of (E, "oke").Karaoke = Scripts.Sweeping
                and then Near (Look_Of (E, "oke").Sung_Part, 0.5)
                and then Look_Of (E, "out").Karaoke = Scripts.No_Outline
                and then Look_Of (E, "rest").Karaoke = Scripts.Unsung, "karaoke");
      end;
      declare
         Early : constant Scripts.Shown_Event := At_Time (15, 6_250);
         Late  : constant Scripts.Shown_Event := At_Time (15, 6_900);
      begin
         Check (Near (Early.Opacity, 0.5) and then Near (Late.Opacity, 1.0 / 3.0), "fading in and out");
         Check (Near (Look_Of (Early, "Grows").Size, 21.0) and then Look_Of (Early, "Grows").Primary.Blue in 190 .. 192,
                "size and colour on the way");
         Check (Near (At_Time (16, 6_250).X, 70.0) and then Near (At_Time (16, 6_250).Y, 70.0), "movement");
      end;
      Check (At_Time (21, 8_500).Has_Origin and then Near (At_Time (21, 8_500).Origin_Y, 300.0), "origin");
      Check (Scripts.Active (Item, 1_500 * Millisecond).Length = 3
             and then Scripts.Active (Item, 2_000 * Millisecond).Length = 2
             and then Scripts.Active (Item, 0).Is_Empty, "what is shown when");

      Parse (Samples.Old_Script, Scripts.ASS, Item);
      Check (Scripts.Length (Item) = 4, "the older kind");
      Check (At_Time (2, 1_500).Alignment = 8 and then Look_Of (At_Time (2, 1_500), "Above").Weight = 700
             and then Look_Of (At_Time (2, 1_500), "Above").Primary = (255, 255, 0, 255), "a style of the older kind");
      Check (At_Time (3, 1_500).Alignment = 4 and then At_Time (4, 2_500).Alignment = 7, "older alignments");
   end Script_Files;

   procedure Tracks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Videolib_Fixtures.Byte_Array;

      procedure Try (Name : String; Track : Track_Id; Wanted : String; Item : out Scripts.Script) is
         Status : Status_Code;
      begin
         Scripts.Load_File (Folder & Name, Track, Item, Status);
         Check_Status (Status, Ok, Name);
         Check (Scripts.Skipped (Item) = 0, Name & " without damage");
         Check (Listing (Item) = Wanted, Name & ": " & Listing (Item));
      end Try;

      Item  : Scripts.Script;
      Words : constant String := "1000-2500 First bold words; 2000-3000 Above|in two lines; 3500-4000 Red at the end; ";
      Red   : constant Scripts.Colour := (255, 0, 0, 255);
   begin
      Try ("script.mkv", 1, Words, Item);
      Check (Scripts.Font_Count (Item) = 2 and then Scripts.Font_Data (Item, 1) = Videolib_Fixtures.Fonts.Font
             and then Scripts.Font_Data (Item, 2) = Videolib_Fixtures.Fonts.Font (Bold => True), "the fonts attached");
      Check (Scripts.Canvas_Width (Item) = 320 and then Scripts.Style_Name (Item, 2) = "Box"
             and then Look_Of (Scripts.Resolve (Item, 3, 3_600 * Millisecond), "Red").Primary = Red, "ASS in Matroska");
      Try ("film.mkv", 2, Words, Item);

      --  A sample of timed text ends where the next begins.
      Try ("timed_text.mp4", 1, "1000-2000 First bold words; 2000-3000 Above|in two lines; 3500-4000 Red at the end; ",
           Item);
      Check (Scripts.Language (Item) = "dan"
             and then Look_Of (Scripts.Resolve (Item, 1, 1_500 * Millisecond), "bold").Weight = 700
             and then Look_Of (Scripts.Resolve (Item, 1, 1_500 * Millisecond), "First").Weight = 400
             and then Look_Of (Scripts.Resolve (Item, 2, 2_600 * Millisecond), "Above").Primary = (255, 255, 0, 255)
             and then Near (Look_Of (Scripts.Resolve (Item, 2, 2_600 * Millisecond), "Above").Size, 14.0),
             "styles of timed text");

      Try ("web_text.webm", 1,
           "1000-2500 First bold words; 2600-3000 Above|in two lines; 3500-4000 Red at the end; ", Item);
      Check (Look_Of (Scripts.Resolve (Item, 1, 1_500 * Millisecond), "bold").Weight = 700, "a tag of WebVTT");

      --  A document for each span of time in which nothing changes.
      Try ("xml_text.mp4", 1,
           "1000-2000 First bold words; 2000-2500 First bold words; 2000-2500 Above|in two lines; "
           & "2500-3000 Above|in two lines; 3500-4000 Red at the end; ", Item);
      Check (Scripts.Resolve (Item, 2, 2_100 * Millisecond).Alignment = 2
             and then Scripts.Resolve (Item, 3, 2_100 * Millisecond).Alignment = 8, "regions of TTML");
   end Tracks;

   procedure Caption_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item   : Scripts.Script;
      Status : Status_Code;
      --  Two characters come with each frame. The file counts frames of 1001 / 30000 s, which FFmpeg takes for
      --  thirtieths of a second.
      Texts  : constant array (1 .. 13) of Unbounded_String :=
        [To_Unbounded_String ("POP UP"), To_Unbounded_String ("RO"), To_Unbounded_String ("ROLL"),
         To_Unbounded_String ("ROLL O"), To_Unbounded_String ("ROLL ONE"), To_Unbounded_String ("ROLL ONE"),
         To_Unbounded_String ("ROLL ONE|RO"), To_Unbounded_String ("ROLL ONE|ROLL"),
         To_Unbounded_String ("ROLL ONE|ROLL T"), To_Unbounded_String ("ROLL ONE|ROLL TWO"),
         To_Unbounded_String ("PA"), To_Unbounded_String ("PAIN"), To_Unbounded_String ("PAINT")];
      Starts : constant array (1 .. 13) of Tick := [43, 68, 69, 70, 71, 90, 94, 95, 96, 97, 126, 127, 128];
      Ends   : constant array (1 .. 13) of Tick := [60, 69, 70, 71, 90, 94, 95, 96, 97, 120, 127, 128, 150];

      procedure Check_Captions (Frame : Tick; What : String) is
         Text : Unbounded_String;
         Cues : constant Videolib.Subtitles.Cue_Track := Scripts.To_Cues (Item);
      begin
         Check (Videolib.Subtitles.Length (Cues) = Texts'Length, What & Scripts.Length (Item)'Image & " captions");
         for I in Texts'Range loop
            Text := Videolib.Subtitles.Element (Cues, I).Text;
            while Index (Text, [ASCII.LF]) > 0 loop
               Replace_Element (Text, Index (Text, [ASCII.LF]), '|');
            end loop;
            Check (Text = Texts (I), What & I'Image & " is " & To_String (Text));
            Check (abs (Scripts.Start (Item, I) - Starts (I) * Frame) < 2 * Millisecond
                   and then abs (Scripts.Finish (Item, I) - Ends (I) * Frame) < 2 * Millisecond,
                   What & I'Image & " from" & Scripts.Start (Item, I)'Image & " to" & Scripts.Finish (Item, I)'Image);
         end loop;
      end Check_Captions;
   begin
      Parse (Samples.Captions, Scripts.SCC, Item);
      Check_Captions (33_366_667, "a caption file");
      declare
         Pop  : constant Scripts.Shown_Event := Scripts.Resolve (Item, 1, 1_500 * Millisecond);
         Roll : constant Scripts.Shown_Event := Scripts.Resolve (Item, 10, 3_500 * Millisecond);
      begin
         --  Row 13 and column 5 of 15 rows and 32 columns within the middle 80 per cent; rows 14 and 15.
         Check (Near (Pop.X, 90.0, 0.5) and then Near (Pop.Y, 206.0, 0.5) and then Pop.Alignment = 7
                and then Near (Roll.X, 40.0, 0.5) and then Near (Roll.Y, 238.0, 0.5), "places of captions");
      end;
      Scripts.Load_File (Folder & "captions.mov", 1, Item, Status);
      Check_Status (Status, Ok, "captions in QuickTime");
      Check_Captions (33_333_333, "captions in QuickTime");

      Scripts.Load_File (Folder & "captions_avc.mp4", 1, Item, Status);
      if Build_Options.Patented then
         Check_Status (Status, Ok, "captions in H.264");
         Check (Listing (Item) = "160-200 FI; 200-520 FILM; ", "captions in H.264: " & Listing (Item));
      else
         Check_Status (Status, Unsupported_Codec, "captions in H.264 without its decoder");
      end if;
      declare
         Reader : Videolib.Readers.Reader;
      begin
         Videolib.Readers.Open_Memory
           (Reader, Samples.With_Caption (Read_File ("fixtures/coded/es_mpeg2.m2v")),
            Videolib.Readers.Default_Options, Videolib.Limits.Default_Limits, Status);
         Check_Status (Status, Ok, "MPEG-2 with captions");
         Scripts.Load_Track (Reader, 1, Item, Status);
         Videolib.Readers.Close (Reader);
      end;
      Check_Status (Status, Ok, "captions in MPEG-2");
      Check (Listing (Item) = "160-200 FI; 200-520 FILM; ", "captions in MPEG-2: " & Listing (Item));
      if Build_Options.Patented then
         Scripts.Load_File (Folder & "captions_avc.mp4", 1, Item, Status, Service => 3);
         Check (Status = Ok and then Scripts.Length (Item) = 0, "another channel has nothing");
      end if;
   end Caption_Files;

   procedure Markup_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      LF     : constant String := [ASCII.LF];
      Cues   : Videolib.Subtitles.Cue_Track;
      Status : Status_Code;
      Item   : Scripts.Script;
      E      : Scripts.Shown_Event;
   begin
      Videolib.Subtitles.Parse
        (To_Bytes (Samples.Plain), Videolib.Subtitles.SRT, Cues, Status,
         (Markup => Videolib.Subtitles.Keep_Markup, others => <>));
      Check_Status (Status, Ok, "SRT");
      Item := Scripts.From_Cues (Cues, Videolib.Subtitles.SRT);
      Check (Listing (Item) = "1000-2500 First bold words; 2600-3000 Above|in two lines; 3500-4000 Red at the end; ",
             "SRT: " & Listing (Item));
      Check (Look_Of (Scripts.Resolve (Item, 1, 1_500 * Millisecond), "bold").Weight = 700
             and then Look_Of (Scripts.Resolve (Item, 3, 3_600 * Millisecond), "Red").Primary = (255, 0, 0, 255),
             "tags of SRT");
      Check (Videolib.Subtitles.Length (Scripts.To_Cues (Item)) = 3
             and then To_String (Videolib.Subtitles.Element (Scripts.To_Cues (Item), 2).Text)
                      = "Above" & LF & "in two lines", "back to cues");

      Videolib.Subtitles.Parse
        (To_Bytes ("WEBVTT" & LF & LF & "00:01.000 --> 00:02.000 line:10% position:20% align:start size:50%" & LF
                   & "<i>slanted</i> <c.red>red</c>" & LF & LF
                   & "00:02.000 --> 00:03.000 line:0" & LF & "<ruby>base<rt>small</rt></ruby>" & LF),
         Videolib.Subtitles.WebVTT, Cues, Status, (Markup => Videolib.Subtitles.Keep_Markup, others => <>));
      Check_Status (Status, Ok, "WebVTT");
      Item := Scripts.From_Cues (Cues, Videolib.Subtitles.WebVTT);
      E := Scripts.Resolve (Item, 1, 1_500 * Millisecond);
      Check (E.Positioned and then Near (E.X / Float (Scripts.Canvas_Width (Item)), 0.2, 0.02)
             and then Near (E.Y / Float (Scripts.Canvas_Height (Item)), 0.1, 0.02) and then E.Alignment = 7
             and then Look_Of (E, "slanted").Italic and then Look_Of (E, "red").Primary = (255, 0, 0, 255),
             "settings and classes of WebVTT");
      E := Scripts.Resolve (Item, 2, 2_500 * Millisecond);
      Check (Look_Of (E, "small").Size < Look_Of (E, "base").Size, "ruby text is smaller");

      Parse
        ("<?xml version=""1.0"" encoding=""UTF-8""?>" & LF
         & "<tt xmlns=""http://www.w3.org/ns/ttml"" xmlns:tts=""http://www.w3.org/ns/ttml#styling"""
         & " xmlns:ttp=""http://www.w3.org/ns/ttml#parameter"" ttp:frameRate=""25"" xml:lang=""de"">"
         & "<head><styling><style xml:id=""s"" tts:color=""#00ff00"" tts:fontStyle=""italic""/></styling>"
         & "<layout><region xml:id=""r"" tts:origin=""10% 20%"" tts:extent=""50% 30%"" tts:displayAlign=""before"""
         & " tts:textAlign=""start""/></layout></head>"
         & "<body><div begin=""1s""><p region=""r"" style=""s"" begin=""00:00:01:05"" dur=""500ms"">green"
         & "<br/><span tts:color=""red"" tts:fontWeight=""bold"">red &amp; bold</span></p>"
         & "<p region=""r"" begin=""3s"" end=""4s""><span begin=""500ms"">later</span></p></div></body></tt>",
         Scripts.TTML, Item);
      Check (Scripts.Language (Item) = "de" and then Listing (Item) = "2200-2700 green|red & bold; 4500-5000 later; ",
             "TTML: " & Scripts.Language (Item) & " " & Listing (Item));
      E := Scripts.Resolve (Item, 1, 2_300 * Millisecond);
      Check (Look_Of (E, "green").Primary = (0, 255, 0, 255) and then Look_Of (E, "green").Italic
             and then Look_Of (E, "bold").Primary = (255, 0, 0, 255) and then Look_Of (E, "bold").Weight = 700
             and then Near (E.X / Float (Scripts.Canvas_Width (Item)), 0.1, 0.02)
             and then Near (E.Y / Float (Scripts.Canvas_Height (Item)), 0.2, 0.02), "styles and regions of TTML");
   end Markup_Files;

   --  The index file that belongs to dvd.sub.
   function VobSub_Index return String is
      LF     : constant Character := ASCII.LF;
      Data   : constant Byte_Array := Read_File (Folder & "dvd.sub");
      Hex    : constant String := "0123456789abcdef";
      Result : Unbounded_String :=
        To_Unbounded_String
          ("# VobSub index file, v7 (do not modify this line!)" & LF & "size: 320x180" & LF
           & "palette: 000000, 0000ff, 00ff00, ff0000, ffff00, ff00ff, 00ffff, ffffff, 808000, 8080ff, 800080, 80ff80,"
           & " 008080, ff8080, 555555, aaaaaa" & LF & "id: en, index: 0" & LF);
      Second : Positive := 1;
      Pack   : Byte_Offset := Data'First;
   begin
      --  A picture begins in each pack whose packet has a time.
      while Pack + 2047 <= Data'Last loop
         declare
            Head  : Byte_Offset := Pack + 14 + Byte_Offset (Data (Pack + 13) mod 8);
            Place : Natural := Natural (Pack - Data'First);
            Text  : String (1 .. 9);
         begin
            if Data (Head + 3) = 16#BB# then
               --  A system header stands before the first packet.
               Head := Head + 6 + 256 * Byte_Offset (Data (Head + 4)) + Byte_Offset (Data (Head + 5));
            end if;
            if Data (Head + 3) = 16#BD# and then Data (Head + 7) >= 16#80# then
               for C of reverse Text loop
                  C := Hex (Place mod 16 + 1);
                  Place := Place / 16;
               end loop;
               Append (Result, "timestamp: 00:00:0" & Image (Tick (Second)) & ":000, filepos: " & Text & LF);
               Second := (if Second = 1 then 2 else 4);
            end if;
         end;
         Pack := Pack + 2048;
      end loop;
      return To_String (Result);
   end VobSub_Index;

   procedure Picture_Tracks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item   : Pictures.Picture_Track;
      Status : Status_Code;

      procedure Check_Picture
        (Index : Positive; First, Last : Tick; Parts : Positive; Left, Top, Wide, High : Natural; What : String)
      is
         P : constant Pictures.Picture := Pictures.Element (Item, Index);
      begin
         Check (P.Start / Millisecond = First and then P.Finish / Millisecond = Last,
                What & Index'Image & " times" & P.Start'Image & P.Finish'Image);
         Check (P.Canvas_Width = Samples.Width and then P.Canvas_Height = Samples.Height
                and then P.Parts.Length = Ada.Containers.Count_Type (Parts), What & Index'Image & " canvas and parts");
         Check (P.Parts (1).Left = Left and then P.Parts (1).Top = Top
                and then Bitmaps.Width (P.Parts (1).Image) = Wide and then Bitmaps.Height (P.Parts (1).Image) = High,
                What & Index'Image & " place" & P.Parts (1).Left'Image & P.Parts (1).Top'Image);
      end Check_Picture;
   begin
      Pictures.Parse_SUP (Samples.Blu_Ray, Item, Status);
      for Muxed in Boolean loop
         if Muxed then
            Pictures.Load_File (Folder & "blu_ray.mkv", 1, Item, Status);
         end if;
         Check_Status (Status, Ok, "Blu-ray");
         Check (Pictures.Length (Item) = 3 and then Pictures.Skipped (Item) = 0, "Blu-ray pictures");
         Check_Picture (1, 1_000, 2_000, 2, 112, 140, 96, 24, "Blu-ray");
         Check_Picture (2, 2_000, 3_000, 2, 112, 140, 96, 24, "Blu-ray");
         Check_Picture (3, 4_000, 5_000, 1, 112, 140, 96, 24, "Blu-ray");
         declare
            P : constant Pictures.Picture := Pictures.Element (Item, 1);
         begin
            Check (not P.Parts (1).Forced and then P.Parts (2).Forced and then P.Parts (2).Left = 17,
                   "the forced object");
         end;
      end loop;

      --  FFmpeg puts both objects into one DVD picture.
      Pictures.Load_File (Folder & "dvd.mkv", 1, Item, Status);
      Check_Status (Status, Ok, "DVD");
      Check (Pictures.Length (Item) = 3 and then Pictures.Skipped (Item) = 0, "DVD pictures");
      Check_Picture (1, 1_000, 1_989, 1, 17, 9, 191, 155, "DVD");

      Pictures.Parse_VobSub (To_Bytes (VobSub_Index), Read_File (Folder & "dvd.sub"), Item, Status);
      Check_Status (Status, Ok, "VobSub");
      Check (Pictures.Length (Item) = 3 and then Pictures.Skipped (Item) = 0 and then Pictures.Language (Item) = "en",
             "VobSub pictures" & Pictures.Length (Item)'Image);
      Check_Picture (1, 1_000, 1_989, 1, 17, 9, 191, 155, "VobSub");
      declare
         P : constant Pictures.Picture := Pictures.Element (Item, 1);
      begin
         Check (Bitmaps.Colours (P.Parts (1).Image) /= Bitmaps.Palette'(others => (0, 0, 0, 0)), "VobSub colours");
      end;

      Pictures.Load_File (Folder & "dvb.ts", 1, Item, Status);
      Check_Status (Status, Ok, "DVB");
      Check (Pictures.Length (Item) = 3 and then Pictures.Skipped (Item) = 0, "DVB pictures");
      --  The times of a transport stream count from its beginning.
      Check_Picture (1, 0, 1_000, 2, 112, 140, 96, 24, "DVB");
      Check_Picture (2, 1_000, 2_000, 2, 112, 140, 96, 24, "DVB");
      Check_Picture (3, 3_000, 4_000, 1, 112, 140, 96, 24, "DVB");

      Pictures.Load_File (Folder & "script.mkv", 1, Item, Status);
      Check_Status (Status, Unsupported_Codec, "text is no picture");
      Pictures.Load_File (Folder & "dvd.mkv", 9, Item, Status);
      Check_Status (Status, Invalid_Argument, "no such track");
   end Picture_Tracks;

   ------------------------------------------------------------------------------------------------------------
   --  M31-02: what is drawn

   function Grey (Wide, High : Positive) return Imagelib.Image is
   begin
      return Result : Imagelib.Image := Imagelib.Blank (Wide, High) do
         for I in 0 .. Wide * High - 1 loop
            for C in 0 .. 2 loop
               Result.Pixels.Replace_Element (4 * I + C, Samples.Ground);
            end loop;
            Result.Pixels.Replace_Element (4 * I + 3, 255);
         end loop;
      end return;
   end Grey;

   --  The reference strip of a case.
   function Strip (Name : String) return Imagelib.Image is
      Result : Imagelib.Image;
      Status : Imagelib.Outcome;
      use type Imagelib.Outcome;
   begin
      Imagelib.Decode_File (Folder & Name, Result, Status);
      Check (Status = Imagelib.Decoded and then Result.Width = Samples.Width, Name & " " & Status'Image);
      return Result;
   end Strip;

   procedure Give_Fonts (By : in out Drawing.Painter) is
      Status : Status_Code;
   begin
      for Bold in Boolean loop
         By.Add_Font (Videolib_Fixtures.Fonts.Font (Bold), Status);
         Check_Status (Status, Ok, "the font");
      end loop;
   end Give_Fonts;

   type Levels is array (Positive range <>) of Natural;

   --  Draw at the times of a case and compare with its strip: the mean difference over the pixels drawn on by either
   --  side, in tenths of a level, and how many of them in a thousand differ by more than 64 levels.
   procedure Compare
     (By : in out Drawing.Painter; Name : String; Most_Mean, Most_Far : Levels)
   is
      Theirs : constant Imagelib.Image := Strip (Name);
   begin
      for Item of Samples.Cases loop
         if Item.Name.all = Name then
            for I in Item.Times'Range loop
               declare
                  Mine   : Imagelib.Image := Grey (Samples.Width, Samples.Height);
                  Shift  : constant Natural := 4 * (I - Item.Times'First) * Samples.Width * Samples.Height;
                  Drawn  : Boolean;
                  Status : Status_Code;
                  Sum, Many, Far : Natural := 0;
               begin
                  By.Draw (Tick (Item.Times (I)) * Millisecond, Mine, Drawn, Status);
                  Check_Status (Status, Ok, Name);
                  for P in 0 .. Samples.Width * Samples.Height - 1 loop
                     declare
                        Most  : Natural := 0;
                        Shown : Boolean := False;
                     begin
                        for C in 4 * P .. 4 * P + 2 loop
                           declare
                              Left  : constant Integer := Integer (Mine.Pixels.Element (C));
                              Right : constant Integer := Integer (Theirs.Pixels.Element (Shift + C));
                           begin
                              Most := Integer'Max (Most, abs (Left - Right));
                              Shown := Shown or else abs (Left - Samples.Ground) > 8
                                or else abs (Right - Samples.Ground) > 8;
                           end;
                        end loop;
                        if Shown then
                           Sum := Sum + Most;
                           Many := Many + 1;
                           Far := Far + Boolean'Pos (Most > 64);
                        end if;
                     end;
                  end loop;
                  Check (Drawn = (Many > 0), Name & I'Image & " drawn");
                  Check (10 * Sum <= Most_Mean (I) * Many and then 1000 * Far <= Most_Far (I) * Many,
                         Name & I'Image & ": mean difference" & Natural'Image (10 * Sum / Integer'Max (1, Many))
                         & " tenths, far" & Natural'Image (1000 * Far / Integer'Max (1, Many)) & " in a thousand");
               end;
            end loop;
         end if;
      end loop;
   end Compare;

   procedure Exact_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item   : Pictures.Picture_Track;
      Status : Status_Code;

      --  Rec. ITU-R BT.601, which Blu-ray has for pictures of this size.
      function Wanted (Number, Version : Natural) return Bitmaps.Colour is
         Y  : constant Float := 1.164 * Float ((if Version = 0 then 40 * Number else 240 - 40 * Number) - 16);
         Cr : constant Float := Float (100 + 12 * Number - 128);
         Cb : constant Float := Float (160 - 14 * Number - 128);
         function Clamp (Value : Float) return Byte is
           (Byte (Integer'Max (0, Integer'Min (255, Integer (Value)))));
      begin
         return (Clamp (Y + 1.596 * Cr), Clamp (Y - 0.813 * Cr - 0.391 * Cb), Clamp (Y + 2.018 * Cb),
                 (if Number = 2 then 128 else 255));
      end Wanted;

      function Close (Left, Right : Byte) return Boolean is (abs (Integer (Left) - Integer (Right)) <= 1);
   begin
      Pictures.Parse_SUP (Samples.Blu_Ray, Item, Status);
      Check_Status (Status, Ok, "the pictures");
      for Which in 1 .. 2 loop
         for Object in 1 .. 2 loop
            declare
               P      : constant Pictures.Picture := Pictures.Element (Item, Which);
               Shown  : constant Bitmaps.Bitmap := P.Parts (Object).Image;
               Shades : constant Bitmaps.Palette := Bitmaps.Colours (Shown);
               Data   : Byte_Array (1 .. Samples.Object_Width * Samples.Object_Height);
               Wrong  : Natural := 0;
            begin
               Bitmaps.Unpack (Shown, Data);
               for Y in 0 .. Samples.Object_Height - 1 loop
                  for X in 0 .. Samples.Object_Width - 1 loop
                     declare
                        Number : constant Natural := Samples.Shade (Object, X, Y);
                        Got    : constant Bitmaps.Colour :=
                          Shades (Data (Byte_Offset (Y * Samples.Object_Width + X) + 1));
                        Want   : constant Bitmaps.Colour := Wanted (Integer'Max (1, Number), Which - 1);
                     begin
                        if (if Number = 0 then Got.Alpha /= 0
                            else not (Close (Got.Red, Want.Red) and then Close (Got.Green, Want.Green)
                                      and then Close (Got.Blue, Want.Blue) and then Got.Alpha = Want.Alpha))
                        then
                           Wrong := Wrong + 1;
                        end if;
                     end;
                  end loop;
               end loop;
               Check (Wrong = 0, "picture" & Which'Image & " object" & Object'Image & " pixels wrong:" & Wrong'Image);
            end;
         end loop;
      end loop;

      --  FFmpeg rounds colours in another way when it lays them over the ground.
      declare
         procedure Try (Name, Strip_Name : String) is
            By : Drawing.Painter;
         begin
            By.Load_File (Folder & Name, 1, Status);
            Check_Status (Status, Ok, Name);
            Compare (By, Strip_Name, [1 .. 4 => 20], [1 .. 4 => 0]);
         end Try;
      begin
         Try ("blu_ray.mkv", "blu_ray.png");
         Try ("dvd.mkv", "dvd.png");
         Try ("dvb.ts", "dvb.png");
      end;
   end Exact_Pictures;

   procedure Drawn_Text (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      By     : Drawing.Painter;
      Item   : Scripts.Script;
   begin
      Give_Fonts (By);
      Parse (Samples.Effects, Scripts.ASS, Item);
      By.Use_Script (Item);
      Compare
        (By, "effects.png", [200, 80, 80, 60, 280, 110, 90, 80], [100, 10, 10, 5, 140, 25, 12, 10]);
      Parse (Samples.Old_Script, Scripts.ASS, Item);
      By.Use_Script (Item);
      Compare (By, "old_script.png", [1 .. 9 => 170], [1 .. 9 => 80]);
   end Drawn_Text;

   --  The smallest box around what differs from the ground, as (left, top, right, bottom); all 0 when nothing does.
   type Box is array (1 .. 4) of Natural;
   Nothing : constant Box := [others => 0];

   function Drawn_Box (Item : Imagelib.Image) return Box is
      Result : Box := [Natural'Last, Natural'Last, 0, 0];
   begin
      for Y in 0 .. Item.Height - 1 loop
         for X in 0 .. Item.Width - 1 loop
            if (for some C in 0 .. 2 =>
                  Item.Pixels.Element (4 * (Y * Item.Width + X) + C) /= Samples.Ground)
            then
               Result := [Natural'Min (Result (1), X), Natural'Min (Result (2), Y), Natural'Max (Result (3), X + 1),
                          Natural'Max (Result (4), Y + 1)];
            end if;
         end loop;
      end loop;
      return (if Result (3) = 0 then Nothing else Result);
   end Drawn_Box;

   procedure Painter_Rules (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Imagelib.Byte_Vectors.Vector;
      By     : Drawing.Painter;
      Item   : Scripts.Script;
      Shown  : Pictures.Picture_Track;
      Status : Status_Code;
      Drawn  : Boolean;
      First, Second : Imagelib.Image;

      function Draw
        (Time : Tick; Wide, High : Positive; Options : Drawing.Drawing_Options := Drawing.Default_Options)
         return Imagelib.Image
      is
      begin
         return Result : Imagelib.Image := Grey (Wide, High) do
            By.Draw (Time * Millisecond, Result, Drawn, Status, Options);
         end return;
      end Draw;

      One_Event : constant String :=
        Ada.Strings.Fixed.Replace_Slice
          (Samples.Effects, Ada.Strings.Fixed.Index (Samples.Effects, "Dialogue:"), Samples.Effects'Last,
           "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\an7\pos(40,30)\bord0\shad0\fs40}BBB" & ASCII.LF);
   begin
      First := Draw (1_500, 320, 180);
      Check (not Drawn and then Status = Ok and then not By.Has_Source, "a painter without a source");
      Parse (One_Event, Scripts.ASS, Item);
      By.Use_Script (Item);
      First := Draw (1_500, 320, 180);
      Check (Status = Ok and then Drawn_Box (First) = Nothing
             and then Videolib.Diagnostics.Contains (By.Diagnostics, Videolib.Diagnostics.Subtitle_Missing_Font),
             "without fonts nothing is drawn, and a diagnostic says so");
      Give_Fonts (By);

      --  "B" is a block with a corner cut, from 60 to 280 of 340 units and from 0 to 700 above the baseline, with the
      --  baseline 800 below the top. A line of 40 pixels is 40 for the 1000 units of ascent and descent.
      First := Draw (1_500, 320, 180);
      Check (Drawn and then Drawn_Box (First)
             = [40 + Integer (Float'Floor (0.04 * 60.0)), 34,
                40 + Integer (Float'Ceiling (0.04 * Float (3 * Videolib_Fixtures.Fonts.Advance (66) - 60))), 62],
             "letters stand where the font says" & Drawn_Box (First)'Image);
      Second := Draw (1_500, 640, 360);
      Check (Drawn_Box (Second) (1) = 84 and then Drawn_Box (Second) (2) = 68 and then Drawn_Box (Second) (4) = 124,
             "twice the size at twice the place" & Drawn_Box (Second)'Image);
      --  The canvas is stretched, letters are not.
      Second := Draw (1_500, 640, 180);
      Check (Drawn_Box (Second) (1) = 82 and then Drawn_Box (Second) (3) - Drawn_Box (Second) (1)
             = Drawn_Box (First) (3) - Drawn_Box (First) (1), "letters keep their shape");
      Second := Draw (1_500, 320, 180, (Text_Scale => 0.5, others => <>));
      Check (Drawn_Box (Second) (4) - Drawn_Box (Second) (2) = 14, "half the size");
      Second := Draw (1_500, 320, 180, (Forced_Only => True, others => <>));
      Check (not Drawn and then Drawn_Box (Second) = Nothing, "text is never forced");
      Second := Draw (2_000, 320, 180);
      Check (not Drawn and then Drawn_Box (Second) = Nothing, "nothing after the end");
      Second := Draw (1_999, 320, 180);
      Check (Drawn and then Second.Pixels = First.Pixels, "the same again");
      Check (not By.Changes_Between (1_000 * Millisecond, 1_999 * Millisecond)
             and then By.Changes_Between (1_000 * Millisecond, 2_000 * Millisecond)
             and then By.Changes_Between (0, 1_000 * Millisecond)
             and then not By.Changes_Between (2_000 * Millisecond, 9_000 * Millisecond), "when it changes");
      Parse (Samples.Effects, Scripts.ASS, Item);
      By.Use_Script (Item);
      Check (By.Changes_Between (6_100 * Millisecond, 6_110 * Millisecond), "what is animated always changes");
      First := Draw (6_100, 320, 180);
      Second := Draw (6_300, 320, 180);
      Check (First.Pixels /= Second.Pixels, "and is drawn anew");

      --  Pictures: exact at the canvas's size, scaled else, and only the forced ones when asked.
      Pictures.Parse_SUP (Samples.Blu_Ray, Shown, Status);
      By.Use_Pictures (Shown);
      First := Draw (1_500, 320, 180);
      Check (Drawn_Box (First) = [17, 9, 208, 164], "pictures in their places" & Drawn_Box (First)'Image);
      Second := Draw (1_500, 320, 180, (Forced_Only => True, others => <>));
      Check (Drawn_Box (Second) = [17, 9, 113, 33], "the forced picture" & Drawn_Box (Second)'Image);
      Second := Draw (1_500, 640, 360);
      declare
         B : constant Box := Drawn_Box (Second);
      begin
         Check (B (1) in 33 .. 34 and then B (2) in 17 .. 18 and then B (3) in 416 .. 417
                and then B (4) in 328 .. 329, "scaled pictures" & B'Image);
      end;
      Second := Draw (1_500, 160, 90);
      Check (Drawn_Box (Second) (3) in 104 .. 105, "smaller pictures" & Drawn_Box (Second)'Image);

      --  Over a clear picture the drawing keeps its own alpha.
      First := Imagelib.Blank (320, 180);
      By.Draw (1_500 * Millisecond, First, Drawn, Status);
      declare
         Seen : array (Byte) of Boolean := [others => False];
      begin
         for P in 0 .. 320 * 180 - 1 loop
            Seen (First.Pixels.Element (4 * P + 3)) := True;
         end loop;
         Check (Seen (0) and then Seen (128) and then Seen (255) and then not Seen (64), "alpha");
      end;

      --  Cancellation leaves the picture alone.
      declare
         Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      begin
         Token.Cancel;
         First := Draw (4_500, 320, 180, (Token => Token, others => <>));
         Check (Status = Cancelled and then Drawn_Box (First) = Nothing, "cancelled");
         By.Load_File (Folder & "film.mkv", 2, Status, Token => Token);
         Check (Status = Cancelled and then not By.Has_Source, "loading cancelled");
      end;
      By.Load_File (Folder & "film.mkv", 7, Status);
      Check (Status = Invalid_Argument and then not By.Has_Source, "no such track");
      By.Load_File (Folder & "missing.mkv", 1, Status);
      Check (Status /= Ok, "no such file");
   end Painter_Rules;

   procedure In_Thumbnails (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data    : constant Byte_Array := Read_File (Folder & "film.mkv");
      Request : Videolib.Thumbnails.Thumbnail_Request := Videolib.Thumbnails.Default_Request;
      Plain, Image : Imagelib.Image;
      Report  : Videolib.Thumbnails.Thumbnail_Report;
      Status  : Status_Code;

      --  Pixels that are far from grey.
      function Marked (Item : Imagelib.Image) return Natural is
        (declare
            Many : constant Natural :=
              [for P in 0 .. Item.Width * Item.Height - 1 =>
                 (if abs (Integer (Item.Pixels.Element (4 * P)) - Samples.Ground) > 60 then 1 else 0)]'Reduce ("+", 0);
         begin Many);
   begin
      Request.Policy := Videolib.Thumbnails.At_Time;
      Request.Time := 1_500 * Millisecond;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Plain, Report, Status);
      Check_Status (Status, Ok, "without subtitles");
      Check (Marked (Plain) = 0 and then not Report.Has_Subtitles, "off unless asked for");
      Request.Subtitles := 2;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, Status);
      Check (Status = Ok and then Report.Subtitles = Ok and then Report.Has_Subtitles and then Marked (Image) > 100,
             "with subtitles");
      Videolib.Thumbnails.Extract_File (Folder & "film.mkv", Request, Image, Report, Status);
      Check (Status = Ok and then Report.Has_Subtitles and then Marked (Image) > 100, "from the file");
      Request.Time := 200 * Millisecond;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, Status);
      Check (Status = Ok and then Report.Subtitles = Ok and then not Report.Has_Subtitles and then Marked (Image) = 0,
             "nothing is shown then");
      Request.Subtitles := 9;
      Videolib.Thumbnails.Extract_Memory (Data, Request, Image, Report, Status);
      Check (Status = Ok and then Report.Subtitles = Invalid_Argument and then Image.Width > 0,
             "a thumbnail all the same");
   end In_Thumbnails;

   procedure In_Playback (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item   : Videolib.Players.Player;
      Status : Status_Code;
      Image  : Imagelib.Image := Grey (320, 180);
      Drawn  : Boolean;

      procedure Go_To (Time : Tick) is
         Frame : Videolib.Frames.Frame;
      begin
         Item.Seek (Time * Millisecond);
         for Step in 1 .. 1_000 loop
            Item.Current_Frame (Frame);
            exit when not Videolib.Frames.Is_Null (Frame)
              and then abs (Videolib.Seeking.Frame_Time (Frame).Value - Time * Millisecond) <= 200 * Millisecond;
            delay 0.005;
         end loop;
      end Go_To;
   begin
      Item.Show_Subtitles (2, Status);
      Check_Status (Status, Invalid_State, "nothing is played");
      Item.Play_File (Folder & "film.mkv", Status, Sound => False);
      Check_Status (Status, Ok, "the film");
      Item.Pause;
      Check (Item.Subtitles = Videolib.Players.Hidden, "off in the beginning");
      Item.Show_Subtitles (2, Status);
      Check_Status (Status, Ok, "a track of the film");
      for Step in 1 .. 2_000 loop
         exit when Item.Subtitles /= Videolib.Players.Loading;
         delay 0.005;
      end loop;
      Check (Item.Subtitles = Videolib.Players.Shown and then Item.Subtitle_Failure = Ok, "read");
      Go_To (1_500);
      Item.Draw_Subtitles (Image, Drawn, Status);
      Check (Drawn and then Status = Ok and then Drawn_Box (Image) /= Nothing,
             "drawn for the frame shown");
      Go_To (4_500);
      Image := Grey (320, 180);
      Item.Draw_Subtitles (Image, Drawn, Status);
      Check (not Drawn and then Status = Ok, "nothing later");
      declare
         use type Imagelib.Byte_Vectors.Vector;
         Plain, Styled_Image : Imagelib.Image := Grey (320, 180);
         Way : Drawing.Drawing_Options;
      begin
         Item.Draw_Subtitles (Plain, Drawn, Status, At_Time => (True, 1_500_000_000));
         Check (Drawn and then Status = Ok, "explicit retained picture time");
         Way.Text.Recolour := True;
         Way.Text.Foreground := (255, 220, 0, 255);
         Way.Text.Box := True;
         Item.Draw_Subtitles (Styled_Image, Drawn, Status, Way, (True, 1_500_000_000));
         Check (Drawn and then Status = Ok and then Plain.Pixels /= Styled_Image.Pixels,
                "override invalidates cache");
      end;
      Item.Show_Subtitles (9, Status);
      for Step in 1 .. 2_000 loop
         exit when Item.Subtitles /= Videolib.Players.Loading;
         delay 0.005;
      end loop;
      Check (Item.Subtitles = Videolib.Players.Unavailable and then Item.Subtitle_Failure = Invalid_Argument,
             "no such track");
      declare
         Shown : Pictures.Picture_Track;
      begin
         Pictures.Parse_SUP (Samples.Blu_Ray, Shown, Status);
         Item.Show_Subtitles (Shown);
      end;
      Item.Draw_Subtitles (Image, Drawn, Status);
      Check (Drawn and then Drawn_Box (Image) = [112, 140, 208, 164], "pictures from elsewhere");
      declare
         Words : Scripts.Script;
      begin
         Parse (Samples.Effects, Scripts.ASS, Words);
         Item.Show_Subtitles (Words);
      end;
      Check (Item.Subtitles = Videolib.Players.Shown, "a script from elsewhere");
      Item.Hide_Subtitles;
      Check (Item.Subtitles = Videolib.Players.Hidden, "hidden");
      --  Stopping ends the reading too.
      Item.Show_Subtitles (2, Status);
      Item.Stop;
      Check (Item.State = Videolib.Players.Idle and then Item.Subtitles = Videolib.Players.Hidden, "stopped");
   end In_Playback;

   procedure Shapes_And_Order (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Order.Code_Points;
      use type Order.Levels;
      use type Order.Places;
      Shape : Masks.Outline;
      By    : Masks.Pen;
      Area  : Masks.Mask;

      function Sum return Long_Float is
        ([for V of Area.Data.all => Long_Float (V) / 255.0]'Reduce ("+", 0.0));
   begin
      --  A box of 10.5 by 4.25 pixels.
      Masks.Add_Box (Shape, 2.25, 1.5, 12.75, 5.75);
      Masks.Fill (Area, Shape, 0, 0, 20, 10);
      Check (abs (Sum - 10.5 * 4.25) < 0.3 and then Masks.Value (Area, 5, 3) = 255
             and then Masks.Value (Area, 2, 3) in 190 .. 192 and then Masks.Value (Area, 5, 1) in 126 .. 129
             and then Masks.Value (Area, 13, 3) = 0 and then Masks.Value (Area, -5, 3) = 0, "a box");
      --  Twice around is as good as once, and a hole turns the other way.
      Masks.Add_Box (Shape, 2.25, 1.5, 12.75, 5.75);
      Masks.Fill (Area, Shape, 0, 0, 20, 10);
      Check (abs (Sum - 10.5 * 4.25) < 0.3, "the same box twice");
      --  A circle of radius 20 from curves.
      Shape.Clear;
      Masks.Move (Shape, By, (5.0, 25.0));
      Masks.Draw_Curve (Shape, By, (5.0, 13.954), (13.954, 5.0), (25.0, 5.0));
      Masks.Draw_Curve (Shape, By, (36.046, 5.0), (45.0, 13.954), (45.0, 25.0));
      Masks.Draw_Curve (Shape, By, (45.0, 36.046), (36.046, 45.0), (25.0, 45.0));
      Masks.Draw_Curve (Shape, By, (13.954, 45.0), (5.0, 36.046), (5.0, 25.0));
      Masks.Close (Shape, By);
      Masks.Fill (Area, Shape, 0, 0, 50, 50);
      Check (abs (Sum - 1_256.6) < 9.0, "a circle" & Sum'Image);
      --  Its outline of 2 on both sides is a ring from 18 to 22, for which everything within is filled as well.
      declare
         Ring : Masks.Outline;
      begin
         Masks.Add_Stroke (Ring, Shape, 2.0, 2.0);
         Masks.Fill (Area, Ring, 0, 0, 50, 50);
         Check (abs (Sum - 502.7) < 8.0, "a ring" & Sum'Image);
      end;
      Masks.Fill (Area, Shape, 0, 0, 50, 50, Margin => 20);
      declare
         Before : constant Long_Float := Sum;
      begin
         Masks.Blur (Area, 3.0);
         Check (abs (Sum - Before) < Before * 0.02 and then Masks.Value (Area, 45, 25) in 100 .. 155, "blurred");
      end;

      declare
         --  Three Hebrew letters, a blank, two digits, a blank and two Latin letters.
         Text : constant Order.Code_Points :=
           [16#5D0#, 16#5D1#, 16#5D2#, 32, 49, 50, 32, 97, 98];
      begin
         Check (Order.Order_Of (Order.Levels_Of (Text)) = [8, 9, 7, 5, 6, 4, 3, 2, 1], "right to left");
         Check (Order.Order_Of (Order.Levels_Of (Text, By_Letters => False)) = [5, 6, 4, 3, 2, 1, 7, 8, 9]
                or else Order.Order_Of (Order.Levels_Of (Text, By_Letters => False)) (9) = 9, "left to right");
         Check (Order.Levels_Of (Order.Code_Points'[97, 98]) = [0, 0], "Latin letters");
      end;
      --  Beh at the beginning, in the middle and at the end; lam and alef as one letter.
      Check (Order.Joined ([16#628#, 16#628#, 16#628#]) = [16#FE91#, 16#FE92#, 16#FE90#], "joined letters");
      Check (Order.Joined ([16#644#, 16#627#]) = [16#FEFB#, 0], "a ligature");
      Check (Order.Joined ([16#627#, 16#628#]) = [16#FE8D#, 16#FE8F#], "alef joins only the one before");
      Check (Order.Mirrored (Character'Pos ('(')) = Character'Pos (')'), "brackets");
      Check (Order.Breaks_Between (16#3042#, 16#3044#) and then not Order.Breaks_Between (16#3042#, 16#3002#)
             and then not Order.Breaks_Between (97, 98), "line breaks without blanks");
      Check (Order.Is_Mark (16#301#) and then not Order.Is_Mark (97) and then Order.Is_Hidden (16#200F#), "marks");
   end Shapes_And_Order;

   ------------------------------------------------------------------------------------------------------------
   --  M31-03: hostile input

   package Random_Numbers is new Ada.Numerics.Discrete_Random (Interfaces.Unsigned_32);

   --  Change a few bytes, and sometimes the length.
   function Damaged (Data : Byte_Array; Dice : in out Random_Numbers.Generator) return Byte_Array is
      use type Interfaces.Unsigned_32;

      function Up_To (Limit : Byte_Offset) return Byte_Offset is
        (Byte_Offset (Random_Numbers.Random (Dice) mod Interfaces.Unsigned_32 (Limit)));

      Result : Byte_Array := Data;
      Last   : Byte_Offset := Result'Last;
   begin
      for I in 0 .. Up_To (6) loop
         Result (Result'First + Up_To (Result'Length)) :=
           (case Up_To (4) is
               when 0 => 0, when 1 => 255, when 2 => 128, when others => Byte (Up_To (256)));
      end loop;
      if Up_To (5) = 0 then
         Last := Result'First + Up_To (Result'Length);
      end if;
      return Result (Result'First .. Last);
   end Damaged;

   procedure Hostile_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Dice   : Random_Numbers.Generator;
      Bounds : constant Videolib.Limits.Limit_Set := Videolib.Limits.Fuzz_Limits;
      Item   : Scripts.Script;
      Shown  : Pictures.Picture_Track;
      Status : Status_Code;
      Drawn  : Boolean;
      Names  : constant array (Positive range <>) of Unbounded_String :=
        [To_Unbounded_String ("timed_text.mp4"), To_Unbounded_String ("xml_text.mp4"),
         To_Unbounded_String ("captions.mov"), To_Unbounded_String ("dvb.ts"), To_Unbounded_String ("dvd.mkv"),
         To_Unbounded_String ("web_text.webm")];

      --  Draw what is left at a few times; nothing may be raised.
      procedure Draw (By : in out Drawing.Painter) is
         Image : Imagelib.Image := Grey (160, 90);
      begin
         for Time in 1 .. 8 loop
            By.Draw (Tick (Time) * 1_000 * Millisecond + 500 * Millisecond, Image, Drawn, Status);
            Check (Status in Ok | Over_Limit, "drawing " & Status'Image);
         end loop;
      end Draw;
   begin
      Random_Numbers.Reset (Dice, 31);
      declare
         By : Drawing.Painter;
      begin
         Give_Fonts (By);
         for Round in 1 .. 60 loop
            Scripts.Parse (Damaged (To_Bytes (Samples.Effects), Dice), Scripts.ASS, Item, Status, Bounds => Bounds);
            if Status = Ok then
               By.Use_Script (Item);
               Draw (By);
            end if;
            Scripts.Parse (Damaged (To_Bytes (Samples.Captions), Dice), Scripts.SCC, Item, Status, Bounds => Bounds);
            if Status = Ok then
               By.Use_Script (Item);
               Draw (By);
            end if;
            Pictures.Parse_SUP (Damaged (Samples.Blu_Ray, Dice), Shown, Status, Bounds => Bounds);
            if Status = Ok then
               By.Use_Pictures (Shown);
               Draw (By);
            end if;
            Pictures.Parse_VobSub
              (Damaged (To_Bytes (VobSub_Index), Dice), Damaged (Read_File (Folder & "dvd.sub"), Dice), Shown, Status,
               Bounds => Bounds);
            if Status = Ok then
               By.Use_Pictures (Shown);
               Draw (By);
            end if;
         end loop;
      end;
      --  Fonts with every kind of damage.
      Parse (Samples.Effects, Scripts.ASS, Item);
      for Round in 1 .. 150 loop
         declare
            By    : Drawing.Painter;
            Image : Imagelib.Image := Grey (160, 90);
         begin
            By.Add_Font (Damaged (Videolib_Fixtures.Fonts.Font, Dice), Status);
            Check (Status in Ok | Malformed, "a damaged font " & Status'Image);
            By.Use_Script (Item);
            By.Draw (1_500 * Millisecond, Image, Drawn, Status);
            Check (Status in Ok | Over_Limit, "drawing with a damaged font " & Status'Image);
         end;
      end loop;
      for Name of Names loop
         declare
            Data : constant Byte_Array := Read_File (Folder & To_String (Name));
         begin
            for Round in 1 .. 60 loop
               declare
                  By     : Drawing.Painter;
                  Reader : Videolib.Readers.Reader;
               begin
                  Videolib.Readers.Open_Memory
                    (Reader, Damaged (Data, Dice), (Require_Video => False, others => <>), Bounds, Status);
                  if Status = Ok then
                     By.Load_Track (Reader, 1, Status, Bounds => Bounds);
                  end if;
                  Videolib.Readers.Close (Reader);
                  if Status = Ok then
                     Give_Fonts (By);
                     Draw (By);
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Hostile_Files;

   procedure Bounded_Work (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Head   : constant String := Samples.Effects (1 .. Ada.Strings.Fixed.Index (Samples.Effects, "Dialogue:") - 1);
      By     : Drawing.Painter;
      Item   : Scripts.Script;
      Status : Status_Code;
      Drawn  : Boolean;
      Image  : Imagelib.Image := Grey (320, 180);

      procedure Try (Words : String; Count : Positive := 1) is
         Text : Unbounded_String := To_Unbounded_String (Head);
      begin
         for I in 1 .. Count loop
            Append (Text, "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,," & Words & ASCII.LF);
         end loop;
         Parse (To_String (Text), Scripts.ASS, Item);
         By.Use_Script (Item);
         Image := Grey (320, 180);
         By.Draw (1_500 * Millisecond, Image, Drawn, Status);
      end Try;

      Tangle : Unbounded_String := To_Unbounded_String ("{\p1\pos(0,0)\an7}m 0 0 l");
      use type Interfaces.Unsigned_32;
      Dice   : Random_Numbers.Generator;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   begin
      Give_Fonts (By);
      Try ("{\fs20000\bord5000\blur1000\shad20}WWWWWWWWWWWWWWWWWWWWWWW");
      Check (Status in Ok | Over_Limit, "huge letters " & Status'Image);
      Try ("{\frx90\fry90\frz1e30\fscx1e20\fax1e30\fsp-1e20\pos(1e30,-1e30)}extreme numbers");
      Check (Status in Ok | Over_Limit, "extreme numbers " & Status'Image);
      Random_Numbers.Reset (Dice, 7);
      for I in 1 .. 2_200 loop
         Append (Tangle, Image_Of (Random_Numbers.Random (Dice) mod 320) & (if I mod 2 = 0 then " 0" else " 180"));
      end loop;
      Try (To_String (Tangle), Count => 100);
      Check (Status = Over_Limit and then not Drawn and then Drawn_Box (Image) = Nothing,
             "a tangle of lines is given up, and the picture is as it was " & Status'Image);

      Bounds.Max_Font_Bytes := 5_000;
      Scripts.Load_File (Folder & "script.mkv", 1, Item, Status, Bounds => Bounds);
      Check_Status (Status, Over_Limit, "Max_Font_Bytes");
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Cues := 5;
      Scripts.Parse (To_Bytes (Samples.Effects), Scripts.ASS, Item, Status, Bounds => Bounds);
      Check_Status (Status, Over_Limit, "Max_Cues");
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Subtitle_Bytes := 1_000;
      Scripts.Parse (To_Bytes (Samples.Effects), Scripts.ASS, Item, Status, Bounds => Bounds);
      Check_Status (Status, Over_Limit, "Max_Subtitle_Bytes");
      Bounds := Videolib.Limits.Default_Limits;
      Bounds.Max_Picture_Subtitle_Bytes := 1_000;
      declare
         Shown : Pictures.Picture_Track;
      begin
         Pictures.Parse_SUP (Samples.Blu_Ray, Shown, Status, Bounds => Bounds);
         Check_Status (Status, Over_Limit, "Max_Picture_Subtitle_Bytes");
         Check (Pictures.Length (Shown) = 0, "nothing on failure");
      end;
   end Bounded_Work;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Script_Files'Access, "M31-01 ASS and SSA: styles, places, tags, karaoke, animation");
      Register_Routine (T, Tracks'Access, "M31-01 text tracks written by FFmpeg: ASS, 3GPP, WebVTT, TTML");
      Register_Routine (T, Caption_Files'Access, "M31-01 CEA-608 in SCC, QuickTime, H.264 and MPEG-2");
      Register_Routine (T, Markup_Files'Access, "M31-01 tags of SRT, settings of WebVTT, styles of TTML");
      Register_Routine (T, Picture_Tracks'Access, "M31-01 Blu-ray, DVD, VobSub and DVB: times and places");
      Register_Routine (T, Exact_Pictures'Access, "M31-02 coded pixels and palettes are exact");
      Register_Routine (T, Drawn_Text'Access, "M31-02 drawn text within a tolerance of libass");
      Register_Routine (T, Painter_Rules'Access, "M31-02 places, sizes, scaling, alpha, what is remembered");
      Register_Routine (T, Shapes_And_Order'Access, "M31-02 coverage of shapes, order and forms of letters");
      Register_Routine (T, In_Thumbnails'Access, "M31-02 subtitles in thumbnails, off by default");
      Register_Routine (T, In_Playback'Access, "M31-02 subtitles chosen in a player");
      Register_Routine (T, Hostile_Files'Access, "M31-03 damaged scripts, captions, pictures, tracks and fonts");
      Register_Routine (T, Bounded_Work'Access, "M31-03 hostile sizes and shapes are bounded; limits");
   end Register_Tests;

   overriding function Name (T : Test) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("M31 styled and picture subtitles");
   end Name;

end Videolib.Testing.Test_Styled;

with Ada.Containers.Vectors;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Subtitles.Pictures;
with Videolib.Subtitles.Scripts;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVI_Set;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;

package body Videolib.Testing.Test_Subtitles is

   use Videolib.Testing.Support;
   use Videolib.Subtitles;
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Playback.Playback_State;
   use type Videolib.Playback.Event_Kind;
   use type Ada.Real_Time.Time;
   use type Ada.Real_Time.Time_Span;
   use type Interfaces.Unsigned_64;
   use type Videolib.Playback.Execution_Mode;

   package PB renames Videolib.Playback;
   package Pictures renames Videolib.Subtitles.Pictures;
   package Scripts renames Videolib.Subtitles.Scripts;
   package Frames renames Videolib.Frames;
   package Readers renames Videolib.Readers;
   package TS renames Videolib.Timestamps;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M16 subtitles and audio packets"));

   Ms : constant := 1_000_000;
   LF : constant Character := ASCII.LF;
   CR : constant Character := ASCII.CR;

   type Mode_List is array (Positive range <>) of PB.Execution_Mode;
   Both_Modes : constant Mode_List := [PB.Synchronous, PB.Asynchronous];

   function Label (Mode : PB.Execution_Mode) return String is
     (if Mode = PB.Synchronous then "sync" else "async");

   function Bytes (S : String) return Byte_Array is
      Result : Byte_Array (1 .. S'Length);
   begin
      for I in S'Range loop
         Result (Byte_Offset (I - S'First + 1)) := Character'Pos (S (I));
      end loop;
      return Result;
   end Bytes;

   function Text (C : Cue) return String is (To_String (C.Text));

   --  A UTF-8 encoded code point (test oracle written independently of the library).
   function U (Code : Natural) return String is
     (if Code < 16#80# then [Character'Val (Code)]
      elsif Code < 16#800# then [Character'Val (16#C0# + Code / 64), Character'Val (16#80# + Code mod 64)]
      elsif Code < 16#1_0000# then
        [Character'Val (16#E0# + Code / 4096), Character'Val (16#80# + (Code / 64) mod 64),
         Character'Val (16#80# + Code mod 64)]
      else
        [Character'Val (16#F0# + Code / 262_144), Character'Val (16#80# + (Code / 4096) mod 64),
         Character'Val (16#80# + (Code / 64) mod 64), Character'Val (16#80# + Code mod 64)]);

   procedure Parse_Text
     (Source  : String;
      Format  : Text_Format;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits) is
   begin
      Parse (Bytes (Source), Format, Cues, Status, Options, Bounds);
   end Parse_Text;

   procedure Check_Cue
     (Cues : Cue_Track; Index : Positive; Start_Ms, Finish_Ms : Tick; Body_Text : String; Message : String) is
   begin
      if Index > Length (Cues) then
         Check (False, Message & ": missing cue" & Index'Image);
         return;
      end if;
      declare
         C : constant Cue := Element (Cues, Index);
      begin
         Check (C.Start = Start_Ms * Ms and then C.Finish = Finish_Ms * Ms,
                Message & ": times" & C.Start'Image & C.Finish'Image);
         Check (Text (C) = Body_Text, Message & ": text [" & Text (C) & "]");
      end;
   end Check_Cue;

   ------------------------------------------------------------------------------------------------------------
   --  The media fixture: video, Opus audio with its CodecPrivate, two text subtitle tracks, three unsupported
   --  subtitle tracks and a second video track.

   Opus_Head : constant Byte_Array :=
     [16#4F#, 16#70#, 16#75#, 16#73#, 16#48#, 16#65#, 16#61#, 16#64#, 1, 2, 16#38#, 1, 16#80#, 16#BB#, 0, 0, 0, 0,
      0];

   VTT_Header : constant String := "WEBVTT" & LF & LF & "STYLE" & LF & "::cue { color: red }" & LF;

   Video_Frames : constant := 10;
   Audio_Count  : constant := 20;

   function Audio_Bytes (K : Natural) return Byte_Array is
      Result : Byte_Array (1 .. 16);
   begin
      for I in Result'Range loop
         Result (I) := Byte ((K * 31 + Natural (I) * 7) mod 256);
      end loop;
      return Result;
   end Audio_Bytes;

   function Media_File (Extra_Subtitles : Boolean := True) return Byte_Array is
      use Videolib_Fixtures.Matroska;
      use Videolib_Fixtures.Matroska_Set;
      subtype Builder is Videolib_Fixtures.Builder;

      function Video_Entry (Number : Positive) return Builder is
        (Element (Track_Entry_Id,
                  UInt (Track_Number_Id, U64 (Number)) & UInt (Track_UID_Id, U64 (Number)) & UInt (Track_Type_Id, 1)
                  & Str (Codec_Id_Id, "V_UNCOMPRESSED") & UInt (Default_Duration_Id, 40 * Ms)
                  & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width) & UInt (Pixel_Height_Id, Raw_Height)
                             & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#]))));

      function Text_Entry (Number : Positive; Codec : String; Private_Data : String := "") return Builder is
        (Element (Track_Entry_Id,
                  UInt (Track_Number_Id, U64 (Number)) & UInt (Track_UID_Id, U64 (Number)) & UInt (Track_Type_Id, 17)
                  & Str (Codec_Id_Id, Codec) & Str (Language_Id, "eng")
                  & (if Private_Data'Length > 0 then Bin (Codec_Private_Id, Bytes (Private_Data))
                     else Videolib_Fixtures.Builder'(others => <>))));

      --  A WebVTT block with a BlockAdditional (settings LF identifier LF).
      function VTT_Group (Relative : Integer; Payload : String; Duration : U64; Addition : String) return Builder is
        (Element (Block_Group_Id,
                  Element (Block_Id, Block_Data (4, Relative, One (From (Payload))))
                  & UInt (Block_Duration_Id, Duration)
                  & Element (16#75A1#, Element (16#A6#, UInt (16#EE#, 1) & Bin (16#A5#, Bytes (Addition))))));

      Tracks : Builder :=
        Video_Entry (1)
        & Element (Track_Entry_Id,
                   UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                   & Str (Codec_Id_Id, "A_OPUS") & Bin (Codec_Private_Id, Opus_Head)
                   & Element (Audio_Id, Float_64 (Sampling_Id, 48_000.0) & UInt (Channels_Id, 2)))
        & Text_Entry (3, "S_TEXT/UTF8") & Text_Entry (4, "S_TEXT/WEBVTT", VTT_Header);
      C : Builder := UInt (Timestamp_Id, 0);
   begin
      if Extra_Subtitles then
         Tracks := Tracks & Text_Entry (5, "S_TEXT/ASS") & Text_Entry (6, "S_VOBSUB")
           & Text_Entry (7, "D_WEBVTT/SUBTITLES") & Video_Entry (8);
      end if;
      for K in 0 .. Audio_Count - 1 loop
         declare
            T : constant Natural := 20 * K;
         begin
            if T mod 40 = 0 then
               C := C & Simple (1, T, Raw_Picture (T / 40));
               if Extra_Subtitles then
                  C := C & Simple (8, T, Raw_Picture (T / 40 + 50));
               end if;
            end if;
            C := C & Group (2, T, From (Audio_Bytes (K)), Duration => 20);
            case T is
               when 0 =>
                  C := C & Group (3, 0, From ("Hello"), Duration => 100);
               when 40 =>
                  C := C & VTT_Group (40, "Cue &amp; <b>one</b>", 80, "align:start" & LF & "c1" & LF);
               when 60 =>
                  C := C & Group (3, 60, From ("World" & LF & "line two"), Duration => 120);
               when 200 =>
                  C := C & Group (3, 200, From ("<i>Third</i>"), Duration => 50);
               when 300 =>
                  C := C & Group (4, 300, From ("Plain"), Duration => 40);
                  if Extra_Subtitles then
                     C := C & Group (5, 300, From ("Dialogue: x"), Duration => 40)
                       & Group (6, 300, From (Byte_Array'[0, 1, 2]), Duration => 40)
                       & Group (7, 300, From ("c" & LF & LF & "old"), Duration => 40);
                  end if;
               when others =>
                  null;
            end case;
         end;
      end loop;
      return Videolib_Fixtures.To_Array
        (Wrap ("matroska", Basic_Info & Element (Tracks_Id, Tracks) & Element (Cluster_Id, C)));
   end Media_File;

   ------------------------------------------------------------------------------------------------------------
   --  M16-01

   procedure SRT_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cues   : Cue_Track;
      Status : Status_Code;
      BOM    : constant String := Character'Val (16#EF#) & Character'Val (16#BB#) & Character'Val (16#BF#);
   begin
      --  CR LF line ends, a byte order mark, a '.' separator, multi-line text, out-of-order and overlapping cues.
      Parse_Text (BOM & "1" & CR & LF & "00:00:02,500 --> 00:00:04,000" & CR & LF & "Second" & CR & LF & CR & LF
                  & "2" & CR & LF & "00:00:01.000 --> 00:00:03,000" & CR & LF & "First" & CR & LF & "two lines"
                  & CR & LF & CR & LF
                  & "3" & LF & "00:00:01,000 --> 00:00:01,500 X1:10 X2:20" & LF & "Same start" & LF, SRT, Cues,
                  Status);
      Check_Status (Status, Ok, "SRT");
      Check (Length (Cues) = 3, "three cues");
      Check_Cue (Cues, 1, 1_000, 3_000, "First" & LF & "two lines", "earliest start first");
      Check_Cue (Cues, 2, 1_000, 1_500, "Same start", "equal start: source order");
      Check_Cue (Cues, 3, 2_500, 4_000, "Second", "latest");
      Check (Element (Cues, 1).Sequence < Element (Cues, 2).Sequence, "stable order by Sequence");
      Check (To_String (Element (Cues, 2).Settings) = "X1:10 X2:20", "trailing text kept inert");
      Check (Source_Track (Cues) = No_Track, "no container track");
      --  Hours beyond two digits; a bare CR line end; a cue without a number.
      Parse_Text ("123:00:00,001 --> 123:00:01,000" & CR & "Late" & CR, SRT, Cues, Status);
      Check_Status (Status, Ok, "long hours");
      Check_Cue (Cues, 1, 123 * 3_600_000 + 1, 123 * 3_600_000 + 1_000, "Late", "long hours");
      --  SRT tags: stripped by default, kept or refused by policy; a lone '<' is text.
      Parse_Text ("1" & LF & "00:00:00,000 --> 00:00:01,000" & LF & "<i>a</i> < b <font color=""red"">c</font>"
                  & LF, SRT, Cues, Status);
      Check_Cue (Cues, 1, 0, 1_000, "a < b c", "SRT markup stripped");
      Check (Element (Cues, 1).Had_Markup, "markup recorded");
      Check (Videolib.Diagnostics.Contains
               (Videolib.Subtitles.Diagnostics (Cues), Videolib.Diagnostics.Subtitle_Markup_Removed),
             "removal diagnosed");
      Parse_Text ("1" & LF & "00:00:00,000 --> 00:00:01,000" & LF & "<i>a</i>" & LF, SRT, Cues, Status,
                  (Markup => Keep_Markup, others => <>));
      Check_Cue (Cues, 1, 0, 1_000, "<i>a</i>", "SRT markup kept");
      Parse_Text ("1" & LF & "00:00:00,000 --> 00:00:01,000" & LF & "<i>a</i>" & LF, SRT, Cues, Status,
                  (Markup => Reject_Markup, others => <>));
      Check_Status (Status, Unsupported_Feature, "SRT markup refused");
      Check (Length (Cues) = 0, "nothing on refusal");
      --  Parse_File reads exactly the named file.
      declare
         Path : constant String := Scratch_Path ("m16.srt");
         Same : Cue_Track;
      begin
         Write_File (Path, Bytes ("1" & LF & "00:00:00,000 --> 00:00:00,040" & LF & "File" & LF));
         Parse_File (Path, SRT, Same, Status);
         Check_Status (Status, Ok, "Parse_File");
         Check_Cue (Same, 1, 0, 40, "File", "Parse_File");
         Parse_File (Scratch_Path ("m16-missing.srt"), SRT, Same, Status);
         Check_Status (Status, Unreadable, "missing file");
      end;
   end SRT_Files;

   procedure WebVTT_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cues   : Cue_Track;
      Status : Status_Code;
      Source : constant String :=
        "WEBVTT - header text" & LF & "Kind: captions" & LF & LF
        & "STYLE" & LF & "::cue { color: lime }" & LF & LF
        & "NOTE a comment" & LF & "over lines" & LF & LF
        & "intro" & LF & "00:01.000 --> 00:02.500 align:start line:0" & LF
        & "<v Bob>Hi</v> &amp; <b>bold</b> &lt;3 &#x263A; &#9731; &copy; <00:01.500>later" & LF & LF
        & "00:00:03.000 --> 00:00:04.000" & LF & "Three" & LF
        & "00:00:05.000 --> 00:00:06.000" & LF & "Four, no blank line before" & LF & LF
        & "100:00:00.000 --> 100:00:00.001" & LF & "Hours" & LF;
   begin
      Parse_Text (Source, WebVTT, Cues, Status);
      Check_Status (Status, Ok, "WebVTT");
      Check (Length (Cues) = 4, "four cues:" & Length (Cues)'Image);
      Check_Cue (Cues, 1, 1_000, 2_500, "Hi & bold <3 " & U (16#263A#) & " " & U (16#2603#) & " &copy; later",
                 "tags removed, references decoded, unknown reference kept");
      Check (To_String (Element (Cues, 1).Identifier) = "intro", "identifier");
      Check (To_String (Element (Cues, 1).Settings) = "align:start line:0", "settings kept inert");
      Check_Cue (Cues, 2, 3_000, 4_000, "Three", "text ends at a timing line");
      Check_Cue (Cues, 3, 5_000, 6_000, "Four, no blank line before", "the timing line starts a cue");
      Check_Cue (Cues, 4, 360_000_000, 360_000_001, "Hours", "three-digit hours");
      Check (Styled (Cues), "STYLE noted, not applied");
      --  Kept markup is returned as written.
      Parse_Text (Source, WebVTT, Cues, Status, (Markup => Keep_Markup, others => <>));
      Check (Text (Element (Cues, 1)) =
               "<v Bob>Hi</v> &amp; <b>bold</b> &lt;3 &#x263A; &#9731; &copy; <00:01.500>later", "kept verbatim");
      --  Refusal covers tags, STYLE blocks and settings alike.
      Parse_Text (Source, WebVTT, Cues, Status, (Markup => Reject_Markup, others => <>));
      Check_Status (Status, Unsupported_Feature, "styled file refused");
      Parse_Text ("WEBVTT" & LF & LF & "00:00.000 --> 00:01.000 align:end" & LF & "x" & LF, WebVTT, Cues, Status,
                  (Markup => Reject_Markup, others => <>));
      Check_Status (Status, Unsupported_Feature, "settings refused");
      Parse_Text ("WEBVTT" & LF & LF & "00:00.000 --> 00:01.000" & LF & "plain" & LF, WebVTT, Cues, Status,
                  (Markup => Reject_Markup, others => <>));
      Check_Status (Status, Ok, "plain text passes Reject_Markup");
      --  The signature.
      Parse_Text ("WEBVTTX" & LF, WebVTT, Cues, Status);
      Check_Status (Status, Malformed, "bad signature");
      Parse_Text ("", WebVTT, Cues, Status);
      Check_Status (Status, Malformed, "empty file");
      Parse_Text ("WEBVTT", WebVTT, Cues, Status);
      Check (Status = Ok and then Length (Cues) = 0, "signature only");
   end WebVTT_Files;

   procedure Unicode_And_Inert (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cues   : Cue_Track;
      Status : Status_Code;
      Head   : constant String := "WEBVTT" & LF & LF & "00:00.000 --> 00:01.000" & LF;
   begin
      Parse_Text (Head & U (16#E6#) & U (16#20AC#) & U (16#1F600#) & " " & U (16#5B57#) & LF, WebVTT, Cues, Status);
      Check_Status (Status, Ok, "multi-byte text");
      Check (Text (Element (Cues, 1)) = U (16#E6#) & U (16#20AC#) & U (16#1F600#) & " " & U (16#5B57#),
             "UTF-8 kept exactly");
      Parse_Text (Head & "a" & Character'Val (0) & "b" & LF, WebVTT, Cues, Status);
      Check (Status = Ok and then Text (Element (Cues, 1)) = "a" & U (16#FFFD#) & "b", "NUL becomes U+FFFD");
      Parse_Text (Head & Character'Val (16#C0#) & Character'Val (16#80#) & LF, WebVTT, Cues, Status);
      Check_Status (Status, Malformed, "overlong form");
      Parse_Text (Head & Character'Val (16#ED#) & Character'Val (16#A0#) & Character'Val (16#80#) & LF, WebVTT, Cues,
                  Status);
      Check_Status (Status, Malformed, "surrogate");
      Parse_Text (Head & Character'Val (16#F4#) & Character'Val (16#90#) & Character'Val (16#80#)
                  & Character'Val (16#80#), WebVTT, Cues, Status);
      Check_Status (Status, Malformed, "beyond U+10FFFF");
      Parse_Text (Head & "x" & Character'Val (16#E2#) & Character'Val (16#82#), WebVTT, Cues, Status);
      Check_Status (Status, Malformed, "truncated sequence");
      Parse_Text ("1" & LF & "00:00:00,000 --> 00:00:01,000" & LF & Character'Val (16#FF#) & LF, SRT, Cues, Status);
      Check_Status (Status, Malformed, "SRT invalid byte");
      Check (Videolib.Diagnostics.Contains
               (Videolib.Subtitles.Diagnostics (Cues), Videolib.Diagnostics.Subtitle_Bad_Cue),
             "invalid UTF-8 diagnosed");
      --  Markup that names resources stays text: kept as written or removed, never followed.
      Parse_Text (Head & "<img src=""file:///etc/passwd""><a href=""http://example.invalid/x"">link</a>"
                  & "<script>alert(1)</script>" & LF, WebVTT, Cues, Status, (Markup => Keep_Markup, others => <>));
      Check (Status = Ok and then Text (Element (Cues, 1)) =
               "<img src=""file:///etc/passwd""><a href=""http://example.invalid/x"">link</a>"
               & "<script>alert(1)</script>", "resource markup kept as inert text");
      Parse_Text (Head & "<img src=""file:///etc/passwd""><a href=""http://example.invalid/x"">link</a>" & LF,
                  WebVTT, Cues, Status);
      Check (Status = Ok and then Text (Element (Cues, 1)) = "link", "resource markup removed");
   end Unicode_And_Inert;

   procedure Times_And_Bounds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cues   : Cue_Track;
      Status : Status_Code;
      type Case_Line is record
         Line : Unbounded_String;
      end record;
      Bad_VTT : constant array (Positive range <>) of Case_Line :=
        [(Line => To_Unbounded_String ("00:60.000 --> 01:00.000")),
         (Line => To_Unbounded_String ("00:00:60.000 --> 00:01:00.000")),
         (Line => To_Unbounded_String ("00:00:00.00 --> 00:00:01.000")),
         (Line => To_Unbounded_String ("0:00.000 --> 0:01.000")),
         (Line => To_Unbounded_String ("00:01.000-->00:02.000x")),
         (Line => To_Unbounded_String ("00:02.000 --> 00:01.000")),
         (Line => To_Unbounded_String ("00:01.000 --> 00:01.000")),
         (Line => To_Unbounded_String ("00:01.000 -> 00:02.000")),
         (Line => To_Unbounded_String ("99999999:00:00.000 --> 99999999:00:01.000"))];
      Bad_SRT : constant array (Positive range <>) of Case_Line :=
        [(Line => To_Unbounded_String ("00:00:01 --> 00:00:02,000")),
         (Line => To_Unbounded_String ("00:61:00,000 --> 00:62:00,000")),
         (Line => To_Unbounded_String ("00:00:02,000 --> 00:00:01,000")),
         (Line => To_Unbounded_String ("00:00:01,0000 --> 00:00:02,000"))];
   begin
      for B of Bad_VTT loop
         declare
            Line : constant String := To_String (B.Line);
         begin
            Parse_Text ("WEBVTT" & LF & LF & Line & LF & "x" & LF & LF & "00:05.000 --> 00:06.000" & LF & "good" & LF,
                        WebVTT, Cues, Status);
            Check_Status (Status, Malformed, "rejected: " & Line);
            Parse_Text ("WEBVTT" & LF & LF & Line & LF & "x" & LF & LF & "00:05.000 --> 00:06.000" & LF & "good" & LF,
                        WebVTT, Cues, Status, (Errors => Skip_Cue, others => <>));
            Check (Status = Ok and then Length (Cues) = 1 and then Skipped (Cues) = 1
                   and then Text (Element (Cues, 1)) = "good", "skipped: " & Line);
            Check (Videolib.Diagnostics.Contains
                     (Videolib.Subtitles.Diagnostics (Cues), Videolib.Diagnostics.Subtitle_Bad_Cue),
                   "diagnosed: " & Line);
         end;
      end loop;
      for B of Bad_SRT loop
         declare
            Line : constant String := To_String (B.Line);
         begin
            Parse_Text ("1" & LF & Line & LF & "x" & LF, SRT, Cues, Status);
            Check_Status (Status, Malformed, "SRT rejected: " & Line);
         end;
      end loop;
      Parse_Text ("hello" & LF & "world" & LF, SRT, Cues, Status, (Errors => Skip_Cue, others => <>));
      Check (Status = Ok and then Length (Cues) = 0 and then Skipped (Cues) = 1, "SRT block without timing");
      Parse_Text ("WEBVTT" & LF & LF & "just text" & LF, WebVTT, Cues, Status);
      Check_Status (Status, Malformed, "WebVTT block without timing");
      --  Length bounds.
      declare
         Long : constant String (1 .. 40) := [others => 'a'];
         Tight : constant Videolib.Limits.Limit_Set :=
           (Videolib.Limits.Default_Limits with delta Max_Cue_Bytes => 32, Max_Cues => 2, Max_Subtitle_Bytes => 200);
         Two  : constant String :=
           "WEBVTT" & LF & LF & "00:00.000 --> 00:01.000" & LF & "a" & LF & LF & "00:01.000 --> 00:02.000" & LF & "b"
           & LF;
      begin
         Parse_Text ("WEBVTT" & LF & LF & "00:00.000 --> 00:01.000" & LF & Long & LF, WebVTT, Cues, Status,
                     Bounds => Tight);
         Check_Status (Status, Over_Limit, "text longer than Max_Cue_Bytes");
         Parse_Text ("WEBVTT" & LF & LF & Long & LF & "00:00.000 --> 00:01.000" & LF & "x" & LF, WebVTT, Cues,
                     Status, Bounds => Tight);
         Check_Status (Status, Over_Limit, "identifier longer than Max_Cue_Bytes");
         Parse_Text (Two, WebVTT, Cues, Status, Bounds => Tight);
         Check (Status = Ok and then Length (Cues) = 2, "two cues within Max_Cues");
         Parse_Text (Two & LF & "00:02.000 --> 00:03.000" & LF & "c" & LF, WebVTT, Cues, Status, Bounds => Tight);
         Check_Status (Status, Over_Limit, "more than Max_Cues");
         Parse_Text (Two & [1 .. 200 => LF], WebVTT, Cues, Status, Bounds => Tight);
         Check_Status (Status, Over_Limit, "larger than Max_Subtitle_Bytes");
      end;
   end Times_And_Bounds;

   procedure Active_Lookup (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cues   : Cue_Track;
      Status : Status_Code;
      Change : Tick;
      Found  : Boolean;

      function Active_Text (At_Ms : Tick) return String is
         Result : Unbounded_String;
      begin
         for C of Active (Cues, At_Ms * Ms) loop
            Append (Result, Text (C) & ";");
         end loop;
         return To_String (Result);
      end Active_Text;
   begin
      --  A long cue overlapping later short ones; two cues with the same start.
      Parse_Text ("WEBVTT" & LF & LF
                  & "00:00.000 --> 00:10.000" & LF & "long" & LF & LF
                  & "00:01.000 --> 00:02.000" & LF & "a" & LF & LF
                  & "00:01.000 --> 00:01.500" & LF & "b" & LF & LF
                  & "00:03.000 --> 00:04.000" & LF & "c" & LF, WebVTT, Cues, Status);
      Check_Status (Status, Ok, "parse");
      Check (Active_Text (0) = "long;", "at 0");
      Check (Active_Text (1_000) = "long;a;b;", "start included, stable order");
      Check (Active_Text (1_500) = "long;a;", "end excluded");
      Check (Active_Text (2_999) = "long;", "between");
      Check (Active_Text (3_500) = "long;c;", "long cue still active");
      Check (Active_Text (10_000) = "", "after the end");
      Check (Active (Cues, -1).Is_Empty, "before the start");
      Next_Change (Cues, 0, Change, Found);
      Check (Found and then Change = 1_000 * Ms, "next change: a start");
      Next_Change (Cues, 1_200 * Ms, Change, Found);
      Check (Found and then Change = 1_500 * Ms, "next change: an end");
      Next_Change (Cues, 4_000 * Ms, Change, Found);
      Check (Found and then Change = 10_000 * Ms, "next change: the long end");
      Next_Change (Cues, 10_000 * Ms, Change, Found);
      Check (not Found, "no more changes");
      Check (Active (Empty, 0).Is_Empty, "empty track");
   end Active_Lookup;

   ------------------------------------------------------------------------------------------------------------
   --  M16-02

   procedure Matroska_Tracks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Media_File;
      Cues   : Cue_Track;
      Status : Status_Code;
      R      : Readers.Reader;
   begin
      Load_Memory (Data, 3, Cues, Status);
      Check_Status (Status, Ok, "S_TEXT/UTF8");
      Check (Length (Cues) = 3 and then Source_Track (Cues) = 3 and then Language (Cues) = "eng", "UTF-8 track");
      Check_Cue (Cues, 1, 0, 100, "Hello", "block time and BlockDuration");
      Check_Cue (Cues, 2, 60, 180, "World" & LF & "line two", "overlapping cue");
      Check_Cue (Cues, 3, 200, 250, "Third", "markup stripped");
      Load_Memory (Data, 4, Cues, Status, (Markup => Keep_Markup, others => <>));
      Check_Status (Status, Ok, "S_TEXT/WEBVTT");
      Check (Length (Cues) = 2 and then Styled (Cues), "WebVTT track, STYLE in CodecPrivate");
      Check_Cue (Cues, 1, 40, 120, "Cue &amp; <b>one</b>", "WebVTT payload kept");
      Check (To_String (Element (Cues, 1).Settings) = "align:start"
             and then To_String (Element (Cues, 1).Identifier) = "c1", "settings and identifier from BlockAdditional");
      Check_Cue (Cues, 2, 300, 340, "Plain", "block without BlockAdditional");
      Check (To_String (Element (Cues, 2).Settings) = "" and then To_String (Element (Cues, 2).Identifier) = "",
             "absent BlockAdditional: no settings or identifier");
      Load_Memory (Data, 4, Cues, Status);
      Check_Cue (Cues, 1, 40, 120, "Cue & one", "WebVTT references decoded");
      Load_Memory (Data, 4, Cues, Status, (Markup => Reject_Markup, others => <>));
      Check_Status (Status, Unsupported_Feature, "styled WebVTT track refused");
      --  Styled text gives its words; pictures have none.
      for Id in Track_Id range 5 .. 7 loop
         Load_Memory (Data, Id, Cues, Status);
         Check_Status (Status, (if Id = 6 then Unsupported_Codec else Ok), "subtitle track" & Id'Image);
      end loop;
      Load_Memory (Data, 1, Cues, Status);
      Check_Status (Status, Invalid_Argument, "a video track");
      Load_Memory (Data, 99, Cues, Status);
      Check_Status (Status, Invalid_Argument, "no such track");
      Readers.Open_Memory (R, Data, Readers.Default_Options, Videolib.Limits.Default_Limits, Status);
      declare
         Info  : constant Videolib.Metadata.Media_Info := Readers.Inspect (R);
         Found : Boolean;
      begin
         for Id in Track_Id range 5 .. 7 loop
            declare
               Track : constant Videolib.Tracks.Track_Info := Videolib.Metadata.Find_Track (Info, Id, Found);
            begin
               Check (Found and then Track.Kind = Videolib.Tracks.Subtitle_Track and then Track.Support = Ok,
                      "supported:" & Id'Image);
            end;
         end loop;
         Check (Videolib.Metadata.Find_Track (Info, 3, Found).Subtitle.Text
                and then Videolib.Metadata.Find_Track (Info, 5, Found).Subtitle.Styled, "descriptors");
      end;
      Readers.Close (R);
      --  A block without BlockDuration has no end time.
      declare
         use Videolib_Fixtures.Matroska;
         use Videolib_Fixtures.Matroska_Set;
         Text_Entry  : constant Videolib_Fixtures.Builder :=
           Element (Track_Entry_Id, UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1)
                                    & UInt (Track_Type_Id, 17) & Str (Codec_Id_Id, "S_TEXT/UTF8"));
         Video_Entry : constant Videolib_Fixtures.Builder :=
           Element (Track_Entry_Id, UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2)
                                    & UInt (Track_Type_Id, 1) & Str (Codec_Id_Id, "V_VP8")
                                    & Element (Video_Id, UInt (Pixel_Width_Id, 16) & UInt (Pixel_Height_Id, 16)));
         Text_Only   : constant Byte_Array := Videolib_Fixtures.To_Array
           (Wrap ("matroska", Basic_Info & Element (Tracks_Id, Text_Entry)
                  & Element (Cluster_Id, UInt (Timestamp_Id, 0) & Group (1, 10, From ("y"), Duration => 5))));
         No_Duration : constant Byte_Array := Videolib_Fixtures.To_Array
           (Wrap ("matroska", Basic_Info & Element (Tracks_Id, Text_Entry & Video_Entry)
                  & Element (Cluster_Id, UInt (Timestamp_Id, 0) & Simple (1, 0, From ("x"))
                             & Group (1, 10, From ("y"), Duration => 5))));
      begin
         Load_Memory (No_Duration, 1, Cues, Status);
         Check_Status (Status, Malformed, "block without duration refused");
         Load_Memory (No_Duration, 1, Cues, Status, (Errors => Skip_Cue, others => <>));
         Check (Status = Ok and then Length (Cues) = 1 and then Skipped (Cues) = 1, "block without duration skipped");
         Check_Cue (Cues, 1, 10, 15, "y", "the timed block");
         Load_Memory (Text_Only, 1, Cues, Status);
         Check (Status = Ok and then Length (Cues) = 1, "the cues of a file with text only");
         Readers.Open_Memory (R, Text_Only, Readers.Default_Options, Videolib.Limits.Default_Limits, Status);
         Check_Status (Status, Unsupported_Codec, "such a file does not open as a video");
      end;
   end Matroska_Tracks;

   --  In asynchronous mode, wait in real time until the worker has queued a frame (or gave up after 0.5 s).
   procedure Wait_Worker (S : PB.Session) is
      use Ada.Real_Time;
      Limit : constant Time := Clock + Milliseconds (500);
   begin
      if PB.Has_Worker (S) then
         while PB.Buffer_Depth (S) = 0 and then Clock < Limit loop
            delay 0.000_2;
         end loop;
      end if;
   end Wait_Worker;

   type Change is record
      Clock : Tick;
      Cues  : Unbounded_String;
      Gen   : Generation_Number;
   end record;

   package Change_Vectors is new Ada.Containers.Vectors (Positive, Change);

   function Cue_Image (S : PB.Session) return String is
      Result : Unbounded_String;
   begin
      for C of PB.Active_Cues (S) loop
         Append (Result, Text (C) & ";");
      end loop;
      return To_String (Result);
   end Cue_Image;

   --  Poll each millisecond up to Until_Ms, recording every Cue_Change event with the active set.
   procedure Follow
     (S        : in out PB.Session;
      C        : in out PB.Manual_Clock;
      Until_Ms : Tick;
      Changes  : in out Change_Vectors.Vector)
   is
      F  : Frames.Frame;
      St : Status_Code;
      E  : PB.Event;
   begin
      while C.Now <= Until_Ms * Ms loop
         Wait_Worker (S);
         PB.Poll (S, F, St);
         loop
            PB.Next_Event (S, E, St);
            exit when St /= Ok;
            if E.Kind = PB.Cue_Change then
               Changes.Append (Change'(Clock => C.Now / Ms, Cues => To_Unbounded_String (Cue_Image (S)),
                                       Gen => Generation_Number (E.Count)));
            end if;
         end loop;
         C.Advance (Ms);
      end loop;
   end Follow;

   function Changes_Image (Changes : Change_Vectors.Vector) return String is
      Result : Unbounded_String;
   begin
      for X of Changes loop
         Append (Result, X.Clock'Image & ":" & To_String (X.Cues));
      end loop;
      return To_String (Result);
   end Changes_Image;

   procedure Cue_State (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Media_File;
      UTF8   : Cue_Track;
      VTT    : Cue_Track;
      Status : Status_Code;
   begin
      Load_Memory (Data, 3, UTF8, Status);
      Load_Memory (Data, 4, VTT, Status);
      for Mode of Both_Modes loop
         declare
            S       : PB.Session;
            C       : aliased PB.Manual_Clock;
            Changes : Change_Vectors.Vector;
            F       : Frames.Frame;
            Tag     : constant String := Label (Mode);
            Gen     : Generation_Number;
         begin
            PB.Open_Memory (S, Data, Status, (PB.Default_Options with delta Mode => Mode),
                            Time => C'Unchecked_Access);
            Check_Status (Status, Ok, Tag & ": open");
            PB.Set_Subtitles (S, UTF8, Status);
            Check_Status (Status, Ok, Tag & ": attach");
            Wait_Worker (S);
            PB.Play (S, Status);
            Follow (S, C, 300, Changes);
            --  The changes happen exactly at the cue boundaries of the media timeline.
            --  The first one is the attachment's (Hello is active at 0 ms already).
            Check (Changes_Image (Changes) = " 0:Hello; 60:Hello;World" & LF & "line two; 100:World" & LF
                   & "line two; 180: 200:Third; 250:", Tag & ": changes" & Changes_Image (Changes));
            --  Seek: a new cue generation with the active set at the new position.
            Gen := PB.Cue_Generation (S);
            PB.Seek (S, 70 * Ms, Readers.Exact_At_Or_After, F, Status);
            Check_Status (Status, Ok, Tag & ": seek");
            Check (PB.Cue_Generation (S) > Gen, Tag & ": seek starts a cue generation");
            Check (Cue_Image (S) = "Hello;World" & LF & "line two;", Tag & ": active at 80 ms: " & Cue_Image (S));
            --  The subtitle track changes: generation and set follow.
            Gen := PB.Cue_Generation (S);
            PB.Set_Subtitles (S, VTT, Status);
            Check (PB.Cue_Generation (S) > Gen and then Cue_Image (S) = "Cue & one;", Tag & ": track change");
            --  The video track changes: the cues are re-evaluated at the position.
            Gen := PB.Cue_Generation (S);
            PB.Select_Video (S, 8, Status);
            Check_Status (Status, Ok, Tag & ": video track change");
            Check (PB.Cue_Generation (S) > Gen and then Cue_Image (S) = "Cue & one;", Tag & ": after video change");
            --  A clock discontinuity re-evaluates too.
            Gen := PB.Cue_Generation (S);
            C.Set (C.Now - 50 * Ms);
            Wait_Worker (S);
            PB.Poll (S, F, Status);
            Check (PB.Cue_Generation (S) > Gen, Tag & ": discontinuity starts a cue generation");
            PB.Clear_Subtitles (S);
            Check (PB.Active_Cues (S).Is_Empty, Tag & ": detached");
            PB.Close (S);
         end;
      end loop;
   end Cue_State;

   procedure Next_Due_Cues (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Media_File (Extra_Subtitles => False);
      Cues   : Cue_Track;
      Status : Status_Code;
      S      : PB.Session;
      C      : aliased PB.Manual_Clock;
      F      : Frames.Frame;
   begin
      Parse_Text ("WEBVTT" & LF & LF & "00:00.010 --> 00:00.015" & LF & "flash" & LF, WebVTT, Cues, Status);
      PB.Open_Memory (S, Data, Status, Time => C'Unchecked_Access);
      PB.Set_Subtitles (S, Cues, Status);
      PB.Play (S, Status);
      PB.Poll (S, F, Status);
      Check_Status (Status, Ok, "first frame");
      PB.Poll (S, F, Status);
      Check (Status = Would_Block and then PB.Next_Due (S).Known and then PB.Next_Due (S).Value = 10 * Ms,
             "Next_Due names the cue start before the next frame");
      C.Set (10 * Ms);
      PB.Poll (S, F, Status);
      Check (Cue_Image (S) = "flash;" and then PB.Next_Due (S).Value = 15 * Ms, "then its end");
      PB.Close (S);
   end Next_Due_Cues;

   ------------------------------------------------------------------------------------------------------------
   --  M16-03

   type Audio_Packet is record
      PTS      : Tick;
      Duration : Tick;
      Payload  : Unbounded_String;
   end record;

   package Audio_Vectors is new Ada.Containers.Vectors (Positive, Audio_Packet);

   function Image (P : Videolib.Packets.Packet) return Audio_Packet is
      Info    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
      Start   : TS.Timestamp;
      Length  : TS.Timestamp;
      S       : Status_Code;
      Payload : Unbounded_String;
   begin
      TS.Rescale (Info.PTS, Info.Time_Base, TS.Nanoseconds, Start, S);
      TS.Rescale (Info.Duration, Info.Time_Base, TS.Nanoseconds, Length, S);
      for B of Videolib.Packets.Payload (P) loop
         Append (Payload, Character'Val (B));
      end loop;
      return (PTS => (if Start.Known then Start.Value else -1), Duration => (if Length.Known then Length.Value else -1),
              Payload => Payload);
   end Image;

   --  The audio track's packets read directly.
   function Reference (Data : Byte_Array; Track : Track_Id) return Audio_Vectors.Vector is
      R       : Readers.Reader;
      P       : Videolib.Packets.Packet;
      S       : Status_Code;
      Options : Readers.Reader_Options := Readers.Default_Options;
      Result  : Audio_Vectors.Vector;
   begin
      Options.Tracks.Append (Track);
      Readers.Open_Memory (R, Data, Options, Videolib.Limits.Default_Limits, S);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Result.Append (Image (P));
      end loop;
      Readers.Close (R);
      return Result;
   end Reference;

   function Audio_Track_Of (Data : Byte_Array) return Track_Id is
      R      : Readers.Reader;
      S      : Status_Code;
      Result : Track_Id := No_Track;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Videolib.Limits.Default_Limits, S);
      for T of Readers.Inspect (R).Tracks loop
         if T.Kind = Videolib.Tracks.Audio_Track and then Result = No_Track then
            Result := T.Id;
         end if;
      end loop;
      Readers.Close (R);
      return Result;
   end Audio_Track_Of;

   --  Play to the end on a manual clock, taking every audio packet; with Take_Audio False until a Need_Output.
   procedure Play_Out
     (S          : in out PB.Session;
      C          : in out PB.Manual_Clock;
      Audio      : in out Audio_Vectors.Vector;
      Frames_Out : out Natural;
      Blocked    : out Natural;
      Hold       : Boolean := False)
   is
      Holding : Boolean := Hold;
      F   : Frames.Frame;
      St  : Status_Code;
      P   : Videolib.Packets.Packet;
      G   : Generation_Number;
      E   : PB.Event;
      Got : Status_Code;
   begin
      Frames_Out := 0;
      Blocked := 0;
      for Step in 1 .. 20_000 loop
         Wait_Worker (S);
         PB.Poll (S, F, St);
         if St = Ok then
            Frames_Out := Frames_Out + 1;
         elsif St = Need_Output then
            Blocked := Blocked + 1;
            Holding := False;
         end if;
         loop
            PB.Next_Event (S, E, Got);
            exit when Got /= Ok;
         end loop;
         Got := Would_Block;
         while not Holding loop
            PB.Next_Audio (S, P, G, Got);
            exit when Got /= Ok;
            Audio.Append (Image (P));
         end loop;
         exit when St = End_Of_Stream and then Got = End_Of_Stream;
         if St /= Need_Output then
            C.Advance (Ms);
         end if;
      end loop;
   end Play_Out;

   procedure Audio_Delivery (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Mkv  : constant Byte_Array := Media_File (Extra_Subtitles => False);
      Avi  : constant Byte_Array := Videolib_Fixtures.AVI_Set.MJPEG_With_Audio;
      Expected_Frames : Natural := 0;
   begin
      for Which in 1 .. 2 loop
         declare
            Data  : constant Byte_Array := (if Which = 1 then Mkv else Avi);
            Track : constant Track_Id := Audio_Track_Of (Data);
            Want  : constant Audio_Vectors.Vector := Reference (Data, Track);
            Name  : constant String := (if Which = 1 then "matroska" else "avi");
         begin
            Check (Track /= No_Track and then not Want.Is_Empty, Name & ": audio track");
            Expected_Frames := 0;
            for Mode of Both_Modes loop
               for Queue in 1 .. 2 loop
                  declare
                     S       : PB.Session;
                     C       : aliased PB.Manual_Clock;
                     Status  : Status_Code;
                     Got     : Audio_Vectors.Vector;
                     Shown   : Natural;
                     Blocked : Natural;
                     Tag     : constant String :=
                       Name & " " & Label (Mode) & (if Queue = 1 then " default queue" else " queue of 2");
                     Bounds  : constant Videolib.Limits.Limit_Set :=
                       (if Queue = 1 then Videolib.Limits.Default_Limits
                        else (Videolib.Limits.Default_Limits with delta Max_Packet_Queue => 2));
                  begin
                     PB.Open_Memory (S, Data, Status, (PB.Default_Options with delta Mode => Mode, Audio => Track),
                                     Bounds, C'Unchecked_Access);
                     Check_Status (Status, Ok, Tag & ": open");
                     Check (PB.Delivered_Audio (S) = Track, Tag & ": delivered track");
                     declare
                        Found : Boolean;
                        Info  : constant Videolib.Tracks.Track_Info :=
                          Videolib.Metadata.Find_Track (PB.Media (S), Track, Found);
                     begin
                        Check (Found and then Info.Kind = Videolib.Tracks.Audio_Track, Tag & ": descriptor");
                        if Which = 1 then
                           Check (Natural (Info.Codec_Private.Length) = Opus_Head'Length
                                  and then Info.Audio.Sample_Rate = 48_000 and then Info.Audio.Channels = 2,
                                  Tag & ": codec configuration and layout");
                        end if;
                     end;
                     PB.Play (S, Status);
                     --  With the small queue the consumer first takes nothing: video production must stop.
                     Play_Out (S, C, Got, Shown, Blocked, Hold => Queue = 2);
                     Check (PB.State (S) = PB.Ended, Tag & ": ended");
                     Check (Natural (Got.Length) = Natural (Want.Length), Tag & ": packet count" & Got.Length'Image
                            & Want.Length'Image);
                     for K in 1 .. Natural'Min (Natural (Got.Length), Natural (Want.Length)) loop
                        Check (Got (K) = Want (K), Tag & ": packet" & K'Image & " exact times and payload");
                     end loop;
                     if Queue = 2 then
                        Check (Blocked > 0, Tag & ": a full audio queue stops video production (Need_Output)");
                        Check (Shown = Expected_Frames, Tag & ": every frame after the wait");
                     else
                        Expected_Frames := Shown;
                     end if;
                     PB.Close (S);
                  end;
               end loop;
            end loop;
         end;
      end loop;
   end Audio_Delivery;

   procedure Audio_Generations (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Media_File (Extra_Subtitles => False);
   begin
      for Mode of Both_Modes loop
         declare
            S      : PB.Session;
            C      : aliased PB.Manual_Clock;
            Status : Status_Code;
            Events : PB.Event;
            F      : Frames.Frame;
            P      : Videolib.Packets.Packet;
            G      : Generation_Number;
            Before : Generation_Number;
            Tag    : constant String := Label (Mode);
            Kinds  : Unbounded_String;

            procedure Drain_Events is
               St : Status_Code;
            begin
               loop
                  PB.Next_Event (S, Events, St);
                  exit when St /= Ok;
                  if Events.Kind in PB.Audio_Flush | PB.Audio_Timing then
                     Append (Kinds, (if Events.Kind = PB.Audio_Flush then "F" else "T")
                             & Natural_64'Image (Events.Count));
                  end if;
               end loop;
            end Drain_Events;
         begin
            PB.Open_Memory (S, Data, Status,
                            (PB.Default_Options with delta Mode => Mode, Audio => 2,
                             Audio_Clock => PB.Audio_Master_Fallback),
                            Time => C'Unchecked_Access);
            PB.Play (S, Status);
            PB.Pause (S, Status);
            PB.Play (S, Status);
            PB.Set_Rate (S, 2, 1, Status);
            PB.Set_Rate (S, 2, 1, Status);
            Drain_Events;
            Check (To_String (Kinds) = "T 1T 2T 3T 4", Tag & ": timing generations " & To_String (Kinds));
            Kinds := Null_Unbounded_String;
            Wait_Worker (S);
            PB.Poll (S, F, Status);
            Before := PB.Audio_Generation (S);
            PB.Seek (S, 200 * Ms, Readers.Exact_At_Or_After, F, Status);
            Check_Status (Status, Ok, Tag & ": seek");
            Drain_Events;
            Check (To_String (Kinds) = "F" & Generation_Number'Image (Before + 1), Tag & ": flush on seek "
                   & To_String (Kinds));
            --  A report for the old generation is refused; the new one is accepted.
            PB.Report_Audio_Clock (S, Before, 200 * Ms, Status);
            Check_Status (Status, Invalid_Argument, Tag & ": stale generation");
            PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 200 * Ms, Status);
            Check_Status (Status, Ok, Tag & ": current generation");
            Check (PB.Audio_Master (S), Tag & ": the consumer drives the clock");
            --  Nothing from before the seek: the first packet is the one at 200 ms (180 ms ends at 200).
            for Tries in 1 .. 2_000 loop
               PB.Next_Audio (S, P, G, Status);
               exit when Status /= Would_Block;
               Wait_Worker (S);
               PB.Poll (S, F, Status);
               C.Advance (Ms);
               PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 200 * Ms + C.Now, Status);
               Drain_Events;
            end loop;
            Check (not Videolib.Packets.Is_Null (P) and then Image (P).PTS = 200 * Ms
                   and then G = PB.Audio_Generation (S), Tag & ": first packet after the seek");
            --  Stop flushes again.
            PB.Stop (S, Status);
            Drain_Events;
            Check (Ada.Strings.Unbounded.Index (Kinds, "F") > 0, Tag & ": flush on stop");
            PB.Close (S);
         end;
      end loop;
   end Audio_Generations;

   procedure Audio_Clock (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Media_File (Extra_Subtitles => False);

      procedure Open
        (S : in out PB.Session; C : in out PB.Manual_Clock; Policy : PB.Audio_Clock_Policy;
         Mode : PB.Execution_Mode)
      is
         Status : Status_Code;
      begin
         PB.Open_Memory (S, Data, Status,
                         (PB.Default_Options with delta Mode => Mode, Audio => 2, Audio_Clock => Policy,
                          Audio_Stall => 100 * Ms, Ahead_Frames => 8),
                         Bounds => (Videolib.Limits.Default_Limits with delta Max_Events => 4_096),
                         Time => C'Unchecked_Access);
         Check_Status (Status, Ok, "open");
      end Open;

      --  Take audio and events, then poll once.
      procedure Turn (S : in out PB.Session; F : out Frames.Frame; St : out Status_Code; Lost : in out Boolean;
                      Discontinuity : in out Boolean) is
         P : Videolib.Packets.Packet;
         G : Generation_Number;
         E : PB.Event;
         X : Status_Code;
      begin
         loop
            PB.Next_Audio (S, P, G, X);
            exit when X /= Ok;
         end loop;
         Wait_Worker (S);
         PB.Poll (S, F, St);
         loop
            PB.Next_Event (S, E, X);
            exit when X /= Ok;
            Lost := Lost or else E.Kind = PB.Audio_Clock_Lost;
            Discontinuity := Discontinuity or else E.Kind = PB.Clock_Discontinuity;
         end loop;
      end Turn;
   begin
      for Mode of Both_Modes loop
         declare
            Tag : constant String := Label (Mode);
         begin
            --  Drift: the consumer's position runs at half the clock's speed; every frame follows it exactly.
            declare
               S      : PB.Session;
               C      : aliased PB.Manual_Clock;
               F      : Frames.Frame;
               St     : Status_Code;
               Lost   : Boolean := False;
               Jump   : Boolean := False;
               Shown  : Natural := 0;
            begin
               Open (S, C, PB.Audio_Master_Pause, Mode);
               PB.Play (S, St);
               while C.Now <= 800 * Ms loop
                  PB.Report_Audio_Clock (S, PB.Audio_Generation (S), C.Now / 2, St);
                  Check_Status (St, Ok, Tag & ": report");
                  Turn (S, F, St, Lost, Jump);
                  if St = Ok then
                     Check (Videolib.Seeking.Frame_Time (F).Value * 2 = C.Now,
                            Tag & ": frame at twice its time:" & Tick'Image (C.Now / Ms));
                     Shown := Shown + 1;
                  end if;
                  C.Advance (Ms);
               end loop;
               Check (Shown = Video_Frames and then not Lost and then not Jump, Tag & ": drifted playback");
               PB.Close (S);
            end;
            --  A report going back is a discontinuity.
            declare
               S    : PB.Session;
               C    : aliased PB.Manual_Clock;
               F    : Frames.Frame;
               St   : Status_Code;
               Lost : Boolean := False;
               Jump : Boolean := False;
            begin
               Open (S, C, PB.Audio_Master_Pause, Mode);
               PB.Play (S, St);
               PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 100 * Ms, St);
               Turn (S, F, St, Lost, Jump);
               Check (not Jump, Tag & ": no discontinuity yet");
               PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 50 * Ms, St);
               Turn (S, F, St, Lost, Jump);
               Check (Jump, Tag & ": backwards report");
               PB.Close (S);
            end;
            --  Stall with Audio_Master_Pause: the presentation holds until the next report.
            declare
               S     : PB.Session;
               C     : aliased PB.Manual_Clock;
               F     : Frames.Frame;
               St    : Status_Code;
               Lost  : Boolean := False;
               Jump  : Boolean := False;
               Times : Unbounded_String;
            begin
               Open (S, C, PB.Audio_Master_Pause, Mode);
               PB.Play (S, St);
               while C.Now <= 450 * Ms loop
                  if C.Now <= 50 * Ms then
                     PB.Report_Audio_Clock (S, PB.Audio_Generation (S), C.Now, St);
                  elsif C.Now >= 300 * Ms then
                     PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 51 * Ms + (C.Now - 300 * Ms), St);
                  end if;
                  Turn (S, F, St, Lost, Jump);
                  if St = Ok then
                     Append (Times, Tick'Image (C.Now / Ms));
                  end if;
                  if C.Now = 200 * Ms then
                     Check (PB.State (S) = PB.Buffering, Tag & ": held while stalled");
                  end if;
                  C.Advance (Ms);
               end loop;
               --  The timeline runs on from the last report until the stall is noticed after 100 ms (151 ms);
               --  then it holds until the reports resume at 300 ms from 51 ms: 160 ms is due 109 ms later.
               Check (To_String (Times) = " 0 40 80 120 409 449", Tag & ": stall and resume:" & To_String (Times));
               Check (not Lost, Tag & ": no fallback with Audio_Master_Pause");
               PB.Close (S);
            end;
            --  Stall with Audio_Master_Fallback: the session's clock continues the timeline.
            declare
               S     : PB.Session;
               C     : aliased PB.Manual_Clock;
               F     : Frames.Frame;
               St    : Status_Code;
               Lost  : Boolean := False;
               Jump  : Boolean := False;
               Times : Unbounded_String;
            begin
               Open (S, C, PB.Audio_Master_Fallback, Mode);
               PB.Play (S, St);
               while C.Now <= 200 * Ms loop
                  if C.Now <= 50 * Ms then
                     PB.Report_Audio_Clock (S, PB.Audio_Generation (S), C.Now, St);
                  end if;
                  Turn (S, F, St, Lost, Jump);
                  if St = Ok then
                     Append (Times, Tick'Image (C.Now / Ms));
                  end if;
                  C.Advance (Ms);
               end loop;
               Check (To_String (Times) = " 0 40 80 120 160 200", Tag & ": fallback timeline:" & To_String (Times));
               Check (Lost and then not PB.Audio_Master (S), Tag & ": Audio_Clock_Lost");
               PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 210 * Ms, St);
               Check (St = Ok and then PB.Audio_Master (S), Tag & ": a later report takes over again");
               PB.Close (S);
            end;
            --  Video_Clock: reports are refused, the session's clock rules.
            declare
               S  : PB.Session;
               C  : aliased PB.Manual_Clock;
               St : Status_Code;
            begin
               Open (S, C, PB.Video_Clock, Mode);
               PB.Report_Audio_Clock (S, PB.Audio_Generation (S), 0, St);
               Check_Status (St, Invalid_State, Tag & ": Video_Clock refuses reports");
               PB.Close (S);
            end;
         end;
      end loop;
   end Audio_Clock;

   ------------------------------------------------------------------------------------------------------------
   --  M16-04

   procedure Video_Only_Default (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Media_File (Extra_Subtitles => False);
      S      : PB.Session;
      C      : aliased PB.Manual_Clock;
      Status : Status_Code;
      E      : PB.Event;
      P      : Videolib.Packets.Packet;
      G      : Generation_Number;
      Seen   : Boolean := False;
      F      : Frames.Frame;
   begin
      PB.Open_Memory (S, Data, Status, Time => C'Unchecked_Access);
      Check_Status (Status, Ok, "open");
      loop
         PB.Next_Event (S, E, Status);
         exit when Status /= Ok;
         Seen := Seen or else (E.Kind = PB.Audio_Not_Decoded and then E.Track = 2);
      end loop;
      Check (Seen and then PB.Audio_Not_Decoded (S), "audio reported, not decoded");
      Check (PB.Delivered_Audio (S) = No_Track, "video only by default");
      PB.Next_Audio (S, P, G, Status);
      Check_Status (Status, Invalid_State, "no audio delivered by default");
      PB.Select_Audio (S, 1, Status);
      Check_Status (Status, Invalid_Argument, "a video track is not audio");
      PB.Select_Audio (S, 3, Status);
      Check_Status (Status, Invalid_Argument, "a subtitle track is not audio");
      --  Selecting audio later continues at the presented frame.
      PB.Play (S, Status);
      PB.Poll (S, F, Status);
      C.Set (40 * Ms);
      PB.Poll (S, F, Status);
      PB.Select_Audio (S, 2, Status);
      Check_Status (Status, Ok, "select audio while playing");
      Check (PB.State (S) = PB.Playing and then PB.Position (S).Value = 40 * Ms, "position kept");
      for K in 1 .. 100 loop
         PB.Next_Audio (S, P, G, Status);
         exit when Status = Ok;
         C.Advance (Ms);
         PB.Poll (S, F, Status);
      end loop;
      Check (not Videolib.Packets.Is_Null (P) and then Image (P).PTS = 40 * Ms, "audio from the presented frame");
      PB.Select_Audio (S, No_Track, Status);
      Check (Status = Ok and then PB.Delivered_Audio (S) = No_Track, "back to video only");
      PB.Close (S);
      --  The packet boundary stays: audio is decoded only on request (Videolib.Audio, Next_Audio_Samples; M22,
      --  owner decision 2026-12-26), and only for the bindings its samples verify.
      Check (Videolib.Capabilities.Feature_Support (Videolib.Capabilities.Audio_Packets)
             = Videolib.Capabilities.Verified, "audio packets advertised");
      for Codec in Videolib.Audio_Codec loop
         Check (not Videolib.Capabilities.Is_Supported (Videolib.Matroska, Codec)
                or else Codec in Videolib.PCM_Audio | Videolib.FLAC | Videolib.Opus | Videolib.AAC
                                | Videolib.AC3 | Videolib.EAC3 | Videolib.ALAC
                                | Videolib.MP3 | Videolib.MP2 | Videolib.MP1 | Videolib.ADPCM | Videolib.DTS
                                | Videolib.TTA | Videolib.WavPack | Videolib.Speex | Videolib.AMR_NB
                                | Videolib.AMR_WB | Videolib.TrueHD | Videolib.MLP | Videolib.WMA
                                | Videolib.WMA_Pro | Videolib.WMA_Lossless | Videolib.WMA_Voice,
                "only the verified audio bindings are claimed: " & Codec'Image);
      end loop;
      PB.Open_Memory (S, Data, Status, (PB.Default_Options with delta Audio => 3));
      Check_Status (Status, Invalid_Argument, "Audio option names a subtitle track");
   end Video_Only_Default;

   ------------------------------------------------------------------------------------------------------------
   --  M31-03: files made to cost time or memory

   procedure Costly_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item   : Scripts.Script;
      Status : Status_Code;
      Start  : Ada.Real_Time.Time;

      procedure Check_In_Time (What : String) is
      begin
         Check (Ada.Real_Time.Clock - Start < Ada.Real_Time.Seconds (30), What & " takes too long");
      end Check_In_Time;

      --  A document with some styles and a body.
      function Document (Styles, Content : String) return Byte_Array is
        (Bytes ("<tt xmlns=""http://www.w3.org/ns/ttml"" xmlns:tts=""http://www.w3.org/ns/ttml#styling"""
                & " xml:lang=""en""><head><styling>" & Styles & "</styling></head><body><div>" & Content
                & "</div></body></tt>"));

      Names : String (1 .. 120) := [others => ' '];
   begin
      --  Styles that name themselves and each other many times.
      for I in Names'Range loop
         if I mod 2 = 1 then
            Names (I) := (if I mod 4 = 1 then 'a' else 'b');
         end if;
      end loop;
      Start := Ada.Real_Time.Clock;
      Scripts.Parse
        (Document ("<style xml:id=""a"" style=""" & Names & """/><style xml:id=""b"" style=""" & Names & """/>",
                   "<p begin=""1s"" end=""2s"" style=""a"">x</p>"), Scripts.TTML, Item, Status);
      Check_Status (Status, Over_Limit, "styles that name themselves");
      Check_In_Time ("styles that name themselves");
      Scripts.Parse
        (Document ("<style xml:id=""a"" tts:color=""red""/><style xml:id=""b"" style=""a""/>",
                   "<p begin=""1s"" end=""2s"" style=""b"">x</p>"), Scripts.TTML, Item, Status);
      Check_Status (Status, Ok, "styles that name each other once");
      --  Times inside each other that add up to more than there is, and marks that stand for nothing.
      Scripts.Parse
        (Document ("", "<div begin=""2000000h""><div begin=""2000000h""><p begin=""2000000h"" dur=""2000000h"">x</p>"
                   & "</div></div><p begin=""1s"" end=""2s"">a&#;b &#x; &amp;</p>"), Scripts.TTML, Item, Status);
      Check (Status in Ok | Malformed | Over_Limit, "endless times: " & Status'Image);
      --  Many marks without an end.
      declare
         Marks : constant String (1 .. 400_000) := [others => '&'];
      begin
         Start := Ada.Real_Time.Clock;
         Scripts.Parse (Document ("", "<p begin=""1s"" end=""2s"">" & Marks & "</p>"), Scripts.TTML, Item, Status);
         Check (Status in Ok | Malformed | Over_Limit, "marks without an end: " & Status'Image);
         Check_In_Time ("marks without an end");
      end;
      --  A script larger than the stack.
      declare
         type Bytes_Access is access Byte_Array;
         procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);
         Head : constant Byte_Array := Bytes ("[Script Info]" & LF);
         Data : Bytes_Access := new Byte_Array'(1 .. 12_000_000 => Character'Pos (';'));
      begin
         Data (1 .. Head'Length) := Head;
         for I in 1 .. Data'Length / 1_000 - 1 loop
            Data (Byte_Offset (I) * 1_000) := Character'Pos (LF);
         end loop;
         Scripts.Parse (Data.all, Scripts.ASS, Item, Status);
         Check (Status in Ok | Malformed, "a script of 12 MB: " & Status'Image);
         Free (Data);
      end;
      --  An index whose lines all lead to the same long run of packets of another language.
      declare
         Size   : constant := 2_000;
         Packs  : constant := 500;
         Data   : Byte_Array (1 .. Size * Packs) := [others => 0];
         Index  : Unbounded_String := To_Unbounded_String
           ("size: 320x180" & LF & "palette: 000000, 0000ff, 00ff00, ff0000, ffff00, ff00ff, 00ffff, ffffff, 808000,"
            & " 8080ff, 800080, 80ff80, 008080, ff8080, 555555, aaaaaa" & LF & "id: en, index: 0" & LF);
         Pack   : Byte_Offset := 1;
         Track  : Pictures.Picture_Track;
      begin
         for K in 1 .. Packs loop
            --  1994 bytes follow the length.
            Data (Pack .. Pack + 9) := [0, 0, 1, 16#BD#, 7, 202, 16#81#, 0, 0, 16#21#];
            Pack := Pack + Size;
         end loop;
         for K in 1 .. 20_000 loop
            Append (Index, "timestamp: 00:00:01:000, filepos: 000000000" & LF);
         end loop;
         Start := Ada.Real_Time.Clock;
         Pictures.Parse_VobSub (Bytes (To_String (Index)), Data, Track, Status);
         Check_Status (Status, Over_Limit, "an index that reads everything again and again");
         Check_In_Time ("an index that reads everything again and again");
      end;
   end Costly_Files;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Costly_Files'Access, "M31-03 subtitles made to cost time or memory are bounded");
      Register_Routine (T, SRT_Files'Access, "M16-01 SRT: order, overlap, line ends, markup policy, file");
      Register_Routine (T, WebVTT_Files'Access, "M16-01 WebVTT: header, blocks, identifiers, settings, markup");
      Register_Routine (T, Unicode_And_Inert'Access, "M16-01 Unicode, invalid UTF-8, inert resource markup");
      Register_Routine (T, Times_And_Bounds'Access, "M16-01 invalid times and length bounds");
      Register_Routine (T, Active_Lookup'Access, "M16-01 active cues and next change in overlap order");
      Register_Routine (T, Matroska_Tracks'Access, "M16-02 Matroska text tracks; pictures have no cues");
      Register_Routine (T, Cue_State'Access, "M16-02 active cues at seek, track change and discontinuity");
      Register_Routine (T, Next_Due_Cues'Access, "M16-02 cue boundaries are scheduled like frames");
      Register_Routine (T, Audio_Delivery'Access, "M16-03 audio packets exact, with backpressure, both modes");
      Register_Routine (T, Audio_Generations'Access, "M16-03 flush and timing generations at seek and commands");
      Register_Routine (T, Audio_Clock'Access, "M16-03 fake audio clock: drift, discontinuity, stall, fallback");
      Register_Routine (T, Video_Only_Default'Access, "M16-04 video-only default, audio reported, no decoder");
   end Register_Tests;

end Videolib.Testing.Test_Subtitles;

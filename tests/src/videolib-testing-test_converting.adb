with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Strings.Unbounded;
with Audiolib.Buffers;
with Videolib.Audio;
with Videolib.Capabilities;
with Videolib.Converting;
with Videolib.Copying;
with Videolib.Decoders;
with Videolib.Encoders;
with Videolib.Filters;
with Videolib.Frames;
with Videolib.Internal.Muxing;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Network_Media;
with Videolib.Testing.Support;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Writers;
with Videolib_Fixtures;

package body Videolib.Testing.Test_Converting is

   use Ada.Strings.Unbounded;
   use Videolib.Converting;
   use Videolib.Testing.Support;
   use Videolib.Timestamps;
   use type Ada.Containers.Count_Type;
   use type Byte_Array;
   use type Byte_Offset;
   use type Videolib.Tracks.Track_Kind;

   type Container_List is array (Positive range <>) of Container_Kind;
   type Codec_List is array (Positive range <>) of Codec_Id;

   package Tick_Vectors is new Ada.Containers.Vectors (Positive, Tick);

   Milli  : constant Tick := 1_000_000;
   Second : constant Tick := 1_000 * Milli;

   Bounds : constant Videolib.Limits.Limit_Set :=
     (Videolib.Limits.Default_Limits with delta Max_Work_Units => 2 ** 44);

   --  The codec for pictures that this build has.
   Usual : constant Codec_Id := (if Build_Options.Patented then AVC else VP8);

   --  The codecs for WebM that this build has.
   Web_Video : constant Codec_Id := (if Build_Options.Patented then VP9 else VP8);
   Web_Sound : constant Codec_Id := (if Build_Options.Patented then Opus else Vorbis);

   --  Whether this build encodes and decodes a codec.
   function Here (Codec : Codec_Id) return Boolean is
     (Build_Options.Patented or else not Videolib.Capabilities.Is_Patented_Format (Codec));

   -----------------
   --  The films  --
   -----------------

   Rate : constant := 48_000;

   --  A film: 25 pictures and 48000 samples a second. The first picture of each second is white, the others are dark,
   --  and with it a tone of 40 ms begins.
   --  @field Sound_From The sound before it is missing.
   --  @field Hole_From Between it and Hole_To sound is missing.
   --  @field Extras With a title, tags, chapters, subtitles and an attached file.
   type Film_Kind is record
      Seconds    : Positive := 3;
      Width      : Positive := 64;
      Height     : Positive := 48;
      Pictures   : Boolean := True;
      Sound      : Boolean := True;
      Sound_From : Tick := 0;
      Hole_From  : Tick := 0;
      Hole_To    : Tick := 0;
      Extras     : Boolean := False;
   end record;

   --  A track of raw pictures.
   function Raw_Track (Width, Height : Positive) return Videolib.Tracks.Track_Info is
      Source  : Videolib_Fixtures.Builder;
      Input   : aliased Videolib.Sources.Source;
      Reader  : Videolib.Readers.Reader;
      Decoder : Videolib.Decoders.Decoder;
      Encoder : Videolib.Encoders.Encoder;
      Packet  : Videolib.Packets.Packet;
      Frame   : Videolib.Frames.Frame;
      Status  : Status_Code;
      W : constant String := Width'Image;
      H : constant String := Height'Image;
   begin
      Videolib_Fixtures.Text
        (Source, "YUV4MPEG2 W" & W (2 .. W'Last) & " H" & H (2 .. H'Last) & " F25:1 Ip A1:1 C420jpeg" & ASCII.LF
         & "FRAME" & ASCII.LF);
      Videolib_Fixtures.Bytes
        (Source, [1 .. Byte_Offset (Width * Height + 2 * ((Width + 1) / 2) * ((Height + 1) / 2)) => 16]);
      Videolib.Sources.Open_Memory (Input, Videolib_Fixtures.To_Array (Source), Bounds, Status);
      Check_Status (Status, Ok, "a picture");
      Videolib.Readers.Open (Reader, Input, Videolib.Readers.Default_Options, Bounds, Status);
      Check_Status (Status, Ok, "a picture's file");
      Videolib.Decoders.Configure
        (Decoder, Videolib.Readers.Inspect (Reader).Tracks.First_Element, Y4M, Bounds, Status);
      Check_Status (Status, Ok, "a picture's decoder");
      Videolib.Readers.Next_Packet (Reader, Packet, Status);
      Videolib.Decoders.Submit (Decoder, Packet, Status);
      Videolib.Decoders.Receive (Decoder, Frame, Status);
      Check_Status (Status, Ok, "a picture, decoded");
      Videolib.Encoders.Configure
        (Encoder, Frame.Info, (Codec => Raw_Video, Rate_Known => True, Frame_Rate => (25, 1), others => <>), Bounds,
         Status);
      Check_Status (Status, Ok, "a raw track");
      return Videolib.Encoders.Track (Encoder);
   end Raw_Track;

   procedure Make_Film (Target : not null access Videolib.Outputs.Output; Film : Film_Kind) is
      Luma    : constant Byte_Offset := Byte_Offset (Film.Width * Film.Height);
      Chroma  : constant Byte_Offset := Byte_Offset (2 * ((Film.Width + 1) / 2) * ((Film.Height + 1) / 2));
      Dark    : Byte_Array (1 .. Luma + Chroma) := [others => 128];
      White   : Byte_Array (1 .. Luma + Chroma) := [others => 128];
      Writer  : Videolib.Writers.Writer;
      About   : Videolib.Writers.Writer_Options;
      Sound   : Videolib.Tracks.Track_Info;
      Words   : Videolib.Tracks.Track_Info;
      Image, Tone, Text : Track_Id := No_Track;
      Status  : Status_Code;

      procedure Put (Track : Track_Id; Data : Byte_Array; Start, Lasts : Tick) is
         Packet : Videolib.Packets.Packet;
      begin
         Videolib.Packets.Create
           (Packet,
            (Track => Track, PTS => At_Tick (Start), DTS => At_Tick (Start), Duration => At_Tick (Lasts),
             Keyframe => True, Random_Access => True, others => <>),
            Data, 2 ** 24, Status);
         Check_Status (Status, Ok, "a packet of the film");
         Videolib.Writers.Write (Writer, Packet, Status);
         Check_Status (Status, Ok, "a packet of the film, written");
      end Put;

      function To_Bytes (Value : String) return Byte_Array is
         Result : Videolib_Fixtures.Builder;
      begin
         Videolib_Fixtures.Text (Result, Value);
         return Videolib_Fixtures.To_Array (Result);
      end To_Bytes;

      --  40 ms of two channels: a tone that turns 1200 times a second, or silence.
      function Part (Loud : Boolean) return Byte_Array is
         Result : Byte_Array (1 .. 4 * Rate / 25) := [others => 0];
         Value  : Integer;
      begin
         if Loud then
            for N in 0 .. Rate / 25 - 1 loop
               --  A rounded triangle: no harder to code than a tone.
               Value := N mod 40;
               Value := (if Value < 20 then Value * (20 - Value) * 120 else -((Value - 20) * (40 - Value) * 120));
               Value := Value mod 65_536;
               for C in 0 .. 1 loop
                  Result (Byte_Offset (4 * N + 2 * C + 1)) := Byte (Value mod 256);
                  Result (Byte_Offset (4 * N + 2 * C + 2)) := Byte (Value / 256);
               end loop;
            end loop;
         end if;
         return Result;
      end Part;

      Row   : constant Byte_Offset := Byte_Offset (Film.Width);
      Beep  : constant Byte_Array := Part (True);
      Quiet : constant Byte_Array := Part (False);
      Now   : Tick;
   begin
      White (1 .. Luma) := [others => 235];
      for Y in 0 .. Film.Height - 1 loop
         for X in 0 .. Film.Width - 1 loop
            Dark (Byte_Offset (Y * Film.Width + X + 1)) := Byte (30 + X / 2 + Y / 2);
         end loop;
      end loop;
      if Film.Extras then
         About.Title := To_Unbounded_String ("Flash");
         About.Tags.Append
           (Videolib.Metadata.Tag'(No_Track, To_Unbounded_String ("ARTIST"), To_Unbounded_String ("Nobody")));
         About.Tags.Append
           (Videolib.Metadata.Tag'(1, To_Unbounded_String ("BPS"), To_Unbounded_String ("12345")));
         About.Tags.Append
           (Videolib.Metadata.Tag'(1, To_Unbounded_String ("MOOD"), To_Unbounded_String ("Bright")));
         About.Chapters.Append
           (Videolib.Metadata.Chapter'(At_Tick (0), At_Tick (Second), To_Unbounded_String ("One")));
         About.Chapters.Append
           (Videolib.Metadata.Chapter'(At_Tick (Second), At_Tick (3 * Second), To_Unbounded_String ("Two")));
         declare
            File : Videolib.Writers.Attached_File;
         begin
            File.Name := To_Unbounded_String ("note.txt");
            File.Media_Type := To_Unbounded_String ("text/plain");
            File.Data.Append (65);
            About.Files.Append (File);
         end;
      end if;
      Videolib.Writers.Open (Writer, Target, Matroska, Status, About);
      Check_Status (Status, Ok, "the film's writer");
      if Film.Pictures then
         Videolib.Writers.Add_Track (Writer, Raw_Track (Film.Width, Film.Height), Image, Status);
         Check_Status (Status, Ok, "the film's pictures");
      end if;
      if Film.Sound then
         Sound.Kind := Videolib.Tracks.Audio_Track;
         Sound.Codec := PCM_Audio;
         Sound.Codec_Tag := To_Unbounded_String ("A_PCM/INT/LIT");
         Sound.Language := To_Unbounded_String ("dan");
         Sound.Audio :=
           (Rate_Known => True, Sample_Rate => Rate, Channels_Known => True, Channels => 2, Bits_Known => True,
            Bits_Per_Sample => 16, others => <>);
         Videolib.Writers.Add_Track (Writer, Sound, Tone, Status);
         Check_Status (Status, Ok, "the film's sound");
      end if;
      if Film.Extras then
         Words.Kind := Videolib.Tracks.Subtitle_Track;
         Words.Codec := Text_UTF8;
         Words.Codec_Tag := To_Unbounded_String ("S_TEXT/UTF8");
         Words.Subtitle.Text := True;
         Videolib.Writers.Add_Track (Writer, Words, Text, Status);
         Check_Status (Status, Ok, "the film's subtitles");
         Put (Text, To_Bytes ("first"), 200 * Milli, 500 * Milli);
      end if;
      for K in 0 .. 25 * Film.Seconds - 1 loop
         Now := Tick (K) * 40 * Milli;
         if Film.Pictures then
            --  A bar that moves, so that no picture is like the one before.
            Dark (1 .. Row) := [others => 30];
            Dark (Byte_Offset (K mod Film.Width) + 1) := 120;
            Put (Image, (if K mod 25 = 0 then White else Dark), Now, 40 * Milli);
         end if;
         if Film.Sound and then Now >= Film.Sound_From
           and then not (Now >= Film.Hole_From and then Now < Film.Hole_To)
         then
            Put (Tone, (if K mod 25 = 0 then Beep else Quiet), Now, 40 * Milli);
         end if;
         if Film.Extras and then K = 30 then
            Put (Text, To_Bytes ("second"), Now, 1_200 * Milli);
         end if;
      end loop;
      Videolib.Writers.Finish (Writer, Status);
      Check_Status (Status, Ok, "the film");
   end Make_Film;

   function Film_Bytes (Film : Film_Kind) return Byte_Array is
      Target : aliased Videolib.Outputs.Output;
      Status : Status_Code;
   begin
      Videolib.Outputs.Open_Memory (Target, Status);
      Check_Status (Status, Ok, "memory for a film");
      Make_Film (Target'Access, Film);
      return Videolib.Outputs.Contents (Target);
   end Film_Bytes;

   -------------------
   --  Looking on  --
   -------------------

   --  What a film shows.
   --  @field Flashes When a white picture follows a dark one, or begins the film.
   --  @field Beeps When a tone begins after silence.
   --  @field Picture_End When the last picture ends.
   --  @field Sound_Start When the first sample is heard.
   --  @field Sound_End When the last one was.
   type View is record
      Media       : Videolib.Metadata.Media_Info;
      Pictures    : Natural := 0;
      Width       : Natural := 0;
      Height      : Natural := 0;
      Flashes     : Tick_Vectors.Vector;
      Beeps       : Tick_Vectors.Vector;
      Picture_End : Tick := 0;
      Sound_Start : Tick := -1;
      Sound_End   : Tick := 0;
      Texts       : Tick_Vectors.Vector;
   end record;

   function Look (Data : Byte_Array; What : String) return View is
      Input   : aliased Videolib.Sources.Source;
      Reader  : Videolib.Readers.Reader;
      Choice  : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
      Decoder : Videolib.Decoders.Decoder;
      Sound   : Videolib.Audio.Audio_Decoder;
      Packet  : Videolib.Packets.Packet;
      Samples : Audiolib.Buffers.Buffer;
      Picture_Track, Sound_Track : Track_Id := No_Track;
      Status  : Status_Code;
      Result  : View;
      Bright  : Boolean := False;
      Start   : Tick;
      Loud_At : Tick := -Second;

      procedure Take_Pictures is
         Frame : Videolib.Frames.Frame;
         Now   : Tick;
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Frame, Status);
            exit when Status /= Ok;
            Now := Videolib.Internal.Muxing.Nanoseconds (Frame.Info.PTS.Value, Frame.Info.Time_Base);
            Result.Pictures := Result.Pictures + 1;
            Result.Width := Frame.Info.Visible_Width;
            Result.Height := Frame.Info.Visible_Height;
            if Frame.Info.Duration.Known then
               Result.Picture_End :=
                 Now + Videolib.Internal.Muxing.Nanoseconds (Frame.Info.Duration.Value, Frame.Info.Time_Base);
            end if;
            if Frame.Sample (1, Result.Width / 2, Result.Height / 2) > 150 then
               if not Bright then
                  Result.Flashes.Append (Now);
               end if;
               Bright := True;
            else
               Bright := False;
            end if;
         end loop;
         Check (Status in Need_Input | End_Of_Stream, What & ": pictures: " & Status'Image);
      end Take_Pictures;

      procedure Take_Sound is
         Now : Tick;
      begin
         if Samples.Frames > 0 then
            if Result.Sound_Start < 0 then
               Result.Sound_Start := Start;
            else
               Check (abs (Start - Result.Sound_End) <= 2 * Milli, What & ": sound without gaps at" & Start'Image);
            end if;
            for N in 0 .. Samples.Frames - 1 loop
               if abs Samples.Normalised_Sample (1, N) > 0.1 then
                  Now := Start + Tick (N) * Second / Tick (Sound.Description.Sample_Rate);
                  if Now - Loud_At > 300 * Milli then
                     Result.Beeps.Append (Now);
                  end if;
                  Loud_At := Now;
               end if;
            end loop;
            Result.Sound_End := Start + Tick (Samples.Frames) * Second / Tick (Sound.Description.Sample_Rate);
         end if;
      end Take_Sound;
   begin
      Videolib.Sources.Open_Memory (Input, Data, Bounds, Status);
      Check_Status (Status, Ok, What & ": bytes");
      Choice.Require_Video := False;
      Choice.Include_Audio := True;
      Choice.Include_Subtitles := True;
      Videolib.Readers.Open (Reader, Input, Choice, Bounds, Status);
      Check_Status (Status, Ok, What & ": opened again");
      Result.Media := Videolib.Readers.Inspect (Reader);
      for T of Result.Media.Tracks loop
         if T.Kind = Videolib.Tracks.Video_Track then
            Picture_Track := T.Id;
            Videolib.Decoders.Configure (Decoder, T, Result.Media.Container, Bounds, Status);
            Check_Status (Status, Ok, What & ": decoder");
         elsif T.Kind = Videolib.Tracks.Audio_Track then
            Sound_Track := T.Id;
            Sound.Configure (T, Status);
            Check_Status (Status, Ok, What & ": sound decoder");
         end if;
      end loop;
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         exit when Status = End_Of_Stream;
         Check_Status (Status, Ok, What & ": packets");
         if Packet.Info.Track = Picture_Track then
            loop
               Videolib.Decoders.Submit (Decoder, Packet, Status);
               exit when Status /= Need_Output;
               Take_Pictures;
            end loop;
            Check_Status (Status, Ok, What & ": a picture");
            Take_Pictures;
         elsif Packet.Info.Track = Sound_Track then
            Sound.Decode (Packet, Samples, Start, Status);
            Check_Status (Status, Ok, What & ": a packet of sound");
            Take_Sound;
         else
            Result.Texts.Append (Videolib.Internal.Muxing.Nanoseconds (Packet.Info.PTS.Value, Packet.Info.Time_Base));
         end if;
      end loop;
      if Picture_Track /= No_Track then
         Videolib.Decoders.Drain (Decoder, Status);
         Take_Pictures;
      end if;
      return Result;
   end Look;

   --  Convert a film in memory, and look at it.
   function Converted
     (Source    : Byte_Array;
      Container : Container_Kind;
      Options   : Convert_Options;
      Report    : out Convert_Report;
      What      : String;
      Want      : Status_Code := Ok) return Byte_Array
   is
      Input  : aliased Videolib.Sources.Source;
      Target : aliased Videolib.Outputs.Output;
      Status : Status_Code;
   begin
      Videolib.Sources.Open_Memory (Input, Source, Bounds, Status);
      Check_Status (Status, Ok, What & ": source");
      Videolib.Outputs.Open_Memory (Target, Status);
      Convert (Input, Target'Access, Container, Report, Status, Options);
      Check_Status (Status, Want, What);
      Check (not Videolib.Outputs.Is_Open (Target), What & ": the target is closed");
      return Videolib.Outputs.Contents (Target);
   end Converted;

   --  Flashes and beeps that come every second from First on.
   procedure Check_Marks
     (Got : Tick_Vectors.Vector; First : Tick; Count : Natural; Slack : Tick; What : String) is
   begin
      Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Count), What & ": how many");
      for K in 1 .. Count loop
         Check (abs (Got (K) - (First + Tick (K - 1) * Second)) <= Slack,
                What & ": number" & K'Image & " comes at" & Tick'Image (Got (K)));
      end loop;
   end Check_Marks;

   --  How exact the time of a picture is: MPEG-TS counts 90000 to the second, FLV and Matroska may count 1000.
   Exactly_There : constant Tick := Milli;

   function Fast (Video : Codec_Id := Unknown_Codec; Sound : Codec_Id := Unknown_Codec) return Convert_Options is
      Result : Convert_Options;
   begin
      Result.Bounds := Bounds;
      Result.Video.Codec := Video;
      Result.Video.Effort := Videolib.Encoders.Fast;
      if Sound /= Unknown_Codec then
         Result.Sound := Encode_Sound;
         Result.Sound_Codec := Sound;
      end if;
      return Result;
   end Fast;

   -----------------
   --  The tests  --
   -----------------

   procedure Every_Container (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film : constant Byte_Array := Film_Bytes ((others => <>));

      procedure Try (Container : Container_Kind; Video, Sound : Codec_Id) is
         What   : constant String := Container'Image & " " & Video'Image & " " & Sound'Image;
         Report : Convert_Report;
         Seen   : View;
         --  MPEG-TS has a lead of its own; AVI has no times, and shows the pictures as much later as the sound of the
         --  encoder begins before the film's, in whole pictures.
         Origin : Tick;
      begin
         if not Here (Video) or else not Here (Sound) then
            return;
         end if;
         Seen := Look (Converted (Film, Container, Fast (Video, Sound), Report, What), What);
         Check (Report.Pictures = 75 and then Report.Pictures_Left_Out = 0 and then Report.Damaged_Sound = 0
                and then Report.Packets > 75 and then Report.Peak_Memory > 0, What & ": the report");
         Check (Seen.Media.Container = Container, What & ": the container");
         Check (Seen.Pictures = 75 and then Seen.Width = 64 and then Seen.Height = 48, What & ": the pictures");
         Origin :=
           (if Container = MPEG_TS or else (Container = AVI and then Sound = AAC) then Seen.Flashes.First_Element
            else 0);
         Check_Marks (Seen.Flashes, Origin, 3, Exactly_There, What & ": flashes");
         Check_Marks (Seen.Beeps, Origin, 3, (if Container = AVI then 12 else 4) * Milli, What & ": beeps");
         Check (Seen.Media.Tracks (1).Codec = Video and then Seen.Media.Tracks (2).Codec = Sound, What & ": codecs");
         Check (Report.Tracks.Length = 2
                and then (for all R of Report.Tracks => R.Encoded and then R.Reason = Ok and then R.Number /= No_Track)
                and then Report.Tracks (1).Became = Video and then Report.Tracks (2).Became = Sound,
                What & ": the report of the tracks");
         Check (abs (Report.Length.Value - 3 * Second) <= 45 * Milli, What & ": length" & Report.Length.Value'Image);
         if Container not in MPEG_TS | AVI then
            --  These tell where the sound ends, to the sample; Matroska counts milliseconds.
            Check (abs (Seen.Sound_End - 3 * Second) <= 2 * Milli, What & ": sound ends at" & Seen.Sound_End'Image);
         end if;
      end Try;
   begin
      Try (MP4, AVC, AAC);
      Try (MP4, VP9, Opus);
      Try (MP4, AVC, FLAC);
      Try (MP4, VP9, ALAC);
      Try (QuickTime, AVC, AAC);
      Try (QuickTime, MJPEG, PCM_Audio);
      Try (Matroska, FFV1, FLAC);
      Try (Matroska, VP8, Vorbis);
      Try (Matroska, AVC, AAC);
      Try (Matroska, Raw_Video, ALAC);
      Try (WebM, VP9, Opus);
      Try (WebM, VP8, Vorbis);
      Try (MPEG_TS, AVC, AAC);
      Try (AVI, MJPEG, PCM_Audio);
      Try (AVI, AVC, AAC);
   end Every_Container;

   --  Containers of pictures alone.
   procedure Pictures_Alone (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film : constant Byte_Array := Film_Bytes ((others => <>));
   begin
      for Container of Container_List'[IVF, Y4M, GIF] loop
         declare
            Report : Convert_Report;
            Seen   : constant View :=
              Look (Converted (Film, Container, Fast, Report, Container'Image), Container'Image);
         begin
            Check_Equal (Long_Long_Integer (Seen.Pictures), 75, Container'Image & ": pictures");
            Check_Marks (Seen.Flashes, 0, 3, Exactly_There, Container'Image & ": flashes");
            Check (Seen.Media.Tracks.Length = 1 and then Report.Tracks (2).Reason = Unsupported_Feature
                   and then Report.Tracks (2).Number = No_Track, Container'Image & ": without sound");
         end;
      end loop;
   end Pictures_Alone;

   procedure Usual_Codecs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film : constant Byte_Array := Film_Bytes ((Seconds => 1, others => <>));

      procedure Try (Container : Container_Kind; Video, Sound : Codec_Id; Encoded : Boolean := True) is
         Report  : Convert_Report;
         Options : Convert_Options := Fast;
      begin
         Options.Sound := (if Encoded then Encode_Sound else Copy_Or_Encode);
         Check (Converted (Film, Container, Options, Report, Container'Image)'Length > 0
                and then Report.Tracks (1).Became = Video and then Report.Tracks (2).Became = Sound
                and then Report.Tracks (2).Encoded = Encoded, Container'Image & ": the usual codecs");
      end Try;
   begin
      Try (MP4, Usual, (if Build_Options.Patented then AAC else FLAC));
      Try (MP4, Usual, PCM_Audio, Encoded => False);
      Try (Matroska, Usual, Web_Sound);
      Try (Matroska, Usual, PCM_Audio, Encoded => False);
      Try (QuickTime, (if Build_Options.Patented then AVC else MJPEG), PCM_Audio, Encoded => False);
      Try (AVI, (if Build_Options.Patented then AVC else MJPEG), PCM_Audio, Encoded => False);
      Try (WebM, Web_Video, Web_Sound);
      if Build_Options.Patented then
         Try (MPEG_TS, AVC, AAC);
      end if;
   end Usual_Codecs;

   --  A part of a film begins and ends where it was asked to, with its sound.
   procedure Parts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film : constant Byte_Array := Film_Bytes ((Seconds => 6, others => <>));

      procedure Try (Container : Container_Kind; Options : in out Convert_Options; First, Last : Tick; What : String) is
         Report : Convert_Report;
         Lasts  : constant Tick := Last - First;
         Next   : constant Tick := (Second - First mod Second) mod Second;
         Count  : constant Natural := Natural ((Lasts - Next + Second - 1) / Second);
         Seen   : View;
      begin
         Options.First := At_Tick (First);
         Options.Last := At_Tick (Last);
         Seen := Look (Converted (Film, Container, Options, Report, What), What);
         Check_Marks (Seen.Flashes, Next, Count, Exactly_There, What & ": flashes");
         Check_Marks (Seen.Beeps, Next, Count, 4 * Milli, What & ": beeps");
         Check (abs (Seen.Sound_Start) <= 41 * Milli, What & ": sound begins at" & Seen.Sound_Start'Image);
         --  Copied packets are whole.
         Check (abs (Seen.Sound_End - Lasts) <= 41 * Milli, What & ": sound ends at" & Seen.Sound_End'Image);
         Check (abs (Report.Length.Value - Lasts) <= 41 * Milli, What & ": length" & Report.Length.Value'Image);
      end Try;

      Options : Convert_Options;
   begin
      for Container of Container_List'[MP4, Matroska, WebM] loop
         Options := Fast (Sound => (if Container /= MP4 then Web_Sound elsif Here (AAC) then AAC else FLAC));
         Try (Container, Options, 500 * Milli, 4_300 * Milli, Container'Image & " from the middle of a picture");
         Try (Container, Options, 1_520 * Milli, 3_080 * Milli, Container'Image & " from a picture");
         --  A picture that began before.
         Try (Container, Options, 2_050 * Milli, 5_990 * Milli, Container'Image & " from within a picture");
      end loop;
      Options := Fast;
      Try (Matroska, Options, 1_520 * Milli, 3_080 * Milli, "with copied sound");
   end Parts;

   --  Sound that begins late or breaks off keeps its place.
   procedure Broken_Sound (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Late : constant Byte_Array := Film_Bytes ((Seconds => 9, Sound_From => 6_800 * Milli, others => <>));
      Torn : constant Byte_Array :=
        Film_Bytes ((Seconds => 4, Hole_From => 1_400 * Milli, Hole_To => 2_600 * Milli, others => <>));
      Report : Convert_Report;
   begin
      for Codec of Codec_List'[Opus, AAC, Vorbis, FLAC] when Here (Codec) loop
         declare
            What : constant String := Codec'Image & " that begins late";
            Seen : constant View := Look (Converted (Late, Matroska, Fast (Sound => Codec), Report, What), What);
         begin
            Check_Marks (Seen.Beeps, 7 * Second, 2, 4 * Milli, What);
            --  The samples that the encoder begins with may be there, as silence.
            Check (Seen.Sound_Start in 6_776 * Milli .. 6_803 * Milli, What & ":" & Seen.Sound_Start'Image);
            Check_Equal (Long_Long_Integer (Seen.Pictures), 225, What & ": pictures");
         end;
         declare
            What : constant String := Codec'Image & " with a hole";
            Seen : constant View := Look (Converted (Torn, Matroska, Fast (Sound => Codec), Report, What), What);
         begin
            --  The one of the third second is missing.
            Check (Seen.Beeps.Length = 3 and then abs (Seen.Beeps (2) - Second) <= 4 * Milli
                   and then abs (Seen.Beeps (3) - 3 * Second) <= 4 * Milli, What & ": beeps");
         end;
      end loop;
   end Broken_Sound;

   --  Sizes that a codec has not, and filters that change size and rate.
   procedure Shapes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Odd    : constant Byte_Array := Film_Bytes ((Seconds => 2, Width => 67, Height => 45, others => <>));
      Report : Convert_Report;
      Options : Convert_Options := Fast;
   begin
      if Build_Options.Patented then
         declare
            Seen : constant View := Look (Converted (Odd, MP4, Fast (AVC), Report, "odd H.264"), "odd H.264");
         begin
            Check (Seen.Width = 66 and then Seen.Height = 44 and then Seen.Pictures = 50, "H.264 of an odd size");
         end;
      end if;
      declare
         Seen : constant View := Look (Converted (Odd, WebM, Fast (Web_Video), Report, "odd WebM"), "odd WebM");
      begin
         Check (Seen.Width = 67 and then Seen.Height = 45 and then Seen.Pictures = 50, "an odd size in WebM");
      end;
      Options.Filters.Append
        (Videolib.Filters.Filter'(Kind => Videolib.Filters.Scale, Width => 32, Height => 24, others => <>));
      Options.Filters.Append
        (Videolib.Filters.Filter'(Kind => Videolib.Filters.Change_Rate, Frames_Per => 5, Seconds => 1));
      declare
         Seen : constant View := Look (Converted (Odd, WebM, Options, Report, "filtered"), "filtered");
      begin
         Check (Seen.Width = 32 and then Seen.Height = 24, "a smaller picture");
         Check_Equal (Long_Long_Integer (Seen.Pictures), 10, "five pictures a second");
         Check_Marks (Seen.Flashes, 0, 2, Exactly_There, "flashes at another rate");
         Check_Marks (Seen.Beeps, 0, 2, 4 * Milli, "beeps beside another rate");
      end;
   end Shapes;

   --  Video in which film begins after a while: the filters give pictures with two kinds of times.
   procedure Mixed_Film (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Wide    : constant := 64;
      High    : constant := 48;
      Video   : constant := 10;   --  frames before the film
      Film    : constant := 24;   --  its pictures, in 30 frames
      Step    : constant Tick := 40 * Milli;
      Target  : aliased Videolib.Outputs.Output;
      Writer  : Videolib.Writers.Writer;
      Track   : Videolib.Tracks.Track_Info := Raw_Track (Wide, High);
      Number  : Track_Id;
      Written : Natural := 0;
      Status  : Status_Code;
      Options : Convert_Options := Fast (Web_Video);
      Report  : Convert_Report;

      --  A block that moves, on a pattern. The upper field is of one moment and the lower of another.
      procedure Put_Frame (Upper, Lower : Natural) is
         Data   : Byte_Array (1 .. Wide * High * 3 / 2) := [others => 128];
         Packet : Videolib.Packets.Packet;
         Moment : Natural;
      begin
         for Y in 0 .. High - 1 loop
            Moment := (if Y mod 2 = 0 then Upper else Lower);
            for X in 0 .. Wide - 1 loop
               Data (Byte_Offset (Y * Wide + X + 1)) :=
                 Byte (if Y in 8 .. 39 and then X in Moment mod 40 .. Moment mod 40 + 15 then 200
                       else 40 + X / 2 + Y / 2);
            end loop;
         end loop;
         Videolib.Packets.Create
           (Packet,
            (Track => Number, PTS => At_Tick (Tick (Written) * Step), DTS => At_Tick (Tick (Written) * Step),
             Duration => At_Tick (Step), Keyframe => True, Random_Access => True, others => <>),
            Data, 2 ** 24, Status);
         Videolib.Writers.Write (Writer, Packet, Status);
         Check_Status (Status, Ok, "a frame of two fields");
         Written := Written + 1;
      end Put_Frame;

      Fields : array (0 .. 5 * Film / 2 - 1) of Natural;
      Next   : Natural := 0;
   begin
      Track.Video.Scan := Videolib.Tracks.Interlaced;
      Track.Video.Top_First := True;
      Videolib.Outputs.Open_Memory (Target, Status);
      Videolib.Writers.Open (Writer, Target'Access, Matroska, Status);
      Videolib.Writers.Add_Track (Writer, Track, Number, Status);
      Check_Status (Status, Ok, "an interlaced track");
      for N in 0 .. Video - 1 loop
         Put_Frame (2 * N, 2 * N + 1);
      end loop;
      for P in 0 .. Film - 1 loop
         for Copy in 1 .. (if P mod 2 = 0 then 2 else 3) loop
            Fields (Next) := 20 + P;
            Next := Next + 1;
         end loop;
      end loop;
      for N in 0 .. Next / 2 - 1 loop
         Put_Frame (Fields (2 * N), Fields (2 * N + 1));
      end loop;
      Videolib.Writers.Finish (Writer, Status);
      Check_Status (Status, Ok, "video and film");
      declare
         Input  : aliased Videolib.Sources.Source;
         Reader : Videolib.Readers.Reader;
      begin
         Videolib.Sources.Open_Memory (Input, Videolib.Outputs.Contents (Target), Bounds, Status);
         Videolib.Readers.Open (Reader, Input, Videolib.Readers.Default_Options, Bounds, Status);
         Check_Status (Status, Ok, "the file of video and film");
         Check (Videolib.Tracks."="
                  (Videolib.Readers.Inspect (Reader).Tracks.First_Element.Video.Scan, Videolib.Tracks.Interlaced),
                "the file says that it is interlaced");
      end;
      --  In place of the deinterlacer that is there from the beginning: after it no film is seen.
      Options.Filters.Clear;
      Options.Filters.Append (Videolib.Filters.Filter'(Kind => Videolib.Filters.Restore_Film));
      Options.Filters.Append (Videolib.Filters.Filter'(Kind => Videolib.Filters.Deinterlace, others => <>));
      declare
         Seen : constant View :=
           Look (Converted (Videolib.Outputs.Contents (Target), WebM, Options, Report, "film after video"),
                 "film after video");
      begin
         Check (Seen.Pictures in Video + Film - 1 .. Video + Film + 2,
                "the pictures of the film are found:" & Seen.Pictures'Image & " of" & Report.Pictures'Image
                & ", left out" & Report.Pictures_Left_Out'Image & ", until" & Seen.Picture_End'Image);
         Check (abs (Seen.Picture_End - Tick (Written) * Step) <= 50 * Milli,
                "it is as long as before:" & Seen.Picture_End'Image);
      end;
   end Mixed_Film;

   --  Titles, tags, chapters, subtitles and files.
   procedure Extras (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film    : constant Byte_Array := Film_Bytes ((Extras => True, others => <>));
      Report  : Convert_Report;
      Options : Convert_Options := Fast;

      function Has (Seen : View; Name, Value : String) return Boolean is
        (for some G of Seen.Media.Tags => To_String (G.Name) = Name and then To_String (G.Value) = Value);
   begin
      declare
         Seen : constant View := Look (Converted (Film, Matroska, Options, Report, "whole"), "whole");
      begin
         Check (Seen.Media.Title = "Flash" and then Has (Seen, "ARTIST", "Nobody"), "title and tag of the file");
         Check (Has (Seen, "MOOD", "Bright") and then not Has (Seen, "BPS", "12345"), "tags of a track");
         Check (Seen.Media.Chapters.Length = 2 and then Seen.Media.Chapters (2).Start.Value = Second, "chapters");
         Check (Seen.Media.Attachments.Length = 1 and then Report.Files_Left_Out = 0, "the attached file");
         Check (Seen.Media.Tracks.Length = 3 and then Seen.Texts.Length = 2 and then Seen.Texts (1) = 200 * Milli
                and then Seen.Texts (2) = 1_200 * Milli, "subtitles");
         Check (Seen.Media.Tracks (2).Language = "dan", "the language of the sound");
      end;
      Options.First := At_Tick (600 * Milli);
      Options.Last := At_Tick (2 * Second);
      declare
         Seen : constant View := Look (Converted (Film, MP4, Options, Report, "a part"), "a part");
      begin
         Check (Seen.Media.Chapters.Length = 2 and then Seen.Media.Chapters (1).Start.Value = 0
                and then Seen.Media.Chapters (2).Start.Value = 400 * Milli, "chapters of a part");
         Check (Report.Files_Left_Out = 1, "a file that MP4 does not take");
         Check (Seen.Texts.Contains (0) and then Seen.Texts.Contains (600 * Milli), "subtitles of a part");
      end;
      Options := Fast;
      Options.Subtitles := False;
      Options.Keep_Title := False;
      Options.Keep_Tags := False;
      Options.Keep_Chapters := False;
      Options.Keep_Files := False;
      declare
         Seen : constant View := Look (Converted (Film, Matroska, Options, Report, "bare"), "bare");
      begin
         Check (Seen.Media.Tracks.Length = 2 and then Seen.Media.Title = "" and then Seen.Media.Chapters.Is_Empty
                and then Seen.Media.Attachments.Is_Empty and then not Has (Seen, "MOOD", "Bright"), "without extras");
         Check (Report.Tracks (3).Reason = Ok and then Report.Tracks (3).Number = No_Track, "subtitles not wanted");
      end;
   end Extras;

   --  Pictures copied beside sound that is encoded, sound alone, and pictures alone.
   procedure Mixtures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film    : constant Byte_Array := Film_Bytes ((others => <>));
      Report  : Convert_Report;
      Options : Convert_Options := Fast (Sound => FLAC);
   begin
      Options.Pictures := Copy_Pictures;
      declare
         Seen : constant View := Look (Converted (Film, Matroska, Options, Report, "copied"), "copied pictures");
      begin
         Check (Seen.Pictures = 75 and then Report.Pictures = 0 and then not Report.Tracks (1).Encoded
                and then Seen.Media.Tracks (1).Codec = Raw_Video, "pictures are copied");
         Check_Marks (Seen.Beeps, 0, 3, Milli, "sound beside copied pictures");
      end;
      Options.Pictures := No_Pictures;
      Options.Channels := Videolib.Audio.Mono_Mix;
      declare
         Seen : constant View := Look (Converted (Film, MP4, Options, Report, "sound"), "sound alone");
      begin
         Check (Seen.Pictures = 0 and then Seen.Media.Tracks.Length = 1
                and then Seen.Media.Tracks (1).Audio.Channels = 1, "sound alone, in one channel");
         Check_Marks (Seen.Beeps, 0, 3, Milli, "sound alone");
      end;
      Options := Fast;
      Options.Sound := No_Sound;
      declare
         Seen : constant View := Look (Converted (Film, WebM, Options, Report, "silent"), "a silent film");
      begin
         Check (Seen.Pictures = 75 and then Seen.Media.Tracks.Length = 1, "pictures alone");
      end;
      Options := Fast;
      Options.Tracks.Append (2);
      declare
         Seen : constant View := Look (Converted (Film, WebM, Options, Report, "track 2"), "track 2");
      begin
         Check (Seen.Media.Tracks.Length = 1 and then Seen.Media.Tracks (1).Codec = Web_Sound, "the track asked for");
      end;
   end Mixtures;

   --  The same settings give the same file, with any number of workers.
   procedure Repeated (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film : constant Byte_Array := Film_Bytes ((Seconds => 2, Width => 160, Height => 96, others => <>));
   begin
      for Container of Container_List'[MP4, WebM, Matroska] loop
         declare
            Options : Convert_Options := Fast;
            Report  : Convert_Report;
            First   : constant Byte_Array := Converted (Film, Container, Options, Report, Container'Image);
         begin
            Check (First = Converted (Film, Container, Options, Report, Container'Image), Container'Image & ": again");
            for Workers in 1 .. 3 loop
               Options.Workers := Workers;
               Check (First = Converted (Film, Container, Options, Report, Container'Image),
                      Container'Image & ": with workers:" & Workers'Image);
            end loop;
         end;
      end loop;
   end Repeated;

   --  Watches a conversion.
   type Watcher is limited new Videolib.Copying.Observer with record
      Token : Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      After : Duration := Duration'Last;
      Last  : Duration := -1.0;
      Total : Duration := 0.0;
      Seen  : Natural := 0;
      Early : Natural_64 := 0;
      Most  : Natural_64 := 0;
   end record;

   overriding procedure Report (Item : in out Watcher; Done, Total : Duration);

   overriding procedure Report (Item : in out Watcher; Done, Total : Duration) is
      Used : constant Natural_64 := Network_Media.Memory_Used;
   begin
      Check (Done >= Item.Last and then Done <= Total, "progress goes forward");
      Item.Last := Done;
      Item.Total := Total;
      Item.Seen := Item.Seen + 1;
      if Done <= 10.0 then
         Item.Early := Natural_64'Max (Item.Early, Used);
      else
         Item.Most := Natural_64'Max (Item.Most, Used);
      end if;
      if Done >= Item.After then
         Videolib.Limits.Cancel (Item.Token);
      end if;
   end Report;

   --  A film twelve times as long needs no more memory.
   procedure Fixed_Memory (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Short_Path : constant String := Scratch_Path ("m37_short.mkv");
      Long_Path  : constant String := Scratch_Path ("m37_long.mkv");
      Target     : constant String := Scratch_Path ("m37_long.webm");
      Reports    : array (1 .. 2) of Convert_Report;
      Status     : Status_Code;

      procedure Make (Path : String; Seconds : Positive) is
         Output : aliased Videolib.Outputs.Output;
      begin
         Videolib.Outputs.Open_File (Output, Path, Status);
         Check_Status (Status, Ok, Path);
         Make_Film (Output'Access, (Seconds => Seconds, others => <>));
      end Make;
   begin
      Make (Short_Path, 25);
      Make (Long_Path, 300);
      Convert_File (Short_Path, Target, Reports (1), Status, Fast (VP8, Web_Sound), Replace => True);
      Check_Status (Status, Ok, "a short film");
      declare
         Watching : aliased Watcher;
         Options  : Convert_Options := Fast (VP8, Web_Sound);
      begin
         Options.Watcher := Watching'Unchecked_Access;
         Convert_File (Long_Path, Target, Reports (2), Status, Options, Replace => True);
         Check_Status (Status, Ok, "a long film");
         Check (Watching.Seen in 100 .. 210 and then abs (Watching.Last - 300.0) < 0.1
                and then Watching.Total = Watching.Last, "the progress of a long film:" & Watching.Seen'Image);
         Check (Watching.Most <= Watching.Early + 8 * 2 ** 20,
                "the program grew from" & Watching.Early'Image & " to" & Watching.Most'Image);
      end;
      Check (Reports (2).Pictures = 7_500, "all pictures of a long film");
      --  The reader keeps an index of the pictures at which it can start, here all of them.
      Check (Reports (2).Peak_Memory <= Reports (1).Peak_Memory + 64 * 6_875,
             "memory:" & Reports (1).Peak_Memory'Image & " and" & Reports (2).Peak_Memory'Image);
      Ada.Directories.Delete_File (Short_Path);
      Ada.Directories.Delete_File (Long_Path);
      Ada.Directories.Delete_File (Target);
   end Fixed_Memory;

   --  A conversion that is cancelled ends soon and leaves nothing.
   procedure Cancelling (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Path   : constant String := Scratch_Path ("m37_film.mkv");
      Target : constant String := Scratch_Path ("m37_cancelled.webm");
      Output : aliased Videolib.Outputs.Output;
      Report : Convert_Report;
      Status : Status_Code;
   begin
      Videolib.Outputs.Open_File (Output, Path, Status);
      Make_Film (Output'Access, (Seconds => 10, others => <>));
      if Ada.Directories.Exists (Target) then
         Ada.Directories.Delete_File (Target);
      end if;
      for Tenth in 0 .. 9 loop
         declare
            Watching : aliased Watcher;
            Options  : Convert_Options := Fast (Web_Video);
         begin
            Watching.After := Duration (Tenth);
            Options.Watcher := Watching'Unchecked_Access;
            Options.Token := Watching.Token;
            Convert_File (Path, Target, Report, Status, Options);
            Check_Status (Status, Cancelled, "cancelled after" & Tenth'Image & " seconds");
            Check (Watching.Last <= Duration (Tenth) + 0.5, "it ends soon:" & Watching.Last'Image);
            Check (not Ada.Directories.Exists (Target), "no file is left");
         end;
      end loop;
      Convert_File (Path, Target, Report, Status, Fast (Web_Video));
      Check_Status (Status, Ok, "not cancelled");
      Convert_File (Path, Target, Report, Status, Fast (Web_Video));
      Check_Status (Status, Invalid_Argument, "a file that is there");
      Ada.Directories.Delete_File (Target);
      Ada.Directories.Delete_File (Path);
   end Cancelling;

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Film    : constant Byte_Array := Film_Bytes ((Seconds => 1, others => <>));
      Options : Convert_Options := Fast;
      Report  : Convert_Report;

      procedure Try (Container : Container_Kind; Want : Status_Code; What : String; Source : Byte_Array := Film) is
      begin
         Check (Converted (Source, Container, Options, Report, What, Want)'Length = 0, What & ": nothing is left");
         Options := Fast;
      end Try;
   begin
      Try (FLV, Unsupported_Container, "a container that is not written");
      Options.First := At_Tick (Second);
      Options.Last := At_Tick (Second);
      Try (Matroska, Invalid_Argument, "nothing to convert");
      Options.First := At_Tick (-1);
      Try (Matroska, Invalid_Argument, "a beginning before the beginning");
      Options.Pictures := Copy_Pictures;
      Options.First := At_Tick (Milli);
      Try (Matroska, Unsupported_Feature, "a part of copied pictures");
      Options.Tracks.Append (7);
      Try (Matroska, Invalid_Argument, "a track that is not there");
      Check (Report.Failed = 7, "which track is not there");
      Options.Video.Codec := FFV1;
      Try (WebM, Unsupported_Codec, "FFV1 in WebM");
      Options.Video.Codec := Theora;
      Try (Matroska, Unsupported_Codec, "a codec without an encoder");
      Options.Sound := Encode_Sound;
      Options.Sound_Codec := Vorbis;
      Try (MP4, Unsupported_Codec, "Vorbis in MP4");
      Check (Report.Failed = 2, "which track was refused");
      Options.Pictures := No_Pictures;
      Options.Sound := No_Sound;
      Try (Matroska, Unsupported_Codec, "nothing wanted");
      Options.Filters.Append
        (Videolib.Filters.Filter'(Kind => Videolib.Filters.Crop, Width => 640, Height => 480, others => <>));
      Try (Matroska, Invalid_Argument, "a filter that can't be");
      Options.About.Max_Waiting := 100;
      Options.Sound := Encode_Sound;
      Options.Video.Codec := VP8;
      Try (Matroska, Over_Limit, "packets that may not wait",
           Film_Bytes ((Seconds => 9, Sound_From => 8 * Second, others => <>)));
      Try (Matroska, Truncated, "a cut file", Film (Film'First .. Film'First + 60));
      --  From a source that can't seek.
      declare
         Input   : aliased Videolib.Sources.Source;
         Adapter : aliased Chunked_Adapter :=
           (Length => Film'Length, Data => Film, Chunk => 65_536, Live => True, others => <>);
         Target  : aliased Videolib.Outputs.Output;
         Status  : Status_Code;
      begin
         Videolib.Sources.Open_Adapter
           (Input, Adapter'Unchecked_Access, (Seekable => False, others => <>), Bounds, Status);
         Videolib.Outputs.Open_Memory (Target, Status);
         Options.First := At_Tick (500 * Milli);
         Convert (Input, Target'Access, WebM, Report, Status, Options);
         Check (Status /= Ok, "a part from a source that can't seek: " & Status'Image);
      end;
   end Refusals;

   overriding function Name (T : Test_Case) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Converting");
   end Name;

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Every_Container'Access, "M37-03 pictures and sound stay together in every container");
      Register_Routine (T, Pictures_Alone'Access, "M37-03 containers of pictures alone");
      Register_Routine (T, Usual_Codecs'Access, "M37-03 the usual codecs");
      Register_Routine (T, Parts'Access, "M37-03 parts begin and end where they should");
      Register_Routine (T, Broken_Sound'Access, "M37-03 sound that is late or has holes keeps its place");
      Register_Routine (T, Shapes'Access, "M37-03 odd sizes, other sizes and other rates");
      Register_Routine (T, Mixed_Film'Access, "M37-03 film that begins after video is restored");
      Register_Routine (T, Extras'Access, "M37-03 titles, tags, chapters, subtitles and files");
      Register_Routine (T, Mixtures'Access, "M37-03 copied pictures, sound alone and pictures alone");
      Register_Routine (T, Repeated'Access, "M37-03 the same settings give the same file");
      Register_Routine (T, Fixed_Memory'Access, "M37-03 a long film needs no more memory than a short one");
      Register_Routine (T, Cancelling'Access, "M37-03 a cancelled conversion leaves nothing");
      Register_Routine (T, Refusals'Access, "M37-03 what can't be converted is refused");
   end Register_Tests;

end Videolib.Testing.Test_Converting;

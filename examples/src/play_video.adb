with Ada.Command_Line;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Audiolib;
with Audiolib.Buffers;
with Audiolib.Descriptions;
with Videolib;
with Videolib.Frames;
with Videolib.Tracks;
with Ada.Strings.Unbounded;
with Videolib.Playback;
with Videolib.Subtitles;
with Videolib.Timestamps;

--  A headless player: presents the frames of a file at their times and prints what it shows. No window, no
--  sound device, no external process; a GUI would draw Videolib.Rendering's output where this prints a line,
--  and hand the decoded audio to its sound device where this writes a WAV file.
--
--     play_video FILE [--async] [--subtitles FILE.srt|FILE.vtt | --subtitle-track N] [--audio-wav OUT.wav]
--                                 play in real time on the system clock, printing frames and subtitle cues;
--                                 with --audio-wav, decode the first audio track while playing
--                                 (Next_Audio_Samples) and write it, on the media timeline from 0, as 32-bit
--                                 float WAV
--     play_video --self-test      play a generated YUV4MPEG2 stream with WebVTT cues on a manual clock in both
--                                 modes and check the frames, the cues and their times
procedure Play_Video is
   use Videolib;
   use Videolib.Playback;
   use Ada.Text_IO;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Tracks.Track_Kind;

   Ms : constant := 1_000_000;

   function Image (Value : Tick) return String is
      Text : constant String := Tick'Image (Value / Ms);
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   --  A 4x2 4:2:0 stream: 25 fps, 5 frames.
   function Self_Test_Stream return Byte_Array is
      Header : constant String := "YUV4MPEG2 W4 H2 F25:1 Ip A1:1 C420jpeg" & ASCII.LF;
      Frame  : constant String := "FRAME" & ASCII.LF;
      Size   : constant := 8 + 2 + 2;
      Result : Byte_Array (1 .. Header'Length + 5 * (Frame'Length + Size));
      Next   : Byte_Offset := 1;
      procedure Text (S : String) is
      begin
         for C of S loop
            Result (Next) := Character'Pos (C);
            Next := Next + 1;
         end loop;
      end Text;
   begin
      Text (Header);
      for F in 0 .. 4 loop
         Text (Frame);
         for I in 1 .. Size loop
            Result (Next) := Byte (16 + 40 * F);
            Next := Next + 1;
         end loop;
      end loop;
      return Result;
   end Self_Test_Stream;

   procedure Print (Clock_Time : Tick; F : Videolib.Frames.Frame) is
      Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
      T    : Videolib.Timestamps.Timestamp;
      S    : Status_Code;
   begin
      Videolib.Timestamps.Rescale (Info.PTS, Info.Time_Base, Videolib.Timestamps.Nanoseconds, T, S);
      Put_Line ("at " & Image (Clock_Time) & " ms: frame " & (if T.Known then Image (T.Value) & " ms" else "untimed")
                & ", " & Info.Visible_Width'Image & " x" & Info.Visible_Height'Image);
   end Print;

   --  The active cues as one line.
   function Cue_Line (Session : Videolib.Playback.Session) return String is
      use Ada.Strings.Unbounded;
      Line : Unbounded_String;
   begin
      for C of Active_Cues (Session) loop
         Append (Line, "[" & To_String (C.Text) & "]");
      end loop;
      return To_String (Line);
   end Cue_Line;

   function Self_Test return Boolean is
      Good : Boolean := True;
      VTT  : constant String :=
        "WEBVTT" & ASCII.LF & ASCII.LF & "00:00.050 --> 00:00.130" & ASCII.LF & "<i>Hello</i>" & ASCII.LF;
      Text : Byte_Array (1 .. VTT'Length);
      Cues : Videolib.Subtitles.Cue_Track;
   begin
      for I in VTT'Range loop
         Text (Ada.Streams.Stream_Element_Offset (I)) := Character'Pos (VTT (I));
      end loop;
      for Mode in Execution_Mode loop
         declare
            Session : Videolib.Playback.Session;
            Clock   : aliased Manual_Clock;
            Status  : Status_Code;
            F       : Videolib.Frames.Frame;
            Shown   : Natural := 0;
            E       : Event;
            Got     : Status_Code;
            Changes : Ada.Strings.Unbounded.Unbounded_String;
         begin
            Videolib.Subtitles.Parse (Text, Videolib.Subtitles.WebVTT, Cues, Status);
            Open_Memory (Session, Self_Test_Stream, Status, (Default_Options with delta Mode => Mode),
                         Time => Clock'Unchecked_Access);
            if Status /= Ok then
               Put_Line ("play_video: open " & Status_Image (Status));
               return False;
            end if;
            Put_Line (Execution_Mode'Image (Mode) & ":");
            Set_Subtitles (Session, Cues, Status);
            Play (Session, Status);
            while Clock.Now <= 1_000 * Ms loop
               Poll (Session, F, Status);
               if Status = Ok then
                  Print (Clock.Now, F);
                  --  Frame K is due at K x 40 ms on a clock started at 0.
                  Good := Good and then Clock.Now = Tick (Shown) * 40 * Ms
                    and then Videolib.Frames.Sample (F, 1, 0, 0) = 16 + 40 * Shown;
                  Shown := Shown + 1;
               end if;
               loop
                  Next_Event (Session, E, Got);
                  exit when Got /= Ok;
                  if E.Kind = Cue_Change then
                     Put_Line ("at " & Image (Clock.Now) & " ms: cues " & Cue_Line (Session));
                     Ada.Strings.Unbounded.Append (Changes, Image (Clock.Now) & Cue_Line (Session) & ";");
                  end if;
               end loop;
               if Status = Ok then
                  null;
               elsif Status = Would_Block and then State (Session) = Buffering then
                  --  The worker has not decoded the next frame yet: wait for it, the media clock stands still.
                  delay 0.000_5;
               elsif Status = Would_Block then
                  Clock.Advance (Ms);
               else
                  exit;
               end if;
            end loop;
            Good := Good and then Shown = 5 and then State (Session) = Ended
              and then Ada.Strings.Unbounded.To_String (Changes) = "0;50[Hello];130;";
            Close (Session);
         end;
      end loop;
      return Good;
   end Self_Test;

   --  A 32-bit float WAV file written as the samples arrive; Finish writes the sizes.
   type WAV_Writer is record
      File     : Ada.Streams.Stream_IO.File_Type;
      Rate     : Natural := 0;
      Channels : Natural := 0;
      Frames   : Long_Long_Integer := 0;
   end record;

   procedure Put_U32 (W : in out WAV_Writer; Value : Long_Long_Integer) is
      Bytes : Ada.Streams.Stream_Element_Array (1 .. 4);
   begin
      for K in Bytes'Range loop
         Bytes (K) := Ada.Streams.Stream_Element ((Value / 256 ** Natural (K - 1)) mod 256);
      end loop;
      Ada.Streams.Stream_IO.Write (W.File, Bytes);
   end Put_U32;

   procedure Put_U16 (W : in out WAV_Writer; Value : Natural) is
   begin
      Ada.Streams.Stream_IO.Write (W.File, [Ada.Streams.Stream_Element (Value mod 256),
                                            Ada.Streams.Stream_Element (Value / 256)]);
   end Put_U16;

   procedure Put_Text (W : in out WAV_Writer; Text : String) is
   begin
      for C of Text loop
         Ada.Streams.Stream_IO.Write (W.File, [Ada.Streams.Stream_Element (Character'Pos (C))]);
      end loop;
   end Put_Text;

   --  The RIFF header of WAVE_FORMAT_IEEE_FLOAT data of Frames frames.
   procedure Put_Header (W : in out WAV_Writer) is
      Data : constant Long_Long_Integer := W.Frames * Long_Long_Integer (W.Channels) * 4;
   begin
      Ada.Streams.Stream_IO.Set_Index (W.File, 1);
      Put_Text (W, "RIFF"); Put_U32 (W, 36 + Data); Put_Text (W, "WAVE");
      Put_Text (W, "fmt "); Put_U32 (W, 16); Put_U16 (W, 3); Put_U16 (W, W.Channels);
      Put_U32 (W, Long_Long_Integer (W.Rate)); Put_U32 (W, Long_Long_Integer (W.Rate * W.Channels * 4));
      Put_U16 (W, W.Channels * 4); Put_U16 (W, 32);
      Put_Text (W, "data"); Put_U32 (W, Data);
   end Put_Header;

   --  Append a buffer whose first sample is at Start ns: silence fills a gap before it, and samples before the
   --  written end (an overlap) are left out, so the file follows the media timeline from 0.
   procedure Put_Samples (W : in out WAV_Writer; Samples : Audiolib.Buffers.Buffer; Start : Tick) is
      At_Frame : constant Long_Long_Integer :=
        (Long_Long_Integer (Start) * Long_Long_Integer (W.Rate) + 500_000_000) / 1_000_000_000;
      Skip     : constant Long_Long_Integer :=
        Long_Long_Integer'Min (Long_Long_Integer'Max (0, W.Frames - At_Frame),
                               Long_Long_Integer (Samples.Frames));
      Bytes    : Ada.Streams.Stream_Element_Array
        (1 .. Ada.Streams.Stream_Element_Offset (Samples.Interleaved_Bytes (Audiolib.Buffers.Float_32)));
      Frame_Bytes : constant Ada.Streams.Stream_Element_Offset := Ada.Streams.Stream_Element_Offset (4 * W.Channels);
   begin
      if At_Frame > W.Frames then
         declare
            Silence : constant Ada.Streams.Stream_Element_Array (1 .. Frame_Bytes) := [others => 0];
         begin
            for K in W.Frames + 1 .. At_Frame loop
               Ada.Streams.Stream_IO.Write (W.File, Silence);
            end loop;
            W.Frames := At_Frame;
         end;
      end if;
      Samples.Interleave (Audiolib.Buffers.Float_32, Bytes);
      Ada.Streams.Stream_IO.Write
        (W.File, Bytes (Bytes'First + Ada.Streams.Stream_Element_Offset (Skip) * Frame_Bytes .. Bytes'Last));
      W.Frames := W.Frames + Long_Long_Integer (Samples.Frames) - Skip;
   end Put_Samples;

   procedure Play_File
     (Path           : String;
      Mode           : Execution_Mode;
      Subtitles      : String;
      Subtitle_Track : Natural;
      Audio_Wav      : String)
   is
      Session : Videolib.Playback.Session;
      Clock   : aliased System_Clock;
      Status  : Status_Code;
      F       : Videolib.Frames.Frame;
      E       : Event;
      Start   : Tick;
      WAV     : WAV_Writer;
      Writing : Boolean := False;
      Ended   : Boolean := Audio_Wav'Length = 0;

      --  Take every decoded audio buffer that is ready.
      procedure Take_Audio is
         Samples : Audiolib.Buffers.Buffer;
         At_Time : Tick;
         Gen     : Generation_Number;
         Got     : Status_Code;
      begin
         while not Ended loop
            Next_Audio_Samples (Session, Samples, At_Time, Gen, Got);
            if Got = Ok then
               if not Writing then
                  declare
                     Format : constant Audiolib.Descriptions.Description := Audio_Format (Session);
                  begin
                     WAV.Rate := Format.Sample_Rate;
                     WAV.Channels := Natural (Format.Channels);
                     Ada.Streams.Stream_IO.Create (WAV.File, Ada.Streams.Stream_IO.Out_File, Audio_Wav);
                     Put_Header (WAV);
                     Writing := True;
                     Put_Line ("audio:" & Format.Sample_Rate'Image & " Hz," & Format.Channels'Image
                               & " channels, " & Audiolib.Codec_Image (Format.Codec) & " -> " & Audio_Wav);
                  end;
               end if;
               Put_Samples (WAV, Samples, At_Time);
            elsif Got = Would_Block then
               exit;
            elsif Got = End_Of_Stream then
               Ended := True;
            elsif Got in Damage_Status then
               Put_Line ("audio: a damaged packet skipped (" & Status_Image (Got) & ")");
            else
               Put_Line ("audio: not decoded (" & Status_Image (Got) & ")");
               Ended := True;
            end if;
         end loop;
      end Take_Audio;
   begin
      Open_File (Session, Path, Status, (Default_Options with delta Mode => Mode), Time => Clock'Unchecked_Access);
      if Status /= Ok then
         Put_Line ("play_video: " & Status_Image (Status));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if Audio_Not_Decoded (Session) and then Audio_Wav'Length = 0 then
         Put_Line ("(audio present, not decoded; --audio-wav decodes it)");
      elsif Audio_Wav'Length > 0 then
         declare
            Audio : Track_Id := No_Track;
         begin
            for T of Media (Session).Tracks loop
               if T.Kind = Videolib.Tracks.Audio_Track and then Audio = No_Track then
                  Audio := T.Id;
               end if;
            end loop;
            if Audio = No_Track then
               Put_Line ("play_video: no audio track");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               Close (Session);
               return;
            end if;
            Select_Audio (Session, Audio, Status);
            if Status /= Ok then
               Put_Line ("play_video: audio " & Status_Image (Status));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               Close (Session);
               return;
            end if;
         end;
      end if;
      if Subtitles'Length > 0 or else Subtitle_Track > 0 then
         declare
            Cues : Videolib.Subtitles.Cue_Track;
         begin
            if Subtitle_Track > 0 then
               Videolib.Subtitles.Load_File (Path, Track_Id (Subtitle_Track), Cues, Status);
            else
               Videolib.Subtitles.Parse_File
                 (Subtitles,
                  (if Subtitles'Length > 4 and then Subtitles (Subtitles'Last - 3 .. Subtitles'Last) = ".srt"
                   then Videolib.Subtitles.SRT else Videolib.Subtitles.WebVTT), Cues, Status);
            end if;
            if Status /= Ok then
               Put_Line ("play_video: subtitles " & Status_Image (Status));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               Close (Session);
               return;
            end if;
            Set_Subtitles (Session, Cues, Status);
         end;
      end if;
      Start := Clock.Now;
      Play (Session, Status);
      loop
         Poll (Session, F, Status);
         Take_Audio;
         declare
            Got : Status_Code;
         begin
            loop
               Next_Event (Session, E, Got);
               exit when Got /= Ok;
               if E.Kind in Format_Change | Seek_Done | Decoder_Failure | Clock_Discontinuity | Frame_Dropped then
                  Put_Line ("event " & Event_Kind'Image (E.Kind) & " " & Status_Image (E.Status));
               elsif E.Kind = Cue_Change then
                  Put_Line ("at " & Image (Clock.Now - Start) & " ms: cues " & Cue_Line (Session));
               end if;
            end loop;
         end;
         if Status = Ok then
            Print (Clock.Now - Start, F);
         elsif Status = Would_Block or else (Status = End_Of_Stream and then not Ended) then
            delay 0.001;
         else
            exit;
         end if;
      end loop;
      if Writing then
         Put_Header (WAV);
         Ada.Streams.Stream_IO.Close (WAV.File);
         Put_Line ("audio:" & WAV.Frames'Image & " frames written");
      end if;
      Put_Line ("end: " & Status_Image (Status) & ", frames" & Counters (Session).Presented'Image);
      if Status /= End_Of_Stream then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
      Close (Session);
   end Play_File;
begin
   if Ada.Command_Line.Argument_Count = 0 then
      Put_Line ("usage: play_video FILE [--async] [--subtitles FILE | --subtitle-track N] [--audio-wav OUT.wav]"
                & " | play_video --self-test");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   elsif Ada.Command_Line.Argument (1) = "--self-test" then
      if Self_Test then
         Put_Line ("self-test: frames on time in both modes");
      else
         Put_Line ("self-test: FAILED");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   else
      declare
         use Ada.Strings.Unbounded;
         Mode      : Execution_Mode := Synchronous;
         Subtitles : Unbounded_String;
         Track     : Natural := 0;
         Wav       : Unbounded_String;
         I         : Positive := 2;
      begin
         while I <= Ada.Command_Line.Argument_Count loop
            if Ada.Command_Line.Argument (I) = "--async" then
               Mode := Asynchronous;
            elsif Ada.Command_Line.Argument (I) = "--subtitles" and then I < Ada.Command_Line.Argument_Count then
               I := I + 1;
               Subtitles := To_Unbounded_String (Ada.Command_Line.Argument (I));
            elsif Ada.Command_Line.Argument (I) = "--subtitle-track" and then I < Ada.Command_Line.Argument_Count
            then
               I := I + 1;
               Track := Natural'Value (Ada.Command_Line.Argument (I));
            elsif Ada.Command_Line.Argument (I) = "--audio-wav" and then I < Ada.Command_Line.Argument_Count then
               I := I + 1;
               Wav := To_Unbounded_String (Ada.Command_Line.Argument (I));
            end if;
            I := I + 1;
         end loop;
         Play_File (Ada.Command_Line.Argument (1), Mode, To_String (Subtitles), Track, To_String (Wav));
      end;
   end if;
end Play_Video;

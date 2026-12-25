with Ada.Command_Line;
with Ada.Streams;
with Ada.Text_IO;
with Videolib;
with Videolib.Frames;
with Ada.Strings.Unbounded;
with Videolib.Playback;
with Videolib.Subtitles;
with Videolib.Timestamps;

--  A headless player: presents the frames of a file at their times and prints what it shows. No window, no
--  sound, no external process; a GUI would draw Videolib.Rendering's output where this prints a line.
--
--     play_video FILE [--async] [--subtitles FILE.srt|FILE.vtt | --subtitle-track N]
--                                 play in real time on the system clock, printing frames and subtitle cues
--     play_video --self-test      play a generated YUV4MPEG2 stream with WebVTT cues on a manual clock in both
--                                 modes and check the frames, the cues and their times
procedure Play_Video is
   use Videolib;
   use Videolib.Playback;
   use Ada.Text_IO;
   use type Ada.Streams.Stream_Element_Offset;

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

   procedure Play_File (Path : String; Mode : Execution_Mode; Subtitles : String; Subtitle_Track : Natural) is
      Session : Videolib.Playback.Session;
      Clock   : aliased System_Clock;
      Status  : Status_Code;
      F       : Videolib.Frames.Frame;
      E       : Event;
      Start   : Tick;
   begin
      Open_File (Session, Path, Status, (Default_Options with delta Mode => Mode), Time => Clock'Unchecked_Access);
      if Status /= Ok then
         Put_Line ("play_video: " & Status_Image (Status));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if Audio_Not_Decoded (Session) then
         Put_Line ("(audio present, not decoded)");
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
         elsif Status = Would_Block then
            delay 0.001;
         else
            exit;
         end if;
      end loop;
      Put_Line ("end: " & Status_Image (Status) & ", frames" & Counters (Session).Presented'Image);
      if Status /= End_Of_Stream then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
      Close (Session);
   end Play_File;
begin
   if Ada.Command_Line.Argument_Count = 0 then
      Put_Line ("usage: play_video FILE [--async] [--subtitles FILE | --subtitle-track N] | play_video --self-test");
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
            end if;
            I := I + 1;
         end loop;
         Play_File (Ada.Command_Line.Argument (1), Mode, To_String (Subtitles), Track);
      end;
   end if;
end Play_Video;

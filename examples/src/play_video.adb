with Ada.Command_Line;
with Ada.Streams;
with Ada.Text_IO;
with Videolib;
with Videolib.Frames;
with Videolib.Playback;
with Videolib.Timestamps;

--  A headless player: presents the frames of a file at their times and prints what it shows. No window, no
--  sound, no external process; a GUI would draw Videolib.Rendering's output where this prints a line.
--
--     play_video FILE [--async]   play in real time on the system clock
--     play_video --self-test      play a generated YUV4MPEG2 stream on a manual clock in both modes and check
--                                 the frames and their times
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

   function Self_Test return Boolean is
      Good : Boolean := True;
   begin
      for Mode in Execution_Mode loop
         declare
            Session : Videolib.Playback.Session;
            Clock   : aliased Manual_Clock;
            Status  : Status_Code;
            F       : Videolib.Frames.Frame;
            Shown   : Natural := 0;
         begin
            Open_Memory (Session, Self_Test_Stream, Status, (Default_Options with delta Mode => Mode),
                         Time => Clock'Unchecked_Access);
            if Status /= Ok then
               Put_Line ("play_video: open " & Status_Image (Status));
               return False;
            end if;
            Put_Line (Execution_Mode'Image (Mode) & ":");
            Play (Session, Status);
            while Clock.Now <= 1_000 * Ms loop
               Poll (Session, F, Status);
               if Status = Ok then
                  Print (Clock.Now, F);
                  --  Frame K is due at K x 40 ms on a clock started at 0.
                  Good := Good and then Clock.Now = Tick (Shown) * 40 * Ms
                    and then Videolib.Frames.Sample (F, 1, 0, 0) = 16 + 40 * Shown;
                  Shown := Shown + 1;
               elsif Status = Would_Block and then State (Session) = Buffering then
                  --  The worker has not decoded the next frame yet: wait for it, the media clock stands still.
                  delay 0.000_5;
               elsif Status = Would_Block then
                  Clock.Advance (Ms);
               else
                  exit;
               end if;
            end loop;
            Good := Good and then Shown = 5 and then State (Session) = Ended;
            Close (Session);
         end;
      end loop;
      return Good;
   end Self_Test;

   procedure Play_File (Path : String; Mode : Execution_Mode) is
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
      Put_Line ("usage: play_video FILE [--async] | play_video --self-test");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   elsif Ada.Command_Line.Argument (1) = "--self-test" then
      if Self_Test then
         Put_Line ("self-test: frames on time in both modes");
      else
         Put_Line ("self-test: FAILED");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   else
      Play_File (Ada.Command_Line.Argument (1),
                 (if Ada.Command_Line.Argument_Count >= 2 and then Ada.Command_Line.Argument (2) = "--async"
                  then Asynchronous else Synchronous));
   end if;
end Play_Video;

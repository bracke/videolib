with Ada.Real_Time;
with Audiolib;
with Audiolib.Playback;
with Videolib.Frames;
with Videolib.Players;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.JPEG;

package body Videolib.Testing.Test_Players is

   use Videolib.Testing.Support;
   use type Ada.Real_Time.Time;
   use type Audiolib.Status_Code;
   use type Videolib.Players.Player_State;

   package AVI renames Videolib_Fixtures.AVI;

   --  Only silence is ever played, so a test run is never heard.

   --  An AVI of ten 32x16 MJPEG pictures at 25 per second, 0.4 s, with 0.4 s of silent 8-bit PCM at 11 025 Hz.
   function Silent_Video return Byte_Array is
      Chunks : AVI.Chunk_Vectors.Vector;
      Quiet : Videolib_Fixtures.Builder;
   begin
      for I in 1 .. 441 loop
         Videolib_Fixtures.U8 (Quiet, 128);
      end loop;
      for F in 0 .. 9 loop
         Chunks.Append (AVI.Chunk'(Stream => 0, Data => AVI.From (Videolib_Fixtures.JPEG.Picture (32, 16, F)),
                                   Key => True));
         Chunks.Append (AVI.Chunk'(Stream => 1, Data => Quiet, Key => True));
      end loop;
      return AVI.Build_Bytes
        ([(Kind => AVI.Video, Compression => "MJPG", Width => 32, Height => 16, Rate => 25, Scale => 1, others => <>),
          (Kind => AVI.Audio, Sample_Size => 1, Scale => 1, Rate => 11_025, Format_Tag => 1, Channels => 1,
           Sample_Rate => 11_025, Bits => 8, others => <>)],
         Chunks, (Index => AVI.Relative_Idx1, others => <>));
   end Silent_Video;

   --  Whether the system's sound output opens here.
   function Output_Opens return Boolean is
      Probe : Audiolib.Playback.Output;
      Status : Audiolib.Status_Code;
   begin
      Probe.Open (11_025, 1, "videolib_tests", Status);
      return Status = Audiolib.Ok;
   end Output_Opens;

   procedure Wait_For (Item : Videolib.Players.Player; Wanted : Videolib.Players.Player_State; Message : String) is
   begin
      for Step in 1 .. 500 loop
         exit when Item.State = Wanted;
         delay 0.01;
      end loop;
      Check (Item.State = Wanted, Message);
   end Wait_For;

   --  Plays the silent video and checks pause, resume, the end and a restart; with Sound, that it was heard.
   procedure Play_Through (Sound : Boolean) is
      Item : Videolib.Players.Player;
      Status : Status_Code;
      Frame : Videolib.Frames.Frame;
      Held : Tick;
      Begun : Ada.Real_Time.Time;
   begin
      Item.Play_Memory (Silent_Video, Status, Sound => Sound, Name_Shown => "videolib_tests");
      Check (Status = Ok and then Item.State = Videolib.Players.Playing, "the video plays");
      Begun := Ada.Real_Time.Clock;
      --  A sound output may take a while to open, so what is to come is waited for.
      for Step in 1 .. 500 loop
         exit when Item.Serial > 0 and then Item.Position > 0 and then Item.Sound_Heard = Sound;
         delay 0.01;
      end loop;
      Check (Item.Serial > 0, "pictures are published while it plays");
      Item.Current_Frame (Frame);
      Check (Videolib.Frames.Info (Frame).Visible_Width = 32, "the picture to show is a frame of the video");
      Check (Item.Sound_Heard = Sound, (if Sound then "its sound is heard" else "no sound when none is wanted"));
      Item.Pause;
      Wait_For (Item, Videolib.Players.Paused, "paused");
      Held := Item.Position;
      Check (Held > 0 and then Held < 400_000_000, "paused within the video");
      Check (not Item.Sound_Heard, "nothing is heard while paused");
      delay 0.1;
      Check (Item.Position = Held, "the position stays while paused");
      Item.Resume;
      Wait_For (Item, Videolib.Players.Playing, "resumed");
      Wait_For (Item, Videolib.Players.Ended, "the video ends");
      Check (Ada.Real_Time.To_Duration (Ada.Real_Time.Clock - Begun) >= 0.45, "it ran its length and the pause");
      Check (Item.Position >= 340_000_000, "it ended at the end");
      Item.Resume;
      Wait_For (Item, Videolib.Players.Playing, "after the end, resuming starts again");
      Check (Item.Position < 200_000_000, "from the beginning");
      Item.Seek (250_000_000);
      for Step in 1 .. 500 loop
         exit when Item.Position >= 200_000_000;
         delay 0.005;
      end loop;
      Check (Item.Position >= 200_000_000, "a seek moves on");
      Item.Stop;
      Item.Stop;
      Check (Item.State = Videolib.Players.Idle and then Item.Serial = 0, "stopping twice stops");
   exception
      when others =>  --  AQ: audited exception boundary. A player left playing would hold up the test program's end.
         Item.Stop;
         raise;
   end Play_Through;

   procedure Refuses (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Item : Videolib.Players.Player;
      Status : Status_Code;
   begin
      Item.Play_Memory ([1 .. 64 => 7], Status);
      Check (Status /= Ok and then Item.State = Videolib.Players.Idle, "bytes that are no video are refused");
   end Refuses;

   procedure Silent (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Play_Through (Sound => False);
   end Silent;

   procedure Heard (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if Output_Opens then
         Play_Through (Sound => True);
      end if;
   end Heard;

   procedure Controls (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Players;
      Item : Player;
      Result : Status_Code;
   begin
      Item.Apply (Hold, Result);
      Check (Result = Invalid_State, "closed");
      Item.Play_Memory (Silent_Video, Result, Sound => False);
      Item.Apply (Hold, Result);
      Check (Result = Ok and then Item.State = Paused, "paused");
      Item.Apply (Seek_Exact, Result, Position => 79_000_000);
      Check (Result = Ok and then Item.Position = 80_000_000, "seek acknowledged");
      Item.Apply (Advance, Result);
      Check (Result = Ok and then Item.Position = 120_000_000, "next");
      Item.Apply (Rewind_Frame, Result);
      Check (Result = Ok and then Item.Position = 80_000_000, "previous");
      Item.Apply (Tune_Sound, Result, Tuning => (Balance => 35, Delay_Ms => -100, Preserve_Pitch => False));
      Check (Result = Ok and then Item.State = Paused, "paused tuning");
      Item.Apply (Change_Rate, Result, Speed => 1);
      Check (Result = Ok, "quarter speed");
      Item.Apply (Change_Rate, Result, Speed => 16);
      Check (Result = Ok, "fourfold speed");
      Item.Apply (Change_Rate, Result, Speed => 6);
      Check (Result = Ok, "rate");
      Item.Apply (Change_Gain, Result, Volume => 0);
      Check (Result = Ok, "mute");
      Item.Apply (Choose_Video, Result, Track => No_Track);
      Check (Result /= Ok, "invalid video");
      Item.Apply (Choose_Device, Result, Device_Id => [1 .. 256 => 'x']);
      Check (Result = Invalid_Argument, "oversize name");
      Item.Apply (Continue_Playing, Result);
      Check (Result = Ok and then Item.State = Playing, "resumed");
   end Controls;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Controls'Access, "PL-04 acknowledged controls");
      Register_Routine (T, Refuses'Access, "PL-01 a player refuses what is no video");
      Register_Routine (T, Silent'Access, "PL-02 a silent player shows, pauses, ends, restarts and seeks");
      Register_Routine (T, Heard'Access, "PL-03 with a sound output, the sound is heard and the pictures follow it");
   end Register_Tests;

   overriding function Name (T : Test) return AUnit.Message_String is
      pragma Unreferenced (T);
   begin
      return AUnit.Format ("Videolib.Players");
   end Name;

end Videolib.Testing.Test_Players;

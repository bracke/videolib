with Ada.Finalization;
with Videolib.Filters;
with Videolib.Frames;
with Videolib.Limits;

package Videolib.Players is

   --  @summary
   --  Playing a video with its sound.
   --  @description
   --  A Player plays a video (a file or bytes in memory) on a task of its own. The first audio track is decoded
   --  through audiolib and heard through the system's sound output (Audiolib.Playback), and the pictures are
   --  timed by the sound actually heard, so the two stay in step: a pause stops both at once, and nothing drifts.
   --  Where there is no sound output, or the sound cannot be decoded, or Sound is False, the video plays silently
   --  on elapsed time. The caller takes the picture to show with Current_Frame, whenever Serial changes.
   --
   --  Pause, Resume, Seek and Stop take effect within a fiftieth of a second. A Player is stopped when it is
   --  finalised.

   --  What a Player is doing.
   --  @enum Idle Nothing is playing.
   --  @enum Playing The video is being shown, and its sound heard.
   --  @enum Paused Paused; Resume goes on from Position.
   --  @enum Ended Every picture was shown and all the sound heard; Resume starts again from the beginning.
   --  @enum Failed Reading or decoding the video failed; see Failure.
   type Player_State is (Idle, Playing, Paused, Ended, Failed);

   --  A video being played on a task of its own.
   type Player is tagged limited private;

   --  Start playing a copy of a video in memory, stopping what Item played.
   --  @param Item The player.
   --  @param Data The video.
   --  @param Status Ok and Playing, or a status of Videolib.Playback.Open_Memory.
   --  @param Sound Whether its sound is played.
   --  @param Name_Shown The name the system shows for the sound.
   --  @param Bounds The limits.
   --  @param Filters What is done to the pictures (Videolib.Filters); by default interlaced video is deinterlaced.
   procedure Play_Memory
     (Item       : in out Player;
      Data       : Byte_Array;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced);

   --  Start playing a video file, stopping what Item played.
   --  @param Item The player.
   --  @param Path The file.
   --  @param Status Ok and Playing, or a status of Videolib.Playback.Open_File.
   --  @param Sound Whether its sound is played.
   --  @param Name_Shown The name the system shows for the sound.
   --  @param Bounds The limits.
   --  @param Filters What is done to the pictures (Videolib.Filters); by default interlaced video is deinterlaced.
   procedure Play_File
     (Item       : in out Player;
      Path       : String;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced);

   --  Pause: picture and sound stop at once, and Position stays. Nothing unless Playing.
   --  @param Item The player.
   procedure Pause (Item : in out Player);

   --  Go on from Position after Pause, or from the beginning after the end.
   --  @param Item The player.
   procedure Resume (Item : in out Player);

   --  Go to a time; a Playing player goes on playing from there, an ended one is Paused there.
   --  @param Item The player.
   --  @param Position Nanoseconds from the start.
   procedure Seek (Item : in out Player; Position : Tick);

   --  Stop and close; Idle afterwards. Idempotent.
   --  @param Item The player.
   procedure Stop (Item : in out Player);

   --  What the player is doing.
   --  @param Item The player.
   --  @return Its state.
   function State (Item : Player) return Player_State;

   --  How far the video has got: where the sound heard is, while it is heard; else the picture shown.
   --  @param Item The player.
   --  @return Nanoseconds from the start.
   function Position (Item : Player) return Tick;

   --  Whether the sound is being heard through the system's sound output.
   --  @param Item The player.
   --  @return False for a silent video, no sound output, sound that cannot be decoded, or Sound False.
   function Sound_Heard (Item : Player) return Boolean;

   --  Counts the pictures published: it changes whenever Current_Frame has a new one.
   --  @param Item The player.
   --  @return The count.
   function Serial (Item : Player) return Natural;

   --  The picture to show now.
   --  @param Item The player.
   --  @param Frame The latest picture, shared; empty before the first.
   procedure Current_Frame (Item : Player; Frame : out Videolib.Frames.Frame);

   --  Why the player Failed.
   --  @param Item The player.
   --  @return The status, or Ok.
   function Failure (Item : Player) return Status_Code;

private

   --  What the caller and the playing task share, and the task; completed in the body.
   type Control;
   type Control_Access is access Control;
   type Runner;
   type Runner_Access is access Runner;

   type Player is new Ada.Finalization.Limited_Controlled with record
      Link   : Control_Access;
      Worker : Runner_Access;
   end record;

   --  Stops what the object plays and releases it.
   --  @param Item The object being finalised.
   overriding procedure Finalize (Item : in out Player);

end Videolib.Players;

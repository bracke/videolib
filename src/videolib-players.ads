with Ada.Finalization;
with Ada.Strings.Unbounded;
with Imagelib;
with Audiolib.Descriptions;
with Videolib.Cards;
with Videolib.Feeds;
with Videolib.Filters;
with Videolib.Frames;
with Videolib.Timestamps;
with Videolib.Limits;
with Videolib.Subtitles.Drawing;
with Videolib.Subtitles.Pictures;
with Videolib.Subtitles.Scripts;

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
   --  Subtitles are off until one of the Show_Subtitles procedures chooses some. The pictures stay without them:
   --  Draw_Subtitles lays those of the picture shown over the RGBA image that the caller has rendered from it.
   --
   --  Pause, Resume, Seek and Stop take effect within a fiftieth of a second. A Player is stopped when it is
   --  finalised.

   --  What a Player is doing.
   --  @enum Idle Nothing is playing.
   --  @enum Playing The video is being shown, and its sound heard.
   --  @enum Paused Paused; Resume goes on from Position.
   --  @enum Ended Every picture was shown and all the sound heard; Resume starts again from the beginning.
   --  @enum Failed Reading, decoding, or an active output failed. See Failure for a stall or drain error.
   type Player_State is (Idle, Playing, Paused, Ended, Failed);

   --  A video being played on a task of its own.
   type Player is tagged limited private;

   --  A playing speed in quarters of the normal one: 4 is normal, 1 a quarter of it, 16 four times as fast.
   subtype Rate_Quarters is Positive range 1 .. 16;
   --  Output processing at the start of each synchronized run.
   --  @field Balance Negative favors the left channel, positive the right.
   --  @field Delay_Ms Positive delays the sound relative to the picture, in media milliseconds.
   --  @field Preserve_Pitch Use pitch-preserving time stretching.
   type Sound_Settings is record
      Balance : Integer range -100 .. 100 := 0;
      Delay_Ms : Integer range -500 .. 500 := 0;
      Preserve_Pitch : Boolean := True;
   end record;

   --  How loud the sound is played, in percent of its own level: 0 is silent, 100 unchanged.
   subtype Gain_Percent is Natural range 0 .. 100;

   --  Start playing a copy of a video in memory, stopping what Item played.
   --  @param Item The player.
   --  @param Data The video.
   --  @param Status Ok and Playing, or a status of Videolib.Playback.Open_Memory.
   --  @param Sound Whether its sound is played.
   --  @param Name_Shown The name the system shows for the sound.
   --  @param Bounds The limits.
   --  @param Filters What is done to the pictures (Videolib.Filters); by default interlaced video is deinterlaced.
   --  @param Card Whether the graphics card decodes (Videolib.Cards).
   procedure Play_Memory
     (Item       : in out Player;
      Data       : Byte_Array;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Card       : Videolib.Cards.Card_Use := Videolib.Cards.Off);

   --  Start playing a video file, stopping what Item played.
   --  @param Item The player.
   --  @param Path The file.
   --  @param Status Ok and Playing, or a status of Videolib.Playback.Open_File.
   --  @param Sound Whether its sound is played.
   --  @param Name_Shown The name the system shows for the sound.
   --  @param Bounds The limits.
   --  @param Filters What is done to the pictures (Videolib.Filters); by default interlaced video is deinterlaced.
   --  @param Card Whether the graphics card decodes (Videolib.Cards).
   --  @param Initial_Gain Output volume applied before the first sample.
   --  @param Initial_Position Positive values seek before any sample is played.
   --  @param Initial_Audio Choose this track before decoding, or No_Track for automatic selection.
   --  @param Initial_Device Native output ID for the first sample, empty for system default.
   --  @param Initial_Video Choose a validated video track before seeking or decoding.
   --  @param Initial_Speed Initial rate in quarter units.
   --  @param Tuning Output processing applied to the first samples.
   --  @param Drop_Late_Frames Skip overdue frames only if a replacement is already due.
   procedure Play_File
     (Item       : in out Player;
      Path       : String;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Card       : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      Initial_Gain : Gain_Percent := 100;
      Initial_Position : Tick := 0;
      Initial_Audio : Track_Id := No_Track;
      Initial_Device : String := "";
      Initial_Video : Track_Id := No_Track;
      Initial_Speed : Rate_Quarters := 4;
      Tuning : Sound_Settings := (others => <>);
      Drop_Late_Frames : Boolean := False);

   --  Controls acknowledged by the playback task.
   --  @enum Hold Pause playback.
   --  @enum Continue_Playing Resume from the displayed frame.
   --  @enum Seek_Exact Present the first frame at or after the requested time.
   --  @enum Advance Step one frame forward while paused.
   --  @enum Rewind_Frame Step one frame backward while paused.
   --  @enum Choose_Video Switch video track.
   --  @enum Choose_Audio Switch audio track or disable audio.
   --  @enum Change_Rate Set playback speed in quarter speed increments.
   --  @enum Change_Gain Set volume as a percentage.
   --  @enum Choose_Device Switch output after testing the new device.
   --  @enum Tune_Sound Reopen at the current picture with new output processing.
   type Control_Kind is
     (Hold, Continue_Playing, Seek_Exact, Advance, Rewind_Frame, Choose_Video,
      Choose_Audio, Change_Rate, Change_Gain, Choose_Device, Tune_Sound);

   --  Wait for the worker to apply a control. Call from a controller task.
   --  @param Item Open player.
   --  @param Action Control to apply.
   --  @param Status Result after publication. A five-second timeout covers acceptance and completion.
   --  On Timed_Out the player fails and requests shutdown. Stop before reuse.
   --  @param Position Target time in nanoseconds.
   --  @param Track Selected track identifier.
   --  @param Speed Rate in quarters.
   --  @param Volume Gain in percent.
   --  @param Device_Id Output name, empty for system default.
   --  @param Tuning New sound parameters for Tune_Sound.
   procedure Apply
     (Item : in out Player; Action : Control_Kind; Status : out Status_Code;
      Position : Tick := 0; Track : Track_Id := No_Track; Speed : Rate_Quarters := 4;
      Volume : Gain_Percent := 100; Device_Id : String := "";
      Tuning : Sound_Settings := (others => <>));

   --  Start playing packets that the caller supplies, stopping what Item played. While the feed has nothing yet, the
   --  picture stands and the player goes on when more comes. Subtitles inside a feed cannot be shown with
   --  Show_Subtitles, which reads a file.
   --  @param Item The player.
   --  @param Feed The packets, used by the player's task until Stop, the next video, or the end of Item: it must
   --  outlive that.
   --  @param Status Ok and Playing, or a status of Videolib.Playback.Open_Feed.
   --  @param Sound Whether its sound is played.
   --  @param Name_Shown The name the system shows for the sound.
   --  @param Bounds The limits.
   --  @param Filters What is done to the pictures (Videolib.Filters); by default interlaced video is deinterlaced.
   --  @param Card Whether the graphics card decodes (Videolib.Cards).
   procedure Play_Feed
     (Item       : in out Player;
      Feed       : aliased in out Videolib.Feeds.Packet_Feed'Class;
      Status     : out Status_Code;
      Sound      : Boolean := True;
      Name_Shown : String := "videolib";
      Bounds     : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Filters    : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Card       : Videolib.Cards.Card_Use := Videolib.Cards.Off);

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

   --  Session counters sampled by the playback task.
   --  @field Live Bytes charged to the reader and decoder.
   --  @field Peak Sum of the reader and decoder high water marks in bytes.
   --  @field Decoded Frames decoded.
   --  @field Presented Frames presented by playback.
   --  @field Dropped Frames discarded by playback.
   --  @field Buffered Video frames awaiting presentation.
   --  @field Channels Active decoder channel count.
   --  @field Speakers Positions reported by the audio decoder.
   type Session_Metrics is record
      Buffered : Natural := 0;
      Channels : Audiolib.Channel_Count := 0;
      Speakers : Audiolib.Descriptions.Position_Array := [others => Audiolib.Descriptions.Unassigned];
      Live, Peak : Byte_Count := 0;
      Decoded, Presented, Dropped : Natural_64 := 0;
   end record;

   --  Read the most recent session sample without accessing the decoder.
   --  @param Item The player.
   --  @return The sample, or zeroes before playback.
   function Metrics (Item : Player) return Session_Metrics;

   --  How far the video has got: where the sound heard is, while it is heard; else the picture shown.
   --  @param Item The player.
   --  @return Nanoseconds from the start.
   function Position (Item : Player) return Tick;

   --  Whether the sound is being heard through the system's sound output.
   --  @param Item The player.
   --  @return False for a silent video, no sound output, sound that cannot be decoded, or Sound False.
   function Sound_Heard (Item : Player) return Boolean;

   --  Detect a worker stuck during active output. An expired session
   --  reports Failed and Timed_Out and shuts down when host I/O returns.
   --  @param Item The player, called by the controller outside Apply.
   procedure Check_Output (Item : in out Player);

   --  Last device clock sample mapped to media time, before clamping to the video position.
   --  @param Item The player.
   --  @return Unknown until output is active or after a flush.
   function Audio_Position (Item : Player) return Videolib.Timestamps.Timestamp;

   --  The audio stream in delivery, or No_Track when disabled or unavailable.
   --  @param Item The player.
   --  @return The current audio track identifier.
   function Audio_Track (Item : Player) return Track_Id;

   --  Counts the pictures published: it changes whenever Current_Frame has a new one.
   --  @param Item The player.
   --  @return The count.
   function Serial (Item : Player) return Natural;

   --  The picture to show now.
   --  @param Item The player.
   --  @param Frame The latest picture, shared; empty before the first.
   procedure Current_Frame (Item : Player; Frame : out Videolib.Frames.Frame);

   --  Fetch the picture and its publication number under the same lock.
   --  @param Item The player.
   --  @param Frame The retained picture or a null frame.
   --  @param Number The serial belonging to Frame, zero if closed.
   procedure Current_Frame (Item : Player; Frame : out Videolib.Frames.Frame; Number : out Natural);

   --  Whether there are subtitles to draw.
   --  @enum Hidden None are chosen.
   --  @enum Loading They are being read from the file.
   --  @enum Shown Draw_Subtitles draws them.
   --  @enum Unavailable They could not be read; see Subtitle_Failure.
   type Subtitle_State is (Hidden, Loading, Shown, Unavailable);

   --  Show a track of the file being played: text, pictures, or the captions in a video track. The file is read for
   --  it on another task while the video plays; Subtitles tells when they are there. Text is drawn in the fonts of
   --  the file and of the system.
   --  @param Item The player; it plays a file.
   --  @param Track The track.
   --  @param Status Ok; Invalid_State when Item plays no file (for a video in memory, load them from it with
   --  Videolib.Subtitles and pass them to the other procedures).
   --  @param Service Which captions, or which page of DVB subtitles, as in Videolib.Subtitles.Drawing.Load_Track.
   procedure Show_Subtitles
     (Item : in out Player; Track : Track_Id; Status : out Status_Code; Service : Positive := 1);

   --  Show a script, such as one parsed from a file beside the video, in the fonts it brought and the system's.
   --  @param Item The player; not Idle, or nothing happens.
   --  @param Source The script.
   procedure Show_Subtitles (Item : in out Player; Source : Videolib.Subtitles.Scripts.Script);

   --  Show subtitles that are pictures.
   --  @param Item The player; not Idle, or nothing happens.
   --  @param Source The pictures.
   procedure Show_Subtitles (Item : in out Player; Source : Videolib.Subtitles.Pictures.Picture_Track);

   --  Show no subtitles; reading them ends.
   --  @param Item The player.
   procedure Hide_Subtitles (Item : in out Player);

   --  Whether there are subtitles.
   --  @param Item The player.
   --  @return The state.
   function Subtitles (Item : Player) return Subtitle_State;

   --  Why the subtitles are Unavailable.
   --  @param Item The player.
   --  @return The status, or Ok.
   function Subtitle_Failure (Item : Player) return Status_Code;

   --  Read the text of the currently loaded subtitles for an accessibility request.
   --  @param Item The player, called by one task at a time.
   --  @param Time Media timestamp after applying the subtitle offset.
   --  @param Limit Maximum returned bytes.
   --  @return Active plain UTF-8 text, empty while loading or hidden.
   function Subtitle_Text (Item : Player; Time : Tick; Limit : Positive := 4096) return String;

   --  Draw the subtitles for the time of Current_Frame on an image rendered from it, of any size.
   --  @param Item The player; called by one task at a time.
   --  @param Picture The image.
   --  @param Drawn Whether any were shown and drawn.
   --  @param Status Ok, also when there are none; Over_Limit or Cancelled as Videolib.Subtitles.Drawing.Draw.
   --  @param Options How to draw. A Video_Height of 0 is replaced by the frame's.
   --  @param At_Time Optional media time for the picture already retained by the caller.
   procedure Draw_Subtitles
     (Item    : in out Player;
      Picture : in out Imagelib.Image;
      Drawn   : out Boolean;
      Status  : out Status_Code;
      Options : Videolib.Subtitles.Drawing.Drawing_Options := Videolib.Subtitles.Drawing.Default_Options;
      At_Time : Videolib.Timestamps.Timestamp := (False, 0));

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

   --  The painter and the task that reads for it.
   type Subtitle_Work;
   type Subtitle_Access is access Subtitle_Work;

   type Player is new Ada.Finalization.Limited_Controlled with record
      Link   : Control_Access;
      Worker : Runner_Access;
      Words  : Subtitle_Access;
      --  The file played.
      Path   : Ada.Strings.Unbounded.Unbounded_String;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   end record;

   --  Stops what the object plays and releases it.
   --  @param Item The object being finalised.
   overriding procedure Finalize (Item : in out Player);

end Videolib.Players;

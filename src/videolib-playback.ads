with Audiolib.Buffers;
with Audiolib.Descriptions;
with Audiolib.Diagnostics;
with Videolib.Audio;
with Videolib.Cards;
with Videolib.Feeds;
with Videolib.Filters;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Subtitles;
with Videolib.Timestamps;
private with Ada.Finalization;
with Videolib.Decoders;
private with Videolib.Seeking;

package Videolib.Playback is

   --  @summary
   --  A playback session: one reader and one video decoder, a scheduler on a monotonic clock, commands and
   --  events, run synchronously by Poll or ahead of time by one worker task.
   --  @description
   --  A Session presents the frames of the selected video track at their presentation times. The caller
   --  calls Poll on its own thread; Poll gives the frame that became due, never one whose time has not
   --  come. A frame is due at Anchor_Clock + (PTS - Anchor_Media) / Rate on the session's clock, rounded up to
   --  the nanosecond. Gaps keep the last frame; a presentation time earlier than the previous one is a
   --  timeline discontinuity (the scheduler re-anchors and reports Clock_Discontinuity), as is a clock that
   --  goes backwards.
   --
   --  States: Closed; Ready after Open; Playing after Play; Paused after Pause (Play resumes, re-anchoring
   --  at the paused media time); Buffering while asynchronous decoding has fallen behind; Seeking during a
   --  seek, which then returns to Playing or Paused (Paused when the session was Ready, Stopped or Ended);
   --  Stopped after Stop (back at the first frame when the input is seekable, otherwise only Close is
   --  possible); Ended after the last frame was presented (and drained); Failed after a failure (the cause is
   --  Failure and a Decoder_Failure event). Commands in another state answer Invalid_State.
   --
   --  Rates are positive rationals from 1/4 to 4. Step_Forward and Step_Backward work while Paused; a
   --  backward step seeks (Videolib.Seeking), there is no backward decoding. Looping is the caller's choice
   --  (Session_Options.Looping) and needs a seekable input whose frames advance time; each repetition
   --  starts a new generation and re-anchors the clock. A GIF repetition count is applied only with
   --  Loop_As_Signalled.
   --
   --  Frames without a presentation time are not scheduled unless the caller gives a fallback rate: Poll
   --  then pauses the session and answers Timestamp_Unavailable, and Step_Forward still delivers them.
   --  Late frames are shown unless Drop is Drop_Late: then a due frame whose successor is also due is
   --  skipped (it was decoded; only its display is dropped) and counted in Frame_Dropped events.
   --
   --  Events are read with Next_Event, on the caller's thread; no caller code runs inside the library.
   --  Progress events are coalesced; when the queue holds Max_Events essential events, Poll and the
   --  commands answer Need_Output without acting until events are read.
   --
   --  When asynchronous decoding falls behind, the session is Buffering; a frame that arrives before its time
   --  keeps its time, a late one restarts the timeline from itself (late frames never make later frames
   --  early).
   --
   --  Asynchronous mode runs one worker task that owns the reader and the decoder: it decodes up to
   --  Ahead_Frames frames ahead into a bounded protected queue. Commands are carried out by the worker in
   --  order while the caller waits; every command that moves the position starts a new generation first, so
   --  frames produced for an older one are released and never shown. The frames, their order and their times
   --  are the same in both modes (only dropped displays may differ, by policy). Close cancels the worker,
   --  waits for it to end and releases everything except the frames the caller kept. A Session is controlled
   --  from one task; the clock must be safe to read from the worker.
   --
   --  A session never plays audio itself; Videolib.Players plays a video with its sound through audiolib, the
   --  pictures following the sound heard, for a caller that does not want to. A session is video-only unless an audio
   --  track is chosen (Session_Options.Audio or Select_Audio): its packets are then delivered by Next_Audio
   --  with their container timestamps, in container order, to an external consumer (Media gives the track's
   --  descriptor and codec configuration), or decoded by Next_Audio_Samples (Videolib.Audio, through
   --  audiolib) into samples placed on the media timeline. A consumer uses one of the two, never both: each
   --  takes packets from the same queue. The packets come from the same reading as the video: at most
   --  Max_Packet_Queue packets and Max_Compressed_Queue_Bytes bytes wait, and while they are full video
   --  production stops (Poll and the steps answer Need_Output) until the consumer takes some. Every seek,
   --  stop, track change and repetition, and every pause, resume and rate change starts a new audio
   --  generation, announced by an Audio_Flush event (discard everything queued) or an Audio_Timing event
   --  (keep the data, re-synchronise); no packet from before a flush is delivered after it.
   --
   --  With Audio_Clock set to an audio-master policy, the consumer reports its media position
   --  (Report_Audio_Clock) for the current audio generation, and the video timeline follows it: each report
   --  re-anchors the scheduler. Until the first report of a generation, and in Video_Clock mode, the
   --  session's own clock is used. A report earlier than the previous one is a Clock_Discontinuity. When no
   --  report arrives for Audio_Stall nanoseconds while playing, Audio_Master_Pause holds the presentation
   --  (Buffering) until the next report, and Audio_Master_Fallback continues on the session's clock and
   --  reports Audio_Clock_Lost (a later report takes over again).
   --
   --  Subtitles: Set_Subtitles attaches a Videolib.Subtitles.Cue_Track (parsed or loaded by the caller). The
   --  session follows the media time and reports a Cue_Change event whenever the set of active cues changes;
   --  every seek, stop, step back, track change, repetition and discontinuity starts a new cue generation
   --  and reports the active set again. Active_Cues gives the set, in the track's order.

   --  A session's state.
   --  @enum Closed Not open.
   --  @enum Ready Open; nothing presented.
   --  @enum Playing Frames are presented as they become due.
   --  @enum Paused The media time stands still.
   --  @enum Buffering Playing, but the next frame is not decoded yet (asynchronous mode).
   --  @enum Seeking A seek is in progress.
   --  @enum Stopped Stopped; Play starts from the first frame when the input is seekable.
   --  @enum Ended Every frame was presented.
   --  @enum Failed A failure; see Failure.
   type Playback_State is (Closed, Ready, Playing, Paused, Buffering, Seeking, Stopped, Ended, Failed);

   --  A monotonic clock in nanoseconds. Now must be safe to call from any task.
   type Clock is limited interface;

   --  The current time.
   --  @param Item The clock.
   --  @return Nanoseconds since an arbitrary origin; never decreasing for a real clock.
   function Now (Item : Clock) return Tick is abstract;

   --  A clock designated by a session.
   type Clock_Access is access all Clock'Class;

   --  Ada.Real_Time.
   type System_Clock is limited new Clock with null record;

   --  Ada.Real_Time.Clock in nanoseconds.
   --  @param Item The clock.
   --  @return The time.
   overriding function Now (Item : System_Clock) return Tick;

   --  A clock set by the caller (deterministic tests, offline rendering).
   type Manual_Clock is limited new Clock with private;

   --  The time last set.
   --  @param Item The clock.
   --  @return The time.
   overriding function Now (Item : Manual_Clock) return Tick;

   --  Set the time (it may go backwards, which a session reports as a discontinuity). Set and Advance are
   --  called from one task; Now may be read from any.
   --  @param Item The clock.
   --  @param Value The time.
   procedure Set (Item : in out Manual_Clock; Value : Tick);

   --  Advance the time.
   --  @param Item The clock.
   --  @param By Nanoseconds.
   procedure Advance (Item : in out Manual_Clock; By : Tick);

   --  How the session decodes.
   --  @enum Synchronous Poll and the commands decode on the caller's thread (the reference behaviour).
   --  @enum Asynchronous One worker task decodes ahead.
   type Execution_Mode is (Synchronous, Asynchronous);

   --  Whether the presentation repeats.
   --  @enum No_Loop Once (the default).
   --  @enum Loop_Times Loop_Count more times.
   --  @enum Loop_Forever Without end.
   --  @enum Loop_As_Signalled As the container signals (GIF): a finite count is the number of repetitions
   --  after the first showing; infinite repeats without end; nothing signalled plays once.
   type Loop_Mode is (No_Loop, Loop_Times, Loop_Forever, Loop_As_Signalled);

   --  What happens to frames presented late.
   --  @enum Show_Late Every frame is shown (the default).
   --  @enum Drop_Late A due frame is skipped when its successor is due too.
   type Drop_Policy is (Show_Late, Drop_Late);

   --  Which clock drives the presentation when an audio track is delivered.
   --  @enum Video_Clock The session's clock; audio reports are refused (the default).
   --  @enum Audio_Master_Pause The consumer's reports; a stalled consumer holds the presentation.
   --  @enum Audio_Master_Fallback The consumer's reports; a stalled consumer falls back to the session's
   --  clock with an Audio_Clock_Lost event.
   type Audio_Clock_Policy is (Video_Clock, Audio_Master_Pause, Audio_Master_Fallback);

   --  How a session runs.
   --  @field Mode Synchronous or asynchronous.
   --  @field Video The video track; No_Track selects the default one.
   --  @field Looping Repetition.
   --  @field Loop_Count Repetitions for Loop_Times.
   --  @field Drop The late-frame policy.
   --  @field Ahead_Frames Frames the asynchronous worker decodes ahead into its queue; the session holds at most
   --  two more itself (the next frame and the one after it), so Buffer_Depth stays at most Ahead_Frames + 2.
   --  @field Fallback_Rate_Numerator Frames per second numerator used for frames without times; 0 for none.
   --  @field Fallback_Rate_Denominator Its denominator.
   --  @field Audio An audio track whose packets Next_Audio delivers; No_Track for video only (the default).
   --  @field Audio_Output The channels Next_Audio_Samples gives: all of them in the codec's order (the default), in the
   --  order of a WAVE channel mask, or a mix to stereo or mono (Videolib.Audio).
   --  @field Audio_Clock The clock policy while audio is delivered.
   --  @field Audio_Stall Nanoseconds without a report after which an audio-master consumer counts as stalled.
   --  @field Decode_Workers The tasks that decode at the same time, the decoding task included (Videolib.Decoders):
   --  1 is the serial reference path. The session's tasks, the asynchronous worker and the decoder's
   --  Decode_Workers - 1 helpers, may not exceed Bounds.Max_Workers (Over_Limit at Open): with Max_Workers below
   --  its default, lower Decode_Workers too.
   --  @field Filters What is done to the frames before they are presented (Videolib.Filters); nothing by default.
   --  Frames they add are presented like others. After a seek the filters start anew with the frame found, and a
   --  step backward goes to the first picture made of the frame before. They have a memory limit of their own,
   --  Bounds.Max_Session_Memory once more, and work on the tasks Bounds.Max_Workers has left.
   --  @field Card Whether the graphics card decodes (Videolib.Cards); not by default. Require makes Open refuse
   --  a video that the card does not decode, with the reason among the diagnostics.
   type Session_Options is record
      Mode                      : Execution_Mode := Synchronous;
      Video                     : Track_Id := No_Track;
      Looping                   : Loop_Mode := No_Loop;
      Loop_Count                : Natural := 0;
      Drop                      : Drop_Policy := Show_Late;
      Ahead_Frames              : Positive := 3;
      Fallback_Rate_Numerator   : Natural := 0;
      Fallback_Rate_Denominator : Positive := 1;
      Audio                     : Track_Id := No_Track;
      Audio_Output              : Videolib.Audio.Channel_Output := Videolib.Audio.As_Coded;
      Audio_Clock               : Audio_Clock_Policy := Video_Clock;
      Audio_Stall               : Tick := 250_000_000;
      Decode_Workers            : Positive := 4;
      Filters                   : Videolib.Filters.Filter_List := Videolib.Filters.No_Filters;
      Card                      : Videolib.Cards.Card_Use := Videolib.Cards.Off;
   end record;

   --  The default options: synchronous, default track, no loop, every frame shown.
   Default_Options : constant Session_Options := (others => <>);

   --  What an event reports.
   --  @enum Opened The session opened.
   --  @enum State_Change The state changed (State is the new one; Status the cause when not Ok).
   --  @enum Format_Change The presented frame's format or size differs from the previous one.
   --  @enum Seek_Done A seek completed (Status, Position).
   --  @enum Decoder_Failure Reading or decoding failed (Status).
   --  @enum Progress The presented position (coalesced).
   --  @enum Track_Change The video track changed (Track).
   --  @enum Audio_Not_Decoded The input has audio, which the session neither delivers nor decodes until an audio
   --  track is chosen (Track: the first audio track).
   --  @enum Clock_Discontinuity The clock went backwards or the presentation times jumped back; re-anchored.
   --  @enum Frame_Dropped Late frames were skipped (Count: the total).
   --  @enum Stream_Ended The last frame was presented.
   --  @enum Loop_Restart The presentation started again (Count: repetitions so far).
   --  @enum Cue_Change The active subtitle cues changed or were re-evaluated (Count: the cue generation;
   --  coalesced).
   --  @enum Audio_Flush Queued audio is void: discard it (Count: the new audio generation).
   --  @enum Audio_Timing Pause, resume or a rate change: keep the audio, re-synchronise (Count: the new audio
   --  generation).
   --  @enum Audio_Clock_Lost The audio consumer stalled; the session's clock took over.
   type Event_Kind is
     (Opened, State_Change, Format_Change, Seek_Done, Decoder_Failure, Progress, Track_Change,
      Audio_Not_Decoded, Clock_Discontinuity, Frame_Dropped, Stream_Ended, Loop_Restart, Cue_Change,
      Audio_Flush, Audio_Timing, Audio_Clock_Lost);

   --  An event.
   --  @field Kind What happened.
   --  @field State The state after it.
   --  @field Status A status (Ok unless a failure or a refusal is reported).
   --  @field Position The media position in nanoseconds; may be unknown.
   --  @field Generation The session generation.
   --  @field Count A count (dropped frames, repetitions).
   --  @field Track A track.
   type Event is record
      Kind       : Event_Kind := Progress;
      State      : Playback_State := Closed;
      Status     : Status_Code := Ok;
      Position   : Videolib.Timestamps.Timestamp;
      Generation : Generation_Number := 0;
      Count      : Natural_64 := 0;
      Track      : Track_Id := No_Track;
   end record;

   --  Counters since Open.
   --  @field Presented Frames given by Poll and the steps.
   --  @field Dropped Frames skipped by Drop_Late.
   --  @field Decoded Frames received from the decoder.
   --  @field Loops Repetitions started.
   type Statistics is record
      Presented : Natural_64 := 0;
      Dropped   : Natural_64 := 0;
      Decoded   : Natural_64 := 0;
      Loops     : Natural_64 := 0;
   end record;

   --  A playback session.
   type Session is limited private;

   --  Open a file. The first frame is decoded here and kept for the first Poll, so that video in a variant of
   --  its codec that is not supported, which only its data shows, is refused now rather than when playing. Any
   --  other failure of the first frame (damaged data, a limit) is reported when it is presented, as for later
   --  frames.
   --  @param Item The session; Closed.
   --  @param Path The file.
   --  @param Status Ok, Invalid_State, Unsupported_Codec (no decodable video track), Unsupported_Profile or
   --  Unsupported_Feature (among others: a variant that is not supported), Invalid_Argument (options), or any
   --  status of opening and configuring.
   --  @param Options How the session runs.
   --  @param Bounds The limits for the reader, the decoder and the session.
   --  @param Time The clock; null for a System_Clock owned by the session.
   procedure Open_File
     (Item    : in out Session;
      Path    : String;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null);

   --  Open a caller's source. While a live source has nothing to give (Need_Input) the session is Buffering, and goes
   --  on when more comes. An operation that must find a frame at once, such as a step in synchronous mode, answers
   --  Need_Input; a seek waits for one, and fails with Timed_Out after a minute without anything new.
   --  @param Item The session; Closed.
   --  @param Source The open source, borrowed until Close; with an asynchronous session the worker reads it.
   --  @param Status As for Open_File.
   --  @param Options How the session runs.
   --  @param Bounds The limits.
   --  @param Time The clock; null for a System_Clock owned by the session.
   procedure Open_Source
     (Item    : in out Session;
      Source  : aliased in out Videolib.Sources.Source;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null);

   --  Open packets that the caller supplies; Buffering as for Open_Source.
   --  @param Item The session; Closed.
   --  @param Feed The packets, borrowed until Close; with an asynchronous session the worker calls it.
   --  @param Status As for Open_File.
   --  @param Options How the session runs.
   --  @param Bounds The limits.
   --  @param Time The clock; null for a System_Clock owned by the session.
   procedure Open_Feed
     (Item    : in out Session;
      Feed    : aliased in out Videolib.Feeds.Packet_Feed'Class;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null);

   --  Open a copy of bytes in memory.
   --  @param Item The session; Closed.
   --  @param Data The media.
   --  @param Status As for Open_File.
   --  @param Options How the session runs.
   --  @param Bounds The limits.
   --  @param Time The clock; null for a System_Clock owned by the session.
   procedure Open_Memory
     (Item    : in out Session;
      Data    : Byte_Array;
      Status  : out Status_Code;
      Options : Session_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Time    : Clock_Access := null);

   --  Start or resume.
   --  @param Item The session; Ready, Paused or Stopped (seekable).
   --  @param Status Ok, Invalid_State, Need_Output or a failure while restarting.
   procedure Play (Item : in out Session; Status : out Status_Code);

   --  Pause: the media time stands still.
   --  @param Item The session; Playing or Buffering.
   --  @param Status Ok, Invalid_State or Need_Output.
   procedure Pause (Item : in out Session; Status : out Status_Code);

   --  Stop: back to the first frame when the input is seekable.
   --  @param Item The session; Ready, Playing, Paused, Buffering or Ended.
   --  @param Status Ok, Invalid_State, Need_Output, or a failure of the seek.
   procedure Stop (Item : in out Session; Status : out Status_Code);

   --  Seek; the frame found becomes the presented frame.
   --  @param Item The session; Ready, Playing, Paused, Buffering, Stopped or Ended.
   --  @param Target The time in nanoseconds.
   --  @param Mode The seek mode (Videolib.Seeking).
   --  @param Frame The frame found, when Status is Ok.
   --  @param Status Ok; End_Of_Stream (no frame there; the session is Ended); a refusal (Not_Seekable,
   --  Invalid_State, Invalid_Argument, Timestamp_Unavailable: nothing changed); Need_Output; a failure (Failed).
   procedure Seek
     (Item   : in out Session;
      Target : Tick;
      Mode   : Videolib.Readers.Seek_Mode;
      Frame  : out Videolib.Frames.Frame;
      Status : out Status_Code);

   --  Change the rate, keeping the media time.
   --  @param Item The session; open.
   --  @param Numerator The rate numerator.
   --  @param Denominator The rate denominator; the rate must be within 1/4 and 4.
   --  @param Status Ok, Invalid_Argument or Invalid_State.
   procedure Set_Rate (Item : in out Session; Numerator, Denominator : Positive; Status : out Status_Code);

   --  The next frame while paused.
   --  @param Item The session; Paused.
   --  @param Frame The frame, when Status is Ok.
   --  @param Status Ok, End_Of_Stream (still Paused), Invalid_State, Need_Output or a failure.
   procedure Step_Forward (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code);

   --  The previous frame while paused.
   --  @param Item The session; Paused.
   --  @param Frame The frame, when Status is Ok.
   --  @param Status Ok, End_Of_Stream (at the first frame), Not_Seekable, Invalid_State, Need_Output or a
   --  failure.
   procedure Step_Backward (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code);

   --  Switch to another video track, at the current position when the input is seekable.
   --  @param Item The session; open, not Failed.
   --  @param Track A video track of the input.
   --  @param Status Ok, Invalid_Argument, Unsupported_Codec, Invalid_State, Need_Output or a failure.
   procedure Select_Video (Item : in out Session; Track : Track_Id; Status : out Status_Code);

   --  Choose the audio track whose packets Next_Audio delivers, or stop the delivery. The presentation
   --  continues at the presented frame (the input must then be seekable once a frame was produced).
   --  @param Item The session; not Closed, Failed or Seeking.
   --  @param Track An audio track of the media, or No_Track.
   --  @param Status Ok, Invalid_Argument (not an audio track), Not_Seekable, Invalid_State, Need_Output (events
   --  wait) or a failure (the session is then Failed).
   procedure Select_Audio (Item : in out Session; Track : Track_Id; Status : out Status_Code);

   --  The next packet of the delivered audio track.
   --  @param Item The session.
   --  @param Packet The packet when Status is Ok, with its container times.
   --  @param Audio_Gen The audio generation the packet belongs to.
   --  @param Status Ok, Would_Block (none decoded ahead yet), End_Of_Stream (no more packets until a
   --  reposition) or Invalid_State (closed, or no audio track delivered).
   procedure Next_Audio
     (Item      : in out Session;
      Packet    : out Videolib.Packets.Packet;
      Audio_Gen : out Generation_Number;
      Status    : out Status_Code);

   --  The next decoded samples of the delivered audio track, instead of its packets: the session decodes
   --  them with a Videolib.Audio decoder configured for the track, resets it at every Audio_Flush (the
   --  samples of a new generation start afresh, at the frame presented by what caused it) and keeps it across
   --  Audio_Timing. Packets that give no samples (a Vorbis priming packet, samples before time 0) are passed over.
   --  @param Item The session.
   --  @param Samples The decoded samples when Status is Ok (at least one frame).
   --  @param Start The media time in nanoseconds of their first frame.
   --  @param Audio_Gen The audio generation they belong to.
   --  @param Status Ok; Would_Block, End_Of_Stream or Invalid_State as for Next_Audio; Unsupported_Codec,
   --  Unsupported_Feature or Malformed when the track cannot be decoded (Audio_Diagnostics says why);
   --  Malformed, Truncated or Integrity_Error for a damaged packet, which is skipped (call again).
   procedure Next_Audio_Samples
     (Item      : in out Session;
      Samples   : in out Audiolib.Buffers.Buffer;
      Start     : out Tick;
      Audio_Gen : out Generation_Number;
      Status    : out Status_Code);

   --  Whether Audio_Format is known: Next_Audio_Samples configured a decoder for the delivered track.
   --  @param Item The session.
   --  @return True once configured.
   function Audio_Format_Known (Item : Session) return Boolean;

   --  The format of the samples Next_Audio_Samples gives: rate, channels, sample kind and positions.
   --  @param Item The session.
   --  @return The description.
   function Audio_Format (Item : Session) return Audiolib.Descriptions.Description
     with Pre => Audio_Format_Known (Item);

   --  The audio decoder's diagnostics of the last Next_Audio_Samples.
   --  @param Item The session.
   --  @return audiolib's diagnostics.
   function Audio_Diagnostics (Item : Session) return Audiolib.Diagnostics.Diagnostic_List;

   --  Report the audio consumer's media position: it acknowledges Audio_Gen and, under an audio-master
   --  policy, drives the presentation.
   --  @param Item The session.
   --  @param Audio_Gen The audio generation the consumer is playing.
   --  @param Position Its media position in nanoseconds.
   --  @param Status Ok; Invalid_Argument (Audio_Gen is not the current audio generation: read the events);
   --  Invalid_State (closed, failed, no audio delivered, or the Video_Clock policy).
   procedure Report_Audio_Clock
     (Item      : in out Session;
      Audio_Gen : Generation_Number;
      Position  : Tick;
      Status    : out Status_Code);

   --  Attach subtitle cues; they replace any attached before.
   --  @param Item The session; not Closed or Failed.
   --  @param Cues The cues.
   --  @param Status Ok or Invalid_State.
   procedure Set_Subtitles (Item : in out Session; Cues : Videolib.Subtitles.Cue_Track; Status : out Status_Code);

   --  Detach the subtitle cues.
   --  @param Item The session.
   procedure Clear_Subtitles (Item : in out Session);

   --  Present what has become due.
   --  @param Item The session.
   --  @param Frame The frame that became due, when Status is Ok.
   --  @param Status Ok (a new frame); Would_Block (nothing new: not playing, or the next frame is not due;
   --  see Next_Due); End_Of_Stream once Ended; Timestamp_Unavailable (paused: frames without times);
   --  Need_Output (read events first, or take audio packets: the audio queue is full); the failure once Failed;
   --  Invalid_State when Closed.
   procedure Poll (Item : in out Session; Frame : out Videolib.Frames.Frame; Status : out Status_Code);

   --  The next event.
   --  @param Item The session.
   --  @param Item_Event The event, when Status is Ok.
   --  @param Status Ok or Would_Block (none).
   procedure Next_Event (Item : in out Session; Item_Event : out Event; Status : out Status_Code);

   --  Close: cancel and join the worker, release the reader, the decoder and queued frames. Idempotent.
   --  @param Item The session.
   procedure Close (Item : in out Session);

   --  The state.
   --  @param Item The session.
   --  @return Its state.
   function State (Item : Session) return Playback_State;

   --  The cause of Failed.
   --  @param Item The session.
   --  @return The failure status, or Ok.
   function Failure (Item : Session) return Status_Code;

   --  The presented frame.
   --  @param Item The session.
   --  @return The frame, or the null frame.
   function Current (Item : Session) return Videolib.Frames.Frame;

   --  The presented frame's time.
   --  @param Item The session.
   --  @return Nanoseconds; unknown before the first frame.
   function Position (Item : Session) return Videolib.Timestamps.Timestamp;

   --  When the next frame is due on the session clock.
   --  @param Item The session.
   --  @return Nanoseconds; unknown when not playing or the next frame is not decoded yet.
   function Next_Due (Item : Session) return Videolib.Timestamps.Timestamp;

   --  The number of frames decoded ahead and not presented: the worker's queue and the session's next two.
   --  @param Item The session.
   --  @return The count.
   function Buffer_Depth (Item : Session) return Natural;

   --  Adjust asynchronous read-ahead within the session's output limit.
   --  Already decoded frames, including a frame in progress, drain normally.
   --  @param Item Open session.
   --  @param Frames Desired number of decoded frames ahead.
   procedure Set_Lookahead (Item : in out Session; Frames : Positive);

   --  The counters.
   --  @param Item The session.
   --  @return The counters.
   function Counters (Item : Session) return Statistics;

   --  The session generation: incremented by every seek, stop, track change and repetition.
   --  @param Item The session.
   --  @return The generation.
   function Generation (Item : Session) return Generation_Number;

   --  The input's description (as Videolib.Readers.Inspect gave it at Open).
   --  @param Item The session; open.
   --  @return The description.
   function Media (Item : Session) return Videolib.Metadata.Media_Info;

   --  The video track being presented.
   --  @param Item The session.
   --  @return The track, or No_Track.
   function Video_Track (Item : Session) return Track_Id;

   --  Whether the input has audio, which the session decodes only through Next_Audio_Samples for a chosen
   --  track.
   --  @param Item The session.
   --  @return True when an audio track is present.
   function Audio_Not_Decoded (Item : Session) return Boolean;

   --  The memory charged by the session's reader and decoder: frames decoded ahead, indexes, packets, and
   --  after Close only the frames the caller still holds.
   --  @param Item The session.
   --  @param Live Bytes charged now.
   --  @param Peak The highest charge of the reader plus that of the decoder.
   procedure Accounting (Item : Session; Live : out Byte_Count; Peak : out Byte_Count);

   --  Whether a worker task runs.
   --  @param Item The session.
   --  @return True in asynchronous mode while open.
   function Has_Worker (Item : Session) return Boolean;

   --  The tasks the session runs: its worker, if any, and the decoder's helper tasks.
   --  @param Item The session.
   --  @return The count, at most Bounds.Max_Workers; 0 when closed.
   function Tasks (Item : Session) return Natural;

   --  The audio track whose packets are delivered.
   --  @param Item The session.
   --  @return The track, or No_Track for video only.
   function Delivered_Audio (Item : Session) return Track_Id;

   --  The audio generation.
   --  @param Item The session.
   --  @return It.
   function Audio_Generation (Item : Session) return Generation_Number;

   --  Whether an audio consumer's reports drive the presentation now.
   --  @param Item The session.
   --  @return True under an audio-master policy after a report of the current generation, while not stalled
   --  into the fallback.
   function Audio_Master (Item : Session) return Boolean;

   --  The playback rate.
   --  @param Item The session.
   --  @param Numerator The rate's numerator.
   --  @param Denominator Its denominator.
   procedure Rate (Item : Session; Numerator, Denominator : out Positive);

   --  The subtitle cues active at the session's media time.
   --  @param Item The session.
   --  @return The cues; empty without subtitles.
   function Active_Cues (Item : Session) return Videolib.Subtitles.Cue_Vectors.Vector;

   --  The cue generation.
   --  @param Item The session.
   --  @return It.
   function Cue_Generation (Item : Session) return Generation_Number;

private

   type Manual_Clock is limited new Clock with record
      Value : Tick := 0 with Atomic;
   end record;

   --  What the producer put in the queue.
   --  Blocked_Item: nothing produced because the side (audio) queue is full.
   type Item_Kind is (Frame_Item, End_Item, Failure_Item, Blocked_Item);

   --  One produced item: a frame (Restart when it begins a repetition), the end, or a failure.
   type Queue_Item is record
      Kind     : Item_Kind := Frame_Item;
      Frame    : Videolib.Frames.Frame;
      Status   : Status_Code := Ok;
      Restart  : Boolean := False;
      Gen      : Generation_Number := 0;
      Index    : Natural_64 := 0;
   end record;

   --  The protected exchange between the caller and the worker, and the worker task (both in the body).
   type Exchange;
   type Exchange_Access is access Exchange;
   type Worker;
   type Worker_Access is access Worker;

   type Event_Array is array (Positive range <>) of Event;

   --  The producer: the reader, the decoder and the navigator, used by the caller (synchronous mode) or by
   --  the worker (asynchronous mode), never both.
   --  First_Item is what Open produced to see whether the video can be decoded; it is handed out first.
   type Producer is record
      Reader      : Videolib.Readers.Reader;
      Decoder     : Videolib.Decoders.Decoder;
      Workers     : Positive := 1;
      Card        : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      Navigator   : Videolib.Seeking.Navigator;
      Track       : Track_Id := No_Track;
      Loops_Done  : Natural := 0;
      First_Time  : Videolib.Timestamps.Timestamp;
      Last_Time   : Videolib.Timestamps.Timestamp;
      Advanced    : Boolean := False;
      Produced    : Natural_64 := 0;
      Restart     : Boolean := False;
      First_Item  : Queue_Item;
      Has_First   : Boolean := False;
      --  Filtering: whether there are filters; the frame after a loop that waits until they gave everything; that
      --  the next result is the first of a loop; that they were emptied early and start anew; and the time up to
      --  which results were presented already.
      Filtering   : Boolean := False;
      Chain       : Videolib.Filters.Chain;
      Parked      : Videolib.Frames.Frame;
      New_Loop    : Boolean := False;
      Cut         : Boolean := False;
      Skip_Until  : Videolib.Timestamps.Timestamp;
   end record;

   type Session is new Ada.Finalization.Limited_Controlled with record
      Current_State : Playback_State := Closed;
      Resume_To     : Playback_State := Paused;
      Failed_With   : Status_Code := Ok;
      Options       : Session_Options;
      Bounds        : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Info          : Videolib.Metadata.Media_Info;
      Make          : Producer;
      Shared        : Exchange_Access := null;
      Work          : Worker_Access := null;
      Token         : Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Own_Clock     : aliased System_Clock;
      Time          : Clock_Access := null;
      Next          : Queue_Item;
      Has_Next      : Boolean := False;
      After         : Queue_Item;
      Has_After     : Boolean := False;
      Next_Anchored : Boolean := False;
      Stop_Final    : Boolean := False;
      Shown_End     : Tick := 0;
      Shown_End_Known : Boolean := False;
      Shown_Layout  : Videolib.Frames.Frame_Info;
      Have_Shown_Layout : Boolean := False;
      Shown         : Videolib.Frames.Frame;
      Shown_Time    : Videolib.Timestamps.Timestamp;
      Fallback_Index : Natural_64 := 0;
      Anchor_Clock  : Tick := 0;
      Anchor_Media  : Tick := 0;
      Anchored      : Boolean := False;
      Paused_Media  : Tick := 0;
      Last_Now      : Tick := 0;
      Rate_N        : Positive := 1;
      Rate_D        : Positive := 1;
      Gen           : Generation_Number := 0;
      Stats         : Statistics;
      Events        : Event_Array (1 .. 264);
      Event_First   : Positive := 1;
      Event_Count   : Natural := 0;
      Event_Limit   : Positive := 256;
      Has_Audio     : Boolean := False;
      Audio_Track   : Track_Id := No_Track;
      Audio_Sel     : Track_Id := No_Track;
      Audio_Gen     : Generation_Number := 0;
      Audio_Acked   : Boolean := False;
      Audio_Report  : Tick := 0;
      Audio_Pos     : Tick := 0;
      Audio_Stalled : Boolean := False;
      Audio_Lost    : Boolean := False;
      Audio_Blocked : Boolean := False;
      Audio_Flushed : Generation_Number := 0;
      Audio_Start   : Videolib.Timestamps.Timestamp;
      Audio_Dec     : Videolib.Audio.Audio_Decoder;
      Audio_Drained : Boolean := False;                  --  what it held at the end has been given
      Audio_Dec_Gen : Generation_Number := 0;
      Audio_Dec_On  : Boolean := False;
      Cues          : Videolib.Subtitles.Cue_Track;
      Has_Cues      : Boolean := False;
      Cue_Gen       : Generation_Number := 0;
      Cue_Active    : Videolib.Subtitles.Cue_Vectors.Vector;
   end record;

   --  Closes the session.
   --  @param Item The session being finalized.
   overriding procedure Finalize (Item : in out Session);

end Videolib.Playback;

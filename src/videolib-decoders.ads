with Videolib.Cards;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Layers;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Tracks;
private with Ada.Containers.Doubly_Linked_Lists;
private with Ada.Finalization;
private with Videolib.Internal.Codecs;
private with Videolib.Internal.Worker_Pools;

package Videolib.Decoders is

   --  @summary
   --  Stateful video decoders: packets in decode order, frames out in presentation order.
   --  @description
   --  A Decoder is bound to one video track's configuration. Submit takes packets in decode order; Receive
   --  gives complete frames in presentation order, including frames delayed by reordering, which Drain
   --  releases at the end of the stream.
   --
   --  States: Unconfigured, then Ready after Configure, Decoding after the first packet, Draining after
   --  Drain, Ended once every delayed frame was received, and Failed after any fatal input, limit or
   --  cancellation error. Reset (any state but Unconfigured) clears all entropy, prediction and reference
   --  state and queued output, increments the generation and returns to Ready.
   --
   --  Submit consumes the packet on Ok; Need_Output means the output queue is full and the packet was not
   --  consumed (Receive, then submit it again). Receive gives one frame on Ok, Need_Input when more packets
   --  are needed, End_Of_Stream only after a completed drain, and the failure status once failed and empty.
   --  Frames queued before a failure are still delivered; no frame decoded after the failure is. Submit
   --  after Drain is Invalid_State until Reset. Invisible reference-only pictures update state without
   --  becoming frames; a missing reference or an unsupported parameter change fails deterministically and
   --  no replacement picture is ever synthesised.
   --
   --  Transport and program streams come from broadcasts and discs, where data gets lost. In them a damaged picture
   --  does not fail the decoder once a picture was decoded: it is noted in the diagnostics, counted by
   --  Damaged_Pictures, and dropped with the packets after it until decoding can start again. A packet marked
   --  Discontinuity completes the pictures before it and starts over.
   --
   --  A configuration change inside the stream is accepted only at a codec-safe boundary; the first frame
   --  in the new format is received with Format_Changed True. Returned frames are owned by the caller and
   --  stay valid after Reset and Close. A Decoder is used by one task at a time.
   --
   --  Workers: with Workers = 1 every picture is decoded on the calling task, the serial reference path. With
   --  more (4 by default), a codec that can split a picture along boundaries its specification makes
   --  independent (VP9 tile columns and loop filter rows, VP8 macroblock rows, FFV1 slices) runs
   --  the parts on Workers - 1 helper tasks started at Configure and on the caller, and stops them at Close; no
   --  task is created per frame or block. Decoded samples, times, statuses and diagnostics are the same for
   --  every worker count.
   --
   --  Motion JPEG pictures do not depend on each other, so the workers decode up to Workers of them at the same
   --  time: up to Workers - 1 frames are delayed until later packets, and Drain releases them. The frames,
   --  their order and the failure after them are those of one worker, but a damaged picture is reported by the
   --  Submit (or Drain) that comes to its turn, not by the one that took its packet. Each picture under way is
   --  charged its largest possible need; where Max_Session_Memory has no room for another, fewer are decoded at
   --  a time. Other codecs start no helper.

   --  A decoder's state.
   --  @enum Unconfigured Not configured, or closed.
   --  @enum Ready Configured; no packet yet since configuration or reset.
   --  @enum Decoding Packets are being decoded.
   --  @enum Draining Drain was called; delayed frames remain to receive.
   --  @enum Ended Every frame was received; Receive answers End_Of_Stream.
   --  @enum Failed A fatal error; Reset or Close.
   type Decoder_State is (Unconfigured, Ready, Decoding, Draining, Ended, Failed);

   --  A video decoder.
   type Decoder is limited private;

   --  Configure for a video track.
   --  @param Item The decoder; Unconfigured.
   --  @param Track The track's description (from Videolib.Readers or Videolib.Metadata).
   --  @param Container The container it came from, for binding-specific rules.
   --  @param Bounds The limits; decoded and reference surfaces and queued frames are charged here.
   --  @param Status Ok, Unsupported_Codec, Unsupported_Profile, Unsupported_Feature, Protected_Content,
   --  Malformed or Invalid_State.
   --  @param Token Cooperative cancellation for every later operation.
   --  @param Workers The most tasks that decode at the same time, the caller included; Workers - 1 above
   --  Bounds.Max_Workers is Over_Limit, so with Max_Workers below 3 Workers must be given. 1 suits a caller that
   --  wants a single frame.
   --  @param Card Whether to decode on the graphics card. With Prefer the diagnostics tell why it is not used, and with
   --  Require the status is then Unsupported_Feature or, where the memory limit is the reason, Over_Limit. What only
   --  shows in the stream is refused there.
   --  @param Layers What to decode of video that holds more than one version of its pictures.
   procedure Configure
     (Item      : in out Decoder;
      Track     : Videolib.Tracks.Track_Info;
      Container : Container_Kind;
      Bounds    : Videolib.Limits.Limit_Set;
      Status    : out Status_Code;
      Token     : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Workers   : Positive := 4;
      Card      : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      Layers    : Videolib.Layers.Layer_Choice := (others => <>));

   --  Whether the graphics card decodes the video at the moment. With Card => Prefer that shows once the first picture
   --  was submitted, and may change where the stream changes or the card fails.
   --  @param Item The decoder.
   --  @return True when it does.
   function On_Card (Item : Decoder) return Boolean;

   --  Submit one packet in decode order.
   --  @param Item The decoder; Ready or Decoding.
   --  @param Packet The packet; it must belong to the configured track.
   --  @param Status Ok (consumed), Need_Output (not consumed), Invalid_State, Invalid_Argument, or a
   --  fatal status (the decoder is then Failed).
   procedure Submit (Item : in out Decoder; Packet : Videolib.Packets.Packet; Status : out Status_Code);

   --  Receive the next frame in presentation order.
   --  @param Item The decoder.
   --  @param Frame The frame when Status is Ok; the null frame otherwise.
   --  @param Status Ok, Need_Input, End_Of_Stream, Invalid_State, or the failure status.
   procedure Receive (Item : in out Decoder; Frame : out Videolib.Frames.Frame; Status : out Status_Code);

   --  Receive, also telling whether the frame's format differs from the previous frame's.
   --  @param Item The decoder.
   --  @param Frame The frame when Status is Ok.
   --  @param Status As for the other Receive.
   --  @param Format_Changed True for the first frame of a new layout (and the first frame of all).
   procedure Receive
     (Item           : in out Decoder;
      Frame          : out Videolib.Frames.Frame;
      Status         : out Status_Code;
      Format_Changed : out Boolean);

   --  Complete the packets submitted so far without ending the input: with several Workers an MJPEG decoder may
   --  still be decoding up to Workers - 1 pictures, whose frames would come with later packets; they become
   --  receivable. Does nothing for the other codecs, or when nothing is under way.
   --  @param Item The decoder; Ready or Decoding.
   --  @param Status Ok, Invalid_State or a fatal status (the decoder is then Failed; frames completed before the
   --  failure stay receivable).
   procedure Catch_Up (Item : in out Decoder; Status : out Status_Code);

   --  Signal the end of input: delayed frames become receivable. Idempotent once begun.
   --  @param Item The decoder.
   --  @param Status Ok, Invalid_State (unconfigured or failed) or a fatal status.
   procedure Drain (Item : in out Decoder; Status : out Status_Code);

   --  Clear all decoding state and queued output; increments the generation.
   --  @param Item The decoder; configured.
   --  @param Status Ok or Invalid_State.
   procedure Reset (Item : in out Decoder; Status : out Status_Code);

   --  Release the decoder's internal state; it becomes Unconfigured. Frames already received stay valid.
   --  @param Item The decoder.
   procedure Close (Item : in out Decoder);

   --  The state.
   --  @param Item The decoder.
   --  @return Its state.
   function State (Item : Decoder) return Decoder_State;

   --  The generation, incremented by every Reset.
   --  @param Item The decoder.
   --  @return The generation.
   function Generation (Item : Decoder) return Generation_Number;

   --  Frames waiting to be received.
   --  @param Item The decoder.
   --  @return The count.
   function Queued (Item : Decoder) return Natural;

   --  The status that failed the decoder, or Ok.
   --  @param Item The decoder.
   --  @return The failure status.
   function Failure (Item : Decoder) return Status_Code;

   --  How often decoding stopped at a damaged picture and went on at a later one.
   --  @param Item The decoder.
   --  @return The count since Configure or Reset; always 0 but for transport and program streams.
   function Damaged_Pictures (Item : Decoder) return Natural_64;

   --  Diagnostics gathered since Configure or Reset.
   --  @param Item The decoder.
   --  @return The bounded list.
   function Diagnostics (Item : Decoder) return Videolib.Diagnostics.Diagnostic_List;

   --  The decoder's memory accounting: bytes charged now (queued and reference frames, retained caller
   --  frames, scratch) and the highest charge.
   --  @param Item The decoder.
   --  @param Live Bytes charged now.
   --  @param Peak The highest charge.
   procedure Accounting (Item : Decoder; Live : out Byte_Count; Peak : out Byte_Count);

   --  The configured track.
   --  @param Item The decoder.
   --  @return Its track identifier, or No_Track.
   function Track (Item : Decoder) return Track_Id;

   --  The helper tasks the decoder runs (0 on the serial path, for a codec without parallel parts, and
   --  when unconfigured).
   --  @param Item The decoder.
   --  @return The count.
   function Helper_Tasks (Item : Decoder) return Natural;

   --  The most parts of one picture that ran at the same time since Configure (0 without helper tasks).
   --  @param Item The decoder.
   --  @return The count.
   function Peak_Parallel_Parts (Item : Decoder) return Natural;

private
   package Frame_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Frames.Frame, Videolib.Frames."=");

   type Decoder is new Ada.Finalization.Limited_Controlled with record
      Current     : Decoder_State := Unconfigured;
      Codec       : Videolib.Internal.Codecs.Codec_Access := null;
      Env         : Videolib.Internal.Codecs.Environment;
      Config      : Videolib.Tracks.Track_Info;
      Queue       : Frame_Lists.List;
      Gen         : Generation_Number := 0;
      Sequence    : Natural_64 := 0;
      Failed_With : Status_Code := Ok;
      Have_Last   : Boolean := False;
      Tolerant    : Boolean := False;   --  the container is a transport or program stream
      Skipping    : Boolean := False;   --  packets are dropped up to the next access point
      Damaged     : Natural_64 := 0;
      Last_Layout : Videolib.Frames.Frame_Info;
      Pool        : Videolib.Internal.Worker_Pools.Pool_Access := null;
   end record;

   --  Closes the decoder and releases its queued frames.
   --  @param Item The decoder being finalized.
   overriding procedure Finalize (Item : in out Decoder);
end Videolib.Decoders;

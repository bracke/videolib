with Ada.Finalization;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Timestamps;
with Videolib.Tracks;
private with Ada.Containers.Doubly_Linked_Lists;

package Videolib.Seeking is

   --  @summary
   --  Frame-level seeking and stepping over a reader and a decoder.
   --  @description
   --  A Navigator tracks the presentation position of a reader and a decoder that the caller opened and
   --  configured for the reader's video track. Seek_Frame positions on a frame: the reader moves to the
   --  previous random-access point (or, for Next_Sync, the next one), the decoder is reset, packets of the
   --  decoder's track are decoded in decode order (pre-roll) and frames earlier than the target are discarded
   --  until the one the mode asks for. Step_Forward gives the next frame in presentation order, Step_Backward
   --  the previous one, by seeking again; there is no backward decoding. When decoding cannot start at the
   --  random-access point, because the file marks a picture that needs an earlier one, or starts later than the
   --  target, because the container knows no presentation times, Seek_Frame goes on to an earlier point (for
   --  Next_Sync to a later one).
   --
   --  Every operation is bounded: one call reads at most Max_Seek_Scan_Packets packets and Max_Seek_Scan_Bytes
   --  compressed bytes of pre-roll (Over_Limit beyond), and checks the cancellation token at every packet
   --  (Cancelled). A refusal made before anything moved (Invalid_Argument, Not_Seekable, Timestamp_Unavailable
   --  from the reader, Invalid_State) leaves the position as it was. Any failure after the reader moved leaves
   --  the Navigator at Unknown_Position: stepping is then Invalid_State until a successful Seek_Frame (or, when
   --  the reader failed too, until the reader is reopened).
   --
   --  A frame is never delivered from an older decoder or reader generation: when the caller reset the
   --  decoder or moved the reader behind the Navigator's back, the position becomes unknown. Frames given to
   --  the caller are owned by it. At most one decoded frame is held inside the Navigator (decoded during a
   --  backward step or a nearest-frame seek, to be delivered by the next forward step); it stays charged to the
   --  decoder's memory account until delivered, Forget or finalisation.
   --
   --  With a decoder that gives several views (Videolib.Layers), Seek_Frame and Step_Backward give the base view's
   --  frame, and forward steps the other views of the same time after it, which are then held as well.
   --
   --  Side packets: packets of other selected tracks (audio, for example) are dropped unless the caller
   --  names their tracks with Keep_Side_Packets; they are then kept in a bounded queue in container order
   --  for Take_Side_Packet. When the queue is full, Step_Forward answers Need_Output before reading another
   --  packet (the position is kept). During a seek or a backward step the queue is emptied first, its oldest
   --  packets give way when it is full, and afterwards packets ending at or before the frame found are
   --  dropped, except the last of them of an AAC track, whose blocks overlap.


   --  Where a Navigator is.
   --  @enum Not_Started Nothing delivered since the reader was opened (or positioned by the caller): the next
   --  forward step decodes from the reader's position.
   --  @enum At_Frame The last delivered frame is known (Time).
   --  @enum At_End Every frame was delivered; a forward step answers End_Of_Stream.
   --  @enum Unknown_Position A failure or a change made outside the Navigator; seek before stepping.
   type Position_State is (Not_Started, At_Frame, At_End, Unknown_Position);

   --  A position tracker; one per reader and decoder pair, used by one task at a time.
   type Navigator is limited private;

   --  Its state.
   --  @param Item The navigator.
   --  @return The state.
   function State (Item : Navigator) return Position_State;

   --  The presentation time of the last delivered frame.
   --  @param Item The navigator.
   --  @return Nanoseconds, floored; unknown unless At_Frame.
   function Time (Item : Navigator) return Videolib.Timestamps.Timestamp;

   --  Release what is held and return to Not_Started (after the caller opened or positioned the reader and
   --  reset the decoder itself). Queued side packets stay.
   --  @param Item The navigator.
   procedure Forget (Item : in out Navigator);

   --  Say how long to wait when a live source or a feed has nothing yet. Without it such an operation answers
   --  Need_Input, after which a seek has to be repeated.
   --  @param Item The navigator.
   --  @param Limit Seconds without anything new after which an operation answers Timed_Out; 0.0 for not waiting.
   procedure Set_Patience (Item : in out Navigator; Limit : Duration);

   --  Position on a frame.
   --  @param Item The navigator.
   --  @param Reader An open, seekable reader.
   --  @param Decoder A decoder configured for one of the reader's tracks.
   --  @param Target The requested time in nanoseconds.
   --  @param Mode Previous_Sync (the frame of the random-access point at or before Target), Next_Sync (that
   --  of the first one at or after it), Exact_At_Or_After (the first frame at or after Target) or Nearest_Frame
   --  (the frame nearest Target; a tie gives the earlier; beyond the last frame, the last frame).
   --  @param Frame The frame, when Status is Ok.
   --  @param Result The requested time, the random-access point used, the frame's time and whether it
   --  satisfies the mode exactly (for the sync modes: whether its time equals Target).
   --  @param Status Ok; End_Of_Stream when no frame satisfies the mode; Not_Seekable, Invalid_Argument,
   --  Invalid_State (reader or decoder not usable, decoder of another reader's track);
   --  Timestamp_Unavailable (a frame time needed is unknown); Over_Limit, Cancelled or a reader or decoder
   --  failure.
   --  @param Bounds The pre-roll limits.
   --  @param Token Cooperative cancellation.
   procedure Seek_Frame
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Target  : Tick;
      Mode    : Videolib.Readers.Seek_Mode;
      Frame   : out Videolib.Frames.Frame;
      Result  : out Videolib.Readers.Seek_Result;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  The next frame in presentation order.
   --  @param Item The navigator; not Unknown_Position.
   --  @param Reader The reader.
   --  @param Decoder The decoder.
   --  @param Frame The frame, when Status is Ok.
   --  @param Status Ok, End_Of_Stream (then At_End), Need_Output (the side queue is full; nothing moved),
   --  Invalid_State, Over_Limit, Cancelled or a failure.
   --  @param Bounds The limits on packets and bytes read to produce the frame.
   --  @param Token Cooperative cancellation.
   procedure Step_Forward
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Frame   : out Videolib.Frames.Frame;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  The frame before the last delivered one, found by seeking to earlier random-access points and decoding
   --  forward; the frame after it is held for the next forward step.
   --  @param Item The navigator; At_Frame.
   --  @param Reader The reader; seekable.
   --  @param Decoder The decoder.
   --  @param Frame The frame, when Status is Ok.
   --  @param Status Ok; End_Of_Stream when the last delivered frame is the first (the position is kept);
   --  Invalid_State, Not_Seekable, Timestamp_Unavailable, Over_Limit (all attempts together are bounded by
   --  Bounds), Cancelled or a failure.
   --  @param Bounds The pre-roll limits.
   --  @param Token Cooperative cancellation.
   procedure Step_Backward
     (Item    : in out Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Frame   : out Videolib.Frames.Frame;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Keep the packets of Tracks (other than the decoder's) for Take_Side_Packet. Replaces the previous set
   --  and empties the queue.
   --  @param Item The navigator.
   --  @param Tracks The tracks; empty to drop every other packet (the default).
   --  @param Capacity The most packets queued (at least 1 when Tracks is not empty).
   --  @param Max_Bytes The most payload bytes queued.
   procedure Keep_Side_Packets
     (Item      : in out Navigator;
      Tracks    : Videolib.Tracks.Track_Id_Vectors.Vector;
      Capacity  : Positive;
      Max_Bytes : Byte_Count);

   --  The number of queued side packets.
   --  @param Item The navigator.
   --  @return The count.
   function Side_Count (Item : Navigator) return Natural;

   --  Take the oldest side packet.
   --  @param Item The navigator.
   --  @param Packet The packet when Got.
   --  @param Got False when the queue is empty.
   procedure Take_Side_Packet (Item : in out Navigator; Packet : out Videolib.Packets.Packet; Got : out Boolean);

   --  Empty the side queue.
   --  @param Item The navigator.
   procedure Clear_Side_Packets (Item : in out Navigator);

   --  Whether the reader reported the end of its packets since the last seek.
   --  @param Item The navigator.
   --  @return True after End_Of_Stream from the reader.
   function Input_Ended (Item : Navigator) return Boolean;

   --  A frame's presentation time on the nanosecond timeline.
   --  @param Frame The frame.
   --  @return Nanoseconds, floored; unknown when the frame has no time or it does not fit.
   function Frame_Time (Frame : Videolib.Frames.Frame) return Videolib.Timestamps.Timestamp;

private

   --  Not vectors, which keep what is deleted from them until its place is taken again.
   package Frame_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Frames.Frame, Videolib.Frames."=");

   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");

   type Navigator is new Ada.Finalization.Limited_Controlled with record
      Current     : Position_State := Not_Started;
      Last_PTS    : Tick := 0;
      Last_Base   : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Nanoseconds;
      --  Frames decoded beyond the one delivered, in their order.
      Held        : Frame_Lists.List;
      Reader_Gen  : Generation_Number := 0;
      Decoder_Gen : Generation_Number := 0;
      Bound       : Boolean := False;
      Side_Tracks : Videolib.Tracks.Track_Id_Vectors.Vector;
      Side        : Packet_Lists.List;
      Side_Bytes  : Byte_Count := 0;
      Side_Limit  : Positive := 1;
      Side_Max    : Byte_Count := 0;
      In_Seek     : Boolean := False;
      Patience    : Duration := 0.0;
      Ended       : Boolean := False;
   end record;

   --  Releases the held frames.
   --  @param Item The navigator being finalized.
   overriding procedure Finalize (Item : in out Navigator);

end Videolib.Seeking;

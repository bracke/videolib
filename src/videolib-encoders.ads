with Videolib.Diagnostics;
with Videolib.Cards;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Tracks;
private with Ada.Containers.Doubly_Linked_Lists;
private with Ada.Finalization;
private with Videolib.Internal.Codecs;
private with Videolib.Internal.Encoders;
private with Videolib.Internal.Worker_Pools;

package Videolib.Encoders is

   --  @summary
   --  Video encoders: frames in the order they are shown in, packets out.
   --  @description
   --  An Encoder turns frames, from Videolib.Decoders, Videolib.Filters or made by the caller, into packets that
   --  Videolib.Writers puts into a file: Configure it with a description of the frames, give its Track to
   --  Writers.Add_Track, Submit the frames and write what Receive gives, then Drain and write the rest.
   --
   --  H.264, VP8 and VP9 predict pictures from others and are by far the smallest. They write 8 bits in 4:2:0, to which
   --  other formats are converted; RGB becomes YCbCr of the limited range. For H.264 this build must include it
   --  (Can_Encode tells), and width and height must be even.
   --
   --  A graphics card can encode H.264 in a fraction of the time, for packets that are larger at the same quality; see
   --  docs/GRAPHICS_CARD.md.
   --
   --  Raw video and FFV1 keep every sample. Motion JPEG and GIF do not: Motion JPEG converts to what JFIF prescribes,
   --  8 bits, full range and the matrix of BT.601, and GIF to 256 colours of sRGB for each picture, as it is displayed.
   --  Only the visible part of the frames is encoded. What a codec cannot hold is refused by Configure, unless the
   --  settings allow to leave it out.
   --
   --  All frames must be like the one Configure was shown: in size, pixel format, depth and colours. Their times must
   --  rise. The packets are the same for every number of workers. They come in the order of the frames, except those of
   --  H.264 with Between, which come in the order they are decoded in.
   --
   --  States, and Need_Input and Need_Output, are those of Videolib.Decoders: Submit answers Need_Output, and did not
   --  take the frame, while packets wait to be received. An Encoder is used by one task at a time.

   --  How much time to spend on small packets.
   --  @enum Fast FFV1: Golomb-Rice codes, for 8-bit samples. H.264, VP8 and VP9: a third to half of the time of Normal,
   --  for packets that are up to a quarter larger at the same quality.
   --  @enum Normal FFV1: the range coder.
   --  @enum Best H.264, VP8 and VP9: twice the time of Normal, for packets a few percent smaller. FFV1: the range coder
   --  with more contexts. Motion JPEG: Huffman tables made for every picture. GIF:
   --  only the pixels that change are stored, and the colours are chosen with more care; with Fast, with less.
   type Effort_Level is (Fast, Normal, Best);

   --  The profiles of H.264 that can be written.
   --  @enum Baseline_Profile For the simplest decoders: no arithmetic coding, no pictures predicted from later ones.
   --  @enum Main_Profile With both.
   --  @enum High_Profile Also with transforms of 8x8 samples; smallest, and played by nearly everything.
   type H264_Profile is (Baseline_Profile, Main_Profile, High_Profile);

   --  What is wanted. Codecs ignore what does not concern them.
   --  @field Codec AVC, VP8, VP9, Raw_Video, FFV1, MJPEG or GIF_Animation.
   --  @field Quality For H.264, VP8, VP9 and Motion JPEG, from 1 to 100; 100 loses least. The same number means about
   --  the same loss in the first three.
   --  @field Effort How much time to spend.
   --  @field Key_Interval For FFV1, H.264, VP8 and VP9: at least every how many pictures one can be decoded without
   --  those before. 0 is the usual value of the codec: 1 for FFV1, 250 for the others, which also begin anew when the
   --  scene changes.
   --  @field Slices For FFV1: into how many parts, at least, a picture is cut; they are encoded and decoded in
   --  parallel. 0 leaves it to the size of the picture.
   --  @field Rate_Known Whether Frame_Rate is meaningful.
   --  @field Frame_Rate Pictures per second. Told to the containers, and the times of frames that have none follow
   --  from it.
   --  @field Loops For GIF: how often the animation is shown; 0 without end.
   --  @field Dither For GIF: mix colours that are not among the 256 from those that are.
   --  @field Drop_Alpha Leave out alpha if the codec has none (Motion JPEG, H.264, VP8, VP9), instead of refusing the
   --  frames.
   --  @field Bit_Rate For H.264, VP8 and VP9: the bits per second to keep to on average; Quality is then not looked at,
   --  and Frame_Rate must be known. 0 gives every picture the same quality, whatever it takes.
   --  @field Profile For H.264: which decoders can play it.
   --  @field Between For H.264 and VP9: whether pictures may be predicted from later ones as well. The packets are then
   --  smaller, and come up to eight pictures later. Never with Baseline_Profile; VP8 ignores it.
   type Encoder_Settings is record
      Codec        : Codec_Id := FFV1;
      Quality      : Positive range 1 .. 100 := 90;
      Effort       : Effort_Level := Normal;
      Key_Interval : Natural := 0;
      Slices       : Natural range 0 .. 256 := 0;
      Rate_Known   : Boolean := False;
      Frame_Rate   : Ratio := (25, 1);
      Loops        : Natural range 0 .. 65_535 := 0;
      Dither       : Boolean := False;
      Drop_Alpha   : Boolean := False;
      Bit_Rate     : Natural_64 := 0;
      Profile      : H264_Profile := High_Profile;
      Between      : Boolean := True;
   end record;

   --  An encoder's state.
   --  @enum Unconfigured Not configured, or closed.
   --  @enum Ready Configured; no frame yet.
   --  @enum Encoding Frames are being encoded.
   --  @enum Draining Drain was called; packets remain to be received.
   --  @enum Ended Every packet was received; Receive answers End_Of_Stream.
   --  @enum Failed A fatal error; Close.
   type Encoder_State is (Unconfigured, Ready, Encoding, Draining, Ended, Failed);

   --  A video encoder.
   type Encoder is limited private;

   --  Whether there is an encoder for a codec.
   --  @param Codec The codec.
   --  @return True for those that Encoder_Settings names.
   function Can_Encode (Codec : Codec_Id) return Boolean;

   --  Prepare for frames.
   --  @param Item The encoder; Unconfigured.
   --  @param Like What the frames are like, as Videolib.Frames.Info tells of the first one.
   --  @param Settings What is wanted.
   --  @param Bounds The limits; the encoder's storage and the packets not received yet are charged here.
   --  @param Status Ok, Unsupported_Codec, Unsupported_Feature (Diagnostics says what cannot be encoded),
   --  Invalid_Argument, Over_Limit, Out_Of_Memory or Invalid_State.
   --  @param Token Cooperative cancellation for every later operation.
   --  @param Workers The most tasks that encode at the same time, the caller included; Workers - 1 above
   --  Bounds.Max_Workers is Over_Limit. The rows of a picture are shared among them; Motion JPEG encodes so many
   --  pictures at once, and its packets come up to Workers - 1 pictures later.
   --  @param Card Whether to encode H.264 on the graphics card (Videolib.Cards). With Prefer the processor encodes what
   --  the card cannot, and goes on when the card stops working; Diagnostics says so. With Require Configure answers
   --  Unsupported_Feature or Over_Limit then, and a card that stops working ends the encoder with Io_Error. Packets
   --  come up to ten pictures later.
   procedure Configure
     (Item     : in out Encoder;
      Like     : Videolib.Frames.Frame_Info;
      Settings : Encoder_Settings;
      Bounds   : Videolib.Limits.Limit_Set;
      Status   : out Status_Code;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Workers  : Positive := 4;
      Card     : Videolib.Cards.Card_Use := Videolib.Cards.Off);

   --  The description of the stream, for Videolib.Writers and Videolib.Decoders.
   --  @param Item The encoder; configured.
   --  @return The track; its Id is 1, which is also the packets' track.
   function Track (Item : Encoder) return Videolib.Tracks.Track_Info
     with Pre => State (Item) /= Unconfigured;

   --  Give the next frame.
   --  @param Item The encoder; Ready or Encoding.
   --  @param Frame The frame.
   --  @param Status Ok (taken); Need_Output (not taken); Unsupported_Feature for a frame unlike the first and
   --  Timestamp_Unavailable or Invalid_Argument for one without a usable time (not taken, and the encoder goes on);
   --  Invalid_State; or a fatal status (the encoder is then Failed).
   procedure Submit (Item : in out Encoder; Frame : Videolib.Frames.Frame; Status : out Status_Code);

   --  Receive the next packet, in the order they are decoded in.
   --  @param Item The encoder.
   --  @param Packet The packet when Status is Ok; the null packet otherwise.
   --  @param Status Ok, Need_Input, End_Of_Stream, Invalid_State, or the failure status.
   procedure Receive (Item : in out Encoder; Packet : out Videolib.Packets.Packet; Status : out Status_Code);

   --  Signal that no more frames come: the packets that are left become receivable.
   --  @param Item The encoder.
   --  @param Status Ok, Invalid_State or a fatal status.
   procedure Drain (Item : in out Encoder; Status : out Status_Code);

   --  Release everything; the encoder becomes Unconfigured. Packets already received stay valid.
   --  @param Item The encoder.
   procedure Close (Item : in out Encoder);

   --  The state.
   --  @param Item The encoder.
   --  @return Its state.
   function State (Item : Encoder) return Encoder_State;

   --  Diagnostics gathered since Configure, also by one that failed.
   --  @param Item The encoder.
   --  @return The bounded list.
   function Diagnostics (Item : Encoder) return Videolib.Diagnostics.Diagnostic_List;

   --  Whether the graphics card encodes the frames now.
   --  @param Item The encoder.
   --  @return False also after the card stopped working, and when Item is not configured.
   function On_Card (Item : Encoder) return Boolean;

   --  The helper tasks the encoder runs.
   --  @param Item The encoder.
   --  @return The count; 0 for a codec that has no use for them.
   function Helper_Tasks (Item : Encoder) return Natural;

   --  The encoder's memory accounting.
   --  @param Item The encoder.
   --  @param Live Bytes charged now.
   --  @param Peak The highest charge.
   procedure Accounting (Item : Encoder; Live : out Byte_Count; Peak : out Byte_Count);

private

   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");

   --  The times of a picture whose packet has not come.
   type Moment is record
      Picture  : Natural_64 := 0;
      Time     : Tick := 0;
      Length   : Tick := 0;
      Has_End  : Boolean := False;
   end record;

   package Moment_Lists is new Ada.Containers.Doubly_Linked_Lists (Moment);

   type Encoder is new Ada.Finalization.Limited_Controlled with record
      Current     : Encoder_State := Unconfigured;
      Coder       : Videolib.Internal.Encoders.Encoder_Access := null;
      Env         : Videolib.Internal.Codecs.Environment;
      Like        : Videolib.Frames.Frame_Info;
      Settings    : Encoder_Settings;
      Description : Videolib.Tracks.Track_Info;
      Queue       : Packet_Lists.List;
      Moments     : Moment_Lists.List;
      Waiting     : Moment_Lists.List;   --  whose times are still to be used for decoding, if the order changes
      Reordering  : Natural := 0;
      Taken       : Natural_64 := 0;
      Given       : Natural_64 := 0;
      Last_Time   : Tick := 0;
      Failed_With : Status_Code := Ok;
      Pool        : Videolib.Internal.Worker_Pools.Pool_Access := null;
   end record;

   --  Closes the encoder.
   --  @param Item The encoder being finalized.
   overriding procedure Finalize (Item : in out Encoder);

end Videolib.Encoders;

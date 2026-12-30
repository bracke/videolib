with Videolib.Frames;
with Videolib.Internal.Codecs;
with Videolib.Internal.Byte_Lists;
with Videolib.Tracks;

--  What the encoders of all codecs have in common. Videolib.Encoders checks the pictures, queues the packets and gives
--  them their times; a Video_Encoder turns pictures into the bytes of its codec.
package Videolib.Internal.Encoders is

   --  How much time to spend on small packets.
   type Effort is (Fast, Normal, Best);

   --  What the caller wants, checked.
   --  @field Quality 1 to 100, for codecs that lose something.
   --  @field Effort_Level How much time to spend.
   --  @field Key_Interval Every how many pictures one can be decoded by itself; 1 for all.
   --  @field Slices How many parts a picture has at least, 0 for the encoder's choice.
   --  @field Loops How often an animation is shown, 0 without end.
   --  @field Dither Whether colours that a palette lacks are mixed from its neighbours.
   --  @field Drop_Alpha Whether alpha is left out where the codec has none.
   type Plan is record
      Quality      : Positive := 90;
      Effort_Level : Effort := Normal;
      Key_Interval : Positive := 1;
      Slices       : Natural := 0;
      Loops        : Natural := 0;
      Dither       : Boolean := False;
      Drop_Alpha   : Boolean := False;
   end record;

   --  Where packets go.
   type Packet_Sink is limited interface;

   --  A packet is complete.
   --  @param Sink Where to.
   --  @param Data Its bytes.
   --  @param Picture The number of the picture it holds, counting those given to Encode from 0.
   --  @param Key Whether decoding can start at it.
   --  @param Length How long it is shown in the time base of the pictures, or -1 for as long as the picture says.
   procedure Emit
     (Sink    : in out Packet_Sink;
      Data    : Byte_Lists.Byte_List;
      Picture : Natural_64;
      Key     : Boolean;
      Length  : Tick := -1) is abstract;

   type Video_Encoder is abstract tagged limited null record;
   type Encoder_Access is access Video_Encoder'Class;

   --  Prepare for pictures like Like.
   --  @param Coder The encoder.
   --  @param Like What the pictures are like; its visible part is encoded.
   --  @param Want What is wanted.
   --  @param Env Memory, limits, cancellation, diagnostics and helper tasks.
   --  @param Track The description of the stream: codec, private data, pixel format and colours are to be set; the
   --  rest is there.
   --  @param Status Ok or why the pictures cannot be encoded.
   procedure Configure
     (Coder  : in out Video_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code) is abstract;

   --  Encode a picture. Packets may come later, but in the order of the pictures.
   procedure Encode
     (Coder  : in out Video_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code) is abstract;

   --  Give the packets that are left.
   procedure Flush
     (Coder  : in out Video_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code) is abstract;

   procedure Close (Coder : in out Video_Encoder) is abstract;

   --  Whether helper tasks are of use to it.
   function Uses_Workers (Coder : Video_Encoder) return Boolean is (False);

end Videolib.Internal.Encoders;

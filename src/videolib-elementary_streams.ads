with Videolib.Limits;
with Videolib.Packets;
with Videolib.Timestamps;
with Videolib.Tracks;
private with Videolib.Internal.MPEG_Units;

package Videolib.Elementary_Streams is

   --  @summary
   --  Pictures and sound frames out of a plain stream of coded bytes.
   --  @description
   --  Some transports, such as RTP, carry the bytes of a coded stream without saying where each picture ends or which
   --  one decoding can start with. A Cutter takes those bytes as they come, with a time wherever one is known, and
   --  gives packets for Videolib.Decoders, Videolib.Audio or a Videolib.Feeds.Packet_Feed. A picture is complete when
   --  the next one begins. Times count in 1/90000 s; a packet without a time of its own gets the one that follows from
   --  those before it.

   --  What the bytes are.
   --  @enum MPEG_Video MPEG-1 or MPEG-2 pictures.
   --  @enum MPEG4_Video MPEG-4 Part 2 pictures.
   --  @enum AVC_Video H.264 units behind start codes (Annex B).
   --  @enum MPEG_Sound Frames of MPEG audio, layers I to III.
   --  @enum LATM_Sound AAC in LATM elements, each behind a LOAS header.
   type Stream_Form is (MPEG_Video, MPEG4_Video, AVC_Video, MPEG_Sound, LATM_Sound);

   --  Of what packets' times count.
   Time_Base : constant Videolib.Timestamps.Time_Base := (Numerator => 1, Denominator => 90_000);

   --  Cuts one stream.
   type Cutter is limited private;

   --  Prepare a cutter.
   --  @param Item The cutter; what it held is dropped.
   --  @param Form What the bytes are.
   --  @param Track The track that the packets name.
   --  @param Bounds Max_Packet_Bytes bounds a packet, and Max_Session_Memory everything the cutter holds.
   procedure Start
     (Item   : in out Cutter;
      Form   : Stream_Form;
      Track  : Track_Id;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Tell what was agreed on outside the stream. Not needed for a stream that tells it itself.
   --  @param Item The cutter, just started.
   --  @param Setup For AVC_Video the parameter sets behind start codes, for LATM_Sound the StreamMuxConfig; nothing is
   --  done for other forms, whose headers can be fed.
   --  @param Status Ok or Out_Of_Memory.
   procedure Prepare (Item : in out Cutter; Setup : Byte_Array; Status : out Status_Code);

   --  Tell the time of the first picture or sound frame that starts from here on.
   --  @param Item The cutter.
   --  @param Time When it is shown or heard.
   procedure Mark (Item : in out Cutter; Time : Tick);

   --  Append bytes.
   --  @param Item The cutter.
   --  @param Data The bytes.
   --  @param Status Ok, Over_Limit when a picture exceeds its limit, or Out_Of_Memory.
   procedure Feed (Item : in out Cutter; Data : Byte_Array; Status : out Status_Code);

   --  Bytes are missing here: drop what is incomplete, and go on where decoding can start. Times are
   --  not known then until a packet has one that Mark told.
   --  @param Item The cutter.
   procedure Interrupt (Item : in out Cutter);

   --  Take the next packet.
   --  @param Item The cutter.
   --  @param Final Whether no more bytes come.
   --  @param Packet The packet when Found. One after an Interrupt has Discontinuity set.
   --  @param Found Whether one was complete.
   --  @param Status Ok, Over_Limit or Out_Of_Memory.
   procedure Take
     (Item   : in out Cutter;
      Final  : Boolean;
      Packet : out Videolib.Packets.Packet;
      Found  : out Boolean;
      Status : out Status_Code);

   --  Whether enough was seen to describe the stream.
   --  @param Item The cutter.
   --  @return True once Description is complete.
   function Is_Known (Item : Cutter) return Boolean;

   --  The track that the packets make.
   --  @param Item The cutter.
   --  @return Its description, with Codec_Private; Support is Ok when it is known and else Malformed.
   function Description (Item : Cutter) return Videolib.Tracks.Track_Info;

   --  Drop everything and give the memory back.
   --  @param Item The cutter.
   procedure Clear (Item : in out Cutter);

private

   type Cutter is limited record
      Track : Track_Id := No_Track;
      Form  : Stream_Form := MPEG_Video;
      Core  : Videolib.Internal.MPEG_Units.Cutter;
   end record;

end Videolib.Elementary_Streams;

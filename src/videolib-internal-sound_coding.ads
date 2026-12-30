with Audiolib.Buffers;
with Audiolib.Encoders;
with Videolib.Audio;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Tracks;

--  @summary
--  Sound tracks encoded again.
--  @description
--  A Coder decodes the packets of a sound track and encodes the samples as one stream without gaps: where the track
--  has none, silence is put in, and where packets overlap, samples are left out. Packets of the new stream get their
--  times from the number of samples before them, so that nothing drifts.
package Videolib.Internal.Sound_Coding is

   type Codec_List is array (Positive range <>) of Codec_Id;

   --  What is wanted.
   --  @field Container The container the track is for.
   --  @field Bit_Rate Bits per second for the codecs that lose something; 0 for the usual rate.
   --  @field Output The channels.
   --  @field First Where the new track begins, in the time of the old one.
   --  @field Last Where it ends.
   --  @field Max_Packet The most bytes of a packet.
   type Wish is record
      Container  : Container_Kind := Matroska;
      Bit_Rate   : Natural := 0;
      Effort     : Audiolib.Encoders.Effort_Level := Audiolib.Encoders.Normal;
      Output     : Videolib.Audio.Channel_Output := Videolib.Audio.As_Coded;
      First      : Tick := 0;
      Last       : Tick := Tick'Last;
      Max_Packet : Byte_Count := 32 * 1024 * 1024;
      Token      : Videolib.Limits.Cancellation_Token;
   end record;

   type Coder is limited private;

   --  Prepare for a track.
   --  @param Track The track.
   --  @param First Its first packet, or null when none is at hand.
   --  @param Codecs The codecs to choose from; the first that can hold the sound and that the container takes.
   --  @param Status Ok; what the decoder answered; or what the last of Codecs was refused with.
   procedure Open
     (Item   : in out Coder;
      Track  : Videolib.Tracks.Track_Info;
      First  : Videolib.Packets.Packet;
      Codecs : Codec_List;
      Want   : Wish;
      Status : out Status_Code);

   --  The description of the new track, whose number and that of the packets are the old ones.
   function Track (Item : Coder) return Videolib.Tracks.Track_Info;

   --  Encode a packet of the old track. Damaged ones are counted, and silence takes their place.
   --  @param Status Ok; Unsupported_Feature when the sound changes its rate or channels; Cancelled; Over_Limit;
   --  Out_Of_Memory.
   procedure Put
     (Item   : in out Coder;
      Packet : Videolib.Packets.Packet;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : out Status_Code);

   --  Encode what is left.
   procedure Finish
     (Item   : in out Coder;
      Sink   : not null access procedure (Packet : Videolib.Packets.Packet);
      Status : out Status_Code);

   --  Whether the end that was wanted is reached.
   function Ended (Item : Coder) return Boolean;

   --  The packets that could not be decoded.
   function Damaged (Item : Coder) return Natural_64;

private

   --  @field Given The samples of a channel that the encoder got.
   --  @field Told The samples that its packets stand for, with those that a decoder leaves out at the start.
   --  @field Base_Place Base_Time is the time of this sample of the stream, in the new time base.
   --  @field Next_Place From here on Next_Time counts.
   --  @field Skew Is added to the times of the old track.
   type Coder is limited record
      Decoder    : Videolib.Audio.Audio_Decoder;
      Encoder    : Audiolib.Encoders.Encoder;
      Sound      : Audiolib.Buffers.Buffer;
      Room       : Audiolib.Buffers.Buffer;
      Settings   : Audiolib.Encoders.Settings;
      Want       : Wish;
      Result     : Videolib.Tracks.Track_Info;
      Out_Rate   : Positive_64 := 1;
      Begun      : Boolean := False;
      Done       : Boolean := False;
      Began      : Tick := 0;
      Given      : Tick := 0;
      Told       : Tick := 0;
      Base_Place : Tick := 0;
      Base_Time  : Tick := 0;
      Next_Known : Boolean := False;
      Next_Place : Tick := 0;
      Next_Time  : Tick := 0;
      Skew       : Tick := 0;
      Bad        : Natural_64 := 0;
   end record;

   function Track (Item : Coder) return Videolib.Tracks.Track_Info is (Item.Result);

   function Ended (Item : Coder) return Boolean is (Item.Done);

   function Damaged (Item : Coder) return Natural_64 is (Item.Bad);

end Videolib.Internal.Sound_Coding;

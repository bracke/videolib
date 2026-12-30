with Videolib.Packets;
with Videolib.Timestamps;
with Videolib.Tracks;

--  @summary
--  How much of an audio track a seek decodes before the samples it wants.
--  @description
--  The packets of some codecs need earlier ones: AAC, AC-3 and DTS blocks overlap the next one, MPEG audio filters
--  remember the frame before, and the data of an MP3 frame may start in earlier frames (its bit reservoir). A
--  container walks back over that many packets; Videolib.Audio decodes them without delivering their samples.
package Videolib.Internal.Audio_Lead is

   use type Byte;

   --  What remains to be walked back over.
   --  @field Packets Whole packets, which are decoded and dropped.
   --  @field Bytes Then packets with this much data together, which the first of the dropped ones may refer to.
   --  @field Overhead The bytes of a packet that are not data: header, checksum and side information.
   --  @field Start Whether the first packet given must be one that decoding can start at (Starts).
   type Lead is record
      Packets  : Natural := 0;
      Bytes    : Natural := 0;
      Overhead : Natural := 0;
      Start    : Boolean := False;
   end record;

   --  Whether decoding can start only at certain packets of a track, as in Extended HE-AAC (object type 42).
   --  @param Track The track.
   --  @return True when it can; Lead.Start is then to be set.
   function Starts_Seldom (Track : Videolib.Tracks.Track_Info) return Boolean;

   --  Whether a packet of such a track needs none before it: usacIndependencyFlag, its first bit (ISO/IEC 23003-3).
   --  @param First The first byte of the packet.
   --  @return True when decoding can start there.
   function Starts (First : Byte) return Boolean is (First >= 128);

   --  The lead of a codec.
   --  @param Codec The track's codec.
   --  @param Rate The sampling rate in hertz, 0 when it is unknown.
   --  @param Mono Whether the track has one channel.
   --  @param Cut Whether packets are pieces of a stream that start inside frames (AVI): one more is needed then.
   --  @param History The packets that the decoder of AAC, DTS, TrueHD, MLP, Speex or AMR needs before the packet it
   --  is to decode exactly (History).
   --  @return The lead; nothing for a codec whose packets stand alone, and for Opus, whose container says it.
   function Lead_Of (Codec : Codec_Id; Rate : Natural_64; Mono : Boolean; Cut : Boolean := False;
                     History : Positive := 1) return Lead is
     (if Cut then (declare Whole : constant Lead := Lead_Of (Codec, Rate, Mono, History => History);
                   begin (Whole with delta Packets => Whole.Packets + (if Whole.Packets > 0 then 1 else 0)))
      else (case Codec is
         when AAC | DTS | TrueHD | MLP | Speex | AMR_NB | AMR_WB | WMA .. WMA_Voice =>
           (Packets => History, others => <>),
         when AC3 | EAC3 | MP2 | Nellymoser => (Packets => 1, others => <>),
         --  MPEG-2 frames of Layer III are half as long as those of MPEG-1, and refer back half as far.
         when MP3 =>
           (if Rate in 1 .. 31_999
            then (Packets => 2, Bytes => 255, Overhead => 6 + (if Mono then 9 else 17), Start => False)
            else (Packets => 1, Bytes => 511, Overhead => 6 + (if Mono then 17 else 32), Start => False)),
         when others => (others => <>)));

   --  The AudioSpecificConfig in an "esds" box: the DecoderSpecificInfo of the first elementary stream's decoder
   --  configuration (ISO/IEC 14496-1 section 7.2.6).
   --  @param Box The payload of the box, from its version on.
   --  @return The configuration; empty when the descriptors do not hold one.
   function Specific_Configuration (Box : Byte_Array) return Byte_Array;

   --  How many packets an AAC decoder needs before one it is to decode exactly: Long Term Prediction reads the last two
   --  blocks of output, and what a wrong start left there is gone after 128; the predictors of the Main profile settle
   --  when the stream resets them, all within 300 blocks; the merge filter of Scalable Sampling Rate reaches back two.
   --  A decoder of MLP and TrueHD can begin at every 128th access unit at the latest.
   --  The predictors of a DTS stream that keeps them from frame to frame fade in about 24 frames. Band replication
   --  holds its last parameters and codes levels as differences in time: 32 blocks bring at least one full set. The
   --  filters of Speex forget what came before within half a second, the predictors of AMR within two. Packets
   --  of TTA and WavPack need no others but are so long, a second and more, that the
   --  one a seek ends in has to be found: 2 brings it.
   --  @param Track The track.
   --  Frames of Windows Media Audio end in the next packet and overlap the ones around them.
   --  @return The number of packets: 3 for Windows Media Audio; 32 for DTS and the Low Complexity profile of AAC and
   --  Extended HE-AAC where they have band replication or may have it, 8 for Extended HE-AAC without it, 128 for TrueHD
   --  and MLP, 25 for Speex, 100 for AMR, 2 for TTA and WavPack, 1 for that profile otherwise and for other codecs.
   function History (Track : Videolib.Tracks.Track_Info) return Positive;

   --  The usual length of a packet of a codec with a History.
   --  @param Track The track: AAC, DTS, TrueHD, MLP, Speex, AMR, TTA, WavPack or Windows Media Audio.
   --  @return Its samples for each channel, counted at the rate of the track: 2048 for AAC with band replication whose
   --  container gives the rate of the output; a DTS frame may be longer or shorter, and a WavPack
   --  packet, which says how long it is, is never longer but mostly shorter. For Windows Media Audio it is what its
   --  size and bit rate make. Extended HE-AAC states its length: 768,
   --  1024, 2048 or 4096.
   function Packet_Samples (Track : Videolib.Tracks.Track_Info) return Positive;

   --  The longest History.
   Max_History : constant := 360;

   --  When a packet ends.
   --  @param Packet The packet; not null.
   --  @return The presentation time of its end in nanoseconds; unknown when its time or duration is.
   function End_Of (Packet : Videolib.Packets.Packet) return Videolib.Timestamps.Timestamp;

   --  Whether another packet is needed.
   --  @param Item The lead.
   --  @return True when it is not yet complete.
   function Needed (Item : Lead) return Boolean is
     (Item.Packets > 0 or else Item.Bytes > 0 or else Item.Start);

   --  Walk back over one packet.
   --  @param Item The lead.
   --  @param Size The size of the packet in bytes, with its headers.
   --  @param First The first byte of the packet; only looked at when Item.Start is set.
   procedure Take (Item : in out Lead; Size : Natural_64; First : Byte := Byte'Last) with Pre => Needed (Item);

end Videolib.Internal.Audio_Lead;

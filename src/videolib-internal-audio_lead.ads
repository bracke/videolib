--  @summary
--  How much of an audio track a seek decodes before the samples it wants.
--  @description
--  The packets of some codecs need earlier ones: AAC and AC-3 blocks overlap the next one, MPEG audio filters
--  remember the frame before, and the data of an MP3 frame may start in earlier frames (its bit reservoir). A
--  container walks back over that many packets; Videolib.Audio decodes them without delivering their samples.
package Videolib.Internal.Audio_Lead is

   pragma Preelaborate;

   --  What remains to be walked back over.
   --  @field Packets Whole packets, which are decoded and dropped.
   --  @field Bytes Then packets with this much data together, which the first of the dropped ones may refer to.
   --  @field Overhead The bytes of a packet that are not data: header, checksum and side information.
   type Lead is record
      Packets  : Natural := 0;
      Bytes    : Natural := 0;
      Overhead : Natural := 0;
   end record;

   --  The lead of a codec.
   --  @param Codec The track's codec.
   --  @param Rate The sampling rate in hertz, 0 when it is unknown.
   --  @param Mono Whether the track has one channel.
   --  @param Cut Whether packets are pieces of a stream that start inside frames (AVI): one more is needed then.
   --  @return The lead; nothing for a codec whose packets stand alone, and for Opus, whose container says it.
   function Lead_Of (Codec : Codec_Id; Rate : Natural_64; Mono : Boolean; Cut : Boolean := False) return Lead is
     (if Cut then (declare Whole : constant Lead := Lead_Of (Codec, Rate, Mono);
                   begin (Whole with delta Packets => Whole.Packets + (if Whole.Packets > 0 then 1 else 0)))
      else (case Codec is
         when AAC | AC3 | EAC3 | MP2 => (Packets => 1, others => 0),
         --  MPEG-2 frames of Layer III are half as long as those of MPEG-1, and refer back half as far.
         when MP3 =>
           (if Rate in 1 .. 31_999 then (Packets => 2, Bytes => 255, Overhead => 6 + (if Mono then 9 else 17))
            else (Packets => 1, Bytes => 511, Overhead => 6 + (if Mono then 17 else 32))),
         when others => (others => 0)));

   --  Whether another packet is needed.
   --  @param Item The lead.
   --  @return True when it is not yet complete.
   function Needed (Item : Lead) return Boolean is (Item.Packets > 0 or else Item.Bytes > 0);

   --  Walk back over one packet.
   --  @param Item The lead.
   --  @param Size The size of the packet in bytes, with its headers.
   procedure Take (Item : in out Lead; Size : Natural_64) with Pre => Needed (Item);

end Videolib.Internal.Audio_Lead;

package Videolib.Sound_Frames is

   --  @summary
   --  Frames of compressed sound that follow each other without a container.
   --  @description
   --  Some transports carry sound as bare frames, each with a header of its own: AAC with ADTS headers, MPEG audio of
   --  the layers I to III, AC-3 and Enhanced AC-3. Read tells what the header at some place says, so that a caller can
   --  build packets for a Videolib.Feeds.Packet_Feed from them.

   --  What a header says.
   --  @field Valid Whether there is a header.
   --  @field Codec The codec.
   --  @field Bytes The length of the frame with its header.
   --  @field Header The bytes before the data that a decoder gets; not 0 for ADTS only.
   --  @field Samples Samples of each channel.
   --  @field Rate Samples per second.
   --  @field Channels The channels, low-frequency ones included; 0 when an AAC frame lists them itself.
   --  @field Setup For ADTS the equal AudioSpecificConfig, which is the Codec_Private of AAC.
   type Frame_Info is record
      Valid    : Boolean := False;
      Codec    : Codec_Id := Unknown_Codec;
      Bytes    : Natural := 0;
      Header   : Natural := 0;
      Samples  : Natural := 0;
      Rate     : Natural := 0;
      Channels : Natural := 0;
      Setup    : Byte_Array (1 .. 2) := [others => 0];
   end record;

   --  Read the header at the start of some bytes.
   --  @param Data The bytes; 24 of them always suffice.
   --  @return What it says; not Valid when no known header starts there. An ADTS frame of several blocks is not Valid.
   function Read (Data : Byte_Array) return Frame_Info;

   --  How a track of such frames names its codec, for Videolib.Tracks.Track_Info.Codec_Tag; Videolib.Audio needs it.
   --  @param Codec The codec of the frames.
   --  @return The name; empty for a codec that Read does not know.
   function Codec_Tag (Codec : Codec_Id) return String is
     (case Codec is
         when AAC    => "A_AAC",
         when MP1    => "A_MPEG/L1",
         when MP2    => "A_MPEG/L2",
         when MP3    => "A_MPEG/L3",
         when AC3    => "A_AC3",
         when EAC3   => "A_EAC3",
         when others => "");

end Videolib.Sound_Frames;

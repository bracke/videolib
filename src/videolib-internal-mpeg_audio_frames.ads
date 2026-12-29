--  @summary
--  Headers of the sound frames that MPEG transport and program streams carry.
--  @description
--  Such streams are cut into packets without regard to sound frames; their headers tell where frames start, how long
--  they are and what they hold. MPEG audio: ISO/IEC 11172-3 section 2.4.1.3 with the low sampling rates of ISO/IEC
--  13818-3; AAC with ADTS headers: ISO/IEC 13818-7 section 6.2; AC-3 and Enhanced AC-3: ETSI TS 102 366 sections 4.3,
--  4.4.1 and E.1.2; DTS: ETSI TS 102 114 sections 5.3 and 7.4; MLP and Dolby TrueHD: docs/STANDARDS.md.
package Videolib.Internal.MPEG_Audio_Frames is

   --  The formats told apart by their headers.
   type Frame_Format is (MPEG_Audio, ADTS, AC3, DTS, MLP_Units);

   --  The most header bytes Read_Frame looks at.
   Header_Bytes : constant := 24;

   --  The fewest header bytes Read_Frame needs.
   --  @param Format The format.
   --  @return The number of bytes.
   function Least_Bytes (Format : Frame_Format) return Positive is
     (case Format is when MPEG_Audio => 4, when ADTS => 7, when AC3 => 7, when DTS => 12, when MLP_Units => 8);

   --  What a header says.
   --  @field Valid Whether it is a header.
   --  @field Codec The codec: MP1, MP2 or MP3; AAC; AC3 or EAC3; DTS; TrueHD or MLP, unknown for a unit without a major
   --  sync.
   --  @field Bytes The length of the frame with its header.
   --  @field Samples Samples of each channel.
   --  @field Rate Samples per second.
   --  @field Channels The channels, low-frequency ones included; 0 when an AAC frame lists them itself.
   --  @field Header The bytes before the data (ADTS).
   --  @field Blocks Raw data blocks (ADTS).
   --  @field Setup The AudioSpecificConfig equal to an ADTS header.
   --  @field Dependent Whether the frame extends the one before it (a dependent substream of Enhanced AC-3).
   --  @field Lone Whether it is a DTS extension substream, which can be a frame of its own: DTS Express and some
   --  lossless streams have no core. Channels is 0 then, and Rate, that of the clock its Samples are counted in, may be
   --  0 too.
   --  @field Streams The substreams of an access unit of MLP or TrueHD with a major sync; 0 for others, whose Rate and
   --  Samples are 0 too.
   type Frame_Shape is record
      Valid     : Boolean := False;
      Codec     : Codec_Id := Unknown_Codec;
      Bytes     : Natural := 0;
      Samples   : Natural := 0;
      Rate      : Natural := 0;
      Channels  : Natural := 0;
      Header    : Natural := 0;
      Blocks    : Positive := 1;
      Setup     : Byte_Array (1 .. 2) := [others => 0];
      Dependent : Boolean := False;
      Lone      : Boolean := False;
      Streams   : Natural := 0;
   end record;

   --  Read the header at the start of Data.
   --  @param Format The format.
   --  @param Data The bytes from the header on; fewer than Least_Bytes make no header.
   --  @param Streams For MLP_Units the substreams that the last major sync told; 0 accepts only a unit with one, as
   --  others have no mark, just a parity over their lengths.
   --  @return What it says.
   function Read_Frame (Format : Frame_Format; Data : Byte_Array; Streams : Natural := 0) return Frame_Shape;

   --  The length of the DTS extension substream at the start of Data (ETSI TS 102 114 section 7.4.1).
   --  @param Data At least 10 bytes.
   --  @return Its length in bytes; 0 when none starts here.
   function Extension_Bytes (Data : Byte_Array) return Natural;

   --  The number of that substream: those of one frame count up.
   --  @param Data At least 6 bytes of a substream.
   --  @return Its number.
   function Extension_Index (Data : Byte_Array) return Natural;

end Videolib.Internal.MPEG_Audio_Frames;

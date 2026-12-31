with Videolib.Internal.Byte_Lists;
with Videolib.Tracks;

--  What a coded stream is, whatever container it comes from: every container keeps the headers of a codec in a form of
--  its own, and some change its packets. A Form holds them in one form, from which the writers make theirs.
package Videolib.Internal.Stream_Forms is

   use type Byte_Offset;

   --  How PCM samples are stored.
   --  @enum Not_PCM It is something else.
   --  @enum Signed Two's complement.
   --  @enum Unsigned Offset binary (8 bits).
   --  @enum Float IEEE 754.
   --  @enum A_Law G.711 A-law.
   --  @enum Mu_Law G.711 mu-law.
   type PCM_Kind is (Not_PCM, Signed, Unsigned, Float, A_Law, Mu_Law);

   --  A stream.
   --  @field Codec The codec.
   --  @field Four_CC The four characters that AVI has or would have for it (video); else spaces.
   --  @field Setup The headers. H.264: avcC. MPEG-1, MPEG-2: sequence headers. MPEG-4 Part 2: object headers. AAC: the
   --  AudioSpecificConfig. Opus: OpusHead. FLAC: "fLaC" and its blocks. ALAC: the 24 or more bytes of the cookie. VC-1:
   --  the four bytes of the simple profiles or the headers behind start codes. FFV1: the configuration record. Vorbis
   --  and Theora: the three headers as Matroska stores them. Others: as they come.
   --  @field Unit_Length The bytes of the lengths before H.264 units; 0 when they have start codes.
   --  @field Wave The WAVEFORMATEX with its extension, when the container had one.
   --  @field Samples How PCM samples are stored.
   --  @field Bits Bits of a PCM sample as stored.
   --  @field Big_Endian Whether they start with the most significant byte.
   --  @field Varied For H.264: whether With_Lengths met parameter sets that Setup does not have.
   type Form is limited record
      Codec       : Codec_Id := Unknown_Codec;
      Four_CC     : String (1 .. 4) := "    ";
      Setup       : Byte_Lists.Byte_List;
      Unit_Length : Natural range 0 .. 4 := 0;
      Wave        : Byte_Lists.Byte_List;
      Samples     : PCM_Kind := Not_PCM;
      Bits        : Natural := 0;
      Big_Endian  : Boolean := False;
      Varied      : Boolean := False;
   end record;

   --  Find out what a track holds.
   --  @param Track The track as a reader describes it.
   --  @param First The first packets of the track that decoding can start at; headers are looked for there when the
   --  container has none. May be empty.
   --  @param Result The form.
   --  @param Status Ok; Malformed when the headers can't be read; Unsupported_Codec for a codec that has no form.
   procedure Describe
     (Track  : Videolib.Tracks.Track_Info;
      First  : Byte_Array;
      Result : in out Form;
      Status : out Status_Code);

   --  Find the next unit behind a start code (00 00 01).
   --  @param Data The bytes.
   --  @param From Where to look from; afterwards behind the unit.
   --  @param First The first byte behind the start code.
   --  @param Last The last byte of the unit, without zeros that belong to the next start code.
   --  @param Found Whether there was one.
   procedure Next_Unit
     (Data : Byte_Array; From : in out Byte_Offset; First, Last : out Byte_Offset; Found : out Boolean);

   --  Go through the units of an H.264 packet; empty ones are passed over.
   --  @param Data The packet.
   --  @param Size The bytes of the lengths before units; 0 for start codes.
   --  @param Process Called with every unit.
   --  @param Good Whether the lengths fit.
   procedure For_Units
     (Data    : Byte_Array;
      Size    : Natural;
      Process : not null access procedure (Unit : Byte_Array);
      Good    : out Boolean);

   --  Go through the parameter sets of an avcC record.
   --  @param Setup The record.
   --  @param Process Called with every set.
   --  @param Good Whether it could be read.
   procedure For_Sets
     (Setup : Byte_Array; Process : not null access procedure (Unit : Byte_Array); Good : out Boolean);

   --  Give H.264 units lengths of 4 bytes. Access unit delimiters, filler and parameter sets that Item.Setup has are
   --  left out; but once the stream had others, all sets stay, as they may put the first ones back in force.
   --  @param Item The form; the packets come in the order of decoding.
   --  @param Data The packet in the form's own framing.
   --  @param Result The packet; what it held is dropped.
   --  @param Status Ok or Malformed.
   procedure With_Lengths
     (Item   : in out Form;
      Data   : Byte_Array;
      Result : in out Byte_Lists.Byte_List;
      Status : out Status_Code);

   --  Give H.264 units start codes, with an access unit delimiter before them.
   --  @param Item The form.
   --  @param Data The packet in the form's own framing.
   --  @param Key Whether decoding can start at it: parameter sets are put before it when it has none.
   --  @param Result The packet; what it held is dropped.
   --  @param Status Ok or Malformed.
   procedure With_Start_Codes
     (Item : Form; Data : Byte_Array; Key : Boolean; Result : in out Byte_Lists.Byte_List; Status : out Status_Code);

   --  The headers of an MPEG-1, MPEG-2, MPEG-4 Part 2 or VC-1 picture that its first bytes hold.
   --  @param Codec The codec.
   --  @param Data The packet.
   --  @return The bytes before the picture, or before the group of pictures; empty when it has no such headers.
   function Leading_Headers (Codec : Codec_Id; Data : Byte_Array) return Byte_Array;

   --  Where the setup of the other views of multiview H.264, or of the higher layers of scalable H.264, stands behind
   --  an avcC record.
   --  @param Setup The record, and perhaps an mvcC or svcC box after it.
   --  @return The first byte of the box; the place after the last byte when there is none.
   function Views_Setup (Setup : Byte_Array) return Byte_Offset;

   --  Whether two sets of headers make a decoder do the same.
   --  @param Left A form.
   --  @param Right Another.
   --  @return True when streams of both can follow each other in one track.
   function Same (Left, Right : Form) return Boolean;

end Videolib.Internal.Stream_Forms;

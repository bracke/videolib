--  @summary
--  Writes ASF files (ASF specification 01.20.03) from media objects, for tests.
--  @description
--  A test writer with every layout of the data packets that the format has: single payloads, several in a packet,
--  objects that run across packets, small objects packed together, and sound spread against losses.
package Videolib_Fixtures.ASF is

   --  What a stream is.
   --  @enum Picture Video, with a BITMAPINFOHEADER.
   --  @enum Sound Audio, with a WAVEFORMATEX.
   --  @enum Command Script commands.
   type Stream_Kind is (Picture, Sound, Command);

   --  A stream.
   --  @field Number Its number, 1 to 127.
   --  @field Kind What it is.
   --  @field Tag The four letters of a picture's format.
   --  @field Width The width.
   --  @field Height The height.
   --  @field Setup What follows the BITMAPINFOHEADER, or the whole WAVEFORMATEX.
   --  @field Frame_Time The time of a picture in 100 ns for an extended description; 0 for none.
   --  @field Bit_Rate The bit rate of the extended description.
   --  @field Name The name in the extended description.
   --  @field Inside Whether the description of the stream is inside the extended one.
   --  @field Offset The stream's time offset in milliseconds.
   --  @field Locked Whether the stream is marked as encrypted.
   --  @field Aspect_X, Aspect_Y The shape of a pixel; 0 for none.
   --  @field Span How many of its packets sound is spread over; 1 for none.
   --  @field Portion The size of a packet that is spread.
   --  @field Piece The size of a piece of it.
   type Stream is record
      Number     : Positive := 1;
      Kind       : Stream_Kind := Picture;
      Tag        : String (1 .. 4) := "WMV1";
      Width      : Positive := 128;
      Height     : Positive := 96;
      Setup      : Byte_Vectors.Vector;
      Frame_Time : Natural := 0;
      Bit_Rate   : Natural := 0;
      Name       : String (1 .. 4) := "main";
      Inside     : Boolean := False;
      Offset     : Natural := 0;
      Locked     : Boolean := False;
      Aspect_X   : Natural := 0;
      Aspect_Y   : Natural := 0;
      Span       : Positive := 1;
      Portion    : Positive := 1;
      Piece      : Positive := 1;
   end record;
   type Stream_List is array (Positive range <>) of Stream;

   --  A media object: a picture or a block of sound.
   --  @field Source The stream's index.
   --  @field Time Its time in milliseconds, without the preroll.
   --  @field Key Whether it is a key frame.
   --  @field Data Its bytes.
   type Media_Object is record
      Source : Positive := 1;
      Time   : Natural := 0;
      Key    : Boolean := True;
      Data   : Byte_Vectors.Vector;
   end record;
   package Object_Vectors is new Ada.Containers.Vectors (Positive, Media_Object);

   --  How the payloads are laid out.
   --  @enum Single One payload in a packet, the rest padding.
   --  @enum Several As many as fit.
   --  @enum Packed Runs of small objects of a stream in one payload.
   type Layout is (Single, Several, Packed);

   --  An index behind the packets.
   type Index_Kind is (None, Simple, Common, Wrong);

   --  Marks of digital rights management.
   --  @enum Old The Content Encryption Object.
   --  @enum Extended The Extended Content Encryption Object.
   --  @enum Advanced The Advanced Content Encryption Object, for the first stream.
   type Lock_Kind is (Open, Old, Extended, Advanced);

   --  The file.
   --  @field Packets The layout of the payloads.
   --  @field Packet_Size The size of a data packet.
   --  @field Preroll The preroll in milliseconds.
   --  @field Correction Whether every packet begins with error correction data.
   --  @field Lengths Whether every packet states its length.
   --  @field Index The index behind the packets.
   --  @field Lock The protection.
   --  @field Live Whether the file is a broadcast, of which no sizes are known.
   --  @field Title The title; none if empty.
   --  @field Marker Whether there is a marker at 40 ms, with the title as its text.
   --  @field Strange Whether an object that no specification has stands before the packets.
   type Shape is record
      Packets     : Layout := Several;
      Packet_Size : Positive := 1_400;
      Preroll     : Natural := 3_000;
      Correction  : Boolean := True;
      Lengths     : Boolean := False;
      Index       : Index_Kind := None;
      Lock        : Lock_Kind := Open;
      Live        : Boolean := False;
      Title       : access constant String := null;
      Marker      : Boolean := False;
      Strange     : Boolean := False;
   end record;

   --  Write a file.
   --  @param Streams The streams.
   --  @param Objects The media objects in the order of the file.
   --  @param Form The form of the file.
   --  @return The file.
   function Build (Streams : Stream_List; Objects : Object_Vectors.Vector; Form : Shape := (others => <>))
      return Byte_Array;

   --  Where the data packets of a file begin, counted from its first byte as 0.
   --  @param File The file.
   --  @return The place.
   function First_Packet (File : Byte_Array) return Natural;

end Videolib_Fixtures.ASF;

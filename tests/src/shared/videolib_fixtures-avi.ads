with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  @summary
--  AVI fixtures: a RIFF AVI 1.0 / OpenDML writer and raw picture payloads.
--  @description
--  The writer follows the Microsoft AVI RIFF reference and OpenDML 1.02 independently of the demultiplexer:
--  avih, strh, strf (BITMAPINFOHEADER or WAVEFORMATEX), optional vprp and indx, LIST odml, LIST INFO, JUNK,
--  LIST movi with optional rec lists, idx1 with movi-relative or absolute offsets, and RIFF AVIX extensions
--  with standard indexes. Files are sparse: a JUNK chunk may be a gap of unstored zero bytes, so a logical
--  file beyond 4 GiB can be described in a few kilobytes and served by a test adapter.
package Videolib_Fixtures.AVI is

   --  A stored run of bytes of a sparse file.
   --  @field Start Its offset.
   --  @field Data Its bytes.
   type Segment is record
      Start : Interfaces.Unsigned_64 := 0;
      Data  : Builder;
   end record;

   --  Stored runs in increasing offset order.
   package Segment_Vectors is new Ada.Containers.Vectors (Positive, Segment);

   --  A file whose bytes outside its segments are zero.
   --  @field Segments The stored runs.
   --  @field Size The file size.
   type Sparse_File is record
      Segments : Segment_Vectors.Vector;
      Size     : Interfaces.Unsigned_64 := 0;
   end record;

   --  The whole file.
   --  @param File The file; at most 2 GiB.
   --  @return Its bytes.
   function Flatten (File : Sparse_File) return Byte_Array;

   --  Bytes of a file.
   --  @param File The file.
   --  @param Offset Where to start.
   --  @param Buffer Filled up to Last.
   --  @param Last The last byte filled; Buffer'First - 1 at or after the end.
   procedure Read
     (File   : Sparse_File;
      Offset : Interfaces.Unsigned_64;
      Buffer : out Byte_Array;
      Last   : out Ada.Streams.Stream_Element_Offset);

   --  What a stream carries.
   --  @enum Video A vids stream.
   --  @enum Audio An auds stream.
   type Stream_Kind is (Video, Audio);

   --  A stream's headers.
   --  @field Kind Video or audio.
   --  @field Compression biCompression and fccHandler of a video stream.
   --  @field Setup What follows the BITMAPINFOHEADER.
   --  @field RGB Whether the stream is BI_RGB (Compression is then ignored).
   --  @field Bit_Count biBitCount.
   --  @field Width biWidth.
   --  @field Height biHeight; negative for a top-down DIB.
   --  @field Scale dwScale.
   --  @field Rate dwRate.
   --  @field Start dwStart.
   --  @field Sample_Size dwSampleSize.
   --  @field Format_Tag wFormatTag.
   --  @field Channels nChannels.
   --  @field Sample_Rate nSamplesPerSec.
   --  @field Bits wBitsPerSample.
   --  @field Aspect_X vprp frame aspect numerator; 0 writes no vprp.
   --  @field Aspect_Y vprp frame aspect denominator.
   --  @field Fields vprp nbFieldPerFrame.
   --  @field Name strn text; empty writes none.
   type Stream is record
      Kind        : Stream_Kind := Video;
      Compression : String (1 .. 4) := "MJPG";
      Setup       : Byte_Vectors.Vector;
      RGB         : Boolean := False;
      Bit_Count   : Natural := 24;
      Width       : Positive := 16;
      Height      : Integer := 16;
      Scale       : Positive := 1;
      Rate        : Positive := 25;
      Start       : Natural := 0;
      Sample_Size : Natural := 0;
      Format_Tag  : Natural := 1;
      Channels    : Positive := 1;
      Sample_Rate : Positive := 11_025;
      Bits        : Positive := 8;
      Aspect_X    : Natural := 0;
      Aspect_Y    : Natural := 0;
      Fields      : Natural := 1;
      Name        : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  Streams in stream-number order.
   type Stream_Array is array (Positive range <>) of Stream;

   --  A chunk of stream data.
   --  @field Stream Its stream number, from 0.
   --  @field Data Its payload; empty for a dropped frame.
   --  @field Key Whether the index marks it a key frame.
   type Chunk is record
      Stream : Natural := 0;
      Data   : Builder;
      Key    : Boolean := True;
   end record;

   --  Chunks in file order.
   package Chunk_Vectors is new Ada.Containers.Vectors (Positive, Chunk);

   --  Which index the file carries.
   --  @enum No_Index None.
   --  @enum Relative_Idx1 idx1 with offsets from the "movi" identifier.
   --  @enum Absolute_Idx1 idx1 with file offsets.
   --  @enum OpenDML Super indexes in the strl lists and standard indexes in each movi list.
   type Index_Mode is (No_Index, Relative_Idx1, Absolute_Idx1, OpenDML);

   --  A deliberate index defect.
   --  @enum Intact None.
   --  @enum Entry_Outside_Movi The second idx1 entry points beyond the movi list.
   --  @enum Decreasing_Offsets The first two idx1 data entries are swapped.
   --  @enum Cyclic_Super_Index Each super index names its first standard index twice.
   --  @enum Field_Index The super indexes claim the two-field sub-type.
   type Index_Damage is (Intact, Entry_Outside_Movi, Decreasing_Offsets, Cyclic_Super_Index, Field_Index);

   --  How the file is laid out.
   --  @field Index The index.
   --  @field Damage A defect in it.
   --  @field Title INFO INAM; empty writes no INFO list.
   --  @field Junk_Bytes A JUNK chunk of this many stored zero bytes before the movi list.
   --  @field Rec_Lists Group each two consecutive chunks in a rec list.
   --  @field Split_At Chunks from this position on go into a RIFF AVIX; 0 keeps one RIFF. idx1 covers the first.
   --  @field Gap_In_First A JUNK chunk of this many unstored bytes at the end of the first movi list.
   --  @field Gap_In_Extension A JUNK chunk of this many unstored bytes at the start of the AVIX movi list.
   type Options is record
      Index            : Index_Mode := Relative_Idx1;
      Damage           : Index_Damage := Intact;
      Title            : Ada.Strings.Unbounded.Unbounded_String;
      Junk_Bytes       : Natural := 0;
      Rec_Lists        : Boolean := False;
      Split_At         : Natural := 0;
      Gap_In_First     : Interfaces.Unsigned_64 := 0;
      Gap_In_Extension : Interfaces.Unsigned_64 := 0;
   end record;

   --  Write a file.
   --  @param Streams The streams.
   --  @param Chunks The chunks.
   --  @param Layout The layout.
   --  @return The file.
   function Build (Streams : Stream_Array; Chunks : Chunk_Vectors.Vector; Layout : Options) return Sparse_File;

   --  Write a file that is small enough to hold.
   --  @param Streams The streams.
   --  @param Chunks The chunks.
   --  @param Layout The layout.
   --  @return The file's bytes.
   function Build_Bytes
     (Streams : Stream_Array; Chunks : Chunk_Vectors.Vector; Layout : Options) return Byte_Array is
     (Flatten (Build (Streams, Chunks, Layout)));

   --  A pattern frame as a BI_RGB DIB: B, G, R (and an unused zero byte at 32 bits) from Sample planes 3, 2
   --  and 1; rows padded to four bytes; bottom row first when Height is positive.
   --  @param Width The width.
   --  @param Height biHeight.
   --  @param Bits 24 or 32.
   --  @param Frame The pattern frame.
   --  @return The payload.
   function DIB_Frame (Width : Positive; Height : Integer; Bits : Positive; Frame : Natural) return Builder;

   --  A pattern frame as YUY2: Y0 U Y1 V from Sample planes 1, 2 and 3, chroma sampled at even columns.
   --  @param Width The width; even.
   --  @param Height The height.
   --  @param Frame The pattern frame.
   --  @return The payload.
   function YUY2_Frame (Width, Height : Positive; Frame : Natural) return Builder;

   --  A pattern frame as I420 (Y, U, V planes) or, with Swap, YV12 (Y, V, U); chroma planes are the
   --  rounded-up half size.
   --  @param Width The width.
   --  @param Height The height.
   --  @param Frame The pattern frame.
   --  @param Swap Whether to write V before U.
   --  @return The payload.
   function I420_Frame (Width, Height : Positive; Frame : Natural; Swap : Boolean := False) return Builder;

   --  A builder holding bytes.
   --  @param Data The bytes.
   --  @return The builder.
   function From (Data : Byte_Array) return Builder;

end Videolib_Fixtures.AVI;

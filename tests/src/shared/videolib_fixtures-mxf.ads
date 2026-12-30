--  @summary
--  Writes MXF files (SMPTE ST 377-1) from pictures and computed sound, for tests.
--  @description
--  A test writer with the ways in which files divide their data: a piece for every picture, one for all, or pieces cut
--  anywhere; an index in any partition or none; one partition or many; metadata at the start or only at the end.
package Videolib_Fixtures.MXF is

   --  What the pictures are.
   --  @enum Planar Uncompressed 4:2:0 of 8 bits, plane by plane.
   --  @enum Pairs Uncompressed 4:2:2 of 8 bits, chroma first.
   --  @enum Letters Uncompressed RGB of 8 bits, described by letters.
   --  @enum MPEG MPEG-2.
   --  @enum Camera MPEG-2 in the container of digital video recorders (SMPTE ST 386).
   --  @enum Apple ProRes.
   --  @enum Visual MPEG-4 Part 2.
   --  @enum Windows VC-1.
   --  @enum Unknown A coding that nobody has.
   type Picture_Form is (Planar, Pairs, Letters, MPEG, Camera, Apple, Visual, Windows, Unknown);

   --  How pictures are put into pieces.
   --  @enum Each One piece for every picture, with its sound beside it.
   --  @enum Whole One piece for all, and one for all sound.
   --  @enum Anywhere Pieces of 1000 bytes.
   type Cutting is (Each, Whole, Anywhere);

   --  Where the index is.
   --  @enum Nowhere There is none.
   --  @enum At_Start In the first partition.
   --  @enum In_Parts In each partition, for its pictures.
   --  @enum At_End In the last partition.
   type Index_Place is (Nowhere, At_Start, In_Parts, At_End);

   --  The sound.
   --  @enum Silent None.
   --  @enum Linear One channel of 16 bits.
   --  @enum Linear_24 Two channels of 24 bits.
   --  @enum A_Law One channel of 8 bits, compressed by A-law.
   --  @enum Words Two channels of 16 bits in the words of SMPTE ST 331; only with Camera.
   type Sound_Form is (Silent, Linear, Linear_24, A_Law, Words);

   --  A coded or uncompressed picture, in the order of the file.
   --  @field Data Its bytes.
   --  @field Shown Its place in the order of display, from 0.
   --  @field Key Whether decoding can start with it.
   type Picture is record
      Data  : Byte_Vectors.Vector;
      Shown : Natural := 0;
      Key   : Boolean := True;
   end record;
   package Picture_Vectors is new Ada.Containers.Vectors (Natural, Picture);

   --  What a file is like.
   --  @field Form What the pictures are.
   --  @field Width The width.
   --  @field Height The height.
   --  @field Cut How they are put into pieces.
   --  @field Sound The sound.
   --  @field Index Where the index is.
   --  @field Sized Whether the index says that all pictures have one size, instead of where each is.
   --  @field Segment The pictures in a segment of the index.
   --  @field Parts The partitions with pictures; only 1 unless Cut is Each.
   --  @field Run_In Bytes before the first partition.
   --  @field Listed Whether the file ends with the list of its partitions.
   --  @field Footer_Told Whether the first partition says where the last one is.
   --  @field Late Whether the finished metadata are only in the last partition.
   --  @field Uncounted Whether the partitions don't tell the size of the metadata.
   --  @field First The picture that is shown first.
   --  @field Edited Whether two parts are shown one after the other.
   --  @field Two_Fields Whether an uncompressed picture has its fields one after the other.
   --  @field Filled Whether there is fill between the pieces.
   --  @field Described Whether every picture is preceded by data about it.
   --  @field Locked Whether the pictures are encrypted.
   --  @field Elsewhere Whether the pictures are in another file.
   type Settings is record
      Form        : Picture_Form := Planar;
      Width       : Positive := 16;
      Height      : Positive := 16;
      Cut         : Cutting := Each;
      Sound       : Sound_Form := Silent;
      Index       : Index_Place := Nowhere;
      Sized       : Boolean := False;
      Segment     : Positive := Positive'Last;
      Parts       : Positive := 1;
      Run_In      : Natural := 0;
      Listed      : Boolean := True;
      Footer_Told : Boolean := True;
      Late        : Boolean := False;
      Uncounted   : Boolean := False;
      First       : Natural := 0;
      Edited      : Boolean := False;
      Two_Fields  : Boolean := False;
      Filled      : Boolean := False;
      Described   : Boolean := False;
      Locked      : Boolean := False;
      Elsewhere   : Boolean := False;
   end record;

   --  Pictures in a second, and samples of sound for each.
   Rate             : constant := 25;
   Sound_Rate       : constant := 48_000;
   Samples_Per_Unit : constant := Sound_Rate / Rate;

   --  The bytes that a reader is to give for the samples of Count pictures from First on: little-endian, or A-law.
   function Sound_Data (Form : Sound_Form; First, Count : Natural) return Byte_Array;

   No_Headers : constant Byte_Array := [1 .. 0 => 0];

   --  Write a file. Headers go into the description of the pictures, as some cameras do it with MPEG-4.
   function Build
     (Item : Settings; Pictures : Picture_Vectors.Vector; Headers : Byte_Array := No_Headers) return Byte_Array;

end Videolib_Fixtures.MXF;

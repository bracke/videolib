with Ada.Containers.Vectors;
with Interfaces;

--  @summary
--  Matroska and WebM fixtures: an EBML element writer and block builders.
--  @description
--  The writer follows RFC 8794 (EBML) and RFC 9559 (Matroska) independently of the demultiplexer: element
--  IDs are written with their marker bits as given, sizes as the shortest VINT (or a requested length, or
--  the unknown-size VINT), CRC-32 elements as the ISO 3309 CRC of the following siblings stored
--  little-endian, and SimpleBlock or Block data with no lacing, Xiph, fixed-size or EBML lacing. The
--  caller composes elements into masters, so hostile files are built by the same functions as valid ones.
package Videolib_Fixtures.Matroska is

   subtype U32 is Interfaces.Unsigned_32;
   subtype U64 is Interfaces.Unsigned_64;

   --  An element ID's bytes (1 to 4, from its value with the marker bits).
   --  @param Id The ID, for example 16#1A45DFA3#.
   --  @return The ID bytes.
   function Id_Bytes (Id : U32) return Builder;

   --  A size VINT.
   --  @param Size The size.
   --  @param Length The VINT length; 0 for the shortest.
   --  @return The VINT bytes.
   function Size_Bytes (Size : U64; Length : Natural := 0) return Builder;

   --  A master or binary element.
   --  @param Id The element ID.
   --  @param Content The element data.
   --  @param Size_Length The size VINT length; 0 for the shortest.
   --  @return The element.
   function Element (Id : U32; Content : Builder; Size_Length : Natural := 0) return Builder;

   --  An element whose size is the 8-byte unknown-size VINT.
   --  @param Id The element ID.
   --  @param Content The element data.
   --  @return The element.
   function Unknown_Size (Id : U32; Content : Builder) return Builder;

   --  An element whose size field claims Size while Content is written as given.
   --  @param Id The element ID.
   --  @param Size The declared size.
   --  @param Content The bytes that follow.
   --  @return The element.
   function Declared (Id : U32; Size : U64; Content : Builder) return Builder;

   --  An unsigned integer element.
   --  @param Id The element ID.
   --  @param Value The value.
   --  @param Width The data length; 0 for the shortest.
   --  @return The element.
   function UInt (Id : U32; Value : U64; Width : Natural := 0) return Builder;

   --  A signed integer element in the shortest two's complement form.
   --  @param Id The element ID.
   --  @param Value The value.
   --  @return The element.
   function SInt (Id : U32; Value : Interfaces.Integer_64) return Builder;

   --  An 8-byte IEEE 754 float element.
   --  @param Id The element ID.
   --  @param Value The value.
   --  @return The element.
   function Float_64 (Id : U32; Value : Long_Float) return Builder;

   --  A string element.
   --  @param Id The element ID.
   --  @param Value The text.
   --  @return The element.
   function Str (Id : U32; Value : String) return Builder;

   --  A binary element.
   --  @param Id The element ID.
   --  @param Value The bytes.
   --  @return The element.
   function Bin (Id : U32; Value : Byte_Array) return Builder;

   --  A master element whose first child is a CRC-32 element over Content.
   --  @param Id The element ID.
   --  @param Content The other children.
   --  @param Corrupt Store the complement of the CRC instead.
   --  @return The element.
   function With_CRC (Id : U32; Content : Builder; Corrupt : Boolean := False) return Builder;

   --  The ISO 3309 CRC-32 of bytes.
   --  @param Data The bytes.
   --  @return The CRC.
   function CRC_32 (Data : Builder) return U32;

   --  An EBML header.
   --  @param Doc The DocType.
   --  @param Read_Version EBMLReadVersion.
   --  @param Doc_Read DocTypeReadVersion.
   --  @return The header element.
   function Header (Doc : String; Read_Version : U64 := 1; Doc_Read : U64 := 2) return Builder;

   --  Frames of one block.
   package Frame_Vectors is new Ada.Containers.Vectors (Positive, Builder);

   --  Lacing of a block.
   --  @enum No_Lacing One frame.
   --  @enum Xiph_Lacing Sizes as runs of 255 and a final byte.
   --  @enum Fixed_Lacing Equal frames.
   --  @enum EBML_Lacing The first size as a VINT, then signed differences.
   type Lacing_Kind is (No_Lacing, Xiph_Lacing, Fixed_Lacing, EBML_Lacing);

   --  The data of a SimpleBlock or Block.
   --  @param Track The track number.
   --  @param Relative The signed relative timestamp.
   --  @param Frames The frames.
   --  @param Lacing The lacing.
   --  @param Key The keyframe flag (SimpleBlock only).
   --  @param Discardable The discardable flag (SimpleBlock only).
   --  @return The block data.
   function Block_Data
     (Track       : Positive;
      Relative    : Integer;
      Frames      : Frame_Vectors.Vector;
      Lacing      : Lacing_Kind := No_Lacing;
      Key         : Boolean := True;
      Discardable : Boolean := False) return Builder;

   --  A SimpleBlock of one frame.
   --  @param Track The track number.
   --  @param Relative The relative timestamp.
   --  @param Frame The frame.
   --  @param Key The keyframe flag.
   --  @param Discardable The discardable flag.
   --  @return The element.
   function Simple
     (Track : Positive; Relative : Integer; Frame : Builder; Key : Boolean := True; Discardable : Boolean := False)
      return Builder;

   --  A laced SimpleBlock.
   --  @param Track The track number.
   --  @param Relative The relative timestamp.
   --  @param Frames The frames.
   --  @param Lacing The lacing.
   --  @return The element.
   function Laced (Track : Positive; Relative : Integer; Frames : Frame_Vectors.Vector; Lacing : Lacing_Kind)
      return Builder;

   --  A BlockGroup of one frame.
   --  @param Track The track number.
   --  @param Relative The relative timestamp.
   --  @param Frame The frame.
   --  @param Duration BlockDuration in Segment ticks; 0 writes none.
   --  @param Reference A ReferenceBlock value; 0 writes none.
   --  @return The element.
   function Group (Track : Positive; Relative : Integer; Frame : Builder; Duration : U64 := 0; Reference : Integer := 0)
      return Builder;

   --  Bytes as a builder.
   --  @param Data The bytes.
   --  @return The builder.
   function From (Data : Byte_Array) return Builder;

   --  Text as a builder.
   --  @param Data The text.
   --  @return The builder.
   function From (Data : String) return Builder;

   --  Two builders joined.
   --  @param Left The first.
   --  @param Right The second.
   --  @return Left then Right.
   function "&" (Left, Right : Builder) return Builder;

   --  Element IDs used by the fixtures.
   EBML_Id        : constant := 16#1A45DFA3#;
   Segment_Id     : constant := 16#18538067#;
   Seek_Head_Id   : constant := 16#114D9B74#;
   Seek_Id        : constant := 16#4DBB#;
   Seek_ID_Id     : constant := 16#53AB#;
   Seek_Pos_Id    : constant := 16#53AC#;
   Info_Id        : constant := 16#1549A966#;
   Scale_Id       : constant := 16#2AD7B1#;
   Duration_Id    : constant := 16#4489#;
   Title_Id       : constant := 16#7BA9#;
   Muxing_App_Id  : constant := 16#4D80#;
   Writing_App_Id : constant := 16#5741#;
   Tracks_Id      : constant := 16#1654AE6B#;
   Track_Entry_Id : constant := 16#AE#;
   Track_Number_Id : constant := 16#D7#;
   Track_UID_Id   : constant := 16#73C5#;
   Track_Type_Id  : constant := 16#83#;
   Codec_Id_Id    : constant := 16#86#;
   Codec_Private_Id : constant := 16#63A2#;
   Codec_Delay_Id : constant := 16#56AA#;
   Seek_Pre_Roll_Id : constant := 16#56BB#;
   Default_Duration_Id : constant := 16#23E383#;
   Language_Id    : constant := 16#22B59C#;
   Name_Id        : constant := 16#536E#;
   Flag_Default_Id : constant := 16#88#;
   Flag_Forced_Id : constant := 16#55AA#;
   Video_Id       : constant := 16#E0#;
   Pixel_Width_Id : constant := 16#B0#;
   Pixel_Height_Id : constant := 16#BA#;
   Display_Width_Id : constant := 16#54B0#;
   Display_Height_Id : constant := 16#54BA#;
   Flag_Interlaced_Id : constant := 16#9A#;
   Colour_Space_Id : constant := 16#2EB524#;
   Colour_Id      : constant := 16#55B0#;
   Matrix_Id      : constant := 16#55B1#;
   Range_Id       : constant := 16#55B9#;
   Transfer_Id    : constant := 16#55BA#;
   Primaries_Id   : constant := 16#55BB#;
   Audio_Id       : constant := 16#E1#;
   Sampling_Id    : constant := 16#B5#;
   Channels_Id    : constant := 16#9F#;
   Bit_Depth_Id   : constant := 16#6264#;
   Encodings_Id   : constant := 16#6D80#;
   Encoding_Id    : constant := 16#6240#;
   Encoding_Scope_Id : constant := 16#5032#;
   Encoding_Type_Id : constant := 16#5033#;
   Compression_Id : constant := 16#5034#;
   Comp_Algo_Id   : constant := 16#4254#;
   Comp_Settings_Id : constant := 16#4255#;
   Encryption_Id  : constant := 16#5035#;
   Cluster_Id     : constant := 16#1F43B675#;
   Timestamp_Id   : constant := 16#E7#;
   Simple_Block_Id : constant := 16#A3#;
   Block_Group_Id : constant := 16#A0#;
   Block_Id       : constant := 16#A1#;
   Block_Duration_Id : constant := 16#9B#;
   Reference_Id   : constant := 16#FB#;
   Cues_Id        : constant := 16#1C53BB6B#;
   Cue_Point_Id   : constant := 16#BB#;
   Cue_Time_Id    : constant := 16#B3#;
   Cue_Positions_Id : constant := 16#B7#;
   Cue_Track_Id   : constant := 16#F7#;
   Cue_Cluster_Id : constant := 16#F1#;
   Tags_Id        : constant := 16#1254C367#;
   Tag_Id         : constant := 16#7373#;
   Targets_Id     : constant := 16#63C0#;
   Tag_Track_UID_Id : constant := 16#63C5#;
   Simple_Tag_Id  : constant := 16#67C8#;
   Tag_Name_Id    : constant := 16#45A3#;
   Tag_String_Id  : constant := 16#4487#;
   Chapters_Id    : constant := 16#1043A770#;
   Edition_Id     : constant := 16#45B9#;
   Atom_Id        : constant := 16#B6#;
   Chapter_UID_Id : constant := 16#73C4#;
   Chapter_Start_Id : constant := 16#91#;
   Chapter_End_Id : constant := 16#92#;
   Display_Id     : constant := 16#80#;
   Chap_String_Id : constant := 16#85#;
   Attachments_Id : constant := 16#1941A469#;
   Attached_Id    : constant := 16#61A7#;
   File_Name_Id   : constant := 16#466E#;
   File_Media_Id  : constant := 16#4660#;
   File_Data_Id   : constant := 16#465C#;
   File_UID_Id    : constant := 16#46AE#;
   Void_Id        : constant := 16#EC#;

end Videolib_Fixtures.Matroska;

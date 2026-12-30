with Ada.Strings.Unbounded;
with Videolib.Metadata;

--  @summary
--  The tags of Flash video files.
--  @description
--  Adobe Flash Video File Format Specification 10.1, annex E, and Enhanced RTMP version 2, which adds codecs named by
--  four characters, several tracks in a tag and times finer than a millisecond. Nothing here reads files: a caller
--  gives the first bytes of a tag, and a tag of which only those are at hand is described as far as they go.
package Videolib.Internal.FLV_Tags is

   use type Byte;
   use type Byte_Offset;

   Header_Bytes : constant := 11;

   --  What precedes the first tag, and follows every one, is the size of the tag before.
   Back_Pointer_Bytes : constant := 4;

   type Tag_Kind is (Sound, Picture, Script, Other);

   --  @field Filtered The tag is encrypted.
   --  @field Size The bytes of its body.
   --  @field Time When it applies, in milliseconds.
   type Tag_Header is record
      Kind     : Tag_Kind := Other;
      Filtered : Boolean := False;
      Size     : Byte_Count := 0;
      Time     : Tick := 0;
   end record;

   --  The header in the Header_Bytes bytes of Data. Valid is False when these cannot be one; with Strict also when the
   --  stream number is not 0, as it always is.
   procedure Read_Header (Data : Byte_Array; Strict : Boolean; Item : out Tag_Header; Valid : out Boolean)
     with Pre => Data'Length = Header_Bytes;

   --  @enum Setup The configuration of a codec.
   --  @enum Coded A picture or some sound.
   --  @enum Finish The end of a sequence.
   --  @enum Skipped Nothing that is needed.
   type Unit_Kind is (Setup, Coded, Finish, Skipped);

   subtype Codec_Name is String (1 .. 4);

   --  What a tag holds for one track.
   --  @field Number The number of the track among those of its kind.
   --  @field Name The codec: four characters, or one with the number of older files and blanks.
   --  @field Rate, Bits, Stereo What the flags of older sound tags say.
   --  @field Key The picture needs no other one.
   --  @field Disposable No other picture needs this one.
   --  @field Shift How much later than decoded it is shown, in milliseconds.
   --  @field Nanoseconds What is added to the time.
   --  @field First, Size Where its bytes are in the body, from 0 on.
   type Unit is record
      Kind        : Unit_Kind := Skipped;
      Number      : Natural := 0;
      Codec       : Codec_Id := Unknown_Codec;
      Name        : Codec_Name := "    ";
      Rate        : Natural := 0;
      Bits        : Natural := 0;
      Stereo      : Boolean := False;
      Key         : Boolean := False;
      Disposable  : Boolean := False;
      Shift       : Tick := 0;
      Nanoseconds : Natural := 0;
      First       : Byte_Count := 0;
      Size        : Byte_Count := 0;
   end record;

   Max_Units : constant := 64;
   type Unit_Array is array (Positive range <>) of Unit;

   --  The units of a sound or picture tag whose body has Size bytes, the first ones in Data. Whole is False when more
   --  of Data is needed to tell all of them; Valid is False when the body is damaged: units before that place stand.
   procedure Read_Units
     (Data  : Byte_Array;
      Size  : Byte_Count;
      Kind  : Tag_Kind;
      Units : out Unit_Array;
      Count : out Natural;
      Whole : out Boolean;
      Valid : out Boolean)
     with Pre => Kind in Sound | Picture and then Byte_Count (Data'Length) <= Size and then Units'First = 1
                 and then Units'Length = Max_Units;

   --  The codec of sound or pictures with a number or four characters.
   function Codec_Of (Name : Codec_Name; Kind : Tag_Kind) return Codec_Id;

   --  Whether decoding needs a Setup unit first.
   function Needs_Setup (Codec : Codec_Id) return Boolean is
     (Codec in AVC | HEVC | AV1 | AAC | Opus | FLAC);

   --  What the script data named onMetaData says; 0 where it says nothing.
   --  @field Found Whether it is onMetaData.
   --  @field Sound_Expected, Pictures_Expected Whether it names a codec for them.
   --  @field Tags Its texts.
   type Script_Values is record
      Found             : Boolean := False;
      Duration          : Long_Float := 0.0;
      Width             : Natural := 0;
      Height            : Natural := 0;
      Frame_Rate        : Long_Float := 0.0;
      File_Size         : Long_Float := 0.0;
      Sound_Expected    : Boolean := False;
      Pictures_Expected : Boolean := False;
      Tags              : Videolib.Metadata.Tag_Vectors.Vector;
   end record;

   --  Read script data. Valid is False when it is damaged: what came before stands.
   procedure Read_Script (Data : Byte_Array; Item : in out Script_Values; Valid : out Boolean);

private

   package US renames Ada.Strings.Unbounded;

end Videolib.Internal.FLV_Tags;

with Videolib.Internal.Buffers;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.Theora_Headers;
with Videolib.Internal.Codecs.Theora_Pictures;
with Videolib.Internal.Codecs.VP6_Bits;
with Videolib.Internal.Codecs.VP6_Tables;

--  @summary
--  One VP6 stream: its headers, probabilities, macroblocks and pictures.
--  @description
--  A picture with alpha is two such streams; the second one's luma is the alpha, and its chroma isn't kept. Rows are
--  counted in coded order: the first is the lowest of a picture in AVI and the highest of one in Flash video.
package Videolib.Internal.Codecs.VP6_Streams is

   use Theora_Pictures;
   use VP6_Tables;

   subtype Plane_Number is Natural range 0 .. 2;
   type Plane_Set is array (Plane_Number) of Pixel_Access;
   subtype Slot is Natural range 0 .. 2;
   type Picture_Pool is array (Slot) of Plane_Set;

   --  Quarter samples of luma.
   type Vector is record
      X, Y : Integer range -32_768 .. 32_767 := 0;
   end record;

   type Macroblock is record
      Mode     : Macroblock_Mode := Intra;
      Movement : Vector;
   end record;
   type Macroblock_Array is array (Natural range <>) of Macroblock;
   type Macroblock_Access is access Macroblock_Array;

   type Reference is (Itself, Previous, Golden);
   function Reference_Of (Mode : Macroblock_Mode) return Reference is
     (case Mode is
         when Intra => Itself,
         when Golden_Still | Golden_Moved | Golden_First | Golden_Second => Golden,
         when others => Previous);

   --  What a block leaves to its neighbours.
   type Edge is record
      Present  : Boolean := False;
      Source   : Reference := Itself;
      Level    : Integer := 0;
      Not_Zero : Boolean := False;
   end record;
   type Edge_Array is array (Natural range <>) of Edge;
   type Edge_Access is access Edge_Array;

   type Mode_Chance_Table is array (Neighbourhood, Macroblock_Mode) of Prob_List (0 .. 9);
   subtype Node_Chances is Prob_List (Level_Node);
   type DC_Start_Table is array (Plane_Kind, Neighbourhood) of Node_Chances;
   type AC_Table is array (Plane_Kind, Level_Kind, Level_Band) of Node_Chances;
   type DC_Table is array (Plane_Kind) of Node_Chances;
   type Run_Table is array (Natural range 0 .. 1) of Prob_List (0 .. 13);
   type Place_List is array (Place) of Place;
   type Reach_List is array (Place) of Natural range 0 .. 64;

   --  The probabilities, kept from picture to picture until a key picture.
   type Model is record
      Statistics    : Mode_Statistics := First_Statistics;
      Modes         : Mode_Chance_Table := [others => [others => [others => 0]]];
      --  0: that the long form of a difference follows; 1: that it is negative.
      Vector_Forms  : Sign_Chances := [[16#A2#, 16#80#], [16#A4#, 16#80#]];
      Short_Vectors : Short_Vector_Chances := First_Short_Vectors;
      Long_Vectors  : Long_Vector_Chances := First_Long_Vectors;
      Groups        : Group_List := First_Groups;
      --  The zig-zag position of each level in the order of the stream, and how far levels up to it reach.
      Order         : Place_List := [others => 0];
      Reach         : Reach_List := [others => 0];
      Runs          : Run_Table := [others => [others => 0]];
      DC            : DC_Table := [others => [others => 128]];
      DC_Start      : DC_Start_Table := [others => [others => [others => 0]]];
      AC            : AC_Table := [others => [others => [others => [others => 128]]]];
   end record;

   type DC_Codes is array (Plane_Kind) of VP6_Bits.Level_Code;
   type AC_Codes is array (Plane_Kind, Level_Kind, Natural range 0 .. 3) of VP6_Bits.Level_Code;
   type Run_Codes is array (Natural range 0 .. 1) of VP6_Bits.Run_Code;

   type Filter_Kind is (Two_Samples, Four_Samples, Adaptive);

   type Picture_Header is record
      Key       : Boolean := False;
      Renews    : Boolean := False;
      Huffman   : Boolean := False;
      Quantizer : Quality := 0;
   end record;

   type Response_List is array (Integer range -128 .. 128) of Integer range -127 .. 127;

   type Stream is record
      Luma_Only      : Boolean := False;
      Columns, Rows  : Natural := 0;
      Version        : Natural range 0 .. 8 := 0;
      Has_Filters    : Boolean := False;
      Interlaced     : Boolean := False;
      Smooths        : Boolean := False;
      Filter         : Filter_Kind := Two_Samples;
      Least_Variance : Natural := 0;
      Longest_Vector : Natural := 0;
      Weight_Choice  : Natural range 0 .. 16 := 16;
      Header         : Picture_Header;
      Chances        : Model;
      DC_Code        : DC_Codes;
      AC_Code        : AC_Codes;
      Run_Code       : Run_Codes;
      Response       : Response_List := [others => 0];
      Main           : VP6_Bits.Range_Decoder;
      --  The levels are in the rest of Main, in Levels or in Level_Bits.
      Split_Levels   : Boolean := False;
      Levels         : VP6_Bits.Range_Decoder;
      Level_Bits     : MPEG4_Bits.Bit_Source;
      Blocks         : Macroblock_Access;
      Above          : Edge_Access;
      Pool           : Picture_Pool;
      Golden_Slot    : Slot := 0;
      Previous_Slot  : Slot := 0;
      Target         : Slot := 0;
      Has_Reference  : Boolean := False;
      Reserved       : Byte_Count := 0;
   end record;

   --  A side of a picture in macroblocks takes one byte.
   Most_Macroblocks : constant := 255;

   --  Read a picture's header from bytes First to Last. A key picture sets the size; Resized says whether it is
   --  another one, for which Allocate must make room before Read_Picture.
   procedure Read_Header
     (Item        : in out Stream;
      Data        : Buffers.Byte_Array_Access;
      First, Last : Byte_Offset;
      Resized     : out Boolean;
      Result      : out Theora_Headers.Fault);

   procedure Allocate (Item : in out Stream; Account : Memory_Budget.Account; Status : out Status_Code)
     with Pre => Item.Columns in 1 .. Most_Macroblocks and then Item.Rows in 1 .. Most_Macroblocks;

   procedure Release (Item : in out Stream; Account : Memory_Budget.Account);

   --  Decode the picture whose header was read, into slot Target. Valid is False if it is damaged; the pictures it
   --  would have replaced are lost then.
   procedure Read_Picture (Item : in out Stream; Valid : out Boolean)
     with Pre => Item.Blocks /= null and then (Item.Header.Key or else Item.Has_Reference);

end Videolib.Internal.Codecs.VP6_Streams;

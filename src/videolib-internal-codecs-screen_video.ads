with Interfaces;
with Videolib.Tracks;

--  @summary
--  The decoder of Flash Screen Video, versions 1 and 2.
--  @description
--  Adobe's SWF file format specification, version 19, chapter 14 and appendix C. A picture is a grid of blocks from
--  the lower left on, each compressed on its own or left out where nothing changed. Version 2 adds coarser colours,
--  blocks that change only some rows of the last key picture, and compression that begins with what another block
--  held.
package Videolib.Internal.Codecs.Screen_Video is

   type Screen_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out Screen_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out Screen_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out Screen_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out Screen_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out Screen_Decoder);

private

   type Byte_Access is access Byte_Array;
   type Length_Array is array (Natural range <>) of Natural;
   type Length_Access is access Length_Array;

   --  What blocks held before their compression, each in the place of its pixels among all blocks in order.
   type Block_Store is record
      Data    : Byte_Access;
      Lengths : Length_Access;
   end record;

   type Palette is array (Interfaces.Unsigned_8 range 0 .. 127) of Interfaces.Unsigned_32;

   --  Pixels are B, G, R in rows from the bottom.
   type Screen_Decoder is new Codec_Decoder with record
      Track         : Videolib.Tracks.Track_Info;
      Second        : Boolean := False;
      Account       : Memory_Budget.Account;
      Reserved      : Byte_Count := 0;
      Width, Height : Natural := 0;
      Block_Width   : Natural := 0;
      Block_Height  : Natural := 0;
      Image         : Byte_Access;
      Has_Reference : Boolean := False;
      --  Of version 2 only: the last key picture, and what its blocks and the last ones held.
      Key_Image     : Byte_Access;
      Key_Blocks    : Block_Store;
      Last_Blocks   : Block_Store;
      Colours       : Palette := [others => 0];
   end record;

end Videolib.Internal.Codecs.Screen_Video;

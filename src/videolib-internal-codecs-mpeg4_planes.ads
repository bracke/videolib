with Interfaces;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Frames;
with Videolib.Internal.Codecs.MPEG4_Headers;
with Videolib.Internal.Codecs.MPEG4_Pictures;
with Videolib.Internal.Codecs.MPEG4_Texture;

--  @summary
--  The macroblocks of an MPEG-4 Part 2 video object plane, in video packets with or without data partitions.
package Videolib.Internal.Codecs.MPEG4_Planes is

   use Interfaces;

   --  What the first two partitions say of a macroblock.
   type Part_Entry is record
      Movement  : MPEG4_Pictures.Motion;
      Intra     : Boolean := False;
      Skipped   : Boolean := False;
      Change    : Boolean := False;
      Predicted : Boolean := False;
      Split_DC  : Boolean := False;
      Chroma    : Natural range 0 .. 3 := 0;
      Luma      : Natural range 0 .. 15 := 0;
      Quantizer : Positive range 1 .. 31 := 1;
      DC        : MPEG4_Texture.Level_Block := [others => 0];
      Above     : MPEG4_Pictures.Block_Flags := [others => False];
   end record;
   type Part_List is array (Natural range <>) of Part_Entry;
   type Part_Access is access Part_List;

   --  Distances in time of a B picture: from the reference before it to the one after it and to itself, in the
   --  time units of the stream and in fields.
   type Distances is record
      References, Own             : Integer_64 := 1;
      Field_References, Field_Own : Integer_64 := 1;
   end record;

   --  Decode all macroblocks of a coded plane into picture F.Target. Parts is needed for data partitions, one entry
   --  for each macroblock. Valid is False for damage.
   procedure Decode
     (S       : in out MPEG4_Bits.Bit_Source;
      F       : in out MPEG4_Frames.Frame_State;
      Current : MPEG4_Headers.Layer;
      Errors  : MPEG4_Headers.Workarounds;
      Header  : MPEG4_Headers.Plane_Header;
      Time    : Distances;
      Parts   : Part_Access;
      Env     : in out Environment;
      Status  : out Status_Code);

end Videolib.Internal.Codecs.MPEG4_Planes;

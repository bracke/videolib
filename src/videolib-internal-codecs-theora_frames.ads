with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.Theora_Headers;
with Videolib.Internal.Codecs.Theora_Pictures;
with Videolib.Internal.Codecs.Theora_Tables;

--  @summary
--  The syntax of a picture of Theora or VP3.
--  @description
--  Theora specification, chapter 7.
package Videolib.Internal.Codecs.Theora_Frames is

   use Theora_Tables;

   --  Theora itself, VP3 with the version in its key pictures, or VP3 before that.
   type Dialect is (Standard, VP31);

   type Level_List is array (Natural range 0 .. 2) of Quality;

   type Picture_Header is record
      Key       : Boolean := False;
      Count     : Positive range 1 .. 3 := 1;
      Qualities : Level_List := [others => 0];
   end record;

   --  @param Result Damaged also for a header packet of Theora.
   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Dialect;
      Header : out Picture_Header;
      Result : out Theora_Headers.Fault);

   --  Read the states and the levels of all blocks. Valid is False for damage.
   procedure Read_Blocks
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Dialect;
      Header : Picture_Header;
      Tables : Theora_Headers.Setup;
      Item   : in out Theora_Pictures.Store;
      Valid  : out Boolean);

   --  Whether the packet that begins with Head is a key picture.
   function Is_Key (Head : Byte_Array) return Boolean;

end Videolib.Internal.Codecs.Theora_Frames;

with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Frames;

--  @summary
--  Pictures of Microsoft's MPEG-4 variants: versions 1 to 3, the last one also known as DivX 3.
--  @description
--  They have MPEG-4's macroblocks and blocks with codes and predictions of their own, no headers but a picture's, and
--  only intra and predicted pictures. The container has their size.
package Videolib.Internal.Codecs.MS_Pictures is

   type Version is (First, Second, Third);

   --  What pictures take over from the ones before.
   type Memory is record
      Slice_Rows  : Natural := 0;
      --  Predicted pictures round up and down in turn.
      Alternating : Boolean := False;
      Rounding    : Natural range 0 .. 1 := 0;
   end record;

   type Picture_Header is record
      Intra        : Boolean := True;
      Quantizer    : Positive range 1 .. 31 := 1;
      Skips        : Boolean := False;
      --  Choices of tables.
      Luma_Table   : Natural range 0 .. 2 := 2;
      Chroma_Table : Natural range 0 .. 2 := 2;
      Second_DC    : Boolean := False;
      Second_Moves : Boolean := False;
   end record;

   --  Rows is the picture's height in macroblocks. Valid is False for a header that makes no sense.
   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      Form   : Version;
      Rows   : Positive;
      State  : in out Memory;
      Header : out Picture_Header;
      Valid  : out Boolean);

   --  Decode the macroblocks into picture F.Target.
   procedure Decode
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Form   : Version;
      Header : Picture_Header;
      State  : in out Memory;
      Env    : in out Environment;
      Status : out Status_Code);

end Videolib.Internal.Codecs.MS_Pictures;

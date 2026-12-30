with Interfaces;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Frames;
with Videolib.Internal.Codecs.MPEG4_Pictures;

--  @summary
--  Pictures of Windows Media Video 7 and 8.
--  @description
--  They continue Microsoft's MPEG-4 variants (MS_Pictures): pictures are intra or predicted, with one vector for a
--  macroblock. Version 8 adds a second way to code intra pictures, transforms of half blocks, a finer motion
--  compensation and a deblocking filter. The container has the size and, for version 8, the settings.
package Videolib.Internal.Codecs.WMV_Pictures is

   type Version is (Seven, Eight);

   --  What the container tells about a stream of version 8. Parts is the number of independent parts of a picture.
   type Settings is record
      Fine_Motion   : Boolean := False;
      Smooth        : Boolean := False;
      Divisible     : Boolean := False;
      Second_Intra  : Boolean := False;
      Vector_Choice : Boolean := False;
      Local_Tables  : Boolean := False;
      Parts         : Positive range 1 .. 7 := 1;
   end record;

   --  Word is made of the four bytes that follow the picture's format, the first one highest.
   procedure Read_Settings (Word : Interfaces.Unsigned_32; Item : out Settings; Valid : out Boolean);

   --  What pictures take over from the ones before. Bit_Rate is in units of 1,024 bits per second.
   type Memory is record
      Slice_Rows  : Natural := 0;
      Alternating : Boolean := False;
      Rounding    : Natural range 0 .. 1 := 0;
      Bit_Rate    : Natural := 0;
   end record;

   --  How a macroblock or a picture is divided for the transform: each block for itself, or all in one way.
   type Division is (Whole, Rows_Of_Four, Columns_Of_Four, Each_Block);

   type Picture_Header is record
      Intra         : Boolean := True;
      Quantizer     : Positive range 1 .. 31 := 1;
      --  Nothing changes: the picture before is shown on.
      Repeated      : Boolean := False;
      --  The second way to code intra pictures.
      Second_Intra  : Boolean := False;
      --  How skipped macroblocks are told: not at all, one by one, or also by whole rows or columns.
      Skips         : Natural range 0 .. 3 := 0;
      --  Choices of tables; Local_Tables: each macroblock has its own.
      Local_Tables  : Boolean := False;
      Luma_Table    : Natural range 0 .. 2 := 0;
      Chroma_Table  : Natural range 0 .. 2 := 0;
      Pattern_Table : Natural range 0 .. 2 := 0;
      Second_DC     : Boolean := False;
      Second_Moves  : Boolean := False;
      Fine_Motion   : Boolean := False;
      --  Each macroblock chooses its division.
      Local_Split   : Boolean := False;
      Split         : Division := Whole;
      --  Intra macroblocks of small predicted pictures are predicted from samples.
      Mixed_Intra   : Boolean := False;
   end record;

   --  Start picture F.Target, whose size F.Pool has, and read its header. Repeated headers end early.
   procedure Read_Header
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Form   : Version;
      Setup  : Settings;
      State  : in out Memory;
      Header : out Picture_Header;
      Valid  : out Boolean)
     with Pre => MPEG4_Pictures.Ready (F.Pool);

   --  Decode the macroblocks into picture F.Target.
   procedure Decode
     (S      : in out MPEG4_Bits.Bit_Source;
      F      : in out MPEG4_Frames.Frame_State;
      Form   : Version;
      Setup  : Settings;
      Header : Picture_Header;
      State  : Memory;
      Env    : in out Environment;
      Status : out Status_Code);

end Videolib.Internal.Codecs.WMV_Pictures;

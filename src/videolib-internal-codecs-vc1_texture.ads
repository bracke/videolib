with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Samples;
with Videolib.Internal.Codecs.VC1_Tables;

--  @summary
--  The coefficients of a VC-1 block (SMPTE ST 421, 8.1.3 and 8.3.6): their codes, prediction and scaling.
package Videolib.Internal.Codecs.VC1_Texture is

   use MPEG4_Samples;

   --  Levels before scaling, in raster order of an 8 x 8 block.
   subtype Level is Integer range -2 ** 15 .. 2 ** 15 - 1;
   type Level_Block is array (Natural range 0 .. 63) of Level;

   --  The lengths of the levels and runs that have no code are told once for each picture, field or slice.
   --  Conservative chooses the table for them. Early marks Windows Media Video 7 and 8, where levels have at most 9
   --  bits, and some encoders write a last level just past the end.
   type Escape_State is record
      Known        : Boolean := False;
      Conservative : Boolean := False;
      Early        : Boolean := False;
      Level_Bits   : Natural range 0 .. 11 := 0;
      Run_Bits     : Natural range 0 .. 6 := 0;
   end record;

   --  How a quantizer scales levels. Double is twice the quantizer, plus one with the half step; Offset is added to
   --  the magnitude of the result, 0 for the uniform quantizer.
   type Scaling is record
      Double : Positive range 1 .. 63 := 2;
      Offset : Natural range 0 .. 31 := 0;
   end record;

   --  The step of the DC value.
   function DC_Step (Quantizer : Positive) return Positive is
     (if Quantizer <= 2 then 2 * Quantizer elsif Quantizer <= 4 then 8 else Quantizer / 2 + 6);

   --  Read the difference of a DC value.
   procedure Read_DC
     (S          : in out MPEG4_Bits.Bit_Source;
      High       : Boolean;
      Chroma     : Boolean;
      Quantizer  : Positive;
      Difference : out Level;
      Valid      : in out Boolean);

   --  Where each coefficient of a block or a part of one goes.
   type Place_List is array (Natural range <>) of Natural range 0 .. 63;

   --  Read levels up to the last one, from place From of the scan on.
   procedure Read_Levels
     (S      : in out MPEG4_Bits.Bit_Source;
      Set    : VC1_Tables.Event_Set;
      Scan   : Place_List;
      From   : Natural;
      Escape : in out Escape_State;
      Levels : in out Level_Block;
      Valid  : in out Boolean)
     with Pre => Scan'First = 0;

   --  A level taken from a block with step Old to one with step New_Step.
   function Rescaled (Value : Level; Old, New_Step : Positive) return Level
     with Pre => Old <= 63 and then New_Step <= 63;

   --  The coefficients of the levels, of which number 0 is left out if Skip_DC is set. Those out of range are cut.
   procedure Scale (Levels : Level_Block; By : Scaling; Skip_DC : Boolean; Result : out Coefficient_Block);

   function Clipped (Value : Integer) return Coefficient is
     (Coefficient (Integer'Max (-2_048, Integer'Min (2_047, Value))));

end Videolib.Internal.Codecs.VC1_Texture;

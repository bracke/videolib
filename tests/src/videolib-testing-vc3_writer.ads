with Videolib_Fixtures;

--  @summary
--  VC-3 coding units with random content, and the pictures that belong to them.
--  @description
--  SMPTE ST 2019-1. Free encoders write only a part of what the standard has: no 4:2:0, no transparency, no
--  macroblocks with the lines of each field apart, few RGB pictures. This writes all of it. The pictures expected are
--  computed in floating point, straight from the formulas of the standard, so they check the decoder's arithmetic
--  and the places of blocks and lines; the tables of codes and weights are the decoder's own and are checked by files
--  of other encoders.
package Videolib.Testing.VC3_Writer is

   --  How chroma is sampled.
   type Sampling is (Half, Quarter, Full);

   --  What transparency there is: none, coded like luma, or exact.
   type Transparency is (None, Coded, Exact);

   --  A picture.
   --  @field Id The compression ID.
   --  @field Width The width of the frame.
   --  @field Height The height of the frame.
   --  @field Bits The bits of a sample.
   --  @field Chroma The sampling.
   --  @field RGB Whether the channels are red, green and blue; some macroblocks are then coded as YCbCr.
   --  @field Alpha The transparency.
   --  @field Mixed Whether some macroblocks have the lines of each field apart.
   --  @field Checksum Whether the units end with one.
   --  @field Plain_Bit The value of the bit that says that exact transparency isn't compressed.
   --  @field Unit_Bytes The size of a unit, or 0 for as much as it needs.
   --  @field Fill How many coefficients blocks have on average, about.
   --  @field Seed Where the random numbers begin.
   type Spec is record
      Id         : Positive := 1273;
      Width      : Positive := 128;
      Height     : Positive := 96;
      Bits       : Positive := 8;
      Chroma     : Sampling := Half;
      RGB        : Boolean := False;
      Alpha      : Transparency := None;
      Mixed      : Boolean := False;
      Checksum   : Boolean := False;
      Plain_Bit  : Natural range 0 .. 1 := 0;
      Unit_Bytes : Natural := 0;
      Fill       : Positive := 9;
      Seed       : Positive := 1;
   end record;

   type Plane is array (Natural range <>) of Long_Float;
   type Plane_Access is access Plane;

   --  The samples before rounding, in the order of videolib's planes, and the width of the rows there.
   type Picture is record
      Planes : Plane_Access;
      Pitch  : Natural := 0;
      Lines  : Natural := 0;
   end record;

   --  The place of a sample.
   --  @param Item The picture.
   --  @param Plane_Of The plane, from 1.
   --  @param X The column.
   --  @param Y The row.
   --  @return Its value.
   function Sample (Item : Picture; Plane_Of : Positive; X, Y : Natural) return Long_Float is
     (Item.Planes ((Plane_Of - 1) * Item.Pitch * Item.Lines + Y * Item.Pitch + X));

   --  Release a picture.
   --  @param Item The picture.
   procedure Free (Item : in out Picture);

   --  Write a picture.
   --  @param Item What it is like.
   --  @param Packet Its coding units.
   --  @param Want Its samples.
   procedure Write (Item : Spec; Packet : out Videolib_Fixtures.Builder; Want : out Picture);

end Videolib.Testing.VC3_Writer;

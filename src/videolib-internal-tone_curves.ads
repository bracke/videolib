with Interfaces;
with Videolib.Colour;

--  @summary
--  High dynamic range to 8-bit sRGB.
--  @description
--  A curve takes R'G'B' code values of a PQ (SMPTE ST 2084) or HLG (BT.2100) picture to sRGB (IEC 61966-2-1).
--  Luminance is counted in units of Reference_White, which becomes the white of the output:
--
--  1. Linear light: PQ by its EOTF; HLG by the inverse of its OETF and the OOTF for a 1000 cd/m2 display, whose
--     system gamma is 1.2 on the BT.2020 luminance of the scene.
--  2. The primaries are converted to BT.709 by the matrix that follows from both sets of chromaticities, white
--     going to white. Negative components become 0.
--  3. Each pixel is scaled by T (m) / m, where m is its largest component, so that its hue stays. T is the
--     curve of Report ITU-R BT.2390 section 5.4.1 from the peak of the content to Reference_White: the identity
--     up to its knee, then a Hermite spline in PQ space. Light beyond the peak is as bright as the peak.
--  4. The sRGB transfer, rounded to 8 bits.
--
--  All steps work on whole numbers and from tables, so that a channel may differ by one from the formulas
--  evaluated exactly.
package Videolib.Internal.Tone_Curves is

   --  The diffuse white of HDR content in cd/m2 (Report ITU-R BT.2408).
   Reference_White : constant := 203.0;

   --  The highest R'G'B' code value.
   Highest_Code : constant := 16_383;

   subtype Code is Natural range 0 .. Highest_Code;

   type Curve is limited private;

   --  Whether the primaries have chromaticities to convert from.
   function Converts (Primaries : Videolib.Colour.Colour_Primaries) return Boolean;

   --  The peak of content in cd/m2: that of HLG is 1000; that of PQ is the brightest pixel signalled, else the
   --  mastering display's highest luminance, else 1000, and always from Reference_White to 10_000.
   function Peak_Of
     (Transfer : Videolib.Colour.Transfer_Characteristics; Light : Videolib.Colour.Light_Metadata) return Float;

   --  Compute the tables. Primaries that Converts denies are taken as BT.709.
   procedure Prepare
     (Item      : in out Curve;
      Transfer  : Videolib.Colour.Transfer_Characteristics;
      Primaries : Videolib.Colour.Colour_Primaries;
      Peak      : Float)
     with Pre => Videolib.Colour.Is_HDR (Transfer) and then Peak in Reference_White .. 10_000.0;

   --  Convert one pixel.
   procedure Map (Item : Curve; Red, Green, Blue : Code; R, G, B : out Byte);

   --  Convert a row of pixels, whose values must be codes, to R, G, B and an alpha of 255.
   procedure Map (Item : Curve; Red, Green, Blue : Videolib.Colour.Value_Row; Pixels : out Byte_Array)
     with Pre => Green'First = Red'First and then Green'Last = Red'Last and then Blue'First = Red'First
                 and then Blue'Last = Red'Last and then Pixels'Length = 4 * Red'Length;

   --  The tables and factors of a curve as whole numbers, for Map on a graphics card: Light_Words of the linear light
   --  of every code, Gain_Words of the scene's gain (HLG), as many of the picture's, and Output_Words with four codes
   --  each, the first in the lowest bits.
   Light_Words  : constant := Highest_Code + 1;
   Gain_Words   : constant := 27 * 128 + 1;
   Output_Words : constant := 2 ** 14;
   Table_Words  : constant := Light_Words + 2 * Gain_Words + Output_Words;
   type Word_Array is array (Natural range <>) of Interfaces.Unsigned_32;
   procedure Export (Item : Curve; Words : out Word_Array)
     with Pre => Words'First = 0 and then Words'Length = Table_Words;

   type Factor_Matrix is array (1 .. 3, 1 .. 3) of Interfaces.Integer_32;
   type Factor_Row is array (1 .. 3) of Interfaces.Integer_32;
   function Is_Scene_Light (Item : Curve) return Boolean;
   function To_BT709 (Item : Curve) return Factor_Matrix;
   function Scene_Weights return Factor_Row;

private
   use Interfaces;

   --  Light in units of 2 ** (-20): of the scene's for HLG, of Reference_White otherwise.
   Light_Bits : constant := 20;
   type Linear_Table is array (Unsigned_16 range 0 .. Highest_Code) of Integer_64;

   --  Factors with 14 bits after the point.
   Matrix_Bits : constant := 14;
   type Matrix is array (1 .. 3, 1 .. 3) of Integer_64;

   --  Gains with 16 bits after the point, at light values with 7 bits after their leading one. The index is the
   --  upper part of the light's IEEE 754 single precision form, less that of 1; there is one entry more for
   --  interpolation. Light is below 2 ** 27.
   Gain_Bits  : constant := 16;
   Part_Bits  : constant := 16;
   type Gain_Table is array (Unsigned_32 range 0 .. 27 * 128) of Integer_64;

   --  The output for light in units of 2 ** (-16).
   type Output_Table is array (Unsigned_16) of Byte;

   --  What does not depend on the picture.
   type Constant_Tables is record
      PQ, HLG : Linear_Table;
      OOTF    : Gain_Table;
      Output  : Output_Table;
   end record;
   type Constants_Access is access constant Constant_Tables;

   type Curve is limited record
      Shared : Constants_Access := null;
      Is_HLG : Boolean := False;
      To_709 : Matrix := [others => [others => 0]];
      --  T (m) / m.
      Gain   : Gain_Table := [others => 0];
   end record;
end Videolib.Internal.Tone_Curves;

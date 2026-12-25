with Ada.Containers.Vectors;
with Ada.Streams;
with Interfaces;

--  @summary
--  Deterministic fixture construction: a byte builder and closed-form sample patterns.
--  @description
--  Fixtures are written by original Ada code from formulas, so expected decoded values are computed by
--  the same formulas, independently of the library under test. Nothing here is a production encoder.
package Videolib_Fixtures is

   subtype Byte is Ada.Streams.Stream_Element;
   subtype Byte_Array is Ada.Streams.Stream_Element_Array;

   package Byte_Vectors is new Ada.Containers.Vectors (Natural, Byte, Ada.Streams."=");

   --  A growing byte buffer.
   type Builder is tagged record
      Data : Byte_Vectors.Vector;
   end record;

   procedure U8 (B : in out Builder; Value : Natural);
   procedure U16_LE (B : in out Builder; Value : Natural);
   procedure U32_LE (B : in out Builder; Value : Interfaces.Unsigned_32);
   procedure U64_LE (B : in out Builder; Value : Interfaces.Unsigned_64);
   procedure U16_BE (B : in out Builder; Value : Natural);
   procedure U24_BE (B : in out Builder; Value : Natural);
   procedure U32_BE (B : in out Builder; Value : Interfaces.Unsigned_32);
   procedure U64_BE (B : in out Builder; Value : Interfaces.Unsigned_64);
   procedure Text (B : in out Builder; Value : String);
   procedure Bytes (B : in out Builder; Value : Byte_Array);
   procedure Append (B : in out Builder; Other : Builder);

   --  Overwrite 4 bytes at Position (0-based) big- or little-endian (for sizes known later).
   procedure Patch_U32_LE (B : in out Builder; Position : Natural; Value : Interfaces.Unsigned_32);
   procedure Patch_U32_BE (B : in out Builder; Position : Natural; Value : Interfaces.Unsigned_32);

   function Length (B : Builder) return Natural is (Natural (B.Data.Length));

   function To_Array (B : Builder) return Byte_Array;

   --  Sample patterns.
   --  @enum Gradient Each plane a different linear function of position and frame number.
   --  @enum Bars Eight vertical bars whose values depend on the plane and the bar.
   --  @enum Moving_Block A flat background with a bright block that moves two pixels per frame.
   type Pattern is (Gradient, Bars, Moving_Block);

   --  The value (0 .. 255) of the sample at (X, Y) of Plane (1 = luma or R/G, 2, 3, 4) in frame Frame.
   function Sample
     (Kind : Pattern; Plane : Positive; X, Y : Natural; Frame : Natural; Width : Positive) return Natural;

   --  A 16-bit sample for deep formats (Depth significant bits).
   function Deep_Sample
     (Kind : Pattern; Plane : Positive; X, Y : Natural; Frame : Natural; Width : Positive; Depth : Positive)
      return Natural;

   --  64-bit FNV-1a of bytes (for comparing planes in tests).
   function FNV (Data : Byte_Array) return Interfaces.Unsigned_64;

   --  A YUV4MPEG2 stream: header "YUV4MPEG2 W H F A [I] C [X...]", then Frames frames of Kind.
   --  Chroma is the C parameter value ("420jpeg", "422", "444", "mono", ...). Extra is appended to the header
   --  (" XCOLORRANGE=FULL", " Ip"). Frame_Extra is appended to each FRAME tag.
   function Y4M_Stream
     (Width, Height : Positive;
      Chroma        : String;
      Rate_N        : Natural;
      Rate_D        : Natural;
      Frames        : Natural;
      Kind          : Pattern := Gradient;
      Extra         : String := "";
      Frame_Extra   : String := "") return Byte_Array;

   --  The plane sizes of a Y4M chroma mode: chroma width and height for Width x Height.
   procedure Y4M_Planes
     (Chroma : String; Width, Height : Positive; Planes : out Positive; Chroma_W, Chroma_H : out Positive);

end Videolib_Fixtures;

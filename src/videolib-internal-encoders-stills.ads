with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Internal.Encoders.Measures;

--  @summary
--  The pictures that the lossy encoders work on: 8-bit samples of 4:2:0, made from frames of every pixel format.
package Videolib.Internal.Encoders.Stills is

   subtype Pixel_Array is Measures.Pixel_Array;
   type Pixel_Access is access Pixel_Array;
   procedure Release is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);

   subtype Plane_Index is Natural range 0 .. 2;
   type Plane_Set is array (Plane_Index) of Pixel_Access;

   --  Rows of luma are Wide samples apart and there are High of them, those of chroma half as many: the visible part
   --  made larger to whole blocks by repeating its last column and row.
   type Still is record
      Width, Height : Positive := 1;
      Wide, High    : Positive := 2;
      Planes        : Plane_Set;
   end record;

   function Stride_Of (S : Still; P : Plane_Index) return Positive is (if P = 0 then S.Wide else S.Wide / 2);

   --  Its storage in bytes.
   function Size_Of (Width, Height : Positive; Block : Positive) return Byte_Count;

   --  Block is 16 or 64.
   procedure Allocate (S : in out Still; Width, Height : Positive; Block : Positive);
   procedure Free (S : in out Still);

   --  What the samples of a still made from pictures like Like mean. RGB becomes YCbCr with the matrix of BT.709, or of
   --  BT.601 for pictures below 720 rows, in the limited range.
   function Colours_Of (Like : Videolib.Frames.Frame_Info) return Videolib.Colour.Colour_Description;

   --  Samples of more than 8 bits are rounded. Chroma of 4:4:4 and RGB is filtered to lie beside the left luma sample
   --  and between two rows; that of 4:1:1 and 4:1:0 is interpolated.
   procedure Take (S : in out Still; Frame : Videolib.Frames.Frame);

end Videolib.Internal.Encoders.Stills;

package Videolib.Pixel_Formats
  with Preelaborate
is

   --  @summary
   --  Native frame layouts: packing, planes, strides, bit depth and chroma subsampling.
   --  @description
   --  A decoded frame is stored in one of these native formats. Planar formats store each component in its
   --  own plane; packed formats interleave components in one plane. Samples deeper than 8 bits are stored
   --  in 16-bit little-endian units, low bits significant (a 10-bit sample is 0 .. 1023 in 16 bits).
   --
   --  Chroma planes of subsampled formats have Ceiling (Width / 2) columns (4:2:0, 4:2:2) and Ceiling
   --  (Height / 2) rows (4:2:0, 4:4:0), so odd
   --  sizes are represented exactly. Layouts are computed with checked arithmetic: a plane's last byte is
   --  Offset + (Height - 1) * Stride + Row_Bytes - 1, and planes never overlap.

   --  A native frame format.
   --  @enum Gray_8 One plane of 8-bit luma.
   --  @enum Gray_16 One plane of 16-bit little-endian luma (Bit_Depth significant bits).
   --  @enum Gray_Alpha_8 Planes luma and straight alpha; 8-bit.
   --  @enum Gray_Alpha_16 As Gray_Alpha_8 with 16-bit little-endian samples.
   --  @enum YUV420_8 Planes Y, Cb, Cr; chroma halved in both directions; 8-bit.
   --  @enum YUV422_8 Planes Y, Cb, Cr; chroma halved horizontally; 8-bit.
   --  @enum YUV440_8 Planes Y, Cb, Cr; chroma halved vertically only; 8-bit.
   --  @enum YUV444_8 Planes Y, Cb, Cr at full resolution; 8-bit.
   --  @enum YUV420_16 As YUV420_8 with 16-bit little-endian samples.
   --  @enum YUV422_16 As YUV422_8 with 16-bit little-endian samples.
   --  @enum YUV440_16 As YUV440_8 with 16-bit little-endian samples.
   --  @enum YUV444_16 As YUV444_8 with 16-bit little-endian samples.
   --  @enum YUV411_8 Planes Y, Cb, Cr; a chroma sample for four columns; 8-bit.
   --  @enum YUV410_8 Planes Y, Cb, Cr; a chroma sample for four columns and four rows; 8-bit.
   --  @enum YUVA420_8 As YUV420_8 with a fourth plane of straight alpha at full resolution.
   --  @enum YUVA422_8 As YUV422_8 with a fourth plane of straight alpha.
   --  @enum YUVA444_8 As YUV444_8 with a fourth plane of straight alpha.
   --  @enum YUVA420_16 As YUVA420_8 with 16-bit little-endian samples.
   --  @enum YUVA422_16 As YUVA422_8 with 16-bit little-endian samples.
   --  @enum YUVA444_16 As YUVA444_8 with 16-bit little-endian samples.
   --  @enum GBR_8 Planes G, B, R at full resolution; 8-bit (planar RGB).
   --  @enum GBR_16 As GBR_8 with 16-bit little-endian samples.
   --  @enum GBRA_8 As GBR_8 with a fourth plane of straight alpha.
   --  @enum GBRA_16 As GBRA_8 with 16-bit little-endian samples.
   --  @enum RGB_24 Packed R, G, B bytes.
   --  @enum BGR_24 Packed B, G, R bytes.
   --  @enum RGBX_32 Packed R, G, B and one padding byte (opaque).
   --  @enum BGRX_32 Packed B, G, R and one padding byte (opaque).
   --  @enum RGBA_32 Packed R, G, B, A with straight alpha.
   --  @enum BGRA_32 Packed B, G, R, A with straight alpha.
   --  @enum RGBA_64 Packed R, G, B, A of 16 bits each, little-endian, with straight alpha.
   --  @enum YUYV_422 Packed Y0 Cb Y1 Cr (YUY2); even width.
   type Pixel_Format is
     (Gray_8, Gray_16, Gray_Alpha_8, Gray_Alpha_16,
      YUV420_8, YUV422_8, YUV440_8, YUV444_8, YUV420_16, YUV422_16, YUV440_16, YUV444_16,
      YUV411_8, YUV410_8,
      YUVA420_8, YUVA422_8, YUVA444_8, YUVA420_16, YUVA422_16, YUVA444_16,
      GBR_8, GBR_16, GBRA_8, GBRA_16,
      RGB_24, BGR_24, RGBX_32, BGRX_32, RGBA_32, BGRA_32, RGBA_64,
      YUYV_422);

   --  Formats with separate component planes.
   subtype Planar_Format is Pixel_Format range Gray_8 .. GBRA_16;

   --  Planar luma and chroma, some with alpha.
   subtype YUV_Planar_Format is Pixel_Format range YUV420_8 .. YUVA444_16;

   --  Packed formats.
   subtype Packed_Format is Pixel_Format range RGB_24 .. YUYV_422;

   --  The number of a plane, from 1.
   type Plane_Number is range 1 .. 4;

   --  The number of planes a format has.
   --  @param Format The format.
   --  @return 1 for gray and packed formats, 3 for YUV and GBR planar formats, one more for each of them with alpha.
   function Plane_Count (Format : Pixel_Format) return Plane_Number;

   --  Whether a format stores luma and chroma (YCbCr).
   --  @param Format The format.
   --  @return True for Gray, YUV and YUYV formats.
   function Is_YCbCr (Format : Pixel_Format) return Boolean;

   --  Whether a format is gray only.
   --  @param Format The format.
   --  @return True for the Gray formats, with alpha or without.
   function Is_Gray (Format : Pixel_Format) return Boolean is (Format in Gray_8 .. Gray_Alpha_16);

   --  Whether a format carries alpha.
   --  @param Format The format.
   --  @return True for RGBA_32, BGRA_32, RGBA_64 and the planar formats with an alpha plane.
   function Has_Alpha (Format : Pixel_Format) return Boolean is
     (Format in RGBA_32 | BGRA_32 | RGBA_64 | Gray_Alpha_8 | Gray_Alpha_16 | YUVA420_8 .. YUVA444_16
        | GBRA_8 | GBRA_16);

   --  Whether a plane holds the alpha of a planar format. Alpha is straight: the colours are not multiplied by it. It
   --  has the size of the luma plane and always uses the full range of its depth.
   --  @param Format The format.
   --  @param Plane The plane.
   --  @return True for the last plane of a planar format with alpha.
   function Is_Alpha (Format : Pixel_Format; Plane : Plane_Number) return Boolean is
     (Format in Planar_Format and then Has_Alpha (Format) and then Plane = Plane_Count (Format));

   --  Whether a plane holds chroma.
   --  @param Format The format.
   --  @param Plane The plane.
   --  @return True for planes 2 and 3 of the planar YUV formats.
   function Is_Chroma (Format : Pixel_Format; Plane : Plane_Number) return Boolean is
     (Format in YUV_Planar_Format and then Plane in 2 .. 3);

   --  Bytes per sample of a planar format, or per pixel of a packed one.
   --  @param Format The format.
   --  @return The element size in bytes.
   function Element_Bytes (Format : Pixel_Format) return Positive;

   --  Whether samples are stored in 16 bits.
   --  @param Format The format.
   --  @return True for the _16 formats and RGBA_64.
   function Is_Deep (Format : Pixel_Format) return Boolean is
     (Format in Gray_16 | Gray_Alpha_16 | YUV420_16 .. YUV444_16 | YUVA420_16 .. YUVA444_16 | GBR_16 | GBRA_16
        | RGBA_64);

   --  Horizontal chroma subsampling: chroma width is Ceiling (Width / 2 ** Shift).
   --  @param Format The format.
   --  @return 1 for 4:2:0 and 4:2:2, 2 for 4:1:1 and 4:1:0, 0 otherwise.
   function Chroma_Shift_X (Format : Pixel_Format) return Natural;

   --  Vertical chroma subsampling.
   --  @param Format The format.
   --  @return 1 for 4:2:0 and 4:4:0, 2 for 4:1:0, 0 otherwise.
   function Chroma_Shift_Y (Format : Pixel_Format) return Natural;

   --  The 8-bit planar YUV format with given subsampling shifts, or the 16-bit one when Deep.
   --  @param Shift_X Horizontal shift (0 or 1).
   --  @param Shift_Y Vertical shift (0 or 1).
   --  @param Deep Whether samples use 16 bits.
   --  @return The format.
   function YUV_Format (Shift_X, Shift_Y : Natural; Deep : Boolean) return Pixel_Format
     with Pre => Shift_X <= 1 and then Shift_Y <= 1;

   --  One plane's geometry.
   --  @field Width Samples (planar) or pixels (packed) per row.
   --  @field Height Rows.
   --  @field Element_Bytes Bytes per sample or pixel.
   --  @field Row_Bytes Bytes of data in a row: Width * Element_Bytes (YUYV: Width * 2).
   --  @field Stride Bytes from one row's start to the next; at least Row_Bytes.
   --  @field Offset Byte offset of the plane's first row in the frame storage.
   type Plane_Layout is record
      Width         : Natural := 0;
      Height        : Natural := 0;
      Element_Bytes : Positive := 1;
      Row_Bytes     : Byte_Count := 0;
      Stride        : Byte_Count := 0;
      Offset        : Byte_Count := 0;
   end record;

   --  The planes of a layout.
   type Plane_Array is array (Plane_Number) of Plane_Layout;

   --  A frame's storage layout.
   --  @field Format The native format.
   --  @field Bit_Depth Significant bits per sample: 8 for 8-bit formats, 8 .. 16 for 16-bit ones.
   --  @field Width The coded width in pixels.
   --  @field Height The coded height in pixels.
   --  @field Planes The planes; only the first Plane_Count (Format) are used.
   --  @field Total_Bytes The storage size the planes need.
   type Frame_Layout is record
      Format      : Pixel_Format := Gray_8;
      Bit_Depth   : Positive range 8 .. 16 := 8;
      Width       : Natural := 0;
      Height      : Natural := 0;
      Planes      : Plane_Array;
      Total_Bytes : Byte_Count := 0;
   end record;

   --  Compute a contiguous layout: planes in order, each row padded to a multiple of Alignment bytes.
   --  @param Format The format.
   --  @param Width The coded width, positive.
   --  @param Height The coded height, positive.
   --  @param Bit_Depth Significant bits (8 for 8-bit formats).
   --  @param Alignment Row alignment in bytes (1 for none), a power of two up to 64.
   --  @param Layout The layout when Status is Ok.
   --  @param Status Ok, Invalid_Argument (zero size, odd YUYV width, bad depth or alignment) or
   --  Over_Limit (arithmetic overflow).
   procedure Compute_Layout
     (Format    : Pixel_Format;
      Width     : Natural;
      Height    : Natural;
      Bit_Depth : Positive;
      Alignment : Positive;
      Layout    : out Frame_Layout;
      Status    : out Status_Code);

   --  Whether a layout is consistent and fits Storage_Length bytes with no overlapping planes.
   --  @param Layout The layout.
   --  @param Storage_Length The storage size.
   --  @return True when every plane lies inside storage, strides cover rows and planes are disjoint.
   function Is_Valid (Layout : Frame_Layout; Storage_Length : Byte_Count) return Boolean;

   --  A stable development string, such as "yuv420_8".
   --  @param Format The format.
   --  @return Its lower-case name.
   function Format_Image (Format : Pixel_Format) return String;

end Videolib.Pixel_Formats;

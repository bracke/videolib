with Interfaces;
with Videolib.Diagnostics;

package Videolib.Colour is

   --  @summary
   --  Colour metadata, its resolution, and exact integer YCbCr to RGB conversion.
   --  @description
   --  A Colour_Description holds range, matrix coefficients, primaries, transfer characteristics and chroma
   --  siting, each possibly Unknown, with where each value came from. Values use the meanings of ITU-T H.273
   --  (coding-independent code points), which ISO BMFF, Matroska, AVC, VP9 and AV1 share.
   --
   --  Resolve applies the documented fallback for an unsignalled YCbCr source: limited range, BT.601
   --  coefficients for 576 lines or fewer and BT.709 otherwise, each marked Assumed with a diagnostic. A
   --  source that explicitly signals a matrix this library does not convert is not given a fallback: Prepare
   --  reports Unsupported_Feature. Transfer and primaries are preserved, never converted; a request for SDR
   --  output of an HDR transfer (PQ, HLG) is Unsupported_Feature rather than a falsely correct image.
   --
   --  Conversion is integer: each coefficient is the exact rational value of the standard's formula rounded
   --  once to 16 fractional bits, and every result is rounded half up and clamped to 0 .. 255.

   --  Sample range.
   --  @enum Unknown_Range Not signalled.
   --  @enum Limited_Range Video range: luma 16 .. 235, chroma 16 .. 240 (at 8 bits).
   --  @enum Full_Range Full range: 0 .. 2**depth - 1.
   type Colour_Range is (Unknown_Range, Limited_Range, Full_Range);

   --  Matrix coefficients (H.273 MatrixCoefficients).
   --  @enum Unknown_Matrix Not signalled (or code 2, unspecified).
   --  @enum Identity_Matrix Code 0: RGB stored as G, B, R.
   --  @enum BT709_Matrix Code 1.
   --  @enum FCC_Matrix Code 4.
   --  @enum BT470BG_Matrix Code 5 (coefficients equal to BT.601).
   --  @enum BT601_Matrix Code 6 (SMPTE 170M).
   --  @enum SMPTE240M_Matrix Code 7.
   --  @enum YCgCo_Matrix Code 8.
   --  @enum BT2020_NCL_Matrix Code 9.
   --  @enum BT2020_CL_Matrix Code 10; not converted.
   --  @enum Other_Matrix Another or reserved code; not converted.
   type Matrix_Coefficients is
     (Unknown_Matrix, Identity_Matrix, BT709_Matrix, FCC_Matrix, BT470BG_Matrix, BT601_Matrix,
      SMPTE240M_Matrix, YCgCo_Matrix, BT2020_NCL_Matrix, BT2020_CL_Matrix, Other_Matrix);

   --  Colour primaries (H.273 ColourPrimaries).
   --  @enum Unknown_Primaries Not signalled.
   --  @enum BT709_Primaries Code 1 (also sRGB).
   --  @enum BT470M_Primaries Code 4.
   --  @enum BT470BG_Primaries Code 5.
   --  @enum SMPTE170M_Primaries Code 6.
   --  @enum SMPTE240M_Primaries Code 7.
   --  @enum Film_Primaries Code 8.
   --  @enum BT2020_Primaries Code 9.
   --  @enum XYZ_Primaries Code 10.
   --  @enum DCI_P3_Primaries Code 11.
   --  @enum Display_P3_Primaries Code 12.
   --  @enum EBU3213_Primaries Code 22.
   --  @enum Other_Primaries Another or reserved code.
   type Colour_Primaries is
     (Unknown_Primaries, BT709_Primaries, BT470M_Primaries, BT470BG_Primaries, SMPTE170M_Primaries,
      SMPTE240M_Primaries, Film_Primaries, BT2020_Primaries, XYZ_Primaries, DCI_P3_Primaries,
      Display_P3_Primaries, EBU3213_Primaries, Other_Primaries);

   --  Transfer characteristics (H.273 TransferCharacteristics).
   --  @enum Unknown_Transfer Not signalled.
   --  @enum BT709_Transfer Code 1.
   --  @enum Gamma22_Transfer Code 4.
   --  @enum Gamma28_Transfer Code 5.
   --  @enum SMPTE170M_Transfer Code 6.
   --  @enum SMPTE240M_Transfer Code 7.
   --  @enum Linear_Transfer Code 8.
   --  @enum Log_Transfer Codes 9 and 10.
   --  @enum IEC61966_2_4_Transfer Code 11.
   --  @enum BT1361_Transfer Code 12.
   --  @enum SRGB_Transfer Code 13.
   --  @enum BT2020_Transfer Codes 14 and 15.
   --  @enum PQ_Transfer Code 16 (SMPTE ST 2084); HDR.
   --  @enum SMPTE428_Transfer Code 17.
   --  @enum HLG_Transfer Code 18 (ARIB STD-B67); HDR.
   --  @enum Other_Transfer Another or reserved code.
   type Transfer_Characteristics is
     (Unknown_Transfer, BT709_Transfer, Gamma22_Transfer, Gamma28_Transfer, SMPTE170M_Transfer,
      SMPTE240M_Transfer, Linear_Transfer, Log_Transfer, IEC61966_2_4_Transfer, BT1361_Transfer,
      SRGB_Transfer, BT2020_Transfer, PQ_Transfer, SMPTE428_Transfer, HLG_Transfer, Other_Transfer);

   --  Chroma sample location (H.273 / AVC VUI chroma_sample_loc_type).
   --  @enum Unknown_Location Not signalled.
   --  @enum Left_Location Type 0: co-sited horizontally with the left luma sample, vertically centred.
   --  @enum Center_Location Type 1: centred both ways (JPEG, MPEG-1).
   --  @enum Top_Left_Location Type 2: co-sited with the top-left luma sample.
   --  @enum Top_Location Type 3.
   --  @enum Bottom_Left_Location Type 4.
   --  @enum Bottom_Location Type 5.
   type Chroma_Location is
     (Unknown_Location, Left_Location, Center_Location, Top_Left_Location, Top_Location, Bottom_Left_Location,
      Bottom_Location);

   --  Where a value came from.
   --  @enum Not_Signalled Nothing said it.
   --  @enum Assumed The documented fallback chose it.
   --  @enum From_Container The container signalled it.
   --  @enum From_Codec The bitstream signalled it.
   --  @enum From_Caller The caller overrode it.
   type Value_Source is (Not_Signalled, Assumed, From_Container, From_Codec, From_Caller);

   --  A source's colour metadata.
   --  @field Sample_Range The range.
   --  @field Matrix The matrix coefficients.
   --  @field Primaries The primaries.
   --  @field Transfer The transfer characteristics.
   --  @field Location The chroma siting.
   --  @field Range_Source Where Sample_Range came from.
   --  @field Matrix_Source Where Matrix came from.
   --  @field Primaries_Source Where Primaries came from.
   --  @field Transfer_Source Where Transfer came from.
   --  @field Location_Source Where Location came from.
   type Colour_Description is record
      Sample_Range     : Colour_Range := Unknown_Range;
      Matrix           : Matrix_Coefficients := Unknown_Matrix;
      Primaries        : Colour_Primaries := Unknown_Primaries;
      Transfer         : Transfer_Characteristics := Unknown_Transfer;
      Location         : Chroma_Location := Unknown_Location;
      Range_Source     : Value_Source := Not_Signalled;
      Matrix_Source    : Value_Source := Not_Signalled;
      Primaries_Source : Value_Source := Not_Signalled;
      Transfer_Source  : Value_Source := Not_Signalled;
      Location_Source  : Value_Source := Not_Signalled;
   end record;

   --  Nothing known.
   Unspecified : constant Colour_Description := (others => <>);

   --  The matrix for an H.273 MatrixCoefficients code.
   --  @param Code The code.
   --  @return The matrix; Unknown_Matrix for 2, Other_Matrix for any code not listed.
   function Matrix_From_Code (Code : Natural) return Matrix_Coefficients;

   --  The primaries for an H.273 ColourPrimaries code.
   --  @param Code The code.
   --  @return The primaries; Unknown_Primaries for 0 and 2.
   function Primaries_From_Code (Code : Natural) return Colour_Primaries;

   --  The transfer for an H.273 TransferCharacteristics code.
   --  @param Code The code.
   --  @return The transfer; Unknown_Transfer for 0 and 2.
   function Transfer_From_Code (Code : Natural) return Transfer_Characteristics;

   --  The chroma location for an H.273 chroma_sample_loc_type value (0 .. 5).
   --  @param Code The value.
   --  @return The location; Unknown_Location for other values.
   function Location_From_Code (Code : Natural) return Chroma_Location;

   --  A CIE 1931 chromaticity in units of 0.00002 (H.264 D.2.29 and ISO/IEC 14496-12 mdcv).
   --  @field X The x coordinate: 15_635 is 0.3127.
   --  @field Y The y coordinate.
   type Chromaticity is record
      X : Natural range 0 .. 65_535 := 0;
      Y : Natural range 0 .. 65_535 := 0;
   end record;

   --  The display a picture was graded on (SMPTE ST 2086). Values are as signalled.
   --  @field Known Whether it is signalled; the other fields mean nothing otherwise.
   --  @field Red The red primary.
   --  @field Green The green primary.
   --  @field Blue The blue primary.
   --  @field White The white point.
   --  @field Maximum Its highest luminance in units of 0.0001 cd/m2.
   --  @field Minimum Its lowest luminance in units of 0.0001 cd/m2.
   type Mastering_Display is record
      Known   : Boolean := False;
      Red     : Chromaticity;
      Green   : Chromaticity;
      Blue    : Chromaticity;
      White   : Chromaticity;
      Maximum : Natural_64 := 0;
      Minimum : Natural_64 := 0;
   end record;

   --  How bright the content is (CTA-861.3). Values are as signalled; 0 means that a value is not given.
   --  @field Known Whether it is signalled.
   --  @field Maximum_Content The brightest pixel of the stream in cd/m2 (MaxCLL).
   --  @field Maximum_Average The highest average light level of a frame in cd/m2 (MaxFALL).
   type Content_Light is record
      Known           : Boolean := False;
      Maximum_Content : Natural := 0;
      Maximum_Average : Natural := 0;
   end record;

   --  What a stream says about its light levels.
   --  @field Mastering The mastering display.
   --  @field Content The content light levels.
   type Light_Metadata is record
      Mastering : Mastering_Display;
      Content   : Content_Light;
   end record;

   --  Combine container and codec light metadata: each part the codec signals takes precedence.
   --  @param Codec What the bitstream signalled.
   --  @param Container What the container signalled.
   --  @return The merged metadata.
   function Merge (Codec, Container : Light_Metadata) return Light_Metadata is
     (Mastering => (if Codec.Mastering.Known then Codec.Mastering else Container.Mastering),
      Content   => (if Codec.Content.Known then Codec.Content else Container.Content));

   --  Combine container and codec metadata: the codec's explicit values take precedence (each binding
   --  documents its own rule); a contradiction between two explicit values is reported.
   --  @param Codec What the bitstream signalled.
   --  @param Container What the container signalled.
   --  @param Diagnostics Receives Colour_Conflict for contradicting explicit values.
   --  @return The merged description.
   function Merge
     (Codec       : Colour_Description;
      Container   : Colour_Description;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List) return Colour_Description;

   --  Apply the documented fallback to unsignalled YCbCr values.
   --  @param Item The description.
   --  @param Height The coded height (selects BT.601 for 576 lines or fewer).
   --  @param Is_RGB True for an RGB source (identity matrix, full range).
   --  @param Diagnostics Receives Colour_Assumed for each assumed value.
   --  @return The description with Unknown range and matrix replaced and marked Assumed.
   function Resolve
     (Item        : Colour_Description;
      Height      : Natural;
      Is_RGB      : Boolean;
      Diagnostics : in out Videolib.Diagnostics.Diagnostic_List) return Colour_Description;

   --  Whether a transfer is high dynamic range.
   --  @param Transfer The transfer.
   --  @return True for PQ and HLG.
   function Is_HDR (Transfer : Transfer_Characteristics) return Boolean is
     (Transfer in PQ_Transfer | HLG_Transfer);

   --  Integer coefficients for converting one YCbCr layout to RGB.
   type Conversion is private;

   --  The highest value of a conversion's output, which full scale becomes.
   subtype Output_Peak is Positive range 255 .. 65_535;

   --  Prepare a conversion for a resolved description.
   --  @param Item The description, after Resolve.
   --  @param Bit_Depth The sample depth (8 .. 16).
   --  @param Allow_HDR Whether an HDR transfer may be converted without tone mapping (False refuses it).
   --  @param Result The conversion when Status is Ok.
   --  @param Status Ok, Invalid_Argument for another depth, or Unsupported_Feature for an unconverted matrix or
   --  a refused HDR transfer.
   --  @param Peak The highest output value: 255 for To_RGB, Gray_Level and To_RGBA, up to 65535 for To_Codes.
   procedure Prepare
     (Item      : Colour_Description;
      Bit_Depth : Positive;
      Allow_HDR : Boolean;
      Result    : out Conversion;
      Status    : out Status_Code;
      Peak      : Output_Peak := 255);

   --  Convert one YCbCr sample triple to 8-bit RGB.
   --  @param Item The conversion.
   --  @param Y The luma sample.
   --  @param Cb The blue-difference sample.
   --  @param Cr The red-difference sample.
   --  @param R The red output.
   --  @param G The green output.
   --  @param B The blue output.
   procedure To_RGB (Item : Conversion; Y, Cb, Cr : Natural; R, G, B : out Byte)
     with Inline;

   --  Convert one YCbCr sample triple to RGB values from 0 to the peak the conversion was prepared for.
   --  @param Item The conversion.
   --  @param Y The luma sample.
   --  @param Cb The blue-difference sample.
   --  @param Cr The red-difference sample.
   --  @param R The red output.
   --  @param G The green output.
   --  @param B The blue output.
   procedure To_Codes (Item : Conversion; Y, Cb, Cr : Natural; R, G, B : out Natural)
     with Inline;

   --  A row of samples or colour values.
   type Value_Row is array (Natural range <>) of Interfaces.Integer_32;

   --  Convert a row of YCbCr samples as To_Codes does one.
   --  @param Item The conversion.
   --  @param Y The luma samples, none negative.
   --  @param Cb The blue-difference samples, as many.
   --  @param Cr The red-difference samples, as many.
   --  @param R The red output.
   --  @param G The green output.
   --  @param B The blue output.
   procedure To_Codes (Item : Conversion; Y, Cb, Cr : Value_Row; R, G, B : out Value_Row)
     with Pre => Cb'Length = Y'Length and then Cr'Length = Y'Length and then R'Length = Y'Length
                 and then G'Length = Y'Length and then B'Length = Y'Length;

   --  Convert a luma sample to an 8-bit gray level.
   --  @param Item The conversion.
   --  @param Y The luma sample.
   --  @return The gray level.
   function Gray_Level (Item : Conversion; Y : Natural) return Byte
     with Inline;

   --  Whether the conversion is the identity matrix (planes hold G, B, R).
   --  @param Item The conversion.
   --  @return True for Identity_Matrix.
   function Is_Identity (Item : Conversion) return Boolean;

   --  Whether To_RGBA serves a conversion.
   --  @param Item The conversion.
   --  @return True for an 8-bit YCbCr matrix conversion; False for identity, YCgCo and deeper samples.
   function Has_Rows (Item : Conversion) return Boolean;

   --  Convert a row of 8-bit samples to R, G, B, 255 quadruples: the values of To_RGB on each sample, faster.
   --  @param Item A conversion for which Has_Rows is True.
   --  @param Y The luma samples.
   --  @param Cb The blue-difference samples, one for each luma sample.
   --  @param Cr The red-difference samples, one for each luma sample.
   --  @param Pixels The quadruples.
   procedure To_RGBA (Item : Conversion; Y, Cb, Cr : Byte_Array; Pixels : out Byte_Array)
     with Pre => Has_Rows (Item) and then Cb'Length = Y'Length and then Cr'Length = Y'Length
                 and then Pixels'Length = 4 * Y'Length;

   --  The factors for red, green and blue (rows) of Y, Cb and Cr.
   type Factor_Matrix is array (1 .. 3, 1 .. 3) of Interfaces.Integer_32;

   --  A conversion as whole numbers, to compute it elsewhere, as on a graphics card: each colour is the sum of
   --  By (colour, 1) * (Y - Luma_Zero), By (colour, 2) * (Cb - Chroma_Zero) and By (colour, 3) * (Cr - Chroma_Zero),
   --  plus 32768, divided by 65536 and rounded down, and limited to 0 .. Highest.
   --  @field Luma_Zero The luma sample of black.
   --  @field Chroma_Zero The chroma sample without colour.
   --  @field Highest The highest result.
   --  @field By The factors.
   type Factors is record
      Luma_Zero   : Natural := 0;
      Chroma_Zero : Natural := 0;
      Highest     : Output_Peak := 255;
      By          : Factor_Matrix := [others => [others => 0]];
   end record;

   --  The whole numbers of a conversion, which give the values of To_Codes.
   --  @param Item The conversion.
   --  @return Its factors.
   function Factors_Of (Item : Conversion) return Factors;

private
   type Conversion is record
      Identity : Boolean := False;
      YCgCo    : Boolean := False;
      Depth    : Positive := 8;
      Peak     : Output_Peak := 255;
      Y_Offset : Integer := 16;
      C_Offset : Integer := 128;
      Y_Scale  : Long_Long_Integer := 0;
      Cr_R     : Long_Long_Integer := 0;
      Cb_G     : Long_Long_Integer := 0;
      Cr_G     : Long_Long_Integer := 0;
      Cb_B     : Long_Long_Integer := 0;
      --  Full-range identity data is scaled by 255 / (2**depth - 1); limited identity by 255 / (219 s).
      Full     : Boolean := False;
   end record;
end Videolib.Colour;

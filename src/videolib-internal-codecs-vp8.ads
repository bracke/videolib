with Videolib.Internal.Codecs.VP8_Tables;
with Videolib.Internal.Worker_Pools;
with Videolib.Internal.Sample_Filters;

--  @summary
--  VP8 decoder (RFC 6386).
--  @description
--  Decodes every VP8 frame of RFC 6386: key and inter frames, versions 0 to 3 (six-tap, bilinear and
--  full-pixel prediction), segmentation, normal and simple loop filters with mode and reference deltas, one to
--  eight token partitions, golden and altref references with sign bias, and hidden frames (decoded into the
--  references, never emitted). The output is cropped YUV420_8. Decoding follows the normative sections of the
--  RFC; the reference decoder in its section 20 settles details the prose leaves open. Inter frames need a
--  preceding key frame: after Configure or Reset, packets up to the next key frame are refused with
--  Codec_Missing_Reference.
package Videolib.Internal.Codecs.VP8 is

   --  The decoder state.
   type VP8_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out VP8_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out VP8_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out VP8_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out VP8_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out VP8_Decoder);

   --  Macroblock rows are decoded and filtered as a wavefront when a pool is given.
   --  @param Codec The decoder.
   --  @return True.
   overriding function Uses_Workers (Codec : VP8_Decoder) return Boolean is (True);

private

   use VP8_Tables;

   subtype Pixel_Array is Videolib.Internal.Sample_Filters.Pixel_Array;
   type Pixel_Access is access Pixel_Array;

   --  One plane of a picture, macroblock aligned.
   type Plane is record
      Data   : Pixel_Access;
      Width  : Natural := 0;
      Height : Natural := 0;
   end record;

   type Plane_Index is range 1 .. 3;
   type Picture is array (Plane_Index) of Plane;

   --  Four pictures: the current one and the last, golden and altref references.
   type Picture_Slot is range 0 .. 3;
   type Picture_Pool is array (Picture_Slot) of Picture;

   --  A motion vector in eighths of a pixel of its plane (luma vectors are always even).
   type Motion_Vector is record
      Row : Integer := 0;
      Col : Integer := 0;
   end record;

   type MB_Mode is (DC_Pred, V_Pred, H_Pred, TM_Pred, B_Pred, Nearest_MV, Near_MV, Zero_MV, New_MV, Split_MV);
   subtype Intra_Mode is MB_Mode range DC_Pred .. B_Pred;

   --  0 is the current frame (intra), 1 last, 2 golden, 3 altref.
   subtype Reference is Natural range 0 .. 3;

   type Bmode_Array is array (0 .. 15) of Intra_Bmode;
   type MV_Array is array (0 .. 15) of Motion_Vector;

   --  The decoded prediction record of one macroblock.
   type MB_Info is record
      Y_Mode  : MB_Mode := DC_Pred;
      UV_Mode : MB_Mode := DC_Pred;
      Ref     : Reference := 0;
      MV      : Motion_Vector;
      Bmodes  : Bmode_Array := [others => B_DC];
      MVs     : MV_Array;
      Segment : Natural range 0 .. 3 := 0;
      Skip    : Boolean := False;
      Coded   : Boolean := False;
   end record;

   --  Rows -1 .. MB_Rows - 1 and columns -1 .. MB_Cols - 1; row and column -1 are the zero border.
   type MB_Grid is array (Integer range <>, Integer range <>) of MB_Info;
   type MB_Grid_Access is access MB_Grid;

   type MV_Probs is array (0 .. 18) of Prob;
   type MV_Prob_Pair is array (0 .. 1) of MV_Probs;
   type Y_Mode_Probs is array (0 .. 3) of Prob;
   type UV_Mode_Probs is array (0 .. 2) of Prob;

   --  The probabilities that persist between frames (and are saved when refresh_entropy_probs is 0).
   type Entropy is record
      Coeff   : Prob_Table := Default_Coeff_Probs;
      MV      : MV_Prob_Pair := [others => [others => 128]];
      Y_Mode  : Y_Mode_Probs := [others => 128];
      UV_Mode : UV_Mode_Probs := [others => 128];
   end record;

   type Segment_Values is array (0 .. 3) of Integer;
   type Delta_Values is array (0 .. 3) of Integer;
   type Tree_Probs is array (0 .. 2) of Prob;

   --  The dequantised coefficients of a block, of a macroblock (16 luma, 8 chroma and the luma DC block) and of the
   --  macroblocks of a row.
   type Block_Coeffs is array (0 .. 15) of Integer;
   type MB_Coeffs is array (0 .. 24) of Block_Coeffs;
   type Row_Coeffs is array (Natural range <>) of MB_Coeffs;
   type Row_Coeffs_Access is access Row_Coeffs;
   type Row_Coeffs_List is array (0 .. Worker_Pools.Max_Helpers) of Row_Coeffs_Access;

   type VP8_Decoder is new Codec_Decoder with record
      Track          : Videolib.Tracks.Track_Info;
      Account        : Memory_Budget.Account;
      Width, Height  : Natural := 0;
      MB_Cols        : Natural := 0;
      MB_Rows        : Natural := 0;
      Pool           : Picture_Pool;
      Pool_Bytes     : Byte_Count := 0;
      Grid           : MB_Grid_Access;
      Grid_Bytes     : Byte_Count := 0;
      --  With helper tasks: the coefficients of the rows being decoded, one for each task that may decode one.
      Row_Stores     : Row_Coeffs_List := [others => null];
      Has_Key        : Boolean := False;
      Last_Slot      : Picture_Slot := 0;
      Golden_Slot    : Picture_Slot := 0;
      Alt_Slot       : Picture_Slot := 0;
      Probs          : Entropy;
      Seg_Enabled    : Boolean := False;
      Seg_Update_Map : Boolean := False;
      Seg_Abs        : Boolean := False;
      Seg_Quant      : Segment_Values := [others => 0];
      Seg_Filter     : Segment_Values := [others => 0];
      Seg_Tree       : Tree_Probs := [others => 255];
      Delta_Enabled  : Boolean := False;
      Ref_Delta      : Delta_Values := [others => 0];
      Mode_Delta     : Delta_Values := [others => 0];
      --  The decoder's helper tasks, or null for the serial reference path.
      Workers : Worker_Pools.Pool_Access := null;
   end record;

end Videolib.Internal.Codecs.VP8;

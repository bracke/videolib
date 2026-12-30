with Videolib.Internal.Codecs.VP8_Common;
with Videolib.Internal.Codecs.VP8_Tables;
with Videolib.Internal.Worker_Pools;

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

   use VP8_Common;
   use VP8_Tables;

   --  Four pictures: the current one and the last, golden and altref references.
   type Picture_Slot is range 0 .. 3;
   type Picture_Pool is array (Picture_Slot) of Picture;

   type Segment_Values is array (0 .. 3) of Integer;
   type Delta_Values is array (0 .. 3) of Integer;
   type Tree_Probs is array (0 .. 2) of Prob;

   --  The dequantised coefficients of a macroblock (16 luma, 8 chroma and the luma DC block) and of the macroblocks of
   --  a row.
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

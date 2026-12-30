--  @summary
--  The loop filter of VP9 (section 8.8).
private package Videolib.Internal.Codecs.VP9.Loop_Filter is

   Max_Loop_Filter : constant := 63;

   --  The filter level by segment, reference frame and mode type.
   type Level_Table is array (0 .. 7, 0 .. 3, 0 .. 1) of Natural range 0 .. Max_Loop_Filter;

   --  The levels of the current frame (section 8.8.1).
   --  @param Codec The decoder, with the frame's headers read.
   --  @return The table.
   function Levels (Codec : VP9_Decoder) return Level_Table;

   --  Filter one superblock of the current picture. It reads and writes samples of its own area and of the eight
   --  before its left and top edges only, and reads the modes of its own area.
   --  @param Codec The decoder.
   --  @param Levels The frame's levels.
   --  @param SB_Row The superblock's row.
   --  @param SB_Col The superblock's column.
   procedure Filter_Superblock (Codec : in out VP9_Decoder; Levels : Level_Table; SB_Row, SB_Col : Natural);
end Videolib.Internal.Codecs.VP9.Loop_Filter;

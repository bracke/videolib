with Videolib.Internal.Codecs.VP9.Coding_Work;
with Videolib.Internal.Encoders;
with Videolib.Internal.Encoders.Stills;

--  @summary
--  How the blocks of a VP9 picture are to be coded.
private package Videolib.Internal.Codecs.VP9.Coding_Search is

   --  Fill the grid, the levels and the picture before its loop filter in W. Rows of superblocks are worked on side by
   --  side, each two superblocks behind the one above; the result does not depend on how many there are at once.
   --  @param W The frame; its header, references, probabilities, costs and steps are set.
   --  @param From The picture to code, in whole superblocks.
   procedure Analyse
     (W    : aliased in out Coding_Work.Work_Frame;
      From : aliased Encoders.Stills.Still;
      How  : Encoders.Effort;
      Pool : Worker_Pools.Pool_Access);

end Videolib.Internal.Codecs.VP9.Coding_Search;

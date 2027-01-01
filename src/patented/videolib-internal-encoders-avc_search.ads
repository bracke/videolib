with Videolib.Internal.Encoders.AVC_Pictures;
with Videolib.Internal.Encoders.AVC_Slices;
with Videolib.Internal.Encoders.AVC_Writing;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Worker_Pools;

--  @summary
--  Choosing how to code each macroblock of a picture: prediction, vectors, transforms and levels.
--  @description
--  Rows of macroblocks are worked on at the same time, each two macroblocks behind the one above, so that every
--  macroblock sees its neighbours as they will be coded; the choices are the same for any number of tasks. What is
--  chosen goes into the slice's current picture, whose samples are complete but for the edge filter, and into Levels.
package Videolib.Internal.Encoders.AVC_Search is

   procedure Analyse
     (S      : aliased AVC_Slices.Slice;
      From   : aliased Stills.Still;
      How    : Effort;
      Costs  : aliased AVC_Writing.Bin_Costs;
      Levels : aliased in out AVC_Pictures.Level_Store;
      Pool   : Worker_Pools.Pool_Access);

end Videolib.Internal.Encoders.AVC_Search;

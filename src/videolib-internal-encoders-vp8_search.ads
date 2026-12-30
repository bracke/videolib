with Videolib.Internal.Codecs.VP8_Common;
with Videolib.Internal.Encoders.Motion;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Encoders.VP8_Blocks;
with Videolib.Internal.Worker_Pools;

--  @summary
--  Choosing how each macroblock of a VP8 picture is coded, by what it costs in bits and in differences.
package Videolib.Internal.Encoders.VP8_Search is

   use Videolib.Internal.Codecs.VP8_Common;
   use Videolib.Internal.Encoders.VP8_Blocks;

   type Reference_Picture is array (Plane_Index) of Motion.Reference_Plane;
   type Reference_Access is access Reference_Picture;
   type Reference_Set is array (Reference range 1 .. 3) of Reference_Access;

   --  What a macroblock says to those below it and to its right.
   type Flow is record
      Below, Right : Context_Set := [others => 0];
   end record;

   --  Row and column -1 are all zero.
   type Flow_Grid is array (Integer range <>, Integer range <>) of Flow;
   type Flow_Access is access Flow_Grid;
   type Level_Store is array (Natural range <>, Natural range <>) of Macroblock_Levels;
   type Level_Access is access Level_Store;

   type Mode_Costs is array (Intra_Mode) of Natural;
   type Reference_Costs is array (Reference) of Natural;
   type Skip_Costs is array (Boolean) of Natural;

   --  A picture on its way.
   --  @field Grid How the macroblocks are coded; before, how those of the last picture were.
   --  @field Planes What the decoder has, before its filter.
   --  @field References Those that can be used; null for one that is the same as another.
   --  @field Plain Whether macroblocks may not be split.
   type Work_Picture is limited record
      Cols, Rows : Positive := 1;
      Key        : Boolean := True;
      Plain      : Boolean := False;
      Grid       : MB_Grid_Access;
      Flows      : Flow_Access;
      Levels     : Level_Access;
      Planes     : Picture;
      References : Reference_Set;
      Factors    : Quantiser;
      Step       : Long_Float := 1.0;
      Tokens     : Cost_Set;
      Vectors    : Vector_Costs;
      Y_Modes    : Mode_Costs := [others => 0];
      UV_Modes   : Mode_Costs := [others => 0];
      Choices    : Reference_Costs := [others => 0];
      Skips      : Skip_Costs := [others => 0];
   end record;

   --  The filter of VP8 for vectors between samples.
   function Kernels return Motion.Kernel_Set;

   procedure Analyse
     (P    : aliased in out Work_Picture;
      From : aliased Stills.Still;
      How  : Effort;
      Pool : Worker_Pools.Pool_Access);

end Videolib.Internal.Encoders.VP8_Search;

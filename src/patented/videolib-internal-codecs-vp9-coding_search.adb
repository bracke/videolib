with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Codecs.VP9.Coding_Blocks;
with Videolib.Internal.Codecs.VP9.Shared;
with Videolib.Internal.Codecs.VP9_Transforms;
with Videolib.Internal.Encoders.Measures;
with Videolib.Internal.Encoders.Motion;

package body Videolib.Internal.Codecs.VP9.Coding_Search is

   use Interfaces;
   use Coding_Blocks;
   use Coding_Work;
   use VP9.Shared;
   use type Encoders.Effort;
   use type Worker_Pools.Pool_Access;

   package Motion renames Videolib.Internal.Encoders.Motion;
   package Measures renames Videolib.Internal.Encoders.Measures;
   package Stills renames Videolib.Internal.Encoders.Stills;

   type Kernel_List is array (Natural range 0 .. 2) of Motion.Kernel_Set;
   Kernels : constant Kernel_List := [for F in 0 .. 2 => [for K in 0 .. 7 => Filter_Taps (F, 2 * K)]];
   type Fine_List is array (Natural range 0 .. 2) of Motion.Fine_Kernel_Set;
   Fine_Kernels : constant Fine_List := [for F in 0 .. 2 => [for K in 0 .. 15 => Filter_Taps (F, K)]];

   Key_Y  : constant Cost_Table_3 := Key_Y_Costs;
   Key_UV : constant Cost_Table_2 := Key_UV_Costs;

   --  What is left out because a cheaper look says that it will not be the best; shares are in hundredths.
   --  @field Alike Look at halves only if the whole square and its quarters cost nearly the same: the smaller of
   --  the costs is at least this share of the larger.
   --  @field Fraction Look for fractions of a sample only if whole samples cost at most this share of the best.
   --  @field Whole Look at the whole square only if smaller ones are guessed to cost at least this share of it.
   --  @field Halves Look at halves only if they are guessed to cost at most this share of the best of the others.
   type Shortcuts is record
      Alike, Fraction, Whole, Halves : Positive;
   end record;
   type Shortcut_List is array (Encoders.Effort) of Shortcuts;
   Shortcuts_For : constant Shortcut_List :=
     [Encoders.Fast | Encoders.Normal => (Alike => 85, Fraction => 130, Whole => 80, Halves => 125),
      Encoders.Best                   => (Alike => 70, Fraction => 150, Whole => 70, Halves => 160)];

   Never : constant Integer_64 := Integer_64'Last / 4;

   --  Which transform blocks beside have coefficients.
   subtype Flag is Natural range 0 .. 1;
   type Flow_Table is array (Plane_Index, Natural range 0 .. 15) of Flag;
   type Part_Flow is array (Natural range 0 .. 15) of Flag;
   type Part_Line is array (Natural range 0 .. 7) of Natural;
   type Contexts is record
      Above, Left           : Flow_Table := [others => [others => 0]];
      Above_Part, Left_Part : Part_Line := [others => 0];
   end record;

   --  A square of the frame as it is coded.
   type Mode_Square is array (Natural range 0 .. 7, Natural range 0 .. 7) of Mode_Info;
   type Byte_Square is array (Natural range 0 .. 7, Natural range 0 .. 7) of Unsigned_8;
   type Plane_Copy is record
      Pixels : Pixel_Array (0 .. 4_095);
      Levels : Level_List (0 .. 4_095);
      Ends   : End_List (0 .. 255);
   end record;
   type Plane_Copies is array (Plane_Index) of Plane_Copy;
   type Region is record
      Grid   : Mode_Square;
      UV     : Byte_Square;
      Planes : Plane_Copies;
      After  : Contexts;
   end record;
   type Region_List is array (Natural range 0 .. 3) of Region;
   type Regions_Access is access Region_List;
   procedure Free is new Ada.Unchecked_Deallocation (Region_List, Regions_Access);

   --  Coefficients for a plane of a block, places counted from its first sample.
   type Coded_Plane is record
      Levels : Level_List (0 .. 4_095);
      Ends   : End_List (0 .. 255);
      Above  : Part_Flow;
      Left   : Part_Flow;
      Error  : Integer_64 := 0;
      Bits   : Natural := 0;
      Any    : Boolean := False;
   end record;
   type Coded_Planes is array (Plane_Index) of Coded_Plane;
   type Predictions is array (Plane_Index) of Pixel_Array (0 .. 4_095);     --  rows are 64 samples apart
   type Bench is record
      Coded : Coded_Planes;
      Guess : Predictions;
      First : Pixel_Array (0 .. 4_095);
      Other : Pixel_Array (0 .. 4_095);
   end record;
   type Bench_Access is access Bench;
   procedure Free is new Ada.Unchecked_Deallocation (Bench, Bench_Access);

   --  A way to predict a block from other pictures. Bits are those of the references, mode, filter and vectors.
   type Choice is record
      Refs   : Reference_Pair := [Last_Frame, None];
      Mode   : Natural range Nearest_MV .. New_MV := Zero_MV;
      MVs    : MV_List;
      Filter : Natural range 0 .. 2 := 0;
      Bits   : Natural := 0;
      Cost   : Natural := Natural'Last;
   end record;
   type Choice_List is array (Positive range <>) of Choice;

   type Intra_Choice is record
      Tx    : Tx_Range := 0;
      UV    : Natural range 0 .. 9 := 0;
      Modes : Sub_Mode_Array := [others => 0];
   end record;

   --  What a square of the picture would cost, guessed from whole samples and absolute differences: predicted as one
   --  block from each reference, as two halves above each other (1) or side by side (2), and in the best way with
   --  smaller squares.
   type Vector_Set is array (Last_Frame .. Altref_Frame) of Motion.Vector;
   type Cost_Set is array (Last_Frame .. Altref_Frame) of Natural;
   type Half_Costs is array (1 .. 2) of Natural;
   type Square_Guess is record
      Vectors : Vector_Set := [others => (0, 0)];
      Costs   : Cost_Set := [others => Natural'Last];
      Least   : Natural := 0;
      Halves  : Half_Costs := [others => 0];
      Tree    : Natural := 0;
   end record;
   --  Of a superblock: the whole, then its quarters and so on, by rows.
   type Estimate_List is array (Natural range 0 .. 84) of Square_Guess;
   type First_List is array (Natural range 0 .. 3) of Natural;
   First_Of : constant First_List := [21, 5, 1, 0];

   --  The one for the square of 8 * 2 ** Log samples with the block at (Row, Col) in units of eight samples.
   function Estimate_At (Row, Col, Log : Natural) return Natural is
     (First_Of (Log) + (Row mod 8) / 2 ** Log * 2 ** (3 - Log) + (Col mod 8) / 2 ** Log);

   type Row_Job
     (W        : not null access Work_Frame;
      From     : not null access constant Stills.Still;
      Last_Row : Natural) is limited new Worker_Pools.Job with
   record
      How      : Encoders.Effort := Encoders.Normal;
      Lambda   : Positive := 1;         --  16 times what a bit is worth in transformed differences
      Square   : Integer_64 := 1;       --  16 times what it is worth in squared differences
      Position : Worker_Pools.Progress (Last_Row);
   end record;

   overriding procedure Run (Item : in out Row_Job; Part : Natural);

   overriding procedure Run (Item : in out Row_Job; Part : Natural) is separate;

   procedure Analyse
     (W    : aliased in out Work_Frame;
      From : aliased Stills.Still;
      How  : Encoders.Effort;
      Pool : Worker_Pools.Pool_Access)
   is
      Rows : constant Positive := W.Model.Header.SB_Rows;
      Work : aliased Row_Job (W'Unchecked_Access, From'Unchecked_Access, Rows - 1);
   begin
      Work.How := How;
      Work.Square := Integer_64'Max (1, Integer_64 (16.0 * 0.09 * W.Step * W.Step));
      Work.Lambda := Positive'Max (1, Positive (Float'Max (1.0, 16.0 * 0.5 * W.Step)));
      for P in Plane_Index loop
         W.Model.Above_Nonzero (P).all := [others => 0];
      end loop;
      W.Model.Above_Part.all := [others => 0];
      if Pool = null then
         for Part in 0 .. Rows - 1 loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Pool.all, Work, Rows);
      end if;
   end Analyse;

end Videolib.Internal.Codecs.VP9.Coding_Search;

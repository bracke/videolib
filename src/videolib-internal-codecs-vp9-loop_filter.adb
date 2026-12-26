separate (Videolib.Internal.Codecs.VP9)
procedure Loop_Filter (Codec : in out VP9_Decoder; Env : in out Environment; Status : out Status_Code) is
   H    : Frame_Header renames Codec.Header;
   Grid : Mode_Grid renames Codec.Grid.all;
   Cur  : Picture renames Codec.Pool (Codec.Current);

   Max_Loop_Filter : constant := 63;

   type Level_Table is array (0 .. 7, 0 .. 3, 0 .. 1) of Natural range 0 .. Max_Loop_Filter;
   Lvl_Lookup : Level_Table := [others => [others => [others => 0]]];

   --  Loop filter frame init process (section 8.8.1).
   procedure Frame_Init is
      N_Shift : constant Natural := H.Filter_Level / 32;
   begin
      for Segment in Lvl_Lookup'Range (1) loop
         declare
            Lvl_Seg : Integer := H.Filter_Level;
         begin
            if Codec.Seg_Enabled and then Codec.Feature_On (Segment, Seg_Lvl_Alt_L) then
               Lvl_Seg := Codec.Feature_Data (Segment, Seg_Lvl_Alt_L);
               if not Codec.Seg_Abs then
                  Lvl_Seg := Lvl_Seg + H.Filter_Level;
               end if;
               Lvl_Seg := Clip3 (0, Max_Loop_Filter, Lvl_Seg);
            end if;
            if not Codec.Delta_Enabled then
               for Ref in Lvl_Lookup'Range (2) loop
                  Lvl_Lookup (Segment, Ref, 0) := Lvl_Seg;
                  Lvl_Lookup (Segment, Ref, 1) := Lvl_Seg;
               end loop;
            else
               Lvl_Lookup (Segment, Intra_Frame, 0) :=
                 Clip3 (0, Max_Loop_Filter, Lvl_Seg + Codec.Ref_Delta (Intra_Frame) * 2 ** N_Shift);
               for Ref in Last_Frame .. Altref_Frame loop
                  for Mode in 0 .. 1 loop
                     Lvl_Lookup (Segment, Ref, Mode) :=
                       Clip3 (0, Max_Loop_Filter,
                              Lvl_Seg + Codec.Ref_Delta (Ref) * 2 ** N_Shift + Codec.Mode_Delta (Mode) * 2 ** N_Shift);
                  end loop;
               end loop;
            end if;
         end;
      end loop;
   end Frame_Init;

   --  What the superblock loop filter process decides for the samples of one 8x8 luma block on one edge. Every
   --  input of steps 2 to 16 of section 8.8.2 depends on x and y only through x >> 3 and y >> 3, given the
   --  plane, pass and edge, so the decision is made once per block.
   type Decision is record
      Apply       : Boolean := False;
      Filter_Size : Natural := 0;
      Lvl         : Natural := 0;
      Limit       : Natural := 0;
   end record;

   function Decide (Plane_Id : Plane_Index; Pass, Edge : Natural; X, Y : Natural) return Decision is
      Sub_X     : constant Natural := (if Plane_Id > 0 then 1 else 0);
      Sub_Y     : constant Natural := Sub_X;
      Sub       : constant Natural := (if Pass = 0 then Sub_X else Sub_Y);
      On_Screen : constant Boolean :=
        X < 8 * H.MI_Cols and then Y < 8 * H.MI_Rows
        and then not (Pass = 0 and then X = 0) and then not (Pass = 1 and then Y = 0);
   begin
      if not On_Screen then
         return (others => <>);
      end if;
      declare
         Loop_Col   : constant Natural := ((X / 8) / 2 ** Sub_X) * 2 ** Sub_X;
         Loop_Row   : constant Natural := ((Y / 8) / 2 ** Sub_Y) * 2 ** Sub_Y;
         M          : Mode_Info renames Grid (Loop_Row, Loop_Col);
         Tx_Sz      : constant Natural :=
           (if Plane_Id = 0 then M.Tx_Size
            elsif M.MI_Size < Block_8x8 then Tx_4x4
            else Natural'Min (M.Tx_Size, Max_Txsize_Lookup (Ss_Size_Lookup (M.MI_Size, 1, 1))));
         Sb_Size    : constant Natural := (if Sub = 0 then M.MI_Size else Natural'Max (Block_16x16, M.MI_Size));
         Is_Intra   : constant Boolean := M.Refs (0) <= Intra_Frame;
         Block_Edge : constant Boolean :=
           (if Pass = 0 then X mod (8 * Num_8x8_Blocks_Wide_Lookup (Sb_Size)) = 0
            else Y mod (8 * Num_8x8_Blocks_High_Lookup (Sb_Size)) = 0);
         Tx_Edge    : constant Boolean :=
           (if Pass = 1 and then Sub_X = 1 and then H.MI_Cols mod 2 = 1 and then Edge mod 2 = 1
              and then X + 8 >= H.MI_Cols * 8
            then False
            else Edge mod 2 ** Tx_Sz = 0);
         Is_32      : constant Boolean := Edge mod 8 = 0;
         --  Filter size process (section 8.8.3).
         Base_Size  : constant Natural :=
           (if Tx_Sz = Tx_4x4 and then Is_32 then Tx_8x8 else Natural'Min (Tx_16x16, Tx_Sz));
         --  Adaptive filter strength process (section 8.8.4).
         Mode_Type  : constant Natural := (if M.Y_Mode in Nearest_MV | Near_MV | New_MV then 1 else 0);
         Lvl        : constant Natural := Lvl_Lookup (M.Segment, Natural'Max (0, M.Refs (0)), Mode_Type);
         Shift_Bits : constant Natural := (if H.Sharpness > 4 then 2 elsif H.Sharpness > 0 then 1 else 0);
      begin
         return
           (Apply       => Block_Edge or else (Tx_Edge and then Is_Intra) or else (Tx_Edge and then not M.Skip),
            Filter_Size =>
              (if (Pass = 0 and then Sub_X = 1 and then Base_Size = Tx_16x16 and then X / 8 = H.MI_Cols - 1)
                 or else (Pass = 1 and then Sub_Y = 1 and then Base_Size = Tx_16x16 and then Y / 8 = H.MI_Rows - 1)
               then Tx_8x8 else Base_Size),
            Lvl         => Lvl,
            Limit       =>
              (if H.Sharpness > 0 then Clip3 (1, 9 - H.Sharpness, Lvl / 2 ** Shift_Bits)
               else Natural'Max (1, Lvl / 2 ** Shift_Bits)));
      end;
   end Decide;

   --  Superblock loop filter process (section 8.8.2).
   procedure Filter_Superblock (Plane_Id : Plane_Index; Pass : Natural; Row, Col : Natural) is
      Sub_X    : constant Natural := (if Plane_Id > 0 then 1 else 0);
      Sub_Y    : constant Natural := Sub_X;
      Sub      : constant Natural := (if Pass = 0 then Sub_X else Sub_Y);
      Edge_Len : constant Positive := 64 / 2 ** (if Pass = 0 then Sub_Y else Sub_X);
   begin
      for Edge in 0 .. 16 / 2 ** Sub - 1 loop
         declare
            --  Luma positions of the edge's first sample and the luma step from one sample to the next.
            Scale_X : constant Positive := 2 ** Sub_X;
            Scale_Y : constant Positive := 2 ** Sub_Y;
            X_First : constant Natural := (if Pass = 0 then Col * 8 + Edge * 4 * Scale_X else Col * 8);
            Y_First : constant Natural := (if Pass = 0 then Row * 8 else Row * 8 + Edge * 4 * Scale_Y);
            --  The samples of one 8x8 luma block on the edge, and the luma step from one block to the next.
            Count   : constant Positive := (if Pass = 0 then 8 / Scale_Y else 8 / Scale_X);
            X_Step  : constant Natural := (if Pass = 0 then 0 else 8);
            Y_Step  : constant Natural := (if Pass = 0 then 8 else 0);
            Pl      : Plane renames Cur.Planes (Plane_Id);
         begin
            for I in 0 .. Edge_Len / Count - 1 loop
               declare
                  X       : constant Natural := X_First + I * X_Step;
                  Y       : constant Natural := Y_First + I * Y_Step;
                  Current : constant Decision := Decide (Plane_Id, Pass, Edge, X, Y);
               begin
                  --  Sample filtering process (section 8.8.5) for all samples of the block on the edge.
                  if Current.Apply and then Current.Lvl > 0 then
                     Edge_Filters.Filter
                       (Data     => Pl.Data.all,
                        Q0       => Y / Scale_Y * Pl.Stride + X / Scale_X,
                        Across   => (if Pass = 0 then 1 else Pl.Stride),
                        Along    => (if Pass = 0 then Pl.Stride else 1),
                        Count    => Count,
                        Kind     => (case Current.Filter_Size is
                                       when Tx_4x4 => Edge_Filters.Narrow,
                                       when Tx_8x8 => Edge_Filters.Flat_8,
                                       when others => Edge_Filters.Flat_16),
                        Edge     => Interfaces.Unsigned_16 (2 * (Current.Lvl + 2) + Current.Limit),
                        Interior => Interfaces.Unsigned_16 (Current.Limit),
                        Hev      => Interfaces.Unsigned_16 (Current.Lvl / 16));
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Filter_Superblock;

   --  Every plane and pass of one superblock, in the order of section 8.8.
   procedure Filter_Whole_Superblock (SB_Row, SB_Col : Natural) is
   begin
      for Plane_Id in Plane_Index loop
         for Pass in 0 .. 1 loop
            Filter_Superblock (Plane_Id, Pass, SB_Row * 8, SB_Col * 8);
         end loop;
      end loop;
   end Filter_Whole_Superblock;

   SB_Rows : constant Natural := (H.MI_Rows + 7) / 8;
   SB_Cols : constant Natural := (H.MI_Cols + 7) / 8;
begin
   Status := Ok;
   Frame_Init;
   Work_Budget.Charge (Env.Work, Natural_64 (SB_Rows) * Natural_64 (SB_Cols) * 4_096, Status);
   if Status /= Ok then
      return;
   end if;
   if Codec.Workers = null or else Codec.Contexts = 1 or else SB_Rows < 2 then
      --  The serial reference path: superblocks in raster order (section 8.8).
      for SB_Row in 0 .. SB_Rows - 1 loop
         for SB_Col in 0 .. SB_Cols - 1 loop
            Filter_Whole_Superblock (SB_Row, SB_Col);
         end loop;
      end loop;
      return;
   end if;
   --  Superblock phases. Filtering superblock (r, c) reads and writes samples of its own area and of the eight
   --  samples (four for 4x4 edges) before its left and top edges only, in every plane at its subsampling:
   --  luma rows 64r - 8 .. 64r + 63 and columns 64c - 8 .. 64c + 63. Two superblocks touch common samples only
   --  if their rows and their columns each differ by at most 1. Phase k holds the superblocks with c + 2r = k:
   --  two of them differ by at least 2 columns when their rows differ by 1, and by at least 2 rows otherwise, so
   --  they touch no common sample and may run at once; and every pair that touches common samples, (r, c - 1)
   --  or (r - 1, c - 1 .. c + 1) before (r, c), lies in an earlier phase, as in raster order. The samples are
   --  therefore those of the serial order.
   for Phase in 0 .. (SB_Cols - 1) + 2 * (SB_Rows - 1) loop
      declare
         First_Row : constant Natural :=
           (if Phase > SB_Cols - 1 then (Phase - (SB_Cols - 1) + 1) / 2 else 0);
         Last_Row  : constant Natural := Natural'Min (SB_Rows - 1, Phase / 2);

         type Phase_Job is new Worker_Pools.Job with null record;

         overriding procedure Run (Item : in out Phase_Job; Part : Natural);

         overriding procedure Run (Item : in out Phase_Job; Part : Natural) is
            pragma Unreferenced (Item);
            SB_Row : constant Natural := First_Row + Part;
         begin
            Filter_Whole_Superblock (SB_Row, Phase - 2 * SB_Row);
         end Run;

         Job : aliased Phase_Job;
      begin
         if First_Row <= Last_Row then
            Worker_Pools.Execute (Codec.Workers.all, Job, Last_Row - First_Row + 1);
         end if;
      end;
   end loop;
end Loop_Filter;

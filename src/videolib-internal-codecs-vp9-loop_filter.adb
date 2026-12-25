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

   --  Sample filtering process (section 8.8.5) at sample (X, Y) of a plane, across the edge before it.
   procedure Filter_Samples
     (Pl                     : in out Plane;
      X, Y                   : Natural;
      Limit, Blimit, Thresh  : Natural;
      DX, DY                 : Natural;
      Filter_Size            : Natural)
   is
      Data   : Pixel_Array renames Pl.Data.all;
      Base   : constant Natural := Y * Pl.Stride + X;
      Step   : constant Positive := DY * Pl.Stride + DX;
      Reach  : constant Natural := (if Filter_Size = Tx_16x16 then 8 else 4);

      --  The sample K positions after the edge (K >= 0 is q_K, K < 0 is p_(-K-1)).
      function S (K : Integer) return Integer is (Integer (Data (Base + K * Step)))
      with Pre => K >= -Integer (Reach) and then K < Integer (Reach);

      function Filter4_Clamp (Value : Integer) return Integer is (Clip3 (-128, 127, Value));

      Q0 : constant Integer := S (0);
      Q1 : constant Integer := S (1);
      Q2 : constant Integer := S (2);
      Q3 : constant Integer := S (3);
      P0 : constant Integer := S (-1);
      P1 : constant Integer := S (-2);
      P2 : constant Integer := S (-3);
      P3 : constant Integer := S (-4);

      Hev_Mask    : constant Boolean := abs (P1 - P0) > Thresh or else abs (Q1 - Q0) > Thresh;
      Filter_Mask : constant Boolean :=
        not (abs (P3 - P2) > Limit or else abs (P2 - P1) > Limit or else abs (P1 - P0) > Limit
             or else abs (Q1 - Q0) > Limit or else abs (Q2 - Q1) > Limit or else abs (Q3 - Q2) > Limit
             or else abs (P0 - Q0) * 2 + abs (P1 - Q1) / 2 > Blimit);

      function Flat_Mask return Boolean is
        (abs (P1 - P0) <= 1 and then abs (Q1 - Q0) <= 1 and then abs (P2 - P0) <= 1 and then abs (Q2 - Q0) <= 1
         and then abs (P3 - P0) <= 1 and then abs (Q3 - Q0) <= 1);

      function Flat_Mask2 return Boolean is
        (abs (S (-8) - P0) <= 1 and then abs (S (7) - Q0) <= 1 and then abs (S (-7) - P0) <= 1
         and then abs (S (6) - Q0) <= 1 and then abs (S (-6) - P0) <= 1 and then abs (S (5) - Q0) <= 1
         and then abs (S (-5) - P0) <= 1 and then abs (S (4) - Q0) <= 1);

      procedure Put (K : Integer; Value : Integer) is
      begin
         Data (Base + K * Step) := Interfaces.Unsigned_8 (Value);
      end Put;

      --  Narrow filter process (section 8.8.5.2).
      procedure Narrow is
         PS1     : constant Integer := P1 - 128;
         PS0     : constant Integer := P0 - 128;
         QS0     : constant Integer := Q0 - 128;
         QS1     : constant Integer := Q1 - 128;
         Filter  : Integer := (if Hev_Mask then Filter4_Clamp (PS1 - QS1) else 0);
         Filter1 : Integer;
         Filter2 : Integer;
      begin
         Filter := Filter4_Clamp (Filter + 3 * (QS0 - PS0));
         Filter1 := Shift (Filter4_Clamp (Filter + 4), 3);
         Filter2 := Shift (Filter4_Clamp (Filter + 3), 3);
         Put (0, Filter4_Clamp (QS0 - Filter1) + 128);
         Put (-1, Filter4_Clamp (PS0 + Filter2) + 128);
         if not Hev_Mask then
            Filter := Round2 (Filter1, 1);
            Put (1, Filter4_Clamp (QS1 - Filter) + 128);
            Put (-2, Filter4_Clamp (PS1 + Filter) + 128);
         end if;
      end Narrow;

      --  Wide filter process (section 8.8.5.3).
      procedure Wide (Log2_Size : Positive) is
         N       : constant Positive := 2 ** (Log2_Size - 1) - 1;
         Results : array (-N .. N - 1) of Integer;
      begin
         for I in -N .. N - 1 loop
            declare
               T : Integer := S (I);
            begin
               for J in -N .. N loop
                  T := T + S (Clip3 (-(N + 1), N, I + J));
               end loop;
               Results (I) := Round2 (T, Log2_Size);
            end;
         end loop;
         for I in -N .. N - 1 loop
            Put (I, Results (I));
         end loop;
      end Wide;
   begin
      if not Filter_Mask then
         return;
      elsif Filter_Size = Tx_4x4 or else not Flat_Mask then
         Narrow;
      elsif Filter_Size = Tx_8x8 or else not Flat_Mask2 then
         Wide (3);
      else
         Wide (4);
      end if;
   end Filter_Samples;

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
      DX       : constant Natural := (if Pass = 0 then 1 else 0);
      DY       : constant Natural := 1 - DX;
      Sub      : constant Natural := (if Pass = 0 then Sub_X else Sub_Y);
      Edge_Len : constant Positive := 64 / 2 ** (if Pass = 0 then Sub_Y else Sub_X);
   begin
      for Edge in 0 .. 16 / 2 ** Sub - 1 loop
         declare
            Block_X, Block_Y : Integer := -1;
            Current          : Decision;
         begin
            for I in 0 .. Edge_Len - 1 loop
               declare
                  X : constant Natural :=
                    (if Pass = 0 then Col * 8 + Edge * (4 * 2 ** Sub_X) else Col * 8 + I * 2 ** Sub_X);
                  Y : constant Natural :=
                    (if Pass = 0 then Row * 8 + I * 2 ** Sub_Y else Row * 8 + Edge * (4 * 2 ** Sub_Y));
               begin
                  if X / 8 /= Block_X or else Y / 8 /= Block_Y then
                     Block_X := X / 8;
                     Block_Y := Y / 8;
                     Current := Decide (Plane_Id, Pass, Edge, X, Y);
                  end if;
                  if Current.Apply and then Current.Lvl > 0 then
                     Filter_Samples (Cur.Planes (Plane_Id), X / 2 ** Sub_X, Y / 2 ** Sub_Y, Current.Limit,
                                     2 * (Current.Lvl + 2) + Current.Limit, Current.Lvl / 16, DX, DY,
                                     Current.Filter_Size);
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Filter_Superblock;

   Row : Natural := 0;
   Col : Natural;
begin
   Status := Ok;
   Frame_Init;
   while Row < H.MI_Rows loop
      Work_Budget.Charge (Env.Work, Natural_64 (H.SB_Cols) * 4_096, Status);
      if Status /= Ok then
         return;
      end if;
      Col := 0;
      while Col < H.MI_Cols loop
         for Plane_Id in Plane_Index loop
            for Pass in 0 .. 1 loop
               Filter_Superblock (Plane_Id, Pass, Row, Col);
            end loop;
         end loop;
         Col := Col + 8;
      end loop;
      Row := Row + 8;
   end loop;
end Loop_Filter;

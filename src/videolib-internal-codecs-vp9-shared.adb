package body Videolib.Internal.Codecs.VP9.Shared is

   function Bit (B : Boolean) return Natural is (if B then 1 else 0);

   function Chroma_Tx_Size (MI_Size, Tx_Size : Natural; Format : Sample_Format) return Natural is
      Side : Positive;
      Fits : Natural := Tx_4x4;
   begin
      if MI_Size >= Block_8x8 then
         Side := Natural'Min (Num_4x4_Blocks_Wide_Lookup (MI_Size) / 2 ** Format.Shift_X,
                              Num_4x4_Blocks_High_Lookup (MI_Size) / 2 ** Format.Shift_Y);
         while Fits < Tx_Size and then 2 ** (Fits + 1) <= Side loop
            Fits := Fits + 1;
         end loop;
      end if;
      return Fits;
   end Chroma_Tx_Size;

   ---------------------------------------------------------------------------------------------------------------
   function Comp_Mode_Context (Here : Block_Place; H : Frame_Header) return Natural is
      Avail_U : Boolean renames Here.Avail_U;
      Avail_L : Boolean renames Here.Avail_L;
      Left_Ref : Reference_Pair renames Here.Left_Ref;
      Above_Ref : Reference_Pair renames Here.Above_Ref;
      Left_Intra : Boolean renames Here.Left_Intra;
      Above_Intra : Boolean renames Here.Above_Intra;
      Left_Single : Boolean renames Here.Left_Single;
      Above_Single : Boolean renames Here.Above_Single;
      Fixed : constant Reference := H.Comp_Fixed_Ref;
   begin
      if Avail_U and then Avail_L then
         if Above_Single and then Left_Single then
            return Bit ((Above_Ref (0) = Fixed) /= (Left_Ref (0) = Fixed));
         elsif Above_Single then
            return 2 + Bit (Above_Ref (0) = Fixed or else Above_Intra);
         elsif Left_Single then
            return 2 + Bit (Left_Ref (0) = Fixed or else Left_Intra);
         else
            return 4;
         end if;
      elsif Avail_U then
         return (if Above_Single then Bit (Above_Ref (0) = Fixed) else 3);
      elsif Avail_L then
         return (if Left_Single then Bit (Left_Ref (0) = Fixed) else 3);
      else
         return 1;
      end if;
   end Comp_Mode_Context;

   function Comp_Ref_Context (Here : Block_Place; H : Frame_Header) return Natural is
      Avail_U : Boolean renames Here.Avail_U;
      Avail_L : Boolean renames Here.Avail_L;
      Left_Ref : Reference_Pair renames Here.Left_Ref;
      Above_Ref : Reference_Pair renames Here.Above_Ref;
      Left_Intra : Boolean renames Here.Left_Intra;
      Above_Intra : Boolean renames Here.Above_Intra;
      Left_Single : Boolean renames Here.Left_Single;
      Above_Single : Boolean renames Here.Above_Single;
      Fix_Ref_Idx : constant Natural := H.Sign_Bias (H.Comp_Fixed_Ref);
      Var_Ref_Idx : constant Natural := 1 - Fix_Ref_Idx;
      Var1        : constant Reference := H.Comp_Var_Ref (1);
   begin
      if Avail_U and then Avail_L then
         if Above_Intra and then Left_Intra then
            return 2;
         elsif Left_Intra then
            return 1 + 2 * Bit ((if Above_Single then Above_Ref (0) else Above_Ref (Var_Ref_Idx)) /= Var1);
         elsif Above_Intra then
            return 1 + 2 * Bit ((if Left_Single then Left_Ref (0) else Left_Ref (Var_Ref_Idx)) /= Var1);
         else
            declare
               Vrfa : constant Reference := (if Above_Single then Above_Ref (0) else Above_Ref (Var_Ref_Idx));
               Vrfl : constant Reference := (if Left_Single then Left_Ref (0) else Left_Ref (Var_Ref_Idx));
            begin
               if Vrfa = Vrfl and then Var1 = Vrfa then
                  return 0;
               elsif Left_Single and then Above_Single then
                  if (Vrfa = H.Comp_Fixed_Ref and then Vrfl = H.Comp_Var_Ref (0))
                    or else (Vrfl = H.Comp_Fixed_Ref and then Vrfa = H.Comp_Var_Ref (0))
                  then
                     return 4;
                  elsif Vrfa = Vrfl then
                     return 3;
                  else
                     return 1;
                  end if;
               elsif Left_Single or else Above_Single then
                  declare
                     Vrfc : constant Reference := (if Left_Single then Vrfa else Vrfl);
                     Rfs  : constant Reference := (if Above_Single then Vrfa else Vrfl);
                  begin
                     if Vrfc = Var1 and then Rfs /= Var1 then
                        return 1;
                     elsif Rfs = Var1 and then Vrfc /= Var1 then
                        return 2;
                     else
                        return 4;
                     end if;
                  end;
               elsif Vrfa = Vrfl then
                  return 4;
               else
                  return 2;
               end if;
            end;
         end if;
      elsif Avail_U then
         if Above_Intra then
            return 2;
         elsif Above_Single then
            return 3 * Bit (Above_Ref (0) /= Var1);
         else
            return 4 * Bit (Above_Ref (Var_Ref_Idx) /= Var1);
         end if;
      elsif Avail_L then
         if Left_Intra then
            return 2;
         elsif Left_Single then
            return 3 * Bit (Left_Ref (0) /= Var1);
         else
            return 4 * Bit (Left_Ref (Var_Ref_Idx) /= Var1);
         end if;
      else
         return 2;
      end if;
   end Comp_Ref_Context;

   function Single_Ref_P1_Context (Here : Block_Place) return Natural is
      Avail_U : Boolean renames Here.Avail_U;
      Avail_L : Boolean renames Here.Avail_L;
      Left_Ref : Reference_Pair renames Here.Left_Ref;
      Above_Ref : Reference_Pair renames Here.Above_Ref;
      Left_Intra : Boolean renames Here.Left_Intra;
      Above_Intra : Boolean renames Here.Above_Intra;
      Left_Single : Boolean renames Here.Left_Single;
      Above_Single : Boolean renames Here.Above_Single;
      function Has_Last (R : Reference_Pair) return Boolean is (R (0) = Last_Frame or else R (1) = Last_Frame);
   begin
      if Avail_U and then Avail_L then
         if Above_Intra and then Left_Intra then
            return 2;
         elsif Left_Intra then
            return (if Above_Single then 4 * Bit (Above_Ref (0) = Last_Frame) else 1 + Bit (Has_Last (Above_Ref)));
         elsif Above_Intra then
            return (if Left_Single then 4 * Bit (Left_Ref (0) = Last_Frame) else 1 + Bit (Has_Last (Left_Ref)));
         elsif Above_Single and then Left_Single then
            return 2 * Bit (Above_Ref (0) = Last_Frame) + 2 * Bit (Left_Ref (0) = Last_Frame);
         elsif not Above_Single and then not Left_Single then
            return 1 + Bit (Has_Last (Above_Ref) or else Has_Last (Left_Ref));
         else
            declare
               Rfs  : constant Reference := (if Above_Single then Above_Ref (0) else Left_Ref (0));
               Crf1 : constant Reference := (if Above_Single then Left_Ref (0) else Above_Ref (0));
               Crf2 : constant Reference := (if Above_Single then Left_Ref (1) else Above_Ref (1));
            begin
               if Rfs = Last_Frame then
                  return 3 + Bit (Crf1 = Last_Frame or else Crf2 = Last_Frame);
               else
                  return Bit (Crf1 = Last_Frame or else Crf2 = Last_Frame);
               end if;
            end;
         end if;
      elsif Avail_U then
         if Above_Intra then
            return 2;
         else
            return (if Above_Single then 4 * Bit (Above_Ref (0) = Last_Frame) else 1 + Bit (Has_Last (Above_Ref)));
         end if;
      elsif Avail_L then
         if Left_Intra then
            return 2;
         else
            return (if Left_Single then 4 * Bit (Left_Ref (0) = Last_Frame) else 1 + Bit (Has_Last (Left_Ref)));
         end if;
      else
         return 2;
      end if;
   end Single_Ref_P1_Context;

   function Single_Ref_P2_Context (Here : Block_Place) return Natural is
      Avail_U : Boolean renames Here.Avail_U;
      Avail_L : Boolean renames Here.Avail_L;
      Left_Ref : Reference_Pair renames Here.Left_Ref;
      Above_Ref : Reference_Pair renames Here.Above_Ref;
      Left_Intra : Boolean renames Here.Left_Intra;
      Above_Intra : Boolean renames Here.Above_Intra;
      Left_Single : Boolean renames Here.Left_Single;
      Above_Single : Boolean renames Here.Above_Single;
      function Has_Golden (R : Reference_Pair) return Boolean is
        (R (0) = Golden_Frame or else R (1) = Golden_Frame);
   begin
      if Avail_U and then Avail_L then
         if Above_Intra and then Left_Intra then
            return 2;
         elsif Left_Intra then
            if Above_Single then
               return (if Above_Ref (0) = Last_Frame then 3 else 4 * Bit (Above_Ref (0) = Golden_Frame));
            else
               return 1 + 2 * Bit (Has_Golden (Above_Ref));
            end if;
         elsif Above_Intra then
            if Left_Single then
               return (if Left_Ref (0) = Last_Frame then 3 else 4 * Bit (Left_Ref (0) = Golden_Frame));
            else
               return 1 + 2 * Bit (Has_Golden (Left_Ref));
            end if;
         elsif Above_Single and then Left_Single then
            if Above_Ref (0) = Last_Frame and then Left_Ref (0) = Last_Frame then
               return 3;
            elsif Above_Ref (0) = Last_Frame then
               return 4 * Bit (Left_Ref (0) = Golden_Frame);
            elsif Left_Ref (0) = Last_Frame then
               return 4 * Bit (Above_Ref (0) = Golden_Frame);
            else
               return 2 * Bit (Above_Ref (0) = Golden_Frame) + 2 * Bit (Left_Ref (0) = Golden_Frame);
            end if;
         elsif not Above_Single and then not Left_Single then
            if Above_Ref (0) = Left_Ref (0) and then Above_Ref (1) = Left_Ref (1) then
               return 3 * Bit (Has_Golden (Above_Ref));
            else
               return 2;
            end if;
         else
            declare
               Rfs  : constant Reference := (if Above_Single then Above_Ref (0) else Left_Ref (0));
               Crf1 : constant Reference := (if Above_Single then Left_Ref (0) else Above_Ref (0));
               Crf2 : constant Reference := (if Above_Single then Left_Ref (1) else Above_Ref (1));
               Gold : constant Boolean := Crf1 = Golden_Frame or else Crf2 = Golden_Frame;
            begin
               if Rfs = Golden_Frame then
                  return 3 + Bit (Gold);
               elsif Rfs = Altref_Frame then
                  return Bit (Gold);
               else
                  return 1 + 2 * Bit (Gold);
               end if;
            end;
         end if;
      elsif Avail_U then
         if Above_Intra or else (Above_Ref (0) = Last_Frame and then Above_Single) then
            return 2;
         elsif Above_Single then
            return 4 * Bit (Above_Ref (0) = Golden_Frame);
         else
            return 3 * Bit (Has_Golden (Above_Ref));
         end if;
      elsif Avail_L then
         if Left_Intra or else (Left_Ref (0) = Last_Frame and then Left_Single) then
            return 2;
         elsif Left_Single then
            return 4 * Bit (Left_Ref (0) = Golden_Frame);
         else
            return 3 * Bit (Has_Golden (Left_Ref));
         end if;
      else
         return 2;
      end if;
   end Single_Ref_P2_Context;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion vector prediction.

   function Clamp_MV_Row (Here : Block_Place; H : Frame_Header; Value, Border : Integer) return Integer is
      BH     : constant Integer := Num_8x8_Blocks_High_Lookup (Here.MI_Size);
      Top    : constant Integer := -(Here.MI_Row * 8 * 8);
      Bottom : constant Integer := (H.MI_Rows - BH - Here.MI_Row) * 8 * 8;
   begin
      return Clip3 (Top - Border, Bottom + Border, Value);
   end Clamp_MV_Row;

   function Clamp_MV_Col (Here : Block_Place; H : Frame_Header; Value, Border : Integer) return Integer is
      BW    : constant Integer := Num_8x8_Blocks_Wide_Lookup (Here.MI_Size);
      Left  : constant Integer := -(Here.MI_Col * 8 * 8);
      Right : constant Integer := (H.MI_Cols - BW - Here.MI_Col) * 8 * 8;
   begin
      return Clip3 (Left - Border, Right + Border, Value);
   end Clamp_MV_Col;

   procedure Find_MV_Refs
     (Here     : Block_Place;
      H        : Frame_Header;
      Grid     : Mode_Grid;
      Previous : Previous_Grid_Access;
      Ref      : Reference;
      Block    : Integer;
      List     : out MV_List;
      Context  : out Natural)
   is
      MI_Row : Natural renames Here.MI_Row;
      MI_Col : Natural renames Here.MI_Col;
      MI_Size : Natural renames Here.MI_Size;
      Ref_List            : MV_List := [others => (0, 0)];
      Ref_Count           : Natural := 0;
      Candidate           : MV_List;
      Candidate_Frame     : Reference_Pair := [0, -1];
      Different_Ref_Found : Boolean := False;
      Context_Counter     : Natural := 0;
      Row, Col            : Integer;

      function Is_Inside (Row, Col : Integer) return Boolean is
        (Row >= 0 and then Row < H.MI_Rows and then Col >= Here.Col_Start and then Col < Here.Col_End);

      procedure Add_MV_Ref_List (J : Natural) is
      begin
         if Ref_Count >= 2 or else (Ref_Count > 0 and then Candidate (J) = Ref_List (0)) then
            return;
         end if;
         Ref_List (Ref_Count) := Candidate (J);
         Ref_Count := Ref_Count + 1;
      end Add_MV_Ref_List;

      procedure Get_Block_MV (Row, Col : Natural; J : Natural; Use_Prev : Boolean) is
      begin
         if Use_Prev then
            Candidate (J) := Previous (Row, Col).MVs (J);
            Candidate_Frame (J) := Previous (Row, Col).Refs (J);
         else
            Candidate (J) := Grid (Row, Col).Sub_MVs (J, 3);
            Candidate_Frame (J) := Grid (Row, Col).Refs (J);
         end if;
      end Get_Block_MV;

      procedure If_Same_Ref_Frame_Add (Row, Col : Natural; Ref : Reference; Use_Prev : Boolean) is
      begin
         for J in 0 .. 1 loop
            Get_Block_MV (Row, Col, J, Use_Prev);
            if Candidate_Frame (J) = Ref then
               Add_MV_Ref_List (J);
               return;
            end if;
         end loop;
      end If_Same_Ref_Frame_Add;

      procedure If_Diff_Ref_Frame_Add (Row, Col : Natural; Ref : Reference; Use_Prev : Boolean) is
         Same : Boolean;

         procedure Scale_MV (J : Natural) is
         begin
            if H.Sign_Bias (Candidate_Frame (J)) /= H.Sign_Bias (Ref) then
               Candidate (J) := (Row => -Candidate (J).Row, Col => -Candidate (J).Col);
            end if;
         end Scale_MV;
      begin
         Get_Block_MV (Row, Col, 0, Use_Prev);
         Get_Block_MV (Row, Col, 1, Use_Prev);
         Same := Candidate (0) = Candidate (1);
         if Candidate_Frame (0) > Intra_Frame and then Candidate_Frame (0) /= Ref then
            Scale_MV (0);
            Add_MV_Ref_List (0);
         end if;
         if Candidate_Frame (1) > Intra_Frame and then Candidate_Frame (1) /= Ref and then not Same then
            Scale_MV (1);
            Add_MV_Ref_List (1);
         end if;
      end If_Diff_Ref_Frame_Add;
   begin
      for I in 0 .. 1 loop
         Row := MI_Row + Mv_Ref_Blocks (MI_Size, I, 0);
         Col := MI_Col + Mv_Ref_Blocks (MI_Size, I, 1);
         if Is_Inside (Row, Col) then
            Different_Ref_Found := True;
            Context_Counter := Context_Counter + Mode_2_Counter (Grid (Row, Col).Y_Mode);
            for J in 0 .. 1 loop
               if Grid (Row, Col).Refs (J) = Ref then
                  declare
                     Delta_Col : constant Integer := Mv_Ref_Blocks (MI_Size, I, 1);
                     Idx       : constant Natural :=
                       (if Block >= 0 then Idx_N_Column_To_Subblock (Block, Bit (Delta_Col = 0)) else 3);
                  begin
                     Candidate (J) := Grid (Row, Col).Sub_MVs (J, Idx);
                  end;
                  Add_MV_Ref_List (J);
                  exit;
               end if;
            end loop;
         end if;
      end loop;
      for I in 2 .. 7 loop
         Row := MI_Row + Mv_Ref_Blocks (MI_Size, I, 0);
         Col := MI_Col + Mv_Ref_Blocks (MI_Size, I, 1);
         if Is_Inside (Row, Col) then
            Different_Ref_Found := True;
            If_Same_Ref_Frame_Add (Row, Col, Ref, False);
         end if;
      end loop;
      if H.Use_Prev_MVs then
         If_Same_Ref_Frame_Add (MI_Row, MI_Col, Ref, True);
      end if;
      if Different_Ref_Found then
         for I in 0 .. 7 loop
            Row := MI_Row + Mv_Ref_Blocks (MI_Size, I, 0);
            Col := MI_Col + Mv_Ref_Blocks (MI_Size, I, 1);
            if Is_Inside (Row, Col) then
               If_Diff_Ref_Frame_Add (Row, Col, Ref, False);
            end if;
         end loop;
      end if;
      if H.Use_Prev_MVs then
         If_Diff_Ref_Frame_Add (MI_Row, MI_Col, Ref, True);
      end if;
      Context := Counter_To_Context (Context_Counter);
      for I in 0 .. 1 loop
         List (I) := (Row => Clamp_MV_Row (Here, H, Ref_List (I).Row, 128),
                      Col => Clamp_MV_Col (Here, H, Ref_List (I).Col, 128));
      end loop;
   end Find_MV_Refs;

   procedure Refine_MV_Refs (Here : Block_Place; H : Frame_Header; List : in out MV_List) is
      Border : constant := (160 - 4) * 8;
   begin
      for I in 0 .. 1 loop
         declare
            Delta_Row : Integer := List (I).Row;
            Delta_Col : Integer := List (I).Col;
         begin
            if not H.Allow_HP or else not Use_MV_HP (List (I)) then
               if Delta_Row mod 2 /= 0 then
                  Delta_Row := Delta_Row + (if Delta_Row > 0 then -1 else 1);
               end if;
               if Delta_Col mod 2 /= 0 then
                  Delta_Col := Delta_Col + (if Delta_Col > 0 then -1 else 1);
               end if;
            end if;
            List (I) :=
              (Row => Clamp_MV_Row (Here, H, Delta_Row, Border), Col => Clamp_MV_Col (Here, H, Delta_Col, Border));
         end;
      end loop;
   end Refine_MV_Refs;

   procedure Append_Sub8x8_MVs
     (Here          : Block_Place;
      H             : Frame_Header;
      Grid          : Mode_Grid;
      Previous      : Previous_Grid_Access;
      Ref           : Reference;
      Block         : Natural;
      Block_MVs     : Sub_MV_Table;
      List          : Natural;
      Nearest, Near : out Motion_Vector)
   is
      Sub : MV_List := [others => (0, 0)];
      Dst : Natural := 0;
      Ref_List : MV_List;
      Unused   : Natural;
   begin
      Find_MV_Refs (Here, H, Grid, Previous, Ref, Block, Ref_List, Unused);
      if Block = 0 then
         Sub := Ref_List;
         Dst := 2;
      elsif Block <= 2 then
         Sub (0) := Block_MVs (List, 0);
         Dst := 1;
      else
         Sub (0) := Block_MVs (List, 2);
         Dst := 1;
         for Idx in reverse 0 .. 1 loop
            exit when Dst >= 2;
            if Block_MVs (List, Idx) /= Sub (0) then
               Sub (Dst) := Block_MVs (List, Idx);
               Dst := Dst + 1;
            end if;
         end loop;
      end if;
      for N in 0 .. 1 loop
         exit when Dst >= 2;
         if Ref_List (N) /= Sub (0) then
            Sub (Dst) := Ref_List (N);
            Dst := Dst + 1;
         end if;
      end loop;
      if Dst < 2 then
         Sub (Dst) := (0, 0);
      end if;
      Nearest := Sub (0);
      Near := Sub (1);
   end Append_Sub8x8_MVs;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction.

   procedure Predict
     (Mode       : Natural;
      Log2       : Positive;
      Above      : Above_Edge;
      Left       : Left_Edge;
      Have_Left  : Boolean;
      Have_Above : Boolean;
      Depth      : Sample_Depth;
      Pred       : in out Sample_Block)
   is
      Size   : constant Positive := 2 ** Log2;
      Top    : constant Integer := 2 ** Depth - 1;
      Middle : constant Integer := 2 ** (Depth - 1);
   begin
      case Mode is
         when V_Pred =>
            for I in 0 .. Size - 1 loop
               for J in 0 .. Size - 1 loop
                  Pred (I, J) := Above (J);
               end loop;
            end loop;
         when H_Pred =>
            for I in 0 .. Size - 1 loop
               for J in 0 .. Size - 1 loop
                  Pred (I, J) := Left (I);
               end loop;
            end loop;
         when D207_Pred =>
            for J in 0 .. Size - 1 loop
               Pred (Size - 1, J) := Left (Size - 1);
            end loop;
            for I in 0 .. Size - 2 loop
               Pred (I, 0) := Round2 (Left (I) + Left (I + 1), 1);
            end loop;
            for I in 0 .. Size - 3 loop
               Pred (I, 1) := Round2 (Left (I) + 2 * Left (I + 1) + Left (I + 2), 2);
            end loop;
            Pred (Size - 2, 1) := Round2 (Left (Size - 2) + 3 * Left (Size - 1), 2);
            for I in reverse 0 .. Size - 2 loop
               for J in 2 .. Size - 1 loop
                  Pred (I, J) := Pred (I + 1, J - 2);
               end loop;
            end loop;
         when D45_Pred =>
            for I in 0 .. Size - 1 loop
               for J in 0 .. Size - 1 loop
                  Pred (I, J) :=
                    (if I + J + 2 < 2 * Size
                     then Round2 (Above (I + J) + 2 * Above (I + J + 1) + Above (I + J + 2), 2)
                     else Above (2 * Size - 1));
               end loop;
            end loop;
         when D63_Pred =>
            for I in 0 .. Size - 1 loop
               for J in 0 .. Size - 1 loop
                  Pred (I, J) :=
                    (if I mod 2 = 1
                     then Round2 (Above (I / 2 + J) + 2 * Above (I / 2 + J + 1) + Above (I / 2 + J + 2), 2)
                     else Round2 (Above (I / 2 + J) + Above (I / 2 + J + 1), 1));
               end loop;
            end loop;
         when D117_Pred =>
            for J in 0 .. Size - 1 loop
               Pred (0, J) := Round2 (Above (J - 1) + Above (J), 1);
            end loop;
            Pred (1, 0) := Round2 (Left (0) + 2 * Above (-1) + Above (0), 2);
            for J in 1 .. Size - 1 loop
               Pred (1, J) := Round2 (Above (J - 2) + 2 * Above (J - 1) + Above (J), 2);
            end loop;
            Pred (2, 0) := Round2 (Above (-1) + 2 * Left (0) + Left (1), 2);
            for I in 3 .. Size - 1 loop
               Pred (I, 0) := Round2 (Left (I - 3) + 2 * Left (I - 2) + Left (I - 1), 2);
            end loop;
            for I in 2 .. Size - 1 loop
               for J in 1 .. Size - 1 loop
                  Pred (I, J) := Pred (I - 2, J - 1);
               end loop;
            end loop;
         when D135_Pred =>
            Pred (0, 0) := Round2 (Left (0) + 2 * Above (-1) + Above (0), 2);
            for J in 1 .. Size - 1 loop
               Pred (0, J) := Round2 (Above (J - 2) + 2 * Above (J - 1) + Above (J), 2);
            end loop;
            Pred (1, 0) := Round2 (Above (-1) + 2 * Left (0) + Left (1), 2);
            for I in 2 .. Size - 1 loop
               Pred (I, 0) := Round2 (Left (I - 2) + 2 * Left (I - 1) + Left (I), 2);
            end loop;
            for I in 1 .. Size - 1 loop
               for J in 1 .. Size - 1 loop
                  Pred (I, J) := Pred (I - 1, J - 1);
               end loop;
            end loop;
         when D153_Pred =>
            Pred (0, 0) := Round2 (Left (0) + Above (-1), 1);
            for I in 1 .. Size - 1 loop
               Pred (I, 0) := Round2 (Left (I - 1) + Left (I), 1);
            end loop;
            Pred (0, 1) := Round2 (Left (0) + 2 * Above (-1) + Above (0), 2);
            Pred (1, 1) := Round2 (Above (-1) + 2 * Left (0) + Left (1), 2);
            for I in 2 .. Size - 1 loop
               Pred (I, 1) := Round2 (Left (I - 2) + 2 * Left (I - 1) + Left (I), 2);
            end loop;
            for J in 2 .. Size - 1 loop
               Pred (0, J) := Round2 (Above (J - 3) + 2 * Above (J - 2) + Above (J - 1), 2);
            end loop;
            for I in 1 .. Size - 1 loop
               for J in 2 .. Size - 1 loop
                  Pred (I, J) := Pred (I - 1, J - 2);
               end loop;
            end loop;
         when TM_Pred =>
            for I in 0 .. Size - 1 loop
               for J in 0 .. Size - 1 loop
                  Pred (I, J) := Clip3 (0, Top, Above (J) + Left (I) - Above (-1));
               end loop;
            end loop;
         when others =>
            declare
               Sum   : Natural := 0;
               Value : Integer;
            begin
               if Have_Left and then Have_Above then
                  for K in 0 .. Size - 1 loop
                     Sum := Sum + Left (K) + Above (K);
                  end loop;
                  Value := (Sum + Size) / 2 ** (Log2 + 1);
               elsif Have_Left then
                  for K in 0 .. Size - 1 loop
                     Sum := Sum + Left (K);
                  end loop;
                  Value := (Sum + 2 ** (Log2 - 1)) / 2 ** Log2;
               elsif Have_Above then
                  for K in 0 .. Size - 1 loop
                     Sum := Sum + Above (K);
                  end loop;
                  Value := (Sum + 2 ** (Log2 - 1)) / 2 ** Log2;
               else
                  Value := Middle;
               end if;
               for I in 0 .. Size - 1 loop
                  for J in 0 .. Size - 1 loop
                     Pred (I, J) := Value;
                  end loop;
               end loop;
            end;
      end case;
   end Predict;

end Videolib.Internal.Codecs.VP9.Shared;

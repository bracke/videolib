package body Videolib.Internal.Codecs.VP9.Coding_Work is

   use Bool_Writing;

   type Leaf_Costs is array (Natural range 0 .. 13) of Natural;

   --  The costs of the leaves of a tree.
   function Costs_Of (T : Tree; P : Prob_List) return Leaf_Costs is
      Result : Leaf_Costs := [others => 0];

      procedure Go (Node : Natural; Sum : Natural) is
         This : Natural;
         Next : Integer;
      begin
         for B in Bin loop
            This := Sum + Cost (B, P (P'First + Node / 2));
            Next := T (Node + B);
            if Next <= 0 then
               Result (-Next) := This;
            else
               Go (Next, This);
            end if;
         end loop;
      end Go;
   begin
      Go (0, 0);
      return Result;
   end Costs_Of;

   function Key_Y_Costs return Cost_Table_3 is
      Leaves : Leaf_Costs;
   begin
      return Result : Cost_Table_3 (0 .. 9, 0 .. 9, 0 .. 9) do
         for A in 0 .. 9 loop
            for L in 0 .. 9 loop
               Leaves := Costs_Of (Intra_Mode_Tree, Key_Mode_Row (A, L));
               for M in 0 .. 9 loop
                  Result (A, L, M) := Cost_Value (Leaves (M));
               end loop;
            end loop;
         end loop;
      end return;
   end Key_Y_Costs;

   function Key_UV_Costs return Cost_Table_2 is
      Leaves : Leaf_Costs;
   begin
      return Result : Cost_Table_2 (0 .. 9, 0 .. 9) do
         for Y in 0 .. 9 loop
            Leaves := Costs_Of (Intra_Mode_Tree, Key_UV_Mode_Row (Y));
            for M in 0 .. 9 loop
               Result (Y, M) := Cost_Value (Leaves (M));
            end loop;
         end loop;
      end return;
   end Key_UV_Costs;

   function Parts_Of (Difference : Integer) return Component is
      Rest  : constant Natural := abs Difference - 1;
      Class : Natural := 0;
      Bits  : Natural;
   begin
      while Rest >= 2 ** (Class + 4) loop
         Class := Class + 1;
      end loop;
      Bits := (if Class = 0 then Rest else Rest - 2 ** (Class + 3));
      return (Class => Class, Whole => Bits / 8, Fraction => (Bits / 2) mod 4, Fine => Bits mod 2);
   end Parts_Of;

   --  Without the class and the sign, which are the same for many.
   function Rest_Cost (P : Prob_Context; Comp : Natural; C : Component; Eighths : Boolean) return Natural is
      Sum : Natural := 0;
      F   : Prob_List (0 .. 2);
   begin
      if C.Class = 0 then
         Sum := Cost (C.Whole, P.MV_Class0_Bit (Comp));
         F := [for K in 0 .. 2 => P.MV_Class0_Fr (Comp, C.Whole, K)];
      else
         for K in 0 .. C.Class - 1 loop
            Sum := Sum + Cost ((C.Whole / 2 ** K) mod 2, P.MV_Bits (Comp, K));
         end loop;
         F := [for K in 0 .. 2 => P.MV_Fr (Comp, K)];
      end if;
      Sum := Sum
        + (case C.Fraction is
              when 0      => Cost (0, F (0)),
              when 1      => Cost (1, F (0)) + Cost (0, F (1)),
              when others => Cost (1, F (0)) + Cost (1, F (1)) + Cost (C.Fraction - 2, F (2)));
      if Eighths then
         Sum := Sum + Cost (C.Fine, (if C.Class = 0 then P.MV_Class0_Hp (Comp) else P.MV_Hp (Comp)));
      end if;
      return Sum;
   end Rest_Cost;

   function Class_Costs (P : Prob_Context; Comp : Natural) return Leaf_Costs is
     (Costs_Of (MV_Class_Tree, [for K in 0 .. 9 => P.MV_Class (Comp, K)]));

   function Component_Cost (P : Prob_Context; Comp : Natural; Difference : Integer; Eighths : Boolean) return Natural
   is
      C : constant Component := Parts_Of (Difference);
   begin
      return Cost (Boolean'Pos (Difference < 0), P.MV_Sign (Comp)) + Class_Costs (P, Comp) (C.Class)
        + Rest_Cost (P, Comp, C, Eighths);
   end Component_Cost;

   function Vector_Cost (P : Prob_Context; Difference : Motion_Vector; Eighths : Boolean) return Natural is
      Joints : constant Leaf_Costs := Costs_Of (MV_Joint_Tree, Prob_List (P.MV_Joint));
   begin
      return Joints (2 * Boolean'Pos (Difference.Row /= 0) + Boolean'Pos (Difference.Col /= 0))
        + (if Difference.Row /= 0 then Component_Cost (P, 0, Difference.Row, Eighths) else 0)
        + (if Difference.Col /= 0 then Component_Cost (P, 1, Difference.Col, Eighths) else 0);
   end Vector_Cost;

   procedure Set_Vectors (P : Prob_Context; Costs : out Vector_Cost_Pair) is
      J : constant Leaf_Costs := Costs_Of (MV_Joint_Tree, Prob_List (P.MV_Joint));
      --  What it costs more, in the mean, that a component is not zero: joint 2 is rows alone and 1 columns alone.
      More : constant array (0 .. 1) of Integer :=
        [((J (2) - J (0)) + (J (3) - J (1))) / 2, ((J (1) - J (0)) + (J (3) - J (2))) / 2];
      Classes : Leaf_Costs;
      C       : Component;
      Sum     : Integer;
   begin
      for Eighths in Boolean loop
         for Comp in 0 .. 1 loop
            Classes := Class_Costs (P, Comp);
            Costs (Eighths) (Comp, 0) := Natural'Max (0, J (0) / 2);
            for D in 1 .. Most_Difference loop
               C := Parts_Of (if Eighths then D else 2 * D);
               Sum := Integer'Max (0, J (0) / 2 + More (Comp)) + Classes (C.Class) + Rest_Cost (P, Comp, C, Eighths);
               Costs (Eighths) (Comp, D) := Sum + Cost (0, P.MV_Sign (Comp));
               Costs (Eighths) (Comp, -D) := Sum + Cost (1, P.MV_Sign (Comp));
            end loop;
         end loop;
      end loop;
   end Set_Vectors;

   procedure Set_Costs (P : Prob_Context; Key : Boolean; Costs : out Mode_Costs) is
      Leaves : Leaf_Costs;

      procedure Put (T : out Cost_Table_2; Row : Natural; First : Natural := 0) is
      begin
         for K in T'Range (2) loop
            T (Row, K) := Cost_Value (Leaves (K - First));
         end loop;
      end Put;

      function Two (V : Bin; Zero : Prob) return Cost_Value is (Cost_Value (Cost (V, Zero)));
   begin
      Coding_Blocks.Set_Costs (P, Costs.Tokens);
      for K in Costs.Partition'Range (1) loop
         Leaves := Costs_Of
           (Partition_Tree, [for J in 0 .. 2 => (if Key then Kf_Partition_Probs (K, J) else P.Partition (K, J))]);
         Put (Costs.Partition, K);
      end loop;
      for C in 0 .. 1 loop
         for K in 0 .. 3 loop
            for Most in 1 .. 3 loop
               Costs.Tx (Most, C, K) := 0;
            end loop;
         end loop;
         Leaves := Costs_Of (Tx_Size_8_Tree, [P.Tx (1, C, 0), 128]);
         for K in 0 .. 1 loop
            Costs.Tx (1, C, K) := Cost_Value (Leaves (K));
         end loop;
         Leaves := Costs_Of (Tx_Size_16_Tree, [P.Tx (2, C, 0), P.Tx (2, C, 1)]);
         for K in 0 .. 2 loop
            Costs.Tx (2, C, K) := Cost_Value (Leaves (K));
         end loop;
         Leaves := Costs_Of (Tx_Size_32_Tree, [P.Tx (3, C, 0), P.Tx (3, C, 1), P.Tx (3, C, 2)]);
         for K in 0 .. 3 loop
            Costs.Tx (3, C, K) := Cost_Value (Leaves (K));
         end loop;
      end loop;
      for V in Bin loop
         for C in Costs.Skip'Range (1) loop
            Costs.Skip (C, V) := Two (V, P.Skip (C));
         end loop;
         for C in Costs.Is_Inter'Range (1) loop
            Costs.Is_Inter (C, V) := Two (V, P.Is_Inter (C));
         end loop;
         for C in Costs.Comp_Mode'Range (1) loop
            Costs.Comp_Mode (C, V) := Two (V, P.Comp_Mode (C));
            Costs.Comp_Ref (C, V) := Two (V, P.Comp_Ref (C));
            Costs.Single_Ref (C, 0, V) := Two (V, P.Single_Ref (C, 0));
            Costs.Single_Ref (C, 1, V) := Two (V, P.Single_Ref (C, 1));
         end loop;
      end loop;
      for K in Costs.Y_Mode'Range (1) loop
         Leaves := Costs_Of (Intra_Mode_Tree, [for J in 0 .. 8 => P.Y_Mode (K, J)]);
         Put (Costs.Y_Mode, K);
      end loop;
      for K in Costs.UV_Mode'Range (1) loop
         Leaves := Costs_Of (Intra_Mode_Tree, [for J in 0 .. 8 => P.UV_Mode (K, J)]);
         Put (Costs.UV_Mode, K);
      end loop;
      for K in Costs.Inter_Mode'Range (1) loop
         Leaves := Costs_Of (Inter_Mode_Tree, [for J in 0 .. 2 => P.Inter_Mode (K, J)]);
         Put (Costs.Inter_Mode, K, Nearest_MV);
      end loop;
      for K in Costs.Interp_Filter'Range (1) loop
         Leaves := Costs_Of (Interp_Filter_Tree, [P.Interp_Filter (K, 0), P.Interp_Filter (K, 1)]);
         Put (Costs.Interp_Filter, K);
      end loop;
      Set_Vectors (P, Costs.Vectors);
   end Set_Costs;

end Videolib.Internal.Codecs.VP9.Coding_Work;

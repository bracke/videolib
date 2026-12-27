separate (Videolib.Internal.Codecs.AVC)
procedure Deblock_Row (Codec : AVC_Decoder; Row, First, Last : Natural) is
   use AVC_Samples;

   Pic       : Picture renames Codec.Pool (Codec.Current);
   MBs       : Macroblock_Array renames Codec.Macroblocks.all;
   Width     : constant Positive := Codec.Active.Width_MBs;

   --  Clause 8.7.2.1 for blocks P and Q of macroblocks Before and Behind.
   function Strength
     (Before : Natural; P : Block_Index; Behind : Natural; Q : Block_Index; Outer : Boolean) return Natural
   is
      function Set (Address : Natural; B : Block_Index) return Boolean is
        ((Shift_Right (MBs (Address).Nonzero, B) and 1) = 1);

      function Quarter (B : Block_Index) return Quarter_Index is ((B / 8) * 2 + (B mod 4) / 2);

      M_P : Motion renames Pic.Motions (Before);
      M_Q : Motion renames Pic.Motions (Behind);

      function Apart (List_P, List_Q : List_Id) return Boolean is
        (abs (Integer (M_P.Vectors (List_P, P).X) - Integer (M_Q.Vectors (List_Q, Q).X)) >= 4
         or else abs (Integer (M_P.Vectors (List_P, P).Y) - Integer (M_Q.Vectors (List_Q, Q).Y)) >= 4);
   begin
      if MBs (Before).Kind /= Inter or else MBs (Behind).Kind /= Inter then
         return (if Outer then 4 else 3);
      elsif Set (Before, P) or else Set (Behind, Q) then
         return 2;
      end if;
      declare
         P_0 : constant Integer_32 := M_P.Identities (0, Quarter (P));
         P_1 : constant Integer_32 := M_P.Identities (1, Quarter (P));
         Q_0 : constant Integer_32 := M_Q.Identities (0, Quarter (Q));
         Q_1 : constant Integer_32 := M_Q.Identities (1, Quarter (Q));
         Straight : constant Boolean := P_0 = Q_0 and then P_1 = Q_1;
         Crossed  : constant Boolean := P_0 = Q_1 and then P_1 = Q_0;
         --  Vectors of unused lists are zero, so that they never differ.
         Straight_Apart : constant Boolean := Apart (0, 0) or else Apart (1, 1);
         Crossed_Apart  : constant Boolean := Apart (0, 1) or else Apart (1, 0);
      begin
         if Straight and then Crossed then
            return Boolean'Pos (Straight_Apart and then Crossed_Apart);
         elsif Straight then
            return Boolean'Pos (Straight_Apart);
         elsif Crossed then
            return Boolean'Pos (Crossed_Apart);
         else
            return 1;
         end if;
      end;
   end Strength;

   type Strengths is array (Natural range 0 .. 3) of Natural range 0 .. 4;

   function Bounded (Value : Integer) return AVC_Tables.QP_Range is (Integer'Max (0, Integer'Min (51, Value)));

   procedure Filter
     (P : Plane_Index; Q0 : Natural; Across, Along : Positive; Mean_QP : Natural; Here : Macroblock;
      S : Strengths)
   is
      Index_A : constant AVC_Tables.QP_Range := Bounded (Mean_QP + Here.Alpha_Offset);
      Index_B : constant AVC_Tables.QP_Range := Bounded (Mean_QP + Here.Beta_Offset);
      Alpha   : constant Natural := AVC_Tables.Alpha (Index_A);
      Beta    : constant Natural := AVC_Tables.Beta (Index_B);
      Count   : constant Positive := (if P = 0 then 4 else 2);
   begin
      if Alpha = 0 or else Beta = 0 then
         return;
      end if;
      for I in S'Range loop
         if S (I) > 0 then
            Filter_Edge (Pic.Planes (P).Data.all, Q0 + I * Count * Along, Across, Along, Count, P = 0, S (I), Alpha,
                         Beta, (if S (I) = 4 then 0 else AVC_Tables.Clip_Limit (S (I), Index_A)));
         end if;
      end loop;
   end Filter;

   procedure Filter_Edge_Of
     (Address, Other : Natural; Vertical : Boolean; Edge : Natural)
   is
      Here  : Macroblock renames MBs (Address);
      S     : Strengths;
      Outer : constant Boolean := Edge = 0;
      X     : constant Natural := (Address mod Width) * 16;
      Y     : constant Natural := Row * 16;
   begin
      for I in S'Range loop
         S (I) :=
           (if Vertical
            then Strength (Other, (if Outer then I * 4 + 3 else I * 4 + Edge - 1), Address, I * 4 + Edge, Outer)
            else Strength (Other, (if Outer then 12 + I else Edge * 4 - 4 + I), Address, Edge * 4 + I, Outer));
      end loop;
      if S = [0, 0, 0, 0] then
         return;
      end if;
      for P in Plane_Index loop
         --  Chroma has edges at 0 and 4, with the strengths of luma edges 0 and 2.
         if P = 0 or else Edge mod 2 = 0 then
            declare
               Stride : constant Positive := Pic.Planes (P).Stride;
               Size   : constant Positive := (if P = 0 then 1 else 2);
               Offset : constant Integer := (if P = 1 then Here.Cb_Offset else Here.Cr_Offset);
               Mean   : constant Natural :=
                 (if P = 0 then (MBs (Other).QP + Here.QP + 1) / 2
                  else (Chroma_Quantiser (Bounded (MBs (Other).QP + Offset))
                        + Chroma_Quantiser (Bounded (Here.QP + Offset)) + 1) / 2);
               First  : constant Natural :=
                 (Y / Size + (if Vertical then 0 else Edge * 4 / Size)) * Stride + X / Size
                 + (if Vertical then Edge * 4 / Size else 0);
            begin
               Filter (P, First, (if Vertical then 1 else Stride), (if Vertical then Stride else 1), Mean, Here, S);
            end;
         end if;
      end loop;
   end Filter_Edge_Of;
begin
   for Address in Row * Width + First .. Row * Width + Last loop
      declare
         Here : Macroblock renames MBs (Address);
         Step : constant Positive := (if Here.Transform_8x8 then 2 else 1);
         Edge : Natural;
      begin
         if Here.Filter /= 1 then
            if Address mod Width > 0
              and then (Here.Filter = 0 or else MBs (Address - 1).Slice = Here.Slice)
            then
               Filter_Edge_Of (Address, Address - 1, True, 0);
            end if;
            Edge := Step;
            while Edge < 4 loop
               Filter_Edge_Of (Address, Address, True, Edge);
               Edge := Edge + Step;
            end loop;
            if Row > 0 and then (Here.Filter = 0 or else MBs (Address - Width).Slice = Here.Slice) then
               Filter_Edge_Of (Address, Address - Width, False, 0);
            end if;
            Edge := Step;
            while Edge < 4 loop
               Filter_Edge_Of (Address, Address, False, Edge);
               Edge := Edge + Step;
            end loop;
         end if;
      end;
   end loop;
end Deblock_Row;

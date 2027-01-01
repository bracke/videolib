separate (Videolib.Internal.Codecs.AVC)
procedure Deblock_Row_Of (Codec : AVC_Decoder; Colour : Plane_Index; Row, First, Last : Natural) is
   use Samples;

   Pic       : Picture renames Codec.Pool (Codec.Current);
   MBs       : Macroblock_Array renames Codec.Grids (Colour).Macroblocks.all;
   Width     : constant Positive := Codec.Active.Width_MBs;
   Motions   : Motion_Array renames Pic.Motions (Colour).all;
   --  Planes to filter with these macroblocks, only Colour when they are coded apart, and rows of chroma for a row of
   --  luma of a macroblock: 2 for 4:2:0.
   Last_Plane : constant Plane_Index := (if Codec.Active.Chroma_Format = 0 then 0 else 2);
   Down       : constant Positive := (if Codec.Active.Chroma_Format = 2 then 1 else 2);
   Full       : constant Boolean := Codec.Active.Chroma_Format = 3;

   function Depth_Of (P : Plane_Index) return Positive is
     (if P = 0 then Codec.Active.Bit_Depth else Codec.Active.Chroma_Depth);

   --  Whether a plane is filtered as luma is: chromaStyleFilteringFlag and the edges in use (8.7).
   function As_Luma (P : Plane_Index) return Boolean is (P = 0 or else Full);

   Field     : constant Boolean := Codec.Header.Field;
   Adaptive  : constant Boolean := Codec.Header.Adaptive;

   --  Clause 8.7.2.1 for blocks P and Q of macroblocks Before and Behind. Intra is the strength next to intra
   --  macroblocks; Mixed means that one of the two is a field macroblock and the other is not.
   function Strength
     (Before : Natural; P : Block_Index; Behind : Natural; Q : Block_Index; Intra : Positive; Mixed : Boolean)
      return Natural
   is
      function Set (Address : Natural; B : Block_Index) return Boolean is
        ((Shift_Right (MBs (Address).Nonzero, B) and 1) = 1);

      function Quarter (B : Block_Index) return Quarter_Index is ((B / 8) * 2 + (B mod 4) / 2);

      M_P : Motion renames Motions (Before);
      M_Q : Motion renames Motions (Behind);

      --  A frame line in quarter samples; lines of a field are twice as far apart.
      Limit_Y : constant Positive := (if MBs (Behind).Field then 2 else 4);

      function Apart (List_P, List_Q : List_Id) return Boolean is
        (abs (Integer (M_P.Vectors (List_P, P).X) - Integer (M_Q.Vectors (List_Q, Q).X)) >= 4
         or else abs (Integer (M_P.Vectors (List_P, P).Y) - Integer (M_Q.Vectors (List_Q, Q).Y)) >= Limit_Y);

      Based_P : constant Boolean := MBs (Before).Based;
      Based_Q : constant Boolean := MBs (Behind).Based;
   begin
      if Codec.Layer /= null and then Codec.Layer.Between and then MBs (Before).Kind = Inter
        and then not Based_P
      then
         return 0;
      elsif MBs (Before).Kind /= Inter or else MBs (Behind).Kind /= Inter or else MBs (Before).SP
        or else MBs (Behind).SP
      then
         return Intra;
      elsif Based_P or else Based_Q then
         --  F.8.7.4.3.
         return
           (if not Codec.Layer.Resized then Intra
            elsif Based_P and then Based_Q then Boolean'Pos (Set (Before, P) or else Set (Behind, Q))
            else 1 + Boolean'Pos ((if Based_P then Shift_Right (MBs (Behind).Residual, Q)
                                   else Shift_Right (MBs (Before).Residual, P)) mod 2 = 1));
      elsif Set (Before, P) or else Set (Behind, Q) then
         return 2;
      elsif Mixed then
         return 1;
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
     (P : Plane_Index; Q0 : Natural; Across, Along : Positive; Mean_QP : Integer; Here : Macroblock;
      S : Strengths; Count : Positive)
   is
      Depth   : constant Positive := Depth_Of (P);
      Index_A : constant AVC_Tables.QP_Range := Bounded (Mean_QP + Here.Alpha_Offset);
      Index_B : constant AVC_Tables.QP_Range := Bounded (Mean_QP + Here.Beta_Offset);
      Alpha   : constant Natural := AVC_Tables.Alpha (Index_A) * 2 ** (Depth - 8);
      Beta    : constant Natural := AVC_Tables.Beta (Index_B) * 2 ** (Depth - 8);
   begin
      if Alpha = 0 or else Beta = 0 then
         return;
      end if;
      for I in S'Range loop
         if S (I) > 0 then
            Filter_Edge (Data_Of (Pic.Planes (Colour + P)).all, Q0 + I * Count * Along, Across, Along, Count,
                         As_Luma (P), S (I),
                         Alpha,
                         Beta, (if S (I) = 4 then 0 else AVC_Tables.Clip_Limit (S (I), Index_A) * 2 ** (Depth - 8)),
                         Depth);
         end if;
      end loop;
   end Filter;

   function Floor_Half (Value : Integer) return Integer is ((Value - Value mod 2) / 2);

   --  The mean quantiser of an edge between two macroblocks in a plane.
   function Mean_Quantiser (P : Plane_Index; Other : Natural; Here : Macroblock) return Integer is
      Offset : constant Integer := (if P = 1 then Here.Cb_Offset else Here.Cr_Offset);
   begin
      return
        (if P = 0 then Floor_Half (MBs (Other).QP + Here.QP + 1)
         else Floor_Half
                 (Chroma_QP (MBs (Other).QP, Offset, Depth_Of (P)) + Chroma_QP (Here.QP, Offset, Depth_Of (P)) + 1));
   end Mean_Quantiser;

   --  The first line of a macroblock in a plane whose macroblocks have 16 / Size lines.
   function First_Line (Address : Natural; Size : Positive) return Natural is
      Y : constant Natural := Address / Width;
   begin
      return (if MBs (Address).Field then (Y / 2) * (32 / Size) + Y mod 2 else Y * (16 / Size));
   end First_Line;

   --  One edge of a macroblock, whose other side lies in Other. A frame macroblock below a field pair has its
   --  upper edge filtered once with each field, Field_Lines, against the line First_Of_Field.
   procedure Filter_Edge_Of
     (Address, Other : Natural; Vertical : Boolean; Edge : Natural; Field_Lines : Boolean := False;
      First_Of_Field : Natural := 0)
   is
      Here  : Macroblock renames MBs (Address);
      S     : Strengths;
      Outer : constant Boolean := Edge = 0;
      Mixed : constant Boolean := MBs (Other).Field /= Here.Field;
      Intra : constant Positive :=
        (if Outer and then (Vertical or else not (Here.Field or else MBs (Other).Field)) then 4 else 3);
      X     : constant Natural := (Address mod Width) * 16;
   begin
      for I in S'Range loop
         S (I) :=
           (if Vertical
            then Strength (Other, (if Outer then I * 4 + 3 else I * 4 + Edge - 1), Address, I * 4 + Edge, Intra, Mixed)
            else Strength (Other, (if Outer then 12 + I else Edge * 4 - 4 + I), Address, Edge * 4 + I, Intra, Mixed));
      end loop;
      if S = [0, 0, 0, 0] then
         return;
      end if;
      for P in 0 .. (if Here.Filter > 3 then 0 else Last_Plane) loop
         --  Chroma of 4:2:0 has edges at 0 and 4, with the strengths of luma edges 0 and 2; that of 4:2:2 has
         --  horizontal edges at 0, 4, 8 and 12 with those of the luma edges there.
         if (if As_Luma (P) then Edge mod 2 = 0 or else not Here.Transform_8x8
             else Edge mod 2 = 0 or else (Down = 1 and then not Vertical))
         then
            declare
               Stride : constant Positive :=
                 Pic.Planes (P).Stride * (if Here.Field or else Field_Lines then 2 else 1);
               Size   : constant Positive := (if As_Luma (P) then 1 else 2);
               Size_Y : constant Positive := (if As_Luma (P) then 1 else Down);
               First  : constant Natural :=
                 (First_Line (Address, Size_Y) + First_Of_Field) * Pic.Planes (P).Stride
                 + (if Vertical then 0 else (Edge * 4 / Size_Y) * Stride)
                 + X / Size + (if Vertical then Edge * 4 / Size else 0);
            begin
               Filter (P, First, (if Vertical then 1 else Stride), (if Vertical then Stride else 1),
                       Mean_Quantiser (P, Other, Here), Here, S,
                       4 / (if Vertical then Size_Y else Size));
            end;
         end if;
      end loop;
   end Filter_Edge_Of;

   --  The left edge between a field pair and a frame pair, where each line has its own neighbour.
   procedure Filter_Mixed_Left (Address : Natural) is
      Here   : Macroblock renames MBs (Address);
      Parity : constant Natural := (Address / Width) mod 2;
      Pair   : constant Natural := Address - Parity * Width - 1;

      --  Line of the pair of the macroblock's line.
      function In_Pair (Line, Height : Natural) return Natural is
        (if Here.Field then 2 * Line + Parity else Height * Parity + Line);
   begin
      for P in 0 .. (if Here.Filter > 3 then 0 else Last_Plane) loop
         declare
            Depth  : constant Positive := Depth_Of (P);
            Height : constant Positive := (if As_Luma (P) then 16 else 16 / Down);
            Across_Lines : constant Positive := (if Here.Field then 2 else 1) * Pic.Planes (P).Stride;
            Start  : constant Natural :=
              First_Line (Address, 16 / Height) * Pic.Planes (P).Stride
              + (Address mod Width) * (if As_Luma (P) then 16 else 8);
         begin
            for Line in 0 .. Height - 1 loop
               declare
                  L     : constant Natural := In_Pair (Line, Height);
                  Other : constant Natural :=
                    Pair + Width * (if Here.Field then L / Height else L mod 2);
                  Row_P : constant Natural := (if Here.Field then L mod Height else L / 2) / (Height / 4);
                  Row_Q : constant Natural := Line / (Height / 4);
                  Force : constant Natural :=
                    Strength (Other, Row_P * 4 + 3, Address, Row_Q * 4, 4, True);
                  Mean    : constant Integer := Mean_Quantiser (P, Other, Here);
                  Index_A : constant AVC_Tables.QP_Range := Bounded (Mean + Here.Alpha_Offset);
                  Alpha   : constant Natural := AVC_Tables.Alpha (Index_A) * 2 ** (Depth - 8);
                  Beta    : constant Natural := AVC_Tables.Beta (Bounded (Mean + Here.Beta_Offset)) * 2 ** (Depth - 8);
               begin
                  if Alpha > 0 and then Beta > 0 and then Force > 0 then
                     Filter_Edge (Data_Of (Pic.Planes (Colour + P)).all, Start + Line * Across_Lines, 1,
                                  Across_Lines, 1, As_Luma (P), Force, Alpha, Beta,
                                  (if Force = 4 then 0 else AVC_Tables.Clip_Limit (Force, Index_A) * 2 ** (Depth - 8)),
                                  Depth);
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Filter_Mixed_Left;

   procedure Filter_Macroblock (Address : Natural) is
      Here  : Macroblock renames MBs (Address);
      Step  : constant Positive := (if Here.Transform_8x8 then 2 else 1);
      Y     : constant Natural := Address / Width;
      --  The macroblock above; in a pair of an adaptive frame, that of the pair above.
      Above : constant Integer :=
        (if Field then Address - 2 * Width
         elsif Adaptive and then Here.Field
         then (if Y mod 2 = 1 or else (Y >= 2 and then MBs (Address - 2 * Width).Field) then Address - 2 * Width
               else Address - Width)
         else Address - Width);
      Edge  : Natural;

      --  Of all the edges, those between slices are left out in modes 2 and 5, and are filtered after all others in
      --  modes 3 and 6.
      Last_Edges : constant Boolean := Codec.Layer /= null and then Codec.Layer.Slice_Edges;

      function Crosses (Other : Natural) return Boolean is
        (if Last_Edges then MBs (Other).Slice /= Here.Slice
         else Here.Filter in 0 | 4 or else MBs (Other).Slice = Here.Slice);
   begin
      if Here.Filter = 1 or else (Last_Edges and then Here.Filter not in 3 | 6)
        or else (Codec.Layer /= null and then Codec.Layer.Between and then Here.Kind = Inter and then not Here.Based)
      then
         return;
      end if;
      if Address mod Width > 0 and then Crosses (Address - 1) then
         if MBs (Address - 1).Field = Here.Field then
            Filter_Edge_Of (Address, Address - 1, True, 0);
         else
            Filter_Mixed_Left (Address);
         end if;
      end if;
      Edge := (if Last_Edges then 4 else Step);
      while Edge < 4 loop
         Filter_Edge_Of (Address, Address, True, Edge);
         Edge := Edge + Step;
      end loop;
      if Above >= 0 and then (if Here.Field then Y >= 2 else True)
        and then Crosses (Above)
      then
         if Adaptive and then not Here.Field and then Y mod 2 = 0 and then MBs (Above).Field then
            Filter_Edge_Of (Address, Address - 2 * Width, False, 0, Field_Lines => True);
            Filter_Edge_Of (Address, Address - Width, False, 0, Field_Lines => True, First_Of_Field => 1);
         else
            Filter_Edge_Of (Address, Above, False, 0);
         end if;
      end if;
      Edge := (if Last_Edges then 4 elsif Down = 1 and then Last_Plane > 0 then 1 else Step);
      while Edge < 4 loop
         Filter_Edge_Of (Address, Address, False, Edge);
         Edge := Edge + (if Down = 1 and then Last_Plane > 0 then 1 else Step);
      end loop;
   end Filter_Macroblock;
begin
   for X in First .. Last loop
      if Adaptive then
         Filter_Macroblock (2 * Row * Width + X);
         Filter_Macroblock ((2 * Row + 1) * Width + X);
      elsif Field then
         Filter_Macroblock ((2 * Row + (if Codec.Header.Bottom then 1 else 0)) * Width + X);
      else
         Filter_Macroblock (Row * Width + X);
      end if;
   end loop;
end Deblock_Row_Of;

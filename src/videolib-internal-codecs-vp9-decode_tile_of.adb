separate (Videolib.Internal.Codecs.VP9)
procedure Decode_Tile_Of
  (Codec    : in out VP9_Decoder;
   Tile     : in out Tile_Context;
   Data     : Buffers.Byte_Array_Access;
   First    : Byte_Offset;
   Size     : Byte_Count;
   Area     : Tile_Area;
   Row_Done : not null access procedure (Rows : Natural);
   Result   : out Tile_Result)
is
   use type Interfaces.Integer_64;
   subtype Wide is Interfaces.Integer_64;

   H    : Frame_Header renames Codec.Header;
   P    : Prob_Context renames Codec.Probs;
   C    : Symbol_Counts renames Tile.Counts;
   Grid : Mode_Grid renames Codec.Grid.all;
   Cur  : Picture renames Codec.Pool (Codec.Current);
   D    : Bool_Decoder;

   --  The sample format of the frame: the largest sample, the middle one, and the shifts of each plane.
   Top    : constant Integer := 2 ** H.Format.Depth - 1;
   Middle : constant Integer := 2 ** (H.Format.Depth - 1);

   function Sub_X_Of (Plane_Id : Plane_Index) return Natural is (if Plane_Id > 0 then H.Format.Shift_X else 0);
   function Sub_Y_Of (Plane_Id : Plane_Index) return Natural is (if Plane_Id > 0 then H.Format.Shift_Y else 0);

   function Clip_Pixel (X : Integer) return Sample is
     (if X < 0 then 0 elsif X > Top then Sample (Top) else Sample (X));

   subtype Window is Sample_Array (Sample_Filters.Window'Range);

   --  Raised on a non-conforming bitstream detected inside a tile; handled at the end of this procedure only.
   Bitstream_Error : exception;
   Error_Detail    : Tile_Detail := [others => ' '];
   Error_Length    : Natural := 0;

   procedure Bad (Detail : String) is
      Length : constant Natural := Natural'Min (Detail'Length, Error_Detail'Length);
   begin
      Error_Detail (1 .. Length) := Detail (Detail'First .. Detail'First + Length - 1);
      Error_Length := Length;
      raise Bitstream_Error;
   end Bad;

   function Shift64 (X : Wide; N : Natural) return Wide is
     (if X >= 0 then X / 2 ** N else -((-X - 1) / 2 ** N) - 1);

   function Bit (B : Boolean) return Natural is (if B then 1 else 0);

   MI_Col_Start : constant Natural := Area.Col_Start;
   MI_Col_End   : constant Natural := Area.Col_End;

   ---------------------------------------------------------------------------------------------------------------
   --  The block being decoded (sections 6.4.4 to 6.4.20).

   MI_Row, MI_Col   : Natural := 0;
   MI_Size          : Natural := 0;
   Avail_U, Avail_L : Boolean := False;
   Segment_Id       : Natural range 0 .. 7 := 0;
   Skip             : Boolean := False;
   Tx_Size          : Natural range 0 .. 3 := 0;
   Is_Inter         : Boolean := False;
   Y_Mode           : Natural range 0 .. 13 := 0;
   Sub_Modes        : Sub_Mode_Array := [others => 0];
   UV_Mode          : Natural range 0 .. 9 := 0;
   Ref_Frame        : Reference_Pair := [0, -1];
   Filter           : Natural range 0 .. 3 := 0;
   Block_MVs        : Sub_MV_Table := [others => [others => (0, 0)]];
   Left_Ref         : Reference_Pair := [0, -1];
   Above_Ref        : Reference_Pair := [0, -1];
   Left_Intra       : Boolean := True;
   Above_Intra      : Boolean := True;
   Left_Single      : Boolean := True;
   Above_Single     : Boolean := True;
   Eob_Total        : Natural := 0;

   --  Motion vector prediction state (section 6.5).
   Nearest, Near, Best : MV_List;
   Mode_Context        : array (0 .. 3) of Natural := [others => 0];
   Ref_List            : MV_List;
   Ref_Count           : Natural := 0;
   Candidate           : MV_List;
   Candidate_Frame     : Reference_Pair := [0, -1];
   MV                  : MV_List;

   --  Coefficients of the transform block being decoded, in raster order, and the token energy cache.
   type Coefficient_Array is array (0 .. 1023) of Integer;
   Tokens      : Coefficient_Array := [others => 0];
   --  The rows of the block up to the last one with a nonzero token, at least 1.
   Token_Rows  : Positive := 1;
   Token_Cache : array (0 .. 1023) of Natural := [others => 0];
   Tx_Type     : VP9_Transforms.Transform_Type := VP9_Transforms.DCT_DCT;

   function Seg_Feature_Active (Feature : Natural) return Boolean is
     (Codec.Seg_Enabled and then Codec.Feature_On (Segment_Id, Feature));

   ---------------------------------------------------------------------------------------------------------------
   --  Small helpers for tree decoding with rows of the probability tables.

   function Read_Intra_Mode (Probs : Prob_List) return Natural is (Read_Tree (D, Intra_Mode_Tree, Probs));

   function Y_Mode_Row (Ctx : Natural) return Prob_List is
     [for J in 0 .. 8 => P.Y_Mode (Ctx, J)];

   function UV_Mode_Row (Ctx : Natural) return Prob_List is
     [for J in 0 .. 8 => P.UV_Mode (Ctx, J)];

   ---------------------------------------------------------------------------------------------------------------
   --  Mode info (sections 6.4.5 to 6.4.17, contexts of section 9.3.2).

   procedure Read_Skip is
      Ctx : Natural := 0;
   begin
      if Seg_Feature_Active (Seg_Lvl_Skip) then
         Skip := True;
         return;
      end if;
      if Avail_U then
         Ctx := Ctx + Bit (Grid (MI_Row - 1, MI_Col).Skip);
      end if;
      if Avail_L then
         Ctx := Ctx + Bit (Grid (MI_Row, MI_Col - 1).Skip);
      end if;
      Skip := Read_Bool (D, P.Skip (Ctx));
      C.Skip (Ctx, Bit (Skip)) := C.Skip (Ctx, Bit (Skip)) + 1;
   end Read_Skip;

   procedure Read_Tx_Size (Allow_Select : Boolean) is
      Max_Tx : constant Natural := Max_Txsize_Lookup (MI_Size);
   begin
      if Allow_Select and then H.Tx_Mode = Tx_Mode_Select and then MI_Size >= Block_8x8 then
         declare
            Above : Natural := Max_Tx;
            Left  : Natural := Max_Tx;
            Ctx   : Natural;
         begin
            if Avail_U and then not Grid (MI_Row - 1, MI_Col).Skip then
               Above := Grid (MI_Row - 1, MI_Col).Tx_Size;
            end if;
            if Avail_L and then not Grid (MI_Row, MI_Col - 1).Skip then
               Left := Grid (MI_Row, MI_Col - 1).Tx_Size;
            end if;
            if not Avail_L then
               Left := Above;
            end if;
            if not Avail_U then
               Above := Left;
            end if;
            Ctx := Bit (Above + Left > Max_Tx);
            declare
               Probs : constant Prob_List := [for J in 0 .. 2 => P.Tx (Max_Tx, Ctx, J)];
            begin
               case Max_Tx is
                  when Tx_32x32 => Tx_Size := Read_Tree (D, Tx_Size_32_Tree, Probs);
                  when Tx_16x16 => Tx_Size := Read_Tree (D, Tx_Size_16_Tree, Probs);
                  when others   => Tx_Size := Read_Tree (D, Tx_Size_8_Tree, Probs);
               end case;
            end;
            C.Tx_Size (Max_Tx, Ctx, Tx_Size) := C.Tx_Size (Max_Tx, Ctx, Tx_Size) + 1;
         end;
      else
         Tx_Size := Natural'Min (Max_Tx, Tx_Mode_To_Biggest_Tx_Size (H.Tx_Mode));
      end if;
   end Read_Tx_Size;

   procedure Intra_Frame_Mode_Info is
      function Default_Mode (Above_Mode, Left_Mode : Natural) return Natural is
        (Read_Intra_Mode (Key_Mode_Row (Above_Mode, Left_Mode)));
   begin
      Segment_Id :=
        (if Codec.Seg_Enabled and then Codec.Seg_Update_Map
         then Read_Tree (D, Segment_Tree, Prob_List (Codec.Seg_Tree)) else 0);
      Read_Skip;
      Read_Tx_Size (True);
      Ref_Frame := [Intra_Frame, None];
      Is_Inter := False;
      if MI_Size >= Block_8x8 then
         Y_Mode := Default_Mode
           ((if Avail_U then Grid (MI_Row - 1, MI_Col).Sub_Modes (2) else DC_Pred),
            (if Avail_L then Grid (MI_Row, MI_Col - 1).Sub_Modes (1) else DC_Pred));
         Sub_Modes := [others => Y_Mode];
      else
         declare
            W4 : constant Positive := Num_4x4_Blocks_Wide_Lookup (MI_Size);
            H4 : constant Positive := Num_4x4_Blocks_High_Lookup (MI_Size);
            Idy : Natural := 0;
            Idx : Natural;
            Mode : Natural;
         begin
            while Idy < 2 loop
               Idx := 0;
               while Idx < 2 loop
                  Mode := Default_Mode
                    ((if Idy > 0 then Sub_Modes (Idx)
                      elsif Avail_U then Grid (MI_Row - 1, MI_Col).Sub_Modes (2 + Idx) else DC_Pred),
                     (if Idx > 0 then Sub_Modes (Idy * 2)
                      elsif Avail_L then Grid (MI_Row, MI_Col - 1).Sub_Modes (1 + Idy * 2) else DC_Pred));
                  for Y2 in 0 .. H4 - 1 loop
                     for X2 in 0 .. W4 - 1 loop
                        Sub_Modes ((Idy + Y2) * 2 + Idx + X2) := Mode;
                     end loop;
                  end loop;
                  Idx := Idx + W4;
               end loop;
               Idy := Idy + H4;
            end loop;
            Y_Mode := Mode;
         end;
      end if;
      UV_Mode := Read_Intra_Mode (Key_UV_Mode_Row (Y_Mode));
   end Intra_Frame_Mode_Info;

   procedure Intra_Block_Mode_Info is
   begin
      Ref_Frame := [Intra_Frame, None];
      if MI_Size >= Block_8x8 then
         declare
            Ctx : constant Natural := Size_Group_Lookup (MI_Size);
         begin
            Y_Mode := Read_Intra_Mode (Y_Mode_Row (Ctx));
            C.Intra_Mode (Ctx, Y_Mode) := C.Intra_Mode (Ctx, Y_Mode) + 1;
         end;
         Sub_Modes := [others => Y_Mode];
      else
         declare
            W4   : constant Positive := Num_4x4_Blocks_Wide_Lookup (MI_Size);
            H4   : constant Positive := Num_4x4_Blocks_High_Lookup (MI_Size);
            Idy  : Natural := 0;
            Idx  : Natural;
            Mode : Natural;
         begin
            while Idy < 2 loop
               Idx := 0;
               while Idx < 2 loop
                  Mode := Read_Intra_Mode (Y_Mode_Row (0));
                  C.Intra_Mode (0, Mode) := C.Intra_Mode (0, Mode) + 1;
                  for Y2 in 0 .. H4 - 1 loop
                     for X2 in 0 .. W4 - 1 loop
                        Sub_Modes ((Idy + Y2) * 2 + Idx + X2) := Mode;
                     end loop;
                  end loop;
                  Idx := Idx + W4;
               end loop;
               Idy := Idy + H4;
            end loop;
            Y_Mode := Mode;
         end;
      end if;
      UV_Mode := Read_Intra_Mode (UV_Mode_Row (Y_Mode));
      C.UV_Mode (Y_Mode, UV_Mode) := C.UV_Mode (Y_Mode, UV_Mode) + 1;
   end Intra_Block_Mode_Info;

   procedure Inter_Segment_Id is
   begin
      if not Codec.Seg_Enabled then
         Segment_Id := 0;
         return;
      end if;
      declare
         BW        : constant Positive := Num_8x8_Blocks_Wide_Lookup (MI_Size);
         BH        : constant Positive := Num_8x8_Blocks_High_Lookup (MI_Size);
         Predicted : Natural := 7;
      begin
         --  get_segment_id: the smallest value on screen in the previous segmentation map.
         for Y in 0 .. Natural'Min (H.MI_Rows - MI_Row, BH) - 1 loop
            for X in 0 .. Natural'Min (H.MI_Cols - MI_Col, BW) - 1 loop
               Predicted := Natural'Min (Predicted, Codec.Prev_Segments (MI_Row + Y, MI_Col + X));
            end loop;
         end loop;
         if not Codec.Seg_Update_Map then
            Segment_Id := Predicted;
         elsif Codec.Seg_Temporal then
            declare
               Ctx  : constant Natural := Tile.Left_Seg_Pred (MI_Row) + Codec.Above_Seg_Pred (MI_Col);
               Flag : constant Boolean := Read_Bool (D, Codec.Seg_Pred (Ctx));
            begin
               Segment_Id := (if Flag then Predicted else Read_Tree (D, Segment_Tree, Prob_List (Codec.Seg_Tree)));
               for I in 0 .. BW - 1 loop
                  Codec.Above_Seg_Pred (MI_Col + I) := Bit (Flag);
               end loop;
               for I in 0 .. BH - 1 loop
                  Tile.Left_Seg_Pred (MI_Row + I) := Bit (Flag);
               end loop;
            end;
         else
            Segment_Id := Read_Tree (D, Segment_Tree, Prob_List (Codec.Seg_Tree));
         end if;
      end;
   end Inter_Segment_Id;

   procedure Read_Is_Inter is
      Ctx : Natural;
   begin
      if Seg_Feature_Active (Seg_Lvl_Ref_Frame) then
         Is_Inter := Codec.Feature_Data (Segment_Id, Seg_Lvl_Ref_Frame) /= Intra_Frame;
         return;
      end if;
      if Avail_U and then Avail_L then
         Ctx := (if Left_Intra and then Above_Intra then 3 else Bit (Left_Intra or else Above_Intra));
      elsif Avail_U or else Avail_L then
         Ctx := 2 * Bit (if Avail_U then Above_Intra else Left_Intra);
      else
         Ctx := 0;
      end if;
      Is_Inter := Read_Bool (D, P.Is_Inter (Ctx));
      C.Is_Inter (Ctx, Bit (Is_Inter)) := C.Is_Inter (Ctx, Bit (Is_Inter)) + 1;
   end Read_Is_Inter;

   function Comp_Mode_Context return Natural is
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

   function Comp_Ref_Context return Natural is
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

   function Single_Ref_P1_Context return Natural is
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

   function Single_Ref_P2_Context return Natural is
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

   procedure Read_Ref_Frames is
      Comp_Mode : Natural;
   begin
      if Seg_Feature_Active (Seg_Lvl_Ref_Frame) then
         Ref_Frame := [Codec.Feature_Data (Segment_Id, Seg_Lvl_Ref_Frame), None];
         return;
      end if;
      if H.Reference_Mode = Reference_Mode_Select then
         declare
            Ctx : constant Natural := Comp_Mode_Context;
         begin
            Comp_Mode := Bit (Read_Bool (D, P.Comp_Mode (Ctx)));
            C.Comp_Mode (Ctx, Comp_Mode) := C.Comp_Mode (Ctx, Comp_Mode) + 1;
         end;
      else
         Comp_Mode := H.Reference_Mode;
      end if;
      if Comp_Mode = Compound_Reference then
         declare
            Idx      : constant Natural := H.Sign_Bias (H.Comp_Fixed_Ref);
            Ctx      : constant Natural := Comp_Ref_Context;
            Comp_Ref : constant Natural := Bit (Read_Bool (D, P.Comp_Ref (Ctx)));
         begin
            C.Comp_Ref (Ctx, Comp_Ref) := C.Comp_Ref (Ctx, Comp_Ref) + 1;
            Ref_Frame (Idx) := H.Comp_Fixed_Ref;
            Ref_Frame (1 - Idx) := H.Comp_Var_Ref (Comp_Ref);
         end;
      else
         declare
            Ctx1 : constant Natural := Single_Ref_P1_Context;
            P1   : constant Natural := Bit (Read_Bool (D, P.Single_Ref (Ctx1, 0)));
         begin
            C.Single_Ref (Ctx1, 0, P1) := C.Single_Ref (Ctx1, 0, P1) + 1;
            if P1 = 1 then
               declare
                  Ctx2 : constant Natural := Single_Ref_P2_Context;
                  P2   : constant Natural := Bit (Read_Bool (D, P.Single_Ref (Ctx2, 1)));
               begin
                  C.Single_Ref (Ctx2, 1, P2) := C.Single_Ref (Ctx2, 1, P2) + 1;
                  Ref_Frame (0) := (if P2 = 1 then Altref_Frame else Golden_Frame);
               end;
            else
               Ref_Frame (0) := Last_Frame;
            end if;
            Ref_Frame (1) := None;
         end;
      end if;
   end Read_Ref_Frames;

   ---------------------------------------------------------------------------------------------------------------
   --  Motion vector prediction (section 6.5).

   function Is_Inside (Row, Col : Integer) return Boolean is
     (Row >= 0 and then Row < H.MI_Rows and then Col >= MI_Col_Start and then Col < MI_Col_End);

   function Clamp_MV_Row (Value, Border : Integer) return Integer is
      BH     : constant Integer := Num_8x8_Blocks_High_Lookup (MI_Size);
      Top    : constant Integer := -(MI_Row * 8 * 8);
      Bottom : constant Integer := (H.MI_Rows - BH - MI_Row) * 8 * 8;
   begin
      return Clip3 (Top - Border, Bottom + Border, Value);
   end Clamp_MV_Row;

   function Clamp_MV_Col (Value, Border : Integer) return Integer is
      BW    : constant Integer := Num_8x8_Blocks_Wide_Lookup (MI_Size);
      Left  : constant Integer := -(MI_Col * 8 * 8);
      Right : constant Integer := (H.MI_Cols - BW - MI_Col) * 8 * 8;
   begin
      return Clip3 (Left - Border, Right + Border, Value);
   end Clamp_MV_Col;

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
         Candidate (J) := Codec.Previous (Row, Col).MVs (J);
         Candidate_Frame (J) := Codec.Previous (Row, Col).Refs (J);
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

   procedure Find_MV_Refs (Ref : Reference; Block : Integer) is
      Different_Ref_Found : Boolean := False;
      Context_Counter     : Natural := 0;
      Row, Col            : Integer;
   begin
      Ref_Count := 0;
      Ref_List := [others => (0, 0)];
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
      Mode_Context (Ref) := Counter_To_Context (Context_Counter);
      for I in 0 .. 1 loop
         Ref_List (I) := (Row => Clamp_MV_Row (Ref_List (I).Row, 128), Col => Clamp_MV_Col (Ref_List (I).Col, 128));
      end loop;
   end Find_MV_Refs;

   function Use_MV_HP (V : Motion_Vector) return Boolean is (abs V.Row / 8 < 8 and then abs V.Col / 8 < 8);

   procedure Find_Best_Ref_MVs (List : Natural) is
      Border : constant := (160 - 4) * 8;
   begin
      for I in 0 .. 1 loop
         declare
            Delta_Row : Integer := Ref_List (I).Row;
            Delta_Col : Integer := Ref_List (I).Col;
         begin
            if not H.Allow_HP or else not Use_MV_HP (Ref_List (I)) then
               if Delta_Row mod 2 /= 0 then
                  Delta_Row := Delta_Row + (if Delta_Row > 0 then -1 else 1);
               end if;
               if Delta_Col mod 2 /= 0 then
                  Delta_Col := Delta_Col + (if Delta_Col > 0 then -1 else 1);
               end if;
            end if;
            Ref_List (I) := (Row => Clamp_MV_Row (Delta_Row, Border), Col => Clamp_MV_Col (Delta_Col, Border));
         end;
      end loop;
      Nearest (List) := Ref_List (0);
      Near (List) := Ref_List (1);
      Best (List) := Ref_List (0);
   end Find_Best_Ref_MVs;

   procedure Append_Sub8x8_MVs (Block : Natural; List : Natural) is
      Sub : MV_List := [others => (0, 0)];
      Dst : Natural := 0;
   begin
      Find_MV_Refs (Ref_Frame (List), Block);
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
      Nearest (List) := Sub (0);
      Near (List) := Sub (1);
   end Append_Sub8x8_MVs;

   function Read_MV_Component (Comp : Natural; Use_HP : Boolean) return Integer is
      Sign  : constant Natural := Bit (Read_Bool (D, P.MV_Sign (Comp)));
      Class : constant Natural := Read_Tree (D, MV_Class_Tree, [for J in 0 .. 9 => P.MV_Class (Comp, J)]);
      Mag   : Integer;
   begin
      C.MV_Sign (Comp, Sign) := C.MV_Sign (Comp, Sign) + 1;
      C.MV_Class (Comp, Class) := C.MV_Class (Comp, Class) + 1;
      if Class = 0 then
         declare
            C0 : constant Natural := Bit (Read_Bool (D, P.MV_Class0_Bit (Comp)));
            Fr : constant Natural := Read_Tree (D, MV_Fr_Tree, [for K in 0 .. 2 => P.MV_Class0_Fr (Comp, C0, K)]);
            HP : constant Natural := (if Use_HP then Bit (Read_Bool (D, P.MV_Class0_Hp (Comp))) else 1);
         begin
            C.MV_Class0_Bit (Comp, C0) := C.MV_Class0_Bit (Comp, C0) + 1;
            C.MV_Class0_Fr (Comp, C0, Fr) := C.MV_Class0_Fr (Comp, C0, Fr) + 1;
            C.MV_Class0_Hp (Comp, HP) := C.MV_Class0_Hp (Comp, HP) + 1;
            Mag := C0 * 8 + Fr * 2 + HP + 1;
         end;
      else
         declare
            Offset : Natural := 0;
         begin
            for I in 0 .. Class - 1 loop
               declare
                  B : constant Natural := Bit (Read_Bool (D, P.MV_Bits (Comp, I)));
               begin
                  C.MV_Bits (Comp, I, B) := C.MV_Bits (Comp, I, B) + 1;
                  Offset := Offset + B * 2 ** I;
               end;
            end loop;
            declare
               Fr : constant Natural := Read_Tree (D, MV_Fr_Tree, [for K in 0 .. 2 => P.MV_Fr (Comp, K)]);
               HP : constant Natural := (if Use_HP then Bit (Read_Bool (D, P.MV_Hp (Comp))) else 1);
            begin
               C.MV_Fr (Comp, Fr) := C.MV_Fr (Comp, Fr) + 1;
               C.MV_Hp (Comp, HP) := C.MV_Hp (Comp, HP) + 1;
               Mag := 2 * 2 ** (Class + 2) + Offset * 8 + Fr * 2 + HP + 1;
            end;
         end;
      end if;
      return (if Sign = 1 then -Mag else Mag);
   end Read_MV_Component;

   procedure Read_MV (List : Natural) is
      Use_HP : constant Boolean := H.Allow_HP and then Use_MV_HP (Best (List));
      Diff   : Motion_Vector := (0, 0);
      Joint  : constant Natural := Read_Tree (D, MV_Joint_Tree, Prob_List (P.MV_Joint));
   begin
      C.MV_Joint (Joint) := C.MV_Joint (Joint) + 1;
      if Joint in 2 | 3 then
         Diff.Row := Read_MV_Component (0, Use_HP);
      end if;
      if Joint in 1 | 3 then
         Diff.Col := Read_MV_Component (1, Use_HP);
      end if;
      MV (List) := (Row => Best (List).Row + Diff.Row, Col => Best (List).Col + Diff.Col);
   end Read_MV;

   procedure Assign_MV (Compound : Boolean) is
   begin
      MV (1) := (0, 0);
      for I in 0 .. Bit (Compound) loop
         case Y_Mode is
            when New_MV     => Read_MV (I);
            when Nearest_MV => MV (I) := Nearest (I);
            when Near_MV    => MV (I) := Near (I);
            when others     => MV (I) := (0, 0);
         end case;
      end loop;
   end Assign_MV;

   function Read_Inter_Mode return Natural is
      Ctx  : constant Natural := Mode_Context (Ref_Frame (0));
      Mode : constant Natural := Read_Tree (D, Inter_Mode_Tree, [for J in 0 .. 2 => P.Inter_Mode (Ctx, J)]);
   begin
      C.Inter_Mode (Ctx, Mode) := C.Inter_Mode (Ctx, Mode) + 1;
      return Nearest_MV + Mode;
   end Read_Inter_Mode;

   procedure Inter_Block_Mode_Info is
      Compound : Boolean;
   begin
      Read_Ref_Frames;
      for J in 0 .. 1 loop
         if Ref_Frame (J) > Intra_Frame then
            Find_MV_Refs (Ref_Frame (J), -1);
            Find_Best_Ref_MVs (J);
         end if;
      end loop;
      Compound := Ref_Frame (1) > Intra_Frame;
      if Seg_Feature_Active (Seg_Lvl_Skip) then
         if MI_Size < Block_8x8 then
            Bad ("segment skip feature on a block smaller than 8x8");
         end if;
         Y_Mode := Zero_MV;
      elsif MI_Size >= Block_8x8 then
         Y_Mode := Read_Inter_Mode;
      end if;
      if H.Interp_Filter = Switchable then
         declare
            Left_Filter  : constant Natural :=
              (if Avail_L and then Left_Ref (0) > Intra_Frame then Grid (MI_Row, MI_Col - 1).Filter else 3);
            Above_Filter : constant Natural :=
              (if Avail_U and then Above_Ref (0) > Intra_Frame then Grid (MI_Row - 1, MI_Col).Filter else 3);
            Ctx          : Natural;
         begin
            if Left_Filter = Above_Filter then
               Ctx := Left_Filter;
            elsif Left_Filter = 3 and then Above_Filter /= 3 then
               Ctx := Above_Filter;
            elsif Left_Filter /= 3 and then Above_Filter = 3 then
               Ctx := Left_Filter;
            else
               Ctx := 3;
            end if;
            Filter := Read_Tree (D, Interp_Filter_Tree, [P.Interp_Filter (Ctx, 0), P.Interp_Filter (Ctx, 1)]);
            C.Interp_Filter (Ctx, Filter) := C.Interp_Filter (Ctx, Filter) + 1;
         end;
      else
         Filter := H.Interp_Filter;
      end if;
      if MI_Size < Block_8x8 then
         declare
            W4  : constant Positive := Num_4x4_Blocks_Wide_Lookup (MI_Size);
            H4  : constant Positive := Num_4x4_Blocks_High_Lookup (MI_Size);
            Idy : Natural := 0;
            Idx : Natural;
         begin
            while Idy < 2 loop
               Idx := 0;
               while Idx < 2 loop
                  Y_Mode := Read_Inter_Mode;
                  if Y_Mode in Nearest_MV | Near_MV then
                     for J in 0 .. Bit (Compound) loop
                        Append_Sub8x8_MVs (Idy * 2 + Idx, J);
                     end loop;
                  end if;
                  Assign_MV (Compound);
                  for Y2 in 0 .. H4 - 1 loop
                     for X2 in 0 .. W4 - 1 loop
                        for List in 0 .. Bit (Compound) loop
                           Block_MVs (List, (Idy + Y2) * 2 + Idx + X2) := MV (List);
                        end loop;
                     end loop;
                  end loop;
                  Idx := Idx + W4;
               end loop;
               Idy := Idy + H4;
            end loop;
         end;
      else
         Assign_MV (Compound);
         for List in 0 .. Bit (Compound) loop
            for B in 0 .. 3 loop
               Block_MVs (List, B) := MV (List);
            end loop;
         end loop;
      end if;
   end Inter_Block_Mode_Info;

   procedure Inter_Frame_Mode_Info is
   begin
      Left_Ref := (if Avail_L then Grid (MI_Row, MI_Col - 1).Refs else [Intra_Frame, None]);
      Above_Ref := (if Avail_U then Grid (MI_Row - 1, MI_Col).Refs else [Intra_Frame, None]);
      Left_Intra := Left_Ref (0) <= Intra_Frame;
      Above_Intra := Above_Ref (0) <= Intra_Frame;
      Left_Single := Left_Ref (1) = None;
      Above_Single := Above_Ref (1) = None;
      Inter_Segment_Id;
      Read_Skip;
      Read_Is_Inter;
      Read_Tx_Size (not Skip or else not Is_Inter);
      if Is_Inter then
         Inter_Block_Mode_Info;
      else
         Intra_Block_Mode_Info;
      end if;
   end Inter_Frame_Mode_Info;

   ---------------------------------------------------------------------------------------------------------------
   --  Intra prediction (section 8.5.1).

   type Sample_Block is array (0 .. 63, 0 .. 63) of Integer;

   procedure Predict_Intra
     (Plane_Id      : Plane_Index;
      X, Y          : Natural;
      Have_Left     : Boolean;
      Have_Above    : Boolean;
      Not_On_Right  : Boolean;
      Tx            : Natural;
      Block_Idx     : Natural)
   is
      Pl    : Plane renames Cur.Planes (Plane_Id);
      Mode  : constant Natural :=
        (if Plane_Id > 0 then UV_Mode elsif MI_Size >= Block_8x8 then Y_Mode else Sub_Modes (Block_Idx));
      Log2  : constant Natural := Tx + 2;
      Size  : constant Positive := 2 ** Log2;
      Data  : Sample_Array renames Samples_Of (Pl).all;
      Max_X : constant Natural := (H.MI_Cols * 8) / 2 ** Sub_X_Of (Plane_Id) - 1;
      Max_Y : constant Natural := (H.MI_Rows * 8) / 2 ** Sub_Y_Of (Plane_Id) - 1;
      Above : array (-1 .. 63) of Integer := [others => 0];
      Left  : array (0 .. 31) of Integer := [others => 0];
      Pred  : Sample_Block;

      function At_Pixel (Row, Col : Natural) return Integer is (Integer (Data (Row * Pl.Stride + Col)));
   begin
      for I in 0 .. Size - 1 loop
         Above (I) := (if Have_Above then At_Pixel (Y - 1, Natural'Min (Max_X, X + I)) else Middle - 1);
      end loop;
      for I in Size .. 2 * Size - 1 loop
         Above (I) :=
           (if Have_Above and then Not_On_Right and then Tx = Tx_4x4
            then At_Pixel (Y - 1, Natural'Min (Max_X, X + I)) else Above (Size - 1));
      end loop;
      if Have_Above and then Have_Left then
         Above (-1) := At_Pixel (Y - 1, Natural'Min (Max_X, X - 1));
      elsif Have_Above then
         Above (-1) := Middle + 1;
      else
         Above (-1) := Middle - 1;
      end if;
      for I in 0 .. Size - 1 loop
         Left (I) := (if Have_Left then At_Pixel (Natural'Min (Max_Y, Y + I), X - 1) else Middle + 1);
      end loop;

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
                  Pred (I, J) := Integer (Clip_Pixel (Above (J) + Left (I) - Above (-1)));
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
      for I in 0 .. Size - 1 loop
         for J in 0 .. Size - 1 loop
            Data ((Y + I) * Pl.Stride + X + J) := Sample (Pred (I, J));
         end loop;
      end loop;
   end Predict_Intra;

   ---------------------------------------------------------------------------------------------------------------
   --  Inter prediction (section 8.5.2).

   package Filters renames Videolib.Internal.Sample_Filters;

   procedure Predict_Inter (Plane_Id : Plane_Index; X, Y : Natural; W, BH : Positive; Block_Idx : Natural) is
      Sub_X    : constant Natural := Sub_X_Of (Plane_Id);
      Sub_Y    : constant Natural := Sub_Y_Of (Plane_Id);
      Compound : constant Boolean := Ref_Frame (1) > Intra_Frame;
      --  The two predictions of a compound block, or a single one from a scaled reference.
      Preds    : array (0 .. 1) of Window;
      Pl       : Plane renames Cur.Planes (Plane_Id);
      Target   : Sample_Array renames Samples_Of (Pl).all;
      --  Whether a single prediction was written to the frame directly (no rounding step applies to it).
      Stored   : Boolean := False;
   begin
      for List in 0 .. Bit (Compound) loop
         declare
            --  Motion vector selection (section 8.5.2.1).
            function Selected return Motion_Vector is
               function Q4 (V : Integer) return Integer is ((if V < 0 then V - 2 else V + 2) / 4);
               function Q2 (V : Integer) return Integer is ((if V < 0 then V - 1 else V + 1) / 2);

               --  The mean of the vectors of two luma blocks.
               function Mean (First, Second : Natural) return Motion_Vector is
                 (Row => Q2 (Block_MVs (List, First).Row + Block_MVs (List, Second).Row),
                  Col => Q2 (Block_MVs (List, First).Col + Block_MVs (List, Second).Col));
            begin
               if Plane_Id = 0 or else MI_Size >= Block_8x8 or else (Sub_X = 0 and then Sub_Y = 0) then
                  return Block_MVs (List, Block_Idx);
               elsif Sub_X = 0 then
                  return Mean (Block_Idx, Block_Idx + 2);
               elsif Sub_Y = 0 then
                  return Mean (Block_Idx, Block_Idx + 1);
               else
                  return (Row => Q4 (Block_MVs (List, 0).Row + Block_MVs (List, 1).Row + Block_MVs (List, 2).Row
                                     + Block_MVs (List, 3).Row),
                          Col => Q4 (Block_MVs (List, 0).Col + Block_MVs (List, 1).Col + Block_MVs (List, 2).Col
                                     + Block_MVs (List, 3).Col));
               end if;
            end Selected;

            Source : constant Motion_Vector := Selected;

            --  Motion vector clamping (section 8.5.2.2).
            BH8         : constant Integer := Num_8x8_Blocks_High_Lookup (MI_Size);
            BW8         : constant Integer := Num_8x8_Blocks_Wide_Lookup (MI_Size);
            To_Top      : constant Integer := Shift (-(MI_Row * 8 * 16), Sub_Y);
            To_Bottom   : constant Integer := Shift ((H.MI_Rows - BH8 - MI_Row) * 8 * 16, Sub_Y);
            To_Left     : constant Integer := Shift (-(MI_Col * 8 * 16), Sub_X);
            To_Right    : constant Integer := Shift ((H.MI_Cols - BW8 - MI_Col) * 8 * 16, Sub_X);
            Spel_Left   : constant Integer := (4 + Shift (BW8 * 8, Sub_X)) * 16;
            Spel_Right  : constant Integer := Spel_Left - 16;
            Spel_Top    : constant Integer := (4 + Shift (BH8 * 8, Sub_Y)) * 16;
            Spel_Bottom : constant Integer := Spel_Top - 16;
            Clamped_Row : constant Integer :=
              Clip3 (To_Top - Spel_Top, To_Bottom + Spel_Bottom, Shift (2 * Source.Row, Sub_Y));
            Clamped_Col : constant Integer :=
              Clip3 (To_Left - Spel_Left, To_Right + Spel_Right, Shift (2 * Source.Col, Sub_X));

            Slot : constant Slot_Index := H.Ref_Index (Ref_Frame (List));
            Ref  : Picture renames Codec.Pool (Codec.Slots (Slot).Buffer);
         begin
            if 2 * H.Width < Ref.Width or else 2 * H.Height < Ref.Height
              or else H.Width > 16 * Ref.Width or else H.Height > 16 * Ref.Height
            then
               Bad ("a block refers to a reference frame outside the scaling range");
            end if;
            declare
               --  Motion vector scaling (section 8.5.2.3).
               X_Scale : constant Wide := Wide (Ref.Width) * 2 ** 14 / Wide (H.Width);
               Y_Scale : constant Wide := Wide (Ref.Height) * 2 ** 14 / Wide (H.Height);
               Base_X  : constant Wide := Shift64 (Wide (X) * X_Scale, 14);
               Base_Y  : constant Wide := Shift64 (Wide (Y) * Y_Scale, 14);
               Luma_X  : constant Wide := Wide (X) * 2 ** Sub_X;
               Luma_Y  : constant Wide := Wide (Y) * 2 ** Sub_Y;
               Frac_X  : constant Wide := Shift64 (16 * Luma_X * X_Scale, 14) mod 16;
               Frac_Y  : constant Wide := Shift64 (16 * Luma_Y * Y_Scale, 14) mod 16;
               D_X     : constant Wide := Shift64 (Wide (Clamped_Col) * X_Scale, 14) + Frac_X;
               D_Y     : constant Wide := Shift64 (Wide (Clamped_Row) * Y_Scale, 14) + Frac_Y;
               Step_X  : constant Integer := Integer (Shift64 (16 * X_Scale, 14));
               Step_Y  : constant Integer := Integer (Shift64 (16 * Y_Scale, 14));
               Start_X : constant Integer := Integer (Base_X * 16 + D_X);
               Start_Y : constant Integer := Integer (Base_Y * 16 + D_Y);

               --  Block inter prediction (section 8.5.2.4).
               RP           : Plane renames Ref.Planes (Plane_Id);
               Source       : Sample_Array renames Samples_Of (RP).all;
               Last_X       : constant Integer := (Ref.Width + Sub_X) / 2 ** Sub_X - 1;
               Last_Y       : constant Integer := (Ref.Height + Sub_Y) / 2 ** Sub_Y - 1;
               Inter_Height : constant Positive := ((BH - 1) * Step_Y + 15) / 16 + 8;
               Intermediate : array (0 .. 135, 0 .. 63) of Integer;
               Row_Base     : constant Integer := Shift (Start_Y, 4) - 3;

               --  An unscaled reference (steps of 16) gives every column the same horizontal phase and every row
               --  the same vertical phase, and consecutive source positions: the same arithmetic as below, with the
               --  phase fixed, only the rows the vertical pass reads, and copies where a phase is 0 (its filter
               --  is the single tap 128 at position 3).
               procedure Predict_Unscaled is
                  FX      : constant Natural := Start_X mod 16;
                  FY      : constant Natural := Start_Y mod 16;
                  X_First : constant Integer := Shift (Start_X, 4) - 3;
                  First_R : constant Natural := (if FY = 0 then 3 else 0);
                  Last_R  : constant Natural := (if FY = 0 then BH + 2 else BH + 6);
                  Inside  : constant Boolean := X_First >= 0 and then X_First + W - 1 + 7 <= Last_X;
                  Direct  : constant Boolean := not Compound;
               begin
                  if Direct and then FX = 0 and then FY = 0 and then Inside then
                     --  A whole-sample single prediction is the reference rows themselves.
                     for R in 0 .. BH - 1 loop
                        declare
                           Src_Row : constant Natural := Clip3 (0, Last_Y, Row_Base + 3 + R) * RP.Stride
                             + X_First + 3;
                           Dst_Row : constant Natural := (Y + R) * Pl.Stride + X;
                        begin
                           Target (Dst_Row .. Dst_Row + W - 1) := Source (Src_Row .. Src_Row + W - 1);
                        end;
                     end loop;
                     Stored := True;
                     return;
                  end if;
                  declare
                     Stride : constant := Filters.Stride;
                     --  The block with three samples before and four after it, in both directions.
                     Around, Across, Final : Window;

                     function Taps (Phase : Natural) return Filters.Tap_Set is (Filter_Taps (Filter, Phase));

                     procedure Store (From : Window; Start : Natural) is
                     begin
                        if Direct then
                           for R in 0 .. BH - 1 loop
                              declare
                                 To : constant Natural := (Y + R) * Pl.Stride + X;
                                 At_Row : constant Natural := Start + R * Stride;
                              begin
                                 Target (To .. To + W - 1) := From (At_Row .. At_Row + W - 1);
                              end;
                           end loop;
                           Stored := True;
                        else
                           for R in 0 .. BH - 1 loop
                              Preds (List) (R * Stride .. R * Stride + W - 1) :=
                                From (Start + R * Stride .. Start + R * Stride + W - 1);
                           end loop;
                        end if;
                     end Store;
                  begin
                     for R in First_R .. Last_R loop
                        declare
                           Src_Row : constant Natural := Clip3 (0, Last_Y, Row_Base + R) * RP.Stride;
                           To      : constant Natural := R * Stride;
                        begin
                           if Inside then
                              Around (To .. To + W + 6) := Source (Src_Row + X_First .. Src_Row + X_First + W + 6);
                           else
                              for Col in 0 .. W + 6 loop
                                 Around (To + Col) := Source (Src_Row + Clip3 (0, Last_X, X_First + Col));
                              end loop;
                           end if;
                        end;
                     end loop;
                     if FX = 0 and then FY = 0 then
                        Store (Around, 3 * Stride + 3);
                     elsif FY = 0 then
                        Interpolate (Around, 3 * Stride, 1, Taps (FX), H.Format.Depth, W, BH, Final);
                        Store (Final, 0);
                     elsif FX = 0 then
                        Interpolate (Around, 3, Stride, Taps (FY), H.Format.Depth, W, BH, Final);
                        Store (Final, 0);
                     else
                        Interpolate (Around, 0, 1, Taps (FX), H.Format.Depth, W, BH + 7, Across);
                        Interpolate (Across, 0, Stride, Taps (FY), H.Format.Depth, W, BH, Final);
                        Store (Final, 0);
                     end if;
                  end;
               end Predict_Unscaled;
            begin
               if Step_X = 16 and then Step_Y = 16 then
                  Predict_Unscaled;
                  goto Predicted;
               end if;
               for R in 0 .. Inter_Height - 1 loop
                  declare
                     Src_Row : constant Natural := Clip3 (0, Last_Y, Row_Base + R) * RP.Stride;
                  begin
                     for Col in 0 .. W - 1 loop
                        declare
                           Pos : constant Integer := Start_X + Step_X * Col;
                           F   : constant Natural := Pos mod 16;
                           X0  : constant Integer := Shift (Pos, 4) - 3;
                           Sum : Integer := 0;
                        begin
                           --  Phase 0 of every filter is the single tap 128 at position 3: the sample itself.
                           if F = 0 then
                              Intermediate (R, Col) := Integer (Source (Src_Row + Clip3 (0, Last_X, X0 + 3)));
                           elsif X0 >= 0 and then X0 + 7 <= Last_X then
                              --  The whole window lies inside the row: no clamping needed.
                              for T in 0 .. 7 loop
                                 Sum := Sum + Subpel_Filters (Filter, F, T) * Integer (Source (Src_Row + X0 + T));
                              end loop;
                              Intermediate (R, Col) := Integer (Clip_Pixel (Round2 (Sum, 7)));
                           else
                              for T in 0 .. 7 loop
                                 Sum := Sum + Subpel_Filters (Filter, F, T)
                                   * Integer (Source (Src_Row + Clip3 (0, Last_X, X0 + T)));
                              end loop;
                              Intermediate (R, Col) := Integer (Clip_Pixel (Round2 (Sum, 7)));
                           end if;
                        end;
                     end loop;
                  end;
               end loop;
               for R in 0 .. BH - 1 loop
                  declare
                     Pos : constant Integer := Start_Y mod 16 + Step_Y * R;
                     F   : constant Natural := Pos mod 16;
                     R0  : constant Natural := Pos / 16;
                  begin
                     for Col in 0 .. W - 1 loop
                        declare
                           Sum : Integer := 0;
                        begin
                           if F = 0 then
                              Preds (List) (R * Filters.Stride + Col) :=
                                Sample (Intermediate (R0 + 3, Col));
                           else
                              for T in 0 .. 7 loop
                                 Sum := Sum + Subpel_Filters (Filter, F, T) * Intermediate (R0 + T, Col);
                              end loop;
                              Preds (List) (R * Filters.Stride + Col) := Clip_Pixel (Round2 (Sum, 7));
                           end if;
                        end;
                     end loop;
                  end;
               end loop;
               <<Predicted>>
            end;
         end;
      end loop;
      if Stored then
         return;
      end if;
      declare
         Mean : Window;

         procedure Store (From : Window) is
         begin
            for R in 0 .. BH - 1 loop
               declare
                  To : constant Natural := (Y + R) * Pl.Stride + X;
               begin
                  Target (To .. To + W - 1) := From (R * Filters.Stride .. R * Filters.Stride + W - 1);
               end;
            end loop;
         end Store;
      begin
         if Compound then
            Average (Preds (0), Preds (1), W, BH, Mean);
            Store (Mean);
         else
            Store (Preds (0));
         end if;
      end;
   end Predict_Inter;

   ---------------------------------------------------------------------------------------------------------------
   --  Coefficient tokens (sections 6.4.24 to 6.4.26) and reconstruction (section 8.6.2).

   function Pareto (Node : Natural; Prob_Value : Prob) return Prob is
      X : constant Natural := (Prob_Value - 1) / 2;
   begin
      if Prob_Value mod 2 = 1 then
         return Pareto_Table (X, Node - 2);
      else
         return (Pareto_Table (X, Node - 2) + Pareto_Table (X + 1, Node - 2)) / 2;
      end if;
   end Pareto;

   function Scan_Position (Tx : Natural; C_Index : Natural) return Natural is
   begin
      case Tx is
         when Tx_4x4 =>
            case Tx_Type is
               when VP9_Transforms.ADST_DCT => return Row_Scan_4x4 (C_Index);
               when VP9_Transforms.DCT_ADST => return Col_Scan_4x4 (C_Index);
               when others => return Default_Scan_4x4 (C_Index);
            end case;
         when Tx_8x8 =>
            case Tx_Type is
               when VP9_Transforms.ADST_DCT => return Row_Scan_8x8 (C_Index);
               when VP9_Transforms.DCT_ADST => return Col_Scan_8x8 (C_Index);
               when others => return Default_Scan_8x8 (C_Index);
            end case;
         when Tx_16x16 =>
            case Tx_Type is
               when VP9_Transforms.ADST_DCT => return Row_Scan_16x16 (C_Index);
               when VP9_Transforms.DCT_ADST => return Col_Scan_16x16 (C_Index);
               when others => return Default_Scan_16x16 (C_Index);
            end case;
         when others =>
            return Default_Scan_32x32 (C_Index);
      end case;
   end Scan_Position;

   function Read_Tokens (Plane_Id : Plane_Index; Start_X, Start_Y : Natural; Tx : Natural; Block_Idx : Natural)
                         return Boolean
   is
      Seg_Eob   : constant Positive := 16 * 4 ** Tx;
      Plane_Ty  : constant Natural := (if Plane_Id > 0 then 1 else 0);
      Ref_Ty    : constant Natural := Bit (Is_Inter);
      N         : constant Positive := 4 * 2 ** Tx;
      Check_Eob : Boolean := True;
      Count     : Natural := 0;

      --  DCT_VAL_CATEGORY6, the token of the largest coefficients.
      Category_6 : constant := 10;
   begin
      --  get_scan: the transform type.
      if Plane_Id > 0 or else Tx = Tx_32x32 then
         Tx_Type := VP9_Transforms.DCT_DCT;
      elsif Tx = Tx_4x4 then
         Tx_Type :=
           (if H.Lossless or else Is_Inter then VP9_Transforms.DCT_DCT
            else VP9_Transforms.Transform_Type'Val
                   (Mode2txfm_Map (if MI_Size < Block_8x8 then Sub_Modes (Block_Idx) else Y_Mode)));
      else
         Tx_Type := VP9_Transforms.Transform_Type'Val (Mode2txfm_Map (Y_Mode));
      end if;

      --  Every position the scan does not reach is zero (section 6.4.24); the scan of a transform size is a
      --  permutation of 0 .. Seg_Eob - 1, and token contexts read Token_Cache, never Tokens, so zeroing the
      --  block first is the same as zeroing the positions after the last token.
      Tokens (0 .. Seg_Eob - 1) := [others => 0];
      Token_Rows := 1;
      while Count < Seg_Eob loop
         declare
            Pos  : constant Natural := Scan_Position (Tx, Count);
            Band : constant Natural := (if Tx = Tx_4x4 then Coefband_4x4 (Count) else Coefband_8x8plus (Count));
            Ctx  : Natural;
         begin
            if Count = 0 then
               declare
                  Max_X  : constant Natural := (2 * H.MI_Cols) / 2 ** Sub_X_Of (Plane_Id);
                  Max_Y  : constant Natural := (2 * H.MI_Rows) / 2 ** Sub_Y_Of (Plane_Id);
                  X4     : constant Natural := Start_X / 4;
                  Y4     : constant Natural := Start_Y / 4;
                  Above  : Natural := 0;
                  Left   : Natural := 0;
               begin
                  for I in 0 .. 2 ** Tx - 1 loop
                     if X4 + I < Max_X then
                        Above := Natural'Max (Above, Codec.Above_Nonzero (Plane_Id) (X4 + I));
                     end if;
                     if Y4 + I < Max_Y then
                        Left := Natural'Max (Left, Tile.Left_Nonzero (Plane_Id) (Y4 + I));
                     end if;
                  end loop;
                  Ctx := Above + Left;
               end;
            else
               declare
                  I       : constant Natural := Pos / N;
                  J       : constant Natural := Pos mod N;
                  Nb0, Nb1 : Natural;
               begin
                  if I > 0 and then J > 0 then
                     declare
                        A  : constant Natural := (I - 1) * N + J;
                        A2 : constant Natural := I * N + J - 1;
                     begin
                        case Tx_Type is
                           when VP9_Transforms.DCT_ADST => Nb0 := A; Nb1 := A;
                           when VP9_Transforms.ADST_DCT => Nb0 := A2; Nb1 := A2;
                           when others => Nb0 := A; Nb1 := A2;
                        end case;
                     end;
                  elsif I > 0 then
                     Nb0 := (I - 1) * N + J;
                     Nb1 := Nb0;
                  else
                     Nb0 := I * N + J - 1;
                     Nb1 := Nb0;
                  end if;
                  Ctx := (1 + Token_Cache (Nb0) + Token_Cache (Nb1)) / 2;
               end;
            end if;
            if Check_Eob then
               declare
                  More : constant Boolean := Read_Bool (D, P.Coef (Tx, Plane_Ty, Ref_Ty, Band, Ctx, 0));
               begin
                  C.More_Coefs (Tx, Plane_Ty, Ref_Ty, Band, Ctx, Bit (More)) :=
                    C.More_Coefs (Tx, Plane_Ty, Ref_Ty, Band, Ctx, Bit (More)) + 1;
                  exit when not More;
               end;
            end if;
            declare
               P1    : constant Prob := P.Coef (Tx, Plane_Ty, Ref_Ty, Band, Ctx, 1);
               P2    : constant Prob := P.Coef (Tx, Plane_Ty, Ref_Ty, Band, Ctx, 2);
               Node  : Integer := 0;
               Token : Natural;
            begin
               loop
                  declare
                     Index : constant Natural := Node / 2;
                     Q     : constant Prob :=
                       (case Index is when 0 => P1, when 1 => P2, when others => Pareto (Index, P2));
                  begin
                     Node := Token_Tree (Node + Read_Bit (D, Q));
                  end;
                  exit when Node <= 0;
               end loop;
               Token := -Node;
               C.Token (Tx, Plane_Ty, Ref_Ty, Band, Ctx, Natural'Min (2, Token)) :=
                 C.Token (Tx, Plane_Ty, Ref_Ty, Band, Ctx, Natural'Min (2, Token)) + 1;
               Token_Cache (Pos) := Energy_Class (Token);
               if Token = 0 then
                  Tokens (Pos) := 0;
                  Check_Eob := False;
               else
                  declare
                     Cat       : constant Natural := Extra_Bits (Token, 0);
                     Num_Extra : constant Natural := Extra_Bits (Token, 1);
                     Coef      : Integer := Extra_Bits (Token, 2);
                  begin
                     if Token = Category_6 then
                        for E in 0 .. H.Format.Depth - 9 loop
                           Coef := Coef + Read_Bit (D, 255) * 2 ** (5 + H.Format.Depth - E);
                        end loop;
                     end if;
                     for E in 0 .. Num_Extra - 1 loop
                        Coef := Coef + Read_Bit (D, Cat_Probs (Cat, E)) * 2 ** (Num_Extra - 1 - E);
                     end loop;
                     Tokens (Pos) := (if Read_Bool (D, 128) then -Coef else Coef);
                     Token_Rows := Natural'Max (Token_Rows, Pos / N + 1);
                  end;
                  Check_Eob := True;
               end if;
            end;
         end;
         Count := Count + 1;
      end loop;
      if Count > 0 then
         Eob_Total := Eob_Total + 1;
      end if;
      return Count > 0;
   end Read_Tokens;

   procedure Reconstruct (Plane_Id : Plane_Index; X, Y : Natural; Tx : Natural) is
      Pl       : Plane renames Cur.Planes (Plane_Id);
      Denom    : constant Positive := (if Tx = Tx_32x32 then 2 else 1);
      Log2     : constant VP9_Transforms.Log2_Size := 2 + Tx;
      N0       : constant Positive := 2 ** Log2;
      Q_Index  : Integer := H.Base_Q;
      Table    : constant Natural := (H.Format.Depth - 8) / 2;
      DC_Quant : Integer;
      AC_Quant : Integer;
      Block    : VP9_Transforms.Block (0 .. N0 * N0 - 1);
   begin
      if Seg_Feature_Active (Seg_Lvl_Alt_Q) then
         Q_Index := Codec.Feature_Data (Segment_Id, Seg_Lvl_Alt_Q);
         if not Codec.Seg_Abs then
            Q_Index := H.Base_Q + Q_Index;
         end if;
         Q_Index := Clip3 (0, 255, Q_Index);
      end if;
      if Plane_Id = 0 then
         DC_Quant := Dc_Qlookup (Table, Clip3 (0, 255, Q_Index + H.Delta_Y_DC));
         AC_Quant := Ac_Qlookup (Table, Clip3 (0, 255, Q_Index));
      else
         DC_Quant := Dc_Qlookup (Table, Clip3 (0, 255, Q_Index + H.Delta_UV_DC));
         AC_Quant := Ac_Qlookup (Table, Clip3 (0, 255, Q_Index + H.Delta_UV_AC));
      end if;
      --  Rows beyond Token_Rows hold no coefficient.
      Block (Token_Rows * N0 .. Block'Last) := [others => 0];
      for I in 0 .. Token_Rows * N0 - 1 loop
         Block (I) := (if Tokens (I) = 0 then 0 else Wide (Tokens (I)) * Wide (AC_Quant) / Wide (Denom));
      end loop;
      Block (0) := Wide (Tokens (0)) * Wide (DC_Quant) / Wide (Denom);
      Add_Inverse
        (Block, Log2, Tx_Type, H.Lossless, Token_Rows, Samples_Of (Pl).all, Y * Pl.Stride + X, Pl.Stride,
         H.Format.Depth);
   end Reconstruct;

   --  residual (section 6.4.21), with the prediction calls of section 7.4.15.
   procedure Residual is
      B_Size : constant Natural := Natural'Max (Block_8x8, MI_Size);
   begin
      for Plane_Id in Plane_Index loop
         declare
            Sub_X    : constant Natural := Sub_X_Of (Plane_Id);
            Sub_Y    : constant Natural := Sub_Y_Of (Plane_Id);
            Tx       : constant Natural :=
              (if Plane_Id = 0 then Tx_Size else Chroma_Tx_Size (MI_Size, Tx_Size, H.Format));
            Step     : constant Positive := 2 ** Tx;
            --  The block in this plane, in units of four samples (section 6.4.23; worked out rather than looked up,
            --  as some 4:2:2 and 4:4:0 blocks have a shape that is no block size).
            W4       : constant Positive := Num_4x4_Blocks_Wide_Lookup (B_Size) / 2 ** Sub_X;
            H4       : constant Positive := Num_4x4_Blocks_High_Lookup (B_Size) / 2 ** Sub_Y;
            Base_X   : constant Natural := (MI_Col * 8) / 2 ** Sub_X;
            Base_Y   : constant Natural := (MI_Row * 8) / 2 ** Sub_Y;
            Max_X    : constant Natural := (H.MI_Cols * 8) / 2 ** Sub_X;
            Max_Y    : constant Natural := (H.MI_Rows * 8) / 2 ** Sub_Y;
            Block    : Natural := 0;
            Y4       : Natural := 0;
            X4       : Natural;
         begin
            if Is_Inter then
               if MI_Size < Block_8x8 then
                  for Y in 0 .. H4 - 1 loop
                     for X in 0 .. W4 - 1 loop
                        Predict_Inter (Plane_Id, Base_X + 4 * X, Base_Y + 4 * Y, 4, 4, Y * W4 + X);
                     end loop;
                  end loop;
               else
                  Predict_Inter (Plane_Id, Base_X, Base_Y, W4 * 4, H4 * 4, 0);
               end if;
            end if;
            while Y4 < H4 loop
               X4 := 0;
               while X4 < W4 loop
                  declare
                     Start_X : constant Natural := Base_X + 4 * X4;
                     Start_Y : constant Natural := Base_Y + 4 * Y4;
                     Nonzero : Boolean := False;
                  begin
                     if Start_X < Max_X and then Start_Y < Max_Y then
                        if not Is_Inter then
                           Predict_Intra (Plane_Id, Start_X, Start_Y, Avail_L or else X4 > 0, Avail_U or else Y4 > 0,
                                          X4 + Step < W4, Tx, Block);
                        end if;
                        if not Skip then
                           Nonzero := Read_Tokens (Plane_Id, Start_X, Start_Y, Tx, Block);
                           --  Without a coefficient every residue is zero.
                           if Nonzero then
                              Reconstruct (Plane_Id, Start_X, Start_Y, Tx);
                           end if;
                        end if;
                     end if;
                     for I in 0 .. Step - 1 loop
                        Codec.Above_Nonzero (Plane_Id) (Start_X / 4 + I) := Bit (Nonzero);
                        Tile.Left_Nonzero (Plane_Id) (Start_Y / 4 + I) := Bit (Nonzero);
                     end loop;
                  end;
                  Block := Block + 1;
                  X4 := X4 + Step;
               end loop;
               Y4 := Y4 + Step;
            end loop;
         end;
      end loop;
   end Residual;

   ---------------------------------------------------------------------------------------------------------------
   --  Blocks and partitions (sections 6.4.3 and 6.4.4).

   procedure Decode_Block (Row, Col : Natural; Sub_Size : Natural) is
   begin
      MI_Row := Row;
      MI_Col := Col;
      MI_Size := Sub_Size;
      Avail_U := Row > 0;
      Avail_L := Col > MI_Col_Start;
      Block_MVs := [others => [others => (0, 0)]];
      if H.Is_Intra then
         Intra_Frame_Mode_Info;
      else
         Inter_Frame_Mode_Info;
      end if;
      Eob_Total := 0;
      Residual;
      if Is_Inter and then Sub_Size >= Block_8x8 and then Eob_Total = 0 then
         Skip := True;
      end if;
      for Y in 0 .. Num_8x8_Blocks_High_Lookup (Sub_Size) - 1 loop
         for X in 0 .. Num_8x8_Blocks_Wide_Lookup (Sub_Size) - 1 loop
            declare
               M : Mode_Info renames Grid (Row + Y, Col + X);
            begin
               M.Skip := Skip;
               M.Tx_Size := Tx_Size;
               M.MI_Size := MI_Size;
               M.Y_Mode := Y_Mode;
               M.Segment := Segment_Id;
               M.Refs := Ref_Frame;
               if Is_Inter then
                  M.Filter := Filter;
                  M.Sub_MVs := Block_MVs;
               else
                  M.Sub_Modes := Sub_Modes;
               end if;
            end;
         end loop;
      end loop;
   end Decode_Block;

   procedure Decode_Partition (Row, Col : Natural; B_Size : Natural) is
      Num8      : constant Positive := Num_8x8_Blocks_Wide_Lookup (B_Size);
      Half      : constant Natural := Num8 / 2;
      Has_Rows  : constant Boolean := Row + Half < H.MI_Rows;
      Has_Cols  : constant Boolean := Col + Half < H.MI_Cols;
      Partition : Natural;
      Sub_Size  : Natural;
   begin
      if Row >= H.MI_Rows or else Col >= H.MI_Cols then
         return;
      end if;
      declare
         BSL     : constant Natural := Mi_Width_Log2_Lookup (B_Size);
         Offset  : constant Natural := Mi_Width_Log2_Lookup (Block_64x64) - BSL;
         Above   : Boolean := False;
         Left    : Boolean := False;
         Ctx     : Natural;
         Probs   : Prob_List (0 .. 2);
      begin
         for I in 0 .. Num8 - 1 loop
            Above := Above or else (Codec.Above_Part (Col + I) / 2 ** Offset) mod 2 = 1;
            Left := Left or else (Tile.Left_Part (Row + I) / 2 ** Offset) mod 2 = 1;
         end loop;
         Ctx := BSL * 4 + 2 * Bit (Left) + Bit (Above);
         for J in 0 .. 2 loop
            Probs (J) := (if H.Is_Intra then Kf_Partition_Probs (Ctx, J) else P.Partition (Ctx, J));
         end loop;
         if Has_Rows and then Has_Cols then
            Partition := Read_Tree (D, Partition_Tree, Probs);
         elsif Has_Cols then
            Partition := Read_Tree (D, Cols_Partition_Tree, Probs (1 .. 1));
         elsif Has_Rows then
            Partition := Read_Tree (D, Rows_Partition_Tree, Probs (2 .. 2));
         else
            Partition := 3;
         end if;
         C.Partition (Ctx, Partition) := C.Partition (Ctx, Partition) + 1;
      end;
      Sub_Size := Subsize_Lookup (Partition, B_Size);
      if Sub_Size < Block_8x8 or else Partition = 0 then
         Decode_Block (Row, Col, Sub_Size);
      elsif Partition = 1 then
         Decode_Block (Row, Col, Sub_Size);
         if Has_Rows then
            Decode_Block (Row + Half, Col, Sub_Size);
         end if;
      elsif Partition = 2 then
         Decode_Block (Row, Col, Sub_Size);
         if Has_Cols then
            Decode_Block (Row, Col + Half, Sub_Size);
         end if;
      else
         Decode_Partition (Row, Col, Sub_Size);
         Decode_Partition (Row, Col + Half, Sub_Size);
         Decode_Partition (Row + Half, Col, Sub_Size);
         Decode_Partition (Row + Half, Col + Half, Sub_Size);
      end if;
      if B_Size = Block_8x8 or else Partition /= 3 then
         for I in 0 .. Num8 - 1 loop
            Codec.Above_Part (Col + I) := 15 / 2 ** B_Width_Log2_Lookup (Sub_Size);
            Tile.Left_Part (Row + I) := 15 / 2 ** B_Height_Log2_Lookup (Sub_Size);
         end loop;
      end if;
   end Decode_Partition;

begin
   pragma Assert
     ((for all Kind in Subpel_Filters'Range (1) =>
         (for all T in Subpel_Filters'Range (3) => Subpel_Filters (Kind, 0, T) = (if T = 3 then 128 else 0))),
      "phase 0 of every interpolation filter copies the sample");
   Result := (Failed => False, Length => 0, Detail => [others => ' ']);
   if not Init_Bool (D, Data, First, Size) then
      Bad ("tile is empty or has a set marker bit");
   end if;
   declare
      Row : Natural := Area.Row_Start;
      Col : Natural;
   begin
      while Row < Area.Row_End loop
         for Pl in Plane_Index loop
            Tile.Left_Nonzero (Pl).all := [others => 0];
         end loop;
         Tile.Left_Part.all := [others => 0];
         Tile.Left_Seg_Pred.all := [others => 0];
         Col := MI_Col_Start;
         while Col < MI_Col_End loop
            Decode_Partition (Row, Col, Block_64x64);
            Col := Col + 8;
         end loop;
         Row := Row + 8;
         Row_Done (Row / 8);
      end loop;
   end;
exception
   when Bitstream_Error =>
      Result := (Failed => True, Length => Error_Length, Detail => Error_Detail);
end Decode_Tile_Of;

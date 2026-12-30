with Videolib.Internal.Codecs.VP9.Shared;

package body Videolib.Internal.Codecs.VP9.Adaptation is

   use VP9.Shared;

   type Count_List is array (Natural range <>) of Natural_64;

   ---------------------------------------------------------------------------------------------------------------
   --  Probability adaptation (section 8.4).

   Count_Sat         : constant := 20;
   Max_Update_Factor : constant := 128;

   function Merge_Prob (Pre : Prob; Ct0, Ct1 : Natural_64; Saturation, Max_Update : Natural) return Prob is
      Den    : constant Natural_64 := Ct0 + Ct1;
      P      : constant Natural_64 :=
        (if Den = 0 then 128 else Natural_64'Max (1, Natural_64'Min (255, (Ct0 * 256 + Den / 2) / Den)));
      Count  : constant Natural_64 := Natural_64'Min (Den, Natural_64 (Saturation));
      Factor : constant Natural_64 := Natural_64 (Max_Update) * Count / Natural_64 (Saturation);
   begin
      return Prob ((Natural_64 (Pre) * (256 - Factor) + P * Factor + 128) / 256);
   end Merge_Prob;

   function Merge_Probs
     (T : Tree; I : Natural; Probs : in out Prob_List; Counts : Count_List; Saturation, Max_Update : Natural)
      return Natural_64
   is
      Left_Node  : constant Integer := T (I);
      Left       : constant Natural_64 :=
        (if Left_Node <= 0 then Counts (Counts'First - Left_Node)
         else Merge_Probs (T, Left_Node, Probs, Counts, Saturation, Max_Update));
      Right_Node : constant Integer := T (I + 1);
      Right      : constant Natural_64 :=
        (if Right_Node <= 0 then Counts (Counts'First - Right_Node)
         else Merge_Probs (T, Right_Node, Probs, Counts, Saturation, Max_Update));
   begin
      Probs (Probs'First + I / 2) :=
        Merge_Prob (Probs (Probs'First + I / 2), Left, Right, Saturation, Max_Update);
      return Left + Right;
   end Merge_Probs;

   procedure Adapt_Probs (T : Tree; Probs : in out Prob_List; Counts : Count_List) is
      Total : constant Natural_64 := Merge_Probs (T, 0, Probs, Counts, Count_Sat, Max_Update_Factor)
      with Unreferenced;
   begin
      null;
   end Adapt_Probs;

   function Adapt_Prob (P : Prob; Ct0, Ct1 : Natural_64) return Prob is
     (Merge_Prob (P, Ct0, Ct1, Count_Sat, Max_Update_Factor));

   procedure Setup_Past_Independence (Codec : in out VP9_Decoder) is
   begin
      Codec.Feature_On := [others => [others => False]];
      Codec.Feature_Data := [others => [others => 0]];
      Codec.Seg_Abs := False;
      if Codec.Prev_Segments /= null then
         Codec.Prev_Segments.all := [others => [others => 0]];
      end if;
      Codec.Delta_Enabled := True;
      Codec.Ref_Delta := [1, 0, -1, -1];
      Codec.Mode_Delta := [0, 0];
      Codec.Probs := (others => <>);
   end Setup_Past_Independence;

   ---------------------------------------------------------------------------------------------------------------
   --  Frame contexts (section 7.1.2).

   procedure Load_Probs (Codec : in out VP9_Decoder; Index : Natural) is
      Tx   : constant Default_Tx_Probs_Table := Codec.Probs.Tx;
      Skip : constant Default_Skip_Prob_Table := Codec.Probs.Skip;
   begin
      Codec.Probs := Codec.Saved (Index);
      Codec.Probs.Tx := Tx;
      Codec.Probs.Skip := Skip;
   end Load_Probs;

   procedure Load_Probs2 (Codec : in out VP9_Decoder; Index : Natural) is
   begin
      Codec.Probs.Tx := Codec.Saved (Index).Tx;
      Codec.Probs.Skip := Codec.Saved (Index).Skip;
   end Load_Probs2;

   --  adapt_coef_probs (section 8.4.3).
   procedure Adapt_Coef_Probs (Codec : in out VP9_Decoder) is
      H      : Frame_Header renames Codec.Header;
      Factor : constant Natural := (if not H.Is_Intra and then H.Last_Was_Key then 128 else 112);
   begin
      for T in 0 .. 3 loop
         for I in 0 .. 1 loop
            for J in 0 .. 1 loop
               for K in 0 .. 5 loop
                  for L in 0 .. (if K = 0 then 2 else 5) loop
                     declare
                        Probs  : Prob_List (0 .. 2);
                        Tokens : Count_List (0 .. 2);
                        More   : Count_List (0 .. 1);
                        Total  : Natural_64 with Unreferenced;
                     begin
                        for M in 0 .. 2 loop
                           Probs (M) := Codec.Probs.Coef (T, I, J, K, L, M);
                           Tokens (M) := Codec.Counts.Token (T, I, J, K, L, M);
                        end loop;
                        More := [Codec.Counts.More_Coefs (T, I, J, K, L, 0),
                                 Codec.Counts.More_Coefs (T, I, J, K, L, 1)];
                        Total := Merge_Probs (Small_Token_Tree, 2, Probs, Tokens, 24, Factor);
                        Total := Merge_Probs (Binary_Tree, 0, Probs, More, 24, Factor);
                        for M in 0 .. 2 loop
                           Codec.Probs.Coef (T, I, J, K, L, M) := Probs (M);
                        end loop;
                     end;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
   end Adapt_Coef_Probs;

   --  adapt_noncoef_probs (section 8.4.4).
   procedure Adapt_Noncoef_Probs (Codec : in out VP9_Decoder) is
      H : Frame_Header renames Codec.Header;
      P : Prob_Context renames Codec.Probs;
      C : Symbol_Counts renames Codec.Counts;
   begin
      for I in P.Is_Inter'Range loop
         P.Is_Inter (I) := Adapt_Prob (P.Is_Inter (I), C.Is_Inter (I, 0), C.Is_Inter (I, 1));
      end loop;
      for I in P.Comp_Mode'Range loop
         P.Comp_Mode (I) := Adapt_Prob (P.Comp_Mode (I), C.Comp_Mode (I, 0), C.Comp_Mode (I, 1));
      end loop;
      for I in P.Comp_Ref'Range loop
         P.Comp_Ref (I) := Adapt_Prob (P.Comp_Ref (I), C.Comp_Ref (I, 0), C.Comp_Ref (I, 1));
      end loop;
      for I in P.Single_Ref'Range (1) loop
         for J in 0 .. 1 loop
            P.Single_Ref (I, J) := Adapt_Prob (P.Single_Ref (I, J), C.Single_Ref (I, J, 0), C.Single_Ref (I, J, 1));
         end loop;
      end loop;
      for I in P.Inter_Mode'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 2) := [P.Inter_Mode (I, 0), P.Inter_Mode (I, 1), P.Inter_Mode (I, 2)];
            Counts : constant Count_List (0 .. 3) :=
              [C.Inter_Mode (I, 0), C.Inter_Mode (I, 1), C.Inter_Mode (I, 2), C.Inter_Mode (I, 3)];
         begin
            Adapt_Probs (Inter_Mode_Tree, Probs, Counts);
            for J in 0 .. 2 loop
               P.Inter_Mode (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.Y_Mode'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 8);
            Counts : Count_List (0 .. 9);
         begin
            for J in 0 .. 8 loop
               Probs (J) := P.Y_Mode (I, J);
            end loop;
            for J in 0 .. 9 loop
               Counts (J) := C.Intra_Mode (I, J);
            end loop;
            Adapt_Probs (Intra_Mode_Tree, Probs, Counts);
            for J in 0 .. 8 loop
               P.Y_Mode (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.UV_Mode'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 8);
            Counts : Count_List (0 .. 9);
         begin
            for J in 0 .. 8 loop
               Probs (J) := P.UV_Mode (I, J);
            end loop;
            for J in 0 .. 9 loop
               Counts (J) := C.UV_Mode (I, J);
            end loop;
            Adapt_Probs (Intra_Mode_Tree, Probs, Counts);
            for J in 0 .. 8 loop
               P.UV_Mode (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.Partition'Range (1) loop
         declare
            Probs  : Prob_List (0 .. 2) := [P.Partition (I, 0), P.Partition (I, 1), P.Partition (I, 2)];
            Counts : constant Count_List (0 .. 3) :=
              [C.Partition (I, 0), C.Partition (I, 1), C.Partition (I, 2), C.Partition (I, 3)];
         begin
            Adapt_Probs (Partition_Tree, Probs, Counts);
            for J in 0 .. 2 loop
               P.Partition (I, J) := Probs (J);
            end loop;
         end;
      end loop;
      for I in P.Skip'Range loop
         P.Skip (I) := Adapt_Prob (P.Skip (I), C.Skip (I, 0), C.Skip (I, 1));
      end loop;
      if H.Interp_Filter = Switchable then
         for I in P.Interp_Filter'Range (1) loop
            declare
               Probs  : Prob_List (0 .. 1) := [P.Interp_Filter (I, 0), P.Interp_Filter (I, 1)];
               Counts : constant Count_List (0 .. 2) :=
                 [C.Interp_Filter (I, 0), C.Interp_Filter (I, 1), C.Interp_Filter (I, 2)];
            begin
               Adapt_Probs (Interp_Filter_Tree, Probs, Counts);
               P.Interp_Filter (I, 0) := Probs (0);
               P.Interp_Filter (I, 1) := Probs (1);
            end;
         end loop;
      end if;
      if H.Tx_Mode = Tx_Mode_Select then
         for I in 0 .. 1 loop
            declare
               P8  : Prob_List (0 .. 0) := [P.Tx (1, I, 0)];
               P16 : Prob_List (0 .. 1) := [P.Tx (2, I, 0), P.Tx (2, I, 1)];
               P32 : Prob_List (0 .. 2) := [P.Tx (3, I, 0), P.Tx (3, I, 1), P.Tx (3, I, 2)];
            begin
               Adapt_Probs (Tx_Size_8_Tree, P8, [C.Tx_Size (1, I, 0), C.Tx_Size (1, I, 1)]);
               Adapt_Probs (Tx_Size_16_Tree, P16, [C.Tx_Size (2, I, 0), C.Tx_Size (2, I, 1), C.Tx_Size (2, I, 2)]);
               Adapt_Probs (Tx_Size_32_Tree, P32,
                            [C.Tx_Size (3, I, 0), C.Tx_Size (3, I, 1), C.Tx_Size (3, I, 2), C.Tx_Size (3, I, 3)]);
               P.Tx (1, I, 0) := P8 (0);
               P.Tx (2, I, 0) := P16 (0);
               P.Tx (2, I, 1) := P16 (1);
               for J in 0 .. 2 loop
                  P.Tx (3, I, J) := P32 (J);
               end loop;
            end;
         end loop;
      end if;
      declare
         Probs : Prob_List (0 .. 2) := [P.MV_Joint (0), P.MV_Joint (1), P.MV_Joint (2)];
      begin
         Adapt_Probs (MV_Joint_Tree, Probs, [C.MV_Joint (0), C.MV_Joint (1), C.MV_Joint (2), C.MV_Joint (3)]);
         for J in 0 .. 2 loop
            P.MV_Joint (J) := Probs (J);
         end loop;
      end;
      for I in 0 .. 1 loop
         P.MV_Sign (I) := Adapt_Prob (P.MV_Sign (I), C.MV_Sign (I, 0), C.MV_Sign (I, 1));
         declare
            Probs  : Prob_List (0 .. 9);
            Counts : Count_List (0 .. 10);
         begin
            for J in 0 .. 9 loop
               Probs (J) := P.MV_Class (I, J);
            end loop;
            for J in 0 .. 10 loop
               Counts (J) := C.MV_Class (I, J);
            end loop;
            Adapt_Probs (MV_Class_Tree, Probs, Counts);
            for J in 0 .. 9 loop
               P.MV_Class (I, J) := Probs (J);
            end loop;
         end;
         P.MV_Class0_Bit (I) := Adapt_Prob (P.MV_Class0_Bit (I), C.MV_Class0_Bit (I, 0), C.MV_Class0_Bit (I, 1));
         for J in 0 .. 9 loop
            P.MV_Bits (I, J) := Adapt_Prob (P.MV_Bits (I, J), C.MV_Bits (I, J, 0), C.MV_Bits (I, J, 1));
         end loop;
         for J in 0 .. 1 loop
            declare
               Probs : Prob_List (0 .. 2) := [P.MV_Class0_Fr (I, J, 0), P.MV_Class0_Fr (I, J, 1),
                                              P.MV_Class0_Fr (I, J, 2)];
            begin
               Adapt_Probs (MV_Fr_Tree, Probs, [C.MV_Class0_Fr (I, J, 0), C.MV_Class0_Fr (I, J, 1),
                                                C.MV_Class0_Fr (I, J, 2), C.MV_Class0_Fr (I, J, 3)]);
               for K in 0 .. 2 loop
                  P.MV_Class0_Fr (I, J, K) := Probs (K);
               end loop;
            end;
         end loop;
         declare
            Probs : Prob_List (0 .. 2) := [P.MV_Fr (I, 0), P.MV_Fr (I, 1), P.MV_Fr (I, 2)];
         begin
            Adapt_Probs (MV_Fr_Tree, Probs, [C.MV_Fr (I, 0), C.MV_Fr (I, 1), C.MV_Fr (I, 2), C.MV_Fr (I, 3)]);
            for K in 0 .. 2 loop
               P.MV_Fr (I, K) := Probs (K);
            end loop;
         end;
         if H.Allow_HP then
            P.MV_Class0_Hp (I) := Adapt_Prob (P.MV_Class0_Hp (I), C.MV_Class0_Hp (I, 0), C.MV_Class0_Hp (I, 1));
            P.MV_Hp (I) := Adapt_Prob (P.MV_Hp (I), C.MV_Hp (I, 0), C.MV_Hp (I, 1));
         end if;
      end loop;
   end Adapt_Noncoef_Probs;

   procedure Add_Counts (Into : in out Symbol_Counts; From : Symbol_Counts) is
   begin
      for I in Into.Intra_Mode'Range (1) loop
         for J in Into.Intra_Mode'Range (2) loop
            Into.Intra_Mode (I, J) := Into.Intra_Mode (I, J) + From.Intra_Mode (I, J);
         end loop;
      end loop;
      for I in Into.UV_Mode'Range (1) loop
         for J in Into.UV_Mode'Range (2) loop
            Into.UV_Mode (I, J) := Into.UV_Mode (I, J) + From.UV_Mode (I, J);
         end loop;
      end loop;
      for I in Into.Partition'Range (1) loop
         for J in Into.Partition'Range (2) loop
            Into.Partition (I, J) := Into.Partition (I, J) + From.Partition (I, J);
         end loop;
      end loop;
      for I in Into.Interp_Filter'Range (1) loop
         for J in Into.Interp_Filter'Range (2) loop
            Into.Interp_Filter (I, J) := Into.Interp_Filter (I, J) + From.Interp_Filter (I, J);
         end loop;
      end loop;
      for I in Into.Inter_Mode'Range (1) loop
         for J in Into.Inter_Mode'Range (2) loop
            Into.Inter_Mode (I, J) := Into.Inter_Mode (I, J) + From.Inter_Mode (I, J);
         end loop;
      end loop;
      for I in Into.Tx_Size'Range (1) loop
         for J in Into.Tx_Size'Range (2) loop
            for K in Into.Tx_Size'Range (3) loop
               Into.Tx_Size (I, J, K) := Into.Tx_Size (I, J, K) + From.Tx_Size (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.Is_Inter'Range (1) loop
         for J in Into.Is_Inter'Range (2) loop
            Into.Is_Inter (I, J) := Into.Is_Inter (I, J) + From.Is_Inter (I, J);
         end loop;
      end loop;
      for I in Into.Comp_Mode'Range (1) loop
         for J in Into.Comp_Mode'Range (2) loop
            Into.Comp_Mode (I, J) := Into.Comp_Mode (I, J) + From.Comp_Mode (I, J);
         end loop;
      end loop;
      for I in Into.Single_Ref'Range (1) loop
         for J in Into.Single_Ref'Range (2) loop
            for K in Into.Single_Ref'Range (3) loop
               Into.Single_Ref (I, J, K) := Into.Single_Ref (I, J, K) + From.Single_Ref (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.Comp_Ref'Range (1) loop
         for J in Into.Comp_Ref'Range (2) loop
            Into.Comp_Ref (I, J) := Into.Comp_Ref (I, J) + From.Comp_Ref (I, J);
         end loop;
      end loop;
      for I in Into.Skip'Range (1) loop
         for J in Into.Skip'Range (2) loop
            Into.Skip (I, J) := Into.Skip (I, J) + From.Skip (I, J);
         end loop;
      end loop;
      for I in Into.MV_Joint'Range loop
         Into.MV_Joint (I) := Into.MV_Joint (I) + From.MV_Joint (I);
      end loop;
      for I in Into.MV_Sign'Range (1) loop
         for J in Into.MV_Sign'Range (2) loop
            Into.MV_Sign (I, J) := Into.MV_Sign (I, J) + From.MV_Sign (I, J);
         end loop;
      end loop;
      for I in Into.MV_Class'Range (1) loop
         for J in Into.MV_Class'Range (2) loop
            Into.MV_Class (I, J) := Into.MV_Class (I, J) + From.MV_Class (I, J);
         end loop;
      end loop;
      for I in Into.MV_Class0_Bit'Range (1) loop
         for J in Into.MV_Class0_Bit'Range (2) loop
            Into.MV_Class0_Bit (I, J) := Into.MV_Class0_Bit (I, J) + From.MV_Class0_Bit (I, J);
         end loop;
      end loop;
      for I in Into.MV_Class0_Fr'Range (1) loop
         for J in Into.MV_Class0_Fr'Range (2) loop
            for K in Into.MV_Class0_Fr'Range (3) loop
               Into.MV_Class0_Fr (I, J, K) := Into.MV_Class0_Fr (I, J, K) + From.MV_Class0_Fr (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.MV_Class0_Hp'Range (1) loop
         for J in Into.MV_Class0_Hp'Range (2) loop
            Into.MV_Class0_Hp (I, J) := Into.MV_Class0_Hp (I, J) + From.MV_Class0_Hp (I, J);
         end loop;
      end loop;
      for I in Into.MV_Bits'Range (1) loop
         for J in Into.MV_Bits'Range (2) loop
            for K in Into.MV_Bits'Range (3) loop
               Into.MV_Bits (I, J, K) := Into.MV_Bits (I, J, K) + From.MV_Bits (I, J, K);
            end loop;
         end loop;
      end loop;
      for I in Into.MV_Fr'Range (1) loop
         for J in Into.MV_Fr'Range (2) loop
            Into.MV_Fr (I, J) := Into.MV_Fr (I, J) + From.MV_Fr (I, J);
         end loop;
      end loop;
      for I in Into.MV_Hp'Range (1) loop
         for J in Into.MV_Hp'Range (2) loop
            Into.MV_Hp (I, J) := Into.MV_Hp (I, J) + From.MV_Hp (I, J);
         end loop;
      end loop;
      for I in Into.Token'Range (1) loop
         for J in Into.Token'Range (2) loop
            for K in Into.Token'Range (3) loop
               for L in Into.Token'Range (4) loop
                  for M in Into.Token'Range (5) loop
                     for N in Into.Token'Range (6) loop
                        Into.Token (I, J, K, L, M, N) := Into.Token (I, J, K, L, M, N) + From.Token (I, J, K, L, M, N);
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
      for I in Into.More_Coefs'Range (1) loop
         for J in Into.More_Coefs'Range (2) loop
            for K in Into.More_Coefs'Range (3) loop
               for L in Into.More_Coefs'Range (4) loop
                  for M in Into.More_Coefs'Range (5) loop
                     for N in Into.More_Coefs'Range (6) loop
                        Into.More_Coefs (I, J, K, L, M, N) :=
                          Into.More_Coefs (I, J, K, L, M, N) + From.More_Coefs (I, J, K, L, M, N);
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
      end loop;
   end Add_Counts;

end Videolib.Internal.Codecs.VP9.Adaptation;

with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.VP8_Probabilities;

package body Videolib_Fixtures.VP8 is

   use Interfaces;
   use type Ada.Streams.Stream_Element;
   package Tables renames Videolib_Fixtures.VP8_Probabilities;

   ------------------------------------------------------------------------------------------------------------
   --  The boolean encoder of RFC 6386 section 7.3.

   type Encoder is record
      Output    : Builder;
      Span      : Unsigned_32 := 255;
      Bottom    : Unsigned_32 := 0;
      Bit_Count : Integer := 24;
   end record;

   --  Propagate a carry into the bytes already written.
   procedure Add_One (E : in out Encoder) is
      I : Natural := Length (E.Output);
   begin
      loop
         I := I - 1;
         if E.Output.Data (I) = 255 then
            E.Output.Data (I) := 0;
         else
            E.Output.Data (I) := E.Output.Data (I) + 1;
            exit;
         end if;
      end loop;
   end Add_One;

   procedure Put (E : in out Encoder; Probability : Natural; Value : Boolean) is
      Split : constant Unsigned_32 := 1 + Shift_Right ((E.Span - 1) * Unsigned_32 (Probability), 8);
   begin
      if Value then
         E.Bottom := E.Bottom + Split;
         E.Span := E.Span - Split;
      else
         E.Span := Split;
      end if;
      while E.Span < 128 loop
         E.Span := Shift_Left (E.Span, 1);
         if (E.Bottom and 16#8000_0000#) /= 0 then
            Add_One (E);
         end if;
         E.Bottom := Shift_Left (E.Bottom, 1);
         E.Bit_Count := E.Bit_Count - 1;
         if E.Bit_Count = 0 then
            E.Output.U8 (Natural (Shift_Right (E.Bottom, 24)));
            E.Bottom := E.Bottom and 16#FF_FFFF#;
            E.Bit_Count := 8;
         end if;
      end loop;
   end Put;

   procedure Flush (E : in out Encoder) is
      C : Integer := E.Bit_Count;
      V : Unsigned_32 := E.Bottom;
   begin
      if (V and Shift_Left (Unsigned_32'(1), 32 - C)) /= 0 then
         Add_One (E);
      end if;
      V := Shift_Left (V, C mod 8);
      C := C / 8;
      for I in 1 .. C loop
         V := Shift_Left (V, 8);
      end loop;
      for I in 1 .. 4 loop
         E.Output.U8 (Natural (Shift_Right (V, 24)));
         V := Shift_Left (V, 8);
      end loop;
   end Flush;

   --  An unsigned literal, most significant bit first (read_literal).
   procedure Literal (E : in out Encoder; Value : Natural; Bits : Natural) is
   begin
      for B in reverse 0 .. Bits - 1 loop
         Put (E, 128, (Value / 2 ** B) mod 2 = 1);
      end loop;
   end Literal;

   procedure Flag (E : in out Encoder; Value : Boolean) is
   begin
      Put (E, 128, Value);
   end Flag;

   ------------------------------------------------------------------------------------------------------------
   --  The sequences.

   type Reference is (Last, Golden, Altref);

   type Plan is record
      Key             : Boolean := False;
      Show            : Boolean := True;
      Refresh_Golden  : Boolean := False;
      Refresh_Altref  : Boolean := False;
      Copy_Golden     : Natural := 0;
      Copy_Altref     : Natural := 0;
      Sign_Golden     : Boolean := False;
      Refresh_Entropy : Boolean := True;
      Refresh_Last    : Boolean := True;
      Update_Probs    : Natural := 0;
      Log2_Parts      : Natural := 0;
   end record;

   function Plan_Of (Kind : Sequence_Kind; Index : Packet_Index) return Plan is
   begin
      if Index mod 6 = 0 then
         return (Key => True, others => <>);
      end if;
      case Kind is
         when Plain =>
            return (Refresh_Last => Index mod 3 /= 2, others => <>);
         when References =>
            return
              (case Index is
                  when 2      => (Show => False, Refresh_Altref => True, Refresh_Last => False, others => <>),
                  when 3      => (Copy_Golden => 1, others => <>),
                  when 4      => (Copy_Altref => 2, others => <>),
                  when 5      => (Refresh_Golden => True, Sign_Golden => True, others => <>),
                  when 7      => (Update_Probs => 1, Log2_Parts => 1, others => <>),
                  when 8      => (Log2_Parts => 2, others => <>),
                  when 9      => (Refresh_Last => False, others => <>),
                  when 10     => (Update_Probs => 2, Refresh_Entropy => False, others => <>),
                  when others => (others => <>));
      end case;
   end Plan_Of;

   function Reference_Of (Kind : Sequence_Kind; Index : Packet_Index; Column : Natural) return Reference is
     (if Kind = Plain then Last
      else (case Index is
               when 3      => (case Column mod 3 is when 0 => Altref, when 1 => Golden, when others => Last),
               when 4      => (if Column mod 2 = 0 then Golden else Altref),
               when 5      => Altref,
               when others => Last));

   --  The per-pixel change of a macroblock; the Y2 DC coefficient is 8 times this.
   function Change (Index : Packet_Index; Row, Column : Natural) return Integer is
     (((Row * 7 + Column * 13 + Index * 5) mod 41) - 20);

   function Is_Key (Kind : Sequence_Kind; Index : Packet_Index) return Boolean is (Plan_Of (Kind, Index).Key);

   function Is_Shown (Kind : Sequence_Kind; Index : Packet_Index) return Boolean is (Plan_Of (Kind, Index).Show);

   function Is_Discardable (Kind : Sequence_Kind; Index : Packet_Index) return Boolean is
      P : constant Plan := Plan_Of (Kind, Index);
   begin
      return not (P.Key or else P.Refresh_Last or else P.Refresh_Golden or else P.Refresh_Altref
                  or else P.Copy_Golden /= 0 or else P.Copy_Altref /= 0);
   end Is_Discardable;

   --  The probabilities a packet's coefficient update writes (Update_Probs selects the set).
   function Updated (Set : Natural; I, J, K, L : Natural) return Natural is
   begin
      if (I = 1 and then J = 0 and then L <= 2)
        or else (I = 1 and then J = 1 and then K = 2 and then L = 0)
        or else (I = 0 and then J = 1 and then K = 0 and then L = 0)
        or else (I = 2 and then J = 0 and then K = 0 and then L = 0)
      then
         return 1 + (Set * 61 + K * 29 + L * 37 + I * 11) mod 255;
      end if;
      return 0;
   end Updated;

   --  RFC 6386 section 17.2: the probabilities that a motion vector probability is updated.
   type MV_Update_Table is array (0 .. 1, 0 .. 18) of Natural;
   MV_Update_Probs : constant MV_Update_Table :=
     [[237, 246, 253, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 250, 250, 252, 254, 254],
      [231, 243, 245, 253, 254, 254, 254, 254, 254, 254, 254, 254, 254, 254, 251, 251, 254, 254, 254]];

   --  RFC 6386 section 16.3: vp8_mode_contexts[count][0], the probability of ZEROMV.
   Zero_MV_Probs : constant array (0 .. 5) of Natural := [7, 14, 135, 60, 159, 234];

   Prob_Skip   : constant := 120;
   Prob_Intra  : constant := 40;
   Prob_Last   : constant := 150;
   Prob_Golden : constant := 100;

   --  Coefficient category extra-bit probabilities (RFC 6386 section 13.2).
   type Prob_List is array (Positive range <>) of Natural;
   Cat_1 : constant Prob_List := [1 => 159];
   Cat_2 : constant Prob_List := [165, 145];
   Cat_3 : constant Prob_List := [173, 148, 140];
   Cat_4 : constant Prob_List := [176, 155, 140, 135];
   Cat_5 : constant Prob_List := [180, 157, 141, 134, 130];
   Cat_6 : constant Prob_List := [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129];

   Max_MB : constant := Max_Side / 16;

   subtype MB_Grid is Luma_Grid (0 .. Max_MB - 1, 0 .. Max_MB - 1);

   type Reference_Set is array (Reference) of MB_Grid;

   --  Write packets 0 .. Upto; Bytes receives the last one and Picture its decoded luma.
   procedure Run
     (Kind     : Sequence_Kind;
      Width    : Positive;
      Height   : Positive;
      Upto     : Packet_Index;
      Version  : Natural;
      Bytes    : out Builder;
      Picture  : out MB_Grid)
   is
      Cols  : constant Positive := (Width + 15) / 16;
      Rows  : constant Positive := (Height + 15) / 16;
      Refs  : Reference_Set := [others => [others => [others => 128]]];
      Probs : Tables.Prob_Table := Tables.Default_Coeff_Probs;
   begin
      Picture := [others => [others => 128]];
      for Index in 0 .. Upto loop
         declare
            P        : constant Plan := Plan_Of (Kind, Index);
            Saved    : constant Tables.Prob_Table := Probs;
            Head     : Encoder;
            Parts    : array (0 .. 7) of Encoder;
            Used     : array (0 .. 7) of Boolean := [others => False];
            Count    : constant Positive := 2 ** P.Log2_Parts;
            Above_Y2 : array (0 .. Max_MB - 1) of Natural := [others => 0];
            Current  : MB_Grid := [others => [others => 128]];

            --  One token of value Value (> 0) and its sign.
            procedure Token (E : in out Encoder; T, B, C : Natural; Value : Integer) is
               V : constant Natural := abs Value;
               function Pr (Node : Natural) return Natural is (Probs (T, B, C, Node));
               procedure Extra (List : Prob_List; Offset : Natural) is
               begin
                  for I in List'Range loop
                     Put (E, List (I), (Offset / 2 ** (List'Last - I)) mod 2 = 1);
                  end loop;
               end Extra;
            begin
               Put (E, Pr (0), True);
               Put (E, Pr (1), True);
               if V = 1 then
                  Put (E, Pr (2), False);
               else
                  Put (E, Pr (2), True);
                  if V <= 4 then
                     Put (E, Pr (3), False);
                     if V = 2 then
                        Put (E, Pr (4), False);
                     else
                        Put (E, Pr (4), True);
                        Put (E, Pr (5), V = 4);
                     end if;
                  else
                     Put (E, Pr (3), True);
                     if V <= 10 then
                        Put (E, Pr (6), False);
                        if V <= 6 then
                           Put (E, Pr (7), False);
                           Extra (Cat_1, V - 5);
                        else
                           Put (E, Pr (7), True);
                           Extra (Cat_2, V - 7);
                        end if;
                     else
                        Put (E, Pr (6), True);
                        if V <= 34 then
                           Put (E, Pr (8), False);
                           if V <= 18 then
                              Put (E, Pr (9), False);
                              Extra (Cat_3, V - 11);
                           else
                              Put (E, Pr (9), True);
                              Extra (Cat_4, V - 19);
                           end if;
                        else
                           Put (E, Pr (8), True);
                           if V <= 66 then
                              Put (E, Pr (10), False);
                              Extra (Cat_5, V - 35);
                           else
                              Put (E, Pr (10), True);
                              Extra (Cat_6, V - 67);
                           end if;
                        end if;
                     end if;
                  end if;
               end if;
               Flag (E, Value < 0);
            end Token;
         begin
            if P.Key then
               Probs := Tables.Default_Coeff_Probs;
            end if;

            --  Frame header (RFC 6386 section 19.2).
            if P.Key then
               Literal (Head, 0, 1);                       --  color_space
               Literal (Head, 0, 1);                       --  clamping_type
            end if;
            Flag (Head, False);                            --  segmentation_enabled
            Literal (Head, 0, 1);                          --  filter_type
            Literal (Head, 0, 6);                          --  loop_filter_level
            Literal (Head, 0, 3);                          --  sharpness_level
            Flag (Head, False);                            --  loop_filter_adj_enable
            Literal (Head, P.Log2_Parts, 2);               --  log2_nbr_of_dct_partitions
            Literal (Head, 0, 7);                          --  y_ac_qi
            for I in 1 .. 5 loop
               Flag (Head, False);                         --  no quantiser deltas
            end loop;
            if not P.Key then
               Flag (Head, P.Refresh_Golden);
               Flag (Head, P.Refresh_Altref);
               if not P.Refresh_Golden then
                  Literal (Head, P.Copy_Golden, 2);
               end if;
               if not P.Refresh_Altref then
                  Literal (Head, P.Copy_Altref, 2);
               end if;
               Flag (Head, P.Sign_Golden);
               Flag (Head, False);                         --  sign_bias_alternate
            end if;
            Flag (Head, P.Refresh_Entropy);
            if not P.Key then
               Flag (Head, P.Refresh_Last);
            end if;
            for I in Tables.Prob_Table'Range (1) loop
               for J in Tables.Prob_Table'Range (2) loop
                  for K in Tables.Prob_Table'Range (3) loop
                     for L in Tables.Prob_Table'Range (4) loop
                        declare
                           New_Prob : constant Natural :=
                             (if P.Update_Probs = 0 then 0 else Updated (P.Update_Probs, I, J, K, L));
                        begin
                           Put (Head, Tables.Coeff_Update_Probs (I, J, K, L), New_Prob /= 0);
                           if New_Prob /= 0 then
                              Literal (Head, New_Prob, 8);
                              Probs (I, J, K, L) := New_Prob;
                           end if;
                        end;
                     end loop;
                  end loop;
               end loop;
            end loop;
            Flag (Head, True);                             --  mb_no_coeff_skip
            Literal (Head, Prob_Skip, 8);
            if not P.Key then
               Literal (Head, Prob_Intra, 8);
               Literal (Head, Prob_Last, 8);
               Literal (Head, Prob_Golden, 8);
               Flag (Head, False);                         --  intra_16x16_prob_update_flag
               Flag (Head, False);                         --  intra_chroma_prob_update_flag
               for Component in 0 .. 1 loop
                  for I in 0 .. 18 loop
                     Put (Head, MV_Update_Probs (Component, I), False);
                  end loop;
               end loop;
            end if;

            --  Macroblocks: headers in the first partition, tokens in partition Row mod Count.
            for Row in 0 .. Rows - 1 loop
               declare
                  Left_Y2 : Natural := 0;
                  E       : Encoder renames Parts (Row mod Count);
               begin
                  Used (Row mod Count) := True;
                  for Col in 0 .. Cols - 1 loop
                     declare
                        K     : constant Integer := Change (Index, Row, Col);
                        Skip  : constant Boolean := K = 0;
                        Ref   : constant Reference := Reference_Of (Kind, Index, Col);
                        Base  : Integer;
                     begin
                        Put (Head, Prob_Skip, Skip);
                        if P.Key then
                           --  DC_PRED (kf_ymode_tree "100"), chroma DC_PRED ("0").
                           Put (Head, 145, True);
                           Put (Head, 156, False);
                           Put (Head, 163, False);
                           Put (Head, 142, False);
                           --  RFC 6386 section 12.2 over flat neighbours.
                           Base :=
                             (if Row > 0 and then Col > 0 then (Current (Row - 1, Col) + Current (Row, Col - 1) + 1) / 2
                              elsif Row > 0 then Current (Row - 1, Col)
                              elsif Col > 0 then Current (Row, Col - 1)
                              else 128);
                        else
                           Put (Head, Prob_Intra, True);
                           Put (Head, Prob_Last, Ref /= Last);
                           if Ref /= Last then
                              Put (Head, Prob_Golden, Ref = Altref);
                           end if;
                           --  ZEROMV: every earlier neighbour in the frame is an inter macroblock with a zero
                           --  vector (above and left weigh 2, above-left 1).
                           Put (Head,
                                Zero_MV_Probs ((if Row > 0 then 2 else 0) + (if Col > 0 then 2 else 0)
                                               + (if Row > 0 and then Col > 0 then 1 else 0)),
                                False);
                           Base := Refs (Ref) (Row, Col);
                        end if;
                        if Skip then
                           Left_Y2 := 0;
                           Above_Y2 (Col) := 0;
                        else
                           --  Y2: the DC coefficient, then end of block in band 1 after a large value.
                           Token (E, 1, 0, Left_Y2 + Above_Y2 (Col), 8 * K);
                           Put (E, Probs (1, 1, 2, 0), False);
                           Left_Y2 := 1;
                           Above_Y2 (Col) := 1;
                           --  Sixteen Y blocks from position 1 and eight chroma blocks: end of block at once.
                           for B in 1 .. 16 loop
                              Put (E, Probs (0, 1, 0, 0), False);
                           end loop;
                           for B in 1 .. 8 loop
                              Put (E, Probs (2, 0, 0, 0), False);
                           end loop;
                        end if;
                        Current (Row, Col) := Integer'Max (0, Integer'Min (255, Base + K));
                     end;
                  end loop;
               end;
            end loop;
            Flush (Head);

            --  Frame: tag, key frame start code and size, first partition, partition sizes, partitions.
            Bytes := (Data => <>);
            declare
               Tag : constant Natural :=
                 (if P.Key then 0 else 1) + 2 * Version + (if P.Show then 16 else 0) + 32 * Length (Head.Output);
            begin
               Bytes.U8 (Tag mod 256);
               Bytes.U8 ((Tag / 256) mod 256);
               Bytes.U8 (Tag / 65_536);
            end;
            if P.Key then
               Bytes.U8 (16#9D#);
               Bytes.U8 (16#01#);
               Bytes.U8 (16#2A#);
               Bytes.U16_LE (Width);
               Bytes.U16_LE (Height);
            end if;
            Bytes.Append (Head.Output);
            for I in 0 .. Count - 1 loop
               if Used (I) then
                  Flush (Parts (I));
               end if;
            end loop;
            for I in 0 .. Count - 2 loop
               declare
                  Size : constant Natural := Length (Parts (I).Output);
               begin
                  Bytes.U8 (Size mod 256);
                  Bytes.U8 ((Size / 256) mod 256);
                  Bytes.U8 (Size / 65_536);
               end;
            end loop;
            for I in 0 .. Count - 1 loop
               Bytes.Append (Parts (I).Output);
            end loop;

            --  Reference updates (RFC 6386 section 9.7): copies use the buffers before this frame.
            if P.Key then
               Refs := [others => Current];
            else
               declare
                  Old : constant Reference_Set := Refs;
               begin
                  case P.Copy_Altref is
                     when 1 => Refs (Altref) := Old (Last);
                     when 2 => Refs (Altref) := Old (Golden);
                     when others => null;
                  end case;
                  case P.Copy_Golden is
                     when 1 => Refs (Golden) := Old (Last);
                     when 2 => Refs (Golden) := Refs (Altref);
                     when others => null;
                  end case;
               end;
               if P.Refresh_Golden then
                  Refs (Golden) := Current;
               end if;
               if P.Refresh_Altref then
                  Refs (Altref) := Current;
               end if;
               if P.Refresh_Last then
                  Refs (Last) := Current;
               end if;
            end if;
            if not P.Refresh_Entropy then
               Probs := Saved;
            end if;
            Picture := Current;
         end;
      end loop;
   end Run;

   function Frame
     (Kind : Sequence_Kind; Width, Height : Positive; Index : Packet_Index; Version : Natural := 0) return Byte_Array
   is
      Bytes   : Builder;
      Picture : MB_Grid;
   begin
      Run (Kind, Width, Height, Index, Version, Bytes, Picture);
      return To_Array (Bytes);
   end Frame;

   function Macroblock_Luma (Kind : Sequence_Kind; Width, Height : Positive; Index : Packet_Index) return Luma_Grid
   is
      Bytes   : Builder;
      Picture : MB_Grid;
   begin
      Run (Kind, Width, Height, Index, 0, Bytes, Picture);
      return Result : Luma_Grid (0 .. (Height + 15) / 16 - 1, 0 .. (Width + 15) / 16 - 1) do
         for R in Result'Range (1) loop
            for C in Result'Range (2) loop
               Result (R, C) := Picture (R, C);
            end loop;
         end loop;
      end return;
   end Macroblock_Luma;

   function Luma (Kind : Sequence_Kind; Width, Height : Positive; Index : Packet_Index; X, Y : Natural)
      return Natural
   is
      Grid : constant Luma_Grid := Macroblock_Luma (Kind, Width, Height, Index);
   begin
      return Grid (Y / 16, X / 16);
   end Luma;

   function IVF_File
     (Kind          : Sequence_Kind;
      Width, Height : Positive;
      Rate          : Positive := 30;
      Scale         : Positive := 1;
      Base          : Interfaces.Unsigned_64 := 0;
      Step          : Interfaces.Unsigned_64 := 1;
      First         : Packet_Index := 0;
      Last          : Packet_Index := Packet_Index'Last) return Byte_Array
   is
      Result : Builder;
   begin
      Result.Text ("DKIF");
      Result.U16_LE (0);
      Result.U16_LE (32);
      Result.Text ("VP80");
      Result.U16_LE (Width);
      Result.U16_LE (Height);
      Result.U32_LE (Unsigned_32 (Rate));
      Result.U32_LE (Unsigned_32 (Scale));
      Result.U32_LE (Unsigned_32 (Last - First + 1));
      Result.U32_LE (0);
      for I in First .. Last loop
         declare
            Data : constant Byte_Array := Frame (Kind, Width, Height, I);
         begin
            Result.U32_LE (Unsigned_32 (Data'Length));
            Result.U64_LE (Base + Unsigned_64 (I) * Step);
            Result.Bytes (Data);
         end;
      end loop;
      return To_Array (Result);
   end IVF_File;

   function Matroska_File (Kind : Sequence_Kind; Width, Height : Positive; Doc_Type : String) return Byte_Array is
      use Videolib_Fixtures.Matroska;

      function Seek (Id : U32; Position : Natural) return Builder is
        (Element (Seek_Id, Element (Seek_ID_Id, Id_Bytes (Id)) & UInt (Seek_Pos_Id, U64 (Position), Width => 8)));

      function Cluster (From_Index, To_Index : Packet_Index) return Builder is
         Content : Builder := UInt (Timestamp_Id, U64 (Millisecond (From_Index)));
      begin
         for I in From_Index .. To_Index loop
            Content.Append
              (Simple (1, Millisecond (I) - Millisecond (From_Index),
                       Videolib_Fixtures.Matroska.From (Frame (Kind, Width, Height, I)),
                       Key => Is_Key (Kind, I), Discardable => Is_Discardable (Kind, I)));
         end loop;
         return Element (Cluster_Id, Content);
      end Cluster;

      Tracks : constant Builder :=
        Element (Tracks_Id,
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                          & Str (Codec_Id_Id, "V_VP8")
                          & Element (Video_Id, UInt (Pixel_Width_Id, U64 (Width))
                                               & UInt (Pixel_Height_Id, U64 (Height)))));
      Info      : constant Builder := Element (Info_Id, UInt (Scale_Id, 1_000_000) & Float_64 (Duration_Id, 400.0));
      First     : constant Builder := Cluster (0, 5);
      Second    : constant Builder := Cluster (6, 11);
      Head_Size : constant Natural := Length (Element (Seek_Head_Id, Seek (Cues_Id, 0), Size_Length => 2));
      At_First  : constant Natural := Head_Size + Length (Info) + Length (Tracks);
      At_Second : constant Natural := At_First + Length (First);
      At_Cues   : constant Natural := At_Second + Length (Second);

      function Cue (Time : Natural; Position : Natural) return Builder is
        (Element (Cue_Point_Id,
                  UInt (Cue_Time_Id, U64 (Time))
                  & Element (Cue_Positions_Id, UInt (Cue_Track_Id, 1) & UInt (Cue_Cluster_Id, U64 (Position), 8))));

      Cues : constant Builder := Element (Cues_Id, Cue (0, At_First) & Cue (Millisecond (6), At_Second));
   begin
      return To_Array
        (Header (Doc_Type, Doc_Read => 2)
         & Element (Segment_Id,
                    Element (Seek_Head_Id, Seek (Cues_Id, At_Cues), Size_Length => 2) & Info & Tracks & First
                    & Second & Cues));
   end Matroska_File;

end Videolib_Fixtures.VP8;

with Ada.Streams;
package body Videolib.Internal.Codecs.AVC_Syntax is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   ---------------------------------------------------------------------------------------------------------------
   --  Bits.

   function Open (Data : Buffers.Byte_Array_Access; First : Byte_Offset; Size : Byte_Count) return Bit_Source is
      Last : Byte_Count := Size;
      Bit  : Natural := 0;
   begin
      --  The stop bit is the last bit set (7.3.2.11); cabac_zero_words may follow it.
      while Last > 0 and then Data (First + Byte_Offset (Last) - 1) = 0 loop
         Last := Last - 1;
      end loop;
      if Last = 0 then
         return (Data => Data, First => First, Position => 0, Stop => 0, Failed => True);
      end if;
      while (Natural (Data (First + Byte_Offset (Last) - 1)) / 2 ** Bit) mod 2 = 0 loop
         Bit := Bit + 1;
      end loop;
      return (Data => Data, First => First, Position => 0, Stop => Natural_64 (Last) * 8 - Natural_64 (Bit) - 1,
              Failed => False);
   end Open;

   function Peek (Source : Bit_Source) return Unsigned_32 is
      At_Byte : constant Byte_Offset := Source.First + Byte_Offset (Source.Position / 8);
      Value   : Unsigned_64 := 0;
   begin
      for I in Byte_Offset range 0 .. 4 loop
         Value := Shift_Left (Value, 8) or Unsigned_64 (Source.Data (At_Byte + I));
      end loop;
      return Unsigned_32 (Shift_Right (Value, 8 - Natural (Source.Position mod 8)) and 16#FFFF_FFFF#);
   end Peek;

   procedure Skip (Source : in out Bit_Source; Count : Natural) is
   begin
      if Natural_64 (Count) > Source.Stop - Source.Position then
         Source.Position := Source.Stop;
         Source.Failed := True;
      else
         Source.Position := Source.Position + Natural_64 (Count);
      end if;
   end Skip;

   function Read (Source : in out Bit_Source; Count : Natural) return Natural is
      Bits : constant Unsigned_32 := Peek (Source);
   begin
      Skip (Source, Count);
      return (if Source.Failed then 0 else Natural (Shift_Right (Bits, 32 - Count)));
   end Read;

   function Read_Flag (Source : in out Bit_Source) return Boolean is (Read (Source, 1) = 1);

   function Leading_Zeros (Value : Unsigned_32) return Natural is
      V     : Unsigned_32 := Value;
      Count : Natural := 0;
   begin
      if V = 0 then
         return 32;
      end if;
      for Step in reverse 0 .. 4 loop
         if Shift_Right (V, 32 - 2 ** Step) = 0 then
            Count := Count + 2 ** Step;
            V := Shift_Left (V, 2 ** Step);
         end if;
      end loop;
      return Count;
   end Leading_Zeros;

   function Read_UE (Source : in out Bit_Source) return Natural is
      Zeros : constant Natural := Leading_Zeros (Peek (Source));
      Value : Natural;
   begin
      if Zeros > 30 then
         Source.Failed := True;
         return 0;
      end if;
      Skip (Source, Zeros + 1);
      Value := Read (Source, Zeros);
      return (if Source.Failed then 0 else 2 ** Zeros - 1 + Value);
   end Read_UE;

   function Read_UE (Source : in out Bit_Source; Max : Natural) return Natural is
      Value : constant Natural := Read_UE (Source);
   begin
      if Value > Max then
         Source.Failed := True;
         return 0;
      end if;
      return Value;
   end Read_UE;

   function Read_SE (Source : in out Bit_Source) return Integer is
      Code : constant Natural := Read_UE (Source);
   begin
      return (if Code mod 2 = 1 then Code / 2 + 1 else -(Code / 2));
   end Read_SE;

   function Read_SE (Source : in out Bit_Source; Low, High : Integer) return Integer is
      Value : constant Integer := Read_SE (Source);
   begin
      if Value not in Low .. High then
         Source.Failed := True;
         return 0;
      end if;
      return Value;
   end Read_SE;

   ---------------------------------------------------------------------------------------------------------------

   function Failure (Kind : Verdict; Detail : String) return Outcome is
      Length : constant Natural := Natural'Min (Detail'Length, Detail_Text'Last);
   begin
      return Result : Outcome := (Kind => Kind, Length => Length, others => <>) do
         Result.Detail (1 .. Length) := Detail (Detail'First .. Detail'First + Length - 1);
      end return;
   end Failure;

   ---------------------------------------------------------------------------------------------------------------
   --  Scaling lists.

   procedure Read_List
     (Source : in out Bit_Source; Size : Positive; List : in out Scaling_List; Origin : out List_Origin)
   is
      Last_Scale : Natural := 8;
      Next_Scale : Natural := 8;
   begin
      Origin := Explicit;
      for J in 0 .. Size - 1 loop
         if Next_Scale /= 0 then
            Next_Scale := (Last_Scale + Read_SE (Source, -128, 127) + 256) mod 256;
            if J = 0 and then Next_Scale = 0 then
               Origin := Default;
            end if;
         end if;
         List (J) := (if Next_Scale = 0 then Last_Scale else Next_Scale);
         Last_Scale := List (J);
      end loop;
   end Read_List;

   procedure Read_Matrix (Source : in out Bit_Source; Last_List : List_Index; Matrix : in out Scaling_Matrix) is
   begin
      Matrix.Present := True;
      for I in 0 .. Last_List loop
         if Read_Flag (Source) then
            Read_List (Source, (if I < 6 then 16 else 64), Matrix.Lists (I), Matrix.Origins (I));
         end if;
      end loop;
   end Read_Matrix;

   function Default_List (I : List_Index) return Scaling_List is
      use AVC_Tables;
   begin
      return
        (case I is
            when 0 .. 2 => [for J in 0 .. 63 => (if J < 16 then Default_4x4_Intra (J) else 16)],
            when 3 .. 5 => [for J in 0 .. 63 => (if J < 16 then Default_4x4_Inter (J) else 16)],
            when 6 | 8 | 10 => Scaling_List (Default_8x8_Intra),
            when 7 | 9 | 11 => Scaling_List (Default_8x8_Inter));
   end Default_List;

   --  Table 7-2: a list that is not present takes the one before it of its kind, or, for the first of each
   --  kind, the list in First.
   function Resolve (Matrix : Scaling_Matrix; First : Scaling_Lists) return Scaling_Lists is
      Result : Scaling_Lists := First;
   begin
      for I in List_Index loop
         Result (I) :=
           (case Matrix.Origins (I) is
               when Explicit  => Matrix.Lists (I),
               when Default   => Default_List (I),
               when Fall_Back => (if I in 0 | 3 | 6 | 7 then First (I) elsif I < 6 then Result (I - 1)
                                 else Result (I - 2)));
      end loop;
      return Result;
   end Resolve;

   function Active_Lists (Sequence : Sequence_Parameters; Picture : Picture_Parameters) return Scaling_Lists is
      Defaults : constant Scaling_Lists := [for I in List_Index => Default_List (I)];
      From_SPS : constant Scaling_Lists :=
        (if Sequence.Matrix.Present then Resolve (Sequence.Matrix, Defaults) else [others => [others => 16]]);
   begin
      return
        (if not Picture.Matrix.Present then From_SPS
         elsif Sequence.Matrix.Present then Resolve (Picture.Matrix, From_SPS)
         else Resolve (Picture.Matrix, Defaults));
   end Active_Lists;

   ---------------------------------------------------------------------------------------------------------------
   --  Sequence parameter sets.

   --  MaxDpbMbs of Table A-1; 0 for a level the table does not have.
   function Buffer_MBs (Level : Natural; Level_1b : Boolean) return Natural is
     (if Level_1b then 396 else
       (case Level is
           when 9 | 10      => 396,
           when 11          => 900,
           when 12 | 13 | 20 => 2_376,
           when 21          => 4_752,
           when 22 | 30     => 8_100,
           when 31          => 18_000,
           when 32          => 20_480,
           when 40 | 41     => 32_768,
           when 42          => 34_816,
           when 50          => 110_400,
           when 51 | 52     => 184_320,
           when 60 .. 62    => 696_320,
           when others      => 0));

   --  Table E-1: the predefined sample aspect ratios.
   type Ratio is record
      Width, Height : Positive;
   end record;
   Aspect_Ratios : constant array (Positive range 1 .. 16) of Ratio :=
     [(1, 1), (12, 11), (10, 11), (16, 11), (40, 33), (24, 11), (20, 11), (32, 11), (80, 33), (18, 11), (15, 11),
      (64, 33), (160, 99), (4, 3), (3, 2), (2, 1)];
   Extended_Aspect : constant := 255;

   --  hrd_parameters (E.1.2): parsed for its length only.
   procedure Skip_HRD (Source : in out Bit_Source) is
      Count   : constant Natural := Read_UE (Source, 31);
      Ignored : Natural;
   begin
      Skip (Source, 8);
      for I in 0 .. Count loop
         Ignored := Read_UE (Source);
         Ignored := Read_UE (Source);
         Skip (Source, 1);
      end loop;
      Skip (Source, 20);
   end Skip_HRD;

   procedure Read_VUI (Source : in out Bit_Source; Item : in out Sequence_Parameters) is
      Ignored : Natural;
      NAL_HRD, VCL_HRD : Boolean;
   begin
      if Read_Flag (Source) then
         declare
            Idc : constant Natural := Read (Source, 8);
            W, H : Natural;
         begin
            if Idc in Aspect_Ratios'Range then
               Item.Aspect_Known := True;
               Item.Aspect_Width := Aspect_Ratios (Idc).Width;
               Item.Aspect_Height := Aspect_Ratios (Idc).Height;
            elsif Idc = Extended_Aspect then
               W := Read (Source, 16);
               H := Read (Source, 16);
               if W > 0 and then H > 0 then
                  Item.Aspect_Known := True;
                  Item.Aspect_Width := W;
                  Item.Aspect_Height := H;
               end if;
            end if;
         end;
      end if;
      if Read_Flag (Source) then
         Skip (Source, 1);
      end if;
      if Read_Flag (Source) then
         Skip (Source, 3);
         Item.Signal_Known := True;
         Item.Full_Range := Read_Flag (Source);
         if Read_Flag (Source) then
            Item.Colour_Known := True;
            Item.Primaries := Read (Source, 8);
            Item.Transfer := Read (Source, 8);
            Item.Matrix_Coefficients := Read (Source, 8);
         end if;
      end if;
      if Read_Flag (Source) then
         Ignored := Read_UE (Source, 5);
         Ignored := Read_UE (Source, 5);
      end if;
      if Read_Flag (Source) then
         Skip (Source, 65);
      end if;
      NAL_HRD := Read_Flag (Source);
      if NAL_HRD then
         Skip_HRD (Source);
      end if;
      VCL_HRD := Read_Flag (Source);
      if VCL_HRD then
         Skip_HRD (Source);
      end if;
      if NAL_HRD or else VCL_HRD then
         Skip (Source, 1);
      end if;
      Skip (Source, 1);
      if Read_Flag (Source) then
         Skip (Source, 1);
         Ignored := Read_UE (Source);
         Ignored := Read_UE (Source);
         Ignored := Read_UE (Source);
         Ignored := Read_UE (Source);
         declare
            Reorder : constant Natural := Read_UE (Source, 16);
            Frames  : constant Natural := Read_UE (Source, 16);
         begin
            if Reorder > Frames or else Item.Max_References > Frames then
               Source.Failed := True;
            elsif not Source.Failed then
               Item.Reorder_Known := True;
               Item.Reorder_Frames := Reorder;
               Item.Buffer_Frames := Frames;
            end if;
         end;
      end if;
   end Read_VUI;

   procedure Parse_SPS
     (Source : in out Bit_Source; Item : out Sequence_Parameters; Result : out Outcome; Subset : Boolean := False)
   is
      Max_MBs : constant := 2_048;

      procedure Refuse (Detail : String) is
      begin
         if Item.Verdict.Kind = Fine then
            Item.Verdict := Failure (Unsupported, Detail);
         end if;
      end Refuse;
   begin
      Item := (others => <>);
      Result := (others => <>);
      Item.Profile := Read (Source, 8);
      Item.Constraints := Read (Source, 8);
      Item.Level := Read (Source, 8);
      Item.Id := Read_UE (Source, SPS_Id'Last);
      if Item.Profile not in 66 | 77 | 88 | 100 | 110 | 122 | 244 | 44 | 118 | 128 | 134
        and then not (Subset and then Item.Profile in 83 | 86)
      then
         if Source.Failed then
            Result := Failure (Malformed, "truncated sequence parameter set");
         else
            --  The syntax that follows is not known for other profiles.
            Item.Valid := True;
            Refuse ("profile_idc" & Item.Profile'Image);
         end if;
         return;
      end if;
      if Item.Profile in 83 | 86 | 100 | 110 | 122 | 244 | 44 | 118 | 128 | 134 then
         declare
            Format : constant Natural := Read_UE (Source, 3);
            Luma, Chroma : Positive;
         begin
            Item.Separate_Planes := Format = 3 and then Read_Flag (Source);
            Item.Chroma_Format := (if Item.Separate_Planes then 0 else Format);
            Luma := Read_UE (Source, 6) + 8;
            Chroma := Read_UE (Source, 6) + 8;
            if Source.Failed then
               Result := Failure (Malformed, "invalid bit depth in sequence parameter set");
               return;
            end if;
            Item.Bit_Depth := Luma;
            Item.Chroma_Depth := (if Item.Chroma_Format = 0 then Luma else Chroma);
            Item.Lossless := Read_Flag (Source);
            if Read_Flag (Source) then
               Read_Matrix (Source, (if Format = 3 then 11 else 7), Item.Matrix);
            end if;
         end;
      end if;
      Item.Frame_Num_Bits := Read_UE (Source, 12) + 4;
      Item.POC_Type := Read_UE (Source, 2);
      case Item.POC_Type is
         when 0 =>
            Item.POC_LSB_Bits := Read_UE (Source, 12) + 4;
         when 1 =>
            Item.Delta_Always_Zero := Read_Flag (Source);
            Item.Offset_Non_Ref := Read_SE (Source);
            Item.Offset_Top_To_Bottom := Read_SE (Source);
            Item.Cycle_Length := Read_UE (Source, 255);
            for I in 0 .. Item.Cycle_Length - 1 loop
               Item.Offset_For_Ref (I) := Read_SE (Source);
            end loop;
         when others =>
            null;
      end case;
      Item.Max_References := Read_UE (Source, 16);
      Item.Gaps_Allowed := Read_Flag (Source);
      Item.Width_MBs := Read_UE (Source, Max_MBs - 1) + 1;
      Item.Height_MBs := Read_UE (Source, Max_MBs - 1) + 1;
      if not Read_Flag (Source) then
         Item.Frames_Only := False;
         Item.Height_MBs := Item.Height_MBs * 2;
         Item.Adaptive_Coding := Read_Flag (Source);
      end if;
      Item.Direct_8x8 := Read_Flag (Source);
      if not Item.Frames_Only and then not Item.Direct_8x8 then
         Result := Failure (Malformed, "interlaced sequence without direct_8x8_inference_flag");
         return;
      end if;
      if Read_Flag (Source) then
         declare
            --  Equations 7-19 to 7-22: a field row counts for two.
            Unit_X : constant Positive := (if Item.Chroma_Format in 0 | 3 then 1 else 2);
            Unit_Y : constant Positive :=
              (if Item.Chroma_Format = 1 then 2 else 1) * (if Item.Frames_Only then 1 else 2);
         begin
            Item.Crop_Left := Read_UE (Source, Item.Width_MBs * 16) * Unit_X;
            Item.Crop_Right := Read_UE (Source, Item.Width_MBs * 16) * Unit_X;
            Item.Crop_Top := Read_UE (Source, Item.Height_MBs * 16) * Unit_Y;
            Item.Crop_Bottom := Read_UE (Source, Item.Height_MBs * 16) * Unit_Y;
         end;
         if Item.Crop_Left + Item.Crop_Right >= Item.Width_MBs * 16
           or else Item.Crop_Top + Item.Crop_Bottom >= Item.Height_MBs * 16
         then
            Result := Failure (Malformed, "sequence parameter set crops the whole picture");
            return;
         end if;
      end if;

      --  A.3.1 h: MaxDpbFrames, or none when the profile and constraint_set3_flag promise intra pictures only.
      declare
         Capacity : constant Natural :=
           Buffer_MBs (Item.Level, Item.Level = 11 and then Item.Profile in 66 | 77 | 88
                       and then (Item.Constraints / 16) mod 2 = 1);
         Intra_Only : constant Boolean :=
           Item.Profile in 44 | 86 | 100 | 110 | 122 | 244 and then (Item.Constraints / 16) mod 2 = 1;
      begin
         if Capacity = 0 then
            Refuse ("level_idc" & Item.Level'Image);
         end if;
         Item.Buffer_Frames :=
           (if Intra_Only then 0
            else Natural'Min (Capacity / (Item.Width_MBs * Item.Height_MBs), 16));
      end;
      if Read_Flag (Source) then
         Read_VUI (Source, Item);
      end if;
      Item.Buffer_Frames := Natural'Max (Item.Buffer_Frames, Item.Max_References);
      if Source.Failed then
         Result := Failure (Malformed, "invalid or truncated sequence parameter set");
         return;
      end if;
      Item.Valid := True;
   end Parse_SPS;

   --  The phases of the layer below and its offsets, as a sequence or a slice gives them.
   procedure Read_Placement (Source : in out Bit_Source; Chroma_Format : Natural; Place : in out Layer_Placement) is
      function Offset return Integer is (2 * Read_SE (Source, -32_768, 32_767));
   begin
      if Chroma_Format > 0 then
         Place.Below_Phase_X := Read (Source, 1);
         Place.Below_Phase_Y := Read (Source, 2);
      end if;
      Place.Left := Offset;
      Place.Top := Offset;
      Place.Right := Offset;
      Place.Bottom := Offset;
   end Read_Placement;

   --  seq_parameter_set_mvc_extension up to its levels, which tell nothing that decoding needs.
   procedure Read_Views (Source : in out Bit_Source; Views : out View_Extension) is
      Count : constant Positive := Read_UE (Source, 1_023) + 1;

      procedure Read_References (List : out View_Reference_Lists) is
      begin
         for L in List'Range loop
            List (L) := (Count => Read_UE (Source, Integer'Min (Max_Views - 1, Count - 1)), Ids => [others => 0]);
            for I in 1 .. List (L).Count loop
               List (L).Ids (I) := Read_UE (Source, View_Identifier'Last);
            end loop;
         end loop;
      end Read_References;
   begin
      Views := (others => <>);
      if Count > Max_Views then
         Views.Too_Many := True;
         return;
      end if;
      Views.Count := Count;
      for V in 0 .. Count - 1 loop
         Views.Views (V).Id := Read_UE (Source, View_Identifier'Last);
      end loop;
      for V in 1 .. Count - 1 loop
         Read_References (Views.Views (V).Anchor);
      end loop;
      for V in 1 .. Count - 1 loop
         Read_References (Views.Views (V).Non_Anchor);
      end loop;
   end Read_Views;

   --  seq_parameter_set_svc_extension.
   procedure Read_Layers (Source : in out Bit_Source; Chroma_Format : Natural; Layers : out Layer_Extension) is
      Place : Layer_Placement renames Layers.Placement;
   begin
      Layers := (others => <>);
      Layers.Deblocking_Control := Read_Flag (Source);
      declare
         Placing : constant Natural := Read (Source, 2);
      begin
         if Placing = 3 then
            Source.Failed := True;
            return;
         end if;
         Layers.Placing := Placing;
      end;
      if Chroma_Format in 1 | 2 then
         Place.Phase_X := Read (Source, 1);
      end if;
      if Chroma_Format = 1 then
         Place.Phase_Y := Read (Source, 2);
      end if;
      Place.Below_Phase_X := Place.Phase_X;
      Place.Below_Phase_Y := Place.Phase_Y;
      if Layers.Placing = 1 then
         Read_Placement (Source, Chroma_Format, Place);
      end if;
      Layers.Predicts_Levels := Read_Flag (Source);
      Layers.Adaptive_Levels := Layers.Predicts_Levels and then Read_Flag (Source);
      Layers.Restricted_Headers := Read_Flag (Source);
      Layers.Present := True;
   end Read_Layers;

   procedure Parse_Subset_SPS
     (Source : in out Bit_Source;
      Item   : out Sequence_Parameters;
      Views  : out View_Extension;
      Layers : out Layer_Extension;
      Result : out Outcome) is
   begin
      Views := (others => <>);
      Layers := (others => <>);
      Parse_SPS (Source, Item, Result, Subset => True);
      if Result.Kind /= Fine or else Item.Verdict.Kind /= Fine or else Item.Profile not in 83 | 86 | 118 | 128 then
         return;
      end if;
      if Item.Profile in 83 | 86 then
         Read_Layers (Source, Item.Chroma_Format, Layers);
      elsif not Read_Flag (Source) then
         Source.Failed := True;
      else
         Read_Views (Source, Views);
      end if;
      if Source.Failed then
         Item.Valid := False;
         Result := Failure
           (Malformed,
            "invalid or truncated description of " & (if Item.Profile in 83 | 86 then "layers" else "views"));
      end if;
   end Parse_Subset_SPS;

   ---------------------------------------------------------------------------------------------------------------
   --  Picture parameter sets.

   procedure Read_Slice_Groups (Source : in out Bit_Source; Item : out Slice_Group_Layout) is
      --  More map units than any level allows.
      Unit_Limit : constant := 2 ** 18;
   begin
      Item := (others => <>);
      Item.Count := Read_UE (Source, Max_Slice_Groups - 1) + 1;
      if Item.Count = 1 then
         return;
      end if;
      Item.Kind := Read_UE (Source, 6);
      case Item.Kind is
         when 0 =>
            for G in 0 .. Item.Count - 1 loop
               Item.Run_Lengths (G) := Read_UE (Source, Unit_Limit) + 1;
            end loop;
         when 1 =>
            null;
         when 2 =>
            for G in 0 .. Item.Count - 2 loop
               Item.Top_Left (G) := Read_UE (Source, Unit_Limit);
               Item.Bottom_Right (G) := Read_UE (Source, Unit_Limit);
            end loop;
         when 3 .. 5 =>
            Item.Reversed := Read_Flag (Source);
            Item.Change_Rate := Read_UE (Source, Unit_Limit) + 1;
            Source.Failed := Source.Failed or else Item.Count /= 2;
         when 6 =>
            Item.Explicit_Size := Read_UE (Source, Unit_Limit) + 1;
            Item.Id_Bits := (case Item.Count is when 1 .. 2 => 1, when 3 .. 4 => 2, when others => 3);
            Item.Ids := Source.Position;
            Skip (Source, Item.Explicit_Size * Item.Id_Bits);
            Source.Failed := Source.Failed or else Source.Position > Source.Stop;
      end case;
   end Read_Slice_Groups;

   --  MapUnitsInSliceGroup0 of a picture of Size units (7-36).
   function Units_In_First (Layout : Slice_Group_Layout; Change_Cycle, Size : Natural) return Natural is
     (Natural (Natural_64'Min (Natural_64 (Change_Cycle) * Natural_64 (Layout.Change_Rate), Natural_64 (Size))));

   procedure Build_Group_Map
     (Layout       : Slice_Group_Layout;
      Change_Cycle : Natural;
      Ids          : Group_Map;
      Width        : Positive;
      Map          : out Group_Map;
      Result       : out Outcome)
   is
      Size   : constant Positive := Map'Length;
      Height : constant Positive := Size / Width;
      First  : constant Natural := Units_In_First (Layout, Change_Cycle, Size);
      --  sizeOfUpperLeftGroup, and the group of the units in it.
      Upper  : constant Natural := (if Layout.Reversed then Size - First else First);
      Inner  : constant Slice_Group := Boolean'Pos (Layout.Reversed);

      --  8.2.2.4: a spiral from the middle of the picture.
      procedure Box_Out is
         Turn   : constant Integer := Boolean'Pos (Layout.Reversed);
         X      : Integer := (Width - Turn) / 2;
         Y      : Integer := (Height - Turn) / 2;
         Left   : Integer := X;
         Right  : Integer := X;
         Top    : Integer := Y;
         Bottom : Integer := Y;
         Step_X : Integer := Turn - 1;
         Step_Y : Integer := Turn;
         Filled : Natural := 0;
      begin
         Map := [others => 1];
         while Filled < First loop
            if Map (Y * Width + X) = 1 then
               Map (Y * Width + X) := 0;
               Filled := Filled + 1;
            end if;
            if Step_X = -1 and then X = Left then
               Left := Integer'Max (Left - 1, 0);
               X := Left;
               Step_X := 0;
               Step_Y := 2 * Turn - 1;
            elsif Step_X = 1 and then X = Right then
               Right := Integer'Min (Right + 1, Width - 1);
               X := Right;
               Step_X := 0;
               Step_Y := 1 - 2 * Turn;
            elsif Step_Y = -1 and then Y = Top then
               Top := Integer'Max (Top - 1, 0);
               Y := Top;
               Step_X := 1 - 2 * Turn;
               Step_Y := 0;
            elsif Step_Y = 1 and then Y = Bottom then
               Bottom := Integer'Min (Bottom + 1, Height - 1);
               Y := Bottom;
               Step_X := 2 * Turn - 1;
               Step_Y := 0;
            else
               X := X + Step_X;
               Y := Y + Step_Y;
            end if;
         end loop;
      end Box_Out;

      Unit : Natural := 0;
   begin
      Result := (others => <>);
      Map := [others => 0];
      if Layout.Count = 1 then
         return;
      end if;
      case Layout.Kind is
         when 0 =>
            Runs : loop
               for G in 0 .. Layout.Count - 1 loop
                  for I in 1 .. Layout.Run_Lengths (G) loop
                     exit Runs when Unit = Size;
                     Map (Unit) := G;
                     Unit := Unit + 1;
                  end loop;
               end loop;
            end loop Runs;
         when 1 =>
            for I in Map'Range loop
               Map (I) := (I mod Width + ((I / Width) * Layout.Count) / 2) mod Layout.Count;
            end loop;
         when 2 =>
            Map := [others => Layout.Count - 1];
            for G in reverse 0 .. Layout.Count - 2 loop
               if Layout.Bottom_Right (G) >= Size or else Layout.Top_Left (G) > Layout.Bottom_Right (G)
                 or else Layout.Top_Left (G) mod Width > Layout.Bottom_Right (G) mod Width
               then
                  Result := Failure (Malformed, "slice group outside the picture");
                  return;
               end if;
               for Y in Layout.Top_Left (G) / Width .. Layout.Bottom_Right (G) / Width loop
                  for X in Layout.Top_Left (G) mod Width .. Layout.Bottom_Right (G) mod Width loop
                     Map (Y * Width + X) := G;
                  end loop;
               end loop;
            end loop;
         when 3 =>
            Box_Out;
         when 4 =>
            for I in Map'Range loop
               Map (I) := (if I < Upper then Inner else 1 - Inner);
            end loop;
         when 5 =>
            for X in 0 .. Width - 1 loop
               for Y in 0 .. Height - 1 loop
                  Map (Y * Width + X) := (if Unit < Upper then Inner else 1 - Inner);
                  Unit := Unit + 1;
               end loop;
            end loop;
         when 6 =>
            if Ids'Length /= Size or else (for some G of Ids => G >= Layout.Count) then
               Result := Failure (Malformed, "slice group map does not fit the picture");
               return;
            end if;
            Map := Ids;
      end case;
   end Build_Group_Map;

   --  The number of bits of slice_group_change_cycle (7-37) for a picture of Size map units.
   function Cycle_Bits (Size, Rate : Positive) return Natural is
      Bits : Natural := 0;
   begin
      while Natural_64 (Rate) * (2 ** Bits - 1) < Natural_64 (Size) loop
         Bits := Bits + 1;
      end loop;
      return Bits;
   end Cycle_Bits;

   procedure Parse_PPS
     (Source : in out Bit_Source; Sequences : SPS_Table; Item : out Picture_Parameters; Result : out Outcome) is
   begin
      Item := (others => <>);
      Result := (others => <>);
      Item.Id := Read_UE (Source, PPS_Id'Last);
      Item.Sequence := Read_UE (Source, SPS_Id'Last);
      Item.Arithmetic := Read_Flag (Source);
      Item.Bottom_POC_Present := Read_Flag (Source);
      Read_Slice_Groups (Source, Item.Groups);
      Item.Active_L0 := Read_UE (Source, 31) + 1;
      Item.Active_L1 := Read_UE (Source, 31) + 1;
      Item.Weighted_P := Read_Flag (Source);
      declare
         Mode : constant Natural := Read (Source, 2);
      begin
         if Mode = 3 then
            Result := Failure (Malformed, "reserved weighted prediction mode in picture parameter set");
            return;
         end if;
         Item.Weighted_B := Mode;
      end;
      Item.Initial_QP := 26 + Read_SE (Source, -62, 25);
      Item.Initial_QS := 26 + Read_SE (Source, -26, 25);
      Item.Cb_Offset := Read_SE (Source, -12, 12);
      Item.Cr_Offset := Item.Cb_Offset;
      Item.Deblocking_Control := Read_Flag (Source);
      Item.Constrained_Intra := Read_Flag (Source);
      Item.Redundant_Present := Read_Flag (Source);
      if More_Data (Source) then
         Item.Transform_8x8 := Read_Flag (Source);
         if Read_Flag (Source) then
            Read_Matrix (Source, (if not Item.Transform_8x8 then 5 elsif Is_Full (Sequences (Item.Sequence)) then 11
                                  else 7), Item.Matrix);
         end if;
         Item.Cr_Offset := Read_SE (Source, -12, 12);
      end if;
      if Source.Failed then
         Result := Failure (Malformed, "invalid or truncated picture parameter set");
         return;
      end if;
      Item.Valid := True;
   end Parse_PPS;

   ---------------------------------------------------------------------------------------------------------------
   --  Slice headers.

   procedure Read_List_Changes
     (Source : in out Bit_Source; Active : Positive; Dependent : Boolean; Changes : out List_Changes)
   is
      Operation : Natural;
   begin
      Changes := (others => <>);
      if not Read_Flag (Source) then
         return;
      end if;
      loop
         Operation := Read_UE (Source, (if Dependent then 5 else 3));
         exit when Operation = 3 or else Source.Failed;
         if Changes.Count = Active then
            Source.Failed := True;
            return;
         end if;
         Changes.Count := Changes.Count + 1;
         Changes.Commands (Changes.Count) := (Operation => Operation, Value => Read_UE (Source, 2 ** 17));
      end loop;
   end Read_List_Changes;

   procedure Read_Weights (Source : in out Bit_Source; Has_Chroma : Boolean; Item : in out Slice_Header) is
   begin
      Item.Luma_Denominator := Read_UE (Source, 7);
      if Has_Chroma then
         Item.Chroma_Denominator := Read_UE (Source, 7);
      end if;
      for List in List_Id loop
         for I in 0 .. Item.Active (List) - 1 loop
            Item.Weights (List, I, 0) := (Weight => 2 ** Item.Luma_Denominator, Offset => 0);
            for P in 1 .. 2 loop
               Item.Weights (List, I, P) := (Weight => 2 ** Item.Chroma_Denominator, Offset => 0);
            end loop;
            if Read_Flag (Source) then
               Item.Weights (List, I, 0).Weight := Read_SE (Source, -128, 127);
               Item.Weights (List, I, 0).Offset := Read_SE (Source, -128, 127);
            end if;
            if Has_Chroma and then Read_Flag (Source) then
               for P in 1 .. 2 loop
                  Item.Weights (List, I, P).Weight := Read_SE (Source, -128, 127);
                  Item.Weights (List, I, P).Offset := Read_SE (Source, -128, 127);
               end loop;
            end if;
         end loop;
      end loop;
   end Read_Weights;

   procedure Read_Marking (Source : in out Bit_Source; Item : in out Slice_Header) is
      Command : Marking_Command;
   begin
      if Item.IDR then
         Item.No_Output_Of_Prior := Read_Flag (Source);
         Item.Long_Term := Read_Flag (Source);
         return;
      end if;
      Item.Adaptive_Marking := Read_Flag (Source);
      if not Item.Adaptive_Marking then
         return;
      end if;
      loop
         Command := (Operation => Read_UE (Source, 6), others => 0);
         exit when Command.Operation = 0 or else Source.Failed;
         if Command.Operation in 1 | 3 then
            Command.Value := Read_UE (Source, 2 ** 17);
         elsif Command.Operation = 2 then
            Command.Value := Read_UE (Source, 2 ** 17);
         end if;
         if Command.Operation in 3 | 6 then
            Command.Long_Idx := Read_UE (Source, 15);
         elsif Command.Operation = 4 then
            Command.Value := Read_UE (Source, 16);
         end if;
         if Item.Marking_Count = Max_Marking_Commands then
            Source.Failed := True;
            return;
         end if;
         Item.Marking_Count := Item.Marking_Count + 1;
         Item.Marking (Item.Marking_Count) := Command;
      end loop;
   end Read_Marking;

   procedure Read_Base_Marking (Source : in out Bit_Source; Head : Layer_Header; Item : out Base_Marking) is
      Operation : Natural;
   begin
      Item := (others => <>);
      Item.Stored := Read_Flag (Source);
      if Head.IDR or else not (Head.Uses_Base or else Item.Stored) then
         return;
      end if;
      Item.Adaptive := Read_Flag (Source);
      if not Item.Adaptive then
         return;
      end if;
      loop
         Operation := Read_UE (Source, 2);
         exit when Operation = 0 or else Source.Failed;
         if Item.Count = Max_Marking_Commands then
            Source.Failed := True;
            return;
         end if;
         Item.Count := Item.Count + 1;
         Item.Commands (Item.Count) :=
           (Operation => Operation, Value => Read_UE (Source, 2 ** 17), Long_Idx => 0);
      end loop;
   end Read_Base_Marking;

   procedure Parse_Prefix
     (Source : in out Bit_Source; Head : Layer_Header; Reference_Idc : Natural; Item : out Base_Marking) is
   begin
      Item := (others => <>);
      if Reference_Idc /= 0 then
         Read_Base_Marking (Source, Head, Item);
      end if;
   end Parse_Prefix;

   --  Either kind of slice header: Scalable tells of one in a NAL unit of type 20, whose header extension is Head.
   procedure Read_Slice_Header
     (Source        : in out Bit_Source;
      IDR           : Boolean;
      Reference_Idc : Natural;
      Sequences     : SPS_Table;
      Pictures      : PPS_Table;
      Item          : out Slice_Header;
      Result        : out Outcome;
      Dependent     : Boolean;
      Scalable      : Boolean;
      Head          : Layer_Header;
      Extensions    : Layer_Table)
   is
      --  Whether the slice takes much over from that of the quality layer below it.
      Follows : constant Boolean := Scalable and then Head.Quality > 0;
      Layer   : Layer_Fields renames Item.Layer;

      --  A flag of the slice's macroblocks: read for each when adaptive, else given here for all.
      function Origin return Flag_Origin is
        (if Read_Flag (Source) then Sent elsif Read_Flag (Source) then On else Off);

      --  What tells how the slice uses the layer below.
      procedure Read_Layer_Fields (Extension : Layer_Extension; Chroma_Format : Natural) is
      begin
         Layer.Placement := Extension.Placement;
         if not Head.Independent and then Head.Quality = 0 then
            Layer.Below := Read_UE (Source, 127);
            if Extension.Deblocking_Control then
               Layer.Below_Deblocking := Read_UE (Source, 6);
               if Layer.Below_Deblocking /= 1 then
                  Layer.Below_Alpha := Read_SE (Source, -6, 6) * 2;
                  Layer.Below_Beta := Read_SE (Source, -6, 6) * 2;
               end if;
            end if;
            Layer.Constrained := Read_Flag (Source);
            if Extension.Placing = 2 then
               Read_Placement (Source, Chroma_Format, Layer.Placement);
            end if;
            if Layer.Below >= Id_Of (Head) then
               Source.Failed := True;
            end if;
         elsif Head.Quality > 0 then
            Layer.Below := Id_Of (Head) - 1;
            --  Both layers have the same pictures.
            Layer.Placement := (Phase_X | Below_Phase_X => Extension.Placement.Phase_X,
                                Phase_Y | Below_Phase_Y => Extension.Placement.Phase_Y, others => 0);
         end if;
         if not Head.Independent then
            Layer.Skipped := Read_Flag (Source);
            if Layer.Skipped then
               Layer.Skipped_MBs := Read_UE (Source, 2 ** 22) + 1;
               Layer.Base_Mode := On;
               Layer.Motion_Prediction := On;
               Layer.Residual_Prediction := On;
            else
               Layer.Base_Mode := Origin;
               Layer.Motion_Prediction := (if Layer.Base_Mode = On then On else Origin);
               Layer.Residual_Prediction := Origin;
            end if;
            Layer.Level_Prediction :=
              (if Extension.Adaptive_Levels then Read_Flag (Source) else Extension.Predicts_Levels);
         end if;
         if not Extension.Restricted_Headers and then not Layer.Skipped then
            Layer.Scan_First := Read (Source, 4);
            Layer.Scan_Last := Read (Source, 4);
         end if;
      end Read_Layer_Fields;

      Kind : Natural;
      QP   : Integer;
   begin
      Item := (others => <>);
      Result := (others => <>);
      Item.IDR := IDR;
      Item.Reference_Idc := Reference_Idc;
      Layer.Scalable := Scalable;
      Layer.Head := Head;
      Item.First_MB := Read_UE (Source);
      Kind := Read_UE (Source, 9) mod 5;
      Item.Picture_Set := Read_UE (Source, PPS_Id'Last);
      if Source.Failed then
         Result := Failure (Malformed, "invalid or truncated slice header");
         return;
      elsif not Pictures (Item.Picture_Set).Valid then
         Result := Failure (Missing_Parameters, "slice names picture parameter set" & Item.Picture_Set'Image
                            & ", which has not arrived");
         return;
      end if;
      Item.SP := Kind = 3;
      Item.SI := Kind = 4;
      Item.Kind := (case Kind is when 0 | 3 => P_Slice, when 1 => B_Slice, when others => I_Slice);
      declare
         PPS : Picture_Parameters renames Pictures (Item.Picture_Set);
         SPS : Sequence_Parameters renames Sequences (PPS.Sequence);
      begin
         if not SPS.Valid or else (Scalable and then not Extensions (PPS.Sequence).Present) then
            Result := Failure (Missing_Parameters, "slice needs sequence parameter set" & PPS.Sequence'Image
                               & ", which has not arrived");
            return;
         elsif SPS.Verdict.Kind /= Fine then
            Result := SPS.Verdict;
            return;
         elsif PPS.Verdict.Kind /= Fine then
            Result := PPS.Verdict;
            return;
         end if;
         if SPS.Separate_Planes then
            declare
               Colour : constant Natural := Read (Source, 2);
            begin
               if Colour > Plane_Index'Last then
                  Result := Failure (Malformed, "reserved colour plane");
                  return;
               end if;
               Item.Colour_Plane := Colour;
            end;
         end if;
         Item.Frame_Num := Read (Source, SPS.Frame_Num_Bits);
         if not SPS.Frames_Only then
            Item.Field := Read_Flag (Source);
            Item.Bottom := Item.Field and then Read_Flag (Source);
            Item.Adaptive := SPS.Adaptive_Coding and then not Item.Field;
         end if;
         if IDR then
            Item.IDR_Id := Read_UE (Source, 65_535);
            if Item.Frame_Num /= 0 or else Reference_Idc = 0
              or else (Item.Kind /= I_Slice and then not Dependent and then not Scalable)
            then
               Result := Failure (Malformed, "invalid header of an IDR slice");
               return;
            end if;
         end if;
         if SPS.POC_Type = 0 then
            Item.POC_LSB := Read (Source, SPS.POC_LSB_Bits);
            if PPS.Bottom_POC_Present and then not Item.Field then
               Item.Delta_Bottom := Read_SE (Source);
            end if;
         elsif SPS.POC_Type = 1 and then not SPS.Delta_Always_Zero then
            Item.Delta_POC (0) := Read_SE (Source);
            if PPS.Bottom_POC_Present and then not Item.Field then
               Item.Delta_POC (1) := Read_SE (Source);
            end if;
         end if;
         if PPS.Redundant_Present and then Read_UE (Source, 127) > 0 then
            Item.Redundant := True;
            return;
         end if;
         if Item.Kind = B_Slice and then not Follows then
            Item.Spatial_Direct := Read_Flag (Source);
         end if;
         if Item.Kind /= I_Slice and then not Follows then
            Item.Active := [PPS.Active_L0, (if Item.Kind = B_Slice then PPS.Active_L1 else 0)];
            if Read_Flag (Source) then
               Item.Active (0) := Read_UE (Source, 31) + 1;
               if Item.Kind = B_Slice then
                  Item.Active (1) := Read_UE (Source, 31) + 1;
               end if;
            end if;
            if not Item.Field and then (Item.Active (0) > 16 or else Item.Active (1) > 16) then
               Result := Failure (Malformed, "more than 16 active references in a frame");
               return;
            end if;
            for List in List_Id loop
               if Item.Active (List) > 0 then
                  Read_List_Changes (Source, Item.Active (List), Dependent, Item.Changes (List));
               end if;
            end loop;
            if (PPS.Weighted_P and then Item.Kind = P_Slice)
              or else (PPS.Weighted_B = 1 and then Item.Kind = B_Slice)
            then
               Layer.Weights_Below := Scalable and then not Head.Independent and then Read_Flag (Source);
               if not Layer.Weights_Below then
                  Read_Weights (Source, SPS.Chroma_Format > 0, Item);
               end if;
            end if;
         end if;
         if Reference_Idc /= 0 and then not Follows then
            Read_Marking (Source, Item);
            if Scalable and then not Extensions (PPS.Sequence).Restricted_Headers then
               Read_Base_Marking (Source, Head, Layer.Base);
            end if;
         end if;
         if PPS.Arithmetic and then Item.Kind /= I_Slice then
            Item.Init_Column := Read_UE (Source, 2) + 1;
         end if;
         QP := PPS.Initial_QP + Read_SE (Source, -87, 87);
         if QP not in -6 * (SPS.Bit_Depth - 8) .. 51 then
            Result := Failure (Malformed, "slice quantiser out of range");
            return;
         end if;
         Item.QP := QP;
         if Item.SP or else Item.SI then
            if SPS.Profile /= 88 or else PPS.Arithmetic or else SPS.Bit_Depth /= 8 or else SPS.Chroma_Format /= 1 then
               Result := Failure (Malformed, "SP or SI slice outside the Extended profile");
               return;
            end if;
            Item.Switching := Item.SP and then Read_Flag (Source);
            QP := PPS.Initial_QS + Read_SE (Source, -51, 51);
            if QP not in 0 .. 51 then
               Result := Failure (Malformed, "slice quantiser out of range");
               return;
            end if;
            Item.QS := QP;
         end if;
         if PPS.Deblocking_Control then
            Item.Deblocking := Read_UE (Source, (if Scalable then 6 else 2));
            if Item.Deblocking /= 1 then
               Item.Alpha_Offset := Read_SE (Source, -6, 6) * 2;
               Item.Beta_Offset := Read_SE (Source, -6, 6) * 2;
            end if;
         end if;
         if PPS.Groups.Count > 1 and then PPS.Groups.Kind in 3 .. 5 then
            Item.Change_Cycle :=
              Read (Source, Cycle_Bits (SPS.Width_MBs * SPS.Height_MBs / (if SPS.Frames_Only then 1 else 2),
                                        PPS.Groups.Change_Rate));
         end if;
         if Scalable then
            Read_Layer_Fields (Extensions (PPS.Sequence), SPS.Chroma_Format);
         end if;
         if Source.Failed then
            Result := Failure (Malformed, "invalid or truncated slice header");
         elsif Item.First_MB
           >= SPS.Width_MBs * SPS.Height_MBs / (if Item.Field or else Item.Adaptive then 2 else 1)
         then
            Result := Failure (Malformed, "slice starts outside the picture");
         end if;
      end;
   end Read_Slice_Header;

   No_Extensions : constant Layer_Table := [others => (others => <>)];

   procedure Parse_Slice_Header
     (Source        : in out Bit_Source;
      IDR           : Boolean;
      Reference_Idc : Natural;
      Sequences     : SPS_Table;
      Pictures      : PPS_Table;
      Item          : out Slice_Header;
      Result        : out Outcome;
      Dependent     : Boolean := False) is
   begin
      Read_Slice_Header (Source, IDR, Reference_Idc, Sequences, Pictures, Item, Result, Dependent,
                         Scalable => False, Head => (others => <>), Extensions => No_Extensions);
   end Parse_Slice_Header;

   procedure Parse_Layer_Slice_Header
     (Source        : in out Bit_Source;
      Head          : Layer_Header;
      Reference_Idc : Natural;
      Sequences     : SPS_Table;
      Extensions    : Layer_Table;
      Pictures      : PPS_Table;
      Item          : out Slice_Header;
      Result        : out Outcome) is
   begin
      Read_Slice_Header (Source, Head.IDR, Reference_Idc, Sequences, Pictures, Item, Result, Dependent => False,
                         Scalable => True, Head => Head, Extensions => Extensions);
   end Parse_Layer_Slice_Header;

   function Starts_Picture (Previous, Next : Slice_Header; POC_Type : Natural) return Boolean is
     (Previous.Frame_Num /= Next.Frame_Num
      or else Previous.Field /= Next.Field
      or else Previous.Bottom /= Next.Bottom
      or else (Previous.Picture_Set /= Next.Picture_Set and then Next.First_MB = 0
               and then Next.Colour_Plane = 0)
      or else (Previous.Reference_Idc = 0) /= (Next.Reference_Idc = 0)
      or else Previous.IDR /= Next.IDR
      or else (Next.IDR and then Previous.IDR_Id /= Next.IDR_Id)
      or else (POC_Type = 0 and then (Previous.POC_LSB /= Next.POC_LSB
                                      or else Previous.Delta_Bottom /= Next.Delta_Bottom))
      or else (POC_Type = 1 and then Previous.Delta_POC /= Next.Delta_POC));

end Videolib.Internal.Codecs.AVC_Syntax;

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
            when 6      => Scaling_List (Default_8x8_Intra),
            when 7      => Scaling_List (Default_8x8_Inter));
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
               when Fall_Back => (if I in 0 | 3 | 6 | 7 then First (I) else Result (I - 1)));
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

   procedure Parse_SPS (Source : in out Bit_Source; Item : out Sequence_Parameters; Result : out Outcome) is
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
      if Item.Profile not in 66 | 77 | 88 | 100 | 110 | 122 | 244 | 44 | 118 | 128 then
         if Source.Failed then
            Result := Failure (Malformed, "truncated sequence parameter set");
         else
            --  The syntax that follows is not known for other profiles.
            Item.Valid := True;
            Refuse ("profile_idc" & Item.Profile'Image);
         end if;
         return;
      end if;
      if Item.Profile in 100 | 110 | 122 | 244 | 44 | 118 | 128 then
         declare
            Format : constant Natural := Read_UE (Source, 3);
            Luma, Chroma : Positive;
         begin
            if Format = 3 then
               Refuse ("4:4:4 chroma");
            else
               Item.Chroma_Format := Format;
            end if;
            if Format = 3 then
               Skip (Source, 1);
            end if;
            Luma := Read_UE (Source, 6) + 8;
            Chroma := Read_UE (Source, 6) + 8;
            if Source.Failed then
               Result := Failure (Malformed, "invalid bit depth in sequence parameter set");
               return;
            elsif Luma > 10 or else (Format > 0 and then Chroma > 10) then
               Refuse ("samples of more than 10 bits");
            elsif Format > 0 and then Chroma /= Luma then
               Refuse ("luma and chroma samples of different depths");
            else
               Item.Bit_Depth := Luma;
            end if;
            if Read_Flag (Source) then
               Refuse ("lossless transform bypass");
            end if;
            if Read_Flag (Source) then
               if Format = 3 then
                  Item.Valid := True;
                  return;
               end if;
               Read_Matrix (Source, List_Index'Last, Item.Matrix);
            end if;
         end;
      elsif Item.Profile = 88 and then (Item.Constraints / 64) mod 4 = 0 then
         --  Neither constraint_set0_flag nor constraint_set1_flag: Extended profile tools may follow.
         Refuse ("Extended profile");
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
            Unit_X : constant Positive := (if Item.Chroma_Format = 0 then 1 else 2);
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

   ---------------------------------------------------------------------------------------------------------------
   --  Picture parameter sets.

   procedure Parse_PPS (Source : in out Bit_Source; Item : out Picture_Parameters; Result : out Outcome) is
   begin
      Item := (others => <>);
      Result := (others => <>);
      Item.Id := Read_UE (Source, PPS_Id'Last);
      Item.Sequence := Read_UE (Source, SPS_Id'Last);
      Item.Arithmetic := Read_Flag (Source);
      Item.Bottom_POC_Present := Read_Flag (Source);
      if Read_UE (Source, 7) /= 0 then
         Item.Verdict := Failure (Unsupported, "flexible macroblock ordering (slice groups)");
         Item.Valid := not Source.Failed;
         return;
      end if;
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
      Item.Initial_QP := 26 + Read_SE (Source, -38, 25);
      if Read_SE (Source, -26, 25) = 0 then
         --  pic_init_qs_minus26 concerns SP and SI slices, which are refused where they occur.
         null;
      end if;
      Item.Cb_Offset := Read_SE (Source, -12, 12);
      Item.Cr_Offset := Item.Cb_Offset;
      Item.Deblocking_Control := Read_Flag (Source);
      Item.Constrained_Intra := Read_Flag (Source);
      Item.Redundant_Present := Read_Flag (Source);
      if More_Data (Source) then
         Item.Transform_8x8 := Read_Flag (Source);
         if Read_Flag (Source) then
            --  For 4:2:0; other formats have more 8x8 lists and are refused with their sequence.
            Read_Matrix (Source, (if Item.Transform_8x8 then 7 else 5), Item.Matrix);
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

   procedure Read_List_Changes (Source : in out Bit_Source; Active : Positive; Changes : out List_Changes) is
      Operation : Natural;
   begin
      Changes := (others => <>);
      if not Read_Flag (Source) then
         return;
      end if;
      loop
         Operation := Read_UE (Source, 3);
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

   procedure Parse_Slice_Header
     (Source        : in out Bit_Source;
      IDR           : Boolean;
      Reference_Idc : Natural;
      Sequences     : SPS_Table;
      Pictures      : PPS_Table;
      Item          : out Slice_Header;
      Result        : out Outcome)
   is
      Kind : Natural;
      QP   : Integer;
   begin
      Item := (others => <>);
      Result := (others => <>);
      Item.IDR := IDR;
      Item.Reference_Idc := Reference_Idc;
      Item.First_MB := Read_UE (Source);
      Kind := Read_UE (Source, 9) mod 5;
      Item.Picture_Set := Read_UE (Source, PPS_Id'Last);
      if Source.Failed then
         Result := Failure (Malformed, "invalid or truncated slice header");
         return;
      elsif Kind in 3 .. 4 then
         Result := Failure (Unsupported, "switching (SP and SI) slices");
         return;
      elsif not Pictures (Item.Picture_Set).Valid then
         Result := Failure (Missing_Parameters, "slice names picture parameter set" & Item.Picture_Set'Image
                            & ", which has not arrived");
         return;
      end if;
      Item.Kind := (case Kind is when 0 => P_Slice, when 1 => B_Slice, when others => I_Slice);
      declare
         PPS : Picture_Parameters renames Pictures (Item.Picture_Set);
         SPS : Sequence_Parameters renames Sequences (PPS.Sequence);
      begin
         if not SPS.Valid then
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
         Item.Frame_Num := Read (Source, SPS.Frame_Num_Bits);
         if not SPS.Frames_Only then
            Item.Field := Read_Flag (Source);
            Item.Bottom := Item.Field and then Read_Flag (Source);
            Item.Adaptive := SPS.Adaptive_Coding and then not Item.Field;
         end if;
         if IDR then
            Item.IDR_Id := Read_UE (Source, 65_535);
            if Item.Frame_Num /= 0 or else Reference_Idc = 0 or else Item.Kind /= I_Slice then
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
            Result := Failure (Unsupported, "redundant coded pictures");
            return;
         end if;
         if Item.Kind = B_Slice then
            Item.Spatial_Direct := Read_Flag (Source);
         end if;
         if Item.Kind /= I_Slice then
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
                  Read_List_Changes (Source, Item.Active (List), Item.Changes (List));
               end if;
            end loop;
            if (PPS.Weighted_P and then Item.Kind = P_Slice)
              or else (PPS.Weighted_B = 1 and then Item.Kind = B_Slice)
            then
               Read_Weights (Source, SPS.Chroma_Format > 0, Item);
            end if;
         end if;
         if Reference_Idc /= 0 then
            Read_Marking (Source, Item);
         end if;
         if PPS.Arithmetic and then Item.Kind /= I_Slice then
            Item.Init_Column := Read_UE (Source, 2) + 1;
         end if;
         QP := PPS.Initial_QP + Read_SE (Source, -63, 63);
         if QP not in -6 * (SPS.Bit_Depth - 8) .. 51 then
            Result := Failure (Malformed, "slice quantiser out of range");
            return;
         end if;
         Item.QP := QP;
         if PPS.Deblocking_Control then
            Item.Deblocking := Read_UE (Source, 2);
            if Item.Deblocking /= 1 then
               Item.Alpha_Offset := Read_SE (Source, -6, 6) * 2;
               Item.Beta_Offset := Read_SE (Source, -6, 6) * 2;
            end if;
         end if;
         if Source.Failed then
            Result := Failure (Malformed, "invalid or truncated slice header");
         elsif Item.First_MB
           >= SPS.Width_MBs * SPS.Height_MBs / (if Item.Field or else Item.Adaptive then 2 else 1)
         then
            Result := Failure (Malformed, "slice starts outside the picture");
         end if;
      end;
   end Parse_Slice_Header;

   function Starts_Picture (Previous, Next : Slice_Header; POC_Type : Natural) return Boolean is
     (Previous.Frame_Num /= Next.Frame_Num
      or else Previous.Field /= Next.Field
      or else Previous.Bottom /= Next.Bottom
      or else (Previous.Picture_Set /= Next.Picture_Set and then Next.First_MB = 0)
      or else (Previous.Reference_Idc = 0) /= (Next.Reference_Idc = 0)
      or else Previous.IDR /= Next.IDR
      or else (Next.IDR and then Previous.IDR_Id /= Next.IDR_Id)
      or else (POC_Type = 0 and then (Previous.POC_LSB /= Next.POC_LSB
                                      or else Previous.Delta_Bottom /= Next.Delta_Bottom))
      or else (POC_Type = 1 and then Previous.Delta_POC /= Next.Delta_POC));

end Videolib.Internal.Codecs.AVC_Syntax;

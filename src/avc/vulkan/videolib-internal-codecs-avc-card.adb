with Ada.Unchecked_Deallocation;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Kept_Pictures;
with Videolib.Internal.Vulkan.Sessions;

package body Videolib.Internal.Codecs.AVC.Card is

   use Ada.Strings.Unbounded;
   use Videolib.Internal.Vulkan;
   use Videolib.Internal.Vulkan.API;
   use type Sessions.Verdict;

   Max_Slices : constant := 8_160;
   type Offset_Array is array (Natural range 0 .. Max_Slices - 1) of Unsigned_32 with Convention => C;

   --  The slot of the card's own buffer in which each picture is.
   subtype Slot_Number is Natural range 0 .. Max_Pictures - 1;
   type Slot_Map is array (Picture_Index) of Slot_Number;

   type State is new Card_State with record
      Session    : Sessions.Session;
      Profile    : aliased Video_Decode_H264_Profile_Info;
      Abilities  : aliased Video_Decode_H264_Capabilities;
      Count      : Positive := 1;           --  of pictures
      Known      : Boolean := False;        --  whether the card has the parameter sets
      Slots      : Slot_Map := [others => 0];
      --  The picture in progress.
      Offsets    : aliased Offset_Array := [others => 0];
      Slices     : Natural := 0;
      Intra      : Boolean := True;
      Second     : Boolean := False;
   end record;
   type State_Access is access all State;

   procedure Free is new Ada.Unchecked_Deallocation (Card_State'Class, Card_Access);

   function Mine (Codec : AVC_Decoder) return State_Access is (State (Codec.Card.all)'Access);

   function Flag (Value : Boolean; Bit : Unsigned_32) return Unsigned_32 is (if Value then Bit else 0);

   procedure Judge (Codec : in out AVC_Decoder; Result : Sessions.Verdict) is
   begin
      if Result /= Sessions.Fine then
         Codec.Card_Broken := True;
      end if;
   end Judge;

   ---------------------------------------------------------------------------------------------------------------
   --  Opening and closing.

   --  The interface's number of a level (Table A-1), or one above all for a level the table does not have.
   function Level_Code (Level : Natural) return Unsigned_32 is
     (case Level is
         when 9 | 10 => 0, when 11 => 1, when 12 => 2, when 13 => 3,
         when 20 => 4, when 21 => 5, when 22 => 6,
         when 30 => 7, when 31 => 8, when 32 => 9,
         when 40 => 10, when 41 => 11, when 42 => 12,
         when 50 => 13, when 51 => 14, when 52 => 15,
         when 60 => 16, when 61 => 17, when 62 => 18,
         when others => 19);

   --  Constraint_set1_flag of a Baseline sequence says that it has nothing that Main does not have.
   function Is_Constrained (Next : Sequence_Parameters) return Boolean is ((Next.Constraints / 64) mod 2 = 1);

   procedure Open
     (Codec  : in out AVC_Decoder;
      Next   : Sequence_Parameters;
      Room   : out Boolean;
      Reason : out Unbounded_String)
   is
      Made   : State_Access;
      Result : Sessions.Verdict;
   begin
      Close (Codec);
      Room := True;
      if Next.Profile not in 66 | 77 | 100 | 110 then
         Reason := To_Unbounded_String ("graphics cards do not decode H.264 profile" & Next.Profile'Image);
         return;
      elsif Next.Profile = 66 and then not Is_Constrained (Next) then
         Reason := To_Unbounded_String ("graphics cards do not decode all of the Baseline profile");
         return;
      elsif Next.Chroma_Format /= 1 or else Next.Chroma_Depth /= Next.Bit_Depth or else Next.Bit_Depth not in 8 | 10
      then
         Reason := To_Unbounded_String ("graphics cards decode H.264 with 4:2:0 colour and 8 or 10 bits only");
         return;
      elsif (for some P of Codec.Picture_Sets.all =>
               P.Valid and then P.Sequence = Next.Id and then P.Groups.Count > 1)
      then
         Reason := To_Unbounded_String ("graphics cards do not decode slice groups");
         return;
      end if;
      Made := new State;
      Codec.Card := Card_Access (Made);
      Made.Profile :=
        (Std_Profile_Idc => Unsigned_32 (Next.Profile),
         Picture_Layout  =>
           (if Next.Frames_Only then Video_Decode_H264_Picture_Layout_Progressive
            else Video_Decode_H264_Picture_Layout_Interlaced_Interleaved_Lines),
         others          => <>);
      Made.Count :=
        Integer'Min (Max_Pictures, Integer'Max (1, Integer'Max (Next.Buffer_Frames, Next.Max_References)) + 1);
      Sessions.Open
        (Made.Session,
         (Codec        => Devices.H264,
          Depth        => Next.Bit_Depth,
          Width        => Next.Width_MBs * 16,
          Height       => Next.Height_MBs * 16,
          Pictures     => Made.Count,
          References   => Integer'Max (1, Next.Max_References),
          Fields       => not Next.Frames_Only,
          Profile      => Made.Profile'Address,
          Capabilities => Made.Abilities'Address,
          others       => <>),
         Codec.Account, Result, Reason);
      if Result = Sessions.Fine and then Level_Code (Next.Level) > Made.Abilities.Max_Level_Idc then
         Reason := To_Unbounded_String ("the graphics card does not decode H.264 level" & Next.Level'Image);
         Result := Sessions.Refused;
      end if;
      if Result /= Sessions.Fine then
         Room := Result /= Sessions.No_Room;
         Close (Codec);
      end if;
   end Open;

   procedure Close (Codec : in out AVC_Decoder) is
   begin
      if Codec.Card /= null then
         Sessions.Close (Mine (Codec).Session);
         Free (Codec.Card);
      end if;
   end Close;

   function Is_Lost (Codec : AVC_Decoder) return Boolean is
     (Codec.Card /= null and then Sessions.Is_Lost (Mine (Codec).Session));

   procedure Forget_Parameters (Codec : in out AVC_Decoder) is
   begin
      if Codec.Card /= null then
         Mine (Codec).Known := False;
      end if;
   end Forget_Parameters;

   ---------------------------------------------------------------------------------------------------------------
   --  Parameter sets.

   --  All lists as they are used, so that no rule about absent ones is left to the driver.
   procedure Fill (Target : out Std_H264_Scaling_Lists; Lists : Scaling_Lists) is
   begin
      Target.Scaling_List_Present_Mask := 16#FFF#;
      Target.Use_Default_Scaling_Matrix_Mask := 0;
      for I in 0 .. 5 loop
         for J in 0 .. 15 loop
            Target.Scaling_List4x4 (I, J) := Unsigned_8 (Lists (I) (J));
         end loop;
         for J in 0 .. 63 loop
            Target.Scaling_List8x8 (I, J) := Unsigned_8 (Lists (I + 6) (J));
         end loop;
      end loop;
   end Fill;

   --  Give the card the sequence and all picture parameter sets that belong to it.
   procedure Tell_Parameters (Codec : in out AVC_Decoder) is
      type Set_Array is array (Natural range <>) of aliased Std_H264_Picture_Parameter_Set with Convention => C;
      type List_Array is array (Natural range <>) of aliased Std_H264_Scaling_Lists with Convention => C;
      type Integer_Array is array (Offset_List'Range) of Integer_32 with Convention => C;

      function Belongs (P : Picture_Parameters) return Boolean is
        (P.Valid and then P.Verdict.Kind = Fine and then P.Sequence = Codec.Active.Id);

      type Work_Area (Count : Positive) is limited record
         Sets  : aliased Set_Array (1 .. Count);
         Lists : aliased List_Array (1 .. Count);
      end record;
      type Work_Access is access Work_Area;
      procedure Free is new Ada.Unchecked_Deallocation (Work_Area, Work_Access);

      A       : Sequence_Parameters renames Codec.Active;
      My      : constant State_Access := Mine (Codec);
      Count   : Natural := 0;
      Work    : Work_Access;
      Offsets : aliased Integer_Array := [for I in Offset_List'Range => Integer_32 (A.Offset_For_Ref (I))];
      Lists   : aliased Std_H264_Scaling_Lists;
      Sequence : aliased Std_H264_Sequence_Parameter_Set;
      Result  : Sessions.Verdict;
   begin
      for P of Codec.Picture_Sets.all loop
         if Belongs (P) then
            Count := Count + 1;
         end if;
      end loop;
      if Count = 0 then
         return;
      end if;
      Fill (Lists, Active_Lists (A, (others => <>)));
      Sequence :=
        (Flags =>
           Flag ((A.Constraints / 128) mod 2 = 1, H264_Sps_Flags_Constraint_Set0_Flag)
           or Flag ((A.Constraints / 64) mod 2 = 1, H264_Sps_Flags_Constraint_Set1_Flag)
           or Flag ((A.Constraints / 32) mod 2 = 1, H264_Sps_Flags_Constraint_Set2_Flag)
           or Flag ((A.Constraints / 16) mod 2 = 1, H264_Sps_Flags_Constraint_Set3_Flag)
           or Flag ((A.Constraints / 8) mod 2 = 1, H264_Sps_Flags_Constraint_Set4_Flag)
           or Flag ((A.Constraints / 4) mod 2 = 1, H264_Sps_Flags_Constraint_Set5_Flag)
           or Flag (A.Direct_8x8, H264_Sps_Flags_Direct_8x8_Inference_Flag)
           or Flag (A.Adaptive_Coding, H264_Sps_Flags_Mb_Adaptive_Frame_Field_Flag)
           or Flag (A.Frames_Only, H264_Sps_Flags_Frame_Mbs_Only_Flag)
           or Flag (A.Delta_Always_Zero, H264_Sps_Flags_Delta_Pic_Order_Always_Zero_Flag)
           or Flag (A.Gaps_Allowed, H264_Sps_Flags_Gaps_In_Frame_Num_Value_Allowed_Flag)
           or Flag (A.Matrix.Present, H264_Sps_Flags_Seq_Scaling_Matrix_Present_Flag),
         Profile_Idc                           => Unsigned_32 (A.Profile),
         Level_Idc                             => Level_Code (A.Level),
         Chroma_Format_Idc                     => Unsigned_32 (A.Chroma_Format),
         Seq_Parameter_Set_Id                  => Unsigned_8 (A.Id),
         Bit_Depth_Luma_Minus8                 => Unsigned_8 (A.Bit_Depth - 8),
         Bit_Depth_Chroma_Minus8               => Unsigned_8 (A.Chroma_Depth - 8),
         Log2_Max_Frame_Num_Minus4             => Unsigned_8 (A.Frame_Num_Bits - 4),
         Pic_Order_Cnt_Type                    => Unsigned_32 (A.POC_Type),
         Offset_For_Non_Ref_Pic                => Integer_32 (A.Offset_Non_Ref),
         Offset_For_Top_To_Bottom_Field        => Integer_32 (A.Offset_Top_To_Bottom),
         Log2_Max_Pic_Order_Cnt_Lsb_Minus4     => (if A.POC_Type = 0 then Unsigned_8 (A.POC_LSB_Bits - 4) else 0),
         Num_Ref_Frames_In_Pic_Order_Cnt_Cycle => Unsigned_8 (A.Cycle_Length),
         Max_Num_Ref_Frames                    => Unsigned_8 (A.Max_References),
         Pic_Width_In_Mbs_Minus1               => Unsigned_32 (A.Width_MBs - 1),
         Pic_Height_In_Map_Units_Minus1        =>
           Unsigned_32 (A.Height_MBs / (if A.Frames_Only then 1 else 2) - 1),
         Offset_For_Ref_Frame                  => Offsets'Address,
         Scaling_Lists                         => Lists'Address,
         others                                => <>);
      Work := new Work_Area (Count);
      Count := 0;
      for P of Codec.Picture_Sets.all loop
         if Belongs (P) then
            Count := Count + 1;
            Fill (Work.Lists (Count), Active_Lists (A, P));
            Work.Sets (Count) :=
              (Flags =>
                 Flag (P.Transform_8x8, H264_Pps_Flags_Transform_8x8_Mode_Flag)
                 or Flag (P.Redundant_Present, H264_Pps_Flags_Redundant_Pic_Cnt_Present_Flag)
                 or Flag (P.Constrained_Intra, H264_Pps_Flags_Constrained_Intra_Pred_Flag)
                 or Flag (P.Deblocking_Control, H264_Pps_Flags_Deblocking_Filter_Control_Present_Flag)
                 or Flag (P.Weighted_P, H264_Pps_Flags_Weighted_Pred_Flag)
                 or Flag (P.Bottom_POC_Present, H264_Pps_Flags_Bottom_Field_Pic_Order_In_Frame_Present_Flag)
                 or Flag (P.Arithmetic, H264_Pps_Flags_Entropy_Coding_Mode_Flag)
                 or H264_Pps_Flags_Pic_Scaling_Matrix_Present_Flag,
               Seq_Parameter_Set_Id                 => Unsigned_8 (A.Id),
               Pic_Parameter_Set_Id                 => Unsigned_8 (P.Id),
               Num_Ref_Idx_L0_Default_Active_Minus1 => Unsigned_8 (P.Active_L0 - 1),
               Num_Ref_Idx_L1_Default_Active_Minus1 => Unsigned_8 (P.Active_L1 - 1),
               Weighted_Bipred_Idc                  => Unsigned_32 (P.Weighted_B),
               Pic_Init_Qp_Minus26                  => Integer_8 (P.Initial_QP - 26),
               Pic_Init_Qs_Minus26                  => Integer_8 (P.Initial_QS - 26),
               Chroma_Qp_Index_Offset               => Integer_8 (P.Cb_Offset),
               Second_Chroma_Qp_Index_Offset        => Integer_8 (P.Cr_Offset),
               Scaling_Lists                        => Work.Lists (Count)'Address);
         end if;
      end loop;
      declare
         Added : aliased constant Video_Decode_H264_Session_Parameters_Add_Info :=
           (Std_SPS_Count => 1, Std_SP_Ss => Sequence'Address,
            Std_PPS_Count => Unsigned_32 (Count), Std_PP_Ss => Work.Sets'Address, others => <>);
         Info  : aliased constant Video_Decode_H264_Session_Parameters_Create_Info :=
           (Max_Std_SPS_Count => 1, Max_Std_PPS_Count => Unsigned_32 (Count), Parameters_Add_Info => Added'Address,
            others => <>);
      begin
         Sessions.Set_Parameters (My.Session, Info'Address, Result);
      end;
      Free (Work);
      Judge (Codec, Result);
      My.Known := Result = Sessions.Fine;
   end Tell_Parameters;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   --  Whether later pictures may refer to a picture that the card has.
   function Is_Held (Pic : Picture) return Boolean is (Is_Reference (Pic) and then not Pic.Non_Existing);

   procedure Begin_Picture (Codec : in out AVC_Decoder) is
      My     : constant State_Access := Mine (Codec);
      Result : Sessions.Verdict;
      Taken  : array (Slot_Number) of Boolean := [others => False];
   begin
      if Codec.Card_Broken then
         return;
      elsif Codec.Current > My.Count then
         Codec.Card_Broken := True;
         return;
      end if;
      My.Second := (for all P of Codec.Pool (Codec.Current).Present => P) and then Codec.Header.Field;
      My.Slices := 0;
      My.Intra := True;
      if not My.Second then
         for I in Picture_Index loop
            if I /= Codec.Current and then Is_Held (Codec.Pool (I)) then
               Taken (My.Slots (I)) := True;
            end if;
         end loop;
         My.Slots (Codec.Current) := Slot_Number'Last;
         for S in Slot_Number loop
            if not Taken (S) then
               My.Slots (Codec.Current) := S;
               exit;
            end if;
         end loop;
         if My.Slots (Codec.Current) > Integer'Max (1, Codec.Active.Max_References) then
            Codec.Card_Broken := True;
            return;
         end if;
      end if;
      if not My.Known then
         Tell_Parameters (Codec);
      end if;
      if not Codec.Card_Broken then
         Sessions.Begin_Data (My.Session, Result);
         Judge (Codec, Result);
      end if;
   end Begin_Picture;

   procedure Add_Slice (Codec : in out AVC_Decoder; Header : Slice_Header; Unit : Byte_Array) is
      My     : constant State_Access := Mine (Codec);
      Result : Sessions.Verdict;
   begin
      if Codec.Card_Broken then
         return;
      elsif My.Slices = Max_Slices then
         Codec.Card_Broken := True;
         return;
      end if;
      Sessions.Add_Data (My.Session, Unit, My.Offsets (My.Slices), Result);
      Judge (Codec, Result);
      My.Slices := My.Slices + 1;
      My.Intra := My.Intra and then Header.Kind = I_Slice;
   end Add_Slice;

   procedure Finish_Picture (Codec : in out AVC_Decoder) is
      My    : constant State_Access := Mine (Codec);
      H     : Slice_Header renames Codec.Header;
      Own   : Picture renames Codec.Pool (Codec.Current);

      type Note_Array is array (0 .. Max_Pictures) of aliased Std_Decode_H264_Reference_Info;
      type Link_Array is array (0 .. Max_Pictures) of aliased Video_Decode_H264_Dpb_Slot_Info;
      Notes : aliased Note_Array;
      Links : aliased Link_Array;
      List  : Sessions.Reference_List (1 .. Max_Pictures);
      Count : Natural := 0;

      --  Describe the fields of a picture that are meant.
      procedure Describe (Place : Natural; Pic : Picture; Top, Bottom : Boolean) is
         Long : constant Boolean := (for some M of Pic.Markings => M = Long_Term);
      begin
         Notes (Place) :=
           (Flags         =>
              Flag (Top, Decode_H264_Reference_Info_Flags_Top_Field_Flag)
              or Flag (Bottom, Decode_H264_Reference_Info_Flags_Bottom_Field_Flag)
              or Flag (Long, Decode_H264_Reference_Info_Flags_Used_For_Long_Term_Reference),
            Frame_Num     => Unsigned_16 (if Long then Pic.Long_Index else Pic.Frame_Num),
            Pic_Order_Cnt => [Integer_32 (Pic.Orders (0)), Integer_32 (Pic.Orders (1))],
            others        => <>);
         Links (Place) := (Std_Reference_Info => Notes (Place)'Address, others => <>);
      end Describe;

      Result : Sessions.Verdict;
   begin
      if Codec.Card_Broken or else My.Slices = 0 then
         return;
      end if;
      for I in Picture_Index loop
         if Is_Held (Codec.Pool (I)) and then (I /= Codec.Current or else My.Second) then
            Count := Count + 1;
            declare
               Pic   : Picture renames Codec.Pool (I);
               --  What was decoded as a frame and is one still counts once, and two fields count twice.
               Apart : constant Boolean := Pic.Fields or else (for some M of Pic.Markings => M = Unused);
            begin
               Describe
                 (Count, Pic, Apart and then Pic.Markings (0) /= Unused, Apart and then Pic.Markings (1) /= Unused);
               List (Count) := (I - 1, My.Slots (I), Links (Count)'Address, others => <>);
            end;
         end if;
      end loop;
      Describe (0, Own, H.Field and then not H.Bottom, H.Field and then H.Bottom);
      declare
         About  : aliased constant Std_Decode_H264_Picture_Info :=
           (Flags =>
              Flag (H.Field, Decode_H264_Picture_Info_Flags_Field_Pic_Flag)
              or Flag (My.Intra, Decode_H264_Picture_Info_Flags_Is_Intra)
              or Flag (H.IDR, Decode_H264_Picture_Info_Flags_Idr_Pic_Flag)
              or Flag (H.Bottom, Decode_H264_Picture_Info_Flags_Bottom_Field_Flag)
              or Flag (H.Reference_Idc /= 0, Decode_H264_Picture_Info_Flags_Is_Reference)
              or Flag (My.Second, Decode_H264_Picture_Info_Flags_Complementary_Field_Pair),
            Seq_Parameter_Set_Id => Unsigned_8 (Codec.Active.Id),
            Pic_Parameter_Set_Id => Unsigned_8 (H.Picture_Set),
            Frame_Num            => Unsigned_16 (H.Frame_Num),
            Idr_Pic_Id           => Unsigned_16 (H.IDR_Id),
            Pic_Order_Cnt        => [Integer_32 (Own.Orders (0)), Integer_32 (Own.Orders (1))],
            others               => <>);
         Detail : aliased constant Video_Decode_H264_Picture_Info :=
           (Std_Picture_Info => About'Address, Slice_Count => Unsigned_32 (My.Slices),
            Slice_Offsets => My.Offsets'Address, others => <>);
      begin
         Sessions.Decode
           (My.Session, (Codec.Current - 1, My.Slots (Codec.Current), Links (0)'Address, others => <>), My.Second,
            List (1 .. Count), Detail'Address, Result);
      end;
      if Result = Sessions.Fine and then (My.Second or else not H.Field) then
         Sessions.Send_Back (My.Session, Codec.Current - 1, Result);
      end if;
      Judge (Codec, Result);
   end Finish_Picture;

   procedure Fetch
     (Codec : in out AVC_Decoder; Index : Picture_Index; Samples : out System.Address; Status : out Status_Code)
   is
      Result : Sessions.Verdict;
   begin
      Samples := System.Null_Address;
      Status := Io_Error;
      if Codec.Card_Broken then
         return;
      end if;
      Sessions.Fetch (Mine (Codec).Session, Index - 1, Samples, Result);
      if Result = Sessions.Damaged then
         Status := Malformed;
      else
         Judge (Codec, Result);
         Status := (if Result = Sessions.Fine then Ok else Io_Error);
      end if;
   end Fetch;

   procedure Hand_Out
     (Codec   : in out AVC_Decoder;
      Index   : Picture_Index;
      Samples : System.Address;
      Output  : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer)
   is
      use type Buffers.Late_Access;
      A      : Sequence_Parameters renames Codec.Active;
      Bytes  : constant Unsigned_64 := (if A.Bit_Depth = 8 then 1 else 2);
      Stride : constant Unsigned_64 := Unsigned_64 (A.Width_MBs) * 16 * Bytes;
      Shape  : constant Kept_Pictures.Geometry :=
        (Layout => Output,
         Luma   => Unsigned_64 (A.Crop_Top) * Stride + Unsigned_64 (A.Crop_Left) * Bytes,
         Chroma => (Unsigned_64 (A.Height_MBs) * 16 + Unsigned_64 (A.Crop_Top / 2)) * Stride
                   + Unsigned_64 (A.Crop_Left / 2 * 2) * Bytes,
         Stride => Stride,
         Shift  => (if A.Bit_Depth = 8 then 0 else 16 - A.Bit_Depth));
      Kept   : Buffers.Late_Access;
   begin
      Sessions.Keep (Mine (Codec).Session, Index - 1, Shape, Kept);
      if Kept /= null then
         Storage.Attach (Kept);
      else
         Kept_Pictures.Copy (Samples, Shape, Storage.Data.all);
      end if;
   end Hand_Out;

end Videolib.Internal.Codecs.AVC.Card;

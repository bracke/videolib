with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Kept_Pictures;
with Videolib.Internal.Vulkan.Sessions;

package body Videolib.Internal.Codecs.VP9.Card is

   use Ada.Strings.Unbounded;
   use Interfaces;
   use Videolib.Internal.Vulkan;
   use Videolib.Internal.Vulkan.API;
   use type Sessions.Verdict;

   --  Pictures take whole superblocks on the card, as they do in memory.
   Unit : constant := 64;

   Kept_References  : constant := 8;
   Named_References : constant := 3;

   --  The slot of the card's own buffer in which each picture is.
   subtype Slot_Number is Natural range 0 .. Kept_References;
   type Slot_Map is array (Buffer_Index) of Slot_Number;

   type State is new Card_State with record
      Session   : Sessions.Session;
      Profile   : aliased Video_Decode_VP9_Profile_Info;
      Abilities : aliased Video_Decode_VP9_Capabilities;
      Width     : Positive := Unit;      --  of the pictures in memory
      Height    : Positive := Unit;
      Format    : Sample_Format;
      Slots     : Slot_Map := [others => 0];
   end record;
   type State_Access is access all State;

   procedure Free is new Ada.Unchecked_Deallocation (Card_State'Class, Card_Access);

   function Mine (Codec : VP9_Decoder) return State_Access is (State (Codec.Card.all)'Access);

   function Flag (Value : Boolean; Bit : Unsigned_32) return Unsigned_32 is (if Value then Bit else 0);

   function Picture_Of (B : Buffer_Index) return Sessions.Picture_Id is (Sessions.Picture_Id (B));

   procedure Judge (Codec : in out VP9_Decoder; Result : Sessions.Verdict) is
   begin
      if Result /= Sessions.Fine then
         Codec.Card_Broken := True;
      end if;
   end Judge;

   ---------------------------------------------------------------------------------------------------------------
   --  Opening and closing.

   procedure Open
     (Codec : in out VP9_Decoder; Room : out Boolean; Reason : out Ada.Strings.Unbounded.Unbounded_String)
   is
      H      : Frame_Header renames Codec.Header;
      Made   : State_Access;
      Result : Sessions.Verdict;
   begin
      Close (Codec);
      Room := True;
      if H.Format.Shift_X /= 1 or else H.Format.Shift_Y /= 1 then
         Reason := To_Unbounded_String ("graphics cards decode VP9 with 4:2:0 colour only");
         return;
      end if;
      Made := new State;
      Codec.Card := Card_Access (Made);
      Made.Profile := (Std_Profile => Unsigned_32 (H.Profile), others => <>);
      Made.Width := (H.Width + Unit - 1) / Unit * Unit;
      Made.Height := (H.Height + Unit - 1) / Unit * Unit;
      Made.Format := H.Format;
      Sessions.Open
        (Made.Session,
         (Codec        => Devices.VP9,
          Depth        => H.Format.Depth,
          Width        => Made.Width,
          Height       => Made.Height,
          Pictures     => Buffer_Index'Pos (Buffer_Index'Last) + 1,
          References   => Kept_References,
          At_Once      => Named_References,
          Fewer        => True,
          Fields       => False,
          Profile      => Made.Profile'Address,
          Capabilities => Made.Abilities'Address),
         Codec.Account, Result, Reason);
      if Result /= Sessions.Fine then
         Room := Result /= Sessions.No_Room;
         Close (Codec);
      end if;
   end Open;

   procedure Close (Codec : in out VP9_Decoder) is
   begin
      if Codec.Card /= null then
         Sessions.Close (Mine (Codec).Session);
         Free (Codec.Card);
      end if;
   end Close;

   function Fits (Codec : VP9_Decoder) return Boolean is
      H  : Frame_Header renames Codec.Header;
      My : State renames Mine (Codec).all;
   begin
      return not Sessions.Is_Lost (My.Session) and then H.Format = My.Format
        and then (H.Width + Unit - 1) / Unit * Unit = My.Width
        and then (H.Height + Unit - 1) / Unit * Unit = My.Height;
   end Fits;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   --  A slot that no picture in use has, for Codec.Current.
   procedure Choose_Slot (Codec : in out VP9_Decoder) is
      My    : State renames Mine (Codec).all;
      Taken : array (Slot_Number) of Boolean := [others => False];
   begin
      for B in Buffer_Index loop
         if Codec.Pool (B).Users > 0 then
            Taken (My.Slots (B)) := True;
         end if;
      end loop;
      for S in 0 .. Integer'Min (Sessions.Slot_Count (My.Session) - 1, Slot_Number'Last) loop
         if not Taken (S) then
            My.Slots (Codec.Current) := S;
            return;
         end if;
      end loop;
      Codec.Card_Broken := True;
   end Choose_Slot;

   procedure Decode_Picture (Codec : in out VP9_Decoder; Data : Byte_Array; Header_Bytes : Positive) is
      H  : Frame_Header renames Codec.Header;
      My : State renames Mine (Codec).all;

      Colours  : aliased constant Std_VP9_Color_Config :=
        (Flags         => Flag (H.Colour_Range = 1, VP9_Color_Config_Flags_Color_Range),
         Bit_Depth     => Unsigned_8 (H.Format.Depth),
         Subsampling_X => Unsigned_8 (H.Format.Shift_X),
         Subsampling_Y => Unsigned_8 (H.Format.Shift_Y),
         Color_Space   => Unsigned_32 (H.Colour_Space),
         others        => <>);
      Filter   : aliased Std_VP9_Loop_Filter :=
        (Flags                 =>
           Flag (Codec.Delta_Enabled, VP9_Loop_Filter_Flags_Loop_Filter_Delta_Enabled)
           or Flag (H.Delta_Update, VP9_Loop_Filter_Flags_Loop_Filter_Delta_Update),
         Loop_Filter_Level     => Unsigned_8 (H.Filter_Level),
         Loop_Filter_Sharpness => Unsigned_8 (H.Sharpness),
         Update_Ref_Delta      => Unsigned_8 (H.Ref_Update),
         Update_Mode_Delta     => Unsigned_8 (H.Mode_Update),
         others                => <>);
      Segments : aliased Std_VP9_Segmentation :=
        (Flags  =>
           Flag (Codec.Seg_Update_Map, VP9_Segmentation_Flags_Segmentation_Update_Map)
           or Flag (Codec.Seg_Temporal, VP9_Segmentation_Flags_Segmentation_Temporal_Update)
           or Flag (H.Seg_Update_Data, VP9_Segmentation_Flags_Segmentation_Update_Data)
           or Flag (Codec.Seg_Abs, VP9_Segmentation_Flags_Segmentation_Abs_Or_Delta_Update),
         others => <>);
      Bias     : Unsigned_8 := 0;
      Named    : Integer_32_3 := [others => -1];
      List     : Sessions.Reference_List (1 .. Named_References);
      Count    : Natural := 0;
      Place    : Unsigned_32 := 0;
      Result   : Sessions.Verdict;
   begin
      if Codec.Card_Broken then
         return;
      elsif H.Width > My.Width or else H.Height > My.Height or else H.Format /= My.Format then
         --  Frames between key frames may be larger than what the session was made for.
         Codec.Card_Broken := True;
         return;
      end if;
      Choose_Slot (Codec);
      if Codec.Card_Broken then
         return;
      end if;
      for I in Codec.Ref_Delta'Range loop
         Filter.Loop_Filter_Ref_Deltas (I - Codec.Ref_Delta'First) := Integer_8 (Codec.Ref_Delta (I));
      end loop;
      for I in Codec.Mode_Delta'Range loop
         Filter.Loop_Filter_Mode_Deltas (I - Codec.Mode_Delta'First) := Integer_8 (Codec.Mode_Delta (I));
      end loop;
      for I in Codec.Seg_Tree'Range loop
         Segments.Segmentation_Tree_Probs (I - Codec.Seg_Tree'First) := Unsigned_8 (Codec.Seg_Tree (I));
      end loop;
      for I in Codec.Seg_Pred'Range loop
         Segments.Segmentation_Pred_Prob (I - Codec.Seg_Pred'First) := Unsigned_8 (Codec.Seg_Pred (I));
      end loop;
      for S in Codec.Feature_On'Range (1) loop
         for K in Codec.Feature_On'Range (2) loop
            if Codec.Feature_On (S, K) then
               Segments.Feature_Enabled (S) := Segments.Feature_Enabled (S) or 2 ** K;
            end if;
            Segments.Feature_Data (S, K) := Integer_16 (Codec.Feature_Data (S, K));
         end loop;
      end loop;

      if not H.Is_Intra then
         for I in 1 .. Named_References loop
            declare
               B     : constant Buffer_Index := Codec.Slots (H.Ref_Index (I)).Buffer;
               Known : constant Boolean := (for some R of List (1 .. Count) => R.Picture = Picture_Of (B));
            begin
               Named (I - 1) := Integer_32 (My.Slots (B));
               if H.Sign_Bias (I) = 1 then
                  Bias := Bias or 2 ** I;
               end if;
               if not Known then
                  Count := Count + 1;
                  List (Count) :=
                    (Picture => Picture_Of (B), Slot => My.Slots (B), Width => Codec.Pool (B).Width,
                     Height => Codec.Pool (B).Height, others => <>);
               end if;
            end;
         end loop;
      end if;

      Sessions.Begin_Data (My.Session, Result);
      if Result = Sessions.Fine then
         Sessions.Add_Data (My.Session, Data, Place, Result, Start_Code => False);
      end if;
      if Result = Sessions.Fine then
         declare
            About  : aliased constant Std_Decode_VP9_Picture_Info :=
              (Flags                    =>
                 Flag (H.Error_Resilient, Decode_VP9_Picture_Info_Flags_Error_Resilient_Mode)
                 or Flag (H.Intra_Only, Decode_VP9_Picture_Info_Flags_Intra_Only)
                 or Flag (H.Allow_HP, Decode_VP9_Picture_Info_Flags_Allow_High_Precision_Mv)
                 or Flag (H.Refresh_Context, Decode_VP9_Picture_Info_Flags_Refresh_Frame_Context)
                 or Flag (H.Parallel_Mode, Decode_VP9_Picture_Info_Flags_Frame_Parallel_Decoding_Mode)
                 or Flag (Codec.Seg_Enabled, Decode_VP9_Picture_Info_Flags_Segmentation_Enabled)
                 or Flag (H.Show_Frame, Decode_VP9_Picture_Info_Flags_Show_Frame)
                 or Flag (H.Use_Prev_MVs, Decode_VP9_Picture_Info_Flags_Use_Prev_Frame_Mvs),
               Profile                  => Unsigned_32 (H.Profile),
               Frame_Type               => (if H.Key then 0 else 1),
               Frame_Context_Idx        => Unsigned_8 (H.Coded_Context),
               Reset_Frame_Context      => Unsigned_8 (H.Reset_Context),
               Refresh_Frame_Flags      => Unsigned_8 (H.Refresh_Flags),
               Ref_Frame_Sign_Bias_Mask => Bias,
               Interpolation_Filter     => Unsigned_32 (H.Interp_Filter),
               Base_Q_Idx               => Unsigned_8 (H.Base_Q),
               Delta_Q_Y_Dc             => Integer_8 (H.Delta_Y_DC),
               Delta_Q_Uv_Dc            => Integer_8 (H.Delta_UV_DC),
               Delta_Q_Uv_Ac            => Integer_8 (H.Delta_UV_AC),
               Tile_Cols_Log2           => Unsigned_8 (H.Tile_Cols_Log2),
               Tile_Rows_Log2           => Unsigned_8 (H.Tile_Rows_Log2),
               Color_Config             => Colours'Address,
               Loop_Filter              => Filter'Address,
               Segmentation             => Segments'Address,
               others                   => <>);
            Detail : aliased constant Video_Decode_VP9_Picture_Info :=
              (Std_Picture_Info            => About'Address,
               Reference_Name_Slot_Indices => Named,
               Uncompressed_Header_Offset  => Place,
               Compressed_Header_Offset    => Place + Unsigned_32 (Header_Bytes),
               Tiles_Offset                => Place + Unsigned_32 (Header_Bytes + H.Header_Size),
               others                      => <>);
         begin
            Sessions.Decode
              (My.Session,
               (Picture => Picture_Of (Codec.Current), Slot => My.Slots (Codec.Current), Width => H.Width,
                Height => H.Height, others => <>),
               False, List (1 .. Count), Detail'Address, Result);
         end;
      end if;
      if Result = Sessions.Fine and then H.Show_Frame then
         Sessions.Send_Back (My.Session, Picture_Of (Codec.Current), Result);
      end if;
      Judge (Codec, Result);
   end Decode_Picture;

   procedure Fetch
     (Codec : in out VP9_Decoder; Index : Buffer_Index; Samples : out System.Address; Status : out Status_Code)
   is
      Result : Sessions.Verdict;
   begin
      Samples := System.Null_Address;
      Status := Io_Error;
      if Codec.Card_Broken then
         return;
      end if;
      Sessions.Fetch (Mine (Codec).Session, Picture_Of (Index), Samples, Result);
      if Result = Sessions.Fine then
         Status := Ok;
      elsif Result = Sessions.Damaged then
         Status := Malformed;
      else
         Codec.Card_Broken := True;
      end if;
   end Fetch;

   procedure Hand_Out
     (Codec   : in out VP9_Decoder;
      Index   : Buffer_Index;
      Samples : System.Address;
      Output  : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer)
   is
      use type Buffers.Late_Access;
      My     : State renames Mine (Codec).all;
      Stride : constant Unsigned_64 := Unsigned_64 (My.Width) * (if My.Format.Depth = 8 then 1 else 2);
      Shape  : constant Kept_Pictures.Geometry :=
        (Layout => Output,
         Luma   => 0,
         Chroma => Unsigned_64 (My.Height) * Stride,
         Stride => Stride,
         Shift  => (if My.Format.Depth = 8 then 0 else 16 - My.Format.Depth));
      Kept   : Buffers.Late_Access;
   begin
      Sessions.Keep (My.Session, Picture_Of (Index), Shape, Kept);
      if Kept /= null then
         Storage.Attach (Kept);
      else
         Kept_Pictures.Copy (Samples, Shape, Storage.Data.all);
      end if;
   end Hand_Out;

end Videolib.Internal.Codecs.VP9.Card;

--  @summary
--  Where the pictures of an H.264 byte stream start.
--  @description
--  Rec. ITU-T H.264: the parameter sets (7.3.2.1, 7.3.2.2) and the beginning of slice headers (7.3.3), as far as they
--  tell the first slice of a picture from others (7.4.1.2.4). It works without the H.264 decoder, which a build may
--  leave out.
package Videolib.Internal.AVC_Pictures is

   --  Values of offset_for_ref_frame.
   type Offset_List is array (Positive range 1 .. 255) of Integer;

   --  What a sequence parameter set says.
   --  @field Known Whether it arrived.
   --  @field Split Whether the colour planes are coded apart.
   --  @field Frame_Bits Bits of frame_num.
   --  @field Order_Type pic_order_cnt_type.
   --  @field Order_Bits Bits of pic_order_cnt_lsb.
   --  @field Order_Fixed delta_pic_order_always_zero_flag.
   --  @field Order_Between offset_for_non_ref_pic.
   --  @field Order_Below offset_for_top_to_bottom_field.
   --  @field Order_Count num_ref_frames_in_pic_order_cnt_cycle.
   --  @field Order_Offsets offset_for_ref_frame.
   --  @field Grey Whether pictures have no chroma of their own: ChromaArrayType 0.
   --  @field Frames_Only frame_mbs_only_flag.
   --  @field Width The cropped width.
   --  @field Height The cropped height.
   --  @field Aspect_Width The sample aspect ratio, 0 when it is not told.
   --  @field Aspect_Height Its other part.
   --  @field Units num_units_in_tick, 0 without timing.
   --  @field Scale time_scale.
   type Sequence_Set is record
      Known         : Boolean := False;
      Split         : Boolean := False;
      Frame_Bits    : Positive range 4 .. 16 := 4;
      Order_Type    : Natural range 0 .. 2 := 2;
      Order_Bits    : Positive range 4 .. 16 := 4;
      Order_Fixed   : Boolean := False;
      Order_Between : Integer := 0;
      Order_Below   : Integer := 0;
      Order_Count   : Natural range 0 .. 255 := 0;
      Order_Offsets : Offset_List := [others => 0];
      Grey          : Boolean := False;
      Frames_Only   : Boolean := True;
      Width         : Natural := 0;
      Height        : Natural := 0;
      Aspect_Width  : Natural := 0;
      Aspect_Height : Natural := 0;
      Units         : Natural_64 := 0;
      Scale         : Natural_64 := 0;
   end record;

   --  What the beginning of a slice header needs of a sequence parameter set.
   --  @field Known Whether it arrived.
   --  @field Split As in Sequence_Set.
   --  @field Frame_Bits As there.
   --  @field Order_Type As there.
   --  @field Order_Bits As there.
   --  @field Order_Fixed As there.
   --  @field Frames_Only As there.
   type Brief_Set is record
      Known       : Boolean := False;
      Split       : Boolean := False;
      Frame_Bits  : Positive range 4 .. 16 := 4;
      Order_Type  : Natural range 0 .. 2 := 2;
      Order_Bits  : Positive range 4 .. 16 := 4;
      Order_Fixed : Boolean := False;
      Frames_Only : Boolean := True;
   end record;

   --  Shorten a sequence parameter set.
   --  @param Set The set.
   --  @return What a slice header needs of it.
   function Brief (Set : Sequence_Set) return Brief_Set is
     (Set.Known, Set.Split, Set.Frame_Bits, Set.Order_Type, Set.Order_Bits, Set.Order_Fixed, Set.Frames_Only);

   --  What a picture parameter set says.
   --  @field Known Whether it arrived.
   --  @field Sequence The sequence parameter set it refers to.
   --  @field Order_Present bottom_field_pic_order_in_frame_present_flag.
   --  @field Redundant redundant_pic_cnt_present_flag.
   --  @field First_List num_ref_idx_l0_default_active_minus1 + 1.
   --  @field Second_List The same of list 1.
   --  @field Weighted weighted_pred_flag.
   --  @field Weighted_Pairs Whether weighted_bipred_idc is 1.
   type Picture_Set is record
      Known          : Boolean := False;
      Sequence       : Natural range 0 .. 31 := 0;
      Order_Present  : Boolean := False;
      Redundant      : Boolean := False;
      First_List     : Positive range 1 .. 32 := 1;
      Second_List    : Positive range 1 .. 32 := 1;
      Weighted       : Boolean := False;
      Weighted_Pairs : Boolean := False;
   end record;

   type Sequence_Sets is array (Natural range 0 .. 31) of Sequence_Set;
   type Brief_Sets is array (Natural range 0 .. 31) of Brief_Set;
   type Picture_Sets is array (Natural range 0 .. 255) of Picture_Set;

   --  The parameter sets that arrived.
   --  @field Sequences Sequence parameter sets.
   --  @field Subsets Subset sequence parameter sets, for the higher layers of scalable video.
   --  @field Pictures Picture parameter sets.
   type Set_Store is limited record
      Sequences : Sequence_Sets;
      Subsets   : Brief_Sets;
      Pictures  : Picture_Sets;
   end record;

   --  The beginning of a slice header.
   --  @field Known Whether it could be read.
   --  @field Intra Whether the slice is an I slice.
   --  @field Kind slice_type modulo 5.
   --  @field Set pic_parameter_set_id.
   --  @field Frame frame_num.
   --  @field Field field_pic_flag.
   --  @field Bottom bottom_field_flag.
   --  @field IDR Whether it belongs to an IDR picture.
   --  @field IDR_Id idr_pic_id.
   --  @field Order pic_order_cnt_lsb.
   --  @field Order_Range Where Order starts again at 0; 0 when the stream counts in another way.
   --  @field Order_Bottom delta_pic_order_cnt_bottom.
   --  @field Order_0 delta_pic_order_cnt [0].
   --  @field Order_1 delta_pic_order_cnt [1].
   --  @field Reference nal_ref_idc.
   --  @field Redundant Whether it belongs to a redundant picture.
   type Slice_Start is record
      Known        : Boolean := False;
      Intra        : Boolean := False;
      Kind         : Natural range 0 .. 4 := 0;
      Set          : Natural range 0 .. 255 := 0;
      Frame        : Natural := 0;
      Field        : Boolean := False;
      Bottom       : Boolean := False;
      IDR          : Boolean := False;
      IDR_Id       : Natural := 0;
      Order        : Natural := 0;
      Order_Range  : Natural := 0;
      Order_Bottom : Integer := 0;
      Order_0      : Integer := 0;
      Order_1      : Integer := 0;
      Reference    : Natural := 0;
      Redundant    : Boolean := False;
   end record;

   --  Read a sequence parameter set, or a subset sequence parameter set (type 15).
   --  @param Sets The store.
   --  @param Unit The NAL unit from its header byte on.
   --  @param Id Where it was put.
   --  @param Good Whether it could be read; the store is unchanged otherwise.
   procedure Read_Sequence_Set (Sets : in out Set_Store; Unit : Byte_Array; Id : out Natural; Good : out Boolean);

   --  Read a picture parameter set.
   --  @param Sets The store.
   --  @param Unit The NAL unit from its header byte on.
   --  @param Good Whether it could be read; the store is unchanged otherwise.
   procedure Read_Picture_Set (Sets : in out Set_Store; Unit : Byte_Array; Good : out Boolean);

   --  Read the beginning of a slice.
   --  @param Sets The store.
   --  @param Unit The NAL unit from its header byte on: type 1, 2 or 5.
   --  @return What it says; not Known without its parameter sets.
   function Read_Slice (Sets : Set_Store; Unit : Byte_Array) return Slice_Start;

   --  Whether a unit is a slice of a higher layer of scalable video: type 20 with svc_extension_flag.
   --  @param Unit The NAL unit from its header byte on.
   --  @return True when it is.
   function Is_Layer_Slice (Unit : Byte_Array) return Boolean is
     (Unit'Length > 5 and then Natural (Unit (Unit'First)) mod 32 = 20
      and then Natural (Unit (Byte_Offset'Succ (Unit'First))) >= 128);

   --  The layer of such a slice.
   --  @param Unit The NAL unit from its header byte on.
   --  @return dependency_id * 16 + quality_id.
   function Layer_Of (Unit : Byte_Array) return Natural is
     (Natural (Unit (Byte_Offset'Succ (Byte_Offset'Succ (Unit'First)))) mod 128);

   --  Read the beginning of such a slice.
   --  @param Sets The store.
   --  @param Unit The NAL unit from its header byte on.
   --  @return What it says; not Known without its parameter sets.
   function Read_Layer_Slice (Sets : Set_Store; Unit : Byte_Array) return Slice_Start;

   --  Whether the order of the pictures counts from 0 again after the picture of a slice though it is no IDR picture
   --  (memory_management_control_operation 5, 8.2.1).
   --  @param Sets The store.
   --  @param Unit The NAL unit from its header byte on; also a slice of the lowest quality of a higher layer.
   --  @return True when it does; False as well when the header can't be read.
   function Restarts_Order (Sets : Set_Store; Unit : Byte_Array) return Boolean;

   --  Whether a slice starts another primary picture than the one before it (7.4.1.2.4).
   --  @param Before The slice before; Known.
   --  @param Next The slice; Known and not Redundant.
   --  @return True for another picture.
   function Starts_Picture (Before, Next : Slice_Start) return Boolean;

   --  Whether a picture is the second field of the frame that another one started.
   --  @param First A slice of the first picture.
   --  @param Next A slice of the next one.
   --  @return True when both are fields of one frame.
   function Completes_Frame (First, Next : Slice_Start) return Boolean is
     (First.Field and then Next.Field and then not Next.IDR and then First.Bottom /= Next.Bottom
      and then First.Frame = Next.Frame and then (First.Reference = 0) = (Next.Reference = 0));

   --  Whether a supplemental enhancement information unit announces a recovery point (D.1.8).
   --  @param Unit The NAL unit from its header byte on.
   --  @return True when one of its messages does.
   function Has_Recovery_Point (Unit : Byte_Array) return Boolean;

end Videolib.Internal.AVC_Pictures;

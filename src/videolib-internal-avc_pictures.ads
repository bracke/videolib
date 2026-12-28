--  @summary
--  Where the pictures of an H.264 byte stream start.
--  @description
--  Rec. ITU-T H.264: the parameter sets (7.3.2.1, 7.3.2.2) and the beginning of slice headers (7.3.3), as far as they
--  tell the first slice of a picture from others (7.4.1.2.4). It works without the H.264 decoder, which a build may
--  leave out.
package Videolib.Internal.AVC_Pictures is

   --  What a sequence parameter set says.
   --  @field Known Whether it arrived.
   --  @field Split Whether the colour planes are coded apart.
   --  @field Frame_Bits Bits of frame_num.
   --  @field Order_Type pic_order_cnt_type.
   --  @field Order_Bits Bits of pic_order_cnt_lsb.
   --  @field Order_Fixed delta_pic_order_always_zero_flag.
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
      Frames_Only   : Boolean := True;
      Width         : Natural := 0;
      Height        : Natural := 0;
      Aspect_Width  : Natural := 0;
      Aspect_Height : Natural := 0;
      Units         : Natural_64 := 0;
      Scale         : Natural_64 := 0;
   end record;

   --  What a picture parameter set says.
   --  @field Known Whether it arrived.
   --  @field Sequence The sequence parameter set it refers to.
   --  @field Order_Present bottom_field_pic_order_in_frame_present_flag.
   --  @field Redundant redundant_pic_cnt_present_flag.
   type Picture_Set is record
      Known         : Boolean := False;
      Sequence      : Natural range 0 .. 31 := 0;
      Order_Present : Boolean := False;
      Redundant     : Boolean := False;
   end record;

   type Sequence_Sets is array (Natural range 0 .. 31) of Sequence_Set;
   type Picture_Sets is array (Natural range 0 .. 255) of Picture_Set;

   --  The parameter sets that arrived.
   type Set_Store is limited record
      Sequences : Sequence_Sets;
      Pictures  : Picture_Sets;
   end record;

   --  The beginning of a slice header.
   --  @field Known Whether it could be read.
   --  @field Intra Whether the slice is an I slice.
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

   --  Read a sequence parameter set.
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

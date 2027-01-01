with Interfaces;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Codecs;
with Videolib.Internal.Encoders.AVC_Writing;
with Videolib.Tracks;

--  @summary
--  What stands before the pictures of an H.264 stream, for the encoder on the processor and the one on the graphics
--  card: levels, parameter sets and the record that containers keep them in.
package Videolib.Internal.Encoders.AVC_Headers is

   use Interfaces;

   Number_Bits : constant := 8;       --  of frame_num
   Order_Bits  : constant := 10;      --  of pic_order_cnt_lsb

   --  Table 7-1: reference pictures have a nal_ref_idc above 0 in bits 5 and 6.
   IDR_Unit   : constant := 16#65#;
   SPS_Unit   : constant := 16#67#;
   PPS_Unit   : constant := 16#68#;
   Kept_Unit  : constant := 16#41#;     --  a reference
   Other_Unit : constant := 16#01#;

   function Profile_Code (P : AVC_Profile) return Positive is
     (case P is when Baseline => 66, when Main => 77, when High => 100);
   --  A Baseline stream has none of what other profiles lack, a Main stream says that it is one.
   function Constraints (P : AVC_Profile) return Unsigned_8 is
     (case P is when Baseline => 16#C0#, when Main => 16#40#, when High => 0);

   --  How a stream is made.
   --  @field Width_MBs The size in macroblocks. @field Height_MBs The same.
   --  @field Most_References How many pictures are kept to predict from.
   --  @field Reordering How many may come before one that is shown earlier.
   --  @field Between Whether pictures are predicted from both sides.
   --  @field Set_Id The number of its parameter sets.
   type Shape is record
      Width_MBs       : Positive := 1;
      Height_MBs      : Positive := 1;
      Most_References : Positive := 1;
      Reordering      : Natural := 0;
      Between         : Boolean := False;
      Set_Id          : Natural range 0 .. 1 := 0;
   end record;

   --  Whether H.264 can be made of such pictures: Ok, or why not, which Env is told.
   procedure Check
     (Want : Plan; Like : Videolib.Frames.Frame_Info; Env : in out Codecs.Environment; Status : out Status_Code);

   --  The quantiser of pictures that are predicted from earlier ones.
   function Quantiser_For (Quality : Positive) return Natural;

   --  That of the encoder on the processor.
   function Shape_Of (Want : Plan; Like : Videolib.Frames.Frame_Info) return Shape;

   --  The lowest level that allows the pictures; 0 if none does.
   function Level_For (Want : Plan; S : Shape) return Natural;

   --  What the video usability information tells: whether there is an aspect ratio, whether there are times, and the
   --  place of chroma samples, 0 where it is the usual one.
   function Has_Aspect (Like : Videolib.Frames.Frame_Info) return Boolean is
     (Like.Aspect_Known and then Like.Sample_Aspect.Numerator in 1 .. 65_535
      and then Like.Sample_Aspect.Denominator <= 65_535);
   function Is_Timed (Want : Plan) return Boolean is
     (Want.Rate_Known and then Want.Rate.Numerator < 2 ** 30 and then Want.Rate.Denominator < 2 ** 30);
   function Site_Of (C : Videolib.Colour.Colour_Description) return Natural;

   --  Parameter sets, each a NAL unit.
   type Set_List is array (Positive range <>) of Byte_Lists.Byte_List;

   --  Write the two sets of a stream; W is a writer to do it with.
   procedure Write_Sets
     (W        : in out AVC_Writing.Bit_Writer;
      Want     : Plan;
      Like     : Videolib.Frames.Frame_Info;
      S        : Shape;
      Level    : Positive;
      Sequence : in out Byte_Lists.Byte_List;
      Pictures : in out Byte_Lists.Byte_List);

   --  Describe the stream: codec, pixel format, colours, and the record with the sets (ISO/IEC 14496-15, 5.3.3.1).
   procedure Describe
     (Track     : in out Videolib.Tracks.Track_Info;
      Want      : Plan;
      Like      : Videolib.Frames.Frame_Info;
      Level     : Positive;
      Sequences : Set_List;
      Pictures  : Set_List);

end Videolib.Internal.Encoders.AVC_Headers;

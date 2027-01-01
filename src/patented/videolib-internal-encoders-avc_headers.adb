with Ada.Numerics.Long_Elementary_Functions;
with Videolib.Diagnostics;
with Videolib.Internal.Encoders.Rate_Control;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Muxing;
with Videolib.Internal.Picture_Samples;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Encoders.AVC_Headers is

   use Videolib.Internal.Encoders.AVC_Writing;
   use type Byte_Offset;

   procedure Check
     (Want : Plan; Like : Videolib.Frames.Frame_Info; Env : in out Codecs.Environment; Status : out Status_Code)
   is
      procedure Refuse (Detail : String; Answer : Status_Code := Unsupported_Feature) is
      begin
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported, Detail => Detail);
         Status := Answer;
      end Refuse;
   begin
      Status := Ok;
      if Like.Visible_Width mod 2 /= 0 or else Like.Visible_Height mod 2 /= 0 then
         Refuse ("H.264 in 4:2:0 needs an even width and height");
      elsif Picture_Samples.Shape_Of (Like.Layout.Format).Has (4) and then not Want.Drop_Alpha then
         Refuse ("H.264 has no alpha");
      elsif Want.Bit_Rate > 0 and then not Want.Rate_Known then
         Refuse ("a bit rate needs the frame rate", Invalid_Argument);
      end if;
   end Check;

   function Quantiser_For (Quality : Positive) return Natural is
      use Ada.Numerics.Long_Elementary_Functions;
   begin
      return Natural (10.0 + 41.0 * (Long_Float (100 - Natural'Min (100, Quality)) / 100.0) ** 0.6);
   end Quantiser_For;

   function Shape_Of (Want : Plan; Like : Videolib.Frames.Frame_Info) return Shape is
      Between : constant Boolean := Want.Between > 0 and then Want.Profile /= Baseline;
   begin
      return
        (Width_MBs       => (Like.Visible_Width + 15) / 16,
         Height_MBs      => (Like.Visible_Height + 15) / 16,
         Most_References =>
           (if Between then 4
            else (case Want.Effort_Level is when Fast => 1, when Normal => 2, when Best => 4)),
         Reordering      => (if Between then 2 else 0),
         Between         => Between,
         Set_Id          => Boolean'Pos (Want.Second_Sets));
   end Shape_Of;

   ---------------------------------------------------------------------------------------------------------------
   --  Levels (table A-1).

   --  @field Speed MaxMBPS. @field Size MaxFS. @field Held MaxDpbMbs. @field Rate MaxBR in kbit/s, @field Buffer
   --  MaxCPB in kbit.
   type Level_Limit is record
      Code   : Positive;
      Speed  : Positive;
      Size   : Positive;
      Held   : Positive;
      Rate   : Positive;
      Buffer : Positive;
   end record;
   type Level_List is array (Positive range <>) of Level_Limit;
   Limits : constant Level_List :=
     [(10, 1_485, 99, 396, 64, 175), (11, 3_000, 396, 900, 192, 500), (12, 6_000, 396, 2_376, 384, 1_000),
      (13, 11_880, 396, 2_376, 768, 2_000), (20, 11_880, 396, 2_376, 2_000, 2_000),
      (21, 19_800, 792, 4_752, 4_000, 4_000), (22, 20_250, 1_620, 8_100, 4_000, 4_000),
      (30, 40_500, 1_620, 8_100, 10_000, 10_000), (31, 108_000, 3_600, 18_000, 14_000, 14_000),
      (32, 216_000, 5_120, 20_480, 20_000, 20_000), (40, 245_760, 8_192, 32_768, 20_000, 25_000),
      (41, 245_760, 8_192, 32_768, 50_000, 62_500), (42, 522_240, 8_704, 34_816, 50_000, 62_500),
      (50, 589_824, 22_080, 110_400, 135_000, 135_000), (51, 983_040, 36_864, 184_320, 240_000, 240_000),
      (52, 2_073_600, 36_864, 184_320, 240_000, 240_000), (60, 4_177_920, 139_264, 696_320, 240_000, 240_000),
      (61, 8_355_840, 139_264, 696_320, 480_000, 480_000), (62, 16_711_680, 139_264, 696_320, 800_000, 800_000)];

   function Level_For (Want : Plan; S : Shape) return Natural is
      Size : constant Positive := S.Width_MBs * S.Height_MBs;
      Rate : constant Long_Float :=
        (if Want.Rate_Known then Long_Float (Want.Rate.Numerator) / Long_Float (Want.Rate.Denominator) else 30.0);
      Bits : constant Long_Float := Long_Float (Want.Bit_Rate) / 1_000.0;
   begin
      for L of Limits loop
         if Size <= L.Size and then S.Width_MBs ** 2 <= 8 * L.Size and then S.Height_MBs ** 2 <= 8 * L.Size
           and then Long_Float (Size) * Rate <= Long_Float (L.Speed)
           and then Size * S.Most_References <= L.Held
           and then Bits <= Long_Float (L.Rate) and then Bits * Rate_Control.Bucket_Seconds <= Long_Float (L.Buffer)
         then
            return L.Code;
         end if;
      end loop;
      return 0;
   end Level_For;

   ---------------------------------------------------------------------------------------------------------------
   --  Parameter sets.

   function Site_Of (C : Videolib.Colour.Colour_Description) return Natural is
      use Videolib.Colour;
   begin
      return
        (case C.Location is
            when Center_Location => 1, when Top_Left_Location => 2, when Top_Location => 3,
            when Bottom_Left_Location => 4, when Bottom_Location => 5, when others => 0);
   end Site_Of;

   procedure Write_Sequence
     (W : in out Bit_Writer; Want : Plan; Like : Videolib.Frames.Frame_Info; S : Shape; Level : Positive)
   is
      use Videolib.Colour;
      C      : constant Colour_Description := Stills.Colours_Of (Like);
      Right  : constant Natural := 8 * S.Width_MBs - Like.Visible_Width / 2;
      Bottom : constant Natural := 8 * S.Height_MBs - Like.Visible_Height / 2;
      Aspect : Ratio renames Like.Sample_Aspect;
      Shown  : constant Boolean := Has_Aspect (Like);
      Site   : constant Natural := Site_Of (C);
      Timed  : constant Boolean := Is_Timed (Want);
   begin
      Clear (W);
      Reserve (W, 256);
      Put (W, Profile_Code (Want.Profile), 8);
      Put (W, Natural (Constraints (Want.Profile)), 8);
      Put (W, Level, 8);
      Put_UE (W, S.Set_Id);
      if Want.Profile = High then
         Put_UE (W, 1);                          --  4:2:0
         Put_UE (W, 0);
         Put_UE (W, 0);
         Put (W, 0, 2);
      end if;
      Put_UE (W, Number_Bits - 4);
      Put_UE (W, 0);
      Put_UE (W, Order_Bits - 4);
      Put_UE (W, S.Most_References);
      Put_Flag (W, False);
      Put_UE (W, S.Width_MBs - 1);
      Put_UE (W, S.Height_MBs - 1);
      Put_Flag (W, True);                        --  frame_mbs_only_flag
      Put_Flag (W, True);                        --  direct_8x8_inference_flag
      Put_Flag (W, Right > 0 or else Bottom > 0);
      if Right > 0 or else Bottom > 0 then
         Put_UE (W, 0);
         Put_UE (W, Right);
         Put_UE (W, 0);
         Put_UE (W, Bottom);
      end if;
      Put_Flag (W, True);                        --  vui_parameters_present_flag
      Put_Flag (W, Shown);
      if Shown then
         Put (W, 255, 8);
         Put (W, Natural (Aspect.Numerator), 16);
         Put (W, Natural (Aspect.Denominator), 16);
      end if;
      Put_Flag (W, False);
      Put_Flag (W, True);                        --  video_signal_type_present_flag
      Put (W, 5, 3);
      Put_Flag (W, C.Sample_Range = Full_Range);
      Put_Flag (W, True);
      Put (W, Muxing.Code_Of (C.Primaries), 8);
      Put (W, Muxing.Code_Of (C.Transfer), 8);
      Put (W, Muxing.Code_Of (C.Matrix), 8);
      Put_Flag (W, Site > 0);
      if Site > 0 then
         Put_UE (W, Site);
         Put_UE (W, Site);
      end if;
      Put_Flag (W, Timed);
      if Timed then
         Put_Flag (W, False);
         Put (W, Natural (Want.Rate.Denominator), 31);
         Put_Flag (W, False);
         Put (W, 2 * Natural (Want.Rate.Numerator), 31);
         Put_Flag (W, False);
      end if;
      Put_Flag (W, False);
      Put_Flag (W, False);
      Put_Flag (W, False);
      Put_Flag (W, True);                        --  bitstream_restriction_flag
      Put_Flag (W, True);
      Put_UE (W, 0);
      Put_UE (W, 0);
      Put_UE (W, 15);
      Put_UE (W, 15);
      Put_UE (W, S.Reordering);
      Put_UE (W, S.Most_References);
      Finish (W);
   end Write_Sequence;

   procedure Write_Pictures (W : in out Bit_Writer; Want : Plan; S : Shape) is
   begin
      Clear (W);
      Reserve (W, 64);
      Put_UE (W, S.Set_Id);
      Put_UE (W, S.Set_Id);
      Put_Flag (W, Want.Profile /= Baseline);
      Put_Flag (W, False);
      Put_UE (W, 0);
      Put_UE (W, 0);
      Put_UE (W, 0);
      Put_Flag (W, False);
      Put (W, (if S.Between then 2 else 0), 2);
      Put_SE (W, 0);
      Put_SE (W, 0);
      Put_SE (W, 0);
      Put_Flag (W, True);                        --  deblocking_filter_control_present_flag
      Put_Flag (W, False);
      Put_Flag (W, False);
      if Want.Profile = High then
         Put_Flag (W, True);                     --  transform_8x8_mode_flag
         Put_Flag (W, False);
         Put_SE (W, 0);
      end if;
      Finish (W);
   end Write_Pictures;

   procedure Write_Sets
     (W        : in out AVC_Writing.Bit_Writer;
      Want     : Plan;
      Like     : Videolib.Frames.Frame_Info;
      S        : Shape;
      Level    : Positive;
      Sequence : in out Byte_Lists.Byte_List;
      Pictures : in out Byte_Lists.Byte_List)
   is
      --  Store the unit in W without the length before it.
      procedure Take (Header : Unsigned_8; Into : in out Byte_Lists.Byte_List) is
         Unit : Byte_Lists.Byte_List;

         procedure Copy (Data : Byte_Array) is
         begin
            Into.Add (Data (Data'First + 4 .. Data'Last));
         end Copy;
      begin
         Into.Clear;
         Add_Unit (W, Header, True, Unit);
         Unit.Read (Copy'Access);
      end Take;
   begin
      Write_Sequence (W, Want, Like, S, Level);
      Take (SPS_Unit, Sequence);
      Write_Pictures (W, Want, S);
      Take (PPS_Unit, Pictures);
   end Write_Sets;

   procedure Describe
     (Track     : in out Videolib.Tracks.Track_Info;
      Want      : Plan;
      Like      : Videolib.Frames.Frame_Info;
      Level     : Positive;
      Sequences : Set_List;
      Pictures  : Set_List)
   is
      Setup : Byte_Lists.Byte_List;
   begin
      Setup.Add_BE (1, 1);
      Setup.Add_BE (Unsigned_64 (Profile_Code (Want.Profile)), 1);
      Setup.Add_BE (Unsigned_64 (Constraints (Want.Profile)), 1);
      Setup.Add_BE (Unsigned_64 (Level), 1);
      Setup.Add_BE (16#FF#, 1);
      Setup.Add_BE (16#E0# + Unsigned_64 (Sequences'Length), 1);
      for Set of Sequences loop
         Setup.Add_BE (Unsigned_64 (Set.Length), 2);
         Setup.Add_List (Set);
      end loop;
      Setup.Add_BE (Unsigned_64 (Pictures'Length), 1);
      for Set of Pictures loop
         Setup.Add_BE (Unsigned_64 (Set.Length), 2);
         Setup.Add_List (Set);
      end loop;
      if Want.Profile = High then
         Setup.Add_BE (16#FDF8F800#, 4);
      end if;
      Track.Codec := Videolib.AVC;
      Track.Codec_Private.Clear;
      for B of Byte_Array'(Setup.Data) loop
         Track.Codec_Private.Append (B);
      end loop;
      Track.Video.Format_Known := True;
      Track.Video.Bit_Depth := 8;
      Track.Video.Alpha := False;
      Track.Video.Native_Format := Videolib.Pixel_Formats.YUV420_8;
      Track.Video.Colour := Stills.Colours_Of (Like);
   end Describe;

end Videolib.Internal.Encoders.AVC_Headers;

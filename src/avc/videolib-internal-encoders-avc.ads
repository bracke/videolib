with Videolib.Colour;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Encoders.AVC_Pictures;
with Videolib.Internal.Encoders.AVC_Slices;
with Videolib.Internal.Encoders.AVC_Writing;
with Videolib.Internal.Encoders.Lookahead;
with Videolib.Internal.Encoders.Rate_Control;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Memory_Budget;

--  @summary
--  H.264 (Rec. ITU-T H.264): Baseline, Main and High profile, 8 bits, 4:2:0, frames.
--  @description
--  Pictures come in groups that end with one predicted from earlier pictures only; those between, if there are any,
--  are predicted from both sides, the middle one of three first, as it serves the other two. Every picture is one
--  slice with one quantiser. Its macroblocks are chosen in parallel (AVC_Search), then written, then filtered.
package Videolib.Internal.Encoders.AVC is

   type AVC_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out AVC_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out AVC_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out AVC_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out AVC_Encoder);

   overriding function Reordering (Coder : AVC_Encoder) return Natural;

   overriding function Uses_Workers (Coder : AVC_Encoder) return Boolean is (True);

private

   use Videolib.Internal.Encoders.AVC_Pictures;

   --  A picture that waits to be coded.
   type Input is limited record
      Picture : aliased Stills.Still;
      Small   : aliased Lookahead.Sketch;
      Costs   : Lookahead.Costs;
      Number  : Natural_64 := 0;
      Cut     : Boolean := False;        --  nothing like the one before
   end record;
   type Input_Access is access Input;
   Most_Inputs : constant := 5;
   type Input_Array is array (Positive range 1 .. Most_Inputs) of Input_Access;

   Most_Pictures : constant := 5;
   type Picture_Array is array (Positive range 1 .. Most_Pictures) of Picture_Access;

   type Levels_Holder is access Level_Store;
   type State_Set is array (AVC_Slices.Slice_Kind) of Codecs.AVC_Entropy.Context_States;
   type Kind_Flags is array (AVC_Slices.Slice_Kind) of Boolean;

   type AVC_Encoder is new Video_Encoder with record
      Account     : Memory_Budget.Account;
      Reserved    : Byte_Count := 0;
      Want        : Plan;
      Colour      : Videolib.Colour.Colour_Description;
      Width_MBs, Height_MBs : Positive := 1;
      Most_Group  : Positive := 1;                 --  pictures up to the next that is not predicted from both sides
      Most_References : Positive := 1;
      Inputs      : Input_Array;                   --  all there are
      Waiting     : Input_Array;                   --  the first Waiting_Count in the order they are shown in
      Waiting_Count : Natural := 0;
      Last        : Input_Access;                  --  the last one taken in, for the next to be compared with
      Taken       : Natural_64 := 0;
      Pool        : Picture_Array;
      References  : Picture_Array;                 --  the last coded first
      Reference_Count : Natural := 0;
      Levels      : Levels_Holder;
      Last_Key    : Natural_64 := 0;
      Any_Key     : Boolean := False;
      Key_Number  : Natural := 0;                  --  idr_pic_id
      Number      : Natural := 0;                  --  frame_num of the next picture
      Serial      : Natural_64 := 0;
      States      : State_Set;
      Seen        : Kind_Flags := [others => False];
      Engine      : AVC_Writing.Arithmetic_Encoder;
      Writer      : AVC_Writing.Bit_Writer;
      Control     : Rate_Control.Controller;
   end record;

   overriding function Reordering (Coder : AVC_Encoder) return Natural is
     (if Coder.Most_Group = 1 then 0 elsif Coder.Most_Group < 4 then 1 else 2);

end Videolib.Internal.Encoders.AVC;

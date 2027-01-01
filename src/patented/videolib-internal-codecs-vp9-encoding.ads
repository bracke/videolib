with Videolib.Frames;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Encoders;
private with Videolib.Internal.Codecs.VP9.Coding_Work;
private with Videolib.Internal.Encoders.Lookahead;
private with Videolib.Internal.Encoders.Rate_Control;
private with Videolib.Internal.Encoders.Stills;

--  @summary
--  Encoding VP9: profile 0, 8 bits, 4:2:0.
--  @description
--  The encoder keeps the state of a decoder of its stream. Pictures are coded in groups: the last of a group first and
--  hidden, then one in its middle if there are many, then the others, predicted from both sides. Hidden frames go into
--  a packet with the next shown one, and are shown in their turn by a frame of one byte; so packets are in the order
--  of the pictures.
package Videolib.Internal.Codecs.VP9.Encoding is

   type VP9_Encoder is new Encoders.Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out VP9_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Encoders.Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out VP9_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Encoders.Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out VP9_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Encoders.Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out VP9_Encoder);

   overriding function Uses_Workers (Coder : VP9_Encoder) return Boolean is (True);

private

   use Videolib.Internal.Encoders;

   --  A picture that waits to be coded.
   type Input is limited record
      Picture : aliased Stills.Still;
      Small   : aliased Lookahead.Sketch;
      Costs   : Lookahead.Costs;
      Number  : Natural_64 := 0;
      Cut     : Boolean := False;        --  nothing like the one before
   end record;
   type Input_Access is access Input;
   Largest_Group : constant := 8;
   type Input_Array is array (Positive range 1 .. Largest_Group + 1) of Input_Access;

   --  Slots 0 to 2 hold the last pictures at ends of groups, 3 one from the middle, and 4 the last of the others.
   Anchors : constant := 3;
   Slots   : constant := 5;
   type Held_Picture is record
      Planes : Coding_Work.Reference_Access;
      Number : Natural_64 := 0;
      Valid  : Boolean := False;
   end record;
   type Held_List is array (Natural range 0 .. Slots - 1) of Held_Picture;
   type Reference_Pool is array (Positive range 1 .. Slots + 1) of Coding_Work.Reference_Access;

   type Work_Access is access Coding_Work.Work_Frame;
   type Size_List is array (Positive range 1 .. 8) of Byte_Count;

   type VP9_Encoder is new Encoders.Video_Encoder with record
      Account       : Memory_Budget.Account;
      Reserved      : Byte_Count := 0;
      Want          : Plan;
      Most_Group    : Positive := 1;
      Inputs        : Input_Array;                   --  all there are
      Waiting       : Input_Array;                   --  the first Waiting_Count in the order they are shown in
      Waiting_Count : Natural := 0;
      Last          : Input_Access;
      Taken         : Natural_64 := 0;
      Last_Key      : Natural_64 := 0;
      Any_Key       : Boolean := False;
      Work          : Work_Access;
      Trial         : Plane_Set;                     --  the picture before filters are tried on it
      Pool          : Reference_Pool;
      Held          : Held_List;
      Level         : Natural := 0;                  --  of the last filter
      Unit          : Byte_Lists.Byte_List;          --  frames that go into the next packet
      Sizes         : Size_List := [others => 0];
      Frames        : Natural := 0;
      Control       : Rate_Control.Controller;
   end record;

end Videolib.Internal.Codecs.VP9.Encoding;

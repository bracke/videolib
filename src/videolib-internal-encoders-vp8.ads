with Videolib.Internal.Codecs.VP8_Common;
with Videolib.Internal.Encoders.Bool_Writing;
with Videolib.Internal.Encoders.Lookahead;
with Videolib.Internal.Encoders.Rate_Control;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Encoders.VP8_Search;
with Videolib.Internal.Memory_Budget;

--  @summary
--  VP8 (RFC 6386): version 0, 8 bits, 4:2:0.
--  @description
--  Every picture is shown and predicted from the last one, from the golden picture, which is a better one every now and
--  then, or from the golden one before. Macroblocks are chosen in parallel (VP8_Search), then written with the
--  probabilities that suit them, then filtered.
package Videolib.Internal.Encoders.VP8 is

   type VP8_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out VP8_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out VP8_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out VP8_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out VP8_Encoder);

   overriding function Uses_Workers (Coder : VP8_Encoder) return Boolean is (True);

private

   use Videolib.Internal.Codecs.VP8_Common;

   type Input is limited record
      Picture : aliased Stills.Still;
      Small   : aliased Lookahead.Sketch;
   end record;
   type Input_Pair is array (Natural range 0 .. 1) of Input;

   type Reference_Pool is array (Positive range 1 .. 4) of VP8_Search.Reference_Access;
   type Work_Access is access VP8_Search.Work_Picture;
   type Partition_Set is array (Natural range 0 .. 7) of Bool_Writing.Bool_Encoder;

   type VP8_Encoder is new Video_Encoder with record
      Account    : Memory_Budget.Account;
      Reserved   : Byte_Count := 0;
      Want       : Plan;
      Width, Height : Positive := 1;
      Inputs     : Input_Pair;                      --  picture N is in N mod 2
      Taken      : Natural_64 := 0;
      Last_Key   : Natural_64 := 0;
      Golden_At  : Natural_64 := 0;                 --  when it was last replaced
      Work       : Work_Access;
      Trial      : Plane;                           --  luma to try filters on
      Pool       : Reference_Pool;
      References : VP8_Search.Reference_Set;        --  last, golden and alternate
      Probs      : Entropy;
      Level      : Natural := 0;                    --  of the last filter
      Header     : Bool_Writing.Bool_Encoder;
      Partitions : Partition_Set;
      Control    : Rate_Control.Controller;
      --  Probabilities of the last picture that was predicted.
      Inter, Of_Last, Of_Golden : Bool_Writing.Probability := 128;
      Skipped    : Bool_Writing.Probability := 128;
   end record;

end Videolib.Internal.Encoders.VP8;

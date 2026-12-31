with Videolib.Internal.Encoders.AVC_Card_Sessions;
with Videolib.Internal.Encoders.Stills;
with Videolib.Internal.Memory_Budget;

--  The encoder behind AVC_Card: the order of the pictures, and what to do when the card stops working.
--
--  A picture is a key picture, or predicted from earlier ones, or one of the two between such pictures. Packets are
--  given on when those of the pictures that are shown before have come too. So whatever happens to the card, the
--  pictures that are still missing are the last ones, and the encoder on the processor goes on with them.
package Videolib.Internal.Encoders.AVC_Card_Coding is

   type Card_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out Card_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out Card_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out Card_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out Card_Encoder);

   overriding function Reordering (Coder : Card_Encoder) return Natural;
   overriding function On_Card (Coder : Card_Encoder) return Boolean;
   overriding function Uses_Workers (Coder : Card_Encoder) return Boolean is (True);

private

   --  The most pictures that have come and whose packets have not been given on: those under way, those of a group
   --  that wait for its last one, and those that wait for the group to begin.
   Group_Size : constant := 3;
   Most_Held  : constant := AVC_Card_Sessions.Most_Under_Way + 2 * Group_Size;

   type Held_Picture is limited record
      Frame  : Videolib.Frames.Frame;
      Number : Natural_64 := 0;
      Order  : Natural := 0;                            --  counted from the last key picture
      Part   : AVC_Card_Sessions.Role := AVC_Card_Sessions.Forward;
      Ends   : Boolean := False;                        --  the last of its group to be coded
      Done   : Boolean := False;                        --  Data is there
      Data   : Byte_Lists.Byte_List;
   end record;
   type Held_Array is array (Natural range 0 .. Most_Held - 1) of Held_Picture;

   type Card_Encoder is new Video_Encoder with record
      Session  : AVC_Card_Sessions.Session;
      Active   : Boolean := False;                      --  Session is open
      Software : Encoder_Access := null;                --  what goes on without the card
      Base     : Natural_64 := 0;                       --  the first picture it got
      Want     : Plan;
      Like     : Videolib.Frames.Frame_Info;
      Track    : Videolib.Tracks.Track_Info;            --  as it was given
      Spare    : Boolean := False;                      --  whether the stream has parameter sets for Software
      Delay_By : Natural := 0;
      Taken    : Natural_64 := 0;
      Picture  : Stills.Still;
      Account  : Memory_Budget.Account;
      Reserved : Byte_Count := 0;
      Held     : Held_Array;                            --  a ring in the order of coding, then those that wait
      First    : Natural := 0;                          --  the oldest
      Sent     : Natural := 0;                          --  how many were given to the card
      Count    : Natural := 0;                          --  how many there are
   end record;

   overriding function Reordering (Coder : Card_Encoder) return Natural is
     (if Coder.Software /= null and then not Coder.Spare then Coder.Software.Reordering else Coder.Delay_By);
   overriding function On_Card (Coder : Card_Encoder) return Boolean is (Coder.Active);

end Videolib.Internal.Encoders.AVC_Card_Coding;

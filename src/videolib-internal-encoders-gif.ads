with Videolib.Internal.Colour_Reduction;
with Videolib.Internal.Memory_Budget;
with Videolib.Timestamps;

--  Animated GIF through giflib. A picture is stored as it is displayed: upright, with square pixels, in sRGB with 256
--  colours of its own at most, and only the part that changed. How long a picture is shown is known once the next one
--  comes, so packets come one picture later. The private data are the header and the logical screen; a packet is the
--  extensions and the image of a picture.
package Videolib.Internal.Encoders.GIF is

   type GIF_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out GIF_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out GIF_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out GIF_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out GIF_Encoder);

private

   --  Three pictures of RGBA: what the viewer sees before Held, Held, and the one that just came.
   type Canvas_Access is access Byte_Array;
   type Canvases is array (0 .. 2) of Canvas_Access;

   type GIF_Encoder is new Video_Encoder with record
      Account    : Memory_Budget.Account;
      Reserved   : Byte_Count := 0;
      Want       : Plan;
      Width      : Positive := 1;
      Height     : Positive := 1;
      Pictures   : Canvases;
      Work       : Colour_Reduction.Workspace;
      Blank      : Boolean := True;     --  nothing is seen before Held
      Holding    : Boolean := False;
      Held       : Natural_64 := 0;     --  its number
      Held_At    : Tick := 0;           --  its time, and that of the first picture
      Start      : Tick := 0;
      Held_CS    : Tick := 0;           --  hundredths of a second from the first picture to it
      Last_Delay : Tick := 10;
      Number     : Natural_64 := 0;
      Ends       : Tick := 0;           --  when the last picture given ends, if Ends_Known
      Ends_Known : Boolean := False;
      Base       : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Nanoseconds;
   end record;

end Videolib.Internal.Encoders.GIF;

--  Raw video: the planes of the visible part one after the other, rows without padding, in the format of the
--  frames. Two planar formats that files have no names for are interleaved, which changes no sample: 8-bit RGB becomes
--  BGR_24, and 8-bit 4:2:2 with an even width becomes YUYV.
package Videolib.Internal.Encoders.Raw is

   type Raw_Encoder is new Video_Encoder with private;

   overriding procedure Configure
     (Coder  : in out Raw_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code);

   overriding procedure Encode
     (Coder  : in out Raw_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Coder  : in out Raw_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code);

   overriding procedure Close (Coder : in out Raw_Encoder) is null;

private

   type Raw_Encoder is new Video_Encoder with record
      Interleave : Boolean := False;
      Number : Natural_64 := 0;
   end record;

end Videolib.Internal.Encoders.Raw;

with Videolib.Tracks;
with Videolib.Internal.Codecs.Theora_Frames;
with Videolib.Internal.Codecs.Theora_Headers;
with Videolib.Internal.Codecs.Theora_Pictures;

--  @summary
--  The decoder of Theora I and of VP3, which Theora was made of.
--  @description
--  Theora specification of the Xiph.Org Foundation. The three headers of a stream are in the track's private data,
--  their lengths before them as in Matroska. Every packet is one picture; an empty one shows the picture before
--  again.
package Videolib.Internal.Codecs.Theora is

   type Theora_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out Theora_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out Theora_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out Theora_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out Theora_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out Theora_Decoder);

private

   type Setup_Access is access Theora_Headers.Setup;

   type Theora_Decoder is new Codec_Decoder with record
      Track          : Videolib.Tracks.Track_Info;
      Form           : Theora_Frames.Dialect := Theora_Frames.Standard;
      Identity       : Theora_Headers.Identification;
      Tables         : Setup_Access;
      Account        : Memory_Budget.Account;
      Tables_Bytes   : Byte_Count := 0;
      Pictures       : Theora_Pictures.Store;
      Has_Reference  : Boolean := False;
   end record;

end Videolib.Internal.Codecs.Theora;

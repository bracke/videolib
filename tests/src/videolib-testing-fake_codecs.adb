with Ada.Streams;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs;
with Videolib.Internal.Frame_Bridge;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib_Fixtures;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;

package body Videolib.Testing.Fake_Codecs is

   use type Ada.Streams.Stream_Element;

   package Frames renames Videolib.Frames;
   package TS renames Videolib.Timestamps;

   type Delay_Codec is new Videolib.Internal.Codecs.Codec_Decoder with record
      Held : Videolib.Frames.Frame;
   end record;

   overriding procedure Configure
     (Codec  : in out Delay_Codec;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out Delay_Codec;
      Item   : Videolib.Packets.Packet;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out Delay_Codec;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out Delay_Codec; Env : in out Videolib.Internal.Codecs.Environment);

   overriding procedure Close (Codec : in out Delay_Codec);

   function New_Delay return Videolib.Internal.Codecs.Codec_Access;

   overriding procedure Configure
     (Codec  : in out Delay_Codec;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Configure;

   overriding procedure Decode
     (Codec  : in out Delay_Codec;
      Item   : Videolib.Packets.Packet;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Internal;
      Data    : constant Byte_Array := Videolib.Packets.Payload (Item);
      L       : Videolib.Pixel_Formats.Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Frames.Frame_Info;
   begin
      if Data'Length /= 2 or else Data (Data'First) not in Character'Pos ('P') | Character'Pos ('U') then
         Status := Malformed;
         return;
      end if;
      Videolib.Pixel_Formats.Compute_Layout (Videolib.Pixel_Formats.Gray_8, 1, 1, 8, 1, L, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, L.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Storage.Data (Storage.Data'First) := Data (Data'Last);
      Info.Layout := L;
      Info.Visible_Width := 1;
      Info.Visible_Height := 1;
      Info.Time_Base := Videolib.Packets.Info (Item).Time_Base;
      Info.PTS := (if Data (Data'First) = Character'Pos ('U') then TS.Unknown
                   else Videolib.Packets.Info (Item).PTS);
      if not Frames.Is_Null (Codec.Held) then
         Sink.Emit (Codec.Held);
      end if;
      Codec.Held := Frame_Bridge.Make (Info, Storage);
      Status := Ok;
   end Decode;

   overriding procedure Flush
     (Codec  : in out Delay_Codec;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      if not Frames.Is_Null (Codec.Held) then
         Sink.Emit (Codec.Held);
         Frames.Release (Codec.Held);
      end if;
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out Delay_Codec; Env : in out Videolib.Internal.Codecs.Environment) is
   begin
      Frames.Release (Codec.Held);
   end Reset;

   overriding procedure Close (Codec : in out Delay_Codec) is
   begin
      Frames.Release (Codec.Held);
   end Close;

   function New_Delay return Videolib.Internal.Codecs.Codec_Access is (new Delay_Codec);

   procedure Install is
   begin
      Videolib.Internal.Codecs.Test_Factory := New_Delay'Access;
   end Install;

   procedure Uninstall is
   begin
      Videolib.Internal.Codecs.Test_Factory := null;
   end Uninstall;

   function Timed_File (Times : Millisecond_Array; Kind : Character := 'P'; Key_Every : Positive := 4)
      return Byte_Array
   is
      use Videolib_Fixtures.Matroska;
      use Videolib_Fixtures.Matroska_Set;
      Blocks : Videolib_Fixtures.Builder := UInt (Timestamp_Id, 0);
   begin
      for K in Times'Range loop
         Blocks := Blocks
           & Simple (1, Times (K), From (Byte_Array'[Character'Pos (Kind), Byte ((K - Times'First) mod 256)]),
                     Key => (K - Times'First) mod Key_Every = 0);
      end loop;
      return Videolib_Fixtures.To_Array
        (Wrap ("matroska", Basic_Info & Basic_Tracks (Codec => "V_FAKE_DELAY") & Element (Cluster_Id, Blocks)));
   end Timed_File;

end Videolib.Testing.Fake_Codecs;

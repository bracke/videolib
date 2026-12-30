with Interfaces;
with Videolib.Colour;
with Videolib.Timestamps;
with Videolib.Internal.Codecs.H263_Headers;
with Videolib.Internal.Codecs.MPEG4_Frames;
with Videolib.Internal.Codecs.MPEG4_Headers;
with Videolib.Internal.Codecs.MPEG4_Pictures;
with Videolib.Internal.Codecs.MPEG4_Planes;
with Videolib.Internal.Codecs.MS_Pictures;
with Videolib.Internal.Codecs.WMV_Pictures;

--  @summary
--  The decoder of MPEG-4 Part 2 video, Simple and Advanced Simple Profile, of H.263 and its relatives and of
--  Microsoft's variants of MPEG-4, among them DivX 3 and Windows Media Video 7 and 8.
--  @description
--  A picture that later ones refer to is held until the next of its kind arrives, so that B pictures come before it.
--  Every picture shown takes the earliest time of the packets not yet accounted for: that is right for containers
--  with presentation times, for AVI with its decoding times, and for AVI files that pack a B picture into the packet
--  of the reference before it.
package Videolib.Internal.Codecs.MPEG4 is

   type MPEG4_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out MPEG4_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out MPEG4_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out MPEG4_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out MPEG4_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out MPEG4_Decoder);

   --  The pictures one packet may hold.
   Max_Planes : constant := 8;

   --  @param Codec The decoder.
   --  @return One for each picture of a packet and one held before.
   overriding function Max_Outputs_Per_Packet (Codec : MPEG4_Decoder) return Positive is (Max_Planes + 1);

private

   --  The times of packets whose pictures were not shown yet.
   type Time_Entry is record
      Time, Duration : Videolib.Timestamps.Timestamp;
   end record;
   Max_Times : constant := 32;
   type Time_List is array (1 .. Max_Times) of Time_Entry;

   type Flag_List is array (MPEG4_Pictures.Slot) of Boolean;

   type MPEG4_Decoder is new Codec_Decoder with record
      Track          : Videolib.Tracks.Track_Info;
      --  The pictures are H.263's, and in which form.
      Is_H263        : Boolean := False;
      --  They are Microsoft's.
      Is_Microsoft   : Boolean := False;
      Version        : MS_Pictures.Version := MS_Pictures.Third;
      Kept           : MS_Pictures.Memory;
      --  They are those of Windows Media Video 7 or 8.
      Is_Windows     : Boolean := False;
      Windows_Form   : WMV_Pictures.Version := WMV_Pictures.Seven;
      Windows_Setup  : WMV_Pictures.Settings;
      Windows_Kept   : WMV_Pictures.Memory;
      Form           : H263_Headers.Dialect := H263_Headers.Standard;
      Short          : H263_Headers.Picture_Header;
      Account        : Memory_Budget.Account;
      Current        : MPEG4_Headers.Layer;
      Marks          : MPEG4_Headers.Encoder_Marks;
      Colour         : Videolib.Colour.Colour_Description;
      F              : MPEG4_Frames.Frame_State;
      Parts          : MPEG4_Planes.Part_Access;
      Parts_Bytes    : Byte_Count := 0;

      --  The two references, and whether they hold a picture.
      Older, Newer   : MPEG4_Pictures.Slot := 0;
      Has_Older      : Boolean := False;
      Has_Newer      : Boolean := False;
      --  The newer reference was not shown yet.
      Waiting        : Boolean := False;
      Newer_Key      : Boolean := False;
      --  Whether the upper field of a decoded picture is the earlier one.
      Tops           : Flag_List := [others => True];
      --  No B pictures follow: references are shown at once.
      At_Once        : Boolean := False;

      --  Times of the stream itself, which direct mode needs.
      Seconds        : Interfaces.Integer_64 := 0;
      Last_Seconds   : Interfaces.Integer_64 := 0;
      Newer_Time     : Interfaces.Integer_64 := 0;
      Reference_Gap  : Interfaces.Integer_64 := 0;
      Frame_Time     : Interfaces.Integer_64 := 0;

      Times          : Time_List;
      Time_Count     : Natural range 0 .. Max_Times := 0;
      --  The last one shown, for a picture beyond them.
      Shown          : Time_Entry;
      Time_Base      : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Milliseconds;
      --  Packets that will come without a picture, for those that came with one too many.
      Placeholders   : Natural := 0;
   end record;

end Videolib.Internal.Codecs.MPEG4;

with Interfaces;
with Videolib.Colour;
with Videolib.Timestamps;
with Videolib.Internal.Codecs.VC1_Macroblocks;
with Videolib.Internal.Codecs.VC1_Pictures;

--  @summary
--  The decoder of VC-1 (SMPTE ST 421), which Windows Media Video 9 is.
--  @description
--  A packet holds one frame. In the simple and the main profile it is the bare picture and the container has the
--  sequence header; in the advanced profile start codes divide it into headers, fields and slices, although a
--  container may leave out the first one. A picture that later ones refer to is held until the next of its kind
--  arrives, so that B pictures come before it, and every picture shown takes the earliest time not yet accounted for.
package Videolib.Internal.Codecs.VC1 is

   type VC1_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out VC1_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out VC1_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out VC1_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out VC1_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out VC1_Decoder);

   --  @param Codec The decoder.
   --  @return One for the picture of a packet and one held before.
   overriding function Max_Outputs_Per_Packet (Codec : VC1_Decoder) return Positive is (2);

private

   --  The times of packets whose pictures were not shown yet.
   type Time_Entry is record
      Time, Duration : Videolib.Timestamps.Timestamp;
   end record;
   Max_Times : constant := 32;
   type Time_List is array (1 .. Max_Times) of Time_Entry;

   --  What is shown of a decoded picture. Half_Width and Half_Height: it was coded with half the resolution.
   type Picture_Notes is record
      Key         : Boolean := False;
      Interlaced  : Boolean := False;
      Top_First   : Boolean := True;
      Reduced     : Boolean := False;
      Half_Width  : Boolean := False;
      Half_Height : Boolean := False;
      Luma_Range  : Integer range -1 .. 7 := -1;
      Chroma_Range : Integer range -1 .. 7 := -1;
   end record;
   type Note_List is array (VC1_Pictures.Slot) of Picture_Notes;

   --  A part of a packet: what follows a start code.
   type Unit is record
      Code        : Interfaces.Unsigned_8 := 0;
      First, Last : Byte_Offset := 0;
   end record;
   Max_Units : constant := 600;
   type Unit_List is array (Positive range <>) of Unit;

   type VC1_Decoder is new Codec_Decoder with record
      Track          : Videolib.Tracks.Track_Info;
      Account        : Memory_Budget.Account;
      Colour         : Videolib.Colour.Colour_Description;
      F              : VC1_Macroblocks.Picture_State;
      Flags_Bytes    : Byte_Count := 0;
      Shown_Width    : Natural := 0;
      Shown_Height   : Natural := 0;

      --  The two references, and whether they hold a picture.
      Older, Newer   : VC1_Pictures.Slot := 0;
      Has_Older      : Boolean := False;
      Has_Newer      : Boolean := False;
      --  The newer reference was not shown yet.
      Waiting        : Boolean := False;
      Notes          : Note_List;
      --  RND of the simple and the main profile.
      Rounding       : Boolean := False;

      Times          : Time_List;
      Time_Count     : Natural range 0 .. Max_Times := 0;
      By_Order    : Boolean := False;   --  packets tell only the order of their times
      Shown          : Time_Entry;
      Time_Base      : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Milliseconds;
   end record;

end Videolib.Internal.Codecs.VC1;

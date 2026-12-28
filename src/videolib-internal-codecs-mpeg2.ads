with Videolib.Colour;
with Videolib.Timestamps;
with Videolib.Internal.Codecs.MPEG2_Headers;
with Videolib.Internal.Codecs.MPEG2_Pictures;

--  @summary
--  The decoder of MPEG-1 video (ISO/IEC 11172-2) and MPEG-2 video (Rec. ITU-T H.262), Main and 4:2:2 Profile.
--  @description
--  A picture that later ones refer to is held until the next of its kind arrives, so that B pictures come before it.
--  Every frame shown takes the earliest time of the packets not yet accounted for: that is right for containers with
--  presentation times and for those with decoding times. Two coded fields make one frame, in one packet or in two.
package Videolib.Internal.Codecs.MPEG2 is

   type MPEG2_Decoder is new Codec_Decoder with private;

   overriding procedure Configure
     (Codec  : in out MPEG2_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out MPEG2_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out MPEG2_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out MPEG2_Decoder; Env : in out Environment);

   overriding procedure Close (Codec : in out MPEG2_Decoder);

   --  @param Codec The decoder.
   --  @return True: rows of macroblocks of MPEG-2 are decoded at the same time.
   overriding function Uses_Workers (Codec : MPEG2_Decoder) return Boolean is (True);

   --  The frames one packet may hold.
   Max_Frames : constant := 8;

   --  @param Codec The decoder.
   --  @return One for each frame of a packet, one held before and one of which a field was missing.
   overriding function Max_Outputs_Per_Packet (Codec : MPEG2_Decoder) return Positive is (Max_Frames + 2);

private

   --  The times of packets whose frames were not shown yet.
   type Time_Entry is record
      Time, Duration : Videolib.Timestamps.Timestamp;
   end record;
   Max_Times : constant := 32;
   type Time_List is array (1 .. Max_Times) of Time_Entry;

   --  What is told of a frame when it is shown. Fields is how long, Rate_Numerator 0 if that is not known.
   type Frame_Notes is record
      Key              : Boolean := False;
      Interlaced       : Boolean := False;
      Top_First        : Boolean := True;
      Aspect_Width     : Natural := 0;
      Aspect_Height    : Natural := 0;
      Colour           : Videolib.Colour.Colour_Description;
      Fields           : Positive := 2;
      Rate_Numerator   : Natural := 0;
      Rate_Denominator : Positive := 1;
   end record;
   type Notes_List is array (MPEG2_Pictures.Slot) of Frame_Notes;

   type MPEG2_Decoder is new Codec_Decoder with record
      Track       : Videolib.Tracks.Track_Info;
      Account     : Memory_Budget.Account;
      Current     : MPEG2_Headers.Sequence;
      Pool        : MPEG2_Pictures.Store;
      Notes       : Notes_List;
      --  The group's first B pictures need no reference before it.
      Closed      : Boolean := False;

      --  The two references, and whether they hold a picture.
      Older       : MPEG2_Pictures.Slot := 0;
      Newer       : MPEG2_Pictures.Slot := 0;
      Has_Older   : Boolean := False;
      Has_Newer   : Boolean := False;
      --  The newer reference was not shown yet.
      Waiting     : Boolean := False;
      --  No B pictures follow: references are shown at once.
      At_Once     : Boolean := False;
      Has_B       : Boolean := False;

      --  The coded picture whose header was read last. Usable is False if it is passed over.
      Header      : MPEG2_Headers.Picture_Header;
      Has_Header  : Boolean := False;
      Usable      : Boolean := False;
      Setup       : MPEG2_Pictures.Picture_Setup;
      --  The first field of a frame was decoded, or passed over, and the second is expected.
      Half_Done   : Boolean := False;
      Half_Usable : Boolean := False;
      First_Field : MPEG2_Headers.Picture_Header;

      Times       : Time_List;
      Time_Count  : Natural range 0 .. Max_Times := 0;
      --  The last one shown, for a picture beyond them.
      Shown       : Time_Entry;
      Time_Base   : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Milliseconds;
   end record;

end Videolib.Internal.Codecs.MPEG2;

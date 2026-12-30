with Ada.Containers.Vectors;
with Videolib.Packets;
with Videolib.Tracks;
with Videolib.Internal.Network.Downloads;
with Videolib.Internal.Network.Playlists;

package Videolib.Internal.Network.Segments is

   --  @summary
   --  The packets of one segment in memory.
   --  @description
   --  A segment is an MPEG transport stream, a piece of an MP4 or WebM file behind the section that sets it up, or
   --  bare frames of sound with a time stamp in front (RFC 8216, 3.4). All are read whole. Times are nanoseconds of the
   --  segment's own clock.

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   --  A segment's content: its first track of pictures and of sound, and their packets in file order, with the track
   --  numbers 1 for pictures and 2 for sound, and nanoseconds as time base. When Is_Timed is False, the clock says
   --  nothing about where the segment belongs. When Wraps, the clock has 33 bits of 90 kHz.
   type Content is record
      Container   : Videolib.Container_Kind := Videolib.Unknown_Container;
      Has_Picture : Boolean := False;
      Picture     : Videolib.Tracks.Track_Info;
      Has_Sound   : Boolean := False;
      Sound       : Videolib.Tracks.Track_Info;
      Packets     : Packet_Vectors.Vector;
      Bytes       : Videolib.Byte_Count := 0;
      Is_Timed    : Boolean := True;
      Wraps       : Boolean := False;
   end record;

   --  Read a segment: Ok, Protected_Content, or what is wrong with it.
   procedure Read
     (Data   : in out Videolib.Internal.Network.Downloads.Buffer;
      Item   : out Content;
      Status : out Videolib.Status_Code);

   --  Decrypt Data (First .. Last) in place, which was encrypted as a whole by AES-128 in CBC mode, and take off the
   --  padding: Ok or Malformed.
   procedure Decrypt
     (Data   : in out Videolib.Internal.Network.Downloads.Buffer;
      First  : Videolib.Byte_Offset;
      Key    : Videolib.Internal.Network.Playlists.Vector_16;
      Vector : Videolib.Internal.Network.Playlists.Vector_16;
      Status : out Videolib.Status_Code);

end Videolib.Internal.Network.Segments;

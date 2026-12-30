with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Interfaces;
with Videolib.Colour;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Stream_Forms;
with Videolib.Metadata;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Timestamps;
with Videolib.Tracks;

--  What the writers of all containers have in common. Videolib.Writers finds out what the tracks hold, gives packets
--  their times and brings them in order; a Muxer turns them into the bytes of its container.
package Videolib.Internal.Muxing is


   Second : constant := 1_000_000_000;

   --  A track being written.
   --  @field Info Its description.
   --  @field Form What it holds.
   --  @field Lead How much later than they are heard its packets are timed, in nanoseconds (CodecDelay).
   --  @field First_PTS The earliest time of presentation among the packets known when writing starts, in nanoseconds.
   --  @field First_DTS When the first of them is decoded, in nanoseconds.
   --  @field Skipped How much of the beginning of the first packet is not heard, in nanoseconds.
   --  @field First The bytes of the first packet.
   --  @field Least The shortest time between two of its first packets, in nanoseconds; 0 when unknown.
   --  @field Lasts The duration of its first packet in nanoseconds, 0 when unknown.
   --  @field Steady Whether the packets known then all last as long.
   type Stream is limited record
      Info      : Videolib.Tracks.Track_Info;
      Form      : Stream_Forms.Form;
      Lead      : Tick := 0;
      First_PTS : Tick := 0;
      First_DTS : Tick := 0;
      Skipped   : Tick := 0;
      First     : Byte_Lists.Byte_List;
      Least     : Tick := 0;
      Lasts     : Tick := 0;
      Steady    : Boolean := False;
   end record;

   type Stream_Access is access all Stream;
   package Stream_Vectors is new Ada.Containers.Vectors (Positive, Stream_Access);

   --  A file to carry along.
   type Attached_File is record
      Name       : Ada.Strings.Unbounded.Unbounded_String;
      Media_Type : Ada.Strings.Unbounded.Unbounded_String;
      Data       : Videolib.Tracks.Byte_Vectors.Vector;
   end record;

   package File_Vectors is new Ada.Containers.Vectors (Positive, Attached_File);

   --  How MP4 and QuickTime files are laid out.
   type Layout_Kind is (Index_Last, Index_First, Fragments);

   --  What a file says about itself. The tracks of tags are numbered as in the writer.
   type Movie is record
      Title    : Ada.Strings.Unbounded.Unbounded_String;
      Tags     : Videolib.Metadata.Tag_Vectors.Vector;
      Chapters : Videolib.Metadata.Chapter_Vectors.Vector;
      Files    : File_Vectors.Vector;
      Layout   : Layout_Kind := Index_Last;
   end record;

   type Muxer is limited interface;

   --  Write what stands before the packets.
   procedure Start
     (Item   : in out Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code) is abstract;

   --  Write a packet of the track at Index. Both its times are known; packets come in the order of decoding.
   procedure Put
     (Item   : in out Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code) is abstract;

   --  Write what stands behind them.
   procedure Finish (Item : in out Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code)
   is abstract;

   --  A time in another base, rounded to the nearest; the ends of the range when it is beyond them.
   function Convert (Value : Tick; From, To : Videolib.Timestamps.Time_Base) return Tick;

   --  A time in nanoseconds.
   function Nanoseconds (Value : Tick; From : Videolib.Timestamps.Time_Base) return Tick is
     (Convert (Value, From, Videolib.Timestamps.Nanoseconds));

   --  Write the bytes of a list.
   procedure Send (Target : in out Videolib.Outputs.Output; List : Byte_Lists.Byte_List; Status : out Status_Code);

   --  The four characters that name a video codec in AVI files and the like; empty when it has none.
   function Four_CC (Track : Stream) return String;

   --  A BITMAPINFOHEADER with the headers behind it.
   procedure Add_Bitmap_Header (Track : Stream; Result : in out Byte_Lists.Byte_List);

   --  Whether a track can be described by a WAVEFORMATEX.
   function Has_Wave (Track : Stream) return Boolean;

   --  Its WAVEFORMATEX with the extension.
   procedure Add_Wave (Track : Stream; Result : in out Byte_Lists.Byte_List)
     with Pre => Has_Wave (Track);

   --  The time that each picture has in a file that can't tell times: Numerator / Denominator seconds.
   --  @param Track A track of pictures.
   --  @return The time by the frame rate the track says it has; else the one its first packets show.
   function Period_Of (Track : Stream) return Videolib.Timestamps.Time_Base;

   --  Add a picture. Where decoding can start and the picture lacks the headers of its codec, they come before it.
   --  H.264 has start codes, and so has VC-1 of the advanced profile.
   --  @param Track The track.
   --  @param Data The packet.
   --  @param Key Whether decoding can start here.
   --  @param Result What it is added to; for H.264 it must be empty.
   --  @param Status Ok or Malformed.
   procedure Add_With_Headers
     (Track : Stream; Data : Byte_Array; Key : Boolean; Result : in out Byte_Lists.Byte_List;
      Status : out Status_Code);

   --  Whether a track has uncompressed pictures of red, green and blue.
   function Is_Raw_RGB (Track : Stream) return Boolean;

   --  Add such a picture with three bytes for each pixel.
   --  @param Track The track.
   --  @param Data The picture as the track's description says.
   --  @param Red_First Whether red is stored before blue.
   --  @param Alignment Rows are filled up to a multiple of so many bytes.
   --  @param Bottom_Up Whether the lowest row comes first.
   --  @param Result What it is added to.
   --  @param Status Ok, or Malformed for a picture of another size.
   procedure Add_RGB
     (Track     : Stream;
      Data      : Byte_Array;
      Red_First : Boolean;
      Alignment : Positive;
      Bottom_Up : Boolean;
      Result    : in out Byte_Lists.Byte_List;
      Status    : out Status_Code);

   --  How long a packet of sound lasts, for codecs with a fixed length whatever rounded times say.
   --  @param Track The track.
   --  @return Its samples for each channel.
   function Packet_Samples (Track : Stream) return Positive_64;

   --  How long a packet of sound is heard, in nanoseconds: without what is to be discarded at its end.
   function Heard (Track : Stream; Info : Videolib.Packets.Packet_Info) return Tick;

   --  Add PCM samples in another order of bytes, or 8-bit ones of the other kind.
   --  @param Track The track.
   --  @param Data The samples as Track.Form says.
   --  @param Big_Endian The order to store them in.
   --  @param Unsigned_8 Whether 8-bit samples are to be stored as offset binary; else as two's complement.
   --  @param Result What they are added to.
   procedure Add_PCM
     (Track      : Stream;
      Data       : Byte_Array;
      Big_Endian : Boolean;
      Unsigned_8 : Boolean;
      Result     : in out Byte_Lists.Byte_List);

   --  The text of a subtitle packet: what MP4 puts around it is left out.
   function Text_Of (Track : Stream; Data : Byte_Array) return Byte_Array;

   --  The bits of a number as IEEE 754 stores it.
   function Float_Bits (Value : Long_Float) return Interfaces.Unsigned_64;

   --  The codes of Rec. ITU-T H.273; 2 for what is unknown.
   function Code_Of (Item : Videolib.Colour.Matrix_Coefficients) return Natural;
   function Code_Of (Item : Videolib.Colour.Colour_Primaries) return Natural;
   function Code_Of (Item : Videolib.Colour.Transfer_Characteristics) return Natural;

   --  A language as three letters of ISO 639-2; "und" when it is unknown.
   function Language_Of (Track : Stream) return String
     with Post => Language_Of'Result'Length = 3;

end Videolib.Internal.Muxing;

private with Ada.Containers.Doubly_Linked_Lists;
private with Ada.Containers.Ordered_Multisets;
private with Interfaces;

--  Writes AVI files with the index of OpenDML 1.02, so that they may be larger than 2 GiB. AVI knows no times: pictures
--  follow each other at a fixed rate, and where one is missing an empty chunk takes its place.
package Videolib.Internal.Muxing.AVI is

   type AVI_Muxer is limited new Muxer with private;

   --  Whether the container takes a track: Ok or Unsupported_Codec.
   function Support (Track : Stream) return Status_Code;

   overriding procedure Start
     (Item   : in out AVI_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out AVI_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out AVI_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

private

   use Interfaces;

   --  A chunk of the part under way.
   type Chunk is record
      Track  : Positive := 1;
      Offset : Unsigned_64 := 0;      --  of its header in the file
      Size   : Unsigned_32 := 0;
      Key    : Boolean := False;
   end record;

   package Chunk_Vectors is new Ada.Containers.Vectors (Positive, Chunk);

   --  A part's index of one track.
   type Part_Index is record
      Offset : Unsigned_64 := 0;
      Size   : Unsigned_32 := 0;
      Units  : Unsigned_32 := 0;
   end record;

   package Index_Vectors is new Ada.Containers.Vectors (Positive, Part_Index);

   --  A list lets go of a packet at once; a vector would keep it in the freed place.
   package Packet_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Packets.Packet, Videolib.Packets."=");
   package Time_Sets is new Ada.Containers.Ordered_Multisets (Tick);

   --  @field Held Pictures whose place is not known yet, in the order of decoding.
   --  @field Times The times at which they are shown. The first of them is stored at the first of these times.
   --  @field Unit The time of a unit of the stream: a picture, a sample, a block or a packet.
   --  @field Block The bytes of a unit; 0 when it is a chunk.
   --  @field Units The units written.
   --  @field Start The units before the first chunk.
   --  @field Largest The most bytes of a chunk.
   type Track_State is record
      Unit    : Videolib.Timestamps.Time_Base := (1, 25);
      Block   : Natural := 0;
      Units   : Tick := 0;
      Start   : Tick := 0;
      Started : Boolean := False;
      Largest : Unsigned_64 := 0;
      Parts   : Index_Vectors.Vector;
      Held    : Packet_Lists.List;
      Times   : Time_Sets.Set;
   end record;

   package State_Vectors is new Ada.Containers.Vectors (Positive, Track_State);

   type AVI_Muxer is limited new Muxer with record
      About    : Movie;
      Tracks   : Stream_Vectors.Vector;
      States   : State_Vectors.Vector;
      Chunks   : Chunk_Vectors.Vector;
      Riff_At  : Byte_Count := 0;
      Movi_At  : Byte_Count := 0;
      Parts    : Natural := 0;          --  parts begun
      Frames_1 : Natural_64 := 0;       --  the pictures of the first part
      Header   : Byte_Offset := 0;      --  its bytes
      Shift    : Tick := 0;             --  nanoseconds that all tracks start later, as no time can be negative
   end record;

end Videolib.Internal.Muxing.AVI;

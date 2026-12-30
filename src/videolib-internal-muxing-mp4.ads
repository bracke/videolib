private with Interfaces;

--  Writes MP4 (ISO/IEC 14496-12, 14496-14 and the registered codec mappings) and QuickTime files.
package Videolib.Internal.Muxing.MP4 is

   type MP4_Muxer (Quick_Time : Boolean) is limited new Muxer with private;

   --  Whether the container takes a track: Ok, Unsupported_Codec or Unsupported_Feature.
   function Support (Track : Stream; Quick_Time : Boolean) return Status_Code;

   overriding procedure Start
     (Item   : in out MP4_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out MP4_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out MP4_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

private

   use Interfaces;

   --  A sample, or for PCM as many as Count.
   type Sample is record
      Size   : Unsigned_32 := 0;
      Lasts  : Unsigned_32 := 0;
      Shift  : Integer_32 := 0;       --  from decoding to presentation
      Count  : Unsigned_32 := 1;
      Key    : Boolean := False;
   end record;

   --  Samples of a track that lie behind each other.
   type Chunk is record
      Offset : Unsigned_64 := 0;
      Count  : Unsigned_32 := 0;
   end record;

   package Sample_Vectors is new Ada.Containers.Vectors (Positive, Sample);
   package Chunk_Vectors is new Ada.Containers.Vectors (Positive, Chunk);

   --  @field Scale Its clock's ticks in a second.
   --  @field Started Whether it has a sample.
   --  @field Origin When its first sample is decoded.
   --  @field First The earliest time of presentation.
   --  @field Ends The latest end of one.
   --  @field Last When its last sample is decoded.
   --  @field Lasts How long that is shown, 0 when unknown.
   --  @field Frame The bytes of a PCM frame or a block of ADPCM, 0 for other codecs.
   --  @field Packed The samples that so many bytes hold: 1 for PCM, more for blocks of ADPCM.
   --  @field Data The samples of the fragment under way.
   --  @field Base When the first of them is decoded.
   type Track_State is limited record
      Scale    : Positive_64 := 1;
      Started  : Boolean := False;
      Origin   : Tick := 0;
      First    : Tick := 0;
      Ends     : Tick := 0;
      Last     : Tick := 0;
      Lasts    : Tick := 0;
      Frame    : Natural := 0;
      Packed   : Positive := 1;
      Samples  : Sample_Vectors.Vector;
      Chunks   : Chunk_Vectors.Vector;
      Data     : Byte_Lists.Byte_List;
      Base     : Tick := 0;
   end record;

   type State_Access is access Track_State;
   package State_Vectors is new Ada.Containers.Vectors (Positive, State_Access);

   type MP4_Muxer (Quick_Time : Boolean) is limited new Muxer with record
      About     : Movie;
      Tracks    : Stream_Vectors.Vector;
      States    : State_Vectors.Vector;
      Media_At  : Byte_Count := 0;       --  where the box of the media data starts
      Current   : Natural := 0;          --  the track whose chunk is under way
      Sequence  : Unsigned_64 := 0;      --  fragments written
      Began     : Tick := 0;             --  when the one under way began, in nanoseconds
      Empty     : Boolean := True;       --  whether it has nothing yet
      Has_Picture : Boolean := False;
   end record;

end Videolib.Internal.Muxing.MP4;

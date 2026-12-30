private with Interfaces;

--  Writes Matroska (RFC 9559) and WebM.
package Videolib.Internal.Muxing.Matroska is

   type Matroska_Muxer (Web : Boolean) is limited new Muxer with private;

   --  Whether the container takes a track: Ok, Unsupported_Codec or Unsupported_Feature.
   function Support (Track : Stream; Web : Boolean) return Status_Code;

   overriding procedure Start
     (Item   : in out Matroska_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out Matroska_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out Matroska_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

private

   use Interfaces;

   --  @field Extra What is added to its times so that none is negative, in nanoseconds.
   --  @field Last The time of its last block.
   type Track_State is record
      Extra : Tick := 0;
      Last  : Tick := 0;
   end record;

   package State_Vectors is new Ada.Containers.Vectors (Positive, Track_State);

   --  A place that decoding can start at.
   type Cue is record
      Track    : Positive := 1;
      Time     : Unsigned_64 := 0;
      Cluster  : Unsigned_64 := 0;
      Relative : Unsigned_64 := 0;
   end record;

   package Cue_Vectors is new Ada.Containers.Vectors (Positive, Cue);

   type Place is (Info_Place, Tracks_Place, Chapters_Place, Attachments_Place, Tags_Place, Cues_Place);
   type Place_Array is array (Place) of Byte_Count;

   type Matroska_Muxer (Web : Boolean) is limited new Muxer with record
      Tracks      : Stream_Vectors.Vector;
      States      : State_Vectors.Vector;
      Cues        : Cue_Vectors.Vector;
      Has_Picture : Boolean := False;

      --  Where things are, counted from the start of the segment's contents; 0 for what is not there.
      Segment     : Byte_Count := 0;
      Places      : Place_Array := [others => 0];
      Head        : Byte_Count := 0;
      Duration_At : Byte_Count := 0;

      Cluster     : Byte_Lists.Byte_List;   --  the blocks of the cluster under way
      Opened      : Boolean := False;
      Time        : Tick := 0;              --  its time in milliseconds
      Longest     : Tick := 0;              --  when the last packet ends, in nanoseconds
   end record;

end Videolib.Internal.Muxing.Matroska;

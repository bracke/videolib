--  Writes MPEG-2 transport streams (Rec. ITU-T H.222.0) with one program. A program map stands before every picture
--  where decoding can start, so that the file can be cut or joined anywhere before one.
package Videolib.Internal.Muxing.TS is

   type TS_Muxer is limited new Muxer with private;

   --  Whether the container takes a track.
   function Support (Track : Stream) return Status_Code;

   overriding procedure Start
     (Item   : in out TS_Muxer;
      Target : in out Videolib.Outputs.Output;
      About  : Movie;
      Tracks : Stream_Vectors.Vector;
      Status : out Status_Code);

   overriding procedure Put
     (Item   : in out TS_Muxer;
      Target : in out Videolib.Outputs.Output;
      Index  : Positive;
      Packet : Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Finish
     (Item : in out TS_Muxer; Target : in out Videolib.Outputs.Output; Status : out Status_Code);

private

   --  Continuity counters of the tables and of the tracks.
   package Counter_Vectors is new Ada.Containers.Vectors (Natural, Natural);

   --  @field Shift What is added to all times, in ticks of 90 kHz.
   --  @field Clock The last program clock reference, in the same ticks before Shift.
   --  @field Tables The time at which the tables were written last.
   type TS_Muxer is limited new Muxer with record
      Tracks    : Stream_Vectors.Vector;
      Counters  : Counter_Vectors.Vector;
      Clock_Of  : Positive := 1;
      Disc      : Boolean := False;
      Shift     : Tick := 0;
      Clock     : Tick := 0;
      Has_Clock : Boolean := False;
      Tables    : Tick := 0;
   end record;

end Videolib.Internal.Muxing.TS;

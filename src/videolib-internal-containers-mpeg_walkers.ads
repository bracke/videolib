private with Ada.Containers.Doubly_Linked_Lists;
with Ada.Containers.Vectors;
with Ada.Streams;
with Interfaces;
with Videolib.Internal.MPEG_Layouts;
with Videolib.Internal.MPEG_Units;
with Videolib.Timestamps;
with Videolib.Tracks;

--  @summary
--  Reads MPEG transport and program streams, and files of bare pictures, from any place.
--  @description
--  Rec. ITU-T H.222.0. A Walker goes through the packets from a given offset, follows the program tables, and hands
--  out the units of each stream (Videolib.Internal.MPEG_Units). The demultiplexer has one that delivers, and starts
--  others to look for times and access points.
--
--  Transport streams: packets of 188 bytes, alone, after 4 bytes of arrival time (192) or before 16 of error
--  correction (204). A packet that is missing, marked as faulty or scrambled interrupts its stream until the next
--  access point. Program streams: MPEG-1 and MPEG-2 packs, the program stream map, and the substreams that DVDs keep in
--  private stream 1.
--
--  Times are ticks of 90 kHz from the program's Zero. They have 33 bits: a wrap is followed. Where the clock of a
--  program jumps, a Segment tells by how much later times are shifted, so that they go on without a gap.
package Videolib.Internal.Containers.MPEG_Walkers is

   use type Ada.Streams.Stream_Element_Offset;

   subtype File_Layout is MPEG_Layouts.File_Layout;

   --  From Offset on, Shift is added to the clock.
   type Segment is record
      Offset : Byte_Count := 0;
      Shift  : Tick := 0;
   end record;
   package Segment_Vectors is new Ada.Containers.Vectors (Positive, Segment);

   --  @field Zero_Known Whether a time was seen.
   --  @field Zero The time that counts as 0.
   --  @field Segments The jumps found, in order.
   --  @field Frontier Up to where jumps were looked for.
   type Program_Clock is record
      Zero_Known : Boolean := False;
      Zero       : Tick := 0;
      Segments   : Segment_Vectors.Vector;
      Frontier   : Byte_Count := 0;
   end record;

   --  A program of a transport stream; a program stream is one.
   --  @field Number program_number.
   --  @field Table_PID The PID of its map.
   --  @field Clock_PID The PID that carries its clock.
   --  @field Mapped Whether its map was read.
   --  @field Check The check sum of that map.
   --  @field Is_Disc Whether it is registered as HDMV: the stream types of Blu-ray discs.
   --  @field Clock Its clock.
   type Program is record
      Number    : Natural := 0;
      Table_PID : Natural := 0;
      Clock_PID : Natural := 16#1FFF#;
      Mapped    : Boolean := False;
      Check     : Interfaces.Unsigned_32 := 0;
      Is_Disc   : Boolean := False;
      Clock     : Program_Clock;
   end record;
   package Program_Vectors is new Ada.Containers.Vectors (Positive, Program);

   --  A stream of a program.
   --  @field Owner The program's index.
   --  @field Id The PID, or the stream_id; for private stream 1 of a program stream 16#BD00# and the substream.
   --  @field First_Id The Id under which it was found.
   --  @field Stream_Type stream_type of the map, 0 without one.
   --  @field Kind What it holds.
   --  @field Codec The codec, when the map tells it.
   --  @field Form How it is divided.
   --  @field Form_Known Whether Form is settled; else it is found out from the first bytes.
   --  @field Extension Only packets with this stream_id_extension belong to it; 0 for all.
   --  @field Left_Out Packets with this stream_id_extension do not belong to it; 0 for none.
   --  @field Language ISO 639-2 code, or blanks.
   --  @field Scrambled Whether scrambled packets were seen.
   --  @field Joins Whether it adds to the pictures of the first H.264 stream of its program.
   --  @field Setup The configuration that its first pictures told.
   type Stream_Info is record
      Owner       : Positive := 1;
      Id          : Natural := 0;
      First_Id    : Natural := 0;
      Stream_Type : Natural := 0;
      Kind        : Videolib.Tracks.Track_Kind := Videolib.Tracks.Other_Track;
      Codec       : Codec_Id := Unknown_Codec;
      Form        : MPEG_Units.Stream_Form := MPEG_Units.Whole_Packets;
      Form_Known  : Boolean := True;
      Extension   : Natural := 0;
      Joins       : Boolean := False;
      Left_Out    : Natural := 0;
      Language    : String (1 .. 3) := "   ";
      Scrambled   : Boolean := False;
      Setup       : Videolib.Tracks.Byte_Vectors.Vector;
   end record;
   package Stream_Vectors is new Ada.Containers.Vectors (Positive, Stream_Info);

   --  What is known of the programs.
   type Program_Table is record
      Programs : Program_Vectors.Vector;
      Streams  : Stream_Vectors.Vector;
   end record;

   type Walker is limited private;

   --  Every stream, or none but the clocks.
   All_Streams : constant := 0;
   No_Streams  : constant := -1;

   --  Begin at an offset.
   --  @param W The walker; what it held is dropped.
   --  @param Env The environment.
   --  @param Layout The file's layout.
   --  @param Table The programs known so far.
   --  @param Offset Where to begin: a packet, or a place from which the next one is looked for.
   --  @param Discover Whether streams that are not in the table are added to it.
   --  @param Only The one stream to read, All_Streams or No_Streams.
   --  @param Quiet Whether units come without their bytes.
   --  @param Time For Pictures: the time of the first unit.
   --  @param Leads For Pictures: when the first of the pictures coded after that unit is shown, if known.
   procedure Start
     (W        : in out Walker;
      Env      : in out Environment;
      Layout   : File_Layout;
      Table    : Program_Table;
      Offset   : Byte_Count;
      Discover : Boolean := False;
      Only     : Integer := All_Streams;
      Quiet    : Boolean := False;
      Time     : Tick := 0;
      Leads    : Videolib.Timestamps.Timestamp := Videolib.Timestamps.Unknown);

   --  Read a few packets.
   --  @param W The walker.
   --  @param Env The environment.
   --  @param Status Ok; End_Of_Stream when all units were handed over at the end of the source; Need_Input or
   --  Would_Block when the source has no more yet; or a failure.
   procedure Step (W : in out Walker; Env : in out Environment; Status : out Status_Code);

   --  Whether units wait to be taken.
   --  @param W The walker.
   --  @return True when Take gives one.
   function Has_Unit (W : Walker) return Boolean;

   --  Take the next unit.
   --  @param W The walker; it Has_Unit.
   --  @param Stream The index of its stream.
   --  @param Item The unit. Its times count from the Zero of the program.
   procedure Take (W : in out Walker; Stream : out Positive; Item : out MPEG_Units.Unit)
     with Pre => Has_Unit (W);

   --  Where the next packet is read.
   --  @param W The walker.
   --  @return The offset.
   function Position (W : Walker) return Byte_Count;

   --  The programs as they are known now.
   --  @param W The walker.
   --  @return The table.
   function Table (W : Walker) return Program_Table;

   --  Keep the configurations of the streams in the table, for walkers that start elsewhere.
   --  @param W The walker.
   procedure Keep_Setups (W : in out Walker);

   --  Replace a program's clock by one that knows more jumps.
   --  @param W The walker.
   --  @param Owner The program's index.
   --  @param Clock The clock.
   procedure Set_Clock (W : in out Walker; Owner : Positive; Clock : Program_Clock);

   --  What the units of a stream turned out to be.
   --  @param W The walker.
   --  @param Stream The stream's index.
   --  @return Their description.
   function Shape (W : Walker; Stream : Positive) return MPEG_Units.Stream_Shape;

   --  The times that the waiting units of a stream cover.
   --  @param W The walker.
   --  @param Stream The stream's index.
   --  @param First The earliest time; unknown when no unit tells one.
   --  @param Last The end of the last one.
   procedure Span (W : Walker; Stream : Positive; First, Last : out Videolib.Timestamps.Timestamp);

   --  The latest time that a packet header of a stream told since Start.
   --  @param W The walker.
   --  @param Stream The stream's index.
   --  @return The time.
   function Latest (W : Walker; Stream : Positive) return Videolib.Timestamps.Timestamp;

   --  Whether the end of the source was reached; units may still wait.
   --  @param W The walker.
   --  @return True then.
   function Is_Ended (W : Walker) return Boolean;

   --  Whether data of a stream came before the table that names it, and was lost.
   --  @param W The walker.
   --  @return True then.
   function Missed_Data (W : Walker) return Boolean;

   --  Add no more streams to the table.
   --  @param W The walker.
   procedure Stop_Discovery (W : in out Walker);

   --  Drop everything.
   --  @param W The walker.
   procedure Clear (W : in out Walker);

private

   Chunk_Bytes : constant := 131_072;

   --  A table section under way.
   type Section_State is record
      Active : Boolean := False;
      Fill   : Natural := 0;
      Data   : Byte_Array (0 .. 4_095) := [others => 0];
   end record;
   type Section_Access is access Section_State;

   Head_Bytes : constant := 320;

   --  Pictures and what another stream adds to them, until both are there.
   package Unit_Lists is new Ada.Containers.Doubly_Linked_Lists (MPEG_Units.Unit, MPEG_Units."=");

   type Stream_State is limited record
      Cut        : MPEG_Units.Cutter;
      Started    : Boolean := False;       --  the cutter is
      Counter    : Integer := -1;          --  continuity_counter of the last packet
      In_Packet  : Boolean := False;       --  a PES packet is under way
      In_Head    : Boolean := False;       --  its header is not complete
      Skipped    : Boolean := False;       --  its data is not wanted
      Offset     : Byte_Count := 0;        --  where it starts
      Head       : Byte_Array (0 .. Head_Bytes - 1) := [others => 0];
      Head_Fill  : Natural := 0;
      Latest     : Videolib.Timestamps.Timestamp;
      Left       : Long_Long_Integer := -1;  --  bytes of it still to come, -1 if it does not say
      Units      : Unit_Lists.List;        --  that wait for others
   end record;
   type State_Access is access Stream_State;

   package State_Vectors is new Ada.Containers.Vectors (Positive, State_Access);
   package Section_Vectors is new Ada.Containers.Vectors (Positive, Section_Access);

   --  The clock of a program as this walker sees it.
   type Clock_State is record
      Known     : Boolean := False;
      Last      : Tick := 0;               --  the last value, of 33 bits
      Step      : Tick := 0;
      Current   : Tick := 0;               --  the shift
      Has_Older : Boolean := False;
      Older     : Tick := 0;               --  the shift before the last jump, and the last value then
      Older_Last : Tick := 0;
      Follows   : Boolean := False;        --  everything since the frontier was read
      Now_Known : Boolean := False;
      Now       : Tick := 0;               --  the last time given out while following
   end record;
   package Clock_Vectors is new Ada.Containers.Vectors (Positive, Clock_State);

   type Waiting_Unit is record
      Stream : Positive := 1;
      Item   : MPEG_Units.Unit;
   end record;
   package Waiting_Vectors is new Ada.Containers.Vectors (Positive, Waiting_Unit);

   --  stream_type by stream_id, from the map of a program stream.
   type Type_Map is array (Natural range 16#BC# .. 16#FF#) of Natural range 0 .. 255;

   type PID_Set is array (Natural range 0 .. 8_191) of Boolean with Pack;

   type PID_Map is array (Natural range 0 .. 8_191) of Integer range -4_096 .. 4_096;

   type Walker is limited record
      Layout    : File_Layout;
      Table     : Program_Table;
      Discover  : Boolean := False;
      Only      : Integer := All_Streams;
      Quiet     : Boolean := False;
      Position  : Byte_Count := 0;
      Lost      : Boolean := False;        --  packets are looked for
      Ended     : Boolean := False;
      States    : State_Vectors.Vector;
      Sections  : Section_Vectors.Vector;  --  1: the association table, then the programs' maps
      Clocks    : Clock_Vectors.Vector;
      Waiting   : Waiting_Vectors.Vector;
      --  By PID: a stream's index, or minus the index of a section; 0 for others.
      Map       : PID_Map := [others => 0];
      Strange   : PID_Set := [others => False];   --  seen without a meaning
      Missed    : Boolean := False;
      Types     : Type_Map := [others => 0];
      Charged   : Byte_Count := 0;
      Account   : Memory_Budget.Account;
      Chunk     : Buffers.Shared_Buffer;
      Chunk_At  : Byte_Count := 0;
      Chunk_Fill : Byte_Count := 0;
      Time      : Tick := 0;
      Leads     : Videolib.Timestamps.Timestamp;
      Fresh     : Boolean := True;
   end record;

end Videolib.Internal.Containers.MPEG_Walkers;

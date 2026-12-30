with Ada.Containers.Doubly_Linked_Lists;
with Ada.Containers.Vectors;
with Videolib.Internal.Containers.MPEG_Walkers;
with Videolib.Internal.Indexes;
with Videolib.Internal.MPEG_Units;
with Videolib.Tracks;

--  @summary
--  MPEG transport streams, program streams with DVD and Blu-ray content, and files of bare MPEG-1, MPEG-2 or H.264
--  pictures.
--  @description
--  Rec. ITU-T H.222.0. These files have no index and no list of their tracks: Open reads until every stream of the
--  programs is known, at most Probe_Bytes, and looks at the end of the file for the duration. Each stream is a track;
--  of several programs only the tracks of the first one that can be played are Enabled. Times count from the earliest
--  one of a program, in 1/90000 s, across wraps and jumps of its clock.
--
--  These files store pictures up to a second ahead of the sound that goes with them. Packets are therefore delivered in
--  the order of their times: pictures wait until the sound of the same program has come as far, within bounds of time
--  and memory.
--
--  Seek halves the file until it is near the target and then looks for access points. A bare video stream is indexed
--  from its start as far as needed.
package Videolib.Internal.Containers.MPEG is

   type MPEG_Demuxer is new Demuxer with private;

   overriding procedure Open
     (D      : in out MPEG_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   overriding procedure Next_Packet
     (D      : in out MPEG_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   overriding procedure Seek
     (D      : in out MPEG_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   overriding procedure Close (D : in out MPEG_Demuxer);

private

   --  Where decoding can start in bare pictures.
   --  @field Offset Where the picture is.
   --  @field Leads When the first of the pictures coded after it is shown, if that is before it.
   type Key_Position is record
      Offset : Byte_Count := 0;
      Leads  : Videolib.Timestamps.Timestamp;
   end record;

   package Key_Indexes is new Videolib.Internal.Indexes (Position => Key_Position);

   --  @field Owner Its program.
   --  @field Kind What it holds.
   --  @field From Units before this offset are not delivered.
   --  @field Lead How much earlier than a seek target its packets are needed, in ticks.
   --  @field Reached Up to where its packets were read; Tick'First at the start.
   --  @field Absent Nothing came for long; pictures no longer wait for it.
   type Track_State is record
      Owner   : Positive := 1;
      Kind    : Videolib.Tracks.Track_Kind := Videolib.Tracks.Other_Track;
      From    : Byte_Count := 0;
      Lead    : Tick := 0;
      Reached : Tick := Tick'First;
      Absent  : Boolean := False;
   end record;

   --  A picture that waits for its sound.
   --  @field Stream Its track.
   --  @field Item The picture.
   --  @field Due When it is decoded, as far as is known.
   type Held_Unit is record
      Stream : Positive := 1;
      Item   : MPEG_Units.Unit;
      Due    : Tick := Tick'First;
   end record;
   package Held_Lists is new Ada.Containers.Doubly_Linked_Lists (Held_Unit);
   package State_Vectors is new Ada.Containers.Vectors (Positive, Track_State);
   package Tick_Vectors is new Ada.Containers.Vectors (Positive, Tick);

   type MPEG_Demuxer is new Demuxer with record
      Layout     : MPEG_Walkers.File_Layout;
      Main       : MPEG_Walkers.Walker;
      Scout      : MPEG_Walkers.Walker;
      Tracks     : State_Vectors.Vector;
      Starts     : Tick_Vectors.Vector;     --  by program: the time that is delivered as 0
      Held       : Held_Lists.List;
      Held_Bytes : Byte_Count := 0;
      Size       : Byte_Count := 0;         --  0 when unknown
      Clock_Read : Boolean := False;        --  the whole file was searched for jumps of the clock
      Keys       : Key_Indexes.Index;       --  bare pictures
      Scan_Done  : Boolean := False;
      Scan_End   : Tick := 0;
   end record;

end Videolib.Internal.Containers.MPEG;

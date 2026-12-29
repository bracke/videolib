--  @summary
--  Writes MPEG transport and program streams (Rec. ITU-T H.222.0) from access units, for tests.
--  @description
--  A test writer, not a multiplexer: every access unit is one PES packet, tables are repeated before each unit of the
--  first stream, and nothing models a decoder's buffers. Damage is done to the finished bytes by the caller.
package Videolib_Fixtures.MPEG is

   --  90 kHz ticks before they are cut to 33 bits.
   subtype Ticks is Long_Long_Integer;

   --  No time is written.
   No_Time : constant Ticks := Ticks'First;

   --  A stream.
   --  @field Program The program it belongs to, from 1.
   --  @field PID Its packet identifier.
   --  @field Kind stream_type of the map.
   --  @field Stream_Id stream_id of its PES packets.
   --  @field Sub_Id For private stream 1 of a program stream: the first byte of each packet's data; 0 for none.
   --  @field Later_PID The identifier from unit Changes_At on.
   --  @field Changes_At The unit before which the map changes; 0 for never.
   --  @field Scrambled Whether its packets are marked as scrambled.
   --  @field Extension The stream_id_extension of its packets; 0 for none. 16#76#, the AC-3 packets
   --  inside a TrueHD stream, leaves it out of the map.
   type Stream is record
      Program    : Positive := 1;
      PID        : Positive := 16#100#;
      Kind       : Natural := 2;
      Stream_Id  : Natural := 16#E0#;
      Sub_Id     : Natural := 0;
      Later_PID  : Positive := 16#100#;
      Changes_At : Natural := 0;
      Scrambled  : Boolean := False;
      Extension  : Natural := 0;
   end record;
   type Stream_List is array (Positive range <>) of Stream;

   --  An access unit.
   --  @field Source The stream's index.
   --  @field Data Its bytes.
   --  @field PTS Its presentation time.
   --  @field DTS Its decoding time, written when it differs from PTS.
   type Unit is record
      Source : Positive := 1;
      Data   : Byte_Vectors.Vector;
      PTS    : Ticks := No_Time;
      DTS    : Ticks := No_Time;
   end record;
   package Unit_Vectors is new Ada.Containers.Vectors (Positive, Unit);

   --  A transport stream.
   --  @param Streams The streams.
   --  @param Units The access units in the order of the file.
   --  @param Stride 188; 192 puts a 4-byte time before each packet; 204 puts 16 bytes after it.
   --  @param Lead Bytes of an earlier packet before the first whole one.
   --  @return The file.
   function Transport
     (Streams : Stream_List; Units : Unit_Vectors.Vector; Stride : Positive := 188; Lead : Natural := 0)
      return Byte_Array;

   --  A program stream of packs of 2048 bytes.
   --  @param Streams The streams.
   --  @param Units The access units in the order of the file.
   --  @return The file.
   function Packs (Streams : Stream_List; Units : Unit_Vectors.Vector) return Byte_Array;

end Videolib_Fixtures.MPEG;

with Videolib.Diagnostics;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Internal.Buffers;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Work_Budget;

--  @summary
--  The interface every container demultiplexer provides to Videolib.Readers.
--  @description
--  A demuxer knows container structure and timestamp mapping, not reconstruction. Open parses enough to
--  describe the tracks; Next_Packet returns packets of every track in container order; Seek positions the
--  demuxer so that the next packets of a track start at a usable random-access point.
package Videolib.Internal.Containers is

   type Source_Access is access all Videolib.Sources.Source;

   --  What a demuxer may use.
   type Environment is record
      Source      : Source_Access := null;
      Account     : Memory_Budget.Account;
      Bounds      : Videolib.Limits.Limit_Set;
      Work        : Work_Budget.Budget;
      Diagnostics : Videolib.Diagnostics.Diagnostic_List;
      Unpacked    : Buffers.Shared_Buffer;
   end record;

   --  Where the bytes of Environment.Unpacked are read, a part of a file that a demuxer expanded: beyond any file.
   Unpacked_Base : constant Byte_Count := 2 ** 60;

   --  How a seek chooses its synchronisation point (see Videolib.Readers.Seek_Mode).
   type Sync_Choice is (At_Or_Before, At_Or_After);

   type Demuxer is abstract tagged limited null record;
   type Demuxer_Access is access all Demuxer'Class;

   procedure Open
     (D      : in out Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code) is abstract;

   --  The next packet of any track in container order: Ok, End_Of_Stream, Need_Input, or a failure.
   procedure Next_Packet
     (D      : in out Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code) is abstract;

   --  Position at the random-access point of Track chosen by Choice relative to Target (in the track's time
   --  base). Landed is that point's presentation time. Not_Seekable when the source or container cannot.
   procedure Seek
     (D      : in out Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code) is abstract;

   procedure Close (D : in out Demuxer) is abstract;

   procedure Free (D : in out Demuxer_Access);

   --  Read Length bytes at Offset into a new charged buffer.
   procedure Read_Payload
     (Env     : in out Environment;
      Offset  : Byte_Count;
      Length  : Byte_Count;
      Storage : out Buffers.Shared_Buffer;
      Status  : out Status_Code);

   --  Read exactly Buffer'Length bytes at Offset, charging work.
   procedure Read_Exact
     (Env    : in out Environment;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Status : out Status_Code);

   --  Read as many of the Buffer'Length bytes at Offset as the source has, charging work: fewer only at its end, or
   --  when a live source has no more yet. Last as for Sources.Read_At.
   procedure Read_Available
     (Env    : in out Environment;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code);

   --  Read up to Buffer'Length bytes at Offset, charging work; Last as for Sources.Read_At. A source may give fewer
   --  bytes than it has: whoever takes that for the end of the data must use Read_Available.
   procedure Read_Some
     (Env    : in out Environment;
      Offset : Byte_Count;
      Buffer : out Byte_Array;
      Last   : out Byte_Offset;
      Status : out Status_Code);

   --  Truncate Text to Max bytes at a UTF-8 boundary and replace invalid UTF-8 with U+FFFD, noting it.
   function Clean_Text
     (Env  : in out Environment;
      Text : String) return String;

end Videolib.Internal.Containers;

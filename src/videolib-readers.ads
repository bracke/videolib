with Videolib.Diagnostics;
with Videolib.Feeds;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
private with Ada.Finalization;
private with Videolib.Internal.Containers;

package Videolib.Readers is

   --  @summary
   --  Opening media, inspecting it, reading packets of selected tracks and packet-level seeking.
   --  @description
   --  A Reader opens a source (a file, a memory copy, or a caller's Source), recognises the container,
   --  parses the track list and then delivers packets of the selected tracks in container (decode) order.
   --
   --  States: Closed, then Open after a successful Open; Ended after the last packet; Failed after an
   --  input or limit failure. A seekable reader leaves Ended by a successful Seek. Close is idempotent and
   --  releases the owned source, indexes and packet storage, and returns the lease on a borrowed source.
   --  A failed Open leaves the reader Closed with nothing held.
   --
   --  Track selection: by default the first playable enabled video track marked default is selected, else
   --  the first playable enabled video track. Explicit selection wins; selecting a track that does not exist
   --  is Invalid_Argument and nothing is substituted.
   --
   --  Media without a playable video track do not open: Open fails with the reason of the first enabled video
   --  track (its Support: Unsupported_Codec, Protected_Content, Malformed or another failure), and with
   --  Unsupported_Codec when there is no enabled video track, as in a file with sound only. Beside a playable
   --  video track, other tracks may be unsupported: they are described and may be selected (their packets are
   --  delivered); a decoder refuses them.
   --
   --  Every packet-level seek, track switch and reopen increments the generation. A seek that fails before
   --  any byte was consumed leaves the position unchanged; one that fails after leaves the reader Failed
   --  (position unknown) until it is closed and opened again. A Reader is used by one task at a time.

   --  A reader's state.
   --  @enum Closed Not open.
   --  @enum Open Packets may be read.
   --  @enum Ended The last packet was delivered.
   --  @enum Failed An input or limit failure; close and reopen.
   type Reader_State is (Closed, Open, Ended, Failed);

   --  Which synchronisation point a seek chooses.
   --  @enum Previous_Sync The last random-access point at or before the target.
   --  @enum Next_Sync The first random-access point at or after the target.
   --  @enum Exact_At_Or_After The first frame at or after the target (decoded from the previous sync point;
   --  see Videolib.Seeking). At packet level the reader positions at the previous sync point.
   --  @enum Nearest_Frame The frame nearest the target, ties to the earlier (see Videolib.Seeking). At
   --  packet level as Exact_At_Or_After.
   type Seek_Mode is (Previous_Sync, Next_Sync, Exact_At_Or_After, Nearest_Frame);

   --  The outcome of a seek.
   --  @field Requested The requested time in nanoseconds.
   --  @field Sync_Time The presentation time of the random-access point reached, in nanoseconds; may be
   --  unknown.
   --  @field Actual The time of the first frame delivered (frame-level seeks), in nanoseconds; may be unknown.
   --  @field Exact Whether Actual is at or after Requested as the mode asked (frame-level seeks).
   type Seek_Result is record
      Requested : Tick := 0;
      Sync_Time : Videolib.Timestamps.Timestamp;
      Actual    : Videolib.Timestamps.Timestamp;
      Exact     : Boolean := False;
   end record;

   --  How a reader opens.
   --  @field Tracks Explicitly selected tracks; empty for the default selection.
   --  @field Include_Audio With the default selection, also select the first audio track.
   --  @field Include_Subtitles With the default selection, also select the first text subtitle track.
   --  @field Token Cooperative cancellation for every operation of the reader.
   --  @field Require_Video Whether a file without a video track that can be played is refused. False is for
   --  reading the other tracks of a file, such as a file of subtitles only.
   type Reader_Options is record
      Tracks            : Videolib.Tracks.Track_Id_Vectors.Vector;
      Include_Audio     : Boolean := False;
      Include_Subtitles : Boolean := False;
      Token             : Videolib.Limits.Cancellation_Token;
      Require_Video     : Boolean := True;
   end record;

   --  The default options: the default video track only, no token.
   --  @return The options.
   function Default_Options return Reader_Options;

   --  A media reader.
   type Reader is limited private;

   --  Open a caller's source, which the reader borrows (and leases) until Close.
   --  @param Item The reader; Closed.
   --  @param Source The open source; it must outlive the reader's use of it.
   --  @param Options Track selection and cancellation.
   --  @param Bounds The limits.
   --  @param Status Ok, Need_Input, Unknown_Format, Unsupported_Container, Malformed, Truncated, Over_Limit,
   --  Out_Of_Memory, Io_Error, Invalid_Argument or Invalid_State; without a playable video track
   --  Unsupported_Codec or the Support of the first enabled video track.
   procedure Open
     (Item    : in out Reader;
      Source  : aliased in out Videolib.Sources.Source;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code);

   --  Read packets that the caller supplies, borrowed until Close.
   --  @param Item The reader; Closed.
   --  @param Feed The packets; it must outlive the reader's use of it.
   --  @param Options Track selection and cancellation.
   --  @param Bounds The limits.
   --  @param Status Ok, Need_Input, Invalid_Argument, Invalid_State, Malformed (tracks without an identifier or with
   --  the same one), Over_Limit, or a failure of the feed; without a playable video track Unsupported_Codec or the
   --  Support of the first enabled video track.
   procedure Open_Feed
     (Item    : in out Reader;
      Feed    : aliased in out Videolib.Feeds.Packet_Feed'Class;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code);

   --  Open a file; the reader owns the source.
   --  @param Item The reader; Closed.
   --  @param Path The file path (UTF-8).
   --  @param Options Track selection and cancellation.
   --  @param Bounds The limits.
   --  @param Status As for Open, or Unreadable.
   procedure Open_File
     (Item    : in out Reader;
      Path    : String;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code);

   --  Open a copy of bytes in memory; the reader owns the copy.
   --  @param Item The reader; Closed.
   --  @param Data The bytes.
   --  @param Options Track selection and cancellation.
   --  @param Bounds The limits.
   --  @param Status As for Open.
   procedure Open_Memory
     (Item    : in out Reader;
      Data    : Byte_Array;
      Options : Reader_Options;
      Bounds  : Videolib.Limits.Limit_Set;
      Status  : out Status_Code);

   --  The media description: container, tracks, duration, metadata and diagnostics.
   --  @param Item The reader; not Closed.
   --  @return The description (empty when Closed).
   function Inspect (Item : Reader) return Videolib.Metadata.Media_Info;

   --  Replace the selection.
   --  @param Item The reader; Open or Ended.
   --  @param Tracks The tracks to deliver; each must exist.
   --  @param Status Ok, Invalid_Argument (an unknown track; selection unchanged) or Invalid_State.
   procedure Select_Tracks
     (Item   : in out Reader;
      Tracks : Videolib.Tracks.Track_Id_Vectors.Vector;
      Status : out Status_Code);

   --  The selected tracks.
   --  @param Item The reader.
   --  @return The selection.
   function Selected (Item : Reader) return Videolib.Tracks.Track_Id_Vectors.Vector;

   --  The first selected video track, or No_Track.
   --  @param Item The reader.
   --  @return The track.
   function Selected_Video (Item : Reader) return Track_Id;

   --  The next packet of a selected track.
   --  @param Item The reader.
   --  @param Packet The packet when Status is Ok.
   --  @param Status Ok, End_Of_Stream (stable), Need_Input (live source), Invalid_State (closed, failed or
   --  nothing selected), or a failure (the reader is then Failed).
   procedure Next_Packet
     (Item   : in out Reader;
      Packet : out Videolib.Packets.Packet;
      Status : out Status_Code);

   --  Seek a track to a random-access point.
   --  @param Item The reader; Open or Ended.
   --  @param Track The track whose random-access points are used.
   --  @param Target The requested time in nanoseconds.
   --  @param Mode Previous_Sync or Next_Sync; the exact modes behave as Previous_Sync here.
   --  @param Result The requested and reached times.
   --  @param Status Ok, End_Of_Stream (no sync point after the target), Not_Seekable, Timestamp_Unavailable,
   --  Invalid_Argument, Invalid_State or a failure.
   procedure Seek
     (Item   : in out Reader;
      Track  : Track_Id;
      Target : Tick;
      Mode   : Seek_Mode;
      Result : out Seek_Result;
      Status : out Status_Code);

   --  Read an attached file, such as a font. What packets come next is not changed.
   --  @param Item The reader; Open or Ended, over a seekable source.
   --  @param Index Its place in Inspect's Attachments, from 1.
   --  @param Maximum The most bytes to read.
   --  @param Data Its bytes when Status is Ok, else empty.
   --  @param Status Ok; Invalid_Argument (no such attachment); Over_Limit (longer than Maximum); Not_Seekable;
   --  Invalid_State; Truncated or Io_Error.
   procedure Read_Attachment
     (Item    : in out Reader;
      Index   : Positive;
      Maximum : Byte_Count;
      Data    : out Videolib.Tracks.Byte_Vectors.Vector;
      Status  : out Status_Code);

   --  Close the reader. Idempotent.
   --  @param Item The reader.
   procedure Close (Item : in out Reader);

   --  The state.
   --  @param Item The reader.
   --  @return Its state.
   function State (Item : Reader) return Reader_State;

   --  The generation: incremented by Open, Seek and Select_Tracks.
   --  @param Item The reader.
   --  @return The generation.
   function Generation (Item : Reader) return Generation_Number;

   --  Diagnostics gathered since Open.
   --  @param Item The reader.
   --  @return The bounded list.
   function Diagnostics (Item : Reader) return Videolib.Diagnostics.Diagnostic_List;

   --  The reader's memory accounting (indexes, metadata, packets still held).
   --  @param Item The reader.
   --  @param Live Bytes charged now.
   --  @param Peak The highest charge.
   procedure Accounting (Item : Reader; Live : out Byte_Count; Peak : out Byte_Count);

   --  Whether random access is possible.
   --  @param Item The reader.
   --  @return True when the source can seek and the container supports it.
   function Can_Seek (Item : Reader) return Boolean;

   --  The container.
   --  @param Item The reader.
   --  @return The container kind, or Unknown_Container when closed.
   function Container (Item : Reader) return Container_Kind;

private
   type Reader is new Ada.Finalization.Limited_Controlled with record
      Current  : Reader_State := Closed;
      Owned    : aliased Videolib.Sources.Source;
      Source   : Videolib.Internal.Containers.Source_Access := null;
      Borrowed : Boolean := False;
      Demux    : Videolib.Internal.Containers.Demuxer_Access := null;
      Env      : Videolib.Internal.Containers.Environment;
      Info     : Videolib.Metadata.Media_Info;
      Chosen   : Videolib.Tracks.Track_Id_Vectors.Vector;
      Gen      : Generation_Number := 0;
      --  The track and the time in nanoseconds of the last seek.
      Sought   : Track_Id := No_Track;
      Goal     : Videolib.Timestamps.Timestamp;
      Options  : Reader_Options;
      --  Also open media without a playable video track. No public operation sets it: the demultiplexer tests
      --  do, through a child package of the test crate.
      Any_Tracks : Boolean := False;
   end record;

   --  Closes the reader, its demultiplexer and an owned source.
   --  @param Item The reader being finalized.
   overriding procedure Finalize (Item : in out Reader);
end Videolib.Readers;

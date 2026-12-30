with Ada.Containers.Vectors;
with Videolib.Internal.Audio_Lead;
with Videolib.Timestamps;

--  @summary
--  RIFF AVI 1.0 and OpenDML 1.02 demultiplexer.
--  @description
--  The RIFF "AVI " form is read chunk by chunk: every chunk's size is checked against the chunk or list
--  that encloses it, and odd sizes are followed by their pad byte. The hdrl list gives the main header
--  (avih) and one strl list per stream (strh, strf, strn, indx, vprp); the INFO list gives tags. Packets come
--  from the movi lists of the first RIFF and of any RIFF "AVIX" extensions, in file order.
--
--  The packet list comes from, in order of preference: the OpenDML super and standard indexes of every
--  stream; the idx1 index, whose offsets are tested both relative to the movi list and absolute against the
--  chunk they must name; a bounded lazy scan of the movi lists. An index that fails a check (an entry
--  outside its movi list, offsets that do not increase, a standard index reached twice, an index type outside
--  the subset) is abandoned with a diagnostic for the scan. Every packet's own chunk header is read with its
--  payload and must name the indexed stream and size. The scan records at most Max_Index_Entries entries;
--  reading continues past them, but seeking beyond them is Over_Limit.
--
--  A stream's tick lasts dwScale / dwRate seconds and its first chunk is at tick dwStart. A video chunk is
--  one tick (a zero-length chunk is a dropped frame: it advances time and yields no packet). An audio chunk
--  of a stream with dwSampleSize > 0 is its size / dwSampleSize ticks, otherwise one tick. PTS equals DTS
--  only for intra-only codecs (raw, MJPEG) and audio; other video codecs get a DTS only.
--
--  A seek also gives each other audio stream the chunks before the landing that it needs: the one that plays there and
--  what its decoder needs before it. They come first, in file order.
package Videolib.Internal.Containers.AVI is

   --  Stream numbers are two decimal digits in chunk identifiers.
   Max_Streams : constant := 100;

   --  The number of a stream, as chunk identifiers write it.
   subtype Stream_Number is Natural range 0 .. Max_Streams - 1;

   --  What a stream carries.
   --  @enum Video_Stream strh type "vids".
   --  @enum Audio_Stream strh type "auds".
   --  @enum Text_Stream strh type "txts".
   --  @enum Other_Stream Any other type.
   type Stream_Kind is (Video_Stream, Audio_Stream, Text_Stream, Other_Stream);

   --  What the demultiplexer keeps of a stream.
   --  @field Kind What the stream carries.
   --  @field Codec Its codec.
   --  @field Intra Whether every packet is a random access point (raw, MJPEG, audio).
   --  @field Rate_Known Whether dwScale and dwRate gave a time base.
   --  @field Base The time base: dwScale / dwRate seconds per tick.
   --  @field Start dwStart.
   --  @field Sample_Size dwSampleSize.
   --  @field Block The bytes that a tick of coded sound without a dwSampleSize holds at most (nBlockAlign); 0 when
   --  every chunk is a tick.
   --  @field Has_Super Whether the stream has an OpenDML indx chunk.
   --  @field Super_Offset Where that chunk's payload starts.
   --  @field Super_Size That payload's size.
   --  @field Lead What an audio stream decodes before the samples a seek wants.
   --  @field Latest Of an audio stream, one more than the place of its last entry in the packet list; 0 before any.
   --  @field Wanted_From The first entry of the packet list that is delivered; a seek sets it.
   type Stream_State is record
      Kind         : Stream_Kind := Other_Stream;
      Codec        : Codec_Id := Unknown_Codec;
      Intra        : Boolean := False;
      Rate_Known   : Boolean := False;
      Base         : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Seconds;
      Start        : Tick := 0;
      Sample_Size  : Natural_64 := 0;
      Block        : Natural_64 := 0;
      Has_Super    : Boolean := False;
      Super_Offset : Byte_Count := 0;
      Super_Size   : Byte_Count := 0;
      Lead         : Videolib.Internal.Audio_Lead.Lead;
      Latest       : Natural := 0;
      Wanted_From  : Natural := 0;
   end record;

   --  The streams of a file, by stream number.
   type Stream_Array is array (Stream_Number) of Stream_State;

   --  The ticks each stream has reached.
   type Tick_Array is array (Stream_Number) of Tick;

   --  A chunk with a payload.
   --  @field Offset Where its payload starts; its header is the 8 bytes before.
   --  @field Size Its payload size.
   --  @field Stream Its stream.
   --  @field Key Whether it is a random access point.
   --  @field Time Its tick, counted from 0 (dwStart is added on delivery).
   --  @field Duration Its length in ticks.
   type Chunk_Entry is record
      Offset   : Byte_Count := 0;
      Size     : Byte_Count := 0;
      Stream   : Stream_Number := 0;
      Key      : Boolean := False;
      Time     : Tick := 0;
      Duration : Tick := 0;
   end record;

   --  Entries in file order.
   package Entry_Vectors is new Ada.Containers.Vectors (Natural, Chunk_Entry);

   --  Where the lazy scan is.
   --  @field At_Offset The next chunk header.
   --  @field Movi_End The end of the movi list being scanned.
   --  @field Riff_End The end of the RIFF the list is in.
   --  @field Ticks The ticks each stream has reached.
   --  @field Done Whether the last movi list has been scanned.
   type Scan_State is record
      At_Offset : Byte_Count := 0;
      Movi_End  : Byte_Count := 0;
      Riff_End  : Byte_Count := 0;
      Ticks     : Tick_Array := [others => 0];
      Done      : Boolean := False;
   end record;

   --  The AVI demultiplexer.
   --  @field Streams The streams.
   --  @field Stream_Count How many strl lists there were.
   --  @field Movi_Start Where the first movi list's "movi" identifier is.
   --  @field Movi_End The end of the first movi list.
   --  @field Entries The packet list, in file order.
   --  @field Charged The memory charged for Entries.
   --  @field Position The next entry to deliver.
   --  @field Indexed Whether Entries is complete (from an index).
   --  @field Recording Whether the scan still records entries.
   --  @field Scan The scan's state.
   --  @field Resume The scan's state after the last recorded entry.
   --  @field Account The memory account entries are charged to.
   type AVI_Demuxer is new Demuxer with record
      Streams      : Stream_Array;
      Stream_Count : Natural := 0;
      Movi_Start   : Byte_Count := 0;
      Movi_End     : Byte_Count := 0;
      Entries      : Entry_Vectors.Vector;
      Charged      : Byte_Count := 0;
      Position     : Natural := 0;
      Indexed      : Boolean := False;
      Recording    : Boolean := True;
      Scan         : Scan_State;
      Resume       : Scan_State;
      Account      : Videolib.Internal.Memory_Budget.Account;
   end record;

   --  Read the RIFF structure, the headers and the index.
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Info The file's description.
   --  @param Status Ok, or why the file cannot be read.
   overriding procedure Open
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code);

   --  Deliver the next chunk in file order.
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Item The packet.
   --  @param Status Ok, End_Of_Stream, or a failure.
   overriding procedure Next_Packet
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Item   : out Videolib.Packets.Packet;
      Status : out Status_Code);

   --  Move to a random access point of a track.
   --  @param D The demultiplexer.
   --  @param Env The environment.
   --  @param Track The track.
   --  @param Target The time in the track's ticks.
   --  @param Choice Which side of the target.
   --  @param Landed The random access point's time.
   --  @param Status Ok, End_Of_Stream, or a failure.
   overriding procedure Seek
     (D      : in out AVI_Demuxer;
      Env    : in out Environment;
      Track  : Track_Id;
      Target : Tick;
      Choice : Sync_Choice;
      Landed : out Videolib.Timestamps.Timestamp;
      Status : out Status_Code);

   --  Release the packet list.
   --  @param D The demultiplexer.
   overriding procedure Close (D : in out AVI_Demuxer);

end Videolib.Internal.Containers.AVI;

with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Metadata;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Tracks;
private with Ada.Finalization;
private with Videolib.Internal.Byte_Lists;
private with Videolib.Internal.Muxing;
private with Videolib.Internal.Packet_Timing;

package Videolib.Writers is

   --  @summary
   --  Writes video files from packets, without decoding or encoding them.
   --  @description
   --  A Writer puts coded pictures, sound and subtitles into a Matroska, WebM, MP4, QuickTime, AVI, MPEG transport
   --  stream, IVF, Y4M or GIF file. The packets may come from Videolib.Readers or Videolib.Encoders, whatever container
   --  they were in: headers and packets are brought into the form of the new one, and times that its
   --  predecessor did not tell are worked out.
   --  Open a Videolib.Outputs.Output, then the Writer; add the tracks; write packets, those of each track in the order
   --  of decoding; then Finish. The writer brings the tracks in order, so that one may run ahead of the others. The
   --  target appears only when Finish succeeds. Videolib.Copying does all of this for whole files.

   --  Where MP4 and QuickTime files keep the tables that say where everything is.
   --  @enum Index_Last Behind the media data: nothing is held in memory but the tables.
   --  @enum Index_First Before it, so that playing can start while the file is still being received. The output must be
   --  able to change bytes written before.
   --  @enum Fragments In pieces between the media data, so that the file can be played while it is still written, and
   --  an output is never changed.
   type Movie_Layout is (Index_Last, Index_First, Fragments);

   --  A file to attach, such as a font for subtitles. Only Matroska takes them.
   --  @field Name Its name.
   --  @field Media_Type Its media type; may be empty.
   --  @field Data Its bytes.
   type Attached_File is record
      Name       : Ada.Strings.Unbounded.Unbounded_String;
      Media_Type : Ada.Strings.Unbounded.Unbounded_String;
      Data       : Videolib.Tracks.Byte_Vectors.Vector;
   end record;

   --  A list of files to attach.
   package Attached_File_Vectors is new Ada.Containers.Vectors (Positive, Attached_File);

   --  What a file says about itself and how it is laid out. What a container has no place for is left out.
   --  @field Title The title.
   --  @field Tags Further facts; the tracks of tags are the numbers that Add_Track gives, No_Track for the file.
   --  @field Chapters The chapters in the order of their times.
   --  @field Files Files to attach.
   --  @field Layout How MP4 and QuickTime files are laid out.
   --  @field Max_Waiting The most bytes of packets held while a track has none to be brought in order with.
   --  @field Max_Packet The most bytes a packet may have.
   type Writer_Options is record
      Title       : Ada.Strings.Unbounded.Unbounded_String;
      Tags        : Videolib.Metadata.Tag_Vectors.Vector;
      Chapters    : Videolib.Metadata.Chapter_Vectors.Vector;
      Files       : Attached_File_Vectors.Vector;
      Layout      : Movie_Layout := Index_Last;
      Max_Waiting : Byte_Count := 128 * 1024 * 1024;
      Max_Packet  : Byte_Count := 256 * 1024 * 1024;
   end record;

   --  The containers that can be written.
   --  @param Container The container.
   --  @return True for Matroska, WebM, MP4, QuickTime, AVI, MPEG_TS, IVF, Y4M and GIF.
   function Can_Write (Container : Container_Kind) return Boolean is
     (Container in GIF | Y4M | IVF | AVI | Matroska | WebM | MP4 | QuickTime | MPEG_TS);

   --  Whether a container takes a track.
   --  @param Container The container.
   --  @param Track The track as a reader describes it.
   --  @return Ok, Unsupported_Container, or what Add_Track would answer. H.264 and the like without a configuration
   --  are taken to be what their first packets will have to show.
   function Can_Store (Container : Container_Kind; Track : Videolib.Tracks.Track_Info) return Status_Code;

   --  Writes a file. Finalizing it before Finish drops what was written.
   type Writer is limited private;

   --  Begin a file.
   --  @param Item The writer; what it had not finished is dropped.
   --  @param Target Where to write; open and empty, and it must live as long as the writer is used. The writer
   --  commits or discards it.
   --  @param Container What to write.
   --  @param Status Ok, Unsupported_Container, or Invalid_State when Target isn't open.
   --  @param Options What the file says about itself, and how it is laid out.
   procedure Open
     (Item      : in out Writer;
      Target    : not null access Videolib.Outputs.Output;
      Container : Container_Kind;
      Status    : out Status_Code;
      Options   : Writer_Options := (others => <>));

   --  Add a track, before the first packet.
   --  @param Item The writer.
   --  @param Track The track as a reader describes it, or a description of the same form: the codec, its tag and
   --  configuration, and the picture size, or the rate and channels of sound.
   --  @param Number The number that packets of the track must have.
   --  @param Status Ok; Unsupported_Codec when the container or videolib can't store the codec, Unsupported_Feature
   --  when it can't store this kind of it; Malformed for a configuration that can't be read; Protected_Content;
   --  Invalid_State.
   procedure Add_Track
     (Item   : in out Writer;
      Track  : Videolib.Tracks.Track_Info;
      Number : out Track_Id;
      Status : out Status_Code);

   --  Write a packet.
   --  @param Item The writer.
   --  @param Packet The packet. Its track is a number that Add_Track gave. It needs a time of presentation or of
   --  decoding. Packets before the first that decoding can start at are left out where the headers of the track are
   --  not known without it.
   --  @param Status Ok, Invalid_Argument for an unknown track or a packet without a time, Unsupported_Feature when
   --  the track changes its configuration, Over_Limit, or the failure of the output. After a failure nothing more is
   --  written, and the target will not appear.
   procedure Write (Item : in out Writer; Packet : Videolib.Packets.Packet; Status : out Status_Code);

   --  Write what is left and make the target appear.
   --  @param Item The writer.
   --  @param Status Ok; the first failure; Malformed when a track never had the headers its codec needs; Invalid_State
   --  without a track.
   procedure Finish (Item : in out Writer; Status : out Status_Code);

   --  Give up: the target is as it was before. Nothing happens when the writer has nothing under way.
   --  @param Item The writer.
   procedure Abandon (Item : in out Writer);

   --  Whether a file is under way.
   --  @param Item The writer.
   --  @return True from Open to Finish or Abandon, also after a failure.
   function Is_Open (Item : Writer) return Boolean;

private

   package Muxing renames Videolib.Internal.Muxing;

   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   --  @field Frame The bytes of a frame of PCM; 0 for other codecs.
   --  @field Held PCM samples that wait for more, and the description of the first packet of them.
   type Track_Writer is limited record
      Item    : aliased Muxing.Stream;
      Timing  : Videolib.Internal.Packet_Timing.Sequencer;
      Known   : Boolean := False;   --  its headers are
      Queue   : Packet_Vectors.Vector;
      Frame     : Natural := 0;
      Held      : Videolib.Internal.Byte_Lists.Byte_List;
      Held_Info : Videolib.Packets.Packet_Info;
      Next    : Positive := 1;      --  the first of Queue that is not written yet
   end record;

   type Track_Access is access Track_Writer;
   package Track_Vectors is new Ada.Containers.Vectors (Positive, Track_Access);

   type Output_Access is access all Videolib.Outputs.Output;
   type Muxer_Access is access Muxing.Muxer'Class;

   type Writer is new Ada.Finalization.Limited_Controlled with record
      Target    : Output_Access;
      Container : Container_Kind := Unknown_Container;
      Options   : Writer_Options;
      Tracks    : Track_Vectors.Vector;
      Muxer     : Muxer_Access;
      Started   : Boolean := False;
      Waiting   : Byte_Count := 0;
      Failed    : Status_Code := Ok;
   end record;

   --  Gives up a file that was not finished.
   --  @param Item The writer being finalized.
   overriding procedure Finalize (Item : in out Writer);

   --  Whether a file is being written.
   --  @param Item The writer.
   --  @return True between Open and Finish or Abandon.
   function Is_Open (Item : Writer) return Boolean is (Item.Target /= null);

end Videolib.Writers;

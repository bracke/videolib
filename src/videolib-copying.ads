with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Limits;
with Videolib.Outputs;
with Videolib.Sources;
with Videolib.Subtitles;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Writers;

package Videolib.Copying is

   --  @summary
   --  Copies, cuts and joins video files without decoding or encoding them.
   --  @description
   --  The new file is made of strands that run beside each other, such as a film and a second language. Each strand
   --  is a list of pieces, which follow each other: whole files or parts of files. Nothing is decoded, so pictures
   --  and sound keep their quality, and a cut can begin only where decoding can.
   --  Copy_File is enough to bring a file into another container or to cut a part out of it. All times are in
   --  nanoseconds.

   --  A part of a file, or a whole one.
   --  @field Path The file; not used when Source is there.
   --  @field Source A source to read instead, open. It must live until the copy is made.
   --  @field First Where to begin; unknown for the beginning. The piece begins with the last picture at or before it
   --  that decoding can start at. The sound begins with the picture.
   --  @field Last Where to end: the piece ends with the last picture shown before it, or a few pictures later where
   --  these are needed. Unknown for the end of the file.
   type Piece is record
      Path   : Ada.Strings.Unbounded.Unbounded_String;
      Source : access Videolib.Sources.Source := null;
      First  : Videolib.Timestamps.Timestamp;
      Last   : Videolib.Timestamps.Timestamp;
   end record;

   --  Pieces that follow each other.
   package Piece_Vectors is new Ada.Containers.Vectors (Positive, Piece);

   --  Tracks that come from the same files.
   --  @field Pieces The pieces. The tracks of all must be alike: the same codecs with the same configuration.
   --  @field Tracks The tracks of the first piece to copy; empty for all that the container takes. In later pieces the
   --  first track of a kind follows the first of that kind, and so on.
   type Strand is record
      Pieces : Piece_Vectors.Vector;
      Tracks : Videolib.Tracks.Track_Id_Vectors.Vector;
   end record;

   --  Strands that run beside each other.
   package Strand_Vectors is new Ada.Containers.Vectors (Positive, Strand);

   --  Subtitles to add, as Videolib.Subtitles reads them from SRT and WebVTT files.
   --  @field Cues The subtitles. Their times count from where the first piece was asked to begin.
   --  @field Language The language, such as "de"; may be empty.
   --  @field Name A name for people; may be empty.
   --  @field Default Whether players should show them unasked.
   type Caption is record
      Cues     : Videolib.Subtitles.Cue_Track;
      Language : Ada.Strings.Unbounded.Unbounded_String;
      Name     : Ada.Strings.Unbounded.Unbounded_String;
      Default  : Boolean := False;
   end record;

   --  A list of subtitles to add.
   package Caption_Vectors is new Ada.Containers.Vectors (Positive, Caption);

   --  Is told how far a copy is.
   type Observer is limited interface;

   --  Called now and then by the task that copies.
   --  @param Item The observer.
   --  @param Done How much of the new file is written, in time.
   --  @param Total How long it will be, about; 0.0 when that is unknown.
   procedure Report (Item : in out Observer; Done, Total : Duration) is abstract;

   --  How to copy.
   --  @field About The title, tags, chapters and files to put in besides those of the inputs, the layout and limits.
   --  A title here replaces that of the input, and so do chapters.
   --  @field Keep_Title Whether the title of the first piece of the first strand is copied.
   --  @field Keep_Tags Whether its tags are.
   --  @field Keep_Chapters Whether the chapters of the first strand's pieces are, moved to their new times.
   --  @field Keep_Files Whether the attached files of the first piece are, when the container takes them.
   --  @field Captions Subtitles to add.
   --  @field Max_Attachment The most bytes of an attached file to copy; larger ones are left out.
   --  @field Bounds The limits for reading.
   --  @field Token Cancelling it ends the copy with Cancelled.
   --  @field Watcher Is told how far the copy is; may be null.
   type Copy_Options is record
      About          : Videolib.Writers.Writer_Options;
      Keep_Title     : Boolean := True;
      Keep_Tags      : Boolean := True;
      Keep_Chapters  : Boolean := True;
      Keep_Files     : Boolean := True;
      Captions       : Caption_Vectors.Vector;
      Max_Attachment : Byte_Count := 64 * 1024 * 1024;
      Bounds         : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token          : Videolib.Limits.Cancellation_Token;
      Watcher        : access Observer'Class := null;
   end record;

   --  What became of a track.
   --  @field Strand Its strand; 0 for added subtitles.
   --  @field Track Its number in the first piece; for added subtitles their place in Captions.
   --  @field Number Its number in the new file as the writer counts; No_Track when it was left out.
   --  @field Codec Its codec.
   --  @field Reason Why it was left out; Ok when it was not.
   type Track_Report is record
      Strand : Natural := 0;
      Track  : Track_Id := No_Track;
      Number : Track_Id := No_Track;
      Codec  : Codec_Id := Unknown_Codec;
      Reason : Status_Code := Ok;
   end record;

   --  What became of all tracks.
   package Track_Report_Vectors is new Ada.Containers.Vectors (Positive, Track_Report);

   --  What became of a piece.
   --  @field Strand Its strand.
   --  @field Piece Its place in the strand.
   --  @field Start Where it really began, in its own time.
   --  @field Placed Where that is in the new file.
   type Piece_Report is record
      Strand : Positive := 1;
      Piece  : Positive := 1;
      Start  : Videolib.Timestamps.Timestamp;
      Placed : Videolib.Timestamps.Timestamp;
   end record;

   --  What became of all pieces.
   package Piece_Report_Vectors is new Ada.Containers.Vectors (Positive, Piece_Report);

   --  What a copy did.
   --  @field Tracks Its tracks, those left out too.
   --  @field Pieces Its pieces, in the order in which they were begun.
   --  @field Files_Left_Out How many attached files were not copied.
   --  @field Packets The packets written.
   --  @field Length How long the new file is, in time.
   --  @field Strand After a failure, the strand that failed; 0 when it was none of them.
   --  @field Piece The piece of it.
   type Copy_Report is record
      Tracks         : Track_Report_Vectors.Vector;
      Pieces         : Piece_Report_Vectors.Vector;
      Files_Left_Out : Natural := 0;
      Packets        : Natural_64 := 0;
      Length         : Videolib.Timestamps.Timestamp;
      Strand         : Natural := 0;
      Piece          : Natural := 0;
   end record;

   --  Copy strands into a new file.
   --  @param Strands What to copy; at least one piece in each strand.
   --  @param Target Where to write; open and empty. It is committed when Status is Ok, else discarded.
   --  @param Container What to write.
   --  @param Report What was done.
   --  @param Status Ok; Invalid_Argument for no strand, a strand without a piece, an unknown track, or a piece that
   --  ends before it begins; Unsupported_Container; Unsupported_Codec when the container takes none of the tracks, or
   --  not one that was asked for; Unsupported_Feature when pieces to be joined are not alike; Not_Seekable for a
   --  piece with a beginning in a source that can't seek; Cancelled; or the failure of an input or the output.
   --  @param Options How to copy.
   procedure Copy
     (Strands   : Strand_Vectors.Vector;
      Target    : not null access Videolib.Outputs.Output;
      Container : Container_Kind;
      Report    : out Copy_Report;
      Status    : out Status_Code;
      Options   : Copy_Options := (others => <>));

   --  Copy a file or a part of it into another file, whose name's extension says which container it gets.
   --  @param Path The file to read.
   --  @param Target_Path The file to write. It appears, or is replaced, only when the copy is complete.
   --  @param Report What was done.
   --  @param Status As for Copy; Unsupported_Container when the extension names none that can be written;
   --  Invalid_Argument when the target exists and Replace is False.
   --  @param First Where to begin, as in a piece.
   --  @param Last Where to end, as in a piece.
   --  @param Replace Whether an existing file is replaced.
   --  @param Options How to copy.
   procedure Copy_File
     (Path        : String;
      Target_Path : String;
      Report      : out Copy_Report;
      Status      : out Status_Code;
      First       : Videolib.Timestamps.Timestamp := Videolib.Timestamps.Unknown;
      Last        : Videolib.Timestamps.Timestamp := Videolib.Timestamps.Unknown;
      Replace     : Boolean := False;
      Options     : Copy_Options := (others => <>));

end Videolib.Copying;

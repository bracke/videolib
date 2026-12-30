with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Diagnostics;
with Videolib.Timestamps;
with Videolib.Tracks;

package Videolib.Metadata is

   --  @summary
   --  Container-level description: tracks, duration, seekability, tags, chapters and attachment names.
   --  @description
   --  Media_Info is what Probe and Readers.Inspect return. It is inert data: tags and chapter titles are
   --  bounded validated UTF-8 strings; attachments are described (name, media type, size) and never
   --  extracted, written or opened; no link or URL in the media is followed.

   --  One tag (Matroska SimpleTag, MP4 metadata item, AVI INFO chunk).
   --  @field Track The track it applies to, or No_Track for the whole file.
   --  @field Name The tag name.
   --  @field Value The tag value.
   type Tag is record
      Track : Track_Id := No_Track;
      Name  : Ada.Strings.Unbounded.Unbounded_String;
      Value : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  A list of tags in file order.
   package Tag_Vectors is new Ada.Containers.Vectors (Positive, Tag);

   --  One chapter of the edition read (ordered chapters are not followed).
   --  @field Start Its start in nanoseconds.
   --  @field Finish Its end in nanoseconds; may be unknown.
   --  @field Title Its title, or empty.
   type Chapter is record
      Start  : Videolib.Timestamps.Timestamp;
      Finish : Videolib.Timestamps.Timestamp;
      Title  : Ada.Strings.Unbounded.Unbounded_String;
   end record;

   --  A list of chapters in file order.
   package Chapter_Vectors is new Ada.Containers.Vectors (Positive, Chapter);

   --  An attached file, described only.
   --  @field Name Its file name as declared.
   --  @field Media_Type Its declared media type.
   --  @field Size Its declared size in bytes.
   --  @field Position Where its bytes begin in the source; Videolib.Readers.Read_Attachment reads them.
   type Attachment is record
      Name       : Ada.Strings.Unbounded.Unbounded_String;
      Media_Type : Ada.Strings.Unbounded.Unbounded_String;
      Size       : Byte_Count := 0;
      Position   : Byte_Count := 0;
   end record;

   --  A list of attachment descriptions in file order.
   package Attachment_Vectors is new Ada.Containers.Vectors (Positive, Attachment);

   --  Repetition signalled by the container (the GIF NETSCAPE2.0 or ANIMEXTS1.0 application extension).
   --  @enum No_Repetition_Signal Nothing is signalled; the animation is shown once.
   --  @enum Finite_Repetition A count is signalled.
   --  @enum Infinite_Repetition The animation repeats without end (a stored count of 0).
   type Repetition_Kind is (No_Repetition_Signal, Finite_Repetition, Infinite_Repetition);

   --  How often an animation asks to be repeated. Readers never repeat: they deliver every frame once and then
   --  End_Of_Stream. Whether and how to repeat is the caller's (or the playback engine's) explicit choice.
   --  @field Kind What is signalled.
   --  @field Count The stored count for Finite_Repetition (1 to 65535), as written in the file; GIF leaves open
   --  whether it counts repetitions after the first showing or showings, so it is reported unchanged.
   --  @field Progresses False when repetition is signalled but the animation's total duration is zero, so
   --  repeating it would never advance time; a caller that repeats must not loop such an animation.
   type Repetition_Info is record
      Kind       : Repetition_Kind := No_Repetition_Signal;
      Count      : Natural := 0;
      Progresses : Boolean := True;
   end record;

   --  A media file's description.
   --  @field Container The container format.
   --  @field Brand The container's sub-type: an MP4 major brand, the EBML DocType, an AVI form type.
   --  @field Duration The presentation duration in nanoseconds; may be unknown.
   --  @field Seekable Whether random access is possible (the source can seek and the container has or
   --  allows an index).
   --  @field Size_Known Whether Size is known.
   --  @field Size The source size in bytes.
   --  @field Title The title, or empty.
   --  @field Tracks The tracks, in container order.
   --  @field Tags The tags.
   --  @field Chapters The chapters.
   --  @field Attachments The attachments, described only.
   --  @field Repetition The repetition the container signals (GIF); No_Repetition_Signal otherwise.
   --  @field Diagnostics What was noticed while inspecting.
   --  @field Origin The time in the file's own clock, in nanoseconds, that is delivered as 0. Known for MPEG transport
   --  and program streams, whose clocks start anywhere; it tells how files cut from one recording follow each other.
   type Media_Info is record
      Container   : Container_Kind := Unknown_Container;
      Brand       : Ada.Strings.Unbounded.Unbounded_String;
      Duration    : Videolib.Timestamps.Timestamp;
      Seekable    : Boolean := False;
      Size_Known  : Boolean := False;
      Size        : Byte_Count := 0;
      Title       : Ada.Strings.Unbounded.Unbounded_String;
      Tracks      : Videolib.Tracks.Track_Vectors.Vector;
      Tags        : Tag_Vectors.Vector;
      Chapters    : Chapter_Vectors.Vector;
      Attachments : Attachment_Vectors.Vector;
      Repetition  : Repetition_Info;
      Diagnostics : Videolib.Diagnostics.Diagnostic_List;
      Origin      : Videolib.Timestamps.Timestamp;
   end record;

   --  The description of a track.
   --  @param Info The media description.
   --  @param Track The track identifier.
   --  @param Found Whether the track exists.
   --  @return The track (a default value when not found).
   function Find_Track (Info : Media_Info; Track : Track_Id; Found : out Boolean)
      return Videolib.Tracks.Track_Info;

end Videolib.Metadata;

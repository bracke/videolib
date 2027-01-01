with Ada.Containers.Vectors;
with Audiolib.Encoders;
with Videolib.Audio;
with Videolib.Cards;
with Videolib.Copying;
with Videolib.Encoders;
with Videolib.Filters;
with Videolib.Limits;
with Videolib.Outputs;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Writers;

package Videolib.Converting is

   --  @summary
   --  Converts whole video files: decodes, filters, encodes and writes them in one run.
   --  @description
   --  Convert_File makes a file of another container, with other codecs, of another size or shorter. Pictures are
   --  decoded, go through a chain of filters and are encoded again; sound is encoded again, or copied where the new
   --  container takes it as it is; subtitles are copied. Everything is read once and in order, so that the source
   --  need not be able to seek unless the beginning is cut off.
   --
   --  The memory needed does not grow with the length of the file, except for the tables that a container keeps for
   --  its index (a few bytes for each packet) and that Writer_Options can avoid with fragments. The new file appears
   --  only when it is complete. The same settings give the same file on the same system, whatever the number of
   --  workers.
   --
   --  Times: a picture keeps its time, and sound is one stream without gaps that has silence where the source has
   --  none. When First is given, the new file begins exactly there, and so do sound and pictures; the times
   --  that filters are given count from there. To cut or join without encoding there is Videolib.Copying.

   --  What to do with the pictures.
   --  @enum Encode_Pictures Decode them, filter them and encode them.
   --  @enum Copy_Pictures Copy them; possible only for the whole file, without First and Last.
   --  @enum No_Pictures Leave them out.
   type Picture_Treatment is (Encode_Pictures, Copy_Pictures, No_Pictures);

   --  What to do with the sound.
   --  @enum Copy_Or_Encode Copy a track when the container takes it and Sound_Codec and Channels ask for nothing else;
   --  else encode it.
   --  @enum Encode_Sound Encode all.
   --  @enum Copy_Sound Copy all; tracks that the container does not take are left out.
   --  @enum No_Sound Leave it out.
   type Sound_Treatment is (Copy_Or_Encode, Encode_Sound, Copy_Sound, No_Sound);

   --  The settings for pictures unless others are given. Unknown_Codec stands for the usual codec of the container:
   --  H.264 for MP4, QuickTime, Matroska, MPEG-TS and AVI, VP9 for WebM and IVF, raw video for Y4M, GIF for GIF. In a
   --  build without H.264 and VP9 (Capabilities.Patented_Formats): VP8 for MP4, Matroska, WebM and IVF, Motion JPEG for
   --  QuickTime and AVI, and none for MPEG-TS, for which another must be named.
   --  @return The settings, with a quality of 75, and alpha left out where the codec has none.
   function Usual_Pictures return Videolib.Encoders.Encoder_Settings is
     ((Codec => Unknown_Codec, Quality => 75, Drop_Alpha => True, others => <>));

   --  How to convert.
   --  @field Tracks The tracks to convert, as the reader numbers them; empty for all that can be. A track that is
   --  asked for and can't be converted ends the conversion; others are left out and reported.
   --  @field Pictures What to do with the pictures.
   --  @field Video How to encode them. When Rate_Known is False the frame rate is that of the source, changed as the
   --  filters change it. For H.264 in AVI Between counts as False, since AVI can't tell the order of display.
   --  @field Filters What is done to them before. Interlaced pictures are deinterlaced unless told otherwise, since the
   --  encoders make progressive ones. Restore_Film belongs before the deinterlacer: after it no film is seen.
   --  @field Sound What to do with the sound.
   --  @field Sound_Codec AAC, Opus, Vorbis, FLAC, ALAC or PCM_Audio; Unknown_Codec for the first of the usual ones that
   --  can hold the sound: AAC for MP4, QuickTime, MPEG-TS and AVI, Opus for Matroska and WebM; in a build without them
   --  FLAC for MP4, ALAC for QuickTime, PCM for AVI, Vorbis for Matroska and WebM.
   --  @field Sound_Bit_Rate Bits per second of a track of AAC, Opus or Vorbis; 0 for the usual rate.
   --  @field Sound_Effort How much time to spend on sound.
   --  @field Channels Whether sound is mixed down to stereo or mono. As_Coded and Mask_Order keep all channels.
   --  @field Subtitles Whether subtitles are copied, those that the container takes.
   --  @field First Where to begin, in nanoseconds; unknown for the beginning.
   --  @field Last Where to end; unknown for the end of the file.
   --  @field About The title, tags, chapters and files to put in besides those of the source, the layout and limits of
   --  the writer. A title here replaces that of the source, and so do chapters.
   --  @field Keep_Title Whether the title is copied.
   --  @field Keep_Tags Whether tags are; those that count the bytes of a track are left out when it is encoded.
   --  @field Keep_Chapters Whether chapters are.
   --  @field Keep_Files Whether attached files are, when the container takes them.
   --  @field Max_Attachment The most bytes of an attached file to copy; larger ones are left out.
   --  @field Bounds The limits for reading, decoding, filtering and encoding, each by itself.
   --  @field Token Cancelling it ends the conversion with Cancelled.
   --  @field Watcher Is told how far the conversion is; may be null.
   --  @field Workers The most tasks that work on pictures at the same time.
   --  @field Card Whether pictures are decoded on the graphics card.
   --  @field Encoding_Card Whether they are encoded there, which is for H.264.
   type Convert_Options is record
      Tracks         : Videolib.Tracks.Track_Id_Vectors.Vector;
      Pictures       : Picture_Treatment := Encode_Pictures;
      Video          : Videolib.Encoders.Encoder_Settings := Usual_Pictures;
      Filters        : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Sound          : Sound_Treatment := Copy_Or_Encode;
      Sound_Codec    : Codec_Id := Unknown_Codec;
      Sound_Bit_Rate : Natural := 0;
      Sound_Effort   : Audiolib.Encoders.Effort_Level := Audiolib.Encoders.Normal;
      Channels       : Videolib.Audio.Channel_Output := Videolib.Audio.As_Coded;
      Subtitles      : Boolean := True;
      First          : Videolib.Timestamps.Timestamp;
      Last           : Videolib.Timestamps.Timestamp;
      About          : Videolib.Writers.Writer_Options;
      Keep_Title     : Boolean := True;
      Keep_Tags      : Boolean := True;
      Keep_Chapters  : Boolean := True;
      Keep_Files     : Boolean := True;
      Max_Attachment : Byte_Count := 64 * 1024 * 1024;
      Bounds         : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token          : Videolib.Limits.Cancellation_Token;
      Watcher        : access Videolib.Copying.Observer'Class := null;
      Workers        : Positive := 4;
      Card           : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      Encoding_Card  : Videolib.Cards.Card_Use := Videolib.Cards.Off;
   end record;

   --  What became of a track.
   --  @field Track Its number in the source.
   --  @field Number Its number in the new file as the writer counts; No_Track when it was left out.
   --  @field Codec Its codec in the source.
   --  @field Became Its codec in the new file.
   --  @field Encoded Whether it was encoded again.
   --  @field Reason Why it was left out; Ok when it was not, or when the options asked for that. End_Of_Stream means
   --  that nothing of it could be decoded.
   type Track_Report is record
      Track   : Track_Id := No_Track;
      Number  : Track_Id := No_Track;
      Codec   : Codec_Id := Unknown_Codec;
      Became  : Codec_Id := Unknown_Codec;
      Encoded : Boolean := False;
      Reason  : Status_Code := Ok;
   end record;

   --  What became of all tracks.
   package Track_Report_Vectors is new Ada.Containers.Vectors (Positive, Track_Report);

   --  What a conversion did.
   --  @field Tracks The tracks in the order of the source.
   --  @field Pictures The pictures encoded.
   --  @field Pictures_Left_Out Pictures that did not come after the one before, or were damaged and passed over.
   --  @field Damaged_Sound Packets of sound that could not be decoded; there is silence in their place.
   --  @field Files_Left_Out How many attached files were not copied.
   --  @field Packets The packets written.
   --  @field Length How long the new file is, in nanoseconds.
   --  @field Peak_Memory The most bytes that were held together by the reader, by the decoders, filters and encoders of
   --  pictures and by waiting packets.
   --  @field Failed After a failure, the track of the source it was about; No_Track when it was none.
   type Convert_Report is record
      Tracks            : Track_Report_Vectors.Vector;
      Pictures          : Natural_64 := 0;
      Pictures_Left_Out : Natural_64 := 0;
      Damaged_Sound     : Natural_64 := 0;
      Files_Left_Out    : Natural := 0;
      Packets           : Natural_64 := 0;
      Length            : Videolib.Timestamps.Timestamp;
      Peak_Memory       : Byte_Count := 0;
      Failed            : Track_Id := No_Track;
   end record;

   --  Convert a source.
   --  @param Source The source, open; it must live until the conversion is made.
   --  @param Target Where to write; open and empty. It is committed when Status is Ok, else discarded.
   --  @param Container What to write.
   --  @param Report What was done.
   --  @param Status Ok; Invalid_Argument for an unknown track or an end before the beginning; Unsupported_Container;
   --  Unsupported_Codec when nothing is left to write; Unsupported_Feature when Copy_Pictures is combined with First or
   --  Last, when the format of pictures or sound changes on the way, or for what an encoder or the container refuses;
   --  Not_Seekable for a beginning in a source that can't seek; Cancelled; or the failure of the source, a decoder, a
   --  filter or the target. Pictures whose size changes are scaled to the first size.
   --  @param Options How to convert.
   procedure Convert
     (Source    : aliased in out Videolib.Sources.Source;
      Target    : not null access Videolib.Outputs.Output;
      Container : Container_Kind;
      Report    : out Convert_Report;
      Status    : out Status_Code;
      Options   : Convert_Options := (others => <>));

   --  Convert a file into another, whose name's extension says which container it gets.
   --  @param Path The file to read.
   --  @param Target_Path The file to write. It appears, or is replaced, only when the conversion is complete.
   --  @param Report What was done.
   --  @param Status As for Convert; Unsupported_Container when the extension names none that can be written;
   --  Invalid_Argument when the target exists and Replace is False.
   --  @param Options How to convert.
   --  @param Replace Whether an existing file is replaced.
   procedure Convert_File
     (Path        : String;
      Target_Path : String;
      Report      : out Convert_Report;
      Status      : out Status_Code;
      Options     : Convert_Options := (others => <>);
      Replace     : Boolean := False);

end Videolib.Converting;

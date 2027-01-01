with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Audiolib.Descriptions;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;

package Videolib.Tracks is

   --  @summary
   --  Track identifiers, kinds and video, audio and subtitle descriptions.
   --  @description
   --  A Track_Info describes one track as the container declares it, plus what videolib concluded about it:
   --  whether it can be decoded (Support), and why not. Inspecting a track never promises decoder
   --  availability; Support is computed from Videolib.Capabilities, which advertises only verified
   --  bindings. Values the container does not give are marked unknown, never defaulted to plausible values.
   --  Strings are bounded by the session's Max_Metadata_Field and validated UTF-8.

   --  The kind of a track.
   --  @enum Video_Track Pictures.
   --  @enum Audio_Track Sound; delivered as packets only, never decoded by videolib.
   --  @enum Subtitle_Track Timed text or bitmaps.
   --  @enum Other_Track Anything else (data, timecode, hint tracks).
   type Track_Kind is (Video_Track, Audio_Track, Subtitle_Track, Other_Track);

   --  Whether a video is interlaced.
   --  @enum Unknown_Scan Not signalled.
   --  @enum Progressive Progressive frames.
   --  @enum Interlaced Interlaced fields. Which field is first is in Top_First.
   type Scan_Type is (Unknown_Scan, Progressive, Interlaced);

   --  Bytes (codec private data).
   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type => Natural, Element_Type => Byte, "=" => Ada.Streams."=");

   --  A video track's picture description.
   --  @field Size_Known Whether the coded size is known.
   --  @field Coded_Width The coded width.
   --  @field Coded_Height The coded height.
   --  @field Display_Known Whether a display size is signalled.
   --  @field Display_Width The display width.
   --  @field Display_Height The display height.
   --  @field Format_Known Whether Native_Format is known before decoding (raw formats).
   --  @field Native_Format The native format for raw tracks.
   --  @field Bit_Depth The sample depth when known, else 0.
   --  @field Aspect_Known Whether Sample_Aspect is signalled.
   --  @field Sample_Aspect The sample aspect ratio.
   --  @field Rate_Known Whether Frame_Rate is signalled.
   --  @field Frame_Rate The nominal frame rate in frames per second; informative only.
   --  @field Colour The container's colour metadata.
   --  @field Light The container's mastering display and content light levels.
   --  @field Display The display orientation.
   --  @field Scan Interlacing.
   --  @field Top_First For interlaced video: whether the upper field is the earlier one; True when not signalled.
   --  @field Alpha Whether the container declares alpha.
   --  @field Raw_Row_Alignment For raw tracks: source rows are padded to a multiple of this many bytes
   --  (4 for DIB, 1 otherwise).
   --  @field Raw_Bottom_Up For raw tracks: the source stores the bottom row first (DIB with a positive height).
   --  @field Shown_Left The first visible column, when the container says which part of the picture is to be
   --  shown.
   --  @field Shown_Top The first visible row.
   --  @field Shown_Width The width of that part; 0 when the container does not say.
   --  @field Shown_Height Its height.
   --  @field Raw_Swap_Chroma For raw planar tracks: the source stores Cr before Cb (YV12).
   type Video_Description is record
      Size_Known     : Boolean := False;
      Coded_Width    : Natural := 0;
      Coded_Height   : Natural := 0;
      Display_Known  : Boolean := False;
      Display_Width  : Natural := 0;
      Display_Height : Natural := 0;
      Format_Known   : Boolean := False;
      Native_Format  : Videolib.Pixel_Formats.Pixel_Format := Videolib.Pixel_Formats.Gray_8;
      Bit_Depth      : Natural := 0;
      Aspect_Known   : Boolean := False;
      Sample_Aspect  : Ratio := (1, 1);
      Rate_Known     : Boolean := False;
      Frame_Rate     : Ratio := (1, 1);
      Colour         : Videolib.Colour.Colour_Description;
      Light          : Videolib.Colour.Light_Metadata;
      Display        : Videolib.Frames.Orientation := Videolib.Frames.Upright;
      Scan           : Scan_Type := Unknown_Scan;
      Top_First      : Boolean := True;
      Alpha          : Boolean := False;
      Raw_Row_Alignment : Positive := 1;
      Raw_Bottom_Up     : Boolean := False;
      Shown_Left        : Natural := 0;
      Shown_Top         : Natural := 0;
      Shown_Width       : Natural := 0;
      Shown_Height      : Natural := 0;
      Raw_Swap_Chroma   : Boolean := False;
   end record;

   --  An audio track's description.
   --  @field Rate_Known Whether Sample_Rate is known.
   --  @field Sample_Rate Samples per second.
   --  @field Channels_Known Whether Channels is known.
   --  @field Channels The channel count.
   --  @field Bits_Known Whether Bits_Per_Sample is known.
   --  @field Bits_Per_Sample Bits per sample (PCM and lossless codecs).
   --  @field Delay_Known Whether Codec_Delay is known.
   --  @field Codec_Delay Samples to discard at the start, in the track's time base.
   --  @field Padding_Known Whether End_Padding is known.
   --  @field End_Padding Samples to discard at the end, in the track's time base.
   --  @field Positions_Known Whether the container says which loudspeaker each channel is for (MP4 and QuickTime).
   --  @field Positions The loudspeakers, for the channels from 1 to Channels.
   type Audio_Description is record
      Rate_Known      : Boolean := False;
      Sample_Rate     : Natural_64 := 0;
      Channels_Known  : Boolean := False;
      Channels        : Natural := 0;
      Bits_Known      : Boolean := False;
      Bits_Per_Sample : Natural := 0;
      Delay_Known     : Boolean := False;
      Codec_Delay     : Tick := 0;
      Padding_Known   : Boolean := False;
      End_Padding     : Tick := 0;
      Positions_Known : Boolean := False;
      Positions       : Audiolib.Descriptions.Position_Array := [others => Audiolib.Descriptions.Unassigned];
   end record;

   --  A subtitle track's description.
   --  @field Text Whether the subtitles are text rather than pictures.
   --  @field Styled Whether the format carries styles.
   --  @field Width The width of the area the container gives the track, or 0.
   --  @field Height The height of that area, or 0.
   --  @field Left Where that area begins in the picture.
   --  @field Top The row it begins at.
   type Subtitle_Description is record
      Text   : Boolean := False;
      Styled : Boolean := False;
      Width  : Natural := 0;
      Height : Natural := 0;
      Left   : Integer := 0;
      Top    : Integer := 0;
   end record;

   --  One track.
   --  @field Id The track identifier.
   --  @field Container_Number The container's own number for the track (Matroska TrackNumber, MP4
   --  track_ID, AVI stream index), or 0.
   --  @field Kind The kind.
   --  @field Codec The recognised codec.
   --  @field Codec_Tag The container's codec identifier: a FourCC, a Matroska CodecID or a sample entry.
   --  @field Codec_Private Codec configuration bytes (avcC, a Matroska CodecPrivate, a BITMAPINFOHEADER
   --  tail; for DTS in MP4 and QuickTime the header of the first frame), bounded.
   --  @field Language A BCP 47 or ISO 639-2 language tag, or empty.
   --  @field Name A human-readable track name, or empty.
   --  @field Enabled Whether the container marks the track enabled.
   --  @field Default Whether the container marks it default.
   --  @field Forced Whether the container marks it forced (subtitles).
   --  @field Time_Base The time base of the track's packets.
   --  @field Duration The track's duration in Time_Base; may be unknown.
   --  @field Start The first presentation time; may be unknown.
   --  @field Count_Known Whether Packet_Count is known.
   --  @field Packet_Count The number of packets (samples or frames).
   --  @field Video The picture description for video tracks.
   --  @field Audio The sound description for audio tracks.
   --  @field Subtitle The subtitle description for subtitle tracks.
   --  @field Encrypted Whether the track is encrypted or protected.
   --  @field Support Ok when videolib decodes the track (video) or delivers it (audio, text subtitles);
   --  otherwise the status that explains why not (Unsupported_Codec, Unsupported_Profile,
   --  Unsupported_Feature, Protected_Content, Malformed).
   type Track_Info is record
      Id               : Track_Id := No_Track;
      Container_Number : Natural_64 := 0;
      Kind             : Track_Kind := Other_Track;
      Codec            : Codec_Id := Unknown_Codec;
      Codec_Tag        : Ada.Strings.Unbounded.Unbounded_String;
      Codec_Private    : Byte_Vectors.Vector;
      Language         : Ada.Strings.Unbounded.Unbounded_String;
      Name             : Ada.Strings.Unbounded.Unbounded_String;
      Enabled          : Boolean := True;
      Default          : Boolean := False;
      Forced           : Boolean := False;
      Time_Base        : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Milliseconds;
      Duration         : Videolib.Timestamps.Timestamp;
      Start            : Videolib.Timestamps.Timestamp;
      Count_Known      : Boolean := False;
      Packet_Count     : Natural_64 := 0;
      Video            : Video_Description;
      Audio            : Audio_Description;
      Subtitle         : Subtitle_Description;
      Encrypted        : Boolean := False;
      Support          : Status_Code := Unsupported_Codec;
   end record;

   --  A list of tracks in container order.
   package Track_Vectors is new Ada.Containers.Vectors (Positive, Track_Info);

   --  A set of track identifiers.
   package Track_Id_Vectors is new Ada.Containers.Vectors (Positive, Track_Id);

   --  A stable development string, such as "video_track".
   --  @param Kind The kind.
   --  @return Its lower-case name.
   function Kind_Image (Kind : Track_Kind) return String;

   --  Read the profile signalled in a recognised configuration record.
   --  @param Track Inspected stream with codec configuration.
   --  @return Profile designation and coded level where available, or an empty string.
   function Profile (Track : Track_Info) return String;

end Videolib.Tracks;

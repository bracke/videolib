package Videolib.Diagnostics
  with Preelaborate
is

   --  @summary
   --  Bounded diagnostics with stable machine-readable codes.
   --  @description
   --  A diagnostic says what was found, where, and how serious it is. Its Code is stable across releases and
   --  documented in docs/ERRORS.md; consumers localise from the code. A Diagnostic_List holds at most
   --  Max_Diagnostics entries and counts the ones it had to drop, so hostile input cannot grow it. Details are
   --  bounded, validated UTF-8 written by the library; no raw media bytes or unbounded metadata are copied
   --  into a diagnostic.

   --  How serious a diagnostic is.
   --  @enum Information A note that does not change the result.
   --  @enum Warning Something unusual was tolerated as the format allows (or a fallback was applied).
   --  @enum Error The operation failed for this reason.
   type Severity_Level is (Information, Warning, Error);

   --  Stable diagnostic codes. docs/ERRORS.md lists every code with its meaning.
   --  @enum No_Diagnostic No condition (the default value of a record).
   --  @enum Generic_Malformed The input violates its format in a way no specific code describes.
   --  @enum Generic_Truncated The input ends inside a structure.
   --  @enum Generic_Unsupported A feature outside the supported subset.
   --  @enum Generic_Limit A geometry or size bound of the limit set was exceeded.
   --  @enum Out_Of_Memory_Condition An allocation failed; the reservation was rolled back.
   --  @enum Cancelled_By_Caller The cancellation token was set.
   --  @enum Deadline_Passed The operation deadline passed.
   --  @enum Invalid_Utf8_Replaced Invalid UTF-8 in a text field was replaced by U+FFFD.
   --  @enum Field_Truncated A text or metadata field was cut at Max_Metadata_Field.
   --  @enum Metadata_Limit Total metadata reached Max_Metadata_Bytes; the rest was skipped.
   --  @enum Track_Limit More tracks than Max_Tracks.
   --  @enum Index_Limit An index reached Max_Index_Entries; further entries are not recorded.
   --  @enum Depth_Limit Container nesting deeper than Max_Parse_Depth.
   --  @enum Packet_Limit A packet larger than Max_Packet_Bytes.
   --  @enum Work_Limit The work budget of the operation is exhausted.
   --  @enum Memory_Limit The session memory budget is exhausted.
   --  @enum Source_Open_Failed The file could not be opened.
   --  @enum Source_Read_Failed The source reported a read error.
   --  @enum Source_Seek_Failed The source could not be positioned.
   --  @enum Source_Short_Read Fewer bytes than required were available.
   --  @enum Source_No_Progress The source returned no bytes repeatedly.
   --  @enum Source_Reentrant_Use An adapter called back into its own source.
   --  @enum Source_Busy The source was closed or reopened while leased.
   --  @enum Detect_Need_More Too few bytes to decide the format.
   --  @enum Detect_Recognised_Unsupported The container was recognised but is not supported.
   --  @enum Y4M_Bad_Signature The stream does not start with "YUV4MPEG2 ".
   --  @enum Y4M_Bad_Parameter A header parameter is malformed (warning: an unknown parameter was ignored).
   --  @enum Y4M_Missing_Size W or H is missing or zero.
   --  @enum Y4M_Unsupported_Chroma A chroma mode outside the supported 8-bit subset.
   --  @enum Y4M_Interlaced Interlaced header or frame.
   --  @enum Y4M_Bad_Frame_Header A frame does not start with a FRAME line.
   --  @enum Y4M_Truncated_Frame The stream ends inside a frame payload.
   --  @enum Y4M_Missing_Rate No frame rate: timestamps are unknown (warning).
   --  @enum Raw_Size_Mismatch A raw packet is not exactly one stored frame.
   --  @enum Raw_Unsupported_Layout A raw track whose layout cannot be represented.
   --  @enum Avi_Bad_Chunk A RIFF chunk header is invalid.
   --  @enum Avi_Chunk_Overflow A chunk extends beyond its parent.
   --  @enum Avi_Missing_Header A required header list or chunk is missing.
   --  @enum Avi_Bad_Stream_Header A stream header is invalid.
   --  @enum Avi_Bad_Format A stream format chunk is invalid.
   --  @enum Avi_Index_Invalid An index entry points outside the movie data.
   --  @enum Avi_Index_Cycle Index references form a cycle.
   --  @enum Avi_Index_Fallback_Scan The index was unusable; a bounded scan was used (warning).
   --  @enum Avi_Unsupported_Index An index type outside the supported subset.
   --  @enum Avi_Field_Pair_Unsupported Field-pair MJPEG frames.
   --  @enum Avi_Unknown_Stream A stream of an unknown type was ignored (warning).
   --  @enum Jpeg_Decode_Failed jpeglib reported a decoding failure.
   --  @enum Jpeg_Missing_Huffman_Tables An MJPEG frame lacks Huffman tables outside the documented convention.
   --  @enum Jpeg_Unsupported_Variant A JPEG process jpeglib does not support.
   --  @enum Jpeg_Geometry_Changed An MJPEG frame differs in size from the track.
   --  @enum Gif_Decode_Failed giflib reported a decoding failure.
   --  @enum Gif_Zero_Delay A frame delay of zero (reported, not altered).
   --  @enum Gif_Bad_Block A GIF block is invalid or exceeds the stream.
   --  @enum Gif_Plain_Text_Not_Rendered A plain text extension was not rendered (warning).
   --  @enum Gif_Zero_Duration_Loop Repetition is signalled but the animation has no duration (warning).
   --  @enum Ebml_Bad_Vint An EBML variable-size integer is invalid.
   --  @enum Ebml_Bad_Size An element size is invalid or exceeds its parent.
   --  @enum Ebml_Unknown_Size_Not_Allowed Unknown size on an element that must be sized.
   --  @enum Ebml_Bad_Header The EBML header is invalid.
   --  @enum Ebml_Nesting Elements are nested illegally.
   --  @enum Ebml_Unsupported_Version An EBML or DocType version outside the supported range.
   --  @enum Ebml_Crc_Mismatch A CRC-32 element does not match its parent's data.
   --  @enum Mkv_Bad_Block A block or simple block is invalid.
   --  @enum Mkv_Bad_Lacing Lace sizes are inconsistent.
   --  @enum Mkv_Missing_Tracks No Tracks element.
   --  @enum Mkv_Bad_Track A track entry is invalid.
   --  @enum Mkv_Content_Encoding_Unsupported Content compression outside the supported subset.
   --  @enum Mkv_Encrypted Content encryption (protected content).
   --  @enum Mkv_Cue_Invalid A cue point is invalid and was ignored.
   --  @enum Mkv_Webm_Violation A WebM file uses an element or codec WebM does not allow.
   --  @enum Mkv_Unknown_Codec A codec ID without a mapping.
   --  @enum Mkv_Bad_Timestamp A timestamp is out of range.
   --  @enum Mkv_Seek_Invalid A SeekHead entry is invalid, repeated or cyclic and was ignored.
   --  @enum Mp4_Bad_Box A box header is invalid.
   --  @enum Mp4_Box_Overflow A box extends beyond its parent.
   --  @enum Mp4_Missing_Moov No movie box.
   --  @enum Mp4_Bad_Sample_Table Sample tables are inconsistent.
   --  @enum Mp4_Sample_Outside_Mdat A sample lies outside the file.
   --  @enum Mp4_External_Reference A data reference to another file (not followed).
   --  @enum Mp4_Protected An encrypted sample entry.
   --  @enum Mp4_Unsupported_Edit An edit list outside the supported subset.
   --  @enum Mp4_Fragmented A movie fragment feature outside the supported subset.
   --  @enum Mp4_Bad_Fragment A movie fragment is invalid.
   --  @enum Mp4_Unsupported_Sample_Entry A sample entry outside the supported subset.
   --  @enum Mp4_Bad_Matrix A transformation matrix other than the supported orientations.
   --  @enum Mp4_Bad_Segment_Index A segment index (sidx) that disagrees with the movie fragments it indexes.
   --  @enum Ivf_Bad_Header The IVF file header is invalid.
   --  @enum Ivf_Bad_Frame An IVF frame header is invalid.
   --  @enum Mpeg_Sync_Lost Bytes between the packets of a transport or program stream were skipped (warning).
   --  @enum Mpeg_Bad_Table A program table is damaged or says what is not supported (warning).
   --  @enum Mpeg_Bad_Packet A packet header is invalid; the packet was dropped (warning).
   --  @enum Mpeg_Packets_Lost Transport packets are missing; the track goes on at its next access point (warning).
   --  @enum Mpeg_Scrambled Scrambled packets were dropped (warning).
   --  @enum Mpeg_Bad_Unit Data that is no picture or sound frame, or is of another form than before (warning).
   --  @enum Mpeg_Streams_Changed The streams of a program changed (information).
   --  @enum Mpeg_Clock_Jump The clock of a program jumped; the times go on without a gap (information).
   --  @enum Ogg_Sync_Lost Bytes between Ogg pages were skipped, or a page with a wrong checksum (warning).
   --  @enum Ogg_Bad_Packet A packet of an Ogg stream was lost with part of its pages (warning).
   --  @enum Ogg_Stream_Ignored A stream of a chained Ogg file fits none of the tracks (warning).
   --  @enum Flv_Bad_Header The header of a Flash video file is damaged (warning).
   --  @enum Flv_Bad_Tag A tag of a Flash video file is damaged; it is left out (warning).
   --  @enum Flv_Sync_Lost Bytes between the tags of a Flash video file were skipped (warning).
   --  @enum Flv_Truncated The last tag of a Flash video file is cut short (warning).
   --  @enum Flv_Bad_Script The metadata of a Flash video file are damaged (warning).
   --  @enum Flv_Track_Ignored A Flash video file changes to another codec, or has a track that begins late (warning).
   --  @enum Rcv_Bad_Header The header of an RCV file is damaged.
   --  @enum Asf_Bad_Header The header of an ASF file is damaged.
   --  @enum Asf_Bad_Object An object of an ASF file is damaged; it is left out (warning).
   --  @enum Asf_Bad_Packet A data packet of an ASF file is damaged, or a part of a media object is missing (warning).
   --  @enum Asf_Truncated An ASF file ends inside a data packet (warning).
   --  @enum Asf_Protected An ASF file is protected by digital rights management.
   --  @enum Mxf_Bad_Partition A partition of an MXF file is damaged.
   --  @enum Mxf_Bad_Metadata The header metadata of an MXF file are damaged or missing.
   --  @enum Mxf_Bad_Index An index table segment of an MXF file is damaged; it is left out (warning).
   --  @enum Mxf_Bad_Element Pictures or sound in an MXF file are damaged or lie outside any track (warning).
   --  @enum Mxf_Truncated An MXF file ends inside a triplet (warning).
   --  @enum Mxf_Protected Pictures or sound in an MXF file are encrypted.
   --  @enum Mxf_External_Essence The pictures and sound that an MXF file describes are in other files.
   --  @enum Mxf_Edits_Ignored An MXF file shows several parts of a track, or another order; all is played as stored
   --  (warning).
   --  @enum Codec_Bad_Configuration Codec configuration (private data, sequence header) is invalid.
   --  @enum Codec_Bad_Bitstream The bitstream violates its specification.
   --  @enum Codec_Missing_Reference A frame needs a reference that is not available.
   --  @enum Codec_Unsupported_Tool A coding tool outside the supported subset.
   --  @enum Codec_Checksum_Mismatch A normative checksum does not match.
   --  @enum Codec_Dimension_Change The coded size changed.
   --  @enum Codec_Format_Changed The output format changed (Receive reports it).
   --  @enum Codec_Card_Not_Used The graphics card was asked for and does not decode the video; the reason is told.
   --  @enum Codec_Card_Lost The graphics card stopped working; decoding goes on at the next starting point.
   --  @enum Encode_Unsupported The codec cannot hold such pictures, or not without losing what the caller did not
   --  agree to lose.
   --  @enum Encode_Not_Like A picture differs in kind from the one the encoder was configured with.
   --  @enum Encode_Time A picture has no time, or one that is not after that of the picture before.
   --  @enum Encode_Left_Out A picture was left out because the format cannot show it for so short a time (warning).
   --  @enum Encode_Failed A picture could not be encoded.
   --  @enum Time_Overflow A timestamp does not fit after conversion.
   --  @enum Time_Conflict Container and codec timing disagree.
   --  @enum Seek_No_Sync_Point No sync point on the requested side of the target.
   --  @enum Seek_Index_Built A seek index was built by scanning (information).
   --  @enum Seek_Position_Unknown The position after a seek is not known.
   --  @enum Colour_Assumed Colour metadata was missing; the documented fallback was assumed.
   --  @enum Colour_Unsupported A matrix, transfer or primaries value outside the supported conversions.
   --  @enum Colour_Conflict Container and codec colour metadata disagree.
   --  @enum Render_Unsupported_Orientation A transformation other than the supported orientations.
   --  @enum Render_Interlaced An interlaced picture was refused, or rendered as interleaved fields on request.
   --  @enum Render_HDR An HDR transfer was refused, or rendered without tone mapping on request.
   --  @enum Render_Primaries_Kept Primaries other than BT.709 were kept: no gamut conversion was applied.
   --  @enum Render_Bad_Request Render options, a frame layout or a target buffer are invalid.
   --  @enum Playback_Audio_Not_Decoded Audio is present but not decoded (video-only playback).
   --  @enum Playback_Clock_Fallback Timing was unavailable; the caller rate is used.
   --  @enum Playback_Frame_Dropped A late frame was dropped by the opt-in policy.
   --  @enum Subtitle_Bad_Cue A subtitle cue is malformed; the input was refused or the cue skipped.
   --  @enum Subtitle_Markup_Removed Markup was removed from cue text.
   --  @enum Subtitle_Unsupported A subtitle format outside the supported subset.
   --  @enum Subtitle_Missing_Font No font has a character of the text that was drawn.
   type Diagnostic_Code is
     (No_Diagnostic,
      --  General.
      Generic_Malformed, Generic_Truncated, Generic_Unsupported, Generic_Limit, Out_Of_Memory_Condition,
      Cancelled_By_Caller, Deadline_Passed, Invalid_Utf8_Replaced, Field_Truncated, Metadata_Limit,
      Track_Limit, Index_Limit, Depth_Limit, Packet_Limit, Work_Limit, Memory_Limit,
      --  Sources.
      Source_Open_Failed, Source_Read_Failed, Source_Seek_Failed, Source_Short_Read, Source_No_Progress,
      Source_Reentrant_Use, Source_Busy,
      --  Detection.
      Detect_Need_More, Detect_Recognised_Unsupported,
      --  Y4M.
      Y4M_Bad_Signature, Y4M_Bad_Parameter, Y4M_Missing_Size, Y4M_Unsupported_Chroma, Y4M_Interlaced,
      Y4M_Bad_Frame_Header, Y4M_Truncated_Frame, Y4M_Missing_Rate,
      --  Raw.
      Raw_Size_Mismatch, Raw_Unsupported_Layout,
      --  AVI.
      Avi_Bad_Chunk, Avi_Chunk_Overflow, Avi_Missing_Header, Avi_Bad_Stream_Header, Avi_Bad_Format,
      Avi_Index_Invalid, Avi_Index_Cycle, Avi_Index_Fallback_Scan, Avi_Unsupported_Index,
      Avi_Field_Pair_Unsupported, Avi_Unknown_Stream,
      --  JPEG.
      Jpeg_Decode_Failed, Jpeg_Missing_Huffman_Tables, Jpeg_Unsupported_Variant, Jpeg_Geometry_Changed,
      --  GIF.
      Gif_Decode_Failed, Gif_Zero_Delay, Gif_Bad_Block, Gif_Plain_Text_Not_Rendered, Gif_Zero_Duration_Loop,
      --  EBML / Matroska.
      Ebml_Bad_Vint, Ebml_Bad_Size, Ebml_Unknown_Size_Not_Allowed, Ebml_Bad_Header, Ebml_Nesting,
      Ebml_Unsupported_Version, Ebml_Crc_Mismatch, Mkv_Bad_Block, Mkv_Bad_Lacing, Mkv_Missing_Tracks, Mkv_Bad_Track,
      Mkv_Content_Encoding_Unsupported, Mkv_Encrypted, Mkv_Cue_Invalid, Mkv_Webm_Violation,
      Mkv_Unknown_Codec, Mkv_Bad_Timestamp, Mkv_Seek_Invalid,
      --  MP4 / QuickTime.
      Mp4_Bad_Box, Mp4_Box_Overflow, Mp4_Missing_Moov, Mp4_Bad_Sample_Table, Mp4_Sample_Outside_Mdat,
      Mp4_External_Reference, Mp4_Protected, Mp4_Unsupported_Edit, Mp4_Fragmented, Mp4_Bad_Fragment,
      Mp4_Unsupported_Sample_Entry, Mp4_Bad_Matrix, Mp4_Bad_Segment_Index,
      --  IVF.
      Ivf_Bad_Header, Ivf_Bad_Frame,
      --  MPEG transport, program and elementary streams.
      Mpeg_Sync_Lost, Mpeg_Bad_Table, Mpeg_Bad_Packet, Mpeg_Packets_Lost, Mpeg_Scrambled, Mpeg_Bad_Unit,
      Mpeg_Streams_Changed, Mpeg_Clock_Jump,
      --  Ogg.
      Ogg_Sync_Lost, Ogg_Bad_Packet, Ogg_Stream_Ignored,
      --  Flash video.
      Flv_Bad_Header, Flv_Bad_Tag, Flv_Sync_Lost, Flv_Truncated, Flv_Bad_Script, Flv_Track_Ignored,
      --  RCV.
      Rcv_Bad_Header,
      --  ASF.
      Asf_Bad_Header, Asf_Bad_Object, Asf_Bad_Packet, Asf_Truncated, Asf_Protected,
      --  MXF.
      Mxf_Bad_Partition, Mxf_Bad_Metadata, Mxf_Bad_Index, Mxf_Bad_Element, Mxf_Truncated, Mxf_Protected,
      Mxf_External_Essence, Mxf_Edits_Ignored,
      --  Codec bitstreams.
      Codec_Bad_Configuration, Codec_Bad_Bitstream, Codec_Missing_Reference, Codec_Unsupported_Tool,
      Codec_Checksum_Mismatch, Codec_Dimension_Change, Codec_Format_Changed,
      Codec_Card_Not_Used, Codec_Card_Lost,
      --  Encoding.
      Encode_Unsupported, Encode_Not_Like, Encode_Time, Encode_Left_Out, Encode_Failed,
      --  Time and seeking.
      Time_Overflow, Time_Conflict, Seek_No_Sync_Point, Seek_Index_Built, Seek_Position_Unknown,
      --  Colour and rendering.
      Colour_Assumed, Colour_Unsupported, Colour_Conflict, Render_Unsupported_Orientation,
      Render_Interlaced, Render_HDR, Render_Primaries_Kept, Render_Bad_Request,
      --  Playback.
      Playback_Audio_Not_Decoded, Playback_Clock_Fallback, Playback_Frame_Dropped,
      --  Subtitles.
      Subtitle_Bad_Cue, Subtitle_Markup_Removed, Subtitle_Unsupported, Subtitle_Missing_Font);

   --  The longest detail text, in bytes.
   Max_Detail : constant := 160;

   --  A bounded UTF-8 detail.
   subtype Detail_Length is Natural range 0 .. Max_Detail;

   --  One diagnostic.
   --  @field Code The stable code.
   --  @field Severity How serious it is.
   --  @field Offset_Known Whether Offset is a verified source offset.
   --  @field Offset The source byte offset when Offset_Known.
   --  @field Track The track concerned, or No_Track.
   --  @field Codec The codec concerned, or Unknown_Codec.
   --  @field Index_Known Whether Index is meaningful.
   --  @field Index A frame or sample index when Index_Known.
   --  @field Length The number of valid bytes of Detail.
   --  @field Detail Library-written UTF-8 context (parser element names, expected values).
   type Diagnostic is record
      Code         : Diagnostic_Code := No_Diagnostic;
      Severity     : Severity_Level := Information;
      Offset_Known : Boolean := False;
      Offset       : Byte_Count := 0;
      Track        : Track_Id := No_Track;
      Codec        : Codec_Id := Unknown_Codec;
      Index_Known  : Boolean := False;
      Index        : Natural_64 := 0;
      Length       : Detail_Length := 0;
      Detail       : String (1 .. Max_Detail) := [others => ' '];
   end record;

   --  The detail text of a diagnostic.
   --  @param Item The diagnostic.
   --  @return Its detail.
   function Detail_Text (Item : Diagnostic) return String is (Item.Detail (1 .. Item.Length));

   --  A diagnostic with a detail truncated to Max_Detail bytes at a UTF-8 boundary.
   --  @param Code The code.
   --  @param Severity The severity.
   --  @param Detail The detail text (library-written).
   --  @param Offset The source offset, or negative for none.
   --  @param Track The track, or No_Track.
   --  @return The diagnostic.
   function Make
     (Code     : Diagnostic_Code;
      Severity : Severity_Level := Error;
      Detail   : String := "";
      Offset   : Long_Long_Integer := -1;
      Track    : Track_Id := No_Track) return Diagnostic;

   --  The most diagnostics a list keeps.
   Max_Diagnostics : constant := 32;

   --  A position in a list.
   subtype Diagnostic_Index is Positive range 1 .. Max_Diagnostics;

   --  The kept diagnostics.
   type Diagnostic_Array is array (Diagnostic_Index) of Diagnostic;

   --  A bounded list of diagnostics.
   --  @field Count The number of kept diagnostics.
   --  @field Dropped How many were added after the list was full.
   --  @field Items The kept diagnostics, Items (1 .. Count).
   type Diagnostic_List is record
      Count   : Natural range 0 .. Max_Diagnostics := 0;
      Dropped : Natural_64 := 0;
      Items   : Diagnostic_Array;
   end record;

   --  An empty list.
   Empty : constant Diagnostic_List := (Count => 0, Dropped => 0, Items => [others => <>]);

   --  Add a diagnostic, or count it as dropped when the list is full.
   --  @param List The list.
   --  @param Item The diagnostic.
   procedure Add (List : in out Diagnostic_List; Item : Diagnostic);

   --  Add a diagnostic built from its parts.
   --  @param List The list.
   --  @param Code The code.
   --  @param Severity The severity.
   --  @param Detail The detail.
   --  @param Offset The source offset, or negative for none.
   --  @param Track The track or No_Track.
   procedure Add
     (List     : in out Diagnostic_List;
      Code     : Diagnostic_Code;
      Severity : Severity_Level := Error;
      Detail   : String := "";
      Offset   : Long_Long_Integer := -1;
      Track    : Track_Id := No_Track);

   --  Whether a list holds a diagnostic with a code.
   --  @param List The list.
   --  @param Code The code.
   --  @return True when an item has it.
   function Contains (List : Diagnostic_List; Code : Diagnostic_Code) return Boolean;

   --  A stable development string for a code, such as "avi_bad_chunk".
   --  @param Code The code.
   --  @return Its lower-case name.
   function Code_Image (Code : Diagnostic_Code) return String;

end Videolib.Diagnostics;

with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Diagnostics;
with Videolib.Limits;
with Videolib.Readers;

package Videolib.Subtitles is

   --  @summary
   --  Inert plain-text timed cues: SRT and WebVTT files and Matroska text subtitle tracks.
   --  @description
   --  Cues are parsed into a Cue_Track: bounded UTF-8 text, identifiers and settings, start and end times in
   --  nanoseconds, in a stable order (start time, then source order). Nothing in a cue is interpreted: no
   --  markup is executed, no style applied, no URL, font or other resource is opened. Markup is kept,
   --  stripped or refused by policy (Markup_Policy); WebVTT STYLE and REGION blocks and cue settings are
   --  kept as inert text or refused, never applied.
   --
   --  Supported inputs: SRT (no normative standard; the subset is in docs/SPECIFICATION.md), WebVTT (W3C
   --  WebVTT, the file syntax and timestamps), and the Matroska codecs S_TEXT/UTF8 and S_TEXT/WEBVTT as
   --  mapped by the Matroska codec specification (block time and BlockDuration give the cue's times;
   --  S_TEXT/WEBVTT settings and identifier come from the BlockAdditional). Styled (SSA/ASS), bitmap and the
   --  older WebM D_WEBVTT tracks are reported Unsupported_Codec.
   --
   --  A Cue_Track answers which cues are active at a media time (Active) and when that set next changes
   --  (Next_Change); Videolib.Playback uses it to follow the presentation.

   --  A standalone subtitle file format.
   --  @enum SRT SubRip text: numbered blocks with "HH:MM:SS,mmm --> HH:MM:SS,mmm" timings.
   --  @enum WebVTT A W3C WebVTT file.
   type Text_Format is (SRT, WebVTT);

   --  What to do with markup in cue text (WebVTT tags and character references; SRT and S_TEXT/UTF8 tags).
   --  @enum Keep_Markup Return the text as written; the application treats it as inert text.
   --  @enum Strip_Markup Remove tags and decode the WebVTT character references listed in
   --  docs/SPECIFICATION.md; the cue records that markup was removed.
   --  @enum Reject_Markup Refuse the input with Unsupported_Feature when a cue has markup, cue settings, or
   --  the file has STYLE or REGION blocks.
   type Markup_Policy is (Keep_Markup, Strip_Markup, Reject_Markup);

   --  What to do with a malformed cue (bad timing, end not after start, missing timing line).
   --  @enum Reject_Input Fail the whole input with Malformed.
   --  @enum Skip_Cue Leave the cue out, count it and keep a diagnostic.
   type Error_Policy is (Reject_Input, Skip_Cue);

   --  Parsing choices.
   --  @field Markup The markup policy.
   --  @field Errors The malformed-cue policy.
   type Parse_Options is record
      Markup : Markup_Policy := Strip_Markup;
      Errors : Error_Policy := Reject_Input;
   end record;

   --  Strip markup, reject malformed input.
   Default_Options : constant Parse_Options := (others => <>);

   --  One cue.
   --  @field Sequence The cue's position in the source (1 for the first cue kept), the tie-break of the order.
   --  @field Identifier The WebVTT cue identifier, or empty (SRT numbers are not kept).
   --  @field Start The start time in nanoseconds, included.
   --  @field Finish The end time in nanoseconds, excluded; always after Start.
   --  @field Text The cue text in UTF-8, lines separated by LF, after the markup policy.
   --  @field Settings The WebVTT cue settings list (or the text after an SRT timing) as written; not applied.
   --  @field Had_Markup Whether the source text had markup (removed under Strip_Markup).
   type Cue is record
      Sequence   : Positive := 1;
      Identifier : Ada.Strings.Unbounded.Unbounded_String;
      Start      : Tick := 0;
      Finish     : Tick := 0;
      Text       : Ada.Strings.Unbounded.Unbounded_String;
      Settings   : Ada.Strings.Unbounded.Unbounded_String;
      Had_Markup : Boolean := False;
   end record;

   --  A list of cues.
   package Cue_Vectors is new Ada.Containers.Vectors (Positive, Cue);

   --  The cues of one source in order of start time, then Sequence. Copying copies the cues.
   type Cue_Track is private;

   --  A track without cues.
   --  @return The empty track.
   function Empty return Cue_Track;

   --  The number of cues.
   --  @param Item The track.
   --  @return The count.
   function Length (Item : Cue_Track) return Natural;

   --  One cue in order.
   --  @param Item The track.
   --  @param Index From 1 to Length.
   --  @return The cue.
   function Element (Item : Cue_Track; Index : Positive) return Cue
     with Pre => Index <= Length (Item);

   --  The Matroska track the cues came from, or No_Track for a standalone file.
   --  @param Item The track.
   --  @return The track identifier.
   function Source_Track (Item : Cue_Track) return Track_Id;

   --  The container's language tag of the track, or empty.
   --  @param Item The track.
   --  @return The language.
   function Language (Item : Cue_Track) return String;

   --  Whether the source has styling that videolib does not apply (WebVTT STYLE or REGION blocks, cue
   --  settings).
   --  @param Item The track.
   --  @return True when styling was seen and kept inert.
   function Styled (Item : Cue_Track) return Boolean;

   --  The number of malformed cues left out under Skip_Cue.
   --  @param Item The track.
   --  @return The count.
   function Skipped (Item : Cue_Track) return Natural;

   --  Diagnostics of the parse (skipped cues with their line or packet, removed markup).
   --  @param Item The track.
   --  @return The bounded list.
   function Diagnostics (Item : Cue_Track) return Videolib.Diagnostics.Diagnostic_List;

   --  Parse a subtitle file held in memory.
   --  @param Data The file's bytes: UTF-8, an optional byte order mark, any of CR LF, LF or CR line ends.
   --  @param Format The format.
   --  @param Cues The cues; Empty on failure.
   --  @param Status Ok; Malformed (invalid UTF-8, a missing WEBVTT signature, or a malformed cue under
   --  Reject_Input); Unsupported_Feature (markup under Reject_Markup); Over_Limit (more than
   --  Max_Subtitle_Bytes, Max_Cues, or a text, identifier or settings longer than Max_Cue_Bytes).
   --  @param Options The policies.
   --  @param Bounds The limits.
   procedure Parse
     (Data    : Byte_Array;
      Format  : Text_Format;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Parse a subtitle file the caller names; only that file is read.
   --  @param Path The file's path.
   --  @param Format The format.
   --  @param Cues The cues; Empty on failure.
   --  @param Status As Parse, or Unreadable or Io_Error.
   --  @param Options The policies.
   --  @param Bounds The limits.
   procedure Parse_File
     (Path    : String;
      Format  : Text_Format;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Read every remaining packet of a text subtitle track from a reader and make its cues. The reader's
   --  selection becomes that track alone; open a fresh reader to get every cue.
   --  @param Reader The reader; Open.
   --  @param Track A subtitle track of the reader.
   --  @param Cues The cues; Empty on failure.
   --  @param Status As Parse; Invalid_Argument (not a subtitle track of the reader); Unsupported_Codec
   --  (styled, bitmap or D_WEBVTT tracks); Malformed also for a block without time or duration under
   --  Reject_Input; a reader failure.
   --  @param Options The policies.
   --  @param Bounds The limits; Max_Subtitle_Bytes bounds the track's text.
   procedure Load_Track
     (Reader  : in out Videolib.Readers.Reader;
      Track   : Track_Id;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Load_Track over a new reader of a file.
   --  @param Path The media file.
   --  @param Track The subtitle track.
   --  @param Cues The cues.
   --  @param Status As Load_Track, or an open failure.
   --  @param Options The policies.
   --  @param Bounds The limits.
   procedure Load_File
     (Path    : String;
      Track   : Track_Id;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Load_Track over a new reader of bytes.
   --  @param Data The media bytes.
   --  @param Track The subtitle track.
   --  @param Cues The cues.
   --  @param Status As Load_Track, or an open failure.
   --  @param Options The policies.
   --  @param Bounds The limits.
   procedure Load_Memory
     (Data    : Byte_Array;
      Track   : Track_Id;
      Cues    : out Cue_Track;
      Status  : out Status_Code;
      Options : Parse_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  The cues active at a media time (Start <= Time < Finish), in the track's order.
   --  @param Item The track.
   --  @param Time The media time in nanoseconds.
   --  @return The active cues; overlapping cues are all returned.
   function Active (Item : Cue_Track; Time : Tick) return Cue_Vectors.Vector;

   --  The earliest time after Time at which the active set changes (a cue starts or ends).
   --  @param Item The track.
   --  @param Time The media time in nanoseconds.
   --  @param Change The time of the change when Found.
   --  @param Found False when no cue starts or ends after Time.
   procedure Next_Change (Item : Cue_Track; Time : Tick; Change : out Tick; Found : out Boolean);

private
   package Tick_Vectors is new Ada.Containers.Vectors (Positive, Tick);

   type Cue_Track is record
      Cues       : Cue_Vectors.Vector;
      Max_Finish : Tick_Vectors.Vector;
      Track      : Track_Id := No_Track;
      Lang       : Ada.Strings.Unbounded.Unbounded_String;
      Is_Styled  : Boolean := False;
      --  The WebVTT text before the first cue, with its STYLE and REGION blocks.
      Head       : Ada.Strings.Unbounded.Unbounded_String;
      Skip_Count : Natural := 0;
      Diag       : Videolib.Diagnostics.Diagnostic_List := Videolib.Diagnostics.Empty;
   end record;
end Videolib.Subtitles;

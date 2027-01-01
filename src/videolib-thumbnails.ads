with Imagelib;
with Videolib.Decoders;
with Videolib.Filters;
with Videolib.Limits;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Seeking;
with Videolib.Subtitles.Drawing;
with Videolib.Timestamps;

package Videolib.Thumbnails is

   --  @summary
   --  Thumbnails: one decoded frame, chosen by an explicit caller policy, rendered to RGBA with its time.
   --  @description
   --  A thumbnail uses the same reader, decoder, seek and rendering paths as everything else; there is no
   --  separate shortcut decoder and no content heuristic. The policy is the caller's: the first frame (the
   --  default), the frame for a time, or the frame for a fraction of the known duration, located by a
   --  Videolib.Seeking mode (Exact_At_Or_After by default). The report gives the requested time, the frame's
   --  actual time (unknown, with Time_Status Timestamp_Unavailable, when the frame has none), whether the mode
   --  was met exactly and the rendering report. Writing the image to a file is the caller's choice
   --  (Imagelib.Encoding).


   --  Which frame a thumbnail shows.
   --  @enum First_Frame The first decoded frame of the default video track (for an open reader: the next
   --  frame from the reader's position).
   --  @enum At_Time The frame Mode locates for Time.
   --  @enum At_Fraction The frame Mode locates for Numerator / Denominator of the known duration (floored to
   --  nanoseconds); Timestamp_Unavailable when the duration is unknown.
   type Thumbnail_Policy is (First_Frame, At_Time, At_Fraction);

   --  A thumbnail request.
   --  @field Policy The policy.
   --  @field Time The time in nanoseconds, for At_Time.
   --  @field Numerator The fraction's numerator, for At_Fraction; at most Denominator.
   --  @field Denominator The fraction's denominator, for At_Fraction.
   --  @field Mode The seek mode for At_Time and At_Fraction.
   --  @field Render How the frame is rendered (by default fitted within 256 x 256, never enlarged).
   --  @field Filters What is done to the frame before (Videolib.Filters): by default an interlaced picture is
   --  deinterlaced. They see this one frame, so those that need its neighbours do without.
   --  @field Subtitles A track whose subtitles are drawn on the thumbnail, text in the fonts of the file and of the
   --  system; none by default. The whole file is read for them. For Extract_Memory and Extract_File only: Extract
   --  has a painter for it.
   type Thumbnail_Request is record
      Policy      : Thumbnail_Policy := First_Frame;
      Time        : Tick := 0;
      Numerator   : Natural_64 := 0;
      Denominator : Positive_64 := 1;
      Mode        : Videolib.Readers.Seek_Mode := Videolib.Readers.Exact_At_Or_After;
      Render      : Videolib.Rendering.Render_Options :=
        (Videolib.Rendering.Default_Options with delta
           Mode => Videolib.Rendering.Fit_Within, Width => 256, Height => 256);
      Filters     : Videolib.Filters.Filter_List := Videolib.Filters.Deinterlaced;
      Subtitles   : Track_Id := No_Track;
   end record;

   --  The default request: the first frame, fitted within 256 x 256.
   Default_Request : constant Thumbnail_Request := (others => <>);

   --  What a thumbnail is.
   --  @field Requested The requested time in nanoseconds; unknown for First_Frame.
   --  @field Actual The frame's presentation time in nanoseconds; may be unknown.
   --  @field Time_Status Ok when Actual is known, Timestamp_Unavailable otherwise.
   --  @field Exact Whether the frame meets the mode exactly (always for First_Frame).
   --  @field Render The rendering report: size, colour description used and diagnostics.
   --  @field Subtitles Ok, or why the subtitles asked for could not be read or drawn; the thumbnail is without them
   --  then.
   --  @field Has_Subtitles Whether subtitles were shown at that time and drawn.
   type Thumbnail_Report is record
      Requested     : Videolib.Timestamps.Timestamp;
      Actual        : Videolib.Timestamps.Timestamp;
      Time_Status   : Status_Code := Timestamp_Unavailable;
      Exact         : Boolean := False;
      Render        : Videolib.Rendering.Render_Report;
      Subtitles     : Status_Code := Ok;
      Has_Subtitles : Boolean := False;
   end record;

   --  Make a thumbnail from an open reader and a decoder configured for its video track.
   --  @param Item The navigator of the reader and the decoder.
   --  @param Reader The reader.
   --  @param Decoder The decoder.
   --  @param Request The request.
   --  @param Image The thumbnail, straight RGBA, when Status is Ok.
   --  @param Report Its description.
   --  @param Status Ok; Invalid_Argument (a fraction above 1), Timestamp_Unavailable, End_Of_Stream (no frame
   --  for the request), any status of Videolib.Seeking or Videolib.Rendering.
   --  @param Bounds The limits for pre-roll and rendering.
   --  @param Token Cooperative cancellation.
   --  @param Painter Draws its subtitles for the time of the frame on the thumbnail, when there is one.
   procedure Extract
     (Item    : in out Videolib.Seeking.Navigator;
      Reader  : in out Videolib.Readers.Reader;
      Decoder : in out Videolib.Decoders.Decoder;
      Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Painter : access Videolib.Subtitles.Drawing.Painter := null);

   --  Make a thumbnail from bytes in memory: open, select the default video track, configure, extract and
   --  close.
   --  @param Data The media.
   --  @param Request The request.
   --  @param Image The thumbnail, when Status is Ok.
   --  @param Report Its description.
   --  @param Status As for Extract with a reader, plus any status of opening, Unsupported_Codec when there is
   --  no decodable video track.
   --  @param Bounds The limits.
   --  @param Token Cooperative cancellation.
   procedure Extract_Memory
     (Data    : Byte_Array;
      Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Make a thumbnail from a file, as Extract_Memory.
   --  @param Path The file.
   --  @param Request The request.
   --  @param Image The thumbnail, when Status is Ok.
   --  @param Report Its description.
   --  @param Status As for Extract_Memory.
   --  @param Bounds The limits.
   --  @param Token Cooperative cancellation.
   --  @param Video Explicit video track to decode, or No_Track for the reader default.
   procedure Extract_File
     (Path    : String;
      Request : Thumbnail_Request;
      Image   : out Imagelib.Image;
      Report  : out Thumbnail_Report;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Video   : Track_Id := No_Track);

end Videolib.Thumbnails;

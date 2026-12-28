with Ada.Containers.Ordered_Maps;
with Ada.Containers.Vectors;
with Videolib.Diagnostics;
with Videolib.Limits;
with Videolib.Readers;
with Videolib.Subtitles.Bitmaps;
private with Videolib.Internal.Work_Budget;
private with Videolib.Tracks;

package Videolib.Subtitles.Pictures is

   --  @summary
   --  Picture subtitles: Blu-ray (PGS), DVD (VobSub) and DVB.
   --  @description
   --  These formats store subtitles as small pictures with a palette and a place on a canvas. A Picture_Track
   --  holds every one of them with its times, decoded and checked, in a compact form; Videolib.Subtitles.Bitmaps.Unpack
   --  gives the samples of one. Videolib.Subtitles.Drawing puts them on a video picture.
   --
   --  Sources: tracks of Matroska, MP4, MPEG transport and program streams (Load_Track, Load_File), .sup files of
   --  PGS (Parse_SUP) and pairs of .idx and .sub files of VobSub (Parse_VobSub).
   --
   --  Not supported: DVB objects coded as characters, whose table is private to the broadcaster, and DVB's
   --  disparity for 3D. DVB's alternative colour tables are passed over for the table every stream has beside them.

   use type Byte_Offset;

   --  A picture of palette samples.
   subtype Bitmap is Videolib.Subtitles.Bitmaps.Bitmap;

   --  A bitmap on the canvas.
   --  @field Left The column of its left edge.
   --  @field Top The row of its top edge.
   --  @field Forced Whether it is to be shown even when subtitles are off.
   --  @field Image The bitmap.
   type Placed_Bitmap is record
      Left, Top : Natural := 0;
      Forced    : Boolean := False;
      Image     : Bitmap;
   end record;

   --  Bitmaps in the order they are drawn.
   package Placed_Vectors is new Ada.Containers.Vectors (Positive, Placed_Bitmap);

   --  What is shown during a time.
   --  @field Start The start time in nanoseconds, included.
   --  @field Finish The end time in nanoseconds, excluded; Tick'Last when the source gives no end.
   --  @field Canvas_Width The width of the picture that the places refer to.
   --  @field Canvas_Height The height of that picture.
   --  @field Parts The bitmaps, at least one.
   type Picture is record
      Start, Finish               : Tick := 0;
      Canvas_Width, Canvas_Height : Positive := 1;
      Parts                       : Placed_Vectors.Vector;
   end record;

   --  A list of pictures.
   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Picture);

   --  The pictures of one source in order of their start.
   type Picture_Track is private;

   --  A track without pictures.
   --  @return The empty track.
   function Empty return Picture_Track;

   --  The number of pictures.
   --  @param Item The track.
   --  @return The count.
   function Length (Item : Picture_Track) return Natural;

   --  One picture in order.
   --  @param Item The track.
   --  @param Index From 1 to Length.
   --  @return The picture.
   function Element (Item : Picture_Track; Index : Positive) return Picture
     with Pre => Index <= Length (Item);

   --  The language, or empty.
   --  @param Item The track.
   --  @return The language of the track, or of the language chosen in an .idx file.
   function Language (Item : Picture_Track) return String;

   --  The number of damaged pictures left out under Skip_Cue.
   --  @param Item The track.
   --  @return The count.
   function Skipped (Item : Picture_Track) return Natural;

   --  Diagnostics of the parse.
   --  @param Item The track.
   --  @return The bounded list.
   function Diagnostics (Item : Picture_Track) return Videolib.Diagnostics.Diagnostic_List;

   --  The pictures shown at a media time (Start <= Time < Finish).
   --  @param Item The track.
   --  @param Time The media time in nanoseconds.
   --  @return The pictures, none or one with the formats supported.
   function Active (Item : Picture_Track; Time : Tick) return Picture_Vectors.Vector;

   --  The earliest time after Time at which that set changes.
   --  @param Item The track.
   --  @param Time The media time in nanoseconds.
   --  @param Change The time of the change when Found.
   --  @param Found False when nothing changes after Time.
   procedure Next_Change (Item : Picture_Track; Time : Tick; Change : out Tick; Found : out Boolean);

   --  Read every remaining packet of a picture subtitle track and decode its pictures. The reader's selection
   --  becomes that track alone.
   --  @param Reader The reader; Open.
   --  @param Track A subtitle track of the reader.
   --  @param Pictures The pictures; Empty on failure.
   --  @param Status Ok; Invalid_Argument (not a subtitle track, or no such service); Unsupported_Codec (not one of
   --  these formats); Malformed (damage under Reject_Input); Over_Limit (more than
   --  Max_Picture_Subtitle_Bytes of packets, Max_Cues pictures, Max_Session_Memory of decoded pictures, a bitmap
   --  beyond Max_Side,
   --  or Max_Work_Units); Cancelled; a reader failure.
   --  @param Service Which of the DVB services that share the track, in the order of its descriptor.
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   --  @param Token Cancels the call.
   procedure Load_Track
     (Reader   : in out Videolib.Readers.Reader;
      Track    : Track_Id;
      Pictures : out Picture_Track;
      Status   : out Status_Code;
      Service  : Positive := 1;
      Errors   : Error_Policy := Skip_Cue;
      Bounds   : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Load_Track over a new reader of a file; the file needs no video track.
   --  @param Path The media file.
   --  @param Track The subtitle track.
   --  @param Pictures The pictures.
   --  @param Status As Load_Track, or an open failure.
   --  @param Service As for Load_Track.
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   --  @param Token Cancels the call.
   procedure Load_File
     (Path     : String;
      Track    : Track_Id;
      Pictures : out Picture_Track;
      Status   : out Status_Code;
      Service  : Positive := 1;
      Errors   : Error_Policy := Skip_Cue;
      Bounds   : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Decode a .sup file of PGS subtitles.
   --  @param Data The file's bytes.
   --  @param Pictures The pictures; Empty on failure.
   --  @param Status As Load_Track.
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   --  @param Token Cancels the call.
   procedure Parse_SUP
     (Data     : Byte_Array;
      Pictures : out Picture_Track;
      Status   : out Status_Code;
      Errors   : Error_Policy := Skip_Cue;
      Bounds   : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Decode a VobSub pair. Its custom colours are not applied: the pictures keep the palette of the disc.
   --  @param Index The bytes of the .idx file.
   --  @param Data The bytes of the .sub file.
   --  @param Pictures The pictures; Empty on failure.
   --  @param Status As Load_Track; Malformed also for an index without a size or a readable palette, and
   --  Invalid_Argument for a language that is not there.
   --  @param Entry_Number Which of the index's languages, from 1; 0 for the one its langidx names.
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   --  @param Token Cancels the call.
   procedure Parse_VobSub
     (Index        : Byte_Array;
      Data         : Byte_Array;
      Pictures     : out Picture_Track;
      Status       : out Status_Code;
      Entry_Number : Natural := 0;
      Errors       : Error_Policy := Skip_Cue;
      Bounds       : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token        : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

private
   package Byte_Vectors renames Videolib.Tracks.Byte_Vectors;

   subtype Colour is Videolib.Subtitles.Bitmaps.Colour;
   subtype Palette is Videolib.Subtitles.Bitmaps.Palette;
   use type Palette;

   type Picture_Track is record
      Pictures   : Picture_Vectors.Vector;
      Lang       : Ada.Strings.Unbounded.Unbounded_String;
      Skip_Count : Natural := 0;
      Diag       : Videolib.Diagnostics.Diagnostic_List := Videolib.Diagnostics.Empty;
   end record;

   --  A track being made.
   --  @field Result What there is so far.
   --  @field Errors The policy.
   --  @field Bounds The limits.
   --  @field Work The work budget; a unit is a sample.
   --  @field Stored The memory of the pictures so far.
   --  @field Number The packet or segment being read, for diagnostics.
   type Builder is record
      Result : Picture_Track;
      Errors : Error_Policy := Skip_Cue;
      Bounds : Videolib.Limits.Limit_Set;
      Work   : Videolib.Internal.Work_Budget.Budget;
      Stored : Byte_Count := 0;
      Number : Natural := 0;
   end record;

   --  A two-dimensional field of samples while it is decoded.
   type Samples_Access is access Byte_Array;
   --  Release samples.
   --  @param Item The samples; null afterwards.
   procedure Free (Item : in out Samples_Access);

   --  The bytes of a vector.
   --  @param Item The vector.
   --  @return Its bytes, from index 0.
   function Bytes_Of (Item : Byte_Vectors.Vector) return Byte_Array;

   --  Space for samples, all 0; charged as work.
   --  @param B What is being made.
   --  @param Wide The columns.
   --  @param High The rows.
   --  @param Samples The space; what was there is released.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Allocate
     (B : in out Builder; Wide, High : Positive; Samples : in out Samples_Access; Status : in out Status_Code);

   --  Pack samples.
   --  @param B What is being made.
   --  @param Samples The samples, row by row: numbers of colours.
   --  @param Wide The columns.
   --  @param High The rows.
   --  @param Shades The colours.
   --  @param Image Gets the packed picture.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Pack
     (B       : in out Builder;
      Samples : Byte_Array;
      Wide    : Positive;
      High    : Positive;
      Shades  : Palette;
      Image   : in out Bitmap;
      Status  : in out Status_Code)
     with Pre => Samples'Length = Byte_Offset (Wide) * Byte_Offset (High);

   --  End the last picture at Time if it has no end yet or a later one.
   --  @param B What is being made.
   --  @param Time The end.
   procedure End_Last (B : in out Builder; Time : Tick);

   --  Add a picture, which ends the one before it. One that is not after it takes its place.
   --  @param B What is being made.
   --  @param Item The picture.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Add (B : in out Builder; Item : Picture; Status : in out Status_Code);

   --  Damage: Malformed, or counted under Skip_Cue with Status Ok.
   --  @param B What is being made.
   --  @param Detail What is damaged.
   --  @param Status Ok when it is only counted, else Malformed.
   procedure Damage (B : in out Builder; Detail : String; Status : in out Status_Code);

   --  A colour of ITU-R BT.601, or of BT.709, in limited range.
   --  @param Y The luma.
   --  @param Cb The blue difference.
   --  @param Cr The red difference.
   --  @param Alpha How opaque it is.
   --  @param HD Whether BT.709 applies.
   --  @return The colour.
   function To_Colour (Y, Cb, Cr, Alpha : Byte; HD : Boolean := False) return Colour;

   --  A number of one to three bytes, the highest first.
   --  @param Data The bytes.
   --  @param Index Where it begins.
   --  @param Count How many bytes it has.
   --  @return The number.
   function Number_At (Data : Byte_Array; Index : Byte_Offset; Count : Positive) return Natural
     with Pre => Index >= Data'First and then Count <= 3 and then Data'Last - Index >= Byte_Offset (Count) - 1;

   --  A place in bits: Index is the byte, Bit counts from its high end.
   --  @field Index The byte.
   --  @field Bit The bit, 0 for the highest.
   type Bit_Place is record
      Index : Byte_Offset := 1;
      Bit   : Natural range 0 .. 7 := 0;
   end record;

   --  Take Count bits at a place; past Last they are 0 and Good is False.
   --  @param Data The bytes.
   --  @param Last The last byte that may be read.
   --  @param Place Where to read; moved on.
   --  @param Count How many bits.
   --  @param Value Their number.
   --  @param Good Set to False when the bits end.
   procedure Take
     (Data  : Byte_Array;
      Last  : Byte_Offset;
      Place : in out Bit_Place;
      Count : Positive;
      Value : out Natural;
      Good  : in out Boolean)
     with Pre => Count <= 8 and then Last <= Data'Last and then Place.Index >= Data'First;

   --  Go to the next whole byte.
   --  @param Place The place.
   procedure Align (Place : in out Bit_Place);

   package Palette_Maps is new Ada.Containers.Ordered_Maps (Natural, Palette);
end Videolib.Subtitles.Pictures;

with Imagelib;
with Videolib.Diagnostics;
with Videolib.Limits;
with Videolib.Readers;
with Videolib.Subtitles.Pictures;
with Videolib.Subtitles.Scripts;

private with Ada.Containers.Ordered_Maps;
private with Ada.Finalization;
private with Videolib.Internal.Font_Sets;

package Videolib.Subtitles.Drawing is

   --  @summary
   --  Draws the subtitles of a time onto a picture.
   --  @description
   --  A Painter holds one source of subtitles, a Script or a Picture_Track, and the fonts to draw it with. Draw
   --  lays what is shown at a media time over an RGBA picture of any size: the subtitle's canvas is stretched
   --  over the whole picture, while letters keep their proportions. Pictures are laid over it as they are when
   --  they need no scaling.
   --
   --  Text needs fonts: those the media file brought along, fonts given as bytes, folders, or the folders of the
   --  operating system, which are only looked at when Add_System_Fonts asks for it. A character that the wanted
   --  font lacks is taken from another. Text that runs from right to left is ordered and Arabic letters are
   --  joined; the scripts of India and South-East Asia that need more than that are drawn letter by letter.
   --
   --  A painter remembers where it has put events that keep clear of one another, so that they stay there, and
   --  what it has drawn last: laying it over the pictures that follow takes little time until it changes. It is
   --  used by one task at a time.

   --  A source of subtitles with the fonts to draw it.
   type Painter is tagged limited private;

   --  Read the active text cues without drawing or interpreting markup.
   --  @param Item Loaded subtitle source.
   --  @param Time Media timestamp in nanoseconds.
   --  @param Limit Maximum result length in bytes.
   --  @return UTF-8 text in script order separated by LF, empty for bitmap subtitles.
   function Active_Text (Item : Painter; Time : Tick; Limit : Positive) return String;

   --  Draw a script from now on.
   --  @param Item The painter.
   --  @param Source The script.
   --  @param Use_Its_Fonts Whether fonts that it brought along are added to the painter's.
   procedure Use_Script
     (Item : in out Painter; Source : Videolib.Subtitles.Scripts.Script; Use_Its_Fonts : Boolean := True);

   --  Draw a track of pictures from now on.
   --  @param Item The painter.
   --  @param Source The pictures.
   procedure Use_Pictures (Item : in out Painter; Source : Videolib.Subtitles.Pictures.Picture_Track);

   --  Draw nothing from now on. The fonts stay.
   --  @param Item The painter.
   procedure Clear (Item : in out Painter);

   --  Whether the painter has a script or pictures.
   --  @param Item The painter.
   --  @return False after Clear and in the beginning.
   function Has_Source (Item : Painter) return Boolean;

   --  Add a font held in memory: TrueType, OpenType or a collection.
   --  @param Item The painter.
   --  @param Data The font file's bytes.
   --  @param Status Ok; Malformed when it is no font.
   procedure Add_Font (Item : in out Painter; Data : Byte_Array; Status : out Status_Code);

   --  Add the fonts in a folder and its folders. Only their names are read now.
   --  @param Item The painter.
   --  @param Path The folder; one that is not there has no fonts.
   procedure Add_Fonts_In (Item : in out Painter; Path : String);

   --  Add the fonts of the operating system.
   --  @param Item The painter.
   procedure Add_System_Fonts (Item : in out Painter);

   --  Read a subtitle track, or the captions in a video track, of an open reader and draw it from now on. The
   --  reader's selection becomes that track alone.
   --  @param Item The painter; without a source on failure.
   --  @param Reader The reader; Open.
   --  @param Track The track.
   --  @param Status Ok, or a failure of Load_Track in Videolib.Subtitles.Scripts or Videolib.Subtitles.Pictures.
   --  @param Service Which captions, or which page of DVB subtitles, as there.
   --  @param Bounds The limits.
   --  @param Token Cancels the reading.
   procedure Load_Track
     (Item    : in out Painter;
      Reader  : in out Videolib.Readers.Reader;
      Track   : Track_Id;
      Status  : out Status_Code;
      Service : Positive := 1;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Read a track of a media file and draw it from now on, text with the fonts attached to the file. The whole
   --  file is gone through, which takes time when it is large.
   --  @param Item The painter; without a source on failure.
   --  @param Path The file.
   --  @param Track The track.
   --  @param Status As Load_Track, or an open failure.
   --  @param Service As for Load_Track.
   --  @param Bounds The limits.
   --  @param Token Cancels the reading.
   procedure Load_File
     (Item    : in out Painter;
      Path    : String;
      Track   : Track_Id;
      Status  : out Status_Code;
      Service : Positive := 1;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  How many fonts there are.
   --  @param Item The painter.
   --  @return The count of faces.
   function Font_Count (Item : Painter) return Natural;

   --  Optional viewer preferences for text. Shapes and bitmap captions keep their original colours.
   --  @field Family Font family to use in place of the source font. Empty keeps the source.
   --  @field Recolour Whether to replace the primary text colour.
   --  @field Foreground Text colour and opacity.
   --  @field Box Whether to place a background behind text.
   --  @field Background Box colour and opacity.
   type Text_Preferences is record
      Family : Ada.Strings.Unbounded.Unbounded_String;
      Recolour : Boolean := False;
      Foreground : Videolib.Subtitles.Scripts.Colour := (255, 255, 255, 255);
      Box : Boolean := False;
      Background : Videolib.Subtitles.Scripts.Colour := (0, 0, 0, 192);
   end record;

   --  How subtitles are drawn.
   --  @field Text Viewer overrides for text captions.
   --  @field Default_Font The font family for text whose font is not there.
   --  @field Text_Scale All text is drawn larger or smaller by this, from 0.1 to 10.0; pictures are not.
   --  @field Forced_Only Whether only pictures are drawn that are marked as forced; text never is.
   --  @field Video_Height The height of the coded video when the picture is a scaled one: blur, and outlines of
   --  scripts that ask for it, are measured in its pixels. 0 when the picture has the video's size.
   --  @field Token Cancels the drawing.
   type Drawing_Options is record
      Text : Text_Preferences;
      Default_Font : Ada.Strings.Unbounded.Unbounded_String :=
        Ada.Strings.Unbounded.To_Unbounded_String ("sans-serif");
      Text_Scale   : Float := 1.0;
      Forced_Only  : Boolean := False;
      Video_Height : Natural := 0;
      Token        : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
   end record;

   --  Text in the default family at its own size, and every picture.
   --  @return The defaults.
   function Default_Options return Drawing_Options;

   --  Lay the subtitles of a time over a picture.
   --  @param Item The painter.
   --  @param Time The media time in nanoseconds.
   --  @param Picture The picture: R, G, B and straight alpha.
   --  @param Drawn Whether anything was shown at that time and drawn.
   --  @param Status Ok; Over_Limit when the drawing would take too much work, which leaves the picture as it was;
   --  Cancelled.
   --  @param Options How to draw.
   procedure Draw
     (Item    : in out Painter;
      Time    : Tick;
      Picture : in out Imagelib.Image;
      Drawn   : out Boolean;
      Status  : out Status_Code;
      Options : Drawing_Options := Default_Options);

   --  Whether the subtitles may look different at two times, so that one drawing does not do for both.
   --  @param Item The painter.
   --  @param Earlier A media time.
   --  @param Later A media time that is not before it.
   --  @return False when they certainly look the same.
   function Changes_Between (Item : Painter; Earlier, Later : Tick) return Boolean;

   --  What went wrong while drawing: characters no font has, and missing fonts.
   --  @param Item The painter.
   --  @return The bounded list.
   function Diagnostics (Item : Painter) return Videolib.Diagnostics.Diagnostic_List;

private

   type Source_Kind is (Nothing, Script_Source, Picture_Source);

   --  Where an event has been put, in pixels. Edge, which is part of it, is for the outline above and below.
   type Rectangle is record
      Left, Top, Right, Bottom : Float := 0.0;
      Edge                     : Float := 0.0;
   end record;

   --  What is drawn before it is laid over a picture: R, G, B and straight alpha. Only the pixels within the box
   --  First_X to Last_X, First_Y to Last_Y can be other than clear.
   type Sample_Access is access Byte_Array;
   type Layer is record
      Width, Height    : Natural := 0;
      Samples          : Sample_Access;
      First_X, First_Y : Natural := Natural'Last;
      Last_X, Last_Y   : Integer := -1;
   end record;

   package Rectangle_Maps is new Ada.Containers.Ordered_Maps (Positive, Rectangle);

   type Painter is new Ada.Finalization.Limited_Controlled with record
      Kind         : Source_Kind := Nothing;
      Script       : Videolib.Subtitles.Scripts.Script;
      Pictures     : Videolib.Subtitles.Pictures.Picture_Track;
      Fonts        : Videolib.Internal.Font_Sets.Font_Set;
      --  The places of events for a picture of this size and text of this scale.
      Placed       : Rectangle_Maps.Map;
      Wide, High   : Natural := 0;
      Scale        : Float := 1.0;
      Diag         : Videolib.Diagnostics.Diagnostic_List := Videolib.Diagnostics.Empty;
      --  What was drawn last, for which time and how, and how that ended.
      Shown        : Layer;
      Is_Ready     : Boolean := False;
      Ready_Time   : Tick := 0;
      Ready_Way    : Drawing_Options;
      Ready_Drawn  : Boolean := False;
      Ready_Status : Status_Code := Ok;
   end record;

   --  Releases the layer.
   --  @param Item The object being finalised.
   overriding procedure Finalize (Item : in out Painter);

   --  Draw a script onto a clear layer of at least one pixel.
   --  @param Item The painter.
   --  @param Time The media time.
   --  @param Picture The layer.
   --  @param Drawn Whether anything was shown.
   --  @param Status Set when something could not be drawn.
   --  @param Options How to draw.
   procedure Draw_Script
     (Item    : in out Painter;
      Time    : Tick;
      Picture : in out Layer;
      Drawn   : out Boolean;
      Status  : in out Status_Code;
      Options : Drawing_Options);

   --  Draw picture subtitles onto a clear layer of at least one pixel.
   --  @param Item The painter.
   --  @param Time The media time.
   --  @param Picture The layer.
   --  @param Drawn Whether anything was shown.
   --  @param Options How to draw.
   procedure Draw_Pictures
     (Item    : in out Painter;
      Time    : Tick;
      Picture : in out Layer;
      Drawn   : out Boolean;
      Options : Drawing_Options);

   --  Lay a colour over a pixel.
   --  @param Picture The layer.
   --  @param X The column.
   --  @param Y The row.
   --  @param Red The colour's red.
   --  @param Green Its green.
   --  @param Blue Its blue.
   --  @param Alpha How opaque it is.
   procedure Blend (Picture : in out Layer; X, Y : Natural; Red, Green, Blue, Alpha : Byte);

end Videolib.Subtitles.Drawing;

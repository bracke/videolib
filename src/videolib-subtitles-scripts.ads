with Videolib.Subtitles.Bitmaps;
private with Videolib.Tracks;

package Videolib.Subtitles.Scripts is

   --  @summary
   --  Subtitles with styles, places and animation, whatever their format.
   --  @description
   --  A Script holds the events of one source: SubStation Alpha (SSA and ASS), MP4 timed text (tx3g), WebVTT with
   --  its settings, TTML and CEA-608 and CEA-708 captions. All of them come out in one form: Resolve gives what an
   --  event shows at a time, as pieces of text with their looks, its place and its clip, with every tag and
   --  animation worked out. Nothing is drawn here (Videolib.Subtitles.Drawing does that) and nothing is opened:
   --  a font is a name, or bytes that the media file brought along.
   --
   --  Lengths and places are in the units of the script's canvas (Canvas_Width by Canvas_Height), which is
   --  stretched over the picture.

   --  A colour with straight alpha.
   subtype Colour is Videolib.Subtitles.Bitmaps.Colour;

   --  Where an event or its anchor is: the numeric keypad's keys, 1 at the bottom left and 9 at the top right.
   subtype Keypad is Positive range 1 .. 9;

   --  How a karaoke syllable is shown.
   --  @enum No_Karaoke Plain text in the primary colour.
   --  @enum Unsung The syllable's time has not come: the secondary colour.
   --  @enum Sweeping The primary colour covers Sung_Part of it from the left.
   --  @enum No_Outline The time has not come, and until then it has no outline.
   type Karaoke_State is (No_Karaoke, Unsung, Sweeping, No_Outline);

   --  How a piece of text looks.
   --  @field Font The font family; one that begins with "@" is for vertical text.
   --  @field Size The height of a line of the font.
   --  @field Weight 400 for regular and 700 for bold.
   --  @field Italic Slanted.
   --  @field Underline Underlined.
   --  @field Strike Struck through.
   --  @field Primary The colour of the text.
   --  @field Secondary The colour of text not sung yet.
   --  @field Outline The colour of the outline, or of the box.
   --  @field Back The colour of the shadow.
   --  @field Border_X The outline's width to the sides.
   --  @field Border_Y The outline's width up and down.
   --  @field Shadow_X How far right the shadow is.
   --  @field Shadow_Y How far down the shadow is.
   --  @field Edge_Blur How often the outline's edge is softened.
   --  @field Blur The strength of a Gaussian blur of the outline's edge.
   --  @field Scale_X Horizontal stretch; 1.0 for none.
   --  @field Scale_Y Vertical stretch.
   --  @field Spacing The space added between letters.
   --  @field Angle_X Rotation around the horizontal axis, in degrees.
   --  @field Angle_Y Rotation around the vertical axis.
   --  @field Angle_Z Rotation in the plane, counterclockwise.
   --  @field Shear_X Horizontal shear.
   --  @field Shear_Y Vertical shear.
   --  @field Box Whether a box in the outline colour stands behind the text in place of an outline.
   --  @field Karaoke How a syllable is shown.
   --  @field Sung_Part With Sweeping, how much of it is sung, from 0.0 to 1.0.
   type Look is record
      Font                         : Ada.Strings.Unbounded.Unbounded_String;
      Size                         : Float := 18.0;
      Weight                       : Natural := 400;
      Italic, Underline, Strike    : Boolean := False;
      Primary, Secondary           : Colour := (255, 255, 255, 255);
      Outline, Back                : Colour := (0, 0, 0, 255);
      Border_X, Border_Y           : Float := 0.0;
      Shadow_X, Shadow_Y           : Float := 0.0;
      Edge_Blur                    : Natural := 0;
      Blur                         : Float := 0.0;
      Scale_X, Scale_Y             : Float := 1.0;
      Spacing                      : Float := 0.0;
      Angle_X, Angle_Y, Angle_Z    : Float := 0.0;
      Shear_X, Shear_Y             : Float := 0.0;
      Box                          : Boolean := False;
      Karaoke                      : Karaoke_State := No_Karaoke;
      Sung_Part                    : Float := 0.0;
   end record;

   --  What a piece is.
   --  @enum Words Text on one line.
   --  @enum Line_Break The end of a line.
   --  @enum Shape A drawing.
   type Piece_Kind is (Words, Line_Break, Shape);

   --  A part of an event with one look.
   --  @field Kind What it is.
   --  @field Text With Words the UTF-8 text; with Shape the drawing commands of SubStation Alpha (m, n, l, b, s,
   --  p, c and coordinates).
   --  @field Style Its look.
   --  @field Shape_Scale With Shape, how many units of the drawing are one of the canvas.
   --  @field Shape_Shift With Shape, how far down it is moved.
   type Piece is record
      Kind        : Piece_Kind := Words;
      Text        : Ada.Strings.Unbounded.Unbounded_String;
      Style       : Look;
      Shape_Scale : Float := 1.0;
      Shape_Shift : Float := 0.0;
   end record;

   --  Pieces in reading order.
   package Piece_Vectors is new Ada.Containers.Vectors (Positive, Piece);

   --  How lines are broken that are too long.
   --  @enum Balanced Into lines of similar length, the first no shorter than the others.
   --  @enum Full_Lines Each line takes the words that fit.
   --  @enum No_Wrapping Only where a Line_Break is.
   --  @enum Balanced_Below As Balanced, with the last line no shorter than the others.
   type Wrapping is (Balanced, Full_Lines, No_Wrapping, Balanced_Below);

   --  What part of the canvas an event may touch.
   --  @enum Everywhere All of it.
   --  @enum Inside Only the inside of the rectangle or shape.
   --  @enum Outside Only the outside.
   type Clipping is (Everywhere, Inside, Outside);

   --  Movement of a whole event.
   --  @enum No_Movement None.
   --  @enum Banner The text, on one line, runs through the picture from side to side.
   --  @enum Scroll_Up The lines run up between two heights.
   --  @enum Scroll_Down The lines run down between two heights.
   type Movement is (No_Movement, Banner, Scroll_Up, Scroll_Down);

   --  What an event shows at a time.
   --  @field Layer Events of a higher layer are drawn over those of a lower one.
   --  @field Alignment Its corner, edge or centre that is at its place.
   --  @field Left The margin at the left.
   --  @field Right The margin at the right.
   --  @field Vertical The margin at the top or bottom.
   --  @field Positioned Whether X and Y give its place; else it is put at the margins, clear of others.
   --  @field X The place's column.
   --  @field Y The place's row.
   --  @field Has_Origin Whether rotation is around Origin_X and Origin_Y and not the place.
   --  @field Origin_X The column.
   --  @field Origin_Y The row.
   --  @field Opacity 1.0, or less while it fades.
   --  @field Wrap How long lines are broken.
   --  @field Clip Whether there is a clip.
   --  @field Clip_Left With a rectangle, its left.
   --  @field Clip_Top Its top.
   --  @field Clip_Right Its right.
   --  @field Clip_Bottom Its bottom.
   --  @field Clip_Shape The drawing commands of a clip that is no rectangle, else empty.
   --  @field Clip_Scale How many units of that drawing are one of the canvas.
   --  @field Moves Movement of the whole.
   --  @field Travelled With movement, how far it has come.
   --  @field To_Right With Banner, whether it runs from left to right.
   --  @field Upper With Scroll_Up and Scroll_Down, the upper of the two heights.
   --  @field Lower The lower.
   --  @field Soft_Edge How wide the edge is at which moving text fades.
   --  @field By_Letters Whether the first letter of a line decides that it runs from right to left; else its
   --  text runs from left to right.
   --  @field Pieces The text.
   type Shown_Event is record
      Layer                         : Integer := 0;
      Alignment                     : Keypad := 2;
      Left, Right, Vertical         : Float := 0.0;
      Positioned                    : Boolean := False;
      X, Y                          : Float := 0.0;
      Has_Origin                    : Boolean := False;
      Origin_X, Origin_Y            : Float := 0.0;
      Opacity                       : Float := 1.0;
      Wrap                          : Wrapping := Balanced;
      Clip                          : Clipping := Everywhere;
      Clip_Left, Clip_Top           : Float := 0.0;
      Clip_Right, Clip_Bottom       : Float := 0.0;
      Clip_Shape                    : Ada.Strings.Unbounded.Unbounded_String;
      Clip_Scale                    : Float := 1.0;
      Moves                         : Movement := No_Movement;
      Travelled                     : Float := 0.0;
      To_Right                      : Boolean := False;
      Upper, Lower                  : Float := 0.0;
      Soft_Edge                     : Float := 0.0;
      By_Letters                    : Boolean := True;
      Pieces                        : Piece_Vectors.Vector;
   end record;

   --  The styled subtitles of one source, in order of start, then source order.
   type Script is private;

   --  A script without events.
   --  @return The empty script.
   function Empty return Script;

   --  The number of events.
   --  @param Item The script.
   --  @return The count.
   function Length (Item : Script) return Natural;

   --  When an event starts.
   --  @param Item The script.
   --  @param Index From 1 to Length.
   --  @return The time in nanoseconds, included.
   function Start (Item : Script; Index : Positive) return Tick
     with Pre => Index <= Length (Item);

   --  When an event ends.
   --  @param Item The script.
   --  @param Index From 1 to Length.
   --  @return The time in nanoseconds, excluded.
   function Finish (Item : Script; Index : Positive) return Tick
     with Pre => Index <= Length (Item);

   --  The name of an event's style, or empty.
   --  @param Item The script.
   --  @param Index From 1 to Length.
   --  @return The name.
   function Style_Name (Item : Script; Index : Positive) return String
     with Pre => Index <= Length (Item);

   --  An event's text without tags and drawings.
   --  @param Item The script.
   --  @param Index From 1 to Length.
   --  @return UTF-8 text, lines separated by LF.
   function Plain_Text (Item : Script; Index : Positive) return String
     with Pre => Index <= Length (Item);

   --  Whether an event looks different at different times of its own.
   --  @param Item The script.
   --  @param Index From 1 to Length.
   --  @return True with movement, fading, animation or karaoke.
   function Animated (Item : Script; Index : Positive) return Boolean
     with Pre => Index <= Length (Item);

   --  What an event shows at a time.
   --  @param Item The script.
   --  @param Index From 1 to Length.
   --  @param Time The media time; one outside the event counts as its nearer end.
   --  @return The pieces with all tags worked out.
   function Resolve (Item : Script; Index : Positive; Time : Tick) return Shown_Event
     with Pre => Index <= Length (Item);

   --  Indexes of events.
   package Index_Vectors is new Ada.Containers.Vectors (Positive, Positive);

   --  The events shown at a media time (Start <= Time < Finish), in the script's order.
   --  @param Item The script.
   --  @param Time The media time in nanoseconds.
   --  @return Their indexes.
   function Active (Item : Script; Time : Tick) return Index_Vectors.Vector;

   --  The earliest time after Time at which an event starts or ends.
   --  @param Item The script.
   --  @param Time The media time in nanoseconds.
   --  @param Change The time of the change when Found.
   --  @param Found False when nothing starts or ends after Time.
   procedure Next_Change (Item : Script; Time : Tick; Change : out Tick; Found : out Boolean);

   --  The width of the canvas that lengths and places refer to.
   --  @param Item The script.
   --  @return The width.
   function Canvas_Width (Item : Script) return Positive;

   --  The height of that canvas.
   --  @param Item The script.
   --  @return The height.
   function Canvas_Height (Item : Script) return Positive;

   --  Whether outlines, shadows and blur grow with the picture; else they are pixels of the picture.
   --  @param Item The script.
   --  @return The script's choice.
   function Scaled_Borders (Item : Script) return Boolean;

   --  The height of the video that the script was made for, to which blur and the depth of rotated text refer.
   --  @param Item The script.
   --  @return The height in pixels, or 0 when the script does not say.
   function Layout_Height (Item : Script) return Natural;

   --  The language, or empty.
   --  @param Item The script.
   --  @return The language of the track.
   function Language (Item : Script) return String;

   --  The number of malformed events left out under Skip_Cue.
   --  @param Item The script.
   --  @return The count.
   function Skipped (Item : Script) return Natural;

   --  Diagnostics of the parse.
   --  @param Item The script.
   --  @return The bounded list.
   function Diagnostics (Item : Script) return Videolib.Diagnostics.Diagnostic_List;

   --  The number of fonts the source brought along.
   --  @param Item The script.
   --  @return The count.
   function Font_Count (Item : Script) return Natural;

   --  The bytes of one of those fonts. They are not checked.
   --  @param Item The script.
   --  @param Index From 1 to Font_Count.
   --  @return The font file.
   function Font_Data (Item : Script; Index : Positive) return Byte_Array
     with Pre => Index <= Font_Count (Item);

   --  The events as plain cues.
   --  @param Item The script.
   --  @return A cue for each event that has text.
   function To_Cues (Item : Script) return Cue_Track;

   --  Cues with their settings and markup applied: WebVTT's cue settings and tags, and the b, i, u, s and font
   --  tags of SRT. Parse the cues with Keep_Markup; from others only the text is left.
   --  @param Cues The cues.
   --  @param Format Which markup they have.
   --  @return The script; a WebVTT line is placed on a canvas of 16 by 9.
   function From_Cues (Cues : Cue_Track; Format : Text_Format) return Script;

   --  A file of styled subtitles.
   --  @enum ASS SubStation Alpha: .ass and .ssa files.
   --  @enum TTML Timed Text Markup Language: .ttml, .dfxp and .xml files.
   --  @enum SCC Scenarist closed captions: CEA-608 as hexadecimal text.
   type Styled_Format is (ASS, TTML, SCC);

   --  Parse a file held in memory.
   --  @param Data The file's bytes, in UTF-8; ASS also in UTF-16 with a byte order mark.
   --  @param Format The format.
   --  @param Result The script; Empty on failure.
   --  @param Status Ok; Malformed (no such file, or damage under Reject_Input); Over_Limit (more than
   --  Max_Subtitle_Bytes, Max_Cues or Max_Cue_Bytes, or fonts beyond Max_Font_Bytes).
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   procedure Parse
     (Data   : Byte_Array;
      Format : Styled_Format;
      Result : out Script;
      Status : out Status_Code;
      Errors : Error_Policy := Skip_Cue;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

   --  Read every remaining packet of a text subtitle track, plain or styled, or of the captions in a video track.
   --  The reader's selection becomes that track alone.
   --  @param Reader The reader; Open.
   --  @param Track A subtitle track, or a video track that carries captions.
   --  @param Result The script; Empty on failure.
   --  @param Status As Parse; Invalid_Argument (no such track); Unsupported_Codec (a track of another kind); a
   --  reader failure.
   --  @param Service With captions, 1 to 4 for the CEA-608 channels CC1 to CC4, and 5 to 67 for the CEA-708
   --  services 1 to 63.
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   --  @param Token Cancels the reading.
   procedure Load_Track
     (Reader  : in out Videolib.Readers.Reader;
      Track   : Track_Id;
      Result  : out Script;
      Status  : out Status_Code;
      Service : Positive := 1;
      Errors  : Error_Policy := Skip_Cue;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Load_Track over a new reader of a file, with the fonts attached to it; the file needs no video track.
   --  @param Path The media file.
   --  @param Track The track.
   --  @param Result The script.
   --  @param Status As Load_Track, or an open failure.
   --  @param Service As for Load_Track.
   --  @param Errors What to do with damage.
   --  @param Bounds The limits.
   --  @param Token Cancels the reading.
   procedure Load_File
     (Path    : String;
      Track   : Track_Id;
      Result  : out Script;
      Status  : out Status_Code;
      Service : Positive := 1;
      Errors  : Error_Policy := Skip_Cue;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token);

   --  Take the fonts attached to a media file, for text that wants them.
   --  @param Reader The reader; Open.
   --  @param Item The script.
   --  @param Status Ok; Over_Limit (more than Max_Font_Bytes); a reader failure.
   --  @param Bounds The limits.
   procedure Add_Fonts
     (Reader : in out Videolib.Readers.Reader;
      Item   : in out Script;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits);

private
   use Ada.Strings.Unbounded;

   --  A named style.
   type Style is record
      Name                  : Unbounded_String;
      Shown                 : Look;
      Alignment             : Keypad := 2;
      Left, Right, Vertical : Float := 0.0;
      By_Letters            : Boolean := True;
   end record;

   package Style_Vectors is new Ada.Containers.Vectors (Positive, Style);

   --  What a token of an event is.
   type Token_Kind is
     (Text_Token, Hard_Break, Soft_Break,
      --  Of the look; those up to Alpha_All can be animated.
      Tag_Border, Tag_Border_X, Tag_Border_Y, Tag_Shadow, Tag_Shadow_X, Tag_Shadow_Y, Tag_Edge_Blur, Tag_Blur,
      Tag_Size, Tag_Size_Step, Tag_Scale_X, Tag_Scale_Y, Tag_Spacing, Tag_Angle_X, Tag_Angle_Y, Tag_Angle_Z,
      Tag_Shear_X, Tag_Shear_Y, Tag_Colour_1, Tag_Colour_2, Tag_Colour_3, Tag_Colour_4,
      Tag_Alpha_1, Tag_Alpha_2, Tag_Alpha_3, Tag_Alpha_4, Tag_Alpha_All, Tag_Clip,
      Tag_Bold, Tag_Italic, Tag_Underline, Tag_Strike, Tag_Font, Tag_Scale_Reset, Tag_Reset,
      Tag_Box, Tag_Karaoke, Tag_Karaoke_Sweep, Tag_Karaoke_Outline, Tag_Karaoke_At, Tag_Drawing, Tag_Baseline,
      --  Of the event.
      Tag_Alignment, Tag_Wrap, Tag_Position, Tag_Move, Tag_Origin, Tag_Fade, Tag_Clip_Shape, Tag_Animate);

   subtype Tag_Token is Token_Kind range Tag_Border .. Tag_Animate;
   subtype Animated_Tag is Token_Kind range Tag_Border .. Tag_Clip;

   type Arguments is array (Positive range 1 .. 7) of Float;

   --  A piece of text or a tag.
   --  @field Given How many arguments it has; none sets a value back to that of the style.
   --  @field Values The arguments. Colours are red, green and blue; alphas are opacities; both of 255. A clip has
   --  its rectangle and then 1.0 when it is inverted. Tag_Animate has two times, the power, and how many of the
   --  tokens behind it are its own.
   type Token is record
      Kind   : Token_Kind := Text_Token;
      Given  : Natural range 0 .. 7 := 0;
      Values : Arguments := [others => 0.0];
      Text   : Unbounded_String;
   end record;

   package Token_Vectors is new Ada.Containers.Vectors (Positive, Token);

   type Event is record
      Start, Finish         : Tick := 0;
      Sequence              : Positive := 1;
      Layer                 : Integer := 0;
      Style                 : Positive := 1;
      Left, Right, Vertical : Float := 0.0;
      Moves                 : Movement := No_Movement;
      Delay_Of_Step         : Float := 1.0;
      To_Right              : Boolean := False;
      Upper, Lower          : Float := 0.0;
      Soft_Edge             : Float := 0.0;
      Changes               : Boolean := False;
      Tokens                : Token_Vectors.Vector;
   end record;

   package Event_Vectors is new Ada.Containers.Vectors (Positive, Event);

   package Font_Vectors is new Ada.Containers.Vectors
     (Positive, Videolib.Tracks.Byte_Vectors.Vector, Videolib.Tracks.Byte_Vectors."=");

   type Script is record
      Wide       : Positive := 384;
      High       : Positive := 288;
      Wrap       : Wrapping := Balanced;
      Scaled     : Boolean := True;
      --  The height of the video that the script was made for; 0 when it does not say.
      Layout_High : Natural := 0;
      Styles     : Style_Vectors.Vector;
      Events     : Event_Vectors.Vector;
      Max_Finish : Tick_Vectors.Vector;
      Fonts      : Font_Vectors.Vector;
      Lang       : Unbounded_String;
      Skip_Count : Natural := 0;
      Diag       : Videolib.Diagnostics.Diagnostic_List := Videolib.Diagnostics.Empty;
   end record;

   --  A script being made.
   type Builder is record
      Result : Script;
      Errors : Error_Policy := Skip_Cue;
      Bounds : Videolib.Limits.Limit_Set;
      Number : Natural := 0;
   end record;

   --  Add an event; empty ones are left out.
   --  @param B What is being made.
   --  @param Item The event.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Add (B : in out Builder; Item : Event; Status : in out Status_Code);

   --  Damage: Malformed, or counted under Skip_Cue with Status Ok.
   --  @param B What is being made.
   --  @param Detail What is damaged.
   --  @param Status Ok when it is only counted, else Malformed.
   procedure Damage (B : in out Builder; Detail : String; Status : in out Status_Code);

   --  Sort the events and prepare the queries.
   --  @param Item The script.
   procedure Settle (Item : in out Script);

   --  A token of plain text.
   --  @param Text The words.
   --  @return A token of them.
   function Words_Of (Text : String) return Token is
     (Kind => Text_Token, Text => To_Unbounded_String (Text), others => <>);
   --  A tag without a value.
   --  @param Kind The tag.
   --  @return The token.
   function Tag (Kind : Tag_Token) return Token is (Kind => Kind, others => <>);
   --  A tag with a number.
   --  @param Kind The tag.
   --  @param Value The number.
   --  @return The token.
   function Tag (Kind : Tag_Token; Value : Float) return Token is
     (Kind => Kind, Given => 1, Values => [1 => Value, others => 0.0], others => <>);
   --  A tag with two numbers.
   --  @param Kind The tag.
   --  @param First The first number.
   --  @param Second The second number.
   --  @return The token.
   function Tag (Kind : Tag_Token; First, Second : Float) return Token is
     (Kind => Kind, Given => 2, Values => [First, Second, others => 0.0], others => <>);
   --  A tag with a colour.
   --  @param Kind The tag.
   --  @param Shade The colour.
   --  @return The token.
   function Tag (Kind : Tag_Token; Shade : Colour) return Token is
     (Kind   => Kind,
      Given  => 3,
      Values => [Float (Shade.Red), Float (Shade.Green), Float (Shade.Blue), others => 0.0],
      others => <>);

end Videolib.Subtitles.Scripts;

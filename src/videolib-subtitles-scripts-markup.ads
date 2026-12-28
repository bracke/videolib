private package Videolib.Subtitles.Scripts.Markup is

   --  @summary
   --  Text with tags of HTML's kind: WebVTT with its settings, regions and style sheets, and SRT.
   --  @description
   --  Tags become the tokens of styled scripts, and settings their positions.

   --  What such formats say of a text.
   --  @field Bold Whether it is bold.
   --  @field Italic Whether it is slanted.
   --  @field Underline Whether a line is under it.
   --  @field Strike Whether a line goes through it.
   --  @field Fore The colour of the letters.
   --  @field Back The colour behind them.
   --  @field Edge The colour of the outline.
   --  @field Edge_Width The width of the outline.
   --  @field Size The height of a line.
   --  @field Font The font's name; empty for any.
   type Simple_Look is record
      Bold, Italic, Underline, Strike : Boolean := False;
      Fore                            : Colour := (255, 255, 255, 255);
      Back                            : Colour := (0, 0, 0, 0);
      Edge                            : Colour := (0, 0, 0, 255);
      Edge_Width                      : Float := 0.0;
      Size                            : Float := 18.0;
      Font                            : Unbounded_String;
   end record;

   --  Say all of a look with tags.
   --  @param Look_Of The look.
   --  @param Tokens Gets the tags.
   procedure Emit (Look_Of : Simple_Look; Tokens : in out Token_Vectors.Vector);

   --  A colour of CSS: a name, #rgb, #rgba, #rrggbb, #rrggbbaa, rgb() or rgba().
   --  @param Text The colour as written.
   --  @param Value The colour; kept when it cannot be read.
   --  @param Found Whether it could be read.
   procedure Read_Colour (Text : String; Value : in out Colour; Found : out Boolean);

   --  Text with a break for each line end.
   --  @param Text The text.
   --  @param Tokens Gets the text and the breaks.
   procedure Append_Lines (Text : String; Tokens : in out Token_Vectors.Vector);

   --  A style for such formats, and a canvas.
   --  @param B What is being made.
   --  @param Wide The width of the canvas.
   --  @param High Its height.
   --  @param Base The look of the style.
   procedure Prepare (B : in out Builder; Wide, High : Positive; Base : Simple_Look);

   --  Turn cues into events.
   --  @param B What is being made.
   --  @param Cues The cues.
   --  @param Format The format they were written in.
   procedure Convert (B : in out Builder; Cues : Cue_Track; Format : Text_Format);

end Videolib.Subtitles.Scripts.Markup;

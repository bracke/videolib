private package Videolib.Subtitles.Scripts.MP4_Text is

   --  @summary
   --  Timed text of MP4 files (3GPP TS 26.245, tx3g) and of QuickTime files (text).
   --  @description
   --  The sample description gives a style, and each sample an event.

   --  Names of fonts by their number.
   package Name_Maps is new Ada.Containers.Vectors (Natural, Unbounded_String);

   --  Where text stands in its area, across or down.
   --  @enum First Left or top.
   --  @enum Centre In the middle.
   --  @enum Last Right or bottom.
   type Justification is (First, Centre, Last);

   --  A rectangle in pixels.
   --  @field Top Its first row.
   --  @field Left Its first column.
   --  @field Bottom The row behind it.
   --  @field Right The column behind it.
   type Box is record
      Top, Left, Bottom, Right : Integer := 0;
   end record;

   --  What the sample description says.
   --  @field Across Where text stands from left to right.
   --  @field Down Where it stands from top to bottom.
   --  @field Back The colour behind the text.
   --  @field Area Where the text goes.
   --  @field Bold Whether it is bold.
   --  @field Italic Whether it is slanted.
   --  @field Underline Whether a line is under it.
   --  @field Size The height of a line.
   --  @field Fore The colour of the letters.
   --  @field Font The number of its font.
   --  @field Fonts The names of the fonts.
   --  @field Shift_X The first column of the track's area.
   --  @field Shift_Y Its first row.
   --  @field Wide The width of the track's area.
   --  @field High Its height.
   type Description is record
      Across, Down   : Justification := Centre;
      Back           : Colour := (0, 0, 0, 0);
      Area           : Box;
      Bold, Italic   : Boolean := False;
      Underline      : Boolean := False;
      Size           : Float := 18.0;
      Fore           : Colour := (255, 255, 255, 255);
      Font           : Natural := 0;
      Fonts          : Name_Maps.Vector;
      --  Where the track's area is on the canvas.
      Shift_X, Shift_Y : Integer := 0;
      Wide, High     : Positive := 1;
   end record;

   --  Read a sample entry from behind its data reference index.
   --  @param B What is being made.
   --  @param Data The entry.
   --  @param QuickTime Whether it is a "text" entry, not "tx3g".
   --  @param Item What it says.
   procedure Read_Description
     (B : in out Builder; Data : Byte_Array; QuickTime : Boolean; Item : in out Description);

   --  Add a sample.
   --  @param B What is being made.
   --  @param Item What the sample description says.
   --  @param Data The sample.
   --  @param Start Its time.
   --  @param Finish Its end.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Add_Sample
     (B : in out Builder; Item : Description; Data : Byte_Array; Start, Finish : Tick; Status : in out Status_Code);

end Videolib.Subtitles.Scripts.MP4_Text;

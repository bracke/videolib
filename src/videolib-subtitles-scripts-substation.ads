private package Videolib.Subtitles.Scripts.Substation is

   --  @summary
   --  SubStation Alpha: SSA (v4.00) and ASS (v4.00+), with the override tags that Aegisub documents.
   --  @description
   --  Whole files, and Matroska tracks with their head apart from the events.

   --  The most fonts that a script or a file may bring along.
   Max_Fonts : constant := 256;

   --  Which fields a line has.
   package Name_Vectors is new Ada.Containers.Vectors (Positive, Unbounded_String);

   --  What a file says of its lines.
   --  @field Old Whether it is SSA, not ASS.
   --  @field Fields The names of the fields, in their order.
   type Layout is record
      Old    : Boolean := False;
      Fields : Name_Vectors.Vector;
   end record;

   --  Parse a whole file.
   --  @param B What is being made.
   --  @param Data The file.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Parse_File (B : in out Builder; Data : Byte_Array; Status : in out Status_Code);

   --  Parse the head of a Matroska track.
   --  @param B What is being made.
   --  @param Text The head.
   --  @param Form The fields of its events.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Parse_Header (B : in out Builder; Text : String; Form : out Layout; Status : in out Status_Code);

   --  Add the event of a Matroska block: its number, then the fields but for the times.
   --  @param B What is being made.
   --  @param Form The fields.
   --  @param Text The block.
   --  @param Start Its time.
   --  @param Finish Its end.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Add_Block
     (B : in out Builder; Form : Layout; Text : String; Start, Finish : Tick; Status : in out Status_Code);

   --  Read an event's text with its override blocks.
   --  @param B What is being made.
   --  @param Text The text.
   --  @param Tokens Gets the words and the tags.
   procedure Read_Text (B : Builder; Text : String; Tokens : in out Token_Vectors.Vector);

   --  A plain white style with a thin outline, for formats without styles of their own.
   --  @param Name Its name.
   --  @param Size The height of its lines.
   --  @return The style.
   function Plain_Style (Name : String; Size : Float) return Style;

end Videolib.Subtitles.Scripts.Substation;

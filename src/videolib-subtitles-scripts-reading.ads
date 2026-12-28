private package Videolib.Subtitles.Scripts.Reading is

   --  @summary
   --  Reading the small text formats that styled subtitles are written in.
   --  @description
   --  Nothing here raises for damaged text.

   --  Text in lower case.
   --  @param Text The text.
   --  @return The same with small letters for A to Z.
   function Lower (Text : String) return String;

   --  Text without the spaces, tabs and line ends around it.
   --  @param Text The text.
   --  @return What is left.
   function Trimmed (Text : String) return String;

   --  Whether Text begins with Word, letters of either case.
   --  @param Text The text.
   --  @param Word The word.
   --  @return True when it does.
   function Starts (Text, Word : String) return Boolean;

   --  The number that Text begins with after spaces, else Default. It is cut to a million either way.
   --  @param Text The text.
   --  @param Default What stands for no number.
   --  @return The number.
   function Number (Text : String; Default : Float := 0.0) return Float;

   --  Read a number at Text (Next), and go behind it.
   --  @param Text The text.
   --  @param Next Where to read; moved on.
   --  @param Value The number.
   --  @param Found Whether there was one.
   procedure Get_Number (Text : String; Next : in out Positive; Value : out Float; Found : out Boolean);

   --  "[H]H:MM:SS[.,]fraction" in nanoseconds.
   --  @param Text The time as written.
   --  @param Value The time.
   --  @param Good Whether it could be read.
   procedure Get_Time (Text : String; Value : out Tick; Good : out Boolean);

   --  UTF-8 text of any bytes: a UTF-16 byte order mark is followed, one of UTF-8 taken off, and what is not
   --  UTF-8 is read as Latin-1.
   --  @param Data The bytes.
   --  @return The text.
   function To_UTF_8 (Data : Byte_Array) return String;

   --  A code point in UTF-8, or nothing for one that is none.
   --  @param Code The code point.
   --  @return Its bytes.
   function Encoded (Code : Natural) return String;

   --  Walk over the lines of Text, without their ends.
   --  @param Text The text.
   --  @param Next Where the line begins; moved behind its end.
   --  @param First Its first character.
   --  @param Last Its last character.
   procedure Next_Line (Text : String; Next : in out Positive; First : out Positive; Last : out Natural);

end Videolib.Subtitles.Scripts.Reading;

private package Videolib.Subtitles.Scripts.Timed_XML is

   --  @summary
   --  Timed Text Markup Language: TTML 1 and 2, the text profile of IMSC, and EBU-TT, as far as text goes.
   --  @description
   --  Regions, styles and nested times are resolved into events.

   --  Add the paragraphs of a document.
   --  @param B Where they go. The first document sets the canvas.
   --  @param Text The document in UTF-8.
   --  @param From Paragraphs are cut to start no earlier.
   --  @param To And to end no later.
   --  @param Status Ok or a failure.
   procedure Parse_Document
     (B : in out Builder; Text : String; From, To : Tick; Status : in out Status_Code);

end Videolib.Subtitles.Scripts.Timed_XML;

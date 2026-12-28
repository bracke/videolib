--  @summary
--  Subtitles of every kind, written by formula, and the files that independent programs make of them.
--  @description
--  The sources are here as text or are built from formulas. tools/bin/make_subtitle_samples has FFmpeg 6.1.1 put them
--  into containers and other formats, and has FFmpeg and libass draw them with the font of Videolib_Fixtures.Fonts;
--  the results are committed under Directory with their SHA-256. The tests compare videolib's cues and drawings with
--  these files. Neither FFmpeg nor libass is ever run by the tests.
package Videolib_Fixtures.Subtitles is

   --  Where the files are committed, relative to the repository root.
   Directory : constant String := "tests/fixtures/subtitles";

   --  The size of the canvas and of every drawing.
   Width  : constant := 320;
   Height : constant := 180;

   --  Every channel of the picture that is drawn on.
   Ground : constant := 96;

   --  A script with the tags of ASS, each event a second long from the second of its number on.
   --  @return The file.
   function Effects return String;

   --  A script of the older kind, SSA.
   --  @return The file.
   function Old_Script return String;

   --  A short script in two styles, which is put into containers and converted.
   --  @return The file.
   function Dialogue return String;

   --  The same words as SRT, with its tags.
   --  @return The file.
   function Plain return String;

   --  Captions as Scenarist writes them: one that pops on, two rows that roll up, and one painted on.
   --  @return The file.
   function Captions return String;

   --  Blu-ray pictures: at 1 s two objects of which one is forced, at 2 s other colours, nothing from 3 s on, and at
   --  4 s one object on its own until 5 s.
   --  @return The file, as .sup files are.
   function Blu_Ray return Byte_Array;

   --  The size of the two objects of Blu_Ray, and where they are.
   Object_Width  : constant := 96;
   Object_Height : constant := 24;
   type Place is record
      X, Y : Natural;
   end record;
   First_Place  : constant Place := (112, 140);
   Second_Place : constant Place := (17, 9);

   --  The colour number of a pixel of an object, from 0 to 5; 0 is clear.
   --  @param Object 1 or 2.
   --  @param X The column.
   --  @param Y The row.
   --  @return The number.
   function Shade (Object : Positive; X, Y : Natural) return Natural is
     (if Y in 8 .. 15 and then X mod 32 < 20 then 0 else (X / (6 * Object) + Y / 5) mod 6);

   --  A stream of MPEG-2 pictures with a CEA-608 caption added: the letters FILM painted on by the first pictures
   --  shown, two bytes to a picture, as North American television carries them.
   --  @param Stream The pictures (es_mpeg2.m2v of Videolib_Fixtures.Coded).
   --  @return The stream with user data after each picture's header.
   function With_Caption (Stream : Byte_Array) return Byte_Array;

   --  How a file is made.
   --  @enum Muxed FFmpeg makes it from a source with Options.
   --  @enum Drawn_Text A strip of pictures, one below the other: libass's drawing of Source at Times.
   --  @enum Drawn_Pictures The same with FFmpeg's drawing of the picture subtitles in Source.
   type Maker is (Muxed, Drawn_Text, Drawn_Pictures);

   --  Milliseconds.
   type Time_List is array (Positive range <>) of Natural;

   --  One file.
   --  @field Name The file name under Directory.
   --  @field By How it is made.
   --  @field Source The source's name: a script above, or a committed file for a strip.
   --  @field Options FFmpeg's arguments between the source and the file, separated by blanks.
   --  @field Times The times drawn, of which every one gives a picture of the strip.
   --  @field Content What it has, for the manifest.
   --  @field Digest The SHA-256 of the file.
   type Case_Info is record
      Name    : not null access constant String;
      By      : Maker;
      Source  : not null access constant String;
      Options : not null access constant String;
      Times   : not null access constant Time_List;
      Content : not null access constant String;
      Digest  : not null access constant String;
   end record;

   type Case_List is array (Positive range <>) of Case_Info;

   --  Every file.
   --  @return The cases.
   function Cases return Case_List;

   --  The MANIFEST.md row of a case with the given file size.
   --  @param Item The case.
   --  @param Size The file size.
   --  @return The row.
   function Manifest_Row (Item : Case_Info; Size : Natural) return String;

end Videolib_Fixtures.Subtitles;

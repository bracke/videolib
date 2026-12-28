package body Videolib_Fixtures.Subtitles is

   LF : constant Character := Character'Val (10);
   HT : constant Character := Character'Val (9);

   --  The text with every character number in angle brackets, in hexadecimal, replaced by its UTF-8 bytes.
   function Expanded (Text : String) return String is
      Result : String (Text'Range);
      Last   : Natural := Text'First - 1;
      I      : Positive := Text'First;

      procedure Put (Value : Natural) is
      begin
         Last := Last + 1;
         Result (Last) := Character'Val (Value);
      end Put;
   begin
      while I <= Text'Last loop
         if Text (I) = '<' then
            declare
               Stop : Positive := I + 1;
               Code : Natural;
            begin
               while Text (Stop) /= '>' loop
                  Stop := Stop + 1;
               end loop;
               Code := Natural'Value ("16#" & Text (I + 1 .. Stop - 1) & "#");
               if Code >= 16#800# then
                  Put (16#E0# + Code / 4096);
                  Put (16#80# + Code / 64 mod 64);
               else
                  Put (16#C0# + Code / 64);
               end if;
               Put (16#80# + Code mod 64);
               I := Stop + 1;
            end;
         else
            Put (Character'Pos (Text (I)));
            I := I + 1;
         end if;
      end loop;
      return Result (Text'First .. Last);
   end Expanded;

   function Effects return String is
     (Expanded
        ("[Script Info]" & LF
      & "ScriptType: v4.00+" & LF
      & "PlayResX: 320" & LF
      & "PlayResY: 180" & LF
      & "WrapStyle: 0" & LF
      & "ScaledBorderAndShadow: yes" & LF
      & "" & LF
      & "[V4+ Styles]" & LF
      & "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackCol"
      & "our, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Ou"
      & "tline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding" & LF
      & "Style: Default,VideolibShapes,18,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100"
      & ",100,0,0,1,1.5,1,2,10,10,8,1" & LF
      & "Style: Box,VideolibShapes,14,&H0000FFFF,&H000000FF,&H40602000,&H80000000,-1,0,0,0,100,10"
      & "0,0,0,3,2,0,8,10,10,6,1" & LF
      & "" & LF
      & "[Events]" & LF
      & "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text" & LF
      & "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Hello, this line is so long that it mu"
      & "st be wrapped in the middle" & LF
      & "Dialogue: 0,0:00:01.00,0:00:02.00,Box,,0,0,0,,A box\Nin two lines" & LF
      & "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,One above" & LF
      & "Dialogue: 0,0:00:02.00,0:00:03.00,Default,,0,0,0,,{\pos(160,90)\an5\frz30\bord2\shad2\1c"
      & "&H00FF00&}Turned {\b1}bold" & LF
      & "Dialogue: 0,0:00:02.00,0:00:03.00,Default,,0,0,0,,{\pos(10,10)\an7\fscx150\fscy80\fsp3}w"
      & "ide\N{\fscx80}high" & LF
      & "Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,{\an9\blur2\bord3\3c&HFF0000&}blurred" & LF
      & "Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,{\an1\be3\bord2}soft" & LF
      & "Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,{\an5\fax0.4}sheared {\fax0\alpha&H80&"
      & "}pale" & LF
      & "Dialogue: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,{\pos(160,90)\an5\frx45\fry35\fs26}Far"
      & "\Nnear" & LF
      & "Dialogue: 0,0:00:04.00,0:00:05.00,Default,,0,0,0,,{\pos(20,20)\p1\bord1\shad0\1c&H4080FF"
      & "&}m 0 0 l 60 0 60 30 b 50 60 10 60 0 30{\p0}" & LF
      & "Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,{\an2\clip(100,150,200,170)}clipped on"
      & " all sides" & LF
      & "Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,{\an8\iclip(m 120 0 l 200 0 160 40)}a "
      & "hole in the middle of it" & LF
      & "Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,{\an4\q2}No wrapping of this line howe"
      & "ver long it may be, it just goes on" & LF
      & "Dialogue: 0,0:00:06.00,0:00:07.00,Default,,0,0,0,,{\k20}ka{\k20}ra{\kf40}oke {\ko20}out "
      & "{\k50}rest" & LF
      & "Dialogue: 0,0:00:06.00,0:00:07.00,Default,,0,0,0,,{\an8\fad(500,300)\t(0,1000,\fs30\1c&H"
      & "0000FF&)}Grows" & LF
      & "Dialogue: 0,0:00:06.00,0:00:07.00,Default,,0,0,0,,{\move(20,60,220,100,0,1000)\an5}Moves" & LF
      & "Dialogue: 0,0:00:07.00,0:00:08.00,Default,,0,0,0,,<5E2><5D1><5E8><5D9><5EA> <5E9><5DC><5D5><5DD> 123 abc" & LF
      & "Dialogue: 0,0:00:07.00,0:00:08.00,Default,,0,0,0,,{\an8}<628><628><628> <644><627> <645><628><627><628>" & LF
      & "Dialogue: 0,0:00:07.00,0:00:08.00,Default,,0,0,0,,{\an5}<3042><3044><3001><304A><304F><3002>" & LF
      & "Dialogue: 0,0:00:08.00,0:00:09.00,Box,,0,0,0,,{\an5\rDefault}plain {\rBox}boxed{\r} {\3a"
      & "&H00&\4c&H00FF00&\shad3}shade" & LF
      & "Dialogue: 0,0:00:08.00,0:00:09.00,Default,,0,0,0,,{\org(160,300)\frz-10}around a far point" & LF));

   function Old_Script return String is
     ("[Script Info]" & LF
      & "; An old script." & LF
      & "ScriptType: v4.00" & LF
      & "PlayResX: 320" & LF
      & "PlayResY: 180" & LF
      & "Collisions: Reverse" & LF
      & "" & LF
      & "[V4 Styles]" & LF
      & "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, TertiaryColour, BackCo"
      & "lour, Bold, Italic, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, "
      & "AlphaLevel, Encoding" & LF
      & "Style: Default,VideolibShapes,18,16777215,255,0,0,0,0,1,1,1,2,10,10,8,0,1" & LF
      & "Style: Top,VideolibShapes,14,65535,255,0,8388608,-1,0,3,2,0,6,10,10,6,0,1" & LF
      & "" & LF
      & "[Events]" & LF
      & "Format: Marked, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text" & LF
      & "Dialogue: Marked=0,0:00:01.00,0:00:02.00,Default,,0000,0000,0000,,Below in the middle" & LF
      & "Dialogue: Marked=0,0:00:01.00,0:00:02.00,Top,,0000,0000,0000,,Above it" & LF
      & "Dialogue: Marked=0,0:00:01.00,0:00:02.00,Default,,0000,0000,0000,,{\a9\c&H00FF00&}In the"
      & " middle" & LF
      & "Dialogue: Marked=0,0:00:02.00,0:00:03.00,*Default,,0000,0000,0000,,{\a5}Left {\b1}and bold" & LF);

   function Dialogue return String is
     ("[Script Info]" & LF
      & "ScriptType: v4.00+" & LF
      & "PlayResX: 320" & LF
      & "PlayResY: 180" & LF
      & "WrapStyle: 0" & LF
      & "ScaledBorderAndShadow: yes" & LF
      & "" & LF
      & "[V4+ Styles]" & LF
      & "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackCol"
      & "our, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Ou"
      & "tline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding" & LF
      & "Style: Default,VideolibShapes,18,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100"
      & ",100,0,0,1,1.5,1,2,10,10,8,1" & LF
      & "Style: Box,VideolibShapes,14,&H0000FFFF,&H000000FF,&H40602000,&H80000000,-1,0,0,0,100,10"
      & "0,0,0,3,2,0,8,10,10,6,1" & LF
      & "" & LF
      & "[Events]" & LF
      & "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text" & LF
      & "Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,First {\b1}bold{\b0} words" & LF
      & "Dialogue: 0,0:00:02.00,0:00:03.00,Box,,0,0,0,,Above\Nin two lines" & LF
      & "Dialogue: 0,0:00:03.50,0:00:04.00,Default,,0,0,0,,{\c&H0000FF&}Red{\r} at the end" & LF);

   function Plain return String is
     ("1" & LF
      & "00:00:01,000 --> 00:00:02,500" & LF
      & "First <b>bold</b> words" & LF
      & "" & LF
      & "2" & LF
      & "00:00:02,600 --> 00:00:03,000" & LF
      & "Above" & LF
      & "in two lines" & LF
      & "" & LF
      & "3" & LF
      & "00:00:03,500 --> 00:00:04,000" & LF
      & "<font color=""#ff0000"">Red</font> at the end" & LF);

   function Captions return String is
     ("Scenarist_SCC V1.0" & LF
      & "" & LF
      & "00:00:01:00" & HT & "9420 9420 94ae 94ae 1352 1352 97a1 97a1 d04f d080 912a 912a d5d0 942f 942f" & LF
      & "" & LF
      & "00:00:02:00" & HT & "942c 942c 9425 9425 94ad 94ad 9470 9470 524f 4c4c 204f ce45" & LF
      & "" & LF
      & "00:00:03:00" & HT & "94ad 94ad 9470 9470 524f 4c4c 2054 574f" & LF
      & "" & LF
      & "00:00:04:00" & HT & "942c 942c 9429 9429 91d0 91d0 d0c1 49ce 5480" & LF
      & "" & LF
      & "00:00:05:00" & HT & "942c 942c" & LF);

   function Blu_Ray return Byte_Array is
      B : Builder;

      --  A segment: its kind, the time in milliseconds and the bytes.
      procedure Put (Kind, Time : Natural; Data : Builder) is
      begin
         B.Text ("PG");
         B.U32_BE (Interfaces.Unsigned_32 (90 * Time));
         B.U32_BE (0);
         B.U8 (Kind);
         B.U16_BE (Data.Length);
         B.Append (Data);
      end Put;

      --  What is shown: a start of an epoch or a change of colours, and the objects.
      procedure Put_Composition (Time, Number, State : Natural; New_Colours : Boolean; First, Second : Boolean) is
         D : Builder;

         procedure Put_Object (Id : Natural; Forced : Boolean; Where : Place) is
         begin
            D.U16_BE (Id);
            D.U8 (Id);
            D.U8 (if Forced then 16#40# else 0);
            D.U16_BE (Where.X);
            D.U16_BE (Where.Y);
         end Put_Object;
      begin
         D.U16_BE (Width);
         D.U16_BE (Height);
         D.U8 (16#10#);
         D.U16_BE (Number);
         D.U8 (State);
         D.U8 (if New_Colours then 16#80# else 0);
         D.U8 (0);
         D.U8 (Boolean'Pos (First) + Boolean'Pos (Second));
         if First then
            Put_Object (0, False, First_Place);
         end if;
         if Second then
            Put_Object (1, True, Second_Place);
         end if;
         Put (16#16#, Time, D);
      end Put_Composition;

      procedure Put_Windows (Time : Natural) is
         D : Builder;
      begin
         D.U8 (2);
         for I in 0 .. 1 loop
            D.U8 (I);
            D.U16_BE (if I = 0 then First_Place.X else Second_Place.X);
            D.U16_BE (if I = 0 then First_Place.Y else Second_Place.Y);
            D.U16_BE (Object_Width);
            D.U16_BE (Object_Height);
         end loop;
         Put (16#17#, Time, D);
      end Put_Windows;

      --  Colours as Y, Cr, Cb and alpha.
      procedure Put_Colours (Time, Version : Natural) is
         D : Builder;
      begin
         D.U8 (0);
         D.U8 (Version);
         for I in 1 .. 5 loop
            D.U8 (I);
            D.U8 (if Version = 0 then 40 * I else 240 - 40 * I);
            D.U8 (100 + 12 * I);
            D.U8 (160 - 14 * I);
            D.U8 (if I = 2 then 128 else 255);
         end loop;
         Put (16#14#, Time, D);
      end Put_Colours;

      procedure Put_Object (Time, Object : Natural) is
         D    : Builder;
         Runs : Builder;
      begin
         for Y in 0 .. Object_Height - 1 loop
            declare
               X    : Natural := 0;
               Run  : Positive;
               Tone : Natural;
            begin
               while X < Object_Width loop
                  Tone := Shade (Object, X, Y);
                  Run := 1;
                  while X + Run < Object_Width and then Shade (Object, X + Run, Y) = Tone loop
                     Run := Run + 1;
                  end loop;
                  X := X + Run;
                  if Tone > 0 and then Run < 3 then
                     for I in 1 .. Run loop
                        Runs.U8 (Tone);
                     end loop;
                  else
                     Runs.U8 (0);
                     if Run >= 64 then
                        Runs.U8 ((if Tone > 0 then 16#C0# else 16#40#) + Run / 256);
                        Runs.U8 (Run mod 256);
                     else
                        Runs.U8 ((if Tone > 0 then 16#80# else 0) + Run);
                     end if;
                     if Tone > 0 then
                        Runs.U8 (Tone);
                     end if;
                  end if;
               end loop;
               Runs.U16_BE (0);
            end;
         end loop;
         D.U16_BE (Object - 1);
         D.U8 (0);
         D.U8 (16#C0#);
         D.U24_BE (Runs.Length + 4);
         D.U16_BE (Object_Width);
         D.U16_BE (Object_Height);
         D.Append (Runs);
         Put (16#15#, Time, D);
      end Put_Object;

      Nothing : Builder;
   begin
      Put_Composition (1000, 0, 16#80#, False, True, True);
      Put_Windows (1000);
      Put_Colours (1000, 0);
      Put_Object (1000, 1);
      Put_Object (1000, 2);
      Put (16#80#, 1000, Nothing);
      Put_Composition (2000, 1, 0, True, True, True);
      Put_Colours (2000, 1);
      Put (16#80#, 2000, Nothing);
      Put_Composition (3000, 2, 0, False, False, False);
      Put_Windows (3000);
      Put (16#80#, 3000, Nothing);
      Put_Composition (4000, 3, 16#80#, False, True, False);
      Put_Windows (4000);
      Put_Colours (4000, 0);
      Put_Object (4000, 1);
      Put (16#80#, 4000, Nothing);
      Put_Composition (5000, 4, 0, False, False, False);
      Put_Windows (5000);
      Put (16#80#, 5000, Nothing);
      return B.To_Array;
   end Blu_Ray;

   function With_Caption (Stream : Byte_Array) return Byte_Array is
      use type Ada.Streams.Stream_Element;
      use type Ada.Streams.Stream_Element_Offset;
      subtype Offset is Ada.Streams.Stream_Element_Offset;

      type Pair is array (1 .. 2) of Natural;
      Pairs  : constant array (Natural range 0 .. 5) of Pair :=
        [[16#94#, 16#29#], [16#94#, 16#29#], [16#91#, 16#D0#], [16#91#, 16#D0#],
         [Character'Pos ('F'), Character'Pos ('I')], [Character'Pos ('L'), Character'Pos ('M') + 128]];
      B      : Builder;
      Before : Natural := 0;       --  The pictures of the groups before.
      Seen   : Natural := 0;
      Order  : Natural := 0;
      Ready  : Boolean := False;   --  A picture's header has gone by.
      I      : Offset := Stream'First;
   begin
      while I <= Stream'Last loop
         if I + 5 <= Stream'Last and then Stream (I) = 0 and then Stream (I + 1) = 0 and then Stream (I + 2) = 1 then
            case Stream (I + 3) is
               when 0 =>
                  Order := Before + Natural (Stream (I + 4)) * 4 + Natural (Stream (I + 5)) / 64;
                  Seen := Seen + 1;
                  Ready := True;
               when 16#B8# =>
                  Before := Seen;
               when 1 =>
                  if Ready then
                     Ready := False;
                     B.U32_BE (16#1B2#);
                     B.Text ("GA94");
                     B.U8 (3);
                     B.U8 (16#C1#);
                     B.U8 (16#FF#);
                     if Order in Pairs'Range then
                        B.U8 (16#FC#);
                        B.U8 (Pairs (Order) (1));
                        B.U8 (Pairs (Order) (2));
                     else
                        B.U8 (16#FC#);
                        B.U8 (16#80#);
                        B.U8 (16#80#);
                     end if;
                     B.U8 (16#FF#);
                  end if;
               when others =>
                  null;
            end case;
         end if;
         B.U8 (Natural (Stream (I)));
         I := I + 1;
      end loop;
      return B.To_Array;
   end With_Caption;

   type Text_Access is access constant String;
   type Times_Access is access constant Time_List;

   function S (Value : String) return not null access constant String is
      Copy : constant Text_Access := new String'(Value);
   begin
      return Copy;
   end S;

   function T (Value : Time_List) return not null access constant Time_List is
      Copy : constant Times_Access := new Time_List'(Value);
   begin
      return Copy;
   end T;

   Nowhere : constant Time_List (1 .. 0) := [];
   Bitexact : constant String := " -fflags +bitexact -flags +bitexact";

   Table : constant Case_List :=
     [(S ("effects.png"), Drawn_Text, S ("effects.ass"),
       S (""),
       T ([1_500, 2_500, 3_500, 4_500, 5_500, 6_400, 7_500, 8_500]),
       S ("the tags of ASS"),
       S ("0cd0cdb7c44d3eeba9d9320013dedcbca9e77b1ed3940a970dfd83d996813c33")),
      (S ("old_script.png"), Drawn_Text, S ("old.ssa"),
       S (""),
       T ([1_500, 2_500]),
       S ("an SSA script"),
       S ("03d66fcec1fe3de3bfd78c84e9662e5a4adfdb768827ab65b01e30ae2e67de7e")),
      (S ("script.mkv"), Muxed, S ("dialogue.ass"),
       S ("-attach shapes.ttf -attach shapes_bold.ttf -metadata:s:t mimetype=font/ttf -c:s ass" & Bitexact),
       T (Nowhere),
       S ("an ASS track with two fonts attached, in Matroska"),
       S ("e9775e2e5901446afa9e1ea146c4b3771b83b1722c8696114a33c6ffdddbafa0")),
      (S ("timed_text.mp4"), Muxed, S ("dialogue.ass"),
       S ("-c:s mov_text -metadata:s:s:0 language=dan" & Bitexact),
       T (Nowhere),
       S ("3GPP timed text in MP4"),
       S ("a12195182aa235f8c2207e7401ae3d0b679951125de85d585b4913688159803f")),
      (S ("web_text.webm"), Muxed, S ("plain.srt"),
       S ("-c:s webvtt" & Bitexact),
       T (Nowhere),
       S ("WebVTT in WebM"),
       S ("b01080bb2d994ff66f8166e1bd41fba891300c02a599ac87a965981a9808a07a")),
      (S ("xml_text.mp4"), Muxed, S ("dialogue.ass"),
       S ("-c:s ttml" & Bitexact),
       T (Nowhere),
       S ("TTML in MP4"),
       S ("fe831e65529f691f12fd7f60f4a1a452c81cdd03512056265485bfbe1f19deab")),
      (S ("captions.mov"), Muxed, S ("captions.scc"),
       S ("-c:s copy" & Bitexact),
       T (Nowhere),
       S ("CEA-608 captions in QuickTime"),
       S ("72945de6b55c38db6f245f9d573cc86452a924ea862e4570694763aa3ba70fd6")),
      (S ("captions_avc.mp4"), Muxed, S ("captions.m2v"),
       S ("-c:v libx264 -threads 1 -bf 2 -g 6 -crf 30" & Bitexact),
       T (Nowhere),
       S ("captions in H.264 pictures, in MP4"),
       S ("912b55fdfe9b34c44d625a1a9672953b75afac938f138a5f1846fb9a93ec0566")),
      (S ("film.mkv"), Muxed, S ("grey.y4m"),
       S ("-i dialogue.ass -attach shapes.ttf -attach shapes_bold.ttf -metadata:s:t mimetyp"
          & "e=font/ttf -c:v mpeg4 -g 1 -q:v 2 -c:s ass" & Bitexact),
       T (Nowhere),
       S ("grey MPEG-4 pictures with an ASS track and its fonts, in Matroska"),
       S ("2f5ac4a06d3218f826c0c9705bd183c6f12ae9d4189dafbe2d8ef3dbcf4373be")),
      (S ("blu_ray.mkv"), Muxed, S ("blu_ray.sup"),
       S ("-c:s copy" & Bitexact),
       T (Nowhere),
       S ("Blu-ray pictures in Matroska"),
       S ("377d95d79420a975b6909a0ef48f43257a987f0fa19a5988142e884b8ae5a723")),
      (S ("blu_ray.png"), Drawn_Pictures, S ("blu_ray.mkv"),
       S (""),
       T ([1_500, 2_500, 3_500, 4_500]),
       S ("Blu-ray pictures"),
       S ("dfc817f6769f721a87a78e943b55f570b8ff3224c45c422b581c7332775cee6a")),
      (S ("dvd.mkv"), Muxed, S ("blu_ray.sup"),
       S ("-c:s dvdsub" & Bitexact),
       T (Nowhere),
       S ("DVD pictures in Matroska"),
       S ("a48243c4c876f7d079babafe1e2bf782b822fc5bc93e1099e04f72b354fe91bb")),
      (S ("dvd.png"), Drawn_Pictures, S ("dvd.mkv"),
       S (""),
       T ([1_500, 2_500, 3_500, 4_500]),
       S ("DVD pictures"),
       S ("c105b6fcdac714ad7bd0732a5a587e2c04dfbf0921b22b5c763bb22d9a906de4")),
      (S ("dvd.sub"), Muxed, S ("blu_ray.sup"),
       S ("-c:s dvdsub -f vob -muxdelay 0 -muxpreload 0" & Bitexact),
       T (Nowhere),
       S ("DVD pictures in a program stream, as the .sub file of VobSub"),
       S ("a65111d55d714162e746fd77949b6320a78b353947d04dde6ae2c817895169f9")),
      (S ("dvb.ts"), Muxed, S ("blu_ray.sup"),
       S ("-c:s dvbsub -muxdelay 0 -muxpreload 0" & Bitexact),
       T (Nowhere),
       S ("DVB pictures in a transport stream"),
       S ("eb0d37eafac5749d587ea2093f8bb65f3380591dab9a9d61b8364e6aecb51e39")),
      (S ("dvb.png"), Drawn_Pictures, S ("dvb.ts"),
       S (""),
       T ([500, 1_500, 2_500, 3_500]),
       S ("DVB pictures"),
       S ("bd0b065ec7d68ac2a2be73776c7285d68a6fc1bc2f6fcb6450a6a721c7e2a73f"))];

   function Cases return Case_List is (Table);

   function Image (N : Natural) return String is
      Text : constant String := N'Image;
   begin
      return Text (Text'First + 1 .. Text'Last);
   end Image;

   function Manifest_Row (Item : Case_Info; Size : Natural) return String is
     ("| " & Item.Name.all & " | " & Image (Size) & " | " & Item.Digest.all & " | " & Item.Content.all
      & (if Item.By = Muxed then "" else ", " & Image (Item.Times'Length) & " pictures")
      & " | MIT (videolib_fixtures text and pictures; "
      & (case Item.By is
            when Muxed          => "written",
            when Drawn_Text     => "drawn by libass in",
            when Drawn_Pictures => "drawn") & " offline by FFmpeg 6.1.1) |");

end Videolib_Fixtures.Subtitles;

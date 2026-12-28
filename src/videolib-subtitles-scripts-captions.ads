private package Videolib.Subtitles.Scripts.Captions is

   --  @summary
   --  Closed captions: CEA-608 as 47 CFR 15.119 describes it, and CEA-708 with the display rules of 47 CFR 79.102.
   --  @description
   --  Pairs of bytes from any container go through one decoder, which makes styled events of what a screen would show.

   --  Where a caption byte pair comes from: the types of cc_data.
   subtype Pair_Type is Byte range 0 .. 3;
   --  CEA-608, first field.
   Field_1       : constant Pair_Type := 0;
   --  CEA-608, second field.
   Field_2       : constant Pair_Type := 1;
   --  CEA-708, inside a packet.
   Packet_More   : constant Pair_Type := 2;
   --  CEA-708, the start of a packet.
   Packet_Start  : constant Pair_Type := 3;

   --  The state of one caption service.
   type Decoder is limited private;

   --  Begin.
   --  @param B Its canvas is set.
   --  @param D The decoder.
   --  @param Service 1 to 4 for CC1 to CC4, and 5 to 67 for the services 1 to 63.
   --  @param Wide Whether the picture is wider than 4 by 3.
   procedure Start (B : in out Builder; D : in out Decoder; Service : Positive; Wide : Boolean);

   --  Take two bytes that belong to a time; times do not run backward.
   --  @param B What is being made.
   --  @param D The decoder.
   --  @param Time The time.
   --  @param Kind What the bytes belong to.
   --  @param First The first byte.
   --  @param Second The second byte.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Take
     (B             : in out Builder;
      D             : in out Decoder;
      Time          : Tick;
      Kind          : Pair_Type;
      First, Second : Byte;
      Status        : in out Status_Code);

   --  What is still shown ends here.
   --  @param B What is being made.
   --  @param D The decoder.
   --  @param Time The end.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Close (B : in out Builder; D : in out Decoder; Time : Tick; Status : in out Status_Code);

   --  A Scenarist file.
   --  @param B What is being made.
   --  @param Text The file.
   --  @param Status Ok or a failure; a failure on entry is kept.
   procedure Parse_SCC (B : in out Builder; Text : String; Status : in out Status_Code);

   --  Find the captions in the packet of a video track, or of a caption track.
   --  @param Codec The track's codec.
   --  @param Setup The track's Codec_Private.
   --  @param Data The packet.
   --  @param Give Called for each pair in its order.
   procedure Find_Pairs
     (Codec : Codec_Id;
      Setup : Byte_Array;
      Data  : Byte_Array;
      Give  : not null access procedure (Kind : Pair_Type; First, Second : Byte));

private

   subtype Row_Index is Natural range 0 .. 15;
   subtype Column_Index is Natural range 0 .. 63;

   --  How a cell's character looks.
   type Pen is record
      Fore      : Colour := (255, 255, 255, 255);
      Back      : Colour := (0, 0, 0, 255);
      Edge      : Colour := (0, 0, 0, 255);
      Edge_Type : Natural range 0 .. 7 := 0;
      Italic    : Boolean := False;
      Underline : Boolean := False;
      Font      : Natural range 0 .. 7 := 0;
      Size      : Natural range 0 .. 3 := 1;
   end record;

   --  A cell; Code 0 is an empty one.
   type Cell is record
      Code  : Natural := 0;
      Shown : Pen;
   end record;

   type Grid is array (Row_Index, Column_Index) of Cell;

   --  CEA-608.
   type Mode_Kind is (No_Mode, Pop_On, Roll_Up, Paint_On, Text_Mode);

   type Line_Decoder is record
      Mode        : Mode_Kind := No_Mode;
      Shown       : Grid;
      Hidden      : Grid;
      Row         : Row_Index := 14;
      Column      : Column_Index := 0;
      Depth       : Positive range 1 .. 4 := 2;
      Now         : Pen;
      --  The control code before, whose repetition is ignored.
      Last_Code   : Natural := 0;
      --  The channel that the field is on: 1 or 2.
      Channel     : Positive range 1 .. 2 := 1;
   end record;

   --  CEA-708.
   type Window is record
      Defined, Visible  : Boolean := False;
      Priority          : Natural range 0 .. 7 := 0;
      Relative          : Boolean := False;
      Anchor            : Natural range 0 .. 15 := 0;
      Anchor_X          : Natural range 0 .. 255 := 0;
      Anchor_Y          : Natural range 0 .. 127 := 0;
      Rows              : Positive range 1 .. 16 := 1;
      Columns           : Positive range 1 .. 64 := 1;
      Justify           : Natural range 0 .. 3 := 0;
      Print_Direction   : Natural range 0 .. 3 := 0;
      Scroll_Direction  : Natural range 0 .. 3 := 3;
      Fill              : Colour := (0, 0, 0, 255);
      Row               : Row_Index := 0;
      Column            : Column_Index := 0;
      Now               : Pen;
      Cells             : Grid;
   end record;

   type Window_List is array (Natural range 0 .. 7) of Window;

   subtype Packet_Bytes is Byte_Array (1 .. 128);
   subtype Service_Bytes is Byte_Array (1 .. 512);

   type Decoder is limited record
      Service     : Positive := 1;
      Wide        : Boolean := False;
      --  Since when what is shown has been shown, and the time that commands are done at.
      Since       : Tick := Tick'First;
      Clock       : Tick := Tick'First;
      Line        : Line_Decoder;
      Windows     : Window_List;
      Current     : Natural range 0 .. 7 := 0;
      Packet      : Packet_Bytes := [others => 0];
      Packet_Have : Byte_Offset := 0;
      Packet_Size : Byte_Offset := 0;
      Pending     : Service_Bytes := [others => 0];
      Waiting     : Byte_Offset := 0;
   end record;

end Videolib.Subtitles.Scripts.Captions;

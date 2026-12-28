private package Videolib.Subtitles.Pictures.DVB is

   --  @summary
   --  DVB subtitles: ETSI EN 300 743 V1.6.1.
   --  @description
   --  A display set is decoded into regions of a page, which make one picture.

   --  What is kept between display sets: the regions, the objects and the colour tables of a page.
   type Decoder is limited private;

   --  Start a service.
   --  @param Item The decoder.
   --  @param Composition The page of the service.
   --  @param Ancillary The page of what it shares with others.
   procedure Start (Item : in out Decoder; Composition, Ancillary : Natural);

   --  Decode the segments of one PES packet or Matroska block.
   --  @param Item The decoder.
   --  @param B Where the pictures go.
   --  @param Data The segments, with or without the two bytes before them in a PES packet.
   --  @param Time The time of the display set.
   --  @param Status Ok or a failure.
   procedure Feed
     (Item : in out Decoder; B : in out Builder; Data : Byte_Array; Time : Tick; Status : out Status_Code);

   --  Release what the decoder holds.
   --  @param Item The decoder.
   procedure Close (Item : in out Decoder);

private
   type Depth_Kind is (Two, Four, Eight);

   type Table_Set is array (Depth_Kind) of Palette;

   package Table_Maps is new Ada.Containers.Ordered_Maps (Natural, Table_Set);

   type Shown_Object is record
      Object    : Natural := 0;
      Left, Top : Natural := 0;
   end record;

   package Shown_Vectors is new Ada.Containers.Vectors (Positive, Shown_Object);

   type Region is record
      Wide, High : Natural := 0;
      Depth      : Depth_Kind := Four;
      Table      : Natural := 0;
      Samples    : Samples_Access;
      Objects    : Shown_Vectors.Vector;
   end record;

   package Region_Maps is new Ada.Containers.Ordered_Maps (Natural, Region);

   type Placed_Region is record
      Region    : Natural := 0;
      Left, Top : Natural := 0;
   end record;

   package Region_Vectors is new Ada.Containers.Vectors (Positive, Placed_Region);

   type Decoder is limited record
      Composition, Ancillary : Natural := 0;
      Wide                   : Positive := 720;
      High                   : Positive := 576;
      Offset_X, Offset_Y     : Natural := 0;
      Started                : Boolean := False;
      Paged                  : Boolean := False;
      Time_Out               : Natural := 0;
      Places                 : Region_Vectors.Vector;
      Regions                : Region_Maps.Map;
      Tables                 : Table_Maps.Map;
      Held                   : Byte_Count := 0;
   end record;
end Videolib.Subtitles.Pictures.DVB;

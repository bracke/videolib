private package Videolib.Subtitles.Pictures.Blu_Ray is

   --  @summary
   --  Presentation graphics of Blu-ray discs (PGS).
   --  @description
   --  There is no public specification: the layout of the segments was
   --  learnt from FFmpeg's decoder (docs/STANDARDS.md); no code was taken.

   --  What is kept between segments: the palettes, the objects and the composition.
   type Decoder is limited private;

   --  Decode bytes of segments, which may begin and end anywhere.
   --  @param Item The decoder.
   --  @param B Where the pictures go.
   --  @param Data The segments, each with its type and length.
   --  @param Time The time of the display set, when Known.
   --  @param Known Whether there is one; else the last one holds.
   --  @param Status Ok or a failure.
   procedure Feed
     (Item   : in out Decoder;
      B      : in out Builder;
      Data   : Byte_Array;
      Time   : Tick;
      Known  : Boolean;
      Status : out Status_Code);

private
   type Object is record
      Wide, High : Natural := 0;
      Coded      : Byte_Vectors.Vector;
      Missing    : Natural := 0;
   end record;

   package Object_Maps is new Ada.Containers.Ordered_Maps (Natural, Object);

   type Placement is record
      Object    : Natural := 0;
      Left, Top : Natural := 0;
      Forced    : Boolean := False;
      Cropped   : Boolean := False;
      Crop_Left, Crop_Top, Crop_Wide, Crop_High : Natural := 0;
   end record;

   package Placement_Vectors is new Ada.Containers.Vectors (Positive, Placement);

   type Decoder is limited record
      Rest       : Byte_Vectors.Vector;
      Time       : Tick := 0;
      Time_Known : Boolean := False;
      Composed   : Boolean := False;
      Wide, High : Natural := 0;
      Shades     : Natural := 0;
      Places     : Placement_Vectors.Vector;
      Objects    : Object_Maps.Map;
      Palettes   : Palette_Maps.Map;
      Held       : Byte_Count := 0;
   end record;
end Videolib.Subtitles.Pictures.Blu_Ray;

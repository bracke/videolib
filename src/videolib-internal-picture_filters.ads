with Videolib.Colour;
with Videolib.Filters;
with Videolib.Frames;
with Videolib.Internal.Filter_Rows;

--  @summary
--  The filters of Videolib.Filters on single pictures.
--  @description
--  Each procedure makes one new frame of frames it only reads. Result is the null frame unless Status is Ok. What is
--  told of the frame (times, colour, track) is that of the source, but for what the filter changes.
package Videolib.Internal.Picture_Filters is

   subtype Workspace is Filter_Rows.Workspace;

   --  Make a progressive picture of one field of Item.
   --  @param Before The frame before, or the null frame.
   --  @param Item The interlaced frame.
   --  @param After The frame after, or the null frame.
   --  @param Upper Whether the upper field is kept.
   --  @param Method How the other rows are made. Blend uses both fields alike.
   procedure Deinterlace
     (Before, Item, After : Videolib.Frames.Frame;
      Upper               : Boolean;
      Method              : Videolib.Filters.Deinterlace_Method;
      Space               : in out Workspace;
      Result              : out Videolib.Frames.Frame;
      Status              : out Status_Code);

   --  A progressive picture of the upper field of one frame and the lower field of another of the same layout.
   procedure Weave
     (Upper, Lower : Videolib.Frames.Frame;
      Space        : in out Workspace;
      Result       : out Videolib.Frames.Frame;
      Status       : out Status_Code);

   --  How much the luma, or all colours, of each field differ: the mean, in 1/256 of an 8-bit code. The frames are
   --  Alike.
   procedure Compare_Fields (Left, Right : Videolib.Frames.Frame; Upper, Lower : out Natural_64);

   procedure Crop
     (Item   : Videolib.Frames.Frame;
      Left, Top     : Natural;
      Width, Height : Positive;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

   --  A quarter, half or three-quarter turn clockwise.
   procedure Rotate
     (Item   : Videolib.Frames.Frame;
      By     : Videolib.Filters.Turn;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

   procedure Mirror
     (Item   : Videolib.Frames.Frame;
      Axis   : Videolib.Filters.Mirror_Axis;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

   procedure Denoise
     (Before, Item : Videolib.Frames.Frame;
      Strength     : Videolib.Filters.Share;
      Space        : in out Workspace;
      Result       : out Videolib.Frames.Frame;
      Status       : out Status_Code);

   --  What is told of a result: the source's, with the format, depth and size of its visible picture.
   function Info_Of (Item : Videolib.Frames.Frame) return Videolib.Frames.Frame_Info;

   --  Where the samples of a subsampled plane lie along an axis, in half luma samples after the first of their two
   --  luma samples: 0 on it, 1 between the two, 2 on the second.
   subtype Siting is Natural range 0 .. 2;
   procedure Sitings (Location : Videolib.Colour.Chroma_Location; Across, Down : out Siting);

   --  Whether two frames have the same visible picture size, format and depth.
   function Alike (Left, Right : Videolib.Frames.Frame) return Boolean;

end Videolib.Internal.Picture_Filters;

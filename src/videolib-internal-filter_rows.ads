with Interfaces;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;
with Videolib.Pixel_Formats;

--  @summary
--  Reading the visible picture of frames row by row, and making new frames row by row.
--  @description
--  A filter is a Row_Maker: it computes any row of its result from frames it only reads, so rows can be made in
--  any order and by any task, and the result does not depend on the number of workers.
package Videolib.Internal.Filter_Rows is

   subtype Sample is Interfaces.Integer_32;

   --  A row of one plane. Packed formats have one plane whose rows hold the channels of each pixel in turn.
   type Sample_Row is array (Natural range <>) of Sample;

   --  What filters work with.
   --  @field Account Where storage is charged.
   --  @field Work The work allowed, and the token.
   --  @field Pool The helper tasks, or null.
   type Workspace is record
      Account : Memory_Budget.Account;
      Work    : Work_Budget.Budget;
      Pool    : Worker_Pools.Pool_Access := null;
   end record;

   --  The visible picture of a frame. YUYV_422 and YUV411_8 read as YUV422_8 and YUV410_8 as YUV420_8,
   --  each chroma sample of the latter two standing for two in a row, and in a column.
   type View is private;

   function Open (Item : Videolib.Frames.Frame) return View
     with Pre => not Videolib.Frames.Is_Null (Item);

   --  The format its rows have.
   function Format (Item : View) return Videolib.Pixel_Formats.Pixel_Format;

   --  Values for each pixel in a row: 1 for planar formats.
   function Channels (Format : Videolib.Pixel_Formats.Pixel_Format) return Positive;

   --  Pixels in a row, and rows, of a plane of the visible picture.
   function Width (Item : View; Plane : Videolib.Pixel_Formats.Plane_Number) return Positive;
   function Height (Item : View; Plane : Videolib.Pixel_Formats.Plane_Number) return Positive;

   --  Read a row; one outside the picture gives the nearest inside.
   procedure Load
     (Item : View; Plane : Videolib.Pixel_Formats.Plane_Number; Row : Integer; Into : out Sample_Row)
     with Pre => Into'Length = Width (Item, Plane) * Channels (Format (Item));

   --  One value of a row: that of a channel of the pixel at Column; outside the picture the nearest inside.
   function Value
     (Item : View; Plane : Videolib.Pixel_Formats.Plane_Number; Row, Column : Integer; Channel : Natural)
      return Sample
     with Pre => Channel < Channels (Format (Item));

   type Row_Maker is limited interface;

   --  Compute a row of the result. Values outside the bit depth are clipped afterwards.
   procedure Make
     (Item   : Row_Maker;
      Plane  : Videolib.Pixel_Formats.Plane_Number;
      Row    : Natural;
      Target : out Sample_Row) is abstract;

   --  Make a frame.
   --  @param Maker What computes its rows.
   --  @param Info What is told of the frame: Layout's format, depth and size say what to make; its planes, the
   --  visible rectangle and nothing else are set here.
   --  @param Cost The work of one sample, in units.
   --  @param Space Storage, work and helpers.
   --  @param Result The frame when Status is Ok.
   --  @param Status Ok, Over_Limit, Out_Of_Memory, Cancelled or Invalid_Argument.
   procedure Make_Frame
     (Maker  : Row_Maker'Class;
      Info   : Videolib.Frames.Frame_Info;
      Cost   : Positive;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

private
   type View is record
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
   end record;
end Videolib.Internal.Filter_Rows;

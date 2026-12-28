with Ada.Containers.Vectors;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Timestamps;
private with Ada.Containers.Doubly_Linked_Lists;
private with Ada.Finalization;
private with Videolib.Internal.Memory_Budget;
private with Videolib.Internal.Work_Budget;
private with Videolib.Internal.Worker_Pools;

package Videolib.Filters is

   --  @summary
   --  Deinterlacing and picture filters over decoded frames.
   --  @description
   --  A Chain applies up to Max_Filters filters, in order, to frames in their native format: nothing is converted
   --  to RGB. Push gives it a frame, Pull takes the results, Finish tells that no frame follows and Reset forgets
   --  what it holds, for a seek. A filter may give more or fewer frames than it takes (deinterlacing at the field
   --  rate, film restoration, a change of rate), and one that looks at neighbouring frames gives its results
   --  later. Frames are never changed: a filter makes new ones, and one that has nothing to do passes its frame on.
   --
   --  Every filter works on the visible picture; what it makes has no cropping left. Distances and sizes are in
   --  luma samples of the stored picture, before its Display orientation. Samples are integers of the frame's bit
   --  depth: results are rounded to nearest, halves up, and clipped to the depth. The results are the same for
   --  every number of workers.
   --
   --  Frames, scratch storage and work are charged to the limits given to Configure. The token is checked for every
   --  frame and between bands of rows.

   --  How the missing rows of a field are made.
   --  @enum One_Field Each is the average of the rows above and below it in the same field.
   --  @enum Blend Both fields are mixed: each row becomes a quarter of the row above, half of itself and a quarter
   --  of the row below. Moving things are blurred, and there is no second picture for the second field.
   --  @enum Adaptive Where the picture stands still the other field's row is kept; where it moves the row is made
   --  as for One_Field. Movement is judged for each sample from the frames before and after.
   type Deinterlace_Method is (One_Field, Blend, Adaptive);

   --  How many pictures deinterlacing gives.
   --  @enum Frame_Rate One for each frame, at its time.
   --  @enum Field_Rate One for each field: the second is half of the frame's duration later. Blend and a frame whose
   --  duration is not known give one.
   type Deinterlace_Rate is (Frame_Rate, Field_Rate);

   --  How a picture is scaled. Where an axis shrinks, the kernel is widened by the same factor.
   --  @enum Bilinear The triangle kernel, two samples wide.
   --  @enum Bicubic The Catmull-Rom cubic (a = -1/2), four samples wide.
   --  @enum Lanczos The Lanczos kernel with three lobes, six samples wide.
   type Scale_Kernel is (Bilinear, Bicubic, Lanczos);

   --  Quarter turns clockwise.
   --  @enum Quarter By 90 degrees.
   --  @enum Half By 180 degrees.
   --  @enum Three_Quarters By 270 degrees.
   type Turn is (Quarter, Half, Three_Quarters);

   --  The axis a mirrored picture is reversed along.
   --  @enum Left_Right Columns are reversed.
   --  @enum Top_Bottom Rows are reversed.
   type Mirror_Axis is (Left_Right, Top_Bottom);

   --  A factor in 1/256: 256 leaves things as they are.
   subtype Factor is Natural range 0 .. 4_096;

   --  A share in 1/256: 0 is nothing and 256 everything.
   subtype Share is Natural range 0 .. 256;

   --  Whether a picture appears or disappears.
   --  @enum Fade_In It appears.
   --  @enum Fade_Out It disappears.
   type Fade_Direction is (Fade_In, Fade_Out);

   --  The filters.
   --  @enum Deinterlace Makes progressive pictures of interlaced ones; others pass unchanged.
   --  @enum Restore_Film Inverse telecine: finds the film pictures in 60-field video made of them by repeating
   --  fields (2:3 pulldown), and gives each once, 24 for 30 frames. Video that is not film passes unchanged.
   --  @enum Crop Keeps a rectangle.
   --  @enum Scale Gives the picture another size.
   --  @enum Rotate Turns it.
   --  @enum Mirror Reverses it.
   --  @enum Adjust Changes brightness, contrast, saturation and gamma.
   --  @enum Sharpen Adds to luma its difference from its blurred picture.
   --  @enum Blur A Gaussian blur of every plane.
   --  @enum Denoise Averages each sample with its neighbours, in the picture and in the one before, that differ
   --  little from it.
   --  @enum Overlay Lays another picture over it.
   --  @enum Fade From or to black over a span of time.
   --  @enum Change_Rate Repeats or drops frames for a constant rate.
   type Filter_Kind is
     (Deinterlace, Restore_Film, Crop, Scale, Rotate, Mirror, Adjust, Sharpen, Blur, Denoise, Overlay, Fade,
      Change_Rate);

   --  One filter and its settings.
   --  @field Kind Which.
   --  @field Method How missing rows are made.
   --  @field Rate One picture for each frame or each field.
   --  @field Left Columns cut off at the left; a multiple of the chroma subsampling.
   --  @field Top Rows cut off at the top; a multiple of the chroma subsampling.
   --  @field Width The width kept, or the new width.
   --  @field Height The height kept, or the new height.
   --  @field Kernel The scaling kernel.
   --  @field By The rotation.
   --  @field Axis The mirrored axis.
   --  @field Brightness Added to luma, in 1/256 of the range from black to white.
   --  @field Contrast The factor of luma's distance from black.
   --  @field Saturation The factor of chroma's distance from its neutral value.
   --  @field Gamma The exponent's inverse in 1/256: luma between black and white becomes its power 256 / Gamma.
   --  @field Amount How much of the difference Sharpen adds.
   --  @field Radius The standard deviation of the blur in 1/16 sample.
   --  @field Strength The largest difference that Denoise averages, in 1/256 of the sample range.
   --  @field Picture The picture to lay over: RGBA_32, at most Max_Side large.
   --  @field X The column of its left edge; it may lie outside.
   --  @field Y The row of its top edge; it may lie outside.
   --  @field Opacity How much of it is seen, besides its own alpha.
   --  @field Direction Whether the picture appears or disappears.
   --  @field Start When the fade begins, in nanoseconds.
   --  @field Length How long it takes, in nanoseconds; positive.
   --  @field Frames_Per The numerator of the new rate in frames per second.
   --  @field Seconds Its denominator.
   type Filter (Kind : Filter_Kind := Deinterlace) is record
      case Kind is
         when Deinterlace =>
            Method : Deinterlace_Method := Adaptive;
            Rate   : Deinterlace_Rate := Frame_Rate;
         when Restore_Film =>
            null;
         when Crop | Scale =>
            Left   : Natural := 0;
            Top    : Natural := 0;
            Width  : Positive := 1;
            Height : Positive := 1;
            Kernel : Scale_Kernel := Bicubic;
         when Rotate =>
            By : Turn := Quarter;
         when Mirror =>
            Axis : Mirror_Axis := Left_Right;
         when Adjust =>
            Brightness : Integer range -256 .. 256 := 0;
            Contrast   : Factor := 256;
            Saturation : Factor := 256;
            Gamma      : Positive range 26 .. 2_560 := 256;
         when Sharpen | Blur =>
            Radius : Positive range 1 .. 512 := 16;
            Amount : Factor := 128;
         when Denoise =>
            Strength : Share := 8;
         when Overlay =>
            Picture : Videolib.Frames.Frame;
            X       : Integer range -65_536 .. 65_536 := 0;
            Y       : Integer range -65_536 .. 65_536 := 0;
            Opacity : Share := 256;
         when Fade =>
            Direction : Fade_Direction := Fade_In;
            Start     : Tick := 0;
            Length    : Tick := 1_000_000_000;
         when Change_Rate =>
            Frames_Per : Positive := 25;
            Seconds    : Positive := 1;
      end case;
   end record;

   --  The most filters of a chain.
   Max_Filters : constant := 16;

   --  Lists of filters.
   package Filter_Vectors is new Ada.Containers.Vectors (Positive, Filter);

   --  Filters in the order they are applied; [(Deinterlace, others => <>), (Mirror, Left_Right)] is one.
   subtype Filter_List is Filter_Vectors.Vector;

   --  No filter: frames pass unchanged.
   --  @return The empty list.
   function No_Filters return Filter_List is (Filter_Vectors.Empty_Vector);

   --  What players and thumbnails do unless told otherwise: interlaced pictures are deinterlaced, adaptively and at
   --  the frame rate, and others pass unchanged.
   --  @return The list with that filter.
   function Deinterlaced return Filter_List is ([Filter'(Kind => Deinterlace, others => <>)]);

   --  Filters at work; used by one task at a time.
   type Chain is limited private;

   --  Prepare a chain; what it held before is forgotten.
   --  @param Item The chain.
   --  @param Filters The filters.
   --  @param Status Ok; Invalid_Argument for more than Max_Filters or impossible settings; Over_Limit for a size
   --  beyond the limits or more helper tasks than Bounds.Max_Workers.
   --  @param Bounds The limits of its memory, picture sizes and the work spent on one pushed frame.
   --  @param Token Cooperative cancellation for every later operation.
   --  @param Workers The most tasks that work at the same time, the caller included.
   procedure Configure
     (Item    : in out Chain;
      Filters : Filter_List;
      Status  : out Status_Code;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
      Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Workers : Positive := 4);

   --  Give the next frame in presentation order.
   --  @param Item The chain; configured.
   --  @param Frame The frame.
   --  @param Status Ok; Need_Output (not taken: Pull first); Invalid_Argument for the null frame; Invalid_State
   --  before Configure, after Finish or a failure; Unsupported_Feature for a format a filter cannot treat;
   --  Over_Limit, Out_Of_Memory or Cancelled. A failure lasts until Reset.
   procedure Push (Item : in out Chain; Frame : Videolib.Frames.Frame; Status : out Status_Code);

   --  Take the next result.
   --  @param Item The chain.
   --  @param Frame The frame when Status is Ok, else the null frame.
   --  @param Status Ok, Need_Input, End_Of_Stream after Finish, Invalid_State before Configure, or the failure.
   procedure Pull (Item : in out Chain; Frame : out Videolib.Frames.Frame; Status : out Status_Code);

   --  Tell that no frame follows: results held back become available. Idempotent.
   --  @param Item The chain; configured.
   --  @param Status Ok, Invalid_State or a failure as for Push.
   procedure Finish (Item : in out Chain; Status : out Status_Code);

   --  Forget every frame held, for a new position; the filters stay.
   --  @param Item The chain.
   procedure Reset (Item : in out Chain);

   --  Release everything; Configure is needed again. Idempotent.
   --  @param Item The chain.
   procedure Close (Item : in out Chain);

   --  Whether Configure succeeded and Close was not called since.
   --  @param Item The chain.
   --  @return True when frames can be pushed or pulled.
   function Is_Configured (Item : Chain) return Boolean;

   --  The chain's memory: bytes charged now, which include results the caller still holds, and the most so far.
   --  @param Item The chain.
   --  @param Live Bytes charged now.
   --  @param Peak The highest charge.
   procedure Accounting (Item : Chain; Live : out Byte_Count; Peak : out Byte_Count);

private
   package Frame_Lists is new Ada.Containers.Doubly_Linked_Lists (Videolib.Frames.Frame, Videolib.Frames."=");

   --  The mean difference of the upper and of the lower field of two frames, in 1/256 of an 8-bit code.
   type Field_Changes is record
      Upper, Lower : Natural_64 := 0;
   end record;
   --  Five frames of 60-field video hold four of film.
   type Change_List is array (1 .. 5) of Field_Changes;

   --  The frames a filter remembers: those that wait for the ones after them, and the last one before.
   --  @field Before The frame before the oldest waiting one, or the null frame.
   --  @field Waiting Frames whose results depend on later ones.
   --  @field Changes For Restore_Film, how much each waiting frame differs from the one before it.
   --  @field Locked Whether the last frames of Restore_Film were film.
   --  @field Next_Index The number of the next frame Change_Rate gives.
   --  @field Origin The time of the first frame Change_Rate got, in nanoseconds.
   type Filter_Memory is record
      Before     : Videolib.Frames.Frame;
      Waiting    : Frame_Lists.List;
      Changes    : Change_List;
      Locked     : Boolean := False;
      Next_Index : Natural_64 := 0;
      Origin     : Videolib.Timestamps.Timestamp;
   end record;
   type Memory_List is array (1 .. Max_Filters) of Filter_Memory;

   type Chain is new Ada.Finalization.Limited_Controlled with record
      Ready       : Boolean := False;
      Finished    : Boolean := False;
      Failed_With : Status_Code := Ok;
      Filters     : Filter_List;
      Memories    : Memory_List;
      Results     : Frame_Lists.List;
      Bounds      : Videolib.Limits.Limit_Set;
      Account     : Videolib.Internal.Memory_Budget.Account;
      Work        : Videolib.Internal.Work_Budget.Budget;
      Pool        : Videolib.Internal.Worker_Pools.Pool_Access := null;
   end record;

   --  Stops the helper tasks.
   --  @param Item The chain being finalized.
   overriding procedure Finalize (Item : in out Chain);
end Videolib.Filters;

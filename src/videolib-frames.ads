with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;
private with Videolib.Internal.Buffers;

package Videolib.Frames is

   --  @summary
   --  Immutable decoded frames in native layouts, shared by reference counting.
   --  @description
   --  A Frame is a handle to one decoded picture: its native planes, geometry, colour metadata and timing.
   --  Frames are immutable: no operation writes a frame's samples after the decoder published it, and no
   --  writable reference to a decoder's reference surfaces is exposed.
   --
   --  Ownership: copying a Frame (assignment or Retain) shares the picture; Release (or finalisation) drops
   --  one handle and the last one frees the storage. The storage stays charged to the memory account of the
   --  session that decoded it until then, so retaining frames counts against that session's budget, and
   --  closing the decoder or reader does not invalidate frames a caller still holds. Handles may be copied
   --  and released on different tasks; a single handle object is used by one task at a time.
   --
   --  Access to samples is read-only: Read_Plane passes a constant view to a callback for its duration;
   --  Sample reads one value; Copy_Plane copies rows into caller storage after checking its size and stride.

   use type Videolib.Pixel_Formats.Plane_Number;

   --  The orthogonal display transform to apply to the stored picture: first mirror horizontally when the
   --  value says Mirror, then rotate clockwise by the angle.
   --  @enum Upright As stored.
   --  @enum Rotate_90 Rotate a quarter turn clockwise.
   --  @enum Rotate_180 Rotate half a turn.
   --  @enum Rotate_270 Rotate three quarter turns clockwise.
   --  @enum Mirror Mirror left to right.
   --  @enum Mirror_Rotate_90 Mirror, then rotate a quarter turn clockwise.
   --  @enum Mirror_Rotate_180 Mirror, then rotate half a turn (a top-to-bottom flip).
   --  @enum Mirror_Rotate_270 Mirror, then rotate three quarter turns clockwise.
   type Orientation is
     (Upright, Rotate_90, Rotate_180, Rotate_270, Mirror, Mirror_Rotate_90, Mirror_Rotate_180, Mirror_Rotate_270);

   --  Whether an orientation swaps width and height.
   --  @param Item The orientation.
   --  @return True for the quarter and three-quarter turns.
   function Swaps_Axes (Item : Orientation) return Boolean is
     (Item in Rotate_90 | Rotate_270 | Mirror_Rotate_90 | Mirror_Rotate_270);

   --  Everything known about a frame except its samples.
   --  @field Layout The native storage layout (coded size).
   --  @field Crop_Left The first visible column.
   --  @field Crop_Top The first visible row.
   --  @field Visible_Width The visible width (coded padding removed).
   --  @field Visible_Height The visible height.
   --  @field Aspect_Known Whether Sample_Aspect was signalled.
   --  @field Sample_Aspect The width of one sample relative to its height.
   --  @field Display Orientation to apply for display.
   --  @field Interlaced Whether the picture holds two interleaved fields, as signalled (Videolib.Filters
   --  deinterlaces it).
   --  @field Top_First For an interlaced picture: whether its upper field, rows 0, 2, 4 and so on, is the earlier
   --  one; True when that is not signalled.
   --  @field Colour The colour metadata as signalled (not resolved).
   --  @field Light The mastering display and content light levels as signalled.
   --  @field PTS The presentation time in Time_Base; may be unknown.
   --  @field Duration The display duration in Time_Base ticks; may be unknown.
   --  @field Time_Base The time base of PTS and Duration.
   --  @field Track The track it was decoded from.
   --  @field Generation The decoder generation that produced it.
   --  @field Sequence The output sequence number within that generation, from 0.
   --  @field Keyframe Whether it was decoded from a random-access point.
   --  @field View Which of several views it shows, in their decoding order: 0 for the base view and for all other
   --  video. Decoders give several only when asked to (Videolib.Layers); those of the same time follow each other.
   --  @field View_Id The number that the video gives this view.
   --  @field View_Count How many views of this time there are.
   type Frame_Info is record
      Layout         : Videolib.Pixel_Formats.Frame_Layout;
      Crop_Left      : Natural := 0;
      Crop_Top       : Natural := 0;
      Visible_Width  : Natural := 0;
      Visible_Height : Natural := 0;
      Aspect_Known   : Boolean := False;
      Sample_Aspect  : Ratio := (1, 1);
      Display        : Orientation := Upright;
      Interlaced     : Boolean := False;
      Top_First      : Boolean := True;
      Colour         : Videolib.Colour.Colour_Description;
      Light          : Videolib.Colour.Light_Metadata;
      PTS            : Videolib.Timestamps.Timestamp;
      Duration       : Videolib.Timestamps.Timestamp;
      Time_Base      : Videolib.Timestamps.Time_Base := Videolib.Timestamps.Nanoseconds;
      Track          : Track_Id := No_Track;
      Generation     : Generation_Number := 0;
      Sequence       : Natural_64 := 0;
      Keyframe       : Boolean := False;
      View           : Natural := 0;
      View_Id        : Natural := 0;
      View_Count     : Positive := 1;
   end record;

   --  A shared immutable frame, or the null frame.
   type Frame is tagged private;

   --  The null frame.
   --  @return A frame holding nothing.
   function Null_Frame return Frame;

   --  Whether the handle holds nothing.
   --  @param Item The frame.
   --  @return True for the null frame.
   function Is_Null (Item : Frame) return Boolean;

   --  The frame's description.
   --  @param Item The frame; not null.
   --  @return Its information.
   function Info (Item : Frame) return Frame_Info
     with Pre => not Is_Null (Item);

   --  Share a frame: Copy designates the same picture (the same as assignment).
   --  @param Item The frame.
   --  @param Copy The new handle.
   procedure Retain (Item : Frame; Copy : out Frame);

   --  Drop this handle; Item becomes null. The storage is freed with the last handle.
   --  @param Item The handle.
   procedure Release (Item : in out Frame);

   --  How many handles share the picture.
   --  @param Item The frame.
   --  @return 0 for the null frame.
   function Use_Count (Item : Frame) return Natural;

   --  The bytes the picture's storage occupies (and is charged for).
   --  @param Item The frame.
   --  @return 0 for the null frame.
   function Storage_Bytes (Item : Frame) return Byte_Count;

   --  Pass a read-only view of a plane to Process. The view is valid only during the call.
   --  @param Item The frame; not null.
   --  @param Plane The plane, at most Plane_Count of the format.
   --  @param Process Receives the plane's bytes (row 0 at Data'First, rows Layout.Stride apart) and layout.
   procedure Read_Plane
     (Item    : Frame;
      Plane   : Videolib.Pixel_Formats.Plane_Number;
      Process : not null access procedure
        (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout))
     with Pre => not Is_Null (Item)
       and then Plane <= Videolib.Pixel_Formats.Plane_Count (Info (Item).Layout.Format);

   --  One sample of a planar plane, or one byte of a packed plane (X counts bytes then).
   --  @param Item The frame; not null.
   --  @param Plane The plane.
   --  @param X The column (sample, or byte for packed formats).
   --  @param Y The row.
   --  @return The value (16-bit samples are read little-endian).
   function Sample (Item : Frame; Plane : Videolib.Pixel_Formats.Plane_Number; X, Y : Natural) return Natural
     with Pre => not Is_Null (Item)
       and then Plane <= Videolib.Pixel_Formats.Plane_Count (Info (Item).Layout.Format);

   --  Copy a plane's rows into caller storage.
   --  @param Item The frame; not null.
   --  @param Plane The plane.
   --  @param Target The caller's storage; row R starts at Target'First + R * Target_Stride.
   --  @param Target_Stride Bytes between rows in Target; at least the plane's Row_Bytes.
   --  @param Status Ok, or Invalid_Argument when the stride or the storage size is too small (nothing
   --  written).
   procedure Copy_Plane
     (Item          : Frame;
      Plane         : Videolib.Pixel_Formats.Plane_Number;
      Target        : out Byte_Array;
      Target_Stride : Byte_Count;
      Status        : out Status_Code)
     with Pre => not Is_Null (Item)
       and then Plane <= Videolib.Pixel_Formats.Plane_Count (Info (Item).Layout.Format);

private
   type Frame is tagged record
      Data    : Frame_Info;
      Storage : Videolib.Internal.Buffers.Shared_Buffer;
   end record;
end Videolib.Frames;

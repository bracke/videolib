with Imagelib;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;

package Videolib.Rendering is

   --  @summary
   --  Frames to straight RGBA images: colour conversion, crop, orientation, aspect correction and fitting.
   --  @description
   --  Render turns a decoded frame into an Imagelib.Image: four bytes a pixel (R, G, B, A), straight alpha,
   --  row-major from the top-left, Width * 4 bytes a row with no padding. The steps are fixed and
   --  deterministic, so the same frame and options always give the same bytes:
   --
   --  1. The visible rectangle of the coded picture is taken (coded padding is never shown).
   --  2. Its samples are converted to 8-bit RGB with Videolib.Colour: the frame's colour metadata, overridden
   --     field by field by Options.Colour, then resolved with the documented fallback. Subsampled chroma is
   --     interpolated at the signalled chroma siting (Linear_Chroma: integer weights in quarters along each
   --     axis, rounded half up once) or replicated (Nearest_Chroma). Alpha is 255 unless the format carries
   --     alpha.
   --  3. With Options.Orient, the frame's display orientation is applied exactly (a permutation of pixels).
   --  4. With Options.Correct_Aspect and a signalled sample aspect ratio N:D, the display width is the stored
   --     width times N / D, rounded half up (at least 1); the height is kept. A quarter turn swaps the two.
   --  5. The output size follows Options.Mode; when it differs from the oriented picture, Imagelib.Scale makes
   --     it (area average where it shrinks, bilinear where it grows).
   --
   --  A PQ or HLG picture is brought to standard range in step 2 (Options.HDR), and this is always reported
   --  (Render_HDR). Its light is counted from a diffuse white of 203 cd/m2 (Report ITU-R BT.2408), which becomes
   --  the white of the output: PQ is decoded by SMPTE ST 2084, HLG by BT.2100 for a 1000 cd/m2 display; the
   --  primaries (BT.2020 when none are signalled) are converted to BT.709 with negative components cut off; each
   --  pixel is scaled as a whole so that its largest component follows the curve of Report ITU-R BT.2390 section
   --  5.4.1 from the peak of the content to that white; the result gets the sRGB transfer. The peak is the
   --  brightest pixel signalled (MaxCLL), else the highest luminance of the mastering display, else 1000 cd/m2, and
   --  at least 203; that of HLG is 1000. Every channel is within 1 of these formulas evaluated exactly on the
   --  picture's R'G'B' values. Render_Deep gives the values of any picture in 16 bits with no curve.
   --
   --  Transfers and primaries of standard range are not converted: primaries other than BT.709 are reported
   --  (Render_Primaries_Kept). Interlaced pictures are rendered
   --  with their fields interleaved and reported, unless the caller refuses them. Every allocation is bounded by the
   --  limit set and charged before it is made: Max_Side and Max_Frame_Pixels bound each picture, Max_Session_Memory
   --  the converted, oriented and scaled pictures together, and Max_Work_Units the conversion, orientation and
   --  scaling work. Cancellation is checked for every row converted or oriented; the one Imagelib.Scale call is
   --  bounded by its charged size but runs to its end once started.

   --  How the output size is chosen.
   --  @enum Display_Size The display size: the visible size, aspect-corrected and oriented as asked.
   --  @enum Fit_Within The display size fitted into Width x Height with its aspect kept; a smaller picture is
   --  enlarged only with Upscale.
   --  @enum Exact_Size Exactly Width x Height, aspect not kept.
   type Fit_Mode is (Display_Size, Fit_Within, Exact_Size);

   --  How subsampled chroma is brought to luma resolution.
   --  @enum Linear_Chroma Linear interpolation between the two nearest chroma samples along each subsampled
   --  axis, at their signalled positions.
   --  @enum Nearest_Chroma Each chroma sample covers the luma samples it was subsampled from.
   type Chroma_Filter is (Linear_Chroma, Nearest_Chroma);

   --  What to do with a picture signalled as interlaced.
   --  @enum Refuse_Interlaced Unsupported_Feature, for a caller that wants to deinterlace first (Videolib.Filters).
   --  @enum Interleaved_Fields Render the stored rows as they are (both fields interleaved), with a warning;
   --  motion shows as combed edges.
   type Interlace_Policy is (Refuse_Interlaced, Interleaved_Fields);

   --  What to do with a high dynamic range transfer (PQ or HLG).
   --  @enum Tone_Map_HDR Bring it to standard range, as described above.
   --  @enum Refuse_HDR Unsupported_Feature.
   --  @enum Keep_HDR Give its code values as they are, for a caller that converts them itself; shown as they are
   --  they look flat and dark.
   type HDR_Policy is (Tone_Map_HDR, Refuse_HDR, Keep_HDR);

   --  How to render.
   --  @field Orient Apply the frame's display orientation.
   --  @field Correct_Aspect Apply the frame's sample aspect ratio.
   --  @field Mode How the output size is chosen.
   --  @field Width The box width (Fit_Within) or the exact width (Exact_Size); ignored for Display_Size.
   --  @field Height The box height or the exact height.
   --  @field Upscale For Fit_Within: enlarge a picture smaller than the box.
   --  @field Chroma The chroma interpolation.
   --  @field Interlace The interlace policy.
   --  @field HDR What to do with an HDR transfer; Render_Deep always keeps it.
   --  @field Colour Caller colour metadata: every value other than Unknown replaces the frame's (From_Caller).
   --  @field Workers The most tasks that render together, the calling one included and never more than the limits'
   --  Max_Workers. Only large pictures of deep samples or with tone mapping are shared out; the result is the same
   --  for every number.
   --  @field Token Cooperative cancellation.
   type Render_Options is record
      Orient         : Boolean := True;
      Correct_Aspect : Boolean := True;
      Mode           : Fit_Mode := Display_Size;
      Width          : Natural := 0;
      Height         : Natural := 0;
      Upscale        : Boolean := False;
      Chroma         : Chroma_Filter := Linear_Chroma;
      Interlace      : Interlace_Policy := Interleaved_Fields;
      HDR            : HDR_Policy := Tone_Map_HDR;
      Colour         : Videolib.Colour.Colour_Description := Videolib.Colour.Unspecified;
      Workers        : Positive := 4;
      Token          : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
   end record;

   --  The default options: display size, oriented and aspect-corrected, linear chroma, HDR tone mapped, interlaced
   --  pictures with their fields interleaved.
   --  @return The options.
   function Default_Options return Render_Options;

   --  What a render did.
   --  @field Width The output width.
   --  @field Height The output height.
   --  @field Colour The colour description used, after overrides and the fallback.
   --  @field Diagnostics What was noticed: assumed values, kept primaries, tone mapped or kept HDR, fields.
   type Render_Report is record
      Width       : Natural := 0;
      Height      : Natural := 0;
      Colour      : Videolib.Colour.Colour_Description;
      Diagnostics : Videolib.Diagnostics.Diagnostic_List;
   end record;

   --  The size Render gives a frame, without rendering it.
   --  @param Info The frame's description.
   --  @param Options The options.
   --  @param Width The output width when Status is Ok.
   --  @param Height The output height when Status is Ok.
   --  @param Status Ok, or Invalid_Argument for an invalid frame geometry or options (a zero box side for
   --  Fit_Within or Exact_Size).
   procedure Output_Size
     (Info    : Videolib.Frames.Frame_Info;
      Options : Render_Options;
      Width   : out Natural;
      Height  : out Natural;
      Status  : out Status_Code);

   --  Render a frame to an image.
   --  @param Item The frame; not null.
   --  @param Result The image when Status is Ok; empty otherwise.
   --  @param Report The output size, the colour used and the diagnostics.
   --  @param Status Ok; Invalid_Argument (Render_Bad_Request); Unsupported_Feature for a matrix not converted
   --  (Colour_Unsupported), a refused HDR transfer (Render_HDR) or a refused interlaced picture
   --  (Render_Interlaced); Over_Limit for a picture beyond the limits or an exhausted memory or work budget;
   --  Cancelled.
   --  @param Options The options.
   --  @param Bounds The limits.
   procedure Render
     (Item    : Videolib.Frames.Frame;
      Result  : out Imagelib.Image;
      Report  : out Render_Report;
      Status  : out Status_Code;
      Options : Render_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
     with Pre => not Videolib.Frames.Is_Null (Item);

   --  Render a frame to 16 bits a channel, without a tone curve: a frame of one RGBA_64 plane, full range, in the
   --  frame's own transfer and primaries, which its Colour says. Geometry, orientation and scaling are those of
   --  Render (scaling works on the code values, premultiplied); times and light metadata are the frame's.
   --  @param Item The frame; not null.
   --  @param Result The rendered frame when Status is Ok; null otherwise.
   --  @param Report The output size, the colour of the source used and the diagnostics.
   --  @param Status As for Render.
   --  @param Options The options; HDR is not used.
   --  @param Bounds The limits.
   procedure Render_Deep
     (Item    : Videolib.Frames.Frame;
      Result  : out Videolib.Frames.Frame;
      Report  : out Render_Report;
      Status  : out Status_Code;
      Options : Render_Options := Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
     with Pre => not Videolib.Frames.Is_Null (Item);

   --  Render a frame into caller storage: row R of the image starts at Target'First + R * Target_Stride.
   --  The target is checked against the output size before any work is done; bytes between rows are left
   --  as they are.
   --  @param Item The frame; not null.
   --  @param Target The caller's storage.
   --  @param Target_Stride Bytes between rows; at least 4 * Width.
   --  @param Report The output size, the colour used and the diagnostics.
   --  @param Status As for Render; Invalid_Argument (Render_Bad_Request) when the stride or the storage is
   --  too small (nothing written).
   --  @param Options The options.
   --  @param Bounds The limits.
   procedure Render_To
     (Item          : Videolib.Frames.Frame;
      Target        : in out Byte_Array;
      Target_Stride : Byte_Count;
      Report        : out Render_Report;
      Status        : out Status_Code;
      Options       : Render_Options := Default_Options;
      Bounds        : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
     with Pre => not Videolib.Frames.Is_Null (Item);

end Videolib.Rendering;

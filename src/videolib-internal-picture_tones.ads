with Videolib.Filters;
with Videolib.Frames;
with Videolib.Internal.Filter_Rows;

--  @summary
--  The filters that change each sample by itself: adjusting, fading and overlaying.
--  @description
--  Black, white and neutral chroma are those of the frame's range: a range that is not signalled is limited for
--  YCbCr and full for RGB. Alpha is never changed but by an overlay.
package Videolib.Internal.Picture_Tones is

   subtype Workspace is Filter_Rows.Workspace;

   --  Luma, or each colour of RGB, times Contrast plus Brightness, then its power 1 / Gamma between black and
   --  white; chroma, or the distance of a colour from the luma of its pixel, times Saturation.
   procedure Adjust
     (Item       : Videolib.Frames.Frame;
      Brightness : Integer;
      Contrast   : Videolib.Filters.Factor;
      Saturation : Videolib.Filters.Factor;
      Gamma      : Positive;
      Space      : in out Workspace;
      Result     : out Videolib.Frames.Frame;
      Status     : out Status_Code);

   --  The picture's distance from black times Level / 256.
   procedure Fade
     (Item   : Videolib.Frames.Frame;
      Level  : Videolib.Filters.Share;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code);

   --  Lay an RGBA_32 picture over the frame, its left upper corner at X, Y. Its colours are taken for code values of
   --  the frame's own colour space. Unsupported_Feature for a matrix that has no luma weights.
   procedure Overlay
     (Item    : Videolib.Frames.Frame;
      Picture : Videolib.Frames.Frame;
      X, Y    : Integer;
      Opacity : Videolib.Filters.Share;
      Space   : in out Workspace;
      Result  : out Videolib.Frames.Frame;
      Status  : out Status_Code);

end Videolib.Internal.Picture_Tones;

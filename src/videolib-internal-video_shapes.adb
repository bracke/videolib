with Ada.Strings.Unbounded;
with Videolib.Colour;
with Videolib.Timestamps;

package body Videolib.Internal.Video_Shapes is

   use Videolib.Tracks;
   use type Videolib.Colour.Value_Source;

   function Form_Of (Codec : Codec_Id) return MPEG_Units.Video_Form is
     (case Codec is
         when MPEG4_Part2 => MPEG_Units.MPEG4_Video,
         when AVC         => MPEG_Units.AVC_Video,
         when VC1         => MPEG_Units.VC1_Video,
         when others      => MPEG_Units.MPEG_Video);

   procedure Describe
     (Track : in out Videolib.Tracks.Track_Info; Shape : MPEG_Units.Stream_Shape; Most : Byte_Count)
   is
      V    : Video_Description renames Track.Video;
      Unit : Positive_64;
   begin
      if not Shape.Known then
         Track.Support := Unsupported_Feature;
         return;
      elsif Byte_Count (Shape.Setup.Length) > Most then
         Track.Support := Over_Limit;
         return;
      end if;
      Track.Codec := Shape.Codec;
      if Ada.Strings.Unbounded.Length (Shape.Tag) > 0 then
         Track.Codec_Tag := Shape.Tag;
      end if;
      Track.Codec_Private := Shape.Setup;
      if Shape.Width > 0 and then Shape.Height > 0 then
         V.Size_Known := True;
         V.Coded_Width := Shape.Width;
         V.Coded_Height := Shape.Height;
      end if;
      if V.Shown_Width > 0 and then V.Aspect_Known then
         --  The aspect that the pictures tell is that of all their rows.
         null;
      elsif Shape.Aspect_Width > 0 and then Shape.Aspect_Height > 0 then
         Unit := Videolib.Timestamps.GCD (Positive_64 (Shape.Aspect_Width), Positive_64 (Shape.Aspect_Height));
         V.Aspect_Known := True;
         V.Sample_Aspect := (Positive_64 (Shape.Aspect_Width) / Unit, Positive_64 (Shape.Aspect_Height) / Unit);
      end if;
      if Shape.Scan /= Unknown_Scan then
         V.Scan := Shape.Scan;
      end if;
      --  What the container says goes first.
      if V.Colour.Matrix_Source = Videolib.Colour.Not_Signalled then
         V.Colour.Matrix := Shape.Colour.Matrix;
         V.Colour.Matrix_Source := Shape.Colour.Matrix_Source;
      end if;
      if V.Colour.Primaries_Source = Videolib.Colour.Not_Signalled then
         V.Colour.Primaries := Shape.Colour.Primaries;
         V.Colour.Primaries_Source := Shape.Colour.Primaries_Source;
      end if;
      if V.Colour.Transfer_Source = Videolib.Colour.Not_Signalled then
         V.Colour.Transfer := Shape.Colour.Transfer;
         V.Colour.Transfer_Source := Shape.Colour.Transfer_Source;
      end if;
      if V.Colour.Range_Source = Videolib.Colour.Not_Signalled then
         V.Colour.Sample_Range := Shape.Colour.Sample_Range;
         V.Colour.Range_Source := Shape.Colour.Range_Source;
      end if;
   end Describe;

end Videolib.Internal.Video_Shapes;

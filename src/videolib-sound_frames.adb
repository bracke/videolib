with Ada.Streams;
with Videolib.Internal.MPEG_Audio_Frames;

package body Videolib.Sound_Frames is

   package Frames renames Videolib.Internal.MPEG_Audio_Frames;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   function Read (Data : Byte_Array) return Frame_Info is
      Format : Frames.Frame_Format;
      Shape  : Frames.Frame_Shape;
   begin
      if Data'Length < 7 then
         return (others => <>);
      elsif Data (Data'First) = 16#0B# then
         Format := Frames.AC3;
      elsif (Data (Data'First + 1) and 16#06#) = 0 then
         Format := Frames.ADTS;
      else
         Format := Frames.MPEG_Audio;
      end if;
      Shape := Frames.Read_Frame (Format, Data);
      if not Shape.Valid or else Shape.Blocks > 1 or else Shape.Bytes = 0 then
         return (others => <>);
      end if;
      return
        (Valid    => True,
         Codec    => Shape.Codec,
         Bytes    => Shape.Bytes,
         Header   => Shape.Header,
         Samples  => Shape.Samples,
         Rate     => Shape.Rate,
         Channels => Shape.Channels,
         Setup    => Shape.Setup);
   end Read;

end Videolib.Sound_Frames;

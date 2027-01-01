with Ada.Command_Line;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Audiolib.Encoders;
with Videolib;
with Videolib.Audio;
with Videolib.Cards;
with Videolib.Converting;
with Videolib.Encoders;
with Videolib.Filters;
with Videolib.Timestamps;

--  Converts a video file: pictures, sound and subtitles.
--
--     convert_video TARGET SOURCE [KEY=VALUE ...]
--
--  The extension of TARGET names the container. The keys:
--
--     video=h264|vp8|vp9|raw|ffv1|mjpeg|gif|copy|none    audio=aac|opus|vorbis|flac|alac|pcm|copy|none
--  A build without the formats that patents may cover (README.md) refuses h264, vp9, aac and opus.
--     quality=1..100        abr=BITS PER SECOND            channels=stereo|mono
--     vbr=BITS PER SECOND   effort=fast|normal|best        size=WIDTHxHEIGHT
--     from=SECONDS          to=SECONDS                     subtitles=no
--     card=decode|encode|both: work that the graphics card shall do, or nothing is converted
--
--  TARGET appears when it is complete, and one that is there is not replaced.
procedure Convert_Video is
   use Ada.Command_Line;
   use Ada.Text_IO;
   use Videolib;
   use Videolib.Converting;

   Options : Convert_Options;
   Report  : Convert_Report;
   Status  : Status_Code;

   function Seconds (Text : String) return Videolib.Timestamps.Timestamp is
     (Videolib.Timestamps.At_Tick (Tick (Long_Float'Value (Text) * 1.0E9)));

   procedure Set (Item : String) is
      Mark  : constant Natural := Ada.Strings.Fixed.Index (Item, "=");
      Key   : constant String := Item (Item'First .. Mark - 1);
      Value : constant String := Item (Mark + 1 .. Item'Last);
   begin
      if Key = "video" then
         if Value = "copy" then
            Options.Pictures := Copy_Pictures;
         elsif Value = "none" then
            Options.Pictures := No_Pictures;
         else
            Options.Video.Codec :=
              (if Value = "h264" then AVC elsif Value = "vp8" then VP8 elsif Value = "vp9" then VP9
               elsif Value = "raw" then Raw_Video elsif Value = "ffv1" then FFV1 elsif Value = "mjpeg" then MJPEG
               elsif Value = "gif" then GIF_Animation else raise Constraint_Error);
         end if;
      elsif Key = "audio" then
         if Value = "copy" then
            Options.Sound := Copy_Sound;
         elsif Value = "none" then
            Options.Sound := No_Sound;
         else
            Options.Sound := Encode_Sound;
            Options.Sound_Codec :=
              (if Value = "aac" then AAC elsif Value = "opus" then Opus elsif Value = "vorbis" then Vorbis
               elsif Value = "flac" then FLAC elsif Value = "alac" then ALAC elsif Value = "pcm" then PCM_Audio
               else raise Constraint_Error);
         end if;
      elsif Key = "quality" then
         Options.Video.Quality := Positive'Value (Value);
      elsif Key = "vbr" then
         Options.Video.Bit_Rate := Natural_64'Value (Value);
      elsif Key = "abr" then
         Options.Sound_Bit_Rate := Natural'Value (Value);
      elsif Key = "effort" then
         Options.Video.Effort := Videolib.Encoders.Effort_Level'Value (Value);
         Options.Sound_Effort := Audiolib.Encoders.Effort_Level'Value (Value);
      elsif Key = "channels" then
         Options.Channels :=
           (if Value = "stereo" then Videolib.Audio.Stereo_Mix elsif Value = "mono" then Videolib.Audio.Mono_Mix
            else raise Constraint_Error);
      elsif Key = "size" then
         declare
            Cross : constant Natural := Ada.Strings.Fixed.Index (Value, "x");
         begin
            Options.Filters.Append
              (Videolib.Filters.Filter'
                 (Kind   => Videolib.Filters.Scale,
                  Width  => Positive'Value (Value (Value'First .. Cross - 1)),
                  Height => Positive'Value (Value (Cross + 1 .. Value'Last)),
                  others => <>));
         end;
      elsif Key = "from" then
         Options.First := Seconds (Value);
      elsif Key = "to" then
         Options.Last := Seconds (Value);
      elsif Key = "card" and then Value in "decode" | "encode" | "both" then
         Options.Card := (if Value = "encode" then Videolib.Cards.Off else Videolib.Cards.Require);
         Options.Encoding_Card := (if Value = "decode" then Videolib.Cards.Off else Videolib.Cards.Require);
      elsif Key = "subtitles" and then Value = "no" then
         Options.Subtitles := False;
      else
         raise Constraint_Error;
      end if;
   end Set;
begin
   if Argument_Count < 2 then
      Put_Line (Standard_Error, "usage: convert_video TARGET SOURCE [KEY=VALUE ...]");
      Set_Exit_Status (Failure);
      return;
   end if;
   for K in 3 .. Argument_Count loop
      begin
         Set (Argument (K));
      exception
         when Constraint_Error =>
            Put_Line (Standard_Error, "not understood: " & Argument (K));
            Set_Exit_Status (Failure);
            return;
      end;
   end loop;
   Convert_File (Argument (2), Argument (1), Report, Status, Options);
   for T of Report.Tracks loop
      Put_Line ("track" & T.Track'Image & " (" & T.Codec'Image & "): "
                & (if T.Reason /= Ok then "left out, " & Status_Image (T.Reason)
                   elsif T.Encoded then "encoded as " & T.Became'Image
                   elsif T.Number = No_Track then "left out" else "copied"));
   end loop;
   if Status = Ok then
      Put_Line ("written: " & Argument (1) & "," & Report.Pictures'Image & " pictures encoded,"
                & Natural_64'(Natural_64 (Report.Length.Value) / 1_000_000)'Image & " ms, at most"
                & Byte_Count'(Report.Peak_Memory / 1_048_576)'Image & " MiB");
      if Report.Pictures_Left_Out > 0 or else Report.Damaged_Sound > 0 then
         Put_Line ("left out:" & Report.Pictures_Left_Out'Image & " pictures and" & Report.Damaged_Sound'Image
                   & " packets of sound");
      end if;
   else
      Put_Line (Standard_Error, "failed: " & Status_Image (Status)
                & (if Report.Failed /= No_Track then ", track" & Report.Failed'Image else ""));
      Set_Exit_Status (Failure);
   end if;
end Convert_Video;

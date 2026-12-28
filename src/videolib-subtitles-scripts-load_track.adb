with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Timestamps;

separate (Videolib.Subtitles.Scripts)
procedure Load_Track
  (Reader  : in out Videolib.Readers.Reader;
   Track   : Track_Id;
   Result  : out Script;
   Status  : out Status_Code;
   Service : Positive := 1;
   Errors  : Error_Policy := Skip_Cue;
   Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Token   : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
is

   package TS renames Videolib.Timestamps;

   --  A pair of caption bytes. The packets of a video come in the order of decoding.
   type Pair is record
      Time          : Tick := 0;
      Sequence      : Positive := 1;
      Kind          : Captions.Pair_Type := Captions.Field_1;
      First, Second : Byte := 0;
   end record;

   function Sooner (Left, Right : Pair) return Boolean is
     (Left.Time < Right.Time or else (Left.Time = Right.Time and then Left.Sequence < Right.Sequence));

   package Pair_Vectors is new Ada.Containers.Vectors (Positive, Pair);
   package Pair_Sorting is new Pair_Vectors.Generic_Sorting (Sooner);

   Caption_Frame : constant Tick := 33_366_667;

   Media : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (Reader);
   Found : Boolean;
   T     : constant Videolib.Tracks.Track_Info := Videolib.Metadata.Find_Track (Media, Track, Found);
   Setup : constant Byte_Array :=
     [for I in 1 .. Byte_Offset (T.Codec_Private.Length) => T.Codec_Private (Natural (I) - 1)];
   Is_Caption : constant Boolean := T.Codec in MPEG1_Video | MPEG2_Video | AVC | Closed_Captions;

   B     : Builder := (Errors => Errors, Bounds => Bounds, others => <>);
   Form  : Substation.Layout;
   Text  : MP4_Text.Description;
   Pairs : Pair_Vectors.Vector;
   Only  : Videolib.Tracks.Track_Id_Vectors.Vector;
   P     : Videolib.Packets.Packet;
   Bytes : Byte_Count := 0;
   --  The time of the packet before, and the end of all.
   Before, Last_End : Tick := 0;

   --  The first video track, whose picture the subtitles belong to.
   function Picture return Videolib.Tracks.Video_Description is
   begin
      for V of Media.Tracks loop
         if V.Kind = Videolib.Tracks.Video_Track and then V.Video.Size_Known then
            return V.Video;
         end if;
      end loop;
      return (others => <>);
   end Picture;

   function Is_Wide return Boolean is
      V      : constant Videolib.Tracks.Video_Description := Picture;
      Width  : Long_Float := Long_Float (V.Coded_Width);
      Height : constant Long_Float := Long_Float (V.Coded_Height);
   begin
      if V.Aspect_Known then
         Width := Width * Long_Float (V.Sample_Aspect.Numerator) / Long_Float (V.Sample_Aspect.Denominator);
      end if;
      return Width > 1.5 * Height;
   end Is_Wide;

   procedure Prepare is
      V : constant Videolib.Tracks.Video_Description := Picture;
   begin
      B.Result.Lang := T.Language;
      case T.Codec is
         when Styled_Subtitle =>
            Substation.Parse_Header (B, Reading.To_UTF_8 (Setup), Form, Status);
         when Timed_Text =>
            Text.Wide := Integer'Max (1, T.Subtitle.Width);
            Text.High := Integer'Max (1, T.Subtitle.Height);
            if T.Subtitle.Width = 0 or else T.Subtitle.Height = 0 then
               Text.Wide := (if V.Size_Known then V.Coded_Width else 384);
               Text.High := (if V.Size_Known then V.Coded_Height else 288);
            else
               Text.Shift_X := T.Subtitle.Left;
               Text.Shift_Y := T.Subtitle.Top;
            end if;
            B.Result.Wide := (if V.Size_Known then V.Coded_Width else Text.Wide);
            B.Result.High := (if V.Size_Known then V.Coded_Height else Text.High);
            MP4_Text.Read_Description (B, Setup, To_String (T.Codec_Tag) = "text", Text);
         when others =>
            null;
      end case;
   end Prepare;

   procedure Take_Pairs (Data : Byte_Array; Time : Tick) is
      Counts : array (Captions.Pair_Type) of Natural := [others => 0];
      First  : constant Natural := Natural (Pairs.Length);

      procedure Give (Kind : Captions.Pair_Type; First, Second : Byte) is
      begin
         Bytes := Bytes + 3;
         if Bytes <= Bounds.Max_Subtitle_Bytes then
            Pairs.Append (Pair'(Time, Natural (Pairs.Length) + 1, Kind, First, Second));
            Counts (Kind) := Counts (Kind) + 1;
         end if;
      end Give;
   begin
      Captions.Find_Pairs (T.Codec, Setup, Data, Give'Access);
      if Counts (Captions.Field_1) > 3 or else Counts (Captions.Field_2) > 3 then
         --  A sample or a group of pictures with the pairs of many frames.
         Counts := [others => 0];
         for I in First + 1 .. Natural (Pairs.Length) loop
            declare
               Item : Pair renames Pairs.Reference (I);
            begin
               Item.Time := Item.Time + Caption_Frame * Tick (Counts (Item.Kind));
               if Item.Kind in Captions.Field_1 .. Captions.Field_2 then
                  Counts (Item.Kind) := Counts (Item.Kind) + 1;
               end if;
            end;
         end loop;
      end if;
   end Take_Pairs;

   procedure Decode_Pairs is
      D : Captions.Decoder;
   begin
      Pair_Sorting.Sort (Pairs);
      Captions.Start (B, D, Service, Is_Wide);
      for Item of Pairs loop
         Captions.Take (B, D, Item.Time, Item.Kind, Item.First, Item.Second, Status);
         exit when Status /= Ok;
      end loop;
      Captions.Close (B, D, Last_End, Status);
   end Decode_Pairs;
begin
   Result := Empty;
   if not Found or else (T.Kind /= Videolib.Tracks.Subtitle_Track and then not Is_Caption) then
      Status := Invalid_Argument;
      return;
   elsif (T.Codec not in Text_UTF8 | WebVTT | Styled_Subtitle | Timed_Text | TTML_Subtitle and then not Is_Caption)
     or else T.Support /= Ok
   then
      Diag.Add (Result.Diag, Diag.Subtitle_Unsupported,
                Detail => "not a supported text subtitle track: " & To_String (T.Codec_Tag), Track => Track);
      Status := (if T.Support in Ok | Unsupported_Codec then Unsupported_Codec else T.Support);
      return;
   elsif T.Codec in Text_UTF8 | WebVTT then
      declare
         Cues : Cue_Track;
      begin
         Load_Track (Reader, Track, Cues, Status, (Errors => Errors, Markup => Keep_Markup), Bounds);
         if Status = Ok then
            Result := From_Cues (Cues, (if T.Codec = WebVTT then WebVTT else SRT));
         else
            Result.Diag := Cues.Diag;
         end if;
         return;
      end;
   elsif Is_Caption and then Service > 67 then
      Status := Invalid_Argument;
      return;
   end if;

   Status := Ok;
   Prepare;
   if Status = Ok then
      Only.Append (Track);
      Videolib.Readers.Select_Tracks (Reader, Only, Status);
   end if;
   if Status /= Ok then
      Result.Diag := B.Result.Diag;
      return;
   end if;
   loop
      if Videolib.Limits.Is_Cancelled (Token) then
         Status := Cancelled;
         exit;
      end if;
      Videolib.Readers.Next_Packet (Reader, P, Status);
      exit when Status /= Ok;
      declare
         Info     : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
         Data     : constant Byte_Array := Videolib.Packets.Payload (P);
         Start    : TS.Timestamp;
         Duration : TS.Timestamp;
         S        : Status_Code;
         Finish   : Tick;
      begin
         TS.Rescale (Info.PTS, Info.Time_Base, TS.Nanoseconds, Start, S);
         if S = Ok then
            TS.Rescale (Info.Duration, Info.Time_Base, TS.Nanoseconds, Duration, S);
         end if;
         if S = Ok and then not Start.Known and then Is_Caption then
            Start := (Known => True, Value => Before);
         end if;
         if S /= Ok or else not Start.Known or else abs Start.Value > Tick'Last / 4
           or else (Duration.Known and then Duration.Value not in 0 .. Tick'Last / 4)
         then
            B.Number := B.Number + 1;
            Damage (B, "no time, or one out of range", Status);
         else
            Before := Start.Value;
            Finish := (if Duration.Known then Start.Value + Duration.Value
                       elsif Is_Caption then Start.Value + Caption_Frame else Tick'Last);
            if Is_Caption then
               Last_End := Tick'Max (Last_End, Finish);
               Take_Pairs (Data, Start.Value);
            else
               Bytes := Bytes + Byte_Count (Data'Length);
            end if;
            if Bytes > Bounds.Max_Subtitle_Bytes then
               Diag.Add (B.Result.Diag, Diag.Generic_Limit, Detail => "track text larger than Max_Subtitle_Bytes",
                         Track => Track);
               Status := Over_Limit;
            end if;
            if Status = Ok then
               case T.Codec is
                  when Styled_Subtitle =>
                     Substation.Add_Block (B, Form, Reading.To_UTF_8 (Data), Start.Value, Finish, Status);
                  when Timed_Text =>
                     MP4_Text.Add_Sample (B, Text, Data, Start.Value, Finish, Status);
                  when TTML_Subtitle =>
                     Timed_XML.Parse_Document (B, Reading.To_UTF_8 (Data), Start.Value, Finish, Status);
                  when others =>
                     null;
               end case;
            end if;
         end if;
      end;
      Videolib.Packets.Release (P);
      exit when Status /= Ok;
   end loop;
   Videolib.Packets.Release (P);
   if Status = End_Of_Stream then
      Status := Ok;
      if Is_Caption then
         Decode_Pairs;
      end if;
   end if;
   Finish (B, Result, Status);
end Load_Track;

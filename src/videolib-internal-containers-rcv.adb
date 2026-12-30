with Ada.Strings.Unbounded;
with Videolib.Timestamps;
with Videolib.Tracks;

package body Videolib.Internal.Containers.RCV is

   use Videolib.Diagnostics;
   use type Byte;
   use type Byte_Offset;

   overriding procedure Open
     (D      : in out RCV_Demuxer;
      Env    : in out Environment;
      Info   : out Videolib.Metadata.Media_Info;
      Status : out Status_Code)
   is
      use Ada.Strings.Unbounded;
      Head  : Byte_Array (0 .. 7);
      Track : Videolib.Tracks.Track_Info;
      Extra : Byte_Offset;

      procedure Refuse (Text : String) is
      begin
         Add (Env.Diagnostics, Rcv_Bad_Header, Detail => Text);
         Status := Malformed;
      end Refuse;
   begin
      Info := (others => <>);
      D.Close;
      Read_Exact (Env, 0, Head, Status);
      if Status /= Ok then
         return;
      end if;
      Extra := Byte_Offset (Head (4));
      if Head (3) /= 16#C5# or else Extra not in 4 .. 64 or else (for some K in 5 .. 7 => Head (Byte_Offset (K)) /= 0)
      then
         Refuse ("RCV: no head");
         return;
      end if;
      declare
         Rest : Byte_Array (0 .. Extra + 23);

         function U32 (Place : Byte_Offset) return Natural_64 is
           (Natural_64 (Rest (Place)) + 2 ** 8 * Natural_64 (Rest (Place + 1)) + 2 ** 16 * Natural_64 (Rest (Place + 2))
            + 2 ** 24 * Natural_64 (Rest (Place + 3)));

         Height, Width, Rate, Count : Natural_64;
         Profile                    : Natural;
      begin
         Read_Exact (Env, 8, Rest, Status);
         if Status /= Ok then
            return;
         end if;
         Height := U32 (Extra);
         Width := U32 (Extra + 4);
         Rate := U32 (Extra + 20);
         if U32 (Extra + 8) /= 12 or else Width not in 1 .. 65_535 or else Height not in 1 .. 65_535 then
            Refuse ("RCV: damaged head");
            return;
         end if;
         D.Lone := True;
         D.Account := Env.Account;
         D.Codec := VC1;
         D.Base := Videolib.Timestamps.Milliseconds;
         D.Header_End := Byte_Count (Extra) + 32;
         D.Next_Offset := D.Header_End;
         D.Next_Number := 0;
         D.Scan_Offset := D.Header_End;
         D.Scan_Number := 0;
         D.Scan_Done := False;
         IVF.Key_Indexes.Start (D.Keys, Env.Account, Env.Bounds.Max_Index_Entries);
         Profile := Natural (Rest (0)) / 16;
         --  The simple profile has no pictures that refer to later ones, and the others say how many (MAXBFRAMES).
         D.Ordered := Profile = 0 or else (Profile /= 12 and then Rest (3) / 16 mod 8 = 0);
         Track.Id := 1;
         Track.Container_Number := 1;
         Track.Kind := Videolib.Tracks.Video_Track;
         Track.Codec := VC1;
         Track.Codec_Tag := To_Unbounded_String (if Profile = 12 then "WVC1" else "WMV3");
         if Profile /= 12 then
            for B of Rest (0 .. 3) loop
               Track.Codec_Private.Append (B);
            end loop;
         end if;
         Track.Enabled := True;
         Track.Default := True;
         Track.Support := Ok;
         Track.Time_Base := D.Base;
         Count := Natural_64 (Head (0)) + 2 ** 8 * Natural_64 (Head (1)) + 2 ** 16 * Natural_64 (Head (2));
         if Count in 1 .. 16#FF_FFFE# then
            Track.Count_Known := True;
            Track.Packet_Count := Count;
         end if;
         Track.Video.Size_Known := True;
         Track.Video.Coded_Width := Natural (Width);
         Track.Video.Coded_Height := Natural (Height);
         if Rate in 1 .. 1_000 then
            Track.Video.Rate_Known := True;
            Track.Video.Frame_Rate := (Positive_64 (Rate), 1);
         end if;
         Info.Tracks.Append (Track);
         Info.Brand := To_Unbounded_String ("RCV");
         Info.Seekable := True;
      end;
   end Open;

end Videolib.Internal.Containers.RCV;

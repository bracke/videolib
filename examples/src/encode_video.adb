with Ada.Command_Line;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Text_IO;
with Videolib;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Encoders;
with Videolib.Formats;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Readers;
with Videolib.Tracks;
with Videolib.Writers;

--  Encodes the pictures of a video again and copies its sound.
--
--     encode_video TARGET SOURCE CODEC [QUALITY | RATEk]
--
--  CODEC is h264, vp8, vp9, raw, ffv1, mjpeg or gif. QUALITY from 1 to 100 is for the first three and mjpeg; instead
--  of it, h264, vp8 and vp9 take a rate in thousands of bits per second, as 800k. The extension of TARGET names the
--  container.
--  A build without the formats that patents may cover (README.md) refuses h264 and vp9.
--  TARGET appears when it is complete, and one that is there is not replaced.
procedure Encode_Video is
   use Ada.Command_Line;
   use Ada.Text_IO;
   use Videolib;

   use type Videolib.Tracks.Track_Kind;

   package Id_Vectors is new Ada.Containers.Vectors (Positive, Track_Id);

   Stop : exception;

   Bounds   : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Settings : Videolib.Encoders.Encoder_Settings;
   Choice   : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
   Reader   : Videolib.Readers.Reader;
   Decoder  : Videolib.Decoders.Decoder;
   Encoder  : Videolib.Encoders.Encoder;
   Target   : aliased Videolib.Outputs.Output;
   Writer   : Videolib.Writers.Writer;
   Packet   : Videolib.Packets.Packet;
   Pictures : Id_Vectors.Vector;   --  the number of the pictures' track in the target, when it is known
   Sound    : Id_Vectors.Vector;   --  that of the sound, if it is copied
   Status   : Status_Code;
   Count    : Natural := 0;

   procedure Need (What : String) is
      Notes : constant Videolib.Diagnostics.Diagnostic_List := Videolib.Encoders.Diagnostics (Encoder);
   begin
      if Status /= Ok then
         Put_Line (Standard_Error, What & ": " & Status_Image (Status));
         for K in 1 .. Notes.Count loop
            Put_Line (Standard_Error, "  " & Videolib.Diagnostics.Detail_Text (Notes.Items (K)));
         end loop;
         raise Stop;
      end if;
   end Need;

   procedure Take_Packets is
      Coded : Videolib.Packets.Packet;
      Info  : Videolib.Packets.Packet_Info;
   begin
      loop
         Videolib.Encoders.Receive (Encoder, Coded, Status);
         exit when Status in Need_Input | End_Of_Stream;
         Need ("encoding");
         Info := Coded.Info;
         Info.Track := Pictures.First_Element;
         Videolib.Packets.Set_Info (Coded, Info);
         Videolib.Writers.Write (Writer, Coded, Status);
         Need ("writing");
      end loop;
   end Take_Packets;

   --  The first picture tells what the encoder has to expect.
   procedure Start (Like : Videolib.Frames.Frame_Info) is
      Container : constant Container_Kind :=
        Videolib.Formats.Extension_Hint (Ada.Directories.Extension (Argument (1)));
      Id        : Track_Id;
   begin
      Videolib.Encoders.Configure (Encoder, Like, Settings, Bounds, Status);
      Need ("the encoder");
      Videolib.Outputs.Open_File (Target, Argument (1), Status, Replace => False);
      Need (Argument (1));
      Videolib.Writers.Open (Writer, Target'Access, Container, Status);
      Need (Argument (1));
      Videolib.Writers.Add_Track (Writer, Videolib.Encoders.Track (Encoder), Id, Status);
      Need ("the container does not take the pictures");
      Pictures.Append (Id);
      for Track of Videolib.Readers.Inspect (Reader).Tracks loop
         if Track.Kind = Videolib.Tracks.Audio_Track and then Sound.Is_Empty then
            Videolib.Writers.Add_Track (Writer, Track, Id, Status);
            if Status = Ok then
               Sound.Append (Id);
            else
               Put_Line ("the container does not take the sound: " & Status_Image (Status));
            end if;
         end if;
      end loop;
   end Start;

   procedure Take_Pictures is
      Picture : Videolib.Frames.Frame;
   begin
      loop
         Videolib.Decoders.Receive (Decoder, Picture, Status);
         exit when Status in Need_Input | End_Of_Stream;
         Need ("decoding");
         if Pictures.Is_Empty then
            Start (Picture.Info);
         end if;
         loop
            Videolib.Encoders.Submit (Encoder, Picture, Status);
            exit when Status /= Need_Output;
            Take_Packets;
         end loop;
         Need ("encoding");
         Take_Packets;
         Count := Count + 1;
      end loop;
   end Take_Pictures;
begin
   if Argument_Count not in 3 | 4 then
      Put_Line (Standard_Error, "usage: encode_video TARGET SOURCE h264|vp8|vp9|raw|ffv1|mjpeg|gif [QUALITY | RATEk]");
      Set_Exit_Status (Failure);
      return;
   end if;
   Settings.Codec :=
     (if Argument (3) = "h264" then AVC elsif Argument (3) = "vp8" then VP8 elsif Argument (3) = "vp9" then VP9
      elsif Argument (3) = "raw" then Raw_Video elsif Argument (3) = "ffv1" then FFV1
      elsif Argument (3) = "mjpeg" then MJPEG elsif Argument (3) = "gif" then GIF_Animation
      else raise Constraint_Error);
   if Argument_Count = 4 then
      if Argument (4)'Length > 1 and then Argument (4) (Argument (4)'Last) = 'k' then
         Settings.Bit_Rate := 1_000 * Natural_64'Value (Argument (4) (Argument (4)'First .. Argument (4)'Last - 1));
      else
         Settings.Quality := Positive'Value (Argument (4));
      end if;
   end if;

   Choice.Include_Audio := True;
   Videolib.Readers.Open_File (Reader, Argument (2), Choice, Bounds, Status);
   Need (Argument (2));
   for Track of Videolib.Readers.Inspect (Reader).Tracks loop
      if Track.Id = Videolib.Readers.Selected_Video (Reader) then
         Videolib.Decoders.Configure (Decoder, Track, Videolib.Readers.Container (Reader), Bounds, Status);
         Need ("the decoder");
         Settings.Rate_Known := Track.Video.Rate_Known;
         Settings.Frame_Rate := Track.Video.Frame_Rate;
      end if;
   end loop;

   --  Sound that comes before the first picture is decoded waits, since the target is made with that picture.
   declare
      package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");
      Waiting : Packet_Vectors.Vector;

      procedure Write_Sound is
         Info : Videolib.Packets.Packet_Info;
      begin
         if not Pictures.Is_Empty then
            for Item of Waiting loop
               if not Sound.Is_Empty then
                  Info := Item.Info;
                  Info.Track := Sound.First_Element;
                  Videolib.Packets.Set_Info (Item, Info);
                  Videolib.Writers.Write (Writer, Item, Status);
                  Need ("writing sound");
               end if;
            end loop;
            Waiting.Clear;
         end if;
      end Write_Sound;
   begin
      loop
         Videolib.Readers.Next_Packet (Reader, Packet, Status);
         exit when Status = End_Of_Stream;
         Need ("reading");
         if Packet.Info.Track = Videolib.Readers.Selected_Video (Reader) then
            loop
               Videolib.Decoders.Submit (Decoder, Packet, Status);
               exit when Status /= Need_Output;
               Take_Pictures;
            end loop;
            Need ("decoding");
            Take_Pictures;
         else
            Waiting.Append (Packet);
         end if;
         Write_Sound;
      end loop;
      Videolib.Decoders.Drain (Decoder, Status);
      Need ("decoding");
      Take_Pictures;
      Write_Sound;
   end;
   if Pictures.Is_Empty then
      Put_Line (Standard_Error, "no pictures");
      Set_Exit_Status (Failure);
      return;
   end if;
   Videolib.Encoders.Drain (Encoder, Status);
   Need ("encoding");
   Take_Packets;
   Videolib.Writers.Finish (Writer, Status);
   Need ("writing");
   Put_Line ("written: " & Argument (1) & "," & Count'Image & " pictures");
exception
   when Stop             => Set_Exit_Status (Failure);
   when Constraint_Error =>
      Put_Line (Standard_Error, "CODEC is raw, ffv1, mjpeg or gif, QUALITY a number from 1 to 100");
      Set_Exit_Status (Failure);
end Encode_Video;

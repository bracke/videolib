with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with GNAT.MD5;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib_Fixtures.ASF;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.External;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.MP4;
with Videolib_Fixtures.MPEG;

package body Videolib.Testing.Test_Windows is

   use Ada.Strings.Unbounded;
   use Videolib.Testing.Support;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib_Fixtures.ASF.Lock_Kind;

   package Decoders renames Videolib.Decoders;
   package FA renames Videolib_Fixtures.ASF;
   package Frames renames Videolib.Frames;
   package Readers renames Videolib.Readers;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   type Picture is record
      Digest : String (1 .. 32);
      Time   : Tick;
   end record;

   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Picture);
   use type Picture_Vectors.Vector;
   package Data_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array);

   --  What reading and decoding a file gave. A damaged picture is counted, and the next ones are decoded.
   type Outcome is record
      Opened   : Status_Code := Ok;
      Status   : Status_Code := Ok;
      Seen     : Picture_Vectors.Vector;
      Failures : Natural := 0;
      Told     : Diagnostic_List;
      Info     : Videolib.Metadata.Media_Info;
      Kind     : Container_Kind := Unknown_Container;
      Codec    : Codec_Id := Other_Video;
      Live     : Byte_Count := 0;
   end record;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("Windows Media: ASF, VC-1"));

   function Load (File_Path : String) return Byte_Array is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (File_Path)));
      Last   : Byte_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      Ada.Streams.Stream_IO.Read (File, Result, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result (1 .. Last);
   end Load;

   function Seen (F : Frames.Frame) return Picture is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Result  : Picture;
      S       : Status_Code;

      procedure Add_Plane (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Row in 0 .. Layout.Height - 1 loop
            declare
               From : constant Byte_Offset := Data'First + Byte_Offset (Byte_Count (Row) * Layout.Stride);
            begin
               GNAT.MD5.Update (Context, Data (From .. From + Byte_Offset (Layout.Row_Bytes) - 1));
            end;
         end loop;
      end Add_Plane;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      Result.Digest := GNAT.MD5.Digest (Context);
      Videolib.Timestamps.Rescale
        (Frames.Info (F).PTS.Value, Frames.Info (F).Time_Base, Videolib.Timestamps.Nanoseconds, Result.Time, S);
      if S /= Ok or else not Frames.Info (F).PTS.Known then
         Result.Time := -1;
      end if;
      return Result;
   end Seen;

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

   function Play
     (Data    : Byte_Array;
      Workers : Positive := 1;
      Bounds  : Videolib.Limits.Limit_Set := Defaults) return Outcome
   is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Result : Outcome;
      Peak   : Byte_Count;

      procedure Take is
         F : Frames.Frame;
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Result.Seen.Append (Seen (F));
         end loop;
      end Take;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, Result.Opened);
      Result.Status := Result.Opened;
      if Result.Opened = Ok then
         Result.Info := Readers.Inspect (R);
         Result.Kind := Readers.Container (R);
         Result.Codec := Video_Track (R).Codec;
         Decoders.Configure (D, Video_Track (R), Result.Kind, Bounds, Result.Status, Workers => Workers);
         while Result.Status = Ok loop
            Readers.Next_Packet (R, P, Result.Status);
            exit when Result.Status /= Ok;
            Decoders.Submit (D, P, S);
            Result.Failures := Result.Failures + Boolean'Pos (S in Damage_Status | Over_Limit);
            Take;
            if Decoders."=" (Decoders.State (D), Decoders.Failed) then
               Decoders.Reset (D, S);
               Check_Status (S, Ok, "reset after a damaged picture");
            end if;
         end loop;
         if Result.Status = End_Of_Stream then
            Decoders.Drain (D, S);
            Take;
         end if;
         Decoders.Close (D);
         Decoders.Accounting (D, Result.Live, Peak);
      end if;
      Result.Told := Readers.Diagnostics (R);
      Readers.Close (R);
      return Result;
   end Play;

   function Packets_Of (Data : Byte_Array; Track : out Videolib.Tracks.Track_Info) return Data_Vectors.Vector is
      R      : Readers.Reader;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Result : Data_Vectors.Vector;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "the source opens");
      if S = Ok then
         Track := Video_Track (R);
      end if;
      while S = Ok loop
         Readers.Next_Packet (R, P, S);
         if S = Ok then
            Result.Append (Videolib.Packets.Payload (P));
         end if;
      end loop;
      return Result;
   end Packets_Of;

   function Setup_Of (Track : Videolib.Tracks.Track_Info) return Byte_Array is
      Result : Byte_Array (1 .. Byte_Offset (Track.Codec_Private.Length));
   begin
      for K in Result'Range loop
         Result (K) := Track.Codec_Private.Element (Natural (K) - 1);
      end loop;
      return Result;
   end Setup_Of;

   ------------------------------------------------------------------------------------------------------------
   --  ASF files

   --  The pictures of a file of FFmpeg's, 12 of 128x96, 40 ms each, a key picture every 6.
   Source_Path : constant String := "fixtures/coded/wmv1.wmv";

   --  The WAVEFORMATEX of 8-bit sound with 8000 samples a second.
   function Sound_Format return Videolib_Fixtures.Byte_Vectors.Vector is
      B : Videolib_Fixtures.Builder;
   begin
      B.U16_LE (1);
      B.U16_LE (1);
      B.U32_LE (8_000);
      B.U32_LE (8_000);
      B.U16_LE (1);
      B.U16_LE (8);
      B.U16_LE (0);
      return B.Data;
   end Sound_Format;

   --  Sound block N: 20 ms.
   function Block (N : Natural; Size : Positive := 160) return Byte_Array is
     [for K in 1 .. Byte_Offset (Size) => Byte ((Natural (K) * 7 + N * 31) mod 256)];

   --  Pictures and sound in the order of their times.
   function Objects_Of (Pictures : Data_Vectors.Vector; Sound : Boolean; Size : Positive := 160)
      return FA.Object_Vectors.Vector
   is
      Result : FA.Object_Vectors.Vector;
      Each   : constant Positive := Size / 8;
   begin
      for I in 1 .. Pictures.Last_Index loop
         Result.Append
           (FA.Media_Object'(Source => 1, Time => 40 * (I - 1), Key => I mod 6 = 1,
                             Data => Videolib_Fixtures.AVI.From (Pictures (I)).Data));
         for N in 0 .. 1_000 loop
            exit when Each * N >= 40 * I;
            if Sound and then Each * N >= 40 * (I - 1) then
               Result.Append
                 (FA.Media_Object'(Source => 2, Time => Each * N, Key => True,
                                   Data => Videolib_Fixtures.AVI.From (Block (N, Size)).Data));
            end if;
         end loop;
      end loop;
      return Result;
   end Objects_Of;

   Picture_Stream : constant FA.Stream := (Number => 1, others => <>);

   function Sound_Stream return FA.Stream is ((Number => 2, Kind => FA.Sound, Setup => Sound_Format, others => <>));

   --  Every packet of a file, both tracks: payload, time and key mark against what was written.
   procedure Check_Packets
     (Data : Byte_Array; Objects : FA.Object_Vectors.Vector; Label : String; Shift : Natural := 0)
   is
      R    : Readers.Reader;
      P    : Videolib.Packets.Packet;
      S    : Status_Code;
      Next : array (1 .. 2) of Natural := [others => 0];

      --  Go to the next object of a stream.
      procedure Advance (Source : Positive) is
      begin
         loop
            Next (Source) := Next (Source) + 1;
            exit when Next (Source) > Objects.Last_Index or else Objects (Next (Source)).Source = Source;
         end loop;
      end Advance;
   begin
      Readers.Open_Memory (R, Data, (Readers.Default_Options with delta Include_Audio => True), Defaults, S);
      Check_Status (S, Ok, Label & ": open");
      loop
         exit when S /= Ok;
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         declare
            Info   : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
            Source : constant Positive := Positive (Info.Track);
         begin
            Advance (Source);
            if Next (Source) > Objects.Last_Index then
               Check (False, Label & ": more packets than objects");
               exit;
            end if;
            declare
               O : FA.Media_Object renames Objects (Next (Source));
            begin
               Check (Videolib.Packets.Payload (P) = Videolib_Fixtures.To_Array ((Data => O.Data)),
                      Label & ": payload of object" & Next (Source)'Image);
               Check (Info.DTS.Known and then Info.DTS.Value = Tick (O.Time + (if Source = 1 then Shift else 0)),
                      Label & ": time of object" & Next (Source)'Image & Info.DTS.Value'Image);
               Check (Info.Keyframe = O.Key, Label & ": key mark of object" & Next (Source)'Image);
            end;
         end;
      end loop;
      Check_Status (S, End_Of_Stream, Label & ": read to the end");
      for Source in Next'Range loop
         Advance (Source);
         Check (Next (Source) > Objects.Last_Index, Label & ": every object of stream" & Source'Image);
      end loop;
      Readers.Close (R);
   end Check_Packets;

   procedure Layouts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track    : Videolib.Tracks.Track_Info;
      Pictures : constant Data_Vectors.Vector := Packets_Of (Load (Source_Path), Track);
      Want     : constant Outcome := Play (Load (Source_Path));
      Objects  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True);
   begin
      Check (Want.Seen.Last_Index = 12, "the source has its pictures");
      for Layout in FA.Layout loop
         for Size in 1 .. 3 loop
            for Mark in Boolean loop
               declare
                  Room  : constant Positive := (case Size is when 1 => 256, when 2 => 1_400, when others => 16_000);
                  Label : constant String := Layout'Image & Room'Image & Mark'Image;
                  File  : constant Byte_Array :=
                    FA.Build ([Picture_Stream, Sound_Stream], Objects,
                              (Packets => Layout, Packet_Size => Room, Correction => Mark, Lengths => not Mark,
                               others  => <>));
                  Got   : constant Outcome := Play (File);
               begin
                  Check_Packets (File, Objects, Label);
                  Check (Got.Kind = ASF and then Got.Seen = Want.Seen and then Got.Live = 0,
                         Label & ": the pictures");
                  Check (Got.Told.Count = 0, Label & ": nothing to complain of");
               end;
            end loop;
         end loop;
      end loop;
      --  Sound spread over four of its packets.
      declare
         Spread : FA.Stream := Sound_Stream;
         Large  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True, Size => 1_280);
      begin
         Spread.Span := 4;
         Spread.Portion := 320;
         Spread.Piece := 80;
         Check_Packets (FA.Build ([Picture_Stream, Spread], Large), Large, "spread sound");
      end;
      --  A broadcast that was kept: no sizes, and its end is that of the file.
      Check_Packets (FA.Build ([Picture_Stream, Sound_Stream], Objects, (Live => True, others => <>)), Objects, "live");
      --  A stream that begins later than the file.
      declare
         Late : FA.Stream := Picture_Stream;
      begin
         Late.Offset := 500;
         Check_Packets (FA.Build ([Late, Sound_Stream], Objects), Objects, "time offset", Shift => 500);
      end;
   end Layouts;

   --  A title in Latin-1, as the writer takes it, and in UTF-8, as it is read.
   Film_Title : aliased constant String := "Bl" & Character'Val (16#E5#) & "b" & Character'Val (16#E6#) & "r";
   Read_Title : constant String :=
     "Bl" & Character'Val (16#C3#) & Character'Val (16#A5#) & "b" & Character'Val (16#C3#) & Character'Val (16#A6#)
     & "r";

   procedure Descriptions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track    : Videolib.Tracks.Track_Info;
      Pictures : constant Data_Vectors.Vector := Packets_Of (Load (Source_Path), Track);
      Objects  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True);
      Main     : FA.Stream := Picture_Stream;
      Small    : FA.Stream := Picture_Stream;
      Commands : constant FA.Stream := (Number => 9, Kind => FA.Command, others => <>);
   begin
      Main.Inside := True;
      Main.Frame_Time := 400_000;
      Main.Bit_Rate := 300_000;
      Main.Aspect_X := 12;
      Main.Aspect_Y := 11;
      Small.Number := 5;
      Small.Bit_Rate := 100_000;
      Small.Name := "tiny";
      declare
         Got : constant Outcome :=
           Play (FA.Build ([Main, Sound_Stream, Commands, Small], Objects,
                           (Title => Film_Title'Access, Marker => True, Strange => True, others => <>)));
         Found : Boolean;
         V     : Videolib.Tracks.Track_Info;
      begin
         Check_Status (Got.Opened, Ok, "open");
         Check (To_String (Got.Info.Brand) = "ASF" and then Got.Info.Seekable, "brand");
         Check (Got.Seen.Last_Index = 12, "pictures of the stream with the higher bit rate");
         Check (To_String (Got.Info.Title) = Read_Title, "title " & To_String (Got.Info.Title));
         Check (Natural (Got.Info.Chapters.Length) = 1 and then Got.Info.Chapters (1).Start.Value = 40 * Ms
                and then To_String (Got.Info.Chapters (1).Title) = Read_Title, "marker");
         Check (Got.Info.Duration.Known and then Got.Info.Duration.Value = 500 * Ms,
                "duration" & Got.Info.Duration.Value'Image);
         Check (Natural (Got.Info.Tracks.Length) = 4, "tracks" & Got.Info.Tracks.Length'Image);
         for K in 1 .. Got.Info.Tracks.Last_Index loop
            V := Got.Info.Tracks (K);
            case V.Container_Number is
               when 1 =>
                  Check (V.Codec = WMV1 and then V.Default and then To_String (V.Name) = "main"
                         and then To_String (V.Language) = "da", "the main picture's name and language");
                  Check (V.Video.Coded_Width = 128 and then V.Video.Coded_Height = 96, "size");
                  Check (V.Video.Rate_Known and then V.Video.Frame_Rate.Numerator = 25
                         and then V.Video.Frame_Rate.Denominator = 1, "rate");
                  Check (V.Video.Aspect_Known and then V.Video.Sample_Aspect.Numerator = 12
                         and then V.Video.Sample_Aspect.Denominator = 11, "shape of the pixels");
               when 2 =>
                  Check (V.Kind = Videolib.Tracks.Audio_Track and then V.Codec = PCM_Audio and then V.Default
                         and then V.Audio.Sample_Rate = 8_000 and then V.Audio.Channels = 1, "sound");
               when 9 =>
                  Check (V.Kind = Videolib.Tracks.Other_Track and then V.Support /= Ok, "commands");
               when others =>
                  Check (not V.Default and then To_String (V.Name) = "tiny", "the smaller picture");
            end case;
         end loop;
         V := Videolib.Metadata.Find_Track (Got.Info, 1, Found);
         Check (Found, "tracks are found by their numbers");
      end;
   end Descriptions;

   --  Seek to every picture, with every index and without.
   procedure Check_Seeks (Data : Byte_Array; Label : String; Most : Positive := Positive'Last) is
      Want   : constant Outcome := Play (Data);
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Videolib.Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
      Count  : constant Natural := Want.Seen.Last_Index;
   begin
      Check (Count > 0, Label & ": pictures");
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Label & ": open");
      if S /= Ok then
         return;
      end if;
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
      for Turn in 1 .. Positive'Min (2 * Count, Most) loop
         declare
            I : constant Positive := (if Turn <= Count then Count + 1 - Turn else 1 + 5 * Turn mod Count);
         begin
            Videolib.Seeking.Seek_Frame (N, R, D, Want.Seen (I).Time, Readers.Exact_At_Or_After, F, Result, S);
            Check_Status (S, Ok, Label & ": seek to picture" & I'Image);
            Check (S /= Ok or else Seen (F) = Want.Seen (I), Label & ": picture and time after a seek to" & I'Image);
         end;
      end loop;
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Seeks;

   procedure Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track    : Videolib.Tracks.Track_Info;
      Pictures : constant Data_Vectors.Vector := Packets_Of (Load (Source_Path), Track);
      Objects  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True);
   begin
      for Layout in FA.Layout loop
         for Index in FA.Index_Kind loop
            for Live in Boolean loop
               Check_Seeks
                 (FA.Build ([Picture_Stream, Sound_Stream], Objects,
                            (Packets => Layout, Packet_Size => 700, Index => Index, Live => Live, others => <>)),
                  Layout'Image & Index'Image & Live'Image);
            end loop;
         end loop;
      end loop;
   end Seeks;

   procedure Protected_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track    : Videolib.Tracks.Track_Info;
      Pictures : constant Data_Vectors.Vector := Packets_Of (Load (Source_Path), Track);
      Objects  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True);
      Locked   : FA.Stream := Picture_Stream;
      Strange  : FA.Stream := Picture_Stream;

      procedure Check_Refused (Data : Byte_Array; Wanted : Status_Code; Label : String) is
         Got : constant Outcome := Play (Data);
      begin
         Check_Status (Got.Opened, Wanted, Label);
      end Check_Refused;
   begin
      for Lock in FA.Lock_Kind loop
         if Lock /= FA.Open then
            declare
               File : constant Byte_Array :=
                 FA.Build ([Picture_Stream, Sound_Stream], Objects, (Lock => Lock, others => <>));
               Got  : constant Outcome := Play (File);
            begin
               Check_Status (Got.Opened, Protected_Content, Lock'Image);
               Check (Contains (Got.Told, Asf_Protected), Lock'Image & ": the reason is told");
            end;
         end if;
      end loop;
      Locked.Locked := True;
      Check_Refused (FA.Build ([Locked, Sound_Stream], Objects), Protected_Content, "one protected stream");
      Strange.Tag := "XYZ1";
      Check_Refused (FA.Build ([Strange, Sound_Stream], Objects), Unsupported_Codec, "an unknown format");
      Strange.Tag := "MSS2";
      Check_Refused (FA.Build ([Strange, Sound_Stream], Objects), Unsupported_Codec, "Windows Media Screen");
      Check (Play (FA.Build ([1 => Sound_Stream], Objects_Of (Data_Vectors.Empty_Vector, False))).Opened /= Ok,
             "sound alone");
   end Protected_Files;

   procedure ASF_Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track    : Videolib.Tracks.Track_Info;
      Pictures : constant Data_Vectors.Vector := Packets_Of (Load (Source_Path), Track);
      Objects  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True);
      Room     : constant := 400;
      File     : constant Byte_Array :=
        FA.Build ([Picture_Stream, Sound_Stream], Objects,
                  (Packet_Size => Room, Index => FA.Simple, Title => Film_Title'Access, Marker => True, others => <>));
      Want     : constant Outcome := Play (File);
      First    : constant Byte_Offset := File'First + Byte_Offset (FA.First_Packet (File));
      Hurt     : Natural := 0;
      Refused  : Natural := 0;

      procedure Check_Bounded (Got : Outcome; Label : String) is
      begin
         Check (Got.Live = 0, Label & ": memory left");
         Check (Got.Opened in Ok | Malformed | Truncated | Over_Limit | Unsupported_Codec | Unknown_Format
                              | Unsupported_Feature | Unsupported_Profile | Protected_Content | End_Of_Stream,
                Label & ": opened with " & Status_Image (Got.Opened));
         Hurt := Hurt + Boolean'Pos (Got.Seen /= Want.Seen);
         Refused := Refused + Boolean'Pos (Got.Opened /= Ok);
      end Check_Bounded;
   begin
      Check (Want.Seen.Last_Index = 12, "the whole file");
      --  A packet is missing: the picture in it is lost, and the ones after the next key picture are whole.
      declare
         Got : constant Outcome := Play (File (File'First .. First + Room - 1) & File (First + 2 * Room .. File'Last));
      begin
         Check (Got.Opened = Ok and then Got.Live = 0 and then Contains (Got.Told, Asf_Bad_Packet), "a missing packet");
         Check (not Got.Seen.Is_Empty
                and then Got.Seen.Last_Element.Digest = Want.Seen.Last_Element.Digest, "the last picture is whole");
      end;
      --  A packet of nonsense.
      declare
         Changed : Byte_Array := File;
         Got     : Outcome;
      begin
         Changed (First + Room .. First + 2 * Room - 1) := [others => 16#FF#];
         Got := Play (Changed);
         Check (Got.Opened = Ok and then Contains (Got.Told, Asf_Bad_Packet)
                and then Got.Seen.Last_Element.Digest = Want.Seen.Last_Element.Digest, "a damaged packet");
      end;
      --  A file that ends early, within a packet and within its header.
      declare
         Got : constant Outcome := Play (File (File'First .. First + 5 * Room + 100));
      begin
         Check (Got.Opened = Ok and then Got.Live = 0 and then Contains (Got.Told, Asf_Truncated), "a file cut short");
      end;
      for K in 1 .. 24 loop
         Check_Bounded (Play (File (File'First .. File'First + (First - File'First) * Byte_Offset (K) / 25)),
                        "header cut" & K'Image);
      end loop;
      --  Changed bytes: every one of the header, then some of the packets.
      for Place in File'First .. First - 1 loop
         declare
            Changed : Byte_Array := File;
         begin
            Changed (Place) := Changed (Place) xor Byte (1 + Natural (Place) * 37 mod 255);
            Check_Bounded (Play (Changed), "byte" & Place'Image);
         end;
      end loop;
      Check (Refused > 40 and then Hurt >= Refused, "damage to the header is noticed" & Refused'Image & Hurt'Image);
      Hurt := 0;
      for K in 1 .. 300 loop
         declare
            Changed : Byte_Array := File;
            Place   : constant Byte_Offset := First + Byte_Offset (K * 7_919) mod (File'Last - First + 1);
         begin
            Changed (Place) := Changed (Place) xor Byte (1 + K * 37 mod 255);
            Check_Bounded (Play (Changed), "packet byte" & Place'Image);
         end;
      end loop;
      Check (Hurt > 50, "damage to the packets is seen" & Hurt'Image);
   end ASF_Damage;

   procedure ASF_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track    : Videolib.Tracks.Track_Info;
      Pictures : constant Data_Vectors.Vector := Packets_Of (Load (Source_Path), Track);
      Objects  : constant FA.Object_Vectors.Vector := Objects_Of (Pictures, Sound => True);
      File     : constant Byte_Array := FA.Build ([Picture_Stream, Sound_Stream], Objects);

      procedure Check_Limited (Bounds : Videolib.Limits.Limit_Set; Label : String) is
         Got : constant Outcome := Play (File, Bounds => Bounds);
      begin
         Check (Got.Opened = Over_Limit or else Got.Status = Over_Limit or else Got.Failures > 0,
                Label & ": " & Status_Image (Got.Opened) & " " & Status_Image (Got.Status));
         Check (Got.Live = 0, Label & ": memory left");
      end Check_Limited;
   begin
      Check_Limited ((Defaults with delta Max_Tracks => 1), "tracks");
      Check_Limited ((Defaults with delta Max_Packet_Bytes => 300), "packet");
      Check_Limited ((Defaults with delta Max_Session_Memory => 10_000), "memory");
      Check_Limited ((Defaults with delta Max_Frame_Pixels => 10_000), "pixels");
   end ASF_Limits;

   ------------------------------------------------------------------------------------------------------------
   --  VC-1 and Windows Media Video in the containers that are claimed

   function External_Path (Name : String) return String is
     ("fixtures/external/" & Videolib_Fixtures.External.Windows_Directory & "/" & Name);

   type Kind_List is array (Positive range <>) of Container_Kind;

   --  The packets of a file in another container; MPEG streams have none but the packets.
   function Wrapped
     (Packets : Data_Vectors.Vector;
      Track   : Videolib.Tracks.Track_Info;
      Tag     : String;
      Kind    : Container_Kind;
      Timed   : Positive := Positive'Last;
      Step    : Positive := 3_600) return Byte_Array
   is
      use Videolib_Fixtures;
      Setup  : constant Byte_Array := Setup_Of (Track);
      Width  : constant Positive := Track.Video.Coded_Width;
      Height : constant Positive := Track.Video.Coded_Height;
   begin
      case Kind is
         when AVI =>
            declare
               Chunks : Videolib_Fixtures.AVI.Chunk_Vectors.Vector;
            begin
               for I in 1 .. Packets.Last_Index loop
                  Chunks.Append
                    (Videolib_Fixtures.AVI.Chunk'
                       (Stream => 0, Data => Videolib_Fixtures.AVI.From (Packets (I)), Key => I = 1));
               end loop;
               return Videolib_Fixtures.AVI.Build_Bytes
                 ([1 => (Compression => Tag, Setup => Videolib_Fixtures.AVI.From (Setup).Data, Width => Width,
                         Height => Height, others => <>)], Chunks, (others => <>));
            end;
         when Matroska =>
            declare
               use Videolib_Fixtures.Matroska;
               Windows : Builder;
               Content : Builder := UInt (Timestamp_Id, 0);
            begin
               Windows.U32_LE (40 + Setup'Length);
               Windows.U32_LE (Interfaces.Unsigned_32 (Width));
               Windows.U32_LE (Interfaces.Unsigned_32 (Height));
               Windows.U16_LE (1);
               Windows.U16_LE (24);
               Windows.Text (Tag);
               Windows.Bytes (Byte_Array'(1 .. 20 => 0));
               Windows.Bytes (Setup);
               for I in 1 .. Packets.Last_Index loop
                  Content.Append (Simple (1, 40 * (I - 1), Videolib_Fixtures.AVI.From (Packets (I)), Key => I = 1));
               end loop;
               return To_Array
                 (Header ("matroska", Doc_Read => 2)
                  & Element
                      (Segment_Id,
                       Element (Info_Id, UInt (Scale_Id, 1_000_000))
                       & Element
                           (Tracks_Id,
                            Element (Track_Entry_Id,
                                     UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                     & Str (Codec_Id_Id, "V_MS/VFW/FOURCC") & Element (Codec_Private_Id, Windows)
                                     & Element (Video_Id,
                                                UInt (Pixel_Width_Id, Interfaces.Unsigned_64 (Width))
                                                & UInt (Pixel_Height_Id, Interfaces.Unsigned_64 (Height)))))
                       & Element (Cluster_Id, Content)));
            end;
         when ASF =>
            declare
               Stream  : FA.Stream := (Tag => Tag, Width => Width, Height => Height, others => <>);
               Objects : FA.Object_Vectors.Vector;
            begin
               Stream.Setup := Videolib_Fixtures.AVI.From (Setup).Data;
               for I in 1 .. Packets.Last_Index loop
                  Objects.Append
                    (FA.Media_Object'(Source => 1, Time => 40 * (I - 1), Key => I = 1,
                                      Data => Videolib_Fixtures.AVI.From (Packets (I)).Data));
               end loop;
               return FA.Build ([Stream], Objects);
            end;
         when MP4 =>
            declare
               package F4 renames Videolib_Fixtures.MP4;
               V      : F4.Track_Spec;
               M      : F4.Movie_Spec;
               Config : Builder;
            begin
               --  SMPTE RP 2025: the profile and level, then STRUCT_C, or six bytes and the headers.
               if Tag = "WMV3" then
                  Config.U8 (Natural (Setup (1)) / 64 * 16);
                  Config.Bytes (Setup (1 .. 4));
               else
                  Config.U8 (16#C0#);
                  Config.Bytes (Byte_Array'(1 .. 6 => 0));
                  Config.Bytes (Setup);
               end if;
               V.Sample_Entry := F4.Visual_Entry ("vc-1", Width, Height, Children => F4.Box ("dvc1", Config));
               for I in 1 .. Packets.Last_Index loop
                  V.Samples.Append
                    (F4.Sample'(Data => Videolib_Fixtures.AVI.From (Packets (I)), Duration => 40, Sync => I = 1,
                                others => <>));
               end loop;
               M.Tracks.Append (V);
               return To_Array (F4.Build (M).File);
            end;
         when MPEG_TS | MPEG_PS =>
            declare
               package FM renames Videolib_Fixtures.MPEG;
               Units : FM.Unit_Vectors.Vector;
               List  : constant FM.Stream_List :=
                 [1 => (Kind => 16#EA#, Stream_Id => 16#FD#, Extension => 16#55#, others => <>)];
            begin
               for I in 1 .. Packets.Last_Index loop
                  Units.Append
                    (FM.Unit'(Source => 1, Data => Videolib_Fixtures.AVI.From (Packets (I)).Data,
                              PTS => (if I <= Timed then FM.Ticks (I * Step) else FM.No_Time),
                              DTS => FM.No_Time));
               end loop;
               return (if Kind = MPEG_TS then FM.Transport (List, Units) else FM.Packs (List, Units));
            end;
         when others =>
            raise Program_Error;
      end case;
   end Wrapped;

   procedure Containers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (File_Path, Tag : String; Codec : Codec_Id; Kinds : Kind_List) is
      begin
         if not Ada.Directories.Exists (File_Path) then
            Check (False, "missing at " & File_Path & " (run fetch_vectors)");
            return;
         end if;
         declare
            Track   : Videolib.Tracks.Track_Info;
            Data    : constant Byte_Array := Load (File_Path);
            Packets : constant Data_Vectors.Vector := Packets_Of (Data, Track);
            Want    : constant Outcome := Play (Data);
         begin
            Check (Want.Codec = Codec and then not Want.Seen.Is_Empty and then Want.Failures = 0,
                   File_Path & ": the original decodes");
            for Kind of Kinds loop
               declare
                  Got   : constant Outcome := Play (Wrapped (Packets, Track, Tag, Kind));
                  Label : constant String := File_Path & " in " & Kind'Image;
               begin
                  Check_Status (Got.Opened, Ok, Label & ": open");
                  Check (Got.Kind = Kind and then Got.Codec = Codec, Label & ": container and codec");
                  Check (Videolib.Capabilities.Is_Supported (Kind, Codec), Label & ": claimed");
                  Check (Got.Seen.Last_Index = Want.Seen.Last_Index and then Got.Failures = 0,
                         Label & ":" & Got.Seen.Last_Index'Image & " pictures");
                  for I in 1 .. Natural'Min (Got.Seen.Last_Index, Want.Seen.Last_Index) loop
                     Check (Got.Seen (I).Digest = Want.Seen (I).Digest, Label & ": picture" & I'Image);
                     Check (I = 1 or else Got.Seen (I).Time > Got.Seen (I - 1).Time, Label & ": time" & I'Image);
                  end loop;
               end;
            end loop;
         end;
      end Check_File;
   begin
      Check_File ("fixtures/coded/wmv1.wmv", "WMV1", WMV1, [AVI, Matroska, ASF]);
      Check_File ("fixtures/coded/wmv2.wmv", "WMV2", WMV2, [AVI, Matroska, ASF]);
      Check_File ("fixtures/interop/avi_mjpeg_32x24.avi", "MJPG", MJPEG, [ASF]);
      if Build_Options.Patented then
         Check_File ("fixtures/interop/avi_avc_32x24.avi", "H264", AVC, [ASF]);
      end if;
      if not Build_Options.Patented then
         return;
      end if;
      Check_File (External_Path ("SA00040.vc1"), "WVC1", VC1, [AVI, Matroska, ASF, MP4, MPEG_TS, MPEG_PS]);
      Check_File (External_Path ("SA10143.vc1"), "WVC1", VC1, [AVI, Matroska, ASF, MP4, MPEG_TS, MPEG_PS]);
      Check_File (External_Path ("SMM0015.rcv"), "WMV3", VC1, [AVI, Matroska, ASF, MP4]);
      --  A stream that does not tell its rate, with times for the first two pictures only: 30 pictures a second.
      declare
         Track   : Videolib.Tracks.Track_Info;
         Packets : constant Data_Vectors.Vector := Packets_Of (Load (External_Path ("SA00040.vc1")), Track);
      begin
         for Kind in MPEG_TS .. MPEG_PS loop
            declare
               Got : constant Outcome := Play (Wrapped (Packets, Track, "WVC1", Kind, Timed => 2, Step => 3_000));
            begin
               Check (Got.Seen.Last_Index = 15, Kind'Image & ": every picture without its time");
               for I in 1 .. Got.Seen.Last_Index loop
                  Check (abs (Got.Seen (I).Time - Tick (I - 1) * 100 * Ms / 3) <= 20_000,
                         Kind'Image & ": time" & I'Image & " worked out:" & Got.Seen (I).Time'Image);
               end loop;
            end;
         end loop;
      end;
   end Containers;

   --  Changed and cut packets of every profile, alike on one worker and on several.
   procedure Damaged_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (File_Path, Tag : String; Most : Positive) is
      begin
         if not Ada.Directories.Exists (File_Path) then
            Check (False, "missing at " & File_Path & " (run fetch_vectors)");
            return;
         end if;
         declare
            Track  : Videolib.Tracks.Track_Info;
            Whole  : Data_Vectors.Vector := Packets_Of (Load (File_Path), Track);
            Want   : Outcome;
            Hurt   : Natural := 0;
            Failed : Natural := 0;
         begin
            while Whole.Last_Index > Most loop
               Whole.Delete_Last;
            end loop;
            Want := Play (Wrapped (Whole, Track, Tag, AVI));
            for Round in 1 .. 40 loop
               declare
                  Packets : Data_Vectors.Vector := Whole;
                  I       : constant Positive := 1 + Round * 7 mod Packets.Last_Index;
                  Data    : Byte_Array := Packets (I);
                  Room    : constant Byte_Offset := (if Round mod 2 = 0 then Data'Length
                                                     else Byte_Offset'Min (40, Data'Length));
                  Place   : constant Byte_Offset := Data'First + Byte_Offset (Round * 7_919) mod Room;
               begin
                  if Round mod 5 = 0 and then Place > Data'First then
                     Packets.Replace_Element (I, Data (Data'First .. Place - 1));
                  else
                     Data (Place) := Data (Place) xor Byte (1 + Round * 37 mod 255);
                     Packets.Replace_Element (I, Data);
                  end if;
                  declare
                     File     : constant Byte_Array := Wrapped (Packets, Track, Tag, AVI);
                     Serial   : constant Outcome := Play (File);
                     Parallel : constant Outcome := Play (File, Workers => 3);
                     Label    : constant String := File_Path & " round" & Round'Image;
                  begin
                     Check (Serial.Live = 0 and then Parallel.Live = 0, Label & ": memory left");
                     Check (Serial.Seen = Parallel.Seen and then Serial.Failures = Parallel.Failures,
                            Label & ": one worker and several agree");
                     Hurt := Hurt + Boolean'Pos (Serial.Seen /= Want.Seen);
                     Failed := Failed + Boolean'Pos (Serial.Failures > 0);
                  end;
               end;
            end loop;
            Check (Hurt > 20 and then Failed > 5,
                   File_Path & ": damage is seen" & Hurt'Image & " times and noticed" & Failed'Image & " times");
         end;
      end Check_File;
   begin
      Check_File ("fixtures/coded/wmv1.wmv", "WMV1", 12);
      Check_File ("fixtures/coded/wmv2.wmv", "WMV2", 12);
      if not Build_Options.Patented then
         return;
      end if;
      Check_File (External_Path ("SA00040.vc1"), "WVC1", 8);
      Check_File (External_Path ("SA10143.vc1"), "WVC1", 5);
      Check_File (External_Path ("SMM0015.rcv"), "WMV3", 5);
   end Damaged_Pictures;

   --  Heads of RCV files and of VC-1 streams, changed byte by byte.
   procedure Stream_Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (Name : String; Length : Byte_Offset; Head : Byte_Offset) is
         Refused : Natural := 0;
      begin
         if not Ada.Directories.Exists (External_Path (Name)) then
            Check (False, "missing: " & Name & " (run fetch_vectors)");
            return;
         end if;
         declare
            All_Data : constant Byte_Array := Load (External_Path (Name));
            Data     : constant Byte_Array := All_Data (1 .. Byte_Offset'Min (Length, All_Data'Last));
         begin
            for Place in 1 .. Head loop
               declare
                  Changed : Byte_Array := Data;
                  Got     : Outcome;
               begin
                  Changed (Place) := Changed (Place) xor Byte (1 + Natural (Place) * 37 mod 255);
                  Got := Play (Changed);
                  Check (Got.Live = 0, Name & ": memory left after damage at" & Place'Image);
                  Refused := Refused + Boolean'Pos (Got.Opened /= Ok);
               end;
            end loop;
            Check (Refused > 5, Name & ": damage to the head is noticed" & Refused'Image);
         end;
      end Check_File;
   begin
      Check_File ("SMM0015.rcv", 60_000, 48);
      Check_File ("SA00040.vc1", 8_000, 48);
   end Stream_Damage;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Layouts'Access, "M29-02 ASF: every layout of the packets, both tracks, times");
      Register_Routine (T, Descriptions'Access, "M29-02 ASF: what the header says of the file and its streams");
      Register_Routine (T, Seeks'Access, "M29-02 ASF: seeks with every index and without");
      Register_Routine (T, Protected_Files'Access, "M29-02 ASF: protected and undecodable files are refused");
      Register_Routine (T, Containers'Access, "M29-01, M29-02 VC-1 and WMV in every container that is claimed");
      Register_Routine (T, ASF_Damage'Access, "M29-03 ASF: damaged, missing and cut packets and headers");
      Register_Routine (T, ASF_Limits'Access, "M29-03 ASF: limits");
      Register_Routine (T, Damaged_Pictures'Access,
                        "M29-03 damaged WMV and VC-1 pictures, alike on every worker count");
      Register_Routine (T, Stream_Damage'Access, "M29-03 damaged heads of RCV files and VC-1 streams");
   end Register_Tests;

end Videolib.Testing.Test_Windows;

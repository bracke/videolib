with Ada.Containers.Vectors;
with Ada.Streams.Stream_IO;
with Interfaces;
with Audiolib;
with Audiolib.Buffers;
with Audiolib.Decoders;
with Audiolib.Diagnostics;
with Audiolib.Readers;
with Videolib.Audio;
with Videolib.Frames;
with Videolib.Internal.Audio_Lead;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.External;
with Videolib_Fixtures.JPEG;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.Matroska_Set;
with Videolib_Fixtures.MP4;
with Videolib_Fixtures.MP4.Fragments;

package body Videolib.Testing.Test_Unified_Audio is

   use Videolib.Testing.Support;
   use type Byte_Offset;
   use type Audiolib.Status_Code;
   use type Interfaces.Unsigned_64;
   use type Videolib.Playback.Execution_Mode;
   use type Videolib.Tracks.Track_Kind;

   package PB renames Videolib.Playback;
   package Readers renames Videolib.Readers;
   package External renames Videolib_Fixtures.External;
   package MKV renames Videolib_Fixtures.Matroska;
   package MP4 renames Videolib_Fixtures.MP4;
   subtype Builder is Videolib_Fixtures.Builder;

   Ms : constant := 1_000_000;

   Directory : constant String := "fixtures/external/" & External.USAC_Directory;

   overriding function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M32 Extended HE-AAC in containers"));

   --  The streams: every packet length, music and speech, band replication and stereo. Noise tells whether decoding
   --  that starts elsewhere has other random numbers.
   type Stream_Case is record
      Name   : External.Name_Access;
      Length : Positive;
      Speech : Boolean := False;
      Noise  : Boolean := False;
   end record;

   Streams : constant array (Positive range <>) of Stream_Case :=
     [(new String'("Fd_2_c0_WinNfSfb_0x0c"), 768, Noise => True, others => <>),
      (new String'("Fd_2_c1_TnsSfbCp_0x0c"), 1_024, others => <>),
      (new String'("Lpd_1_c0_Tcx_0x1b"), 768, Speech => True, Noise => True),
      (new String'("eSbr_1_c3_Pvc_0x03"), 2_048, Noise => True, others => <>),
      (new String'("eSbr_1_c4_Htq_0x03"), 4_096, Noise => True, others => <>),
      (new String'("Mps_2_c3_fr1_Sc1_Smg_0x03"), 2_048, Noise => True, others => <>)];

   procedure Published is
      Bad : constant String := External.Mismatches (Directory, External.USAC_Files);
   begin
      Check (Bad = "", "the Extended HE-AAC streams are fetched: " & Bad);
   end Published;

   ------------------------------------------------------------------------------------------------------------
   --  The packets of a published file

   function Load (Path : String) return Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      return Result : Byte_Array (1 .. Byte_Offset (Ada.Streams.Stream_IO.Size (File))) do
         declare
            Last : Byte_Offset;
         begin
            Ada.Streams.Stream_IO.Read (File, Result, Last);
            Ada.Streams.Stream_IO.Close (File);
            pragma Assert (Last = Result'Last);
         end;
      end return;
   end Load;

   type Piece is record
      First, Last : Byte_Offset;
   end record;
   package Piece_Vectors is new Ada.Containers.Vectors (Positive, Piece);

   function Word (Data : Byte_Array; Place : Byte_Offset) return Natural is
     (Natural (Data (Place)) * 2 ** 24 + Natural (Data (Place + 1)) * 2 ** 16 + Natural (Data (Place + 2)) * 2 ** 8
      + Natural (Data (Place + 3)));

   --  Where the payload of the first box of a kind starts: ISO's files have one track.
   function Payload (Data : Byte_Array; Kind : String) return Byte_Offset is
   begin
      for P in Data'First .. Data'Last - 4 loop
         if (for all K in 1 .. 4 => Natural (Data (P + Byte_Offset (K) - 1)) = Character'Pos (Kind (K))) then
            return P + 4;
         end if;
      end loop;
      Check (False, "no " & Kind);
      return Data'First;
   end Payload;

   --  A whole box of the kind.
   function Whole_Box (Data : Byte_Array; Kind : String) return Byte_Array is
      Start : constant Byte_Offset := Payload (Data, Kind) - 8;
   begin
      return Data (Start .. Start + Byte_Offset (Word (Data, Start)) - 1);
   end Whole_Box;

   function Packets_Of (Data : Byte_Array) return Piece_Vectors.Vector is
      Sizes   : constant Byte_Offset := Payload (Data, "stsz");
      Chunks  : constant Byte_Offset := Payload (Data, "stco");
      Spread  : constant Byte_Offset := Payload (Data, "stsc");
      Total   : constant Natural := Word (Data, Sizes + 8);
      Here    : Byte_Offset;
      Size    : Byte_Offset;
      Each    : Natural := 0;
   begin
      return Result : Piece_Vectors.Vector do
         for C in 1 .. Word (Data, Chunks + 4) loop
            for K in 0 .. Word (Data, Spread + 4) - 1 loop
               if Word (Data, Spread + 8 + 12 * Byte_Offset (K)) <= C then
                  Each := Word (Data, Spread + 12 + 12 * Byte_Offset (K));
               end if;
            end loop;
            Here := Data'First + Byte_Offset (Word (Data, Chunks + 8 + 4 * Byte_Offset (C - 1)));
            for K in 1 .. Each loop
               exit when Natural (Result.Length) = Total;
               Size := Byte_Offset
                 (if Word (Data, Sizes + 4) > 0 then Word (Data, Sizes + 4)
                  else Word (Data, Sizes + 12 + 4 * Byte_Offset (Result.Length)));
               Result.Append (Piece'(Here, Here + Size - 1));
               Here := Here + Size;
            end loop;
         end loop;
      end return;
   end Packets_Of;

   ------------------------------------------------------------------------------------------------------------
   --  Samples

   package Sample_Vectors is new Ada.Containers.Vectors (Natural, Long_Float);
   type Channel_Samples is array (1 .. 2) of Sample_Vectors.Vector;

   type Sound is record
      Samples  : Channel_Samples;
      Rate     : Positive := 1;
      Channels : Positive := 1;
   end record;

   function Total (Item : Sound) return Natural is (Natural (Item.Samples (1).Length));

   procedure Append (Item : in out Sound; From : Audiolib.Buffers.Buffer) is
   begin
      for C in 1 .. From.Channels loop
         for N in 0 .. From.Frames - 1 loop
            Item.Samples (Positive (C)).Append (From.Normalised_Sample (C, N));
         end loop;
      end loop;
   end Append;

   --  What the packets give without a container.
   function Decoded (Data : Byte_Array; Packets : Piece_Vectors.Vector) return Sound is
      Config : Audiolib.Decoders.Configuration;
      Diags  : Audiolib.Diagnostics.Diagnostic_List;
      Core   : Audiolib.Decoders.Decoder;
      Buffer : Audiolib.Buffers.Buffer;
      S      : Audiolib.Status_Code;
   begin
      return Result : Sound do
         Audiolib.Decoders.From_Container
           ("mp4a", Videolib.Internal.Audio_Lead.Specific_Configuration
                      (Data (Payload (Data, "esds") .. Data'Last)), 0, 0, 0, Config, Diags, S);
         Check (S = Audiolib.Ok, "the configuration is read: " & S'Image);
         Core.Configure (Config, S);
         Check (S = Audiolib.Ok, "the decoder is configured: " & S'Image);
         Result.Rate := Positive (Core.Description.Sample_Rate);
         Result.Channels := Positive (Core.Description.Channels);
         for P of Packets loop
            Core.Decode (Data (P.First .. P.Last), Buffer, S);
            Check (S = Audiolib.Ok, "a packet is decoded: " & S'Image);
            Append (Result, Buffer);
         end loop;
      end return;
   end Decoded;

   --  ISO's waveform.
   function Reference (Path : String) return Sound is
      Raw    : Audiolib.Readers.Reader;
      Buffer : Audiolib.Buffers.Buffer;
      S      : Audiolib.Status_Code;
   begin
      return Result : Sound do
         Raw.Open_File (Path, S);
         Check (S = Audiolib.Ok, Path & " opens: " & S'Image);
         loop
            Raw.Read (Buffer, 4_096, S);
            exit when S /= Audiolib.Ok;
            Append (Result, Buffer);
         end loop;
      end return;
   end Reference;

   ------------------------------------------------------------------------------------------------------------
   --  The containers

   type Wrapper is (In_MP4, In_QuickTime, In_Fragments, In_Matroska, In_Matroska_With_Cues);

   --  A picture every 100 ms, and a fragment or cluster every second.
   Picture  : constant := 100;
   Raw_Size : constant := 16;

   --  The packets as the second track of a file, beside pictures that last as long.
   function Wrapped
     (Data : Byte_Array; Packets : Piece_Vectors.Vector; Length : Positive; Want : Sound; Into : Wrapper)
      return Byte_Array
   is
      Setup : constant Byte_Array := Whole_Box (Data, "esds");
      Count : constant Natural := Natural (Packets.Length);

      --  When packet K, counted from 0, begins, in ms.
      function Time_Of (K : Natural) return Natural is
        (Natural ((Long_Long_Integer (K) * Long_Long_Integer (Length) * 1_000 + Long_Long_Integer (Want.Rate) / 2)
                  / Long_Long_Integer (Want.Rate)));

      Seconds : constant Positive := Time_Of (Count) / 1_000 + 1;

      function Content (K : Natural) return Builder is
        (MKV.From (Data (Packets (K + 1).First .. Packets (K + 1).Last)));

      function In_Boxes return Byte_Array is
         package Fragments renames MP4.Fragments;
         Still  : constant Byte_Array := Videolib_Fixtures.JPEG.Picture (Raw_Size, Raw_Size, 0);
         Movie  : MP4.Movie_Spec;
         Video  : MP4.Track_Spec;
         Audio  : MP4.Track_Spec;
         Spec   : Fragments.Fragmented_Spec;
         Next   : Natural := 0;
      begin
         Movie.Brand := (if Into = In_QuickTime then "qt  " else "isom");
         Video.Sample_Entry := MP4.Visual_Entry ("jpeg", Raw_Size, Raw_Size);
         Audio.Handler := "soun";
         Audio.Number := 2;
         Audio.Timescale := Want.Rate;
         Audio.Sample_Entry := MP4.Sound_Entry ("mp4a", Want.Channels, 16, Want.Rate, Children => MKV.From (Setup));
         if Into /= In_Fragments then
            for K in 1 .. Seconds * 1_000 / Picture loop
               Video.Samples.Append (MP4.Sample'(Data => MKV.From (Still), Duration => Picture, others => <>));
            end loop;
            for K in 0 .. Count - 1 loop
               Audio.Samples.Append (MP4.Sample'(Data => Content (K), Duration => Length, others => <>));
            end loop;
            --  A chunk of each every second, so that sound and pictures of one time lie together.
            Video.Chunks.Append (1_000 / Picture);
            for Second in 1 .. Seconds loop
               declare
                  Heard : Natural := 0;
               begin
                  while Next + Heard < Count and then Time_Of (Next + Heard) < Second * 1_000 loop
                     Heard := Heard + 1;
                  end loop;
                  if Heard > 0 then
                     Audio.Chunks.Append (Heard);
                     Next := Next + Heard;
                  end if;
               end;
            end loop;
         end if;
         Movie.Tracks.Append (Video);
         Movie.Tracks.Append (Audio);
         if Into /= In_Fragments then
            return Videolib_Fixtures.To_Array (MP4.Build (Movie).File);
         end if;
         Spec.Movie := Movie;
         Spec.Trexes.Append (Fragments.Trex_Spec'(Track => 1, others => <>));
         Spec.Trexes.Append (Fragments.Trex_Spec'(Track => 2, others => <>));
         for Second in 1 .. Seconds loop
            declare
               Part         : Fragments.Moof_Spec;
               Seen, Heard  : Fragments.Run_Spec;
            begin
               for K in 1 .. 1_000 / Picture loop
                  Seen.Samples.Append (MP4.Sample'(Data => MKV.From (Still), Duration => Picture, others => <>));
               end loop;
               while Next < Count and then Time_Of (Next) < Second * 1_000 loop
                  Heard.Samples.Append (MP4.Sample'(Data => Content (Next), Duration => Length, others => <>));
                  Next := Next + 1;
               end loop;
               Part.Trafs.Append
                 (Fragments.Traf_Spec'(Track => 1, Runs => Fragments.Run_Vectors.To_Vector (Seen, 1), others => <>));
               if not Heard.Samples.Is_Empty then
                  Part.Trafs.Append
                    (Fragments.Traf_Spec'
                       (Track => 2, Runs => Fragments.Run_Vectors.To_Vector (Heard, 1), others => <>));
               end if;
               Spec.Fragments.Append (Part);
            end;
         end loop;
         return Videolib_Fixtures.To_Array (Fragments.Build (Spec).File);
      end In_Boxes;

      function In_Clusters return Byte_Array is
         use MKV;
         use Videolib_Fixtures.Matroska_Set;
         type Builder_List is array (0 .. Seconds - 1) of Builder;
         Clusters : Builder_List;
         Head     : constant Builder :=
           Basic_Info
           & Element (Tracks_Id,
                      Element (Track_Entry_Id,
                               UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                               & Str (Codec_Id_Id, "V_UNCOMPRESSED")
                               & Element (Video_Id, UInt (Pixel_Width_Id, Raw_Width)
                                                    & UInt (Pixel_Height_Id, Raw_Height)
                                                    & Bin (Colour_Space_Id, [16#49#, 16#34#, 16#32#, 16#30#])))
                      & Element (Track_Entry_Id,
                                 UInt (Track_Number_Id, 2) & UInt (Track_UID_Id, 2) & UInt (Track_Type_Id, 2)
                                 & Str (Codec_Id_Id, "A_AAC")
                                 & Bin (Codec_Private_Id,
                                        Videolib.Internal.Audio_Lead.Specific_Configuration
                                          (Setup (Setup'First + 8 .. Setup'Last)))
                                 & Element (Audio_Id, Float_64 (Sampling_Id, Long_Float (Want.Rate))
                                                      & UInt (Channels_Id, Interfaces.Unsigned_64 (Want.Channels)))));

         function Cues (Base : Natural) return Builder is
            Points : Builder;
            Place  : Natural := Base;
         begin
            for C in Clusters'Range loop
               Points := Points
                 & Element (Cue_Point_Id,
                            UInt (Cue_Time_Id, Interfaces.Unsigned_64 (C) * 1_000, 4)
                            & Element (Cue_Positions_Id,
                                       UInt (Cue_Track_Id, 1)
                                       & UInt (Cue_Cluster_Id, Interfaces.Unsigned_64 (Place), 8)));
               Place := Place + Videolib_Fixtures.To_Array (Clusters (C))'Length;
            end loop;
            return Element (Cues_Id, Points);
         end Cues;

         Result : Builder := Head;
         Next   : Natural := 0;
      begin
         for C in Clusters'Range loop
            declare
               Blocks : Builder := UInt (Timestamp_Id, Interfaces.Unsigned_64 (C) * 1_000);
            begin
               for K in 0 .. 1_000 / Picture - 1 loop
                  Blocks := Blocks & Simple (1, K * Picture, Raw_Picture (0));
                  while Next < Count and then Time_Of (Next) < C * 1_000 + (K + 1) * Picture loop
                     Blocks := Blocks & Simple (2, Time_Of (Next) - C * 1_000, Content (Next));
                     Next := Next + 1;
                  end loop;
               end loop;
               Clusters (C) := Element (Cluster_Id, Blocks);
            end;
         end loop;
         if Into = In_Matroska_With_Cues then
            Result := Result & Cues (Videolib_Fixtures.To_Array (Head)'Length
                                     + Videolib_Fixtures.To_Array (Cues (0))'Length);
         end if;
         for C of Clusters loop
            Result := Result & C;
         end loop;
         return Videolib_Fixtures.To_Array (Wrap ("matroska", Result));
      end In_Clusters;
   begin
      return (if Into in In_Matroska | In_Matroska_With_Cues then In_Clusters else In_Boxes);
   end Wrapped;

   ------------------------------------------------------------------------------------------------------------
   --  M32-01

   --  Read the sound of a file from its start.
   function Played (Data : Byte_Array; Tag : String) return Sound is
      R      : Readers.Reader;
      D      : Videolib.Audio.Audio_Decoder;
      P      : Videolib.Packets.Packet;
      Buffer : Audiolib.Buffers.Buffer;
      Start  : Tick;
      S      : Status_Code;
      Ids    : Videolib.Tracks.Track_Id_Vectors.Vector;
   begin
      return Result : Sound do
         Readers.Open_Memory (R, Data, (Readers.Default_Options with delta Include_Audio => True),
                              Videolib.Limits.Default_Limits, S);
         Check_Status (S, Ok, Tag & ": open");
         for T of Readers.Inspect (R).Tracks loop
            if T.Kind = Videolib.Tracks.Audio_Track then
               Check (T.Codec = AAC and then T.Support = Ok, Tag & ": " & T.Codec'Image & " " & T.Support'Image);
               Ids.Append (T.Id);
               D.Configure (T, S);
               Check_Status (S, Ok, Tag & ": configure");
            end if;
         end loop;
         Readers.Select_Tracks (R, Ids, S);
         Check_Status (S, Ok, Tag & ": select");
         Result.Rate := Positive (D.Description.Sample_Rate);
         Result.Channels := Positive (D.Description.Channels);
         loop
            Readers.Next_Packet (R, P, S);
            exit when S /= Ok;
            D.Decode (P, Buffer, Start, S);
            Check_Status (S, Ok, Tag & ": decode");
            if Buffer.Frames > 0 then
               Check (abs (Start - Tick (Long_Long_Integer (Total (Result)) * 1_000_000_000
                                         / Long_Long_Integer (Result.Rate))) <= 1 * Ms,
                      Tag & ": the samples start at" & Start'Image);
               Append (Result, Buffer);
            end if;
         end loop;
         Check_Status (S, End_Of_Stream, Tag & ": read");
         Readers.Close (R);
      end return;
   end Played;

   procedure In_Containers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Published;
      for Item of Streams loop
         declare
            Data    : constant Byte_Array := Load (Directory & "/" & Item.Name.all & ".mp4");
            Packets : constant Piece_Vectors.Vector := Packets_Of (Data);
            Want    : constant Sound := Decoded (Data, Packets);
            Truth   : constant Sound := Reference (Directory & "/" & Item.Name.all & ".wav");
            --  The edit list leaves out what the encoder and decoder lag.
            Skip    : constant Natural := Word (Data, Payload (Data, "elst") + 12);
            Worst   : Long_Float := 0.0;
         begin
            Check (Total (Want) = Natural (Packets.Length) * Item.Length,
                   Item.Name.all & ": the length of its packets");
            Check (Total (Truth) > 0 and then Skip + Total (Truth) <= Total (Want), Item.Name.all & ": the reference");
            for C in 1 .. Want.Channels loop
               for N in 0 .. Total (Truth) - 1 loop
                  Worst := Long_Float'Max
                    (Worst, abs (Want.Samples (C) (Skip + N) - Truth.Samples (C) (N)));
               end loop;
            end loop;
            --  Of speech, whose filters feed back what they gave, ISO allows more (docs/CONFORMANCE.md).
            Check (Worst <= (if Item.Speech then 2.5E-2 else 2.0E-5),
                   Item.Name.all & " differs from ISO's waveform by" & Worst'Image);
            for Into in Wrapper loop
               declare
                  Tag : constant String := Item.Name.all & " " & Into'Image;
                  Got : constant Sound := Played (Wrapped (Data, Packets, Item.Length, Want, Into), Tag);
               begin
                  Check (Got.Rate = Want.Rate and then Got.Channels = Want.Channels, Tag & ": rate and channels");
                  Check (Total (Got) = Total (Want), Tag & ":" & Total (Got)'Image & " samples");
                  Check ((for all C in 1 .. Want.Channels => Sample_Vectors."=" (Got.Samples (C), Want.Samples (C))),
                         Tag & ": the samples of the stream");
               end;
            end loop;
         end;
      end loop;
   end In_Containers;

   ------------------------------------------------------------------------------------------------------------
   --  M32-03

   procedure Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure One (Item : Stream_Case; File : Byte_Array; Want : Sound; Into : Wrapper; Mode : PB.Execution_Mode)
      is
         S      : PB.Session;
         C      : aliased PB.Manual_Clock;
         F      : Videolib.Frames.Frame;
         Buffer : Audiolib.Buffers.Buffer;
         Start  : Tick := 0;
         G      : Generation_Number := 0;
         Status : Status_Code;
         Last   : constant Natural :=
           Natural (Long_Long_Integer (Total (Want)) * 1_000 / Long_Long_Integer (Want.Rate));
         Loud   : Long_Float := 0.0;
      begin
         PB.Open_Memory (S, File, Status, (PB.Default_Options with delta Mode => Mode, Audio => 2),
                         Time => C'Unchecked_Access);
         Check_Status (Status, Ok, Item.Name.all & " " & Into'Image & ": open");
         PB.Play (S, Status);
         for Goal in 1 .. 4 loop
            declare
               Tag   : constant String := Item.Name.all & " " & Into'Image & " " & Mode'Image & Goal'Image;
               Shown : Tick;
               Here  : Integer;

               --  How far the buffer is from the samples of the stream from First on.
               function Distance (First : Integer) return Long_Float is
                  Worst : Long_Float := 0.0;
               begin
                  if First < 0 or else First + Buffer.Frames > Total (Want) then
                     return Long_Float'Last;
                  end if;
                  for Ch in 1 .. Want.Channels loop
                     for N in 0 .. Buffer.Frames - 1 loop
                        Worst := Long_Float'Max
                          (Worst, abs (Buffer.Normalised_Sample (Audiolib.Channel_Index (Ch), N)
                                       - Want.Samples (Ch) (First + N)));
                        Loud := Long_Float'Max (Loud, abs Want.Samples (Ch) (First + N));
                     end loop;
                  end loop;
                  return Worst;
               end Distance;

               Best : Long_Float := Long_Float'Last;
            begin
               PB.Seek (S, Tick (Last * Goal / 5 + 40) * Ms, Readers.Exact_At_Or_After, F, Status);
               Check_Status (Status, Ok, Tag & ": seek");
               Shown := Videolib.Seeking.Frame_Time (F).Value;
               for Tries in 1 .. 2_000 loop
                  PB.Next_Audio_Samples (S, Buffer, Start, G, Status);
                  exit when Status /= Would_Block;
                  if Mode = PB.Asynchronous then
                     delay 0.001;
                  end if;
                  PB.Poll (S, F, Status);
                  C.Advance (Ms);
               end loop;
               Check_Status (Status, Ok, Tag & ": samples");
               Check (abs (Start - Shown) <= 12 * Ms,
                      Tag & ": the samples start at" & Start'Image & ", the frame at" & Shown'Image);
               Here := Integer ((Long_Long_Integer (Start) * Long_Long_Integer (Want.Rate) + 500_000_000)
                                / 1_000_000_000);
               Loud := 0.0;
               --  Matroska counts milliseconds.
               for Offset in -Want.Rate / 1_000 - 1 .. Want.Rate / 1_000 + 1 loop
                  Best := Long_Float'Min (Best, Distance (Here + Offset));
               end loop;
               Check (Buffer.Frames > 0
                      and then Best <= (if Item.Noise then 2.0 ** (-12) + 0.25 * Loud else 2.0 ** (-20)),
                      Tag & ": the samples differ from those at their time by" & Best'Image & " of" & Loud'Image);
            end;
         end loop;
         PB.Close (S);
      end One;
   begin
      Published;
      for Item of Streams loop
         declare
            Data    : constant Byte_Array := Load (Directory & "/" & Item.Name.all & ".mp4");
            Packets : constant Piece_Vectors.Vector := Packets_Of (Data);
            Want    : constant Sound := Decoded (Data, Packets);
         begin
            for Into in Wrapper loop
               declare
                  File : constant Byte_Array := Wrapped (Data, Packets, Item.Length, Want, Into);
               begin
                  for Mode in PB.Execution_Mode loop
                     One (Item, File, Want, Into, Mode);
                  end loop;
               end;
            end loop;
         end;
      end loop;
   end Seeks;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, In_Containers'Access,
                        "M32-01 Extended HE-AAC decodes in every container to ISO's reference waveforms");
      Register_Routine (T, Seeks'Access,
                        "M32-03 seeks in Extended HE-AAC start at packets decoding can start at");
   end Register_Tests;

end Videolib.Testing.Test_Unified_Audio;

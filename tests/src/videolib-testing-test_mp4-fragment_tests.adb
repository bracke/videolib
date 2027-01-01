with Videolib_Fixtures.MP4.Fragments;

--  M17: fragmented ISO BMFF files built from closed-form samples, and the fragmented conformance files.
separate (Videolib.Testing.Test_MP4)
package body Fragment_Tests is

   package FF renames Videolib_Fixtures.MP4.Fragments;

   use type Readers.Seek_Mode;

   function Video_Track (Entry_Box : Builder := F4.Visual_Entry ("jpeg", 16, 8)) return F4.Track_Spec is
      T : F4.Track_Spec;
   begin
      T.Handler := "vide";
      T.Sample_Entry := Entry_Box;
      T.Timescale := 1000;
      T.Number := 1;
      return T;
   end Video_Track;

   function Audio_Track return F4.Track_Spec is
      T : F4.Track_Spec;
   begin
      T.Handler := "soun";
      T.Sample_Entry := F4.Sound_Entry ("sowt", 2, 16, 48_000);
      T.Timescale := 48_000;
      T.Number := 2;
      return T;
   end Audio_Track;

   function Samples (First, Count, Size, Duration : Natural; Sync_Each : Positive := 1)
      return F4.Sample_Vectors.Vector
   is
      Result : F4.Sample_Vectors.Vector;
   begin
      for I in 0 .. Count - 1 loop
         Result.Append (Smp (Payload (First + I, Size), Duration,
                             Sync => I mod Sync_Each = 0));
      end loop;
      return Result;
   end Samples;

   function Run
     (Items : F4.Sample_Vectors.Vector; Durations, Sizes, Flags : Boolean := True; Offset : Boolean := True)
      return FF.Run_Spec is
     ((Samples => Items, Durations => Durations, Sizes => Sizes, Flags => Flags, Data_Offset => Offset,
       others => <>));

   function Runs (A : FF.Run_Spec) return FF.Run_Vectors.Vector is
      V : FF.Run_Vectors.Vector;
   begin
      V.Append (A);
      return V;
   end Runs;

   function Runs (A, B : FF.Run_Spec) return FF.Run_Vectors.Vector is
      V : FF.Run_Vectors.Vector := Runs (A);
   begin
      V.Append (B);
      return V;
   end Runs;

   function Fragment (A : FF.Traf_Spec) return FF.Moof_Spec is
      M : FF.Moof_Spec;
   begin
      M.Trafs.Append (A);
      return M;
   end Fragment;

   function Fragment (A, B : FF.Traf_Spec) return FF.Moof_Spec is
      M : FF.Moof_Spec := Fragment (A);
   begin
      M.Trafs.Append (B);
      return M;
   end Fragment;

   --  The M17-01 file: three movie fragments of a video and an audio track that use every inheritance rule.
   --  With Moov_Samples, both tracks also have sample-table samples (the movie box then follows them).
   function Inheritance_Spec (Moov_Samples : Boolean) return FF.Fragmented_Spec is
      Spec : FF.Fragmented_Spec;
      V    : F4.Track_Spec := Video_Track;
      A    : F4.Track_Spec := Audio_Track;
   begin
      if Moov_Samples then
         V.Samples := Samples (900, 3, 13, 40, Sync_Each => 2);
         A.Samples := Samples (950, 2, 6, 1024);
         A.Chunks := Pattern ("1");
      end if;
      Spec.Movie := Movie (Two (V, A), Moov_First => not Moov_Samples);
      Spec.Trexes.Append (FF.Trex_Spec'(Track => 1, Duration => 40, Size => 0, Sync => True, others => <>));
      Spec.Trexes.Append (FF.Trex_Spec'(Track => 2, Duration => 1024, Size => 0, Sync => True, others => <>));
      --  Fragment 1: video from the movie fragment with all per-sample fields, then a continuing run
      --  with trex durations and flags and first-sample-flags; audio after it by the implicit base with tfhd
      --  durations and sizes.
      declare
         R1 : F4.Sample_Vectors.Vector;
         R2 : F4.Sample_Vectors.Vector;
         A1 : F4.Sample_Vectors.Vector;
         Second : FF.Run_Spec;
      begin
         R1.Append (Smp (Payload (1, 20), 40, Sync => True));
         R1.Append (Smp (Payload (2, 15), 33, Sync => False));
         R1.Append (Smp (Payload (3, 17), 47, Sync => False));
         R2.Append (Smp (Payload (4, 11), 40, Sync => False));
         R2.Append (Smp (Payload (5, 12), 40, Sync => True));
         for I in 1 .. 4 loop
            A1.Append (Smp (Payload (100 + I, 7), 512));
         end loop;
         Second := Run (R2, Durations => False, Flags => False, Offset => False);
         Second.First_Flags := True;
         Spec.Fragments.Append
           (Fragment ((Track => 1, Base => FF.Base_Moof, Runs => Runs (Run (R1), Second), others => <>),
                      (Track => 2, Base => FF.Base_Implicit, Has_Duration => True, Duration => 512,
                       Has_Size => True, Size => 7,
                       Runs => Runs (Run (A1, Durations => False, Sizes => False, Flags => False, Offset => False)),
                       others => <>)));
      end;
      --  Fragment 2: video with an explicit base, tfhd default flags (non-sync), first-sample-flags, signed
      --  composition offsets (run version 1) and a 64-bit tfdt; audio continuing without tfdt.
      declare
         R1    : F4.Sample_Vectors.Vector;
         First : FF.Run_Spec;
      begin
         R1.Append (Smp (Payload (6, 30), 40, 0, Sync => True));
         R1.Append (Smp (Payload (7, 14), 40, 80, Sync => False));
         R1.Append (Smp (Payload (8, 9), 40, -40, Sync => False));
         R1.Append (Smp (Payload (9, 10), 40, -40, Sync => False));
         First := Run (R1, Durations => False, Flags => False);
         First.First_Flags := True;
         First.Compositions := True;
         First.Version := 1;
         Spec.Fragments.Append
           (Fragment ((Track => 1, Base => FF.Base_Explicit, Decode_Version => 1, Has_Flags => True, Sync => False,
                       Runs => Runs (First), others => <>),
                      (Track => 2, Base => FF.Base_Moof, Decode_Time => False,
                       Runs => Runs (Run (Samples (110, 3, 9, 1024))), others => <>)));
      end;
      --  Fragment 3: audio first with an explicit base and a gap in its decode time; video after it by the
      --  implicit base, with a sample description index, a gap and two runs.
      Spec.Fragments.Append
        (Fragment ((Track => 2, Base => FF.Base_Explicit, Decode_Gap => 1024,
                    Runs => Runs (Run (Samples (120, 2, 5, 1024))), others => <>),
                   (Track => 1, Base => FF.Base_Implicit, Decode_Gap => 80, Description => 1,
                    Runs => Runs (Run (Samples (20, 2, 8, 40, Sync_Each => 2)), Run (Samples (30, 1, 6, 40))),
                    others => <>)));
      return Spec;
   end Inheritance_Spec;

   --  Read every packet from a forward-only source.
   procedure Read_Forward
     (Data : Byte_Array; Got : out Got_Vectors.Vector; Info : out Videolib.Metadata.Media_Info;
      Opened, Final : out Status_Code)
   is
      A   : aliased Chunked_Adapter (Data'Length);
      Src : aliased Videolib.Sources.Source;
      R   : Readers.Reader;
      S   : Status_Code;
   begin
      Got.Clear;
      Final := Ok;
      A.Data := Data;
      A.Chunk := 11;
      Videolib.Sources.Open_Adapter (Src, A'Access, (others => <>), Defaults, S);
      Check_Status (S, Ok, "forward-only source");
      Readers.Testing.Accept_Any_Tracks (R);
      Readers.Open (R, Src, Readers.Default_Options, Defaults, Opened);
      Info := Readers.Inspect (R);
      Info.Diagnostics := Readers.Diagnostics (R);
      if Opened /= Ok then
         return;
      end if;
      Check (not Readers.Can_Seek (R), "forward-only is not seekable");
      Select_All (R);
      Drain_Packets (R, Got, Final);
      Info.Diagnostics := Readers.Diagnostics (R);
      Readers.Close (R);
   end Read_Forward;

   function Count_Of (Fix : F4.Fixture; Track : Positive) return Long_Long_Integer is
      N : Long_Long_Integer := 0;
   begin
      for P of Fix.Packets loop
         if P.Track = Track then
            N := N + 1;
         end if;
      end loop;
      return N;
   end Count_Of;

   --  AVC packets in decode order: decode times increase, sample indexes count from 0, some presentation time
   --  precedes an earlier packet's (reordering), and each payload is length-prefixed NAL units that fill it.
   --  With Strict, the units are IDR slices exactly in the sync samples; Reordering says whether reordering is
   --  expected.
   procedure Check_AVC_Packets (Video : Got_Vectors.Vector; Length_Size : Positive; Label : String;
                                Strict : Boolean := True; Reordering : Boolean := True) is
      Reordered : Boolean := False;
   begin
      Check (not Video.Is_Empty, Label & ": AVC packets delivered");
      for I in 1 .. Natural (Video.Length) loop
         declare
            G    : constant Videolib.Packets.Packet_Info := Video (I).Info;
            Data : constant Builder := Video (I).Data;
            At_B : Natural := 0;
            Last : constant Natural := Videolib_Fixtures.Length (Data);
            Good : Boolean := True;
         begin
            if I > 1 then
               Check (G.DTS.Value > Video (I - 1).Info.DTS.Value
                      and then G.Sample_Index = Video (I - 1).Info.Sample_Index + 1, Label & ": decode order at"
                      & I'Image);
               Reordered := Reordered or else G.PTS.Value < Video (I - 1).Info.PTS.Value;
            else
               Check (G.Sample_Index = 0, Label & ": first AVC sample");
            end if;
            while Good and then At_B < Last loop
               declare
                  Size : Natural := 0;
               begin
                  if At_B + Length_Size > Last then
                     Good := False;
                  else
                     for K in 0 .. Length_Size - 1 loop
                        Size := Size * 256 + Natural (Data.Data.Element (At_B + K));
                     end loop;
                     At_B := At_B + Length_Size;
                     if Size = 0 or else At_B + Size > Last then
                        Good := False;
                     else
                        declare
                           Header : constant Natural := Natural (Data.Data.Element (At_B));
                           Kind   : constant Natural := Header mod 32;
                        begin
                           Good := Header < 128 and then Kind in 1 .. 23
                             and then (not Strict or else (Kind = 5) = G.Keyframe);
                        end;
                        At_B := At_B + Size;
                     end if;
                  end if;
               end;
            end loop;
            if not Good then
               Check (False, Label & ": AVC sample" & I'Image & " is not length-prefixed NAL units");
               return;
            end if;
         end;
      end loop;
      Check (Reordered = Reordering, Label & ": presentation order differs from decode order: " & Reordered'Image);
   end Check_AVC_Packets;

   ------------------------------------------------------------------------------------------------------------
   --  M17-01

   procedure Inheritance (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Moov_Samples in Boolean loop
         declare
            Fix    : constant F4.Fixture := FF.Build (Inheritance_Spec (Moov_Samples));
            Label  : constant String := (if Moov_Samples then "sample tables and fragments" else "fragments only");
            Got    : Got_Vectors.Vector;
            Info   : Videolib.Metadata.Media_Info;
            Opened, Final : Status_Code;
         begin
            Read_All (Fix.File.To_Array, Got, Info, Opened, Final);
            Check_Status (Opened, Ok, Label & ": open");
            Check_Status (Final, End_Of_Stream, Label & ": read to the end" & Last_Diagnostic (Info));
            Compare (Fix, Got, Label);
            Check (Natural (Info.Tracks.Length) = 2, Label & ": two tracks");
            for K in 1 .. Natural'Min (2, Natural (Info.Tracks.Length)) loop
               Check (Info.Tracks (K).Count_Known, Label & ": counts known from the fragments");
               Check_Equal (Long_Long_Integer (Info.Tracks (K).Packet_Count), Count_Of (Fix, K),
                            Label & ": packet count of track" & K'Image);
            end loop;
            Check (not Has (Info.Diagnostics, Diag.Mp4_Bad_Fragment), Label & ": no fragment diagnostics");
         end;
      end loop;
      --  A run whose sizes come from trex.
      declare
         Spec : FF.Fragmented_Spec;
      begin
         Spec.Movie := Movie (One (Video_Track));
         Spec.Trexes.Append (FF.Trex_Spec'(Track => 1, Duration => 25, Size => 6, Sync => False, others => <>));
         Spec.Fragments.Append
           (Fragment ((Track => 1, Runs => Runs (Run (Samples (40, 5, 6, 25, Sync_Each => 9), Durations => False,
                                                   Sizes => False, Flags => False)), others => <>)));
         Spec.Fragments (1).Trafs (1).Runs (1).First_Flags := True;
         Spec.Fragments (1).Trafs (1).Runs (1).Samples (1).Sync := True;
         Expect_Fixture (FF.Build (Spec), "trex sizes, durations and flags");
      end;
      --  The fuzzing seed reads exactly too.
      Expect_Fixture (FF.Example, "the fragmented fuzzing seed");
   end Inheritance;

   ------------------------------------------------------------------------------------------------------------
   --  M17-02

   --  Open a modified file and read it: the open status, then the final read status and its diagnostic.
   procedure Expect_Read
     (Data : Byte_Array; Opened_Want, Final_Want : Status_Code; Code : Diag.Diagnostic_Code; Label : String;
      Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      Got    : Got_Vectors.Vector;
      Info   : Videolib.Metadata.Media_Info;
      Opened, Final : Status_Code;
   begin
      Read_All (Data, Got, Info, Opened, Final, Bounds);
      Check_Status (Opened, Opened_Want, Label & ": open" & Last_Diagnostic (Info));
      if Opened = Ok then
         Check_Status (Final, Final_Want, Label & ": read" & Last_Diagnostic (Info));
      end if;
      Check (Has (Info.Diagnostics, Code), Label & ": " & Code'Image & " reported" & Last_Diagnostic (Info));
   end Expect_Read;

   procedure Forward_And_Invalid (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Spec : constant FF.Fragmented_Spec := Inheritance_Spec (Moov_Samples => False);
      Fix  : constant F4.Fixture := FF.Build (Spec);
      File : constant Builder := Fix.File;

      function Patched (Path : String; Offset : Natural; Value : Interfaces.Unsigned_32) return Byte_Array is
         B : Builder := File;
      begin
         Put_32 (B, F4.Find (File, Path) + Offset, Value);
         return B.To_Array;
      end Patched;

      function Variant (Change : not null access procedure (S : in out FF.Fragmented_Spec)) return Byte_Array is
         S : FF.Fragmented_Spec := Spec;
      begin
         Change (S);
         return FF.Build (S).File.To_Array;
      end Variant;

      procedure Without_Audio_Defaults (S : in out FF.Fragmented_Spec) is
      begin
         S.Trexes.Delete (2);
      end Without_Audio_Defaults;

      procedure Empty_Duration (S : in out FF.Fragmented_Spec) is
      begin
         S.Fragments (2).Trafs (2).Empty := True;
      end Empty_Duration;

      procedure No_Description (S : in out FF.Fragmented_Spec) is
      begin
         S.Fragments (3).Trafs (2).Description := 3;
      end No_Description;

      procedure No_Header (S : in out FF.Fragmented_Spec) is
      begin
         S.Fragments (2).Without_Header := True;
      end No_Header;

      procedure Encrypted (S : in out FF.Fragmented_Spec) is
         C : Builder;
      begin
         C.U32_BE (0);
         S.Fragments (1).Trafs (1).Extra := F4.Full_Box ("senc", 0, 0, C);
      end Encrypted;

      procedure Sample_Groups (S : in out FF.Fragmented_Spec) is
         Group, Mapping : Builder;
      begin
         --  A sample group description and its mapping: they change no packet.
         Group.Text ("rap ");
         Group.U32_BE (1);
         Group.U32_BE (1);
         Group.U8 (16#80#);
         Mapping.Text ("rap ");
         Mapping.U32_BE (1);
         Mapping.U32_BE (2);
         Mapping.U32_BE (1);
         S.Fragments (1).Trafs (1).Extra := F4.Full_Box ("sgpd", 1, 0, Group);
         S.Fragments (1).Trafs (1).Extra.Append (F4.Full_Box ("sbgp", 0, 0, Mapping));
      end Sample_Groups;
   begin
      --  Forward-only sources deliver the same packets, fragment by fragment.
      declare
         Got    : Got_Vectors.Vector;
         Info   : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
      begin
         Read_Forward (File.To_Array, Got, Info, Opened, Final);
         Check_Status (Opened, Ok, "forward-only fragments: open");
         Check_Status (Final, End_Of_Stream, "forward-only fragments: read" & Last_Diagnostic (Info));
         Compare (Fix, Got, "forward-only fragments");
         Check (not Info.Tracks.Is_Empty and then not Info.Tracks (1).Count_Known,
                "forward-only fragments: counts unknown at open");
      end;
      --  Sample groups are inert.
      declare
         S : FF.Fragmented_Spec := Spec;
      begin
         Sample_Groups (S);
         Expect_Fixture (FF.Build (S), "sample groups");
      end;
      --  The movie box must precede the fragments, and fragments need a movie extends box and trex defaults.
      declare
         B    : Builder;
         Moov : constant Natural := F4.Find (File, "moov");
         Size : constant Natural := Get_32 (File, Moov);
      begin
         for I in 0 .. Videolib_Fixtures.Length (File) - 1 loop
            if I not in Moov .. Moov + Size - 1 then
               B.U8 (Natural (File.Data.Element (I)));
            end if;
         end loop;
         Expect_Read (B.To_Array, Malformed, Ok, Diag.Mp4_Bad_Fragment, "fragments without a movie box");
      end;
      Expect_Read (Variant (Without_Audio_Defaults'Access), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a track fragment without trex defaults");
      Expect_Read (Patched ("moof/traf/tfhd", 12, 9), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a track fragment of an unknown track");
      Expect_Read (Variant (No_Header'Access), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a movie fragment without its header");
      Expect_Read (Variant (Empty_Duration'Access), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "samples in a duration-is-empty track fragment");
      Expect_Read (Variant (No_Description'Access), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a sample description index beyond the descriptions");
      --  Media data association and overflow.
      Expect_Read (Patched ("moof/traf/trun", 16, 4), Ok, Malformed, Diag.Mp4_Sample_Outside_Mdat,
                   "a data offset outside the media data");
      Expect_Read (Patched ("moof/traf/trun", 16, 16#8000_0000#), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a negative data offset before the file");
      Expect_Read (Patched ("moof/traf/trun", 12, 16#00FF_FFFF#), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a sample count beyond the run box");
      Expect_Read (Patched ("moof#2/traf/tfdt", 12, 16#4000_0000#), Ok, Malformed, Diag.Mp4_Bad_Fragment,
                   "a 64-bit decode time beyond the timestamp range");
      Expect_Read (Patched ("moof#2/traf/tfhd", 16, 16#0001_0000#), Ok, Malformed, Diag.Mp4_Sample_Outside_Mdat,
                   "an explicit base beyond the media data");
      --  Protected samples and undefined flags are refused explicitly.
      declare
         Got    : Got_Vectors.Vector;
         Info   : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
      begin
         Read_All (Variant (Encrypted'Access), Got, Info, Opened, Final);
         Check_Status (Opened, Ok, "encrypted fragment samples: open");
         Check (Natural (Info.Tracks.Length) = 2 and then Info.Tracks (1).Support = Protected_Content
                and then Has (Info.Diagnostics, Diag.Mp4_Protected), "encrypted fragment samples: protected track");
         Check (Natural (Got.Length) = Natural (Count_Of (Fix, 2)) and then (for all G of Got => G.Info.Track = 2),
                "encrypted fragment samples: only the clear track is delivered");
      end;
      Expect_Read (Patched ("moof/traf/tfhd", 8, 16#0002_0004#), Ok, Unsupported_Feature, Diag.Mp4_Fragmented,
                   "undefined track fragment header flags");
      Expect_Read (Patched ("moof/traf/trun", 8, 16#0200_0F01#), Ok, Unsupported_Feature, Diag.Mp4_Fragmented,
                   "a track run of version 2");
      --  A sample description other than the first is reported as unsupported, the track not delivered.
      declare
         Two_Entries : Builder;
         S           : FF.Fragmented_Spec := Spec;
         Got         : Got_Vectors.Vector;
         Info        : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
      begin
         --  Only relative bases survive the insertion: drop the explicit ones.
         S.Fragments.Delete_Last;
         S.Fragments.Delete_Last;
         S.Fragments (1).Trafs (1).Description := 2;
         Two_Entries := Insert_Into (FF.Build (S).File, "moov/trak/mdia/minf/stbl/stsd",
                                     F4.Visual_Entry ("jpeg", 8, 8));
         Put_32 (Two_Entries, F4.Find (Two_Entries, "moov/trak/mdia/minf/stbl/stsd") + 12, 2);
         Read_All (Two_Entries.To_Array, Got, Info, Opened, Final);
         Check_Status (Opened, Ok, "a second sample description: open");
         Check (Natural (Info.Tracks.Length) = 2 and then Info.Tracks (1).Support = Unsupported_Feature
                and then Has (Info.Diagnostics, Diag.Mp4_Unsupported_Sample_Entry),
                "a second sample description: the track is unsupported" & Last_Diagnostic (Info));
         Check (not Got.Is_Empty and then (for all G of Got => G.Info.Track = 2),
                "a second sample description: only the other track is delivered");
      end;
      --  Limits.
      Expect_Read (File.To_Array, Over_Limit, Ok, Diag.Index_Limit, "fragment samples beyond Max_Index_Entries",
                   (Defaults with delta Max_Index_Entries => 8));
      declare
         Many : FF.Fragmented_Spec;
         Fix  : F4.Fixture;
      begin
         Many.Movie := Movie (One (Video_Track));
         Many.Trexes.Append (FF.Trex_Spec'(Track => 1, Duration => 1, Size => 1, Sync => True, others => <>));
         Many.Fragments.Append
           (Fragment ((Track => 1, Runs => Runs (Run (Samples (1, 3_000, 1, 1), Durations => False, Sizes => False,
                                                   Flags => False)), others => <>)));
         Fix := FF.Build (Many);
         Expect_Fixture (Fix, "3000 samples of trex defaults");
         Expect_Read (Fix.File.To_Array, Over_Limit, Ok, Diag.Work_Limit, "the fragment scan within the work budget",
                      (Defaults with delta Max_Work_Units => 1_000, Max_Probe_Read_Bytes => 1_000));
      end;
      --  Truncation inside the last media data box.
      declare
         Data   : constant Byte_Array := File.To_Array;
         Got    : Got_Vectors.Vector;
         Info   : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
      begin
         --  Seekable: the box sizes are checked against the file at open.
         Expect_Read (Data (Data'First .. Data'Last - 3), Malformed, Ok, Diag.Mp4_Box_Overflow,
                      "media data cut short");
         --  Forward-only: the packets before the cut, then Truncated.
         Read_Forward (Data (Data'First .. Data'Last - 3), Got, Info, Opened, Final);
         Check_Status (Opened, Ok, "forward-only, media data cut short: open");
         Check_Status (Final, Truncated, "forward-only, media data cut short" & Last_Diagnostic (Info));
         Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Fix.Packets.Length) - 1,
                      "forward-only, media data cut short: the packets before the cut");
      end;
      --  Forward-only sources cannot go back for fragment data before the movie fragment.
      declare
         Got    : Got_Vectors.Vector;
         Info   : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
         Back   : Builder := File;
      begin
         --  The explicit base of the second fragment's video points at the first fragment's media data.
         Back.Patch_U32_BE (F4.Find (File, "moof#2/traf/tfhd") + 16, 0);
         Back.Patch_U32_BE (F4.Find (File, "moof#2/traf/tfhd") + 20,
                            Interfaces.Unsigned_32 (F4.Find (File, "mdat#2") + 8));
         Read_Forward (Back.To_Array, Got, Info, Opened, Final);
         Check_Status (Opened, Ok, "forward-only, data before the fragment: open");
         Check_Status (Final, Unsupported_Feature, "forward-only, data before the fragment: refused");
         Check (Has (Info.Diagnostics, Diag.Mp4_Fragmented), "forward-only, data before the fragment: reported");
         --  A seekable source reads it (it is inside a media data box).
         Read_All (Back.To_Array, Got, Info, Opened, Final);
         Check_Status (Final, End_Of_Stream, "seekable, data before the fragment" & Last_Diagnostic (Info));
      end;
   end Forward_And_Invalid;

   ------------------------------------------------------------------------------------------------------------
   --  M17-03

   --  Six fragments of eight video samples in I P B B order (signed composition offsets), sync at each I, and
   --  an audio track; with Moov_Samples, eight more video samples and four audio samples in the sample tables.
   function Seek_Spec (Moov_Samples : Boolean; With_Index : Boolean; Index_Error : Natural := 0;
                       Entry_Box : Builder := F4.Visual_Entry ("jpeg", 16, 8); NAL : Boolean := False)
      return FF.Fragmented_Spec
   is
      Spec : FF.Fragmented_Spec;
      V    : F4.Track_Spec := Video_Track (Entry_Box);
      A    : F4.Track_Spec := Audio_Track;
      Offsets : constant array (0 .. 3) of Integer := [0, 80, -40, -40];

      --  A sample's payload: one or two length-prefixed NAL units (IDR or non-IDR slices) when NAL is set.
      function Data (Seed : Natural; Sync : Boolean) return Builder is
         B : Builder;
      begin
         if not NAL then
            return Payload (Seed, 10 + Seed mod 23);
         end if;
         for Unit in 1 .. 1 + Seed mod 2 loop
            declare
               Body_Bytes : constant Builder := Payload (Seed * 3 + Unit, 5 + (Seed + Unit) mod 11);
            begin
               B.U32_BE (Interfaces.Unsigned_32 (Videolib_Fixtures.Length (Body_Bytes) + 1));
               B.U8 ((if Sync then 16#65# else 16#41#));
               B.Append (Body_Bytes);
            end;
         end loop;
         return B;
      end Data;
   begin
      if Moov_Samples then
         for I in 0 .. 7 loop
            V.Samples.Append (Smp (Data (500 + I, I mod 4 = 0), 40, Sync => I mod 4 = 0));
         end loop;
         A.Samples := Samples (600, 4, 6, 1024);
         A.Chunks := Pattern ("2");
      end if;
      Spec.Movie := Movie (Two (V, A), Moov_First => not Moov_Samples);
      Spec.Trexes.Append (FF.Trex_Spec'(Track => 1, Duration => 40, Size => 0, Sync => False, others => <>));
      Spec.Trexes.Append (FF.Trex_Spec'(Track => 2, Duration => 1024, Size => 0, Sync => True, others => <>));
      Spec.Segment_Index := With_Index;
      Spec.Index_Error := Index_Error;
      for F in 1 .. 6 loop
         declare
            Video : F4.Sample_Vectors.Vector;
            Run_V : FF.Run_Spec;
         begin
            for I in 0 .. 7 loop
               Video.Append (Smp (Data (F * 10 + I, I mod 4 = 0), 40, Offsets (I mod 4), Sync => I mod 4 = 0));
            end loop;
            Run_V := Run (Video, Durations => False);
            Run_V.Compositions := True;
            Run_V.Version := 1;
            Spec.Fragments.Append
              (Fragment ((Track => 1, Runs => Runs (Run_V), others => <>),
                         (Track => 2, Base => FF.Base_Implicit,
                          Runs => Runs (Run (Samples (F * 10, 2, 7, 1024), Offset => False)), others => <>)));
         end;
      end loop;
      return Spec;
   end Seek_Spec;

   --  Seek with every mode to a range of targets and compare the packets that follow with the fixture's.
   procedure Check_Seeks (Fix : F4.Fixture; Label : String) is
      Data : constant Byte_Array := Fix.File.To_Array;
      Last_Video : Long_Long_Integer := 0;
   begin
      for P of Fix.Packets loop
         if P.Track = 1 then
            Last_Video := Long_Long_Integer'Max (Last_Video, P.PTS);
         end if;
      end loop;
      for Mode in Readers.Previous_Sync .. Readers.Next_Sync loop
         for Step in -1 .. Integer (Last_Video / 30) + 2 loop
            declare
               Target : constant Long_Long_Integer := Long_Long_Integer (Step) * 30 + 7;
               R      : Readers.Reader;
               S      : Status_Code;
               Result : Readers.Seek_Result;
               Got    : Got_Vectors.Vector;
               Best   : Natural := 0;
               At_T   : constant String := Label & " " & Mode'Image & " to" & Target'Image & " ms";
            begin
               --  The expected landing: the latest sync sample at or before the target, or the earliest at or after
               --  it; before every sync sample, a previous-sync seek lands on the first.
               for I in 1 .. Natural (Fix.Packets.Length) loop
                  declare
                     P : constant F4.Expected_Packet := Fix.Packets (I);
                  begin
                     if P.Track = 1 and then P.Key then
                        if Mode = Readers.Previous_Sync then
                           if P.PTS <= Target and then (Best = 0 or else P.PTS > Fix.Packets (Best).PTS) then
                              Best := I;
                           end if;
                        elsif P.PTS >= Target and then (Best = 0 or else P.PTS < Fix.Packets (Best).PTS) then
                           Best := I;
                        end if;
                     end if;
                  end;
               end loop;
               if Best = 0 and then Mode = Readers.Previous_Sync then
                  for I in 1 .. Natural (Fix.Packets.Length) loop
                     if Fix.Packets (I).Track = 1 and then Fix.Packets (I).Key
                       and then (Best = 0 or else Fix.Packets (I).PTS < Fix.Packets (Best).PTS)
                     then
                        Best := I;
                     end if;
                  end loop;
               end if;
               Readers.Testing.Accept_Any_Tracks (R);
               Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
               Select_All (R);
               Readers.Seek (R, 1, Tick (Target) * 1_000_000, Mode, Result, S);
               if Best = 0 then
                  Check_Status (S, End_Of_Stream, At_T & ": no sync sample");
               else
                  Check_Status (S, Ok, At_T & ": seek");
                  Check (Result.Sync_Time = TS.At_Tick (Tick (Fix.Packets (Best).PTS) * 1_000_000),
                         At_T & ": landing" & Result.Sync_Time.Value'Image & " want" & Fix.Packets (Best).PTS'Image);
                  Drain_Packets (R, Got, S);
                  Check_Status (S, End_Of_Stream, At_T & ": read after the seek");
                  declare
                     Want    : F4.Fixture;
                     Landing : constant Long_Long_Integer := Fix.Packets (Best).PTS;
                  begin
                     --  Video from the landing sample in decode order; audio from its first sample decoded at or
                     --  after the landing time.
                     for P of Fix.Packets loop
                        if (P.Track = 1 and then P.Index >= Fix.Packets (Best).Index)
                          or else (P.Track = 2 and then P.DTS * 1000 >= Landing * 48_000)
                        then
                           Want.Packets.Append (P);
                        end if;
                     end loop;
                     Compare (Want, Got, At_T);
                  end;
               end if;
               Readers.Close (R);
            end;
         end loop;
      end loop;
   end Check_Seeks;

   procedure Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Moov_Samples in Boolean loop
         declare
            Fix   : constant F4.Fixture := FF.Build (Seek_Spec (Moov_Samples, With_Index => True));
            Label : constant String := (if Moov_Samples then "tables and fragments" else "fragments");
            Info  : Videolib.Metadata.Media_Info;
            Opened : Status_Code;
         begin
            Info := Open_Info (Fix.File.To_Array, Opened);
            Check_Status (Opened, Ok, Label & ": open");
            Check (not Has (Info.Diagnostics, Diag.Mp4_Bad_Segment_Index), Label & ": the segment index verifies"
                   & Last_Diagnostic (Info));
            Expect_Fixture (Fix, Label);
            Check_Seeks (Fix, Label);
         end;
      end loop;
      --  A segment index that disagrees is reported and ignored: seeking still uses the fragments.
      declare
         Fix    : constant F4.Fixture := FF.Build (Seek_Spec (False, With_Index => True, Index_Error => 40));
         Opened : Status_Code;
         Info   : constant Videolib.Metadata.Media_Info := Open_Info (Fix.File.To_Array, Opened);
      begin
         Check (Opened = Ok and then Has (Info.Diagnostics, Diag.Mp4_Bad_Segment_Index),
                "a wrong segment index is reported");
         Check_Seeks (Fix, "wrong segment index");
      end;
      --  Forward-only sources cannot seek.
      declare
         Fix  : constant F4.Fixture := FF.Build (Seek_Spec (False, With_Index => False));
         Data : constant Byte_Array := Fix.File.To_Array;
         A    : aliased Chunked_Adapter (Data'Length);
         Src  : aliased Videolib.Sources.Source;
         R    : Readers.Reader;
         S    : Status_Code;
         Result : Readers.Seek_Result;
      begin
         A.Data := Data;
         Videolib.Sources.Open_Adapter (Src, A'Access, (others => <>), Defaults, S);
         Readers.Open (R, Src, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "forward-only seek: open");
         Readers.Seek (R, 1, 100_000_000, Readers.Previous_Sync, Result, S);
         Check_Status (S, Not_Seekable, "forward-only seek refused");
         Readers.Close (R);
      end;
      --  AVC across fragments: packets in decode order with their presentation times, not decoded here.
      for Moov_Samples in Boolean loop
         declare
            Fix   : constant F4.Fixture :=
              FF.Build (Seek_Spec (Moov_Samples, With_Index => False,
                                   Entry_Box => F4.Visual_Entry ("avc1", 16, 16,
                                                                 Children => F4.AVC_Configuration (4)),
                                   NAL => True));
            Label : constant String := "AVC " & (if Moov_Samples then "tables and fragments" else "fragments");
            Got   : Got_Vectors.Vector;
            Info  : Videolib.Metadata.Media_Info;
            Opened, Final : Status_Code;
            Video : Got_Vectors.Vector;
         begin
            Read_All (Fix.File.To_Array, Got, Info, Opened, Final);
            Check_Status (Final, End_Of_Stream, Label & ": read");
            Compare (Fix, Got, Label);
            Check (Info.Tracks (1).Codec = AVC
                   and then Info.Tracks (1).Support = (if Build_Options.Patented then Ok else Unsupported_Codec),
                   Label & ": AVC");
            for G of Got loop
               if G.Info.Track = 1 then
                  Video.Append (G);
               end if;
            end loop;
            Check_AVC_Packets (Video, 4, Label);
            Check_Seeks (Fix, Label);
         end;
      end loop;
   end Seeking;

   --  The fragmented conformance files: the AVC tracks' packets in decode order with the dumps' presentation
   --  times (compared exactly by Compare_Corpus), and seeks to each random-access point the tfra boxes list.
   procedure Conformance_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Landings : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for F of External.MP4_Media_Files loop
         declare
            Name : constant String := Base_Name (F.Name.all);
         begin
            if Is_Fragmented (Name) then
               declare
                  Data   : Bytes_Access := Load (Corpus & "/" & F.Name.all);
                  Got    : Got_Vectors.Vector;
                  Info   : Videolib.Metadata.Media_Info;
                  Opened, Final : Status_Code;
                  R      : Readers.Reader;
                  S      : Status_Code;
               begin
                  Read_All (Data.all, Got, Info, Opened, Final);
                  for Track of Info.Tracks loop
                     if Track.Kind = Videolib.Tracks.Video_Track and then Track.Support in Ok | Unsupported_Codec
                     then
                        declare
                           Video : Got_Vectors.Vector;
                        begin
                           for G of Got loop
                              if G.Info.Track = Track.Id then
                                 Video.Append (G);
                              end if;
                           end loop;
                           if Track.Codec = AVC then
                              Check_AVC_Packets (Video, 4, Name, Strict => False,
                                                 Reordering => Name = "21_segment");
                           end if;
                           --  Seek to every sync sample (at most 40 per track): the landing is that sample, and
                           --  the next packet of the track is it.
                           Readers.Testing.Accept_Any_Tracks (R);
                           Readers.Open_Memory (R, Data.all, Readers.Default_Options, Defaults, S);
                           Select_All (R);
                           declare
                              Syncs : Natural := 0;
                           begin
                              for G of Video loop
                                 exit when Syncs = 40;
                                 if G.Info.Keyframe then
                                    Syncs := Syncs + 1;
                                    declare
                                       Target, Want : Tick;
                                       Result       : Readers.Seek_Result;
                                       P            : Videolib.Packets.Packet;
                                       Seek_Status  : Status_Code;
                                       Read_Status  : Status_Code;
                                    begin
                                       TS.Rescale (G.Info.PTS.Value, Track.Time_Base, TS.Nanoseconds, Target, S,
                                                   TS.Toward_Positive);
                                       TS.Rescale (G.Info.PTS.Value, Track.Time_Base, TS.Nanoseconds, Want, S);
                                       Readers.Seek (R, Track.Id, Target, Readers.Previous_Sync, Result, Seek_Status);
                                       Check_Status (Seek_Status, Ok, Name & ": seek to a sync sample");
                                       Check (Result.Sync_Time = TS.At_Tick (Want), Name & ": landing on sample"
                                              & G.Info.Sample_Index'Image & Result.Sync_Time.Value'Image
                                              & Want'Image);
                                       loop
                                          Readers.Next_Packet (R, P, Read_Status);
                                          exit when Read_Status /= Ok
                                            or else Videolib.Packets.Info (P).Track = Track.Id;
                                       end loop;
                                       Check (Read_Status = Ok
                                              and then Videolib.Packets.Info (P).Sample_Index = G.Info.Sample_Index,
                                              Name & ": delivery resumes at the sync sample");
                                       Landings := Landings + 1;
                                    end;
                                 end if;
                              end loop;
                           end;
                           Readers.Close (R);
                        end;
                     end if;
                  end loop;
                  Free (Data);
               end;
            end if;
         end;
      end loop;
      Check (Landings > 0, "fragmented conformance seeks:" & Landings'Image);
   end Conformance_Seeks;

end Fragment_Tests;

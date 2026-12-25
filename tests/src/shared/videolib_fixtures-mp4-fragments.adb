package body Videolib_Fixtures.MP4.Fragments is

   function Sample_Flags (Sync : Boolean) return Interfaces.Unsigned_32 is
     (if Sync then 16#0200_0000# else 16#0101_0000#);

   function Word (B : Builder; P : Natural) return Natural is
     (Natural (B.Data.Element (P)) * 2 ** 24 + Natural (B.Data.Element (P + 1)) * 2 ** 16
      + Natural (B.Data.Element (P + 2)) * 2 ** 8 + Natural (B.Data.Element (P + 3)));

   function Build (Spec : Fragmented_Spec) return Fixture is
      Base_Fix : constant Fixture := MP4.Build (Spec.Movie);
      Result   : Fixture;
      Tracks   : constant Natural := Natural (Spec.Movie.Tracks.Length);

      --  Per track (by position in Movie.Tracks): the next decode time and the next sample index.
      type Long_Table is array (1 .. Tracks) of Long_Long_Integer;
      type Count_Table is array (1 .. Tracks) of Natural;
      Decode_End : Long_Table := [others => 0];
      Next_Index : Count_Table := [others => 0];

      function Position_Of (Number : Positive) return Positive is
      begin
         for I in 1 .. Tracks loop
            if Spec.Movie.Tracks (I).Number = Number then
               return I;
            end if;
         end loop;
         raise Constraint_Error with "fragment of an unknown track";
      end Position_Of;

      function Trex_Of (Number : Positive) return Trex_Spec is
      begin
         for T of Spec.Trexes loop
            if T.Track = Number then
               return T;
            end if;
         end loop;
         return (Track => Number, others => <>);
      end Trex_Of;

      --  The movie with the movie extends box appended to the movie box.
      function With_Extends return Builder is
         File   : constant Builder := Base_Fix.File;
         Moov   : constant Natural := Find (File, "moov");
         Size   : constant Natural := Word (File, Moov);
         Extend : Builder;
         Out_B  : Builder;
      begin
         for T of Spec.Trexes loop
            declare
               C : Builder;
            begin
               C.U32_BE (Interfaces.Unsigned_32 (T.Track));
               C.U32_BE (Interfaces.Unsigned_32 (T.Description));
               C.U32_BE (Interfaces.Unsigned_32 (T.Duration));
               C.U32_BE (Interfaces.Unsigned_32 (T.Size));
               C.U32_BE (Sample_Flags (T.Sync));
               Extend.Append (Full_Box ("trex", 0, 0, C));
            end;
         end loop;
         Extend := Box ("mvex", Extend);
         for I in 0 .. Moov - 1 loop
            Out_B.U8 (Natural (File.Data.Element (I)));
         end loop;
         Out_B.U32_BE (Interfaces.Unsigned_32 (Size + Length (Extend)));
         for I in Moov + 4 .. Moov + Size - 1 loop
            Out_B.U8 (Natural (File.Data.Element (I)));
         end loop;
         Out_B.Append (Extend);
         for I in Moov + Size .. Length (File) - 1 loop
            Out_B.U8 (Natural (File.Data.Element (I)));
         end loop;
         if Moov + Size < Length (File) then
            --  Boxes after the movie box move: only an empty media data box may follow it.
            pragma Assert (Spec.Movie.Moov_First and then
                             (for all T of Spec.Movie.Tracks => T.Samples.Is_Empty));
         end if;
         return Out_B;
      end With_Extends;

      --  One movie fragment at file offset Start with its media data box; Media_Start is where its data
      --  begins. Appends the expected packets when Record_Packets is set.
      procedure Fragment
        (M : Moof_Spec; Start : Natural; Media_Start : Natural; Bytes : out Builder; Media : out Builder;
         Record_Packets : Boolean)
      is
         Moof_Body : Builder;
         Position  : Natural := Media_Start;
         Prev_End  : Natural := Media_Start;
      begin
         if not M.Without_Header then
            declare
               C : Builder;
            begin
               C.U32_BE (1);
               Moof_Body.Append (Full_Box ("mfhd", 0, 0, C));
            end;
         end if;
         for Tn in 1 .. Natural (M.Trafs.Length) loop
            declare
               T     : constant Traf_Spec := M.Trafs (Tn);
               P     : constant Positive := Position_Of (T.Track);
               X     : constant Trex_Spec := Trex_Of (T.Track);
               Flags : Natural := 0;
               Head  : Builder;
               Traf  : Builder;
               Base  : Natural;
               Def_Duration : constant Natural := (if T.Has_Duration then T.Duration else X.Duration);
               Def_Size     : constant Natural := (if T.Has_Size then T.Size else X.Size);
               Def_Sync     : constant Boolean := (if T.Has_Flags then T.Sync else X.Sync);
               Time         : Long_Long_Integer := Decode_End (P) + Long_Long_Integer (T.Decode_Gap);
            begin
               case T.Base is
                  when Base_Explicit => Flags := 1;
                  when Base_Moof => Flags := 16#2_0000#;
                  when Base_Implicit => null;
               end case;
               if T.Description > 0 then
                  Flags := Flags + 2;
               end if;
               if T.Has_Duration then
                  Flags := Flags + 8;
               end if;
               if T.Has_Size then
                  Flags := Flags + 16;
               end if;
               if T.Has_Flags then
                  Flags := Flags + 32;
               end if;
               if T.Empty then
                  Flags := Flags + 16#1_0000#;
               end if;
               Base := (case T.Base is
                           when Base_Explicit => Position,
                           when Base_Moof => Start,
                           when Base_Implicit => (if Tn = 1 then Start else Prev_End));
               Head.U32_BE (Interfaces.Unsigned_32 (T.Track));
               if T.Base = Base_Explicit then
                  Head.U64_BE (Interfaces.Unsigned_64 (Base));
               end if;
               if T.Description > 0 then
                  Head.U32_BE (Interfaces.Unsigned_32 (T.Description));
               end if;
               if T.Has_Duration then
                  Head.U32_BE (Interfaces.Unsigned_32 (T.Duration));
               end if;
               if T.Has_Size then
                  Head.U32_BE (Interfaces.Unsigned_32 (T.Size));
               end if;
               if T.Has_Flags then
                  Head.U32_BE (Sample_Flags (T.Sync));
               end if;
               Traf.Append (Full_Box ("tfhd", 0, Flags, Head));
               if T.Decode_Time then
                  declare
                     C : Builder;
                  begin
                     if T.Decode_Version = 1 then
                        C.U64_BE (Interfaces.Unsigned_64 (Time));
                     else
                        C.U32_BE (Interfaces.Unsigned_32 (Time));
                     end if;
                     Traf.Append (Full_Box ("tfdt", T.Decode_Version, 0, C));
                  end;
               else
                  pragma Assert (T.Decode_Gap = 0);
               end if;
               for R in 1 .. Natural (T.Runs.Length) loop
                  declare
                     Run       : constant Run_Spec := T.Runs (R);
                     Run_Flags : Natural := 0;
                     C         : Builder;
                  begin
                     if Run.Data_Offset then
                        Run_Flags := Run_Flags + 1;
                     else
                        --  Without data_offset the run starts at the base (first run) or where the last ended.
                        pragma Assert (if R = 1 then Base = Position);
                     end if;
                     if Run.First_Flags then
                        Run_Flags := Run_Flags + 4;
                     end if;
                     if Run.Durations then
                        Run_Flags := Run_Flags + 16#100#;
                     end if;
                     if Run.Sizes then
                        Run_Flags := Run_Flags + 16#200#;
                     end if;
                     if Run.Flags then
                        Run_Flags := Run_Flags + 16#400#;
                     end if;
                     if Run.Compositions then
                        Run_Flags := Run_Flags + 16#800#;
                     end if;
                     C.U32_BE (Interfaces.Unsigned_32 (Run.Samples.Length));
                     if Run.Data_Offset then
                        C.U32_BE (Interfaces.Unsigned_32 (Position - Base));
                     end if;
                     if Run.First_Flags then
                        C.U32_BE (Sample_Flags (Run.Samples.First_Element.Sync));
                     end if;
                     for I in 1 .. Natural (Run.Samples.Length) loop
                        declare
                           S        : constant Sample := Run.Samples (I);
                           Size     : constant Natural := Length (S.Data);
                           Sync     : constant Boolean :=
                             (if Run.Flags then S.Sync elsif I = 1 and then Run.First_Flags then S.Sync
                              else Def_Sync);
                           Duration : constant Natural := (if Run.Durations then S.Duration else Def_Duration);
                           CTS      : constant Integer := (if Run.Compositions then S.Composition else 0);
                        begin
                           pragma Assert (Run.Sizes or else Size = Def_Size);
                           pragma Assert (Run.Durations or else S.Duration = Def_Duration);
                           pragma Assert (Run.Flags or else (I = 1 and then Run.First_Flags) or else S.Sync = Def_Sync);
                           pragma Assert (Run.Compositions or else S.Composition = 0);
                           if Run.Durations then
                              C.U32_BE (Interfaces.Unsigned_32 (Duration));
                           end if;
                           if Run.Sizes then
                              C.U32_BE (Interfaces.Unsigned_32 (Size));
                           end if;
                           if Run.Flags then
                              C.U32_BE (Sample_Flags (S.Sync));
                           end if;
                           if Run.Compositions then
                              if CTS < 0 then
                                 C.U32_BE (Interfaces.Unsigned_32 (2 ** 32 + Long_Long_Integer (CTS)));
                              else
                                 C.U32_BE (Interfaces.Unsigned_32 (CTS));
                              end if;
                           end if;
                           if Record_Packets then
                              Media.Append (S.Data);
                              Result.Packets.Append
                                (Expected_Packet'(Track => P, Offset => Position, Size => Size, DTS => Time,
                                                  PTS => Time + Long_Long_Integer (CTS), Duration => Duration,
                                                  Key => Sync, Index => Next_Index (P), Data => S.Data));
                              Next_Index (P) := Next_Index (P) + 1;
                              Time := Time + Long_Long_Integer (Duration);
                           end if;
                           Position := Position + Size;
                        end;
                     end loop;
                     Traf.Append (Full_Box ("trun", Run.Version, Run_Flags, C));
                  end;
               end loop;
               Traf.Append (T.Extra);
               Moof_Body.Append (Box ("traf", Traf));
               Prev_End := Position;
               if Record_Packets then
                  Decode_End (P) := Time;
               end if;
            end;
         end loop;
         Bytes := Box ("moof", Moof_Body);
      end Fragment;

      File : Builder := With_Extends;

      --  The sidx: one reference per fragment for the first track.
      Index_Bytes : constant Natural := (if Spec.Segment_Index then 32 + 12 * Natural (Spec.Fragments.Length) else 0);

      type Reference is record
         Size     : Natural := 0;
         Duration : Long_Long_Integer := 0;
         Earliest : Long_Long_Integer := Long_Long_Integer'Last;
         SAP      : Boolean := False;
         Seen     : Boolean := False;
      end record;

      package Reference_Vectors is new Ada.Containers.Vectors (Positive, Reference);

      References : Reference_Vectors.Vector;
      Tail       : Builder;
      Start      : Natural := Length (File) + Index_Bytes;
   begin
      for I in 1 .. Tracks loop
         for S of Spec.Movie.Tracks (I).Samples loop
            Decode_End (I) := Decode_End (I) + Long_Long_Integer (S.Duration);
            Next_Index (I) := Next_Index (I) + 1;
         end loop;
      end loop;
      Result.Packets := Base_Fix.Packets;
      for M of Spec.Fragments loop
         declare
            Trial, Bytes, Media : Builder;
            First_Packet        : constant Positive := Natural (Result.Packets.Length) + 1;
            Ref                 : Reference;
         begin
            --  First pass for the movie fragment's size, second with the real offsets.
            Fragment (M, Start, Start + 8, Trial, Media, False);
            Fragment (M, Start, Start + Length (Trial) + 8, Bytes, Media, True);
            pragma Assert (Length (Trial) = Length (Bytes));
            Tail.Append (Bytes);
            Tail.Append (Box ("mdat", Media));
            Ref.Size := Length (Bytes) + 8 + Length (Media);
            for K in First_Packet .. Natural (Result.Packets.Length) loop
               declare
                  E : constant Expected_Packet := Result.Packets (K);
               begin
                  if E.Track = 1 then
                     if not Ref.Seen then
                        Ref.SAP := E.Key;
                        Ref.Seen := True;
                     end if;
                     Ref.Duration := Ref.Duration + Long_Long_Integer (E.Duration);
                     Ref.Earliest := Long_Long_Integer'Min (Ref.Earliest, E.PTS);
                  end if;
               end;
            end loop;
            References.Append (Ref);
            Start := Start + Ref.Size;
         end;
      end loop;
      if Spec.Segment_Index then
         declare
            C : Builder;
         begin
            C.U32_BE (Interfaces.Unsigned_32 (Spec.Movie.Tracks (1).Number));
            C.U32_BE (Interfaces.Unsigned_32 (Spec.Movie.Tracks (1).Timescale));
            C.U32_BE (Interfaces.Unsigned_32
                        (References.First_Element.Earliest + Long_Long_Integer (Spec.Index_Error)));
            C.U32_BE (0);
            C.U16_BE (0);
            C.U16_BE (Natural (References.Length));
            for R of References loop
               C.U32_BE (Interfaces.Unsigned_32 (R.Size));
               C.U32_BE (Interfaces.Unsigned_32 (R.Duration));
               C.U32_BE ((if R.SAP then 16#9000_0000# else 0));
            end loop;
            File.Append (Full_Box ("sidx", 0, 0, C));
            pragma Assert (Length (File) + Length (Tail) = Start);
         end;
      end if;
      File.Append (Tail);
      Result.File := File;
      return Result;
   end Build;

   function Example return Fixture is
      Spec  : Fragmented_Spec;
      Video : Track_Spec;
      Sound : Track_Spec;

      function Seeded (First, Count, Size, Duration : Natural; Composition : Boolean := False)
         return Sample_Vectors.Vector
      is
         Result : Sample_Vectors.Vector;
         Offset : constant array (0 .. 3) of Integer := [0, 80, -40, -40];
      begin
         for I in 0 .. Count - 1 loop
            declare
               Data : Builder;
            begin
               for K in 0 .. Size + I mod 5 - 1 loop
                  Data.U8 ((First * 31 + I * 17 + K * 7) mod 256);
               end loop;
               Result.Append (Sample'(Data => Data, Duration => Duration,
                               Composition => (if Composition then Offset (I mod 4) else 0),
                               Sync => not Composition or else I mod 4 = 0));
            end;
         end loop;
         return Result;
      end Seeded;

      function Video_Run (First : Natural) return Run_Spec is
        ((Samples => Seeded (First, 8, 12, 40, Composition => True), Durations => False, Compositions => True,
          Version => 1, others => <>));

      function Sound_Run (First : Natural; Offset : Boolean) return Run_Spec is
        ((Samples => Seeded (First, 3, 6, 1024), Flags => False, Data_Offset => Offset, others => <>));
   begin
      Video.Handler := "vide";
      Video.Sample_Entry := Visual_Entry ("jpeg", 16, 8);
      Video.Number := 1;
      Sound.Handler := "soun";
      Sound.Sample_Entry := Sound_Entry ("sowt", 2, 16, 48_000);
      Sound.Timescale := 48_000;
      Sound.Number := 2;
      Spec.Movie.Tracks.Append (Video);
      Spec.Movie.Tracks.Append (Sound);
      Spec.Trexes.Append (Trex_Spec'(Track => 1, Duration => 40, Size => 0, Sync => False, others => <>));
      Spec.Trexes.Append (Trex_Spec'(Track => 2, Duration => 1024, Size => 0, Sync => True, others => <>));
      Spec.Segment_Index := True;
      for F in 1 .. 3 loop
         declare
            M : Moof_Spec;
         begin
            M.Trafs.Append (Traf_Spec'(Track => 1, Base => (case F is when 1 => Base_Moof, when 2 => Base_Explicit,
                                                  when others => Base_Implicit),
                             Decode_Version => F mod 2, Runs => Run_Vectors.To_Vector (Video_Run (F * 10), 1),
                             others => <>));
            M.Trafs.Append (Traf_Spec'(Track => 2, Base => Base_Implicit, Decode_Time => F /= 2,
                             Runs => Run_Vectors.To_Vector (Sound_Run (F * 10 + 5, F = 3), 1), others => <>));
            Spec.Fragments.Append (M);
         end;
      end loop;
      return Build (Spec);
   end Example;

end Videolib_Fixtures.MP4.Fragments;

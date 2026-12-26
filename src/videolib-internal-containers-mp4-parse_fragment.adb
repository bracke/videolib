--  Movie fragment parsing (ISO/IEC 14496-12 movie fragments: moof, mfhd, traf, tfhd, tfdt, trun).
--
--  Each track fragment's base data offset is the explicit base-data-offset, else the movie fragment box with
--  default-base-is-moof, else the movie fragment box for the first track fragment and the end of the data of
--  the previous track fragment for the others. A run starts at the base plus its data_offset, or, without one,
--  where the previous run of the track fragment ended (at the base for the first run). Sample durations, sizes
--  and flags come from the run, else the track fragment header, else the track's trex; the first-sample-flags
--  replace the flags of the run's first sample. A sample is a sync sample when sample_is_non_sync_sample (bit
--  16 of the sample flags) is clear. Decode time starts at tfdt, else where the track's previous fragment
--  ended.
separate (Videolib.Internal.Containers.MP4)
procedure Parse_Fragment
  (D      : in out MP4_Demuxer;
   Env    : in out Environment;
   K      : Positive;
   Load   : Boolean;
   Only   : Natural;
   Status : out Status_Code)
is
   F            : constant Fragment := D.Fragments (K);
   Moof         : Box;
   Have_Mfhd    : Boolean := False;
   First_Traf   : Boolean := True;
   Previous_End : Byte_Count := F.Start;
   Sum_Of       : array (1 .. Natural (D.Tracks.Length)) of Natural := [others => 0];

   --  Bytes charged per loaded sample and per summary.
   Sample_Bytes  : constant Byte_Count := 64;
   Summary_Bytes : constant Byte_Count := 128;

   type Bit_List is array (1 .. 4) of Natural_64;
   Header_Bits : constant Bit_List := [2, 8, 16, 32];
   Entry_Bits  : constant Bit_List := [16#100#, 16#200#, 16#400#, 16#800#];

   procedure Bad (Detail : String; Result : Status_Code := Malformed; Track : Track_Id := No_Track;
                  Code : Diagnostic_Code := Mp4_Bad_Fragment) is
   begin
      Add (Env.Diagnostics, Code, Detail => Detail, Offset => Long_Long_Integer (F.Start), Track => Track);
      Status := Result;
   end Bad;

   --  Whether Size bytes at Offset lie inside one media data box of the file.
   function In_Media (Offset : Byte_Count; Size : Natural_64) return Boolean is
     (for some M of D.Media =>
        Offset >= M.First and then Offset <= M.Past and then Size <= Natural_64 (M.Past - Offset));

   procedure Traf (B : Box; R : in out Status_Code) is
      Tfhd_Seen, Tfdt_Seen, Encrypted : Boolean := False;
      Tracks_Seen : Natural := 0;
      Flags       : Natural_64 := 0;
      Track_No    : Natural_64 := 0;
      Base        : Byte_Count := 0;
      Description : Natural_64 := 0;
      Def_Dur, Def_Size, Def_Flags : Natural_64 := 0;
      Has_Dur, Has_Size, Has_Flags : Boolean := False;
      Base_Time   : Natural_64 := 0;
      Runs        : Natural := 0;
      T           : Natural := 0;

      procedure Headers (C : Box; R2 : in out Status_Code) is
      begin
         if C.Kind = "tfhd" then
            Tracks_Seen := Tracks_Seen + 1;
            declare
               Head : Byte_Array (0 .. 7);
            begin
               Read_Body (Env, C, 8, Head, R2);
               if R2 /= Ok then
                  return;
               end if;
               Flags := BE (Head, 1, 3);
               Track_No := BE (Head, 4, 4);
               if Flags mod 16#1_0000# not in 0 .. 16#3F# or else (Flags / 4) mod 2 = 1
                 or else Flags / 16#4_0000# > 0
               then
                  --  Undefined bits may add fields: nothing after them can be located.
                  Bad ("track fragment header flags" & Natural_64'Image (Flags) & " outside the defined set",
                       Unsupported_Feature, Code => Mp4_Fragmented);
                  R2 := Unsupported_Feature;
                  return;
               end if;
               declare
                  Needed : Byte_Count := 8;
               begin
                  if Flags mod 2 = 1 then
                     Needed := Needed + 8;
                  end if;
                  for Bit of Header_Bits loop
                     if (Flags / Bit) mod 2 = 1 then
                        Needed := Needed + 4;
                     end if;
                  end loop;
                  declare
                     Data : Byte_Array (0 .. Byte_Offset (Needed) - 1);
                     At_F : Byte_Offset := 8;
                  begin
                     Read_Body (Env, C, Needed, Data, R2);
                     if R2 /= Ok then
                        return;
                     end if;
                     if Flags mod 2 = 1 then
                        if Data (At_F) >= 16#80# then
                           Bad ("base_data_offset out of range");
                           R2 := Malformed;
                           return;
                        end if;
                        Base := Byte_Count (BE (Data, At_F, 8));
                        At_F := At_F + 8;
                     end if;
                     if (Flags / 2) mod 2 = 1 then
                        Description := BE (Data, At_F, 4);
                        At_F := At_F + 4;
                     end if;
                     if (Flags / 8) mod 2 = 1 then
                        Def_Dur := BE (Data, At_F, 4);
                        Has_Dur := True;
                        At_F := At_F + 4;
                     end if;
                     if (Flags / 16) mod 2 = 1 then
                        Def_Size := BE (Data, At_F, 4);
                        Has_Size := True;
                        At_F := At_F + 4;
                     end if;
                     if (Flags / 32) mod 2 = 1 then
                        Def_Flags := BE (Data, At_F, 4);
                        Has_Flags := True;
                     end if;
                  end;
               end;
               Tfhd_Seen := True;
            end;
         elsif C.Kind = "tfdt" then
            if Tfdt_Seen then
               Bad ("two tfdt boxes in a track fragment");
               R2 := Malformed;
               return;
            end if;
            declare
               Head : Byte_Array (0 .. 11) := [others => 0];
            begin
               Read_Body (Env, C, 8, Head (0 .. 7), R2);
               if R2 /= Ok then
                  return;
               end if;
               if Head (0) = 1 then
                  Read_Body (Env, C, 12, Head, R2);
                  if R2 /= Ok then
                     return;
                  elsif Head (4) >= 16#80# then
                     Bad ("baseMediaDecodeTime out of range");
                     R2 := Malformed;
                     return;
                  end if;
                  Base_Time := BE (Head, 4, 8);
               else
                  Base_Time := BE (Head, 4, 4);
               end if;
               if Base_Time > Time_Limit then
                  Bad ("baseMediaDecodeTime out of range");
                  R2 := Malformed;
                  return;
               end if;
               Tfdt_Seen := True;
            end;
         elsif C.Kind = "trun" then
            Runs := Runs + 1;
         elsif C.Kind in "senc" | "saiz" | "saio" then
            Encrypted := True;
         end if;
      end Headers;

      Decode       : Tick := 0;
      Run_Position : Byte_Count := 0;
      First_Run    : Boolean := True;
      Keep         : Boolean := False;
      Count_It     : Boolean := False;

      procedure Run (C : Box; R2 : in out Status_Code) is
         S         : Track_State renames D.Tracks (T).all;
         Head      : Byte_Array (0 .. 15) := [others => 0];
         Version   : Natural;
         Run_Flags : Natural_64;
         Count     : Natural_64;
         Header    : Byte_Count := 8;
         Entry_Len : Byte_Count := 0;
         Data_Off  : Integer_64 := 0;
         First_F   : Natural_64 := 0;
         Position  : Byte_Count;
      begin
         if C.Kind /= "trun" then
            return;
         end if;
         Read_Body (Env, C, 8, Head (0 .. 7), R2);
         if R2 /= Ok then
            return;
         end if;
         Version := Natural (Head (0));
         Run_Flags := BE (Head, 1, 3);
         Count := BE (Head, 4, 4);
         if Version > 1 or else Run_Flags mod 16#100# not in 0 | 1 | 4 | 5 or else Run_Flags / 16#1000# > 0 then
            Bad ("track run version or flags outside the defined set", Unsupported_Feature, Track => S.Id,
                 Code => Mp4_Fragmented);
            R2 := Unsupported_Feature;
            return;
         end if;
         if Run_Flags mod 2 = 1 then
            Header := Header + 4;
         end if;
         if (Run_Flags / 4) mod 2 = 1 then
            Header := Header + 4;
         end if;
         for Bit of Entry_Bits loop
            if (Run_Flags / Bit) mod 2 = 1 then
               Entry_Len := Entry_Len + 4;
            end if;
         end loop;
         Read_Body (Env, C, Header, Head (0 .. Byte_Offset (Header) - 1), R2);
         if R2 /= Ok then
            return;
         end if;
         if Entry_Len > 0 and then Natural_64 ((Payload_Size (C) - Header) / Entry_Len) < Count then
            Bad ("trun entries beyond the box", Track => S.Id);
            R2 := Malformed;
            return;
         elsif Count > 0 and then (Flags / 16#1_0000#) mod 2 = 1 then
            Bad ("samples in a track fragment marked duration-is-empty", Track => S.Id);
            R2 := Malformed;
            return;
         elsif Count > Env.Bounds.Max_Index_Entries - Natural_64'Min (S.Index_End, Env.Bounds.Max_Index_Entries) then
            Add (Env.Diagnostics, Index_Limit, Detail => "fragment samples beyond Max_Index_Entries", Track => S.Id);
            R2 := Over_Limit;
            Status := Over_Limit;
            return;
         end if;
         declare
            At_H : Byte_Offset := 8;
         begin
            if Run_Flags mod 2 = 1 then
               Data_Off := Signed_32 (BE (Head, At_H, 4));
               At_H := At_H + 4;
            end if;
            if (Run_Flags / 4) mod 2 = 1 then
               First_F := BE (Head, At_H, 4);
            end if;
         end;
         if Run_Flags mod 2 = 1 then
            if Data_Off < 0 and then Byte_Count (-Data_Off) > Base then
               Bad ("data_offset before the start of the file", Track => S.Id);
               R2 := Malformed;
               return;
            elsif Data_Off > 0 and then Byte_Count (Data_Off) > D.File_End - Byte_Count'Min (Base, D.File_End) then
               Bad ("data_offset beyond the end of the file", Track => S.Id);
               R2 := Malformed;
               return;
            end if;
            Position := (if Data_Off < 0 then Base - Byte_Count (-Data_Off) else Base + Byte_Count (Data_Off));
         elsif First_Run then
            Position := Base;
         else
            Position := Run_Position;
         end if;

         declare
            Chunk     : Byte_Array (0 .. Window_Last);
            Per_Chunk : constant Natural_64 := (if Entry_Len > 0 then Natural_64 (Window_Bytes / Entry_Len) else 1);
            Have      : Natural_64 := 0;
            Next_E    : Natural_64 := 0;
            At_Byte   : Byte_Count := C.Data + Header;
         begin
            for I in 0 .. Natural_64'Max (Count, 1) - 1 loop
               exit when Count = 0;
               declare
                  Dur    : Natural_64 := Def_Dur;
                  Size   : Natural_64 := Def_Size;
                  SFlags : Natural_64 := Def_Flags;
                  CTS    : Tick := 0;
                  Field  : Byte_Offset;
               begin
                  if Entry_Len > 0 then
                     if Next_E = Have then
                        Have := Natural_64'Min (Per_Chunk, Count - I);
                        Read_Exact (Env, At_Byte, Chunk (0 .. Byte_Offset (Have * Natural_64 (Entry_Len)) - 1), R2);
                        if R2 = End_Of_Stream then
                           R2 := Truncated;
                        end if;
                        if R2 /= Ok then
                           return;
                        end if;
                        At_Byte := At_Byte + Byte_Count (Have) * Entry_Len;
                        Next_E := 0;
                     end if;
                     Field := Byte_Offset (Next_E * Natural_64 (Entry_Len));
                     if (Run_Flags / 16#100#) mod 2 = 1 then
                        Dur := BE (Chunk, Field, 4);
                        Field := Field + 4;
                     end if;
                     if (Run_Flags / 16#200#) mod 2 = 1 then
                        Size := BE (Chunk, Field, 4);
                        Field := Field + 4;
                     end if;
                     if (Run_Flags / 16#400#) mod 2 = 1 then
                        SFlags := BE (Chunk, Field, 4);
                        Field := Field + 4;
                     end if;
                     if (Run_Flags / 16#800#) mod 2 = 1 then
                        CTS := Tick (if Version = 0 then Integer_64 (BE (Chunk, Field, 4))
                                     else Signed_32 (BE (Chunk, Field, 4)));
                     end if;
                     Next_E := Next_E + 1;
                  end if;
                  if I = 0 and then (Run_Flags / 4) mod 2 = 1 then
                     SFlags := First_F;
                  end if;
                  if Size > Natural_64 (D.File_End - Byte_Count'Min (Position, D.File_End)) then
                     Add (Env.Diagnostics, Mp4_Sample_Outside_Mdat, Detail => "fragment sample beyond the file",
                          Offset => Long_Long_Integer (Position), Track => S.Id);
                     Status := Malformed;
                     R2 := Malformed;
                     return;
                  elsif D.Seekable and then not In_Media (Position, Size) then
                     Add (Env.Diagnostics, Mp4_Sample_Outside_Mdat,
                          Detail => "fragment sample outside the media data",
                          Offset => Long_Long_Integer (Position), Track => S.Id);
                     Status := Malformed;
                     R2 := Malformed;
                     return;
                  elsif Natural_64 (Decode) > Time_Limit - Natural_64'Min (Dur, Time_Limit) then
                     Bad ("fragment decode time beyond range", Track => S.Id);
                     R2 := Malformed;
                     return;
                  end if;
                  declare
                     Sync : constant Boolean := (SFlags / 16#1_0000#) mod 2 = 0;
                  begin
                     if not Load then
                        if Sum_Of (T) = 0 then
                           Memory_Budget.Reserve (D.Account, Summary_Bytes, R2);
                           if R2 /= Ok then
                              Status := R2;
                              return;
                           end if;
                           D.Index_Charged := D.Index_Charged + Summary_Bytes;
                           D.Summaries.Append
                             (Summary'(Fragment => K, Track => T, First_Index => S.Index_End,
                                       First_Decode => Decode, Last_Decode => Decode, Earliest => Decode + CTS,
                                       First_Sync => Sync, others => <>));
                           Sum_Of (T) := Natural (D.Summaries.Length);
                        end if;
                        declare
                           M    : Summary renames D.Summaries (Sum_Of (T));
                           Shown : constant Tick := Decode + CTS + S.Shift;
                        begin
                           M.Count := M.Count + 1;
                           M.Last_Decode := Decode;
                           M.Earliest := Tick'Min (M.Earliest, Decode + CTS);
                           if Sync then
                              if not M.Has_Sync or else Shown < M.Min_Sync then
                                 M.Min_Sync := Shown;
                                 M.Min_Sync_At := Positive (M.Count);
                              end if;
                              if not M.Has_Sync or else Shown > M.Max_Sync then
                                 M.Max_Sync := Shown;
                                 M.Max_Sync_At := Positive (M.Count);
                              end if;
                              M.Has_Sync := True;
                           end if;
                        end;
                     elsif Keep then
                        if S.Loaded.Is_Empty then
                           S.Loaded_First := S.Index_End;
                           S.Frag := K;
                        end if;
                        Memory_Budget.Reserve (D.Account, Sample_Bytes, R2);
                        if R2 /= Ok then
                           Status := R2;
                           return;
                        end if;
                        S.Loaded_Bytes := S.Loaded_Bytes + Sample_Bytes;
                        S.Loaded.Append (Fragment_Sample'(Offset => Position, Size => Size, Decode => Decode,
                                                          Duration => Dur, CTS => CTS, Sync => Sync));
                     end if;
                  end;
                  Position := Position + Byte_Count (Size);
                  Decode := Decode + Tick (Dur);
                  if Count_It then
                     S.Index_End := S.Index_End + 1;
                  end if;
                  Work_Budget.Charge (Env.Work, 1, R2);
                  if R2 /= Ok then
                     Status := R2;
                     return;
                  end if;
               end;
            end loop;
         end;
         Run_Position := Position;
         First_Run := False;
      end Run;
   begin
      Children (Env, B, B.Data, 4, Headers'Access, R);
      if R /= Ok then
         Status := R;
         return;
      elsif not Tfhd_Seen or else Tracks_Seen /= 1 then
         Bad ("track fragment without exactly one tfhd");
         R := Malformed;
         return;
      end if;
      for I in 1 .. Natural (D.Tracks.Length) loop
         if D.Tracks (I).Number = Track_No then
            T := I;
         end if;
      end loop;
      if T = 0 and then Videolib.Diagnostics.Contains (Env.Diagnostics, Track_Limit) then
         --  Perhaps a track ignored at open. Later fragments may take their base from this one: it is not skipped.
         Bad ("track fragment of a track beyond Max_Tracks" & Natural_64'Image (Track_No), Over_Limit,
              Code => Track_Limit);
         R := Over_Limit;
         return;
      elsif T = 0 then
         Bad ("track fragment of an unknown track" & Natural_64'Image (Track_No));
         R := Malformed;
         return;
      end if;
      declare
         S : Track_State renames D.Tracks (T).all;
      begin
         if not S.Defaults.Present then
            Bad ("track fragment of a track without trex defaults", Track => S.Id);
            R := Malformed;
            return;
         end if;
         if Flags mod 2 = 1 then
            null;
         elsif (Flags / 16#2_0000#) mod 2 = 1 or else First_Traf then
            Base := F.Start;
         else
            Base := Previous_End;
         end if;
         if not Has_Dur then
            Def_Dur := S.Defaults.Duration;
         end if;
         if not Has_Size then
            Def_Size := S.Defaults.Size;
         end if;
         if not Has_Flags then
            Def_Flags := S.Defaults.Flags;
         end if;
         if (Flags / 2) mod 2 = 0 then
            Description := S.Defaults.Description;
         end if;
         if Description = 0 or else Description > S.Descriptions then
            Bad ("track fragment sample description" & Natural_64'Image (Description) & " does not exist",
                 Track => S.Id);
            R := Malformed;
            return;
         end if;
         if Description /= 1 and then S.Issue = Ok then
            Add (Env.Diagnostics, Mp4_Unsupported_Sample_Entry, Warning,
                 "fragment samples of a sample description other than the first", Track => S.Id);
            S.Issue := Unsupported_Feature;
         end if;
         if Encrypted and then S.Issue = Ok then
            Add (Env.Diagnostics, Mp4_Protected, Warning, "encrypted fragment samples (senc, saiz or saio)",
                 Track => S.Id);
            S.Issue := Protected_Content;
         end if;
         Decode := (if Tfdt_Seen then Tick (Base_Time) else S.Decode_End);
         Keep := Load and then (Only = 0 or else Only = T) and then S.Usable and then S.Issue = Ok;
         Count_It := not Load or else Only = 0 or else Only = T;
         Run_Position := Base;
         Children (Env, B, B.Data, 4, Run'Access, R);
         if R /= Ok then
            if Status = Ok then
               Status := R;
            end if;
            return;
         end if;
         if Count_It then
            S.Decode_End := Decode;
         end if;
         Previous_End := Run_Position;
         First_Traf := False;
      end;
   end Traf;

   procedure In_Moof (B : Box; R : in out Status_Code) is
   begin
      if B.Kind = "mfhd" then
         if Have_Mfhd then
            Bad ("two movie fragment headers");
            R := Malformed;
         end if;
         Have_Mfhd := True;
      elsif B.Kind = "traf" then
         Traf (B, R);
      end if;
   end In_Moof;
begin
   Status := Ok;
   Read_Header (Env, F.Start, (if D.Seekable then D.File_End else Unbounded_End), Moof, Status);
   if Status = End_Of_Stream then
      Status := Truncated;
   end if;
   if Status /= Ok then
      return;
   end if;
   Children (Env, Moof, Moof.Data, 2, In_Moof'Access, Status);
   if Status = Ok and then not Have_Mfhd then
      Bad ("movie fragment without a movie fragment header");
   end if;
end Parse_Fragment;

--  Segment index verification (ISO/IEC 14496-12 SegmentIndexBox, sidx).
--
--  The references follow the box at its end plus first_offset. A media reference (reference_type 0) must start
--  at a top-level box and hold whole movie fragments with samples of the reference track; its earliest
--  presentation time (the sidx's earliest_presentation_time plus the durations of the earlier references, in
--  the sidx timescale) must equal the earliest composition time of those samples, and with starts_with_SAP set
--  its first sample must be a sync sample. An index reference (reference_type 1) must start at another sidx.
--  Seeking never relies on the index: a disagreement is reported with Mp4_Bad_Segment_Index and the index is
--  ignored.
separate (Videolib.Internal.Containers.MP4)
procedure Verify_Index
  (D      : in out MP4_Demuxer;
   Env    : in out Environment;
   First  : Byte_Count;
   Past   : Byte_Count;
   Status : out Status_Code)
is
   Sidx : Box;

   procedure Warn (Detail : String) is
   begin
      Add (Env.Diagnostics, Mp4_Bad_Segment_Index, Warning, Detail, Offset => Long_Long_Integer (First));
   end Warn;
begin
   Read_Header (Env, First, Past, Sidx, Status);
   if Status /= Ok then
      return;
   end if;
   declare
      Head    : Byte_Array (0 .. 31) := [others => 0];
      V1      : Boolean;
      Need    : Byte_Count;
      Ref_Id  : Natural_64;
      Scale   : Natural_64;
      Time    : Natural_64;
      Anchor  : Byte_Count;
      Count   : Natural_64;
      T       : Natural := 0;
      At_Ref  : Byte_Count;
   begin
      Read_Body (Env, Sidx, 4, Head (0 .. 3), Status);
      if Status /= Ok then
         return;
      end if;
      V1 := Head (0) = 1;
      Need := (if V1 then 32 else 24);
      if Payload_Size (Sidx) < Need then
         Warn ("segment index too short");
         return;
      end if;
      Read_Body (Env, Sidx, Need, Head (0 .. Byte_Offset (Need) - 1), Status);
      if Status /= Ok then
         return;
      end if;
      Ref_Id := BE (Head, 4, 4);
      Scale := BE (Head, 8, 4);
      if V1 then
         if Head (12) >= 16#80# or else Head (20) >= 16#80# then
            Warn ("segment index times out of range");
            return;
         end if;
         Time := BE (Head, 12, 8);
         Anchor := Sidx.Finish + Byte_Count (BE (Head, 20, 8));
         Count := BE (Head, 30, 2);
      else
         Time := BE (Head, 12, 4);
         Anchor := Sidx.Finish + Byte_Count (BE (Head, 16, 4));
         Count := BE (Head, 22, 2);
      end if;
      for I in 1 .. Natural (D.Tracks.Length) loop
         if D.Tracks (I).Number = Ref_Id then
            T := I;
         end if;
      end loop;
      if T = 0 or else Scale = 0 then
         Warn ("segment index of an unknown track or with time scale 0");
         return;
      elsif Natural_64 ((Payload_Size (Sidx) - Need) / 12) < Count then
         Warn ("segment index references beyond the box");
         return;
      end if;
      At_Ref := Sidx.Data + Need;
      for R in 1 .. Count loop
         declare
            Ref       : Byte_Array (0 .. 11);
            Kind      : Natural_64;
            Size      : Byte_Count;
            Span      : Natural_64;
            SAP       : Boolean;
            Found     : Boolean := False;
            Earliest  : Tick := 0;
            First_Sync : Boolean := False;
         begin
            Read_Exact (Env, At_Ref, Ref, Status);
            if Status = End_Of_Stream then
               Status := Truncated;
            end if;
            if Status /= Ok then
               return;
            end if;
            At_Ref := At_Ref + 12;
            Kind := BE (Ref, 0, 1) / 128;
            Size := Byte_Count (BE (Ref, 0, 4) mod 2 ** 31);
            Span := BE (Ref, 4, 4);
            SAP := BE (Ref, 8, 1) >= 128;
            if Anchor > D.File_End or else Size > D.File_End - Anchor then
               Warn ("segment index reference beyond the file");
               return;
            end if;
            if Kind = 1 then
               --  An index reference: it must start at a segment index box.
               declare
                  B : Box;
               begin
                  Read_Header (Env, Anchor, D.File_End, B, Status);
                  if Status /= Ok then
                     Status := Ok;
                     Warn ("index reference that does not start at a box");
                     return;
                  elsif B.Kind /= "sidx" then
                     Warn ("index reference that does not start at a segment index");
                  end if;
               end;
            else
               for M of D.Summaries loop
                  if M.Track = T and then D.Fragments (M.Fragment).Start >= Anchor
                    and then D.Fragments (M.Fragment).Finish <= Anchor + Size
                  then
                     if not Found then
                        Earliest := M.Earliest;
                        First_Sync := M.First_Sync;
                        Found := True;
                     else
                        Earliest := Tick'Min (Earliest, M.Earliest);
                     end if;
                  end if;
               end loop;
               if not Found then
                  Warn ("media reference without movie fragments of its track");
               else
                  declare
                     Want : Tick;
                     R2   : Status_Code;
                  begin
                     if Time > Time_Limit then
                        Warn ("segment index time out of range");
                        return;
                     end if;
                     Videolib.Timestamps.Rescale
                       (Tick (Time), Videolib.Timestamps.Make (1, Positive_64 (Scale)), D.Tracks (T).Base, Want, R2);
                     if R2 /= Ok or else Want /= Earliest then
                        Warn ("earliest presentation time of a reference differs from its fragments");
                     elsif SAP and then not First_Sync then
                        Warn ("reference marked starts_with_SAP begins with a non-sync sample");
                     end if;
                  end;
               end if;
               --  The reference starts at a top-level box (styp, prft or emsg may lead its fragments).
               declare
                  B : Box;
               begin
                  Read_Header (Env, Anchor, D.File_End, B, Status);
                  if Status /= Ok then
                     Status := Ok;
                     Warn ("media reference that does not start at a box");
                     return;
                  end if;
               end;
            end if;
            Anchor := Anchor + Size;
            if Span > Time_Limit - Natural_64'Min (Time, Time_Limit) then
               Warn ("segment index durations out of range");
               return;
            end if;
            Time := Time + Span;
            Work_Budget.Charge (Env.Work, 1, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      end loop;
   end;
   Status := Ok;
end Verify_Index;

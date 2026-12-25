with Interfaces;

package body Videolib_Fixtures.MP4 is

   use Interfaces;

   function U32 (Value : Long_Long_Integer) return Unsigned_32 is
     (if Value < 0 then Unsigned_32 (Value + 2 ** 32) else Unsigned_32 (Value));

   function U64 (Value : Long_Long_Integer) return Unsigned_64 is
     (if Value < 0 then Unsigned_64'Last - Unsigned_64 (-(Value + 1)) else Unsigned_64 (Value));

   function Box (Kind : String; Content : Builder) return Builder is
      B : Builder;
   begin
      U32_BE (B, Unsigned_32 (8 + Length (Content)));
      Text (B, Kind);
      Append (B, Content);
      return B;
   end Box;

   function Large_Box (Kind : String; Content : Builder) return Builder is
      B : Builder;
   begin
      U32_BE (B, 1);
      Text (B, Kind);
      U64_BE (B, Unsigned_64 (16 + Length (Content)));
      Append (B, Content);
      return B;
   end Large_Box;

   function Full_Box (Kind : String; Version : Natural; Flags : Natural; Content : Builder) return Builder is
      B : Builder;
   begin
      U8 (B, Version);
      U24_BE (B, Flags);
      Append (B, Content);
      return Box (Kind, B);
   end Full_Box;

   procedure Zeros (B : in out Builder; Count : Natural) is
   begin
      for I in 1 .. Count loop
         U8 (B, 0);
      end loop;
   end Zeros;

   procedure Matrix (B : in out Builder; M : Turn) is
      procedure Fixed (V : Integer) is
      begin
         U32_BE (B, U32 (Long_Long_Integer (V) * 65_536));
      end Fixed;
   begin
      Fixed (M.A);
      Fixed (M.B);
      U32_BE (B, 0);
      Fixed (M.C);
      Fixed (M.D);
      U32_BE (B, 0);
      U32_BE (B, 0);
      U32_BE (B, 0);
      U32_BE (B, 16#4000_0000#);
   end Matrix;

   function Visual_Entry
     (Format : String; Width, Height : Positive; Depth : Natural := 24; Children : Builder := (others => <>))
      return Builder
   is
      B : Builder;
   begin
      Zeros (B, 6);
      U16_BE (B, 1);
      U16_BE (B, 0);
      U16_BE (B, 0);
      U32_BE (B, 0);
      U32_BE (B, 0);
      U32_BE (B, 0);
      U16_BE (B, Width);
      U16_BE (B, Height);
      U32_BE (B, 16#0048_0000#);
      U32_BE (B, 16#0048_0000#);
      U32_BE (B, 0);
      U16_BE (B, 1);
      Zeros (B, 32);
      U16_BE (B, Depth);
      U16_BE (B, 16#FFFF#);
      Append (B, Children);
      return Box (Format, B);
   end Visual_Entry;

   --  The IEEE 754 binary64 bits of a positive integer.
   function Double_Bits (Value : Positive) return Unsigned_64 is
      Exponent : Natural := 0;
   begin
      while 2 ** (Exponent + 1) <= Value loop
         Exponent := Exponent + 1;
      end loop;
      return Shift_Left (Unsigned_64 (Exponent + 1023), 52)
        + (Unsigned_64 (Value) * 2 ** (52 - Exponent) - 2 ** 52);
   end Double_Bits;

   function Sound_Entry
     (Format   : String;
      Channels : Positive;
      Bits     : Positive;
      Rate     : Positive;
      Version  : Natural := 0;
      Children : Builder := (others => <>)) return Builder
   is
      B : Builder;
   begin
      Zeros (B, 6);
      U16_BE (B, 1);
      U16_BE (B, Version);
      U16_BE (B, 0);
      U32_BE (B, 0);
      if Version = 2 then
         U16_BE (B, 3);
         U16_BE (B, 16);
         U16_BE (B, 16#FFFE#);
         U16_BE (B, 0);
         U32_BE (B, 65_536);
         U32_BE (B, 72);
         U64_BE (B, Double_Bits (Rate));
         U32_BE (B, Unsigned_32 (Channels));
         U32_BE (B, 16#7F00_0000#);
         U32_BE (B, Unsigned_32 (Bits));
         U32_BE (B, 0);
         U32_BE (B, Unsigned_32 (Channels * Bits / 8));
         U32_BE (B, 1);
      else
         U16_BE (B, Channels);
         U16_BE (B, Bits);
         U16_BE (B, 0);
         U16_BE (B, 0);
         U32_BE (B, Unsigned_32 (Rate mod 65_536) * 65_536);
         if Version = 1 then
            U32_BE (B, 1);
            U32_BE (B, Unsigned_32 (Bits / 8));
            U32_BE (B, Unsigned_32 (Channels * Bits / 8));
            U32_BE (B, Unsigned_32 (Bits / 8));
         end if;
      end if;
      Append (B, Children);
      return Box (Format, B);
   end Sound_Entry;

   function Text_Entry (Format : String) return Builder is
      B : Builder;
   begin
      Zeros (B, 6);
      U16_BE (B, 1);
      Zeros (B, 30);
      return Box (Format, B);
   end Text_Entry;

   function AVC_Configuration (Length_Size : Positive) return Builder is
      B : Builder;
   begin
      U8 (B, 1);
      U8 (B, 66);
      U8 (B, 16#C0#);
      U8 (B, 30);
      U8 (B, 16#FC# + (Length_Size - 1) mod 4);
      U8 (B, 16#E1#);
      U16_BE (B, 4);
      Bytes (B, [16#67#, 66, 16#C0#, 30]);
      U8 (B, 1);
      U16_BE (B, 3);
      Bytes (B, [16#68#, 16#CE#, 16#3C#]);
      return Box ("avcC", B);
   end AVC_Configuration;

   function VP_Configuration
     (Profile : Natural; Primaries, Transfer, Matrix : Natural; Full_Range : Boolean) return Builder
   is
      B : Builder;
   begin
      U8 (B, Profile);
      U8 (B, 10);
      U8 (B, 8 * 16 + 1 * 2 + (if Full_Range then 1 else 0));
      U8 (B, Primaries);
      U8 (B, Transfer);
      U8 (B, Matrix);
      U16_BE (B, 0);
      return Full_Box ("vpcC", 1, 0, B);
   end VP_Configuration;

   function RGB_Value (Width : Positive; X, Y : Natural; Component : Positive; Frame : Natural) return Natural is
     (Videolib_Fixtures.Sample (Gradient, Component, X, Y, Frame, Width));

   function RGB_Frame (Width, Height : Positive; Frame : Natural) return Builder is
      B : Builder;
   begin
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width - 1 loop
            for C in 1 .. 3 loop
               U8 (B, RGB_Value (Width, X, Y, C, Frame));
            end loop;
         end loop;
         if (Width * 3) mod 2 = 1 then
            U8 (B, 0);
         end if;
      end loop;
      return B;
   end RGB_Frame;

   ---------------------------------------------------------------------------------------------------------

   type Chunk is record
      First : Positive := 1;
      Count : Positive := 1;
   end record;

   package Chunk_Vectors is new Ada.Containers.Vectors (Positive, Chunk);

   type Chunk_Table is array (Positive range <>) of Chunk_Vectors.Vector;

   package Offset_Vectors is new Ada.Containers.Vectors (Positive, Natural);

   type Offset_Table is array (Positive range <>) of Offset_Vectors.Vector;

   function Chunks_Of (T : Track_Spec) return Chunk_Vectors.Vector is
      Result : Chunk_Vectors.Vector;
      Next   : Positive := 1;
      Index  : Positive := 1;
      Total  : constant Natural := Natural (T.Samples.Length);
   begin
      while Next <= Total loop
         declare
            Want : constant Positive :=
              (if T.Chunks.Is_Empty then 1
               elsif Index <= Natural (T.Chunks.Length) then T.Chunks (Index) else T.Chunks.Last_Element);
            Count : constant Positive := Positive'Min (Want, Total - Next + 1);
         begin
            Result.Append (Chunk'(First => Next, Count => Count));
            Next := Next + Count;
            Index := Index + 1;
         end;
      end loop;
      return Result;
   end Chunks_Of;

   function Media_Duration (T : Track_Spec) return Long_Long_Integer is
      Sum : Long_Long_Integer := 0;
   begin
      for S of T.Samples loop
         Sum := Sum + Long_Long_Integer (S.Duration);
      end loop;
      return Sum;
   end Media_Duration;

   --  The shift the edit list adds to sample times, in media units.
   function Shift_Of (Movie : Movie_Spec; T : Track_Spec) return Long_Long_Integer is
      Empty : Long_Long_Integer := 0;
   begin
      for E of T.Edits loop
         if E.Media_Time = -1 then
            Empty := Empty + E.Duration;
         else
            return Empty * Long_Long_Integer (T.Timescale) / Long_Long_Integer (Movie.Timescale) - E.Media_Time;
         end if;
      end loop;
      return 0;
   end Shift_Of;

   function Stbl
     (T      : Track_Spec;
      Chunks : Chunk_Vectors.Vector;
      Offs   : Offset_Vectors.Vector) return Builder
   is
      Content : Builder;
      N       : constant Natural := Natural (T.Samples.Length);
   begin
      declare
         D : Builder;
      begin
         U32_BE (D, 1);
         Append (D, T.Sample_Entry);
         Append (Content, Full_Box ("stsd", 0, 0, D));
      end;
      --  Time to sample: runs of equal durations.
      declare
         D       : Builder;
         Entries : Natural := 0;
         I       : Positive := 1;
      begin
         while I <= N loop
            declare
               J : Positive := I;
            begin
               while J < N and then T.Samples (J + 1).Duration = T.Samples (I).Duration loop
                  J := J + 1;
               end loop;
               U32_BE (D, Unsigned_32 (J - I + 1));
               U32_BE (D, Unsigned_32 (T.Samples (I).Duration));
               Entries := Entries + 1;
               I := J + 1;
            end;
         end loop;
         declare
            H : Builder;
         begin
            U32_BE (H, Unsigned_32 (Entries));
            Append (H, D);
            Append (Content, Full_Box ("stts", 0, 0, H));
         end;
      end;
      if T.Composition then
         declare
            D       : Builder;
            Entries : Natural := 0;
            I       : Positive := 1;
            H       : Builder;
         begin
            while I <= N loop
               declare
                  J : Positive := I;
               begin
                  while J < N and then T.Samples (J + 1).Composition = T.Samples (I).Composition loop
                     J := J + 1;
                  end loop;
                  U32_BE (D, Unsigned_32 (J - I + 1));
                  U32_BE (D, U32 (Long_Long_Integer (T.Samples (I).Composition)));
                  Entries := Entries + 1;
                  I := J + 1;
               end;
            end loop;
            U32_BE (H, Unsigned_32 (Entries));
            Append (H, D);
            Append (Content, Full_Box ("ctts", T.Ctts_Version, 0, H));
         end;
      end if;
      if T.Sync = Sync_Always or else T.Sync = Sync_Empty
        or else (for some S of T.Samples => not S.Sync)
      then
         declare
            D       : Builder;
            Entries : Natural := 0;
            H       : Builder;
         begin
            if T.Sync /= Sync_Empty then
               for I in 1 .. N loop
                  if T.Samples (I).Sync then
                     U32_BE (D, Unsigned_32 (I));
                     Entries := Entries + 1;
                  end if;
               end loop;
            end if;
            U32_BE (H, Unsigned_32 (Entries));
            Append (H, D);
            Append (Content, Full_Box ("stss", 0, 0, H));
         end;
      end if;
      --  Sample to chunk: runs of chunks with equal sample counts.
      declare
         D       : Builder;
         Entries : Natural := 0;
         H       : Builder;
      begin
         for C in 1 .. Natural (Chunks.Length) loop
            if C = 1 or else Chunks (C).Count /= Chunks (C - 1).Count then
               U32_BE (D, Unsigned_32 (C));
               U32_BE (D, Unsigned_32 (Chunks (C).Count));
               U32_BE (D, 1);
               Entries := Entries + 1;
            end if;
         end loop;
         U32_BE (H, Unsigned_32 (Entries));
         Append (H, D);
         Append (Content, Full_Box ("stsc", 0, 0, H));
      end;
      --  Sample sizes.
      declare
         H : Builder;
      begin
         case T.Sizes is
            when Sizes_Table | Sizes_Constant =>
               if T.Sizes = Sizes_Constant and then N > 0 then
                  U32_BE (H, Unsigned_32 (Length (T.Samples (1).Data)));
                  U32_BE (H, Unsigned_32 (N));
               else
                  U32_BE (H, 0);
                  U32_BE (H, Unsigned_32 (N));
                  for S of T.Samples loop
                     U32_BE (H, Unsigned_32 (Length (S.Data)));
                  end loop;
               end if;
               Append (Content, Full_Box ("stsz", 0, 0, H));
            when Compact_4 | Compact_8 | Compact_16 =>
               U24_BE (H, 0);
               U8 (H, (case T.Sizes is when Compact_4 => 4, when Compact_8 => 8, when others => 16));
               U32_BE (H, Unsigned_32 (N));
               if T.Sizes = Compact_4 then
                  for I in 1 .. (N + 1) / 2 loop
                     U8 (H, Length (T.Samples (2 * I - 1).Data) * 16
                         + (if 2 * I <= N then Length (T.Samples (2 * I).Data) else 0));
                  end loop;
               else
                  for S of T.Samples loop
                     if T.Sizes = Compact_8 then
                        U8 (H, Length (S.Data));
                     else
                        U16_BE (H, Length (S.Data));
                     end if;
                  end loop;
               end if;
               Append (Content, Full_Box ("stz2", 0, 0, H));
         end case;
      end;
      --  Chunk offsets.
      declare
         H : Builder;
      begin
         U32_BE (H, Unsigned_32 (Offs.Length));
         for O of Offs loop
            if T.Wide_Offsets then
               U64_BE (H, Unsigned_64 (O));
            else
               U32_BE (H, Unsigned_32 (O));
            end if;
         end loop;
         Append (Content, Full_Box ((if T.Wide_Offsets then "co64" else "stco"), 0, 0, H));
      end;
      return Box ("stbl", Content);
   end Stbl;

   function Trak
     (Movie  : Movie_Spec;
      T      : Track_Spec;
      Chunks : Chunk_Vectors.Vector;
      Offs   : Offset_Vectors.Vector) return Builder
   is
      Content  : Builder;
      Media    : constant Long_Long_Integer := Media_Duration (T);
      In_Movie : constant Long_Long_Integer := Media * Long_Long_Integer (Movie.Timescale)
        / Long_Long_Integer (T.Timescale);
   begin
      declare
         H : Builder;
         V : constant Natural := (if T.Wide_Headers then 1 else 0);
      begin
         if V = 1 then
            U64_BE (H, 0);
            U64_BE (H, 0);
            U32_BE (H, Unsigned_32 (T.Number));
            U32_BE (H, 0);
            U64_BE (H, Unsigned_64 (In_Movie));
         else
            U32_BE (H, 0);
            U32_BE (H, 0);
            U32_BE (H, Unsigned_32 (T.Number));
            U32_BE (H, 0);
            U32_BE (H, Unsigned_32 (In_Movie));
         end if;
         Zeros (H, 8);
         U16_BE (H, 0);
         U16_BE (H, 0);
         U16_BE (H, (if T.Handler = "soun" then 16#0100# else 0));
         U16_BE (H, 0);
         Matrix (H, T.Matrix);
         U32_BE (H, Unsigned_32 (T.Display_Width) * 65_536);
         U32_BE (H, Unsigned_32 (T.Display_Height) * 65_536);
         Append (Content, Full_Box ("tkhd", V, (if T.Enabled then 3 else 2), H));
      end;
      if not T.Edits.Is_Empty then
         declare
            H : Builder;
         begin
            U32_BE (H, Unsigned_32 (T.Edits.Length));
            for E of T.Edits loop
               if T.Wide_Edits then
                  U64_BE (H, Unsigned_64 (E.Duration));
                  U64_BE (H, U64 (E.Media_Time));
               else
                  U32_BE (H, Unsigned_32 (E.Duration));
                  U32_BE (H, U32 (E.Media_Time));
               end if;
               U32_BE (H, U32 (Long_Long_Integer (E.Rate)));
            end loop;
            Append (Content, Box ("edts", Full_Box ("elst", (if T.Wide_Edits then 1 else 0), 0, H)));
         end;
      end if;
      declare
         Mdia : Builder;
      begin
         declare
            H        : Builder;
            V        : constant Natural := (if T.Wide_Headers then 1 else 0);
            Language : constant Natural :=
              (Character'Pos (T.Language (1)) - 16#60#) * 1024 + (Character'Pos (T.Language (2)) - 16#60#) * 32
              + (Character'Pos (T.Language (3)) - 16#60#);
         begin
            if V = 1 then
               U64_BE (H, 0);
               U64_BE (H, 0);
               U32_BE (H, Unsigned_32 (T.Timescale));
               U64_BE (H, (if T.Unknown_Duration then Unsigned_64'Last else Unsigned_64 (Media)));
            else
               U32_BE (H, 0);
               U32_BE (H, 0);
               U32_BE (H, Unsigned_32 (T.Timescale));
               U32_BE (H, (if T.Unknown_Duration then 16#FFFF_FFFF# else Unsigned_32 (Media)));
            end if;
            U16_BE (H, Language);
            U16_BE (H, 0);
            Append (Mdia, Full_Box ("mdhd", V, 0, H));
         end;
         declare
            H : Builder;
         begin
            U32_BE (H, 0);
            Text (H, T.Handler);
            Zeros (H, 12);
            U8 (H, 0);
            Append (Mdia, Full_Box ("hdlr", 0, 0, H));
         end;
         declare
            Minf : Builder;
            H    : Builder;
         begin
            if T.Handler = "vide" then
               Zeros (H, 8);
               Append (Minf, Full_Box ("vmhd", 0, 1, H));
            elsif T.Handler = "soun" then
               Zeros (H, 4);
               Append (Minf, Full_Box ("smhd", 0, 0, H));
            else
               Append (Minf, Full_Box ("nmhd", 0, 0, H));
            end if;
            declare
               Dref : Builder;
               Url  : Builder;
            begin
               U32_BE (Dref, 1);
               if T.External then
                  Text (Url, "other.mp4");
                  U8 (Url, 0);
                  Append (Dref, Full_Box ("url ", 0, 0, Url));
               else
                  Append (Dref, Full_Box ("url ", 0, 1, Url));
               end if;
               Append (Minf, Box ("dinf", Full_Box ("dref", 0, 0, Dref)));
            end;
            Append (Minf, Stbl (T, Chunks, Offs));
            Append (Mdia, Box ("minf", Minf));
         end;
         Append (Content, Box ("mdia", Mdia));
      end;
      return Box ("trak", Content);
   end Trak;

   function Build (Movie : Movie_Spec) return Fixture is
      Count  : constant Natural := Natural (Movie.Tracks.Length);
      Chunks : Chunk_Table (1 .. Count);
      Relative : Offset_Table (1 .. Count);
      Media  : Builder;
      Ftyp   : Builder;
      Free   : Builder;
      Result : Fixture;

      type Placed is record
         Track  : Positive := 1;
         Sample : Positive := 1;
         Offset : Natural := 0;
      end record;

      package Placed_Vectors is new Ada.Containers.Vectors (Positive, Placed);
      Order : Placed_Vectors.Vector;

      function Moov (Base : Natural) return Builder is
         Content : Builder;
         Longest : Long_Long_Integer := 0;
      begin
         for T of Movie.Tracks loop
            Longest := Long_Long_Integer'Max
              (Longest, Media_Duration (T) * Long_Long_Integer (Movie.Timescale) / Long_Long_Integer (T.Timescale));
         end loop;
         declare
            H : Builder;
            V : constant Natural := (if Movie.Wide_Movie_Header then 1 else 0);
         begin
            if V = 1 then
               U64_BE (H, 0);
               U64_BE (H, 0);
               U32_BE (H, Unsigned_32 (Movie.Timescale));
               U64_BE (H, (if Movie.Unknown_Duration then Unsigned_64'Last else Unsigned_64 (Longest)));
            else
               U32_BE (H, 0);
               U32_BE (H, 0);
               U32_BE (H, Unsigned_32 (Movie.Timescale));
               U32_BE (H, (if Movie.Unknown_Duration then 16#FFFF_FFFF# else Unsigned_32 (Longest)));
            end if;
            U32_BE (H, 16#0001_0000#);
            U16_BE (H, 16#0100#);
            Zeros (H, 10);
            Matrix (H, Movie.Matrix);
            Zeros (H, 24);
            U32_BE (H, Unsigned_32 (Count + 1));
            Append (Content, Full_Box ("mvhd", V, 0, H));
         end;
         for I in 1 .. Count loop
            declare
               Absolute : Offset_Vectors.Vector;
            begin
               for O of Relative (I) loop
                  Absolute.Append (Base + O);
               end loop;
               Append (Content, Trak (Movie, Movie.Tracks (I), Chunks (I), Absolute));
            end;
         end loop;
         return Box ("moov", Content);
      end Moov;

      Header_Bytes : constant Natural := (if Movie.Large_Mdat then 16 else 8);
   begin
      for I in 1 .. Count loop
         Chunks (I) := Chunks_Of (Movie.Tracks (I));
      end loop;
      --  Media data: chunk K of every track, then chunk K + 1.
      declare
         Round : Positive := 1;
         More  : Boolean := True;
      begin
         while More loop
            More := False;
            for I in 1 .. Count loop
               if Round <= Natural (Chunks (I).Length) then
                  More := True;
                  Relative (I).Append (Length (Media));
                  declare
                     C : constant Chunk := Chunks (I) (Round);
                  begin
                     for S in C.First .. C.First + C.Count - 1 loop
                        Order.Append (Placed'(Track => I, Sample => S, Offset => Length (Media)));
                        Append (Media, Movie.Tracks (I).Samples (S).Data);
                     end loop;
                  end;
               end if;
            end loop;
            Round := Round + 1;
         end loop;
      end;
      if Movie.With_Ftyp then
         declare
            H : Builder;
         begin
            Text (H, Movie.Brand);
            U32_BE (H, 0);
            Text (H, Movie.Brand);
            Text (H, "isom");
            Ftyp := Box ("ftyp", H);
         end;
      end if;
      if Movie.Free_Bytes > 0 then
         declare
            H : Builder;
         begin
            Zeros (H, Movie.Free_Bytes);
            Free := Box ("free", H);
         end;
      end if;
      declare
         Moov_Bytes : constant Natural := Length (Moov (0));
         Base       : constant Natural :=
           Length (Ftyp) + Length (Free) + Header_Bytes + (if Movie.Moov_First then Moov_Bytes else 0);
         Mdat       : Builder;
      begin
         if Movie.Mdat_To_End then
            U32_BE (Mdat, 0);
            Text (Mdat, "mdat");
            Append (Mdat, Media);
         elsif Movie.Large_Mdat then
            Mdat := Large_Box ("mdat", Media);
         else
            Mdat := Box ("mdat", Media);
         end if;
         Append (Result.File, Ftyp);
         if Movie.Moov_First then
            Append (Result.File, Moov (Base));
            Append (Result.File, Free);
            Append (Result.File, Mdat);
         else
            Append (Result.File, Free);
            Append (Result.File, Mdat);
            Append (Result.File, Moov (Base));
         end if;
         --  The packets in file order, with times from the tables: decode times and shifts once per track.
         declare
            package Time_Vectors is new Ada.Containers.Vectors (Positive, Long_Long_Integer);
            Decode : array (1 .. Natural (Movie.Tracks.Length)) of Time_Vectors.Vector;
            Shifts : array (1 .. Natural (Movie.Tracks.Length)) of Long_Long_Integer;
         begin
            for I in Decode'Range loop
               declare
                  Sum : Long_Long_Integer := 0;
               begin
                  Shifts (I) := Shift_Of (Movie, Movie.Tracks (I));
                  for S of Movie.Tracks (I).Samples loop
                     Decode (I).Append (Sum);
                     Sum := Sum + Long_Long_Integer (S.Duration);
                  end loop;
               end;
            end loop;
         for P of Order loop
            declare
               T     : Track_Spec renames Movie.Tracks.Constant_Reference (P.Track);
               Shift : constant Long_Long_Integer := Shifts (P.Track);
               DTS   : constant Long_Long_Integer := Decode (P.Track) (P.Sample);
               E     : Expected_Packet;
            begin
               E.Track := P.Track;
               E.Offset := Base + P.Offset;
               E.Size := Length (T.Samples (P.Sample).Data);
               E.DTS := DTS + Shift;
               E.PTS := DTS + Shift
                 + (if T.Composition then Long_Long_Integer (T.Samples (P.Sample).Composition) else 0);
               E.Duration := T.Samples (P.Sample).Duration;
               E.Key := T.Sync /= Sync_Empty and then T.Samples (P.Sample).Sync;
               E.Index := P.Sample - 1;
               E.Data := T.Samples (P.Sample).Data;
               Result.Packets.Append (E);
            end;
         end loop;
         end;
      end;
      return Result;
   end Build;

   function Find (File : Builder; Path : String) return Natural is
      Position : Natural := 0;
      Finish   : Natural := Length (File);
      Rest     : Natural := Path'First;

      function Word (P : Natural) return Natural is
        (Natural (File.Data.Element (P)) * 2 ** 24 + Natural (File.Data.Element (P + 1)) * 2 ** 16
         + Natural (File.Data.Element (P + 2)) * 2 ** 8 + Natural (File.Data.Element (P + 3)));
   begin
      while Rest <= Path'Last loop
         declare
            Slash : Natural := Rest;
         begin
            while Slash <= Path'Last and then Path (Slash) /= '/' loop
               Slash := Slash + 1;
            end loop;
            declare
               Name  : constant String := Path (Rest .. Slash - 1);
               Hash  : Natural := Name'First;
               Want  : Positive := 1;
               Seen  : Natural := 0;
               Found : Boolean := False;
            begin
               while Hash <= Name'Last and then Name (Hash) /= '#' loop
                  Hash := Hash + 1;
               end loop;
               if Hash < Name'Last then
                  Want := Positive'Value (Name (Hash + 1 .. Name'Last));
               end if;
               while Position + 8 <= Finish loop
                  declare
                     Size : Natural := Word (Position);
                     Kind : String (1 .. 4);
                     Head : Natural := 8;
                  begin
                     for K in 1 .. 4 loop
                        Kind (K) := Character'Val (File.Data (Position + 3 + K));
                     end loop;
                     if Size = 1 then
                        Size := Word (Position + 12);
                        Head := 16;
                     elsif Size = 0 then
                        Size := Finish - Position;
                     end if;
                     if Kind = Name (Name'First .. Hash - 1) then
                        Seen := Seen + 1;
                        if Seen = Want then
                           Found := True;
                           if Slash > Path'Last then
                              return Position;
                           end if;
                           Finish := Position + Size;
                           Position := Position + Head;
                           exit;
                        end if;
                     end if;
                     Position := Position + Size;
                  end;
               end loop;
               if not Found then
                  raise Constraint_Error with "box " & Path & " not found";
               end if;
            end;
            Rest := Slash + 1;
         end;
      end loop;
      return Position;
   end Find;

end Videolib_Fixtures.MP4;

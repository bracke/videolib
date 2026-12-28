with Videolib.Capabilities;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Formats;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.Catalogue;

package body Videolib.Testing.Test_Y4M is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Videolib.Readers.Reader_State;
   use type Videolib.Colour.Colour_Range;
   use type Videolib.Colour.Chroma_Location;
   use type Ada.Streams.Stream_Element_Array;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Timestamps.Time_Base;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M3 Y4M and raw"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   function First_Track (R : Videolib.Readers.Reader) return Videolib.Tracks.Track_Info is
     (Videolib.Readers.Inspect (R).Tracks.First_Element);

   --  Read every frame of a Y4M stream and compare it with the fixture formula. Returns the frame count.
   function Decode_All
     (Data   : Byte_Array;
      Chroma : String;
      W, H   : Positive;
      Kind   : Videolib_Fixtures.Pattern;
      Label  : String) return Natural
   is
      R      : Videolib.Readers.Reader;
      D      : Videolib.Decoders.Decoder;
      P      : Videolib.Packets.Packet;
      F      : Videolib.Frames.Frame;
      S      : Status_Code;
      Count  : Natural := 0;
      Planes : Positive;
      CW, CH : Positive;
      procedure Compare (Frame_Number : Natural) is
      begin
         for Plane in 1 .. Planes loop
            declare
               PW : constant Positive := (if Plane = 1 then W else CW);
               PH : constant Positive := (if Plane = 1 then H else CH);
            begin
               for Y in 0 .. PH - 1 loop
                  for X in 0 .. PW - 1 loop
                     if Videolib.Frames.Sample (F, Plane_Number (Plane), X, Y)
                       /= Videolib_Fixtures.Sample (Kind, Plane, X, Y, Frame_Number, PW)
                     then
                        Check (False, Label & ": sample mismatch in frame" & Natural'Image (Frame_Number)
                               & " plane" & Positive'Image (Plane));
                        return;
                     end if;
                  end loop;
               end loop;
            end;
         end loop;
      end Compare;
   begin
      Videolib_Fixtures.Y4M_Planes (Chroma, W, H, Planes, CW, CH);
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Label & ": open");
      Videolib.Decoders.Configure (D, First_Track (R), Y4M, Defaults, S, Workers => 1);
      Check_Status (S, Ok, Label & ": configure");
      loop
         Videolib.Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Videolib.Decoders.Submit (D, P, S);
         Check_Status (S, Ok, Label & ": submit");
         Videolib.Decoders.Receive (D, F, S);
         Check_Status (S, Ok, Label & ": receive");
         Check (Videolib.Frames.Info (F).PTS.Known
                and then Videolib.Frames.Info (F).PTS.Value = Tick (Count), Label & ": frame timestamps");
         Compare (Count);
         Count := Count + 1;
      end loop;
      Check_Status (S, End_Of_Stream, Label & ": end of stream");
      Videolib.Decoders.Drain (D, S);
      Videolib.Decoders.Receive (D, F, S);
      Check_Status (S, End_Of_Stream, Label & ": decoder drained");
      Check (Videolib.Readers.State (R) = Videolib.Readers.Ended, Label & ": reader ended");
      return Count;
   end Decode_All;

   ------------------------------------------------------------------------------------------------------------
   --  M3-01 header variants.

   procedure Chroma_Modes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib_Fixtures;
      type Name_Access is access constant String;
      type Name_List is array (Positive range <>) of Name_Access;
      Modes : constant Name_List :=
        [new String'("420jpeg"), new String'("420"), new String'("420mpeg2"), new String'("420paldv"),
         new String'("422"), new String'("444"), new String'("mono")];
   begin
      for Chroma of Modes loop
         Check (Decode_All (Y4M_Stream (7, 5, Chroma.all, 25, 1, 3, Bars), Chroma.all, 7, 5, Bars, Chroma.all) = 3,
                Chroma.all & ": three frames");
      end loop;
      Check (Decode_All (Y4M_Stream (1, 1, "420jpeg", 30000, 1001, 2, Gradient), "420jpeg", 1, 1, Gradient, "1x1")
             = 2, "1x1 frames");
      Check (Decode_All (Y4M_Stream (33, 17, "422", 60, 1, 4, Moving_Block), "422", 33, 17, Moving_Block,
                         "odd 4:2:2") = 4, "odd sizes");
   end Chroma_Modes;

   procedure Header_Metadata (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib_Fixtures;
      R : Videolib.Readers.Reader;
      S : Status_Code;
      Track : Videolib.Tracks.Track_Info;
   begin
      Videolib.Readers.Open_Memory
        (R, Y4M_Stream (8, 6, "420mpeg2", 30000, 1001, 1, Extra => " XCOLORRANGE=FULL XYSCSS=420MPEG2 Xfoo=bar"),
         Videolib.Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "open with extensions");
      Track := First_Track (R);
      Check (Track.Video.Rate_Known and then Track.Video.Frame_Rate = (30000, 1001), "rate");
      Check (Track.Time_Base = Videolib.Timestamps.Make (1001, 30000), "one tick per frame");
      Check (Track.Video.Aspect_Known and then Track.Video.Sample_Aspect = (1, 1), "aspect");
      Check (Track.Video.Colour.Sample_Range = Videolib.Colour.Full_Range, "XCOLORRANGE");
      Check (Track.Video.Colour.Location = Videolib.Colour.Left_Location, "420mpeg2 siting");
      Check (Videolib.Readers.Container (R) = Y4M, "container");
      Videolib.Readers.Close (R);

      --  No rate: timestamps are unknown, with a warning.
      Videolib.Readers.Open_Memory (R, Y4M_Stream (4, 4, "444", 0, 0, 1), Videolib.Readers.Default_Options,
                                    Defaults, S);
      Check (S = Ok and then not First_Track (R).Video.Rate_Known, "missing rate accepted");
      Check (Videolib.Diagnostics.Contains (Videolib.Readers.Diagnostics (R), Videolib.Diagnostics.Y4M_Missing_Rate),
             "missing rate diagnosed");
      Videolib.Readers.Close (R);

      Videolib.Readers.Open_Memory (R, Y4M_Stream (4, 4, "420jpeg", 25, 1, 1, Extra => " It"),
                                    Videolib.Readers.Default_Options, Defaults, S);
      Check_Status (S, Unsupported_Feature, "interlaced header explicit");
      Videolib.Readers.Close (R);
      Videolib.Readers.Open_Memory (R, Y4M_Stream (4, 4, "420p10", 25, 1, 1), Videolib.Readers.Default_Options,
                                    Defaults, S);
      Check_Status (S, Unsupported_Profile, "high-depth header explicit");
      Videolib.Readers.Close (R);
      Check (Videolib.Diagnostics.Contains (Videolib.Readers.Diagnostics (R),
                                            Videolib.Diagnostics.Y4M_Unsupported_Chroma), "chroma diagnosed");
      Videolib.Readers.Open_Memory (R, Y4M_Stream (4, 4, "420jpeg", 25, 1, 1, Frame_Extra => " Ib"),
                                    Videolib.Readers.Default_Options, Defaults, S);
      declare
         P : Videolib.Packets.Packet;
      begin
         Videolib.Readers.Next_Packet (R, P, S);
         Check_Status (S, Unsupported_Feature, "interlaced frame explicit");
         Videolib.Readers.Close (R);
      end;
      --  Malformed headers.
      declare
         Bad : constant Byte_Array := Y4M_Stream (4, 4, "420jpeg", 25, 1, 1);
         No_Newline : constant Byte_Array := Bad (Bad'First .. Bad'First + 20);
         Zero : Byte_Array := Bad;
      begin
         Videolib.Readers.Open_Memory (R, No_Newline, Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Truncated, "header without newline");
         Videolib.Readers.Close (R);
         --  "W4" -> "W0".
         Zero (Zero'First + 11) := Character'Pos ('0');
         Videolib.Readers.Open_Memory (R, Zero, Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Malformed, "zero width");
         Videolib.Readers.Close (R);
      end;
      Videolib.Readers.Open_Memory (R, Y4M_Stream (5_000, 4, "420jpeg", 25, 1, 0), Videolib.Readers.Default_Options,
                                    (Defaults with delta Max_Side => 4_096), S);
      Check_Status (S, Over_Limit, "dimension limit before allocation");
   end Header_Metadata;

   procedure Partial_Reads (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (9, 7, "420jpeg", 25, 1, 5);
      A    : aliased Chunked_Adapter (Data'Length);
      Src  : aliased Videolib.Sources.Source;
      R    : Videolib.Readers.Reader;
      D    : Videolib.Decoders.Decoder;
      P    : Videolib.Packets.Packet;
      F    : Videolib.Frames.Frame;
      S    : Status_Code;
      Count : Natural := 0;
   begin
      A.Data := Data;
      A.Chunk := 5;
      Videolib.Sources.Open_Adapter (Src, A'Access, (others => <>), Defaults, S);
      Videolib.Readers.Open (R, Src, Videolib.Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "forward-only open with 5-byte reads");
      Check (not Videolib.Readers.Can_Seek (R), "forward-only input is not seekable");
      Videolib.Decoders.Configure (D, First_Track (R), Y4M, Defaults, S, Workers => 1);
      loop
         Videolib.Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Videolib.Decoders.Submit (D, P, S);
         Videolib.Decoders.Receive (D, F, S);
         Check (Videolib.Frames.Sample (F, 1, 8, 6)
                = Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, 1, 8, 6, Count, 9), "sample via chunks");
         Count := Count + 1;
      end loop;
      Check (S = End_Of_Stream and then Count = 5, "all frames through short reads");
   end Partial_Reads;

   ------------------------------------------------------------------------------------------------------------
   --  M3-02 raw formats.

   function Raw_Track (Format : Pixel_Format; W, H : Positive; Depth : Positive := 8)
      return Videolib.Tracks.Track_Info
   is
      T : Videolib.Tracks.Track_Info;
   begin
      T.Id := 1;
      T.Kind := Videolib.Tracks.Video_Track;
      T.Codec := Raw_Video;
      T.Video.Size_Known := True;
      T.Video.Coded_Width := W;
      T.Video.Coded_Height := H;
      T.Video.Format_Known := True;
      T.Video.Native_Format := Format;
      T.Video.Bit_Depth := Depth;
      T.Video.Raw_Row_Alignment := 1;
      return T;
   end Raw_Track;

   --  The packed source bytes of a raw frame: each plane with Alignment-padded rows (padding bytes 16#A5#),
   --  rows stored bottom-up when Bottom_Up; for 16-bit formats little-endian Deep_Sample values.
   function Raw_Payload
     (Format : Pixel_Format; W, H : Positive; Depth, Alignment : Positive; Bottom_Up : Boolean) return Byte_Array
   is
      B : Videolib_Fixtures.Builder;
      L : Frame_Layout;
      S : Status_Code;
   begin
      Compute_Layout (Format, W, H, Depth, Alignment, L, S);
      for P in 1 .. Plane_Count (Format) loop
         declare
            PL : constant Plane_Layout := L.Planes (P);
            --  Samples, or bytes of packed formats.
            Samples_Per_Row : constant Natural := Natural (PL.Row_Bytes) / (if Is_Deep (Format) then 2 else 1);
         begin
            for Stored in 0 .. PL.Height - 1 loop
               declare
                  Y : constant Natural := (if Bottom_Up then PL.Height - 1 - Stored else Stored);
               begin
                  for I in 0 .. Samples_Per_Row - 1 loop
                     if Is_Deep (Format) then
                        B.U16_LE (Videolib_Fixtures.Deep_Sample (Videolib_Fixtures.Gradient, Natural (P), I, Y, 0,
                                                                 Samples_Per_Row, Depth));
                     else
                        B.U8 (Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, Natural (P), I, Y, 0,
                                                        Samples_Per_Row));
                     end if;
                  end loop;
                  for Pad in 1 .. Natural (PL.Stride - PL.Row_Bytes) loop
                     B.U8 (16#A5#);
                  end loop;
               end;
            end loop;
         end;
      end loop;
      return B.To_Array;
   end Raw_Payload;

   procedure Raw_Formats (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Format in Pixel_Format loop
         for Bottom_Up in Boolean loop
            for Alignment_Choice in 0 .. 1 loop
               declare
                  Alignment : constant Positive := 1 + 3 * Alignment_Choice;
                  W     : constant Positive := (if Format = YUYV_422 then 6 else 5);
                  H     : constant Positive := 3;
                  Depth : constant Positive := (if Is_Deep (Format) then 10 else 8);
                  Track : Videolib.Tracks.Track_Info := Raw_Track (Format, W, H, Depth);
                  Data  : constant Byte_Array := Raw_Payload (Format, W, H, Depth, Alignment, Bottom_Up);
                  D     : Videolib.Decoders.Decoder;
                  P     : Videolib.Packets.Packet;
                  F     : Videolib.Frames.Frame;
                  S     : Status_Code;
                  Label : constant String :=
                    Format_Image (Format) & (if Bottom_Up then " bottom-up" else "") & " align"
                    & Positive'Image (Alignment);
                  Bad   : Boolean := False;
               begin
                  Track.Video.Raw_Row_Alignment := Alignment;
                  Track.Video.Raw_Bottom_Up := Bottom_Up;
                  Videolib.Decoders.Configure (D, Track, Unknown_Container, Defaults, S, Workers => 1);
                  Check_Status (S, Ok, Label & ": configure");
                  Videolib.Packets.Create (P, (Track => 1, others => <>), Data, 1_000_000, S);
                  Videolib.Decoders.Submit (D, P, S);
                  Check_Status (S, Ok, Label & ": decode");
                  Videolib.Decoders.Receive (D, F, S);
                  Check_Status (S, Ok, Label & ": frame");
                  for Plane in 1 .. Plane_Count (Format) loop
                     declare
                        PL : constant Plane_Layout := Videolib.Frames.Info (F).Layout.Planes (Plane);
                        Per_Row : constant Natural := Natural (PL.Row_Bytes) / (if Is_Deep (Format) then 2 else 1);
                     begin
                        for Y in 0 .. PL.Height - 1 loop
                           for X in 0 .. Per_Row - 1 loop
                              declare
                                 Want : constant Natural :=
                                   (if Is_Deep (Format)
                                    then Videolib_Fixtures.Deep_Sample (Videolib_Fixtures.Gradient, Natural (Plane),
                                                                        X, Y, 0, Per_Row, Depth)
                                    else Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, Natural (Plane), X, Y,
                                                                   0, Per_Row));
                                 --  Of a packed format Sample gives single bytes.
                                 Got  : constant Natural :=
                                   (if Format in Packed_Format and then Is_Deep (Format)
                                    then Videolib.Frames.Sample (F, Plane, 2 * X, Y)
                                         + 256 * Videolib.Frames.Sample (F, Plane, 2 * X + 1, Y)
                                    else Videolib.Frames.Sample (F, Plane, X, Y));
                              begin
                                 Bad := Bad or else Got /= Want;
                              end;
                           end loop;
                        end loop;
                     end;
                  end loop;
                  Check (not Bad, Label & ": exact native samples");
                  --  One byte short or long is rejected.
                  Videolib.Decoders.Reset (D, S);
                  Videolib.Packets.Create (P, (Track => 1, others => <>), Data (Data'First .. Data'Last - 1),
                                           1_000_000, S);
                  Videolib.Decoders.Submit (D, P, S);
                  Check_Status (S, Malformed, Label & ": short payload");
                  Videolib.Decoders.Reset (D, S);
                  Videolib.Packets.Create (P, (Track => 1, others => <>), Data & [0], 1_000_000, S);
                  Videolib.Decoders.Submit (D, P, S);
                  Check_Status (S, Malformed, Label & ": long payload");
               end;
            end loop;
         end loop;
      end loop;
   end Raw_Formats;

   procedure YV12_Order (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Track : Videolib.Tracks.Track_Info := Raw_Track (YUV420_8, 2, 2);
      D     : Videolib.Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Videolib.Frames.Frame;
      S     : Status_Code;
   begin
      Track.Video.Raw_Swap_Chroma := True;
      Videolib.Decoders.Configure (D, Track, Unknown_Container, Defaults, S, Workers => 1);
      --  Y Y Y Y, then V, then U as stored by YV12.
      Videolib.Packets.Create (P, (Track => 1, others => <>), [10, 11, 12, 13, 200, 100], 1_000, S);
      Videolib.Decoders.Submit (D, P, S);
      Videolib.Decoders.Receive (D, F, S);
      Check (S = Ok and then Videolib.Frames.Sample (F, 2, 0, 0) = 100
             and then Videolib.Frames.Sample (F, 3, 0, 0) = 200,
             "YV12 chroma planes reordered to U, V");
      Videolib.Decoders.Close (D);
      Track := Raw_Track (YUYV_422, 5, 2);
      Videolib.Decoders.Configure (D, Track, Unknown_Container, Defaults, S, Workers => 1);
      Check_Status (S, Malformed, "odd-width YUY2 refused at configuration");
   end YV12_Order;

   ------------------------------------------------------------------------------------------------------------
   --  M3-03 counts and truncation.

   procedure Counts_And_Truncation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Full : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (6, 4, "420jpeg", 25, 1, 3);
      Frame_Size : constant Byte_Offset := 6 + 24 + 6 + 6;
      R : Videolib.Readers.Reader;
      P : Videolib.Packets.Packet;
      S : Status_Code;
      Got : Natural := 0;
   begin
      Videolib.Readers.Open_Memory (R, Full, Videolib.Readers.Default_Options, Defaults, S);
      Check (not First_Track (R).Count_Known, "the Y4M header states no frame count");
      Videolib.Readers.Close (R);
      Check (Decode_All (Videolib_Fixtures.Y4M_Stream (6, 4, "420jpeg", 25, 1, 0), "420jpeg", 6, 4,
                         Videolib_Fixtures.Gradient, "zero frames") = 0, "header only stream");
      --  Cut inside the last payload.
      Videolib.Readers.Open_Memory (R, Full (Full'First .. Full'Last - 5), Videolib.Readers.Default_Options,
                                    Defaults, S);
      loop
         Videolib.Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Got := Got + 1;
      end loop;
      Check (Got = 2, "no packet fabricated from the truncated payload");
      Check_Status (S, Truncated, "truncation reported");
      Check (Videolib.Diagnostics.Contains (Videolib.Readers.Diagnostics (R),
                                            Videolib.Diagnostics.Y4M_Truncated_Frame), "truncation diagnosed");
      Videolib.Readers.Next_Packet (R, P, S);
      Check (S /= Ok, "no packets after the failure");
      Videolib.Readers.Close (R);
      --  Cut inside a FRAME tag.
      Got := 0;
      Videolib.Readers.Open_Memory (R, Full (Full'First .. Full'Last - Frame_Size + 3),
                                    Videolib.Readers.Default_Options, Defaults, S);
      loop
         Videolib.Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Got := Got + 1;
      end loop;
      Check_Status (S, Truncated, "cut tag");
      Check (Got = 2, "cut tag count");
      Videolib.Readers.Close (R);
      --  Garbage instead of FRAME.
      declare
         Bad : Byte_Array := Full;
         Tag : constant Byte_Offset := Full'Last - 2 * Frame_Size + 1;
      begin
         Bad (Tag .. Tag + 4) := [16#46#, 16#52#, 16#41#, 16#4D#, 16#46#];
         Got := 0;
         Videolib.Readers.Open_Memory (R, Bad, Videolib.Readers.Default_Options, Defaults, S);
         loop
            Videolib.Readers.Next_Packet (R, P, S);
            exit when S /= Ok;
            Got := Got + 1;
         end loop;
         Check (Got = 1 and then S = Malformed, "bad FRAME tag");
      end;
   end Counts_And_Truncation;

   procedure Catalogue_Counts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib_Fixtures.Catalogue;
   begin
      for I in 1 .. Count loop
         declare
            Data : constant Byte_Array := Build (I);
            R    : Videolib.Readers.Reader;
            D    : Videolib.Decoders.Decoder;
            P    : Videolib.Packets.Packet;
            F    : Videolib.Frames.Frame;
            S    : Status_Code;
            Got  : Natural := 0;
         begin
            Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, Name (I) & ": open");
            if Videolib.Readers.Selected_Video (R) = No_Track then
               --  No decodable video track (a codec not yet implemented): count the first track's packets.
               declare
                  First : Videolib.Tracks.Track_Id_Vectors.Vector;
               begin
                  First.Append (1);
                  Videolib.Readers.Select_Tracks (R, First, S);
                  loop
                     Videolib.Readers.Next_Packet (R, P, S);
                     exit when S /= Ok;
                     Got := Got + 1;
                  end loop;
               end;
            else
               Videolib.Decoders.Configure (D, First_Track (R), Y4M, Defaults, S, Workers => 1);
               loop
                  Videolib.Readers.Next_Packet (R, P, S);
                  exit when S /= Ok;
                  Videolib.Decoders.Submit (D, P, S);
                  Videolib.Decoders.Receive (D, F, S);
                  Got := Got + (if S = Ok then 1 else 0);
               end loop;
            end if;
            Check_Status (S, End_Of_Stream, Name (I) & ": end");
            Check (Got = Frame_Count (I), Name (I) & ": frame count");
         end;
      end loop;
   end Catalogue_Counts;

   procedure Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (4, 4, "444", 10, 1, 20);
      R : Videolib.Readers.Reader;
      P : Videolib.Packets.Packet;
      S : Status_Code;
      Result : Videolib.Readers.Seek_Result;
      Before : Generation_Number;
   begin
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
      Check (Videolib.Readers.Can_Seek (R), "memory Y4M is seekable");
      Before := Videolib.Readers.Generation (R);
      --  1.25 s at 10 fps: frame 12 is the last at or before, 13 the first at or after.
      Videolib.Readers.Seek (R, 1, 1_250_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Ok, "previous sync");
      Check (Result.Sync_Time.Value = 1_200_000_000, "previous sync (ns)");
      Videolib.Readers.Next_Packet (R, P, S);
      Check (S = Ok and then Videolib.Packets.Info (P).PTS.Value = 12 and then Videolib.Packets.Payload (P) (1)
             = Byte (Videolib_Fixtures.Sample (Videolib_Fixtures.Gradient, 1, 0, 0, 12, 4)), "packet after seek");
      Check (Videolib.Readers.Generation (R) = Before + 1, "seek opens a generation");
      Videolib.Readers.Seek (R, 1, 1_250_000_000, Videolib.Readers.Next_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 1_300_000_000, "next sync");
      Videolib.Readers.Seek (R, 1, 0, Videolib.Readers.Previous_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 0, "back to the start");
      Videolib.Readers.Seek (R, 1, 50_000_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 1_900_000_000, "past the end lands on the last frame");
      Videolib.Readers.Seek (R, 1, 50_000_000_000, Videolib.Readers.Next_Sync, Result, S);
      Check_Status (S, End_Of_Stream, "nothing at or after the end");
   end Seeking;

   ------------------------------------------------------------------------------------------------------------
   --  M3-04 probe, capability truth, source budget.

   procedure Probe_And_Capabilities (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Videolib_Fixtures.Y4M_Stream (320, 240, "420jpeg", 25, 1, 10);
      Info : Videolib.Metadata.Media_Info;
      S    : Status_Code;
      A    : aliased Chunked_Adapter (Data'Length);
      Src  : aliased Videolib.Sources.Source;
      R    : Videolib.Readers.Reader;
      Live, Peak : Byte_Count;
   begin
      Videolib.Formats.Probe_Memory (Data, Info, S);
      Check (S = Ok and then Info.Container = Y4M and then Natural (Info.Tracks.Length) = 1, "probe");
      Check (Info.Tracks.First_Element.Video.Coded_Width = 320, "probed geometry");
      A.Data := Data;
      A.Chunk := 100_000;
      Videolib.Sources.Open_Adapter (Src, A'Access, (Seekable => True, Size_Known => True,
                                                     Size => Data'Length, Live => False), Defaults, S);
      Videolib.Readers.Open (R, Src, Videolib.Readers.Default_Options, Defaults, S);
      Videolib.Readers.Accounting (R, Live, Peak);
      Check (Peak < 320 * 240, "opening allocates no frame storage");
      Check (Videolib.Sources.Bytes_Fetched (Src) < 8 * 1_024 + 64 * 1_024, "opening reads a bounded prefix");
      Videolib.Readers.Close (R);
      --  Capability truth: what Y4M produces is exactly what is advertised.
      Check (Videolib.Capabilities.Container_Support (Y4M) = Videolib.Capabilities.Verified, "Y4M verified");
      Check (Videolib.Capabilities.Is_Supported (Y4M, Raw_Video), "Y4M raw binding");
      Check (not Videolib.Capabilities.Is_Supported (Y4M, VP9), "no false binding");
      --  The source budget: a memory copy beyond the session limit is refused.
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options,
                                    (Defaults with delta Max_Session_Memory => 1_024), S);
      Check_Status (S, Over_Limit, "memory source charged against the session");
   end Probe_And_Capabilities;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Chroma_Modes'Access, "M3-01 every Y4M chroma mode, rate and odd size decodes exactly");
      Register_Routine (T, Header_Metadata'Access, "M3-01 header metadata; interlace/high depth explicit");
      Register_Routine (T, Partial_Reads'Access, "M3-01 forward-only partial reads");
      Register_Routine (T, Raw_Formats'Access, "M3-02 exact samples for every raw format, stride and padding");
      Register_Routine (T, YV12_Order'Access, "M3-02 chroma order and odd-width rules");
      Register_Routine (T, Counts_And_Truncation'Access, "M3-03 counts, EOF and truncation without fabrication");
      Register_Routine (T, Catalogue_Counts'Access, "M3-03 every catalogue fixture yields its frame count");
      Register_Routine (T, Seeking'Access, "M3-03 Y4M frame-index seeking");
      Register_Routine (T, Probe_And_Capabilities'Access, "M3-04 probe bounds and capability truth");
   end Register_Tests;

end Videolib.Testing.Test_Y4M;

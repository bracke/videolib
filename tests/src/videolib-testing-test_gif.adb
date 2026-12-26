with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Diagnostics;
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
with Videolib_Fixtures.GIF;
with Videolib_Fixtures.GIF_Set;

package body Videolib.Testing.Test_GIF is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use Videolib_Fixtures.GIF;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Metadata.Repetition_Kind;
   use type Videolib.Timestamps.Time_Base;
   use type Videolib.Diagnostics.Diagnostic_Code;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M5 GIF animation"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   package Frame_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Frames.Frame, Videolib.Frames."=");
   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   function Has (List : Videolib.Diagnostics.Diagnostic_List; Code : Videolib.Diagnostics.Diagnostic_Code)
      return Boolean renames Videolib.Diagnostics.Contains;

   function Track_Of (R : Videolib.Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Videolib.Readers.Inspect (R), Videolib.Readers.Selected_Video (R), Found);
   end Track_Of;

   --  Read every packet of an open reader, decoding each, until the reader stops.
   procedure Drain_Reader
     (R      : in out Videolib.Readers.Reader;
      D      : in out Videolib.Decoders.Decoder;
      Frames : in out Frame_Vectors.Vector;
      Status : out Status_Code)
   is
      P : Videolib.Packets.Packet;
      F : Videolib.Frames.Frame;
   begin
      loop
         Videolib.Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         Videolib.Decoders.Submit (D, P, Status);
         exit when Status /= Ok;
         Videolib.Decoders.Receive (D, F, Status);
         exit when Status /= Ok;
         Frames.Append (F);
      end loop;
   end Drain_Reader;

   --  Decode a whole stream from memory. Status is the reader's or decoder's final status (End_Of_Stream when
   --  everything was read).
   procedure Decode_File
     (Data   : Byte_Array;
      Frames : out Frame_Vectors.Vector;
      Status : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      R : Videolib.Readers.Reader;
      D : Videolib.Decoders.Decoder;
   begin
      Frames.Clear;
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Bounds, Status);
      if Status /= Ok then
         return;
      end if;
      Videolib.Decoders.Configure (D, Track_Of (R), GIF, Bounds, Status, Workers => 1);
      if Status /= Ok then
         return;
      end if;
      Drain_Reader (R, D, Frames, Status);
   end Decode_File;

   procedure Read_Packets (Data : Byte_Array; Packets : out Packet_Vectors.Vector; Status : out Status_Code) is
      R : Videolib.Readers.Reader;
      P : Videolib.Packets.Packet;
   begin
      Packets.Clear;
      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, Status);
      if Status /= Ok then
         return;
      end if;
      loop
         Videolib.Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         Packets.Append (P);
      end loop;
   end Read_Packets;

   --  Whether a frame equals an expected RGBA canvas exactly.
   function Same (F : Videolib.Frames.Frame; Want : Videolib_Fixtures.Byte_Vectors.Vector; Width, Height : Positive)
      return Boolean
   is
      Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
   begin
      if Info.Layout.Format /= RGBA_32 or else Info.Visible_Width /= Width or else Info.Visible_Height /= Height then
         return False;
      end if;
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width * 4 - 1 loop
            if Videolib.Frames.Sample (F, 1, X, Y) /= Natural (Want.Element (Y * Width * 4 + X)) then
               return False;
            end if;
         end loop;
      end loop;
      return True;
   end Same;

   procedure Check_Frames
     (Frames : Frame_Vectors.Vector;
      A      : Animation;
      First  : Positive;
      Label  : String;
      Count  : Natural := Natural'Last)
   is
      Want     : constant Canvas_Vectors.Vector := Compose (A);
      Expected : constant Natural := Natural'Min (Count, Natural (Want.Length) - First + 1);
   begin
      Check_Equal (Long_Long_Integer (Frames.Length), Long_Long_Integer (Expected), Label & ": frame count");
      for K in 1 .. Natural'Min (Natural (Frames.Length), Expected) loop
         Check (Same (Frames (K), Want (First + K - 1), A.Width, A.Height),
                Label & ": frame" & Natural'Image (First + K - 2) & " pixels");
      end loop;
   end Check_Frames;

   ----------------------------------------------------------------------------------------------------------
   --  M5-01
   ----------------------------------------------------------------------------------------------------------

   procedure Composition (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
   begin
      for Which in 1 .. 4 loop
         declare
            A : constant Animation :=
              (case Which is
                  when 1 => Videolib_Fixtures.GIF_Set.Disposal_Animation,
                  when 2 => Videolib_Fixtures.GIF_Set.GIF87_Animation,
                  when 3 => Videolib_Fixtures.GIF_Set.Local_Palette_Animation,
                  when others => Videolib_Fixtures.GIF_Set.Keyframe_Animation);
            Label : constant String := "animation" & Natural'Image (Which);
         begin
            Decode_File (Encode (A), Frames, S);
            Check_Status (S, End_Of_Stream, Label & ": decode to the end");
            Check_Frames (Frames, A, 1, Label);
            if not Frames.Is_Empty then
               Check (Videolib.Frames.Info (Frames (1)).Keyframe, Label & ": first frame is a sync point");
               Check (Videolib.Frames.Info (Frames (1)).Time_Base = Videolib.Timestamps.Centiseconds,
                      Label & ": centisecond frames");
            end if;
         end;
      end loop;

      --  Every disposal (0 to 3) on its own, after a full first frame.
      for Disposal in 0 .. 3 loop
         declare
            A : Animation := (Width => 6, Height => 4, Global => Ramp (4, Seed => Disposal), Background => 2,
                              others => <>);
            I : Image := (Width => 6, Height => 4, Pixels => Index_Pattern (6, 4, 4, 1), Disposal => 1, others => <>);
         begin
            A.Images.Append (I);
            I := (Left => 1, Top => 1, Width => 3, Height => 2, Pixels => Index_Pattern (3, 2, 4, 2),
                  Disposal => Disposal, Transparent => True, Transparent_Index => 1, others => <>);
            A.Images.Append (I);
            I := (Left => 2, Top => 0, Width => 4, Height => 3, Pixels => Index_Pattern (4, 3, 4, 3), others => <>);
            A.Images.Append (I);
            Decode_File (Encode (A), Frames, S);
            Check_Status (S, End_Of_Stream, "disposal" & Natural'Image (Disposal));
            Check_Frames (Frames, A, 1, "disposal" & Natural'Image (Disposal));
         end;
      end loop;

      --  Interlacing at every pass boundary (heights 1 to 9).
      for H in 1 .. 9 loop
         declare
            A : Animation := (Width => 3, Height => H, Global => Ramp (8), others => <>);
         begin
            A.Images.Append (Image'(Width => 3, Height => H, Pixels => Index_Pattern (3, H, 8, H), Interlaced => True,
                              others => <>));
            Decode_File (Encode (A), Frames, S);
            Check_Frames (Frames, A, 1, "interlaced height" & Natural'Image (H));
         end;
      end loop;
   end Composition;

   ----------------------------------------------------------------------------------------------------------
   --  M5-02
   ----------------------------------------------------------------------------------------------------------

   procedure Timing_And_Repetition (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Packets : Packet_Vectors.Vector;
      S       : Status_Code;
   begin
      declare
         Data : constant Byte_Array := Encode (Videolib_Fixtures.GIF_Set.Disposal_Animation);
         R    : Videolib.Readers.Reader;
         Times : constant array (1 .. 5) of Tick := [0, 10, 30, 30, 45];
         Lengths : constant array (1 .. 5) of Tick := [10, 20, 0, 15, 5];
      begin
         Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "open");
         declare
            Info  : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (R);
            Track : constant Videolib.Tracks.Track_Info := Track_Of (R);
         begin
            Check (Info.Repetition.Kind = Videolib.Metadata.Infinite_Repetition, "infinite repetition");
            Check (Info.Repetition.Progresses, "a repeating animation with a duration progresses");
            Check (Info.Duration.Known and then Info.Duration.Value = 500_000_000, "duration 50 cs");
            Check (Track.Time_Base = Videolib.Timestamps.Centiseconds, "centisecond time base");
            Check (Track.Count_Known and then Track.Packet_Count = 5, "frame count");
            Check (Track.Video.Native_Format = RGBA_32 and then Track.Video.Alpha, "RGBA track");
            Check (Has (Info.Diagnostics, Videolib.Diagnostics.Gif_Zero_Delay), "zero delay reported");
            Check (Info.Seekable, "seekable from memory");
         end;
         Read_Packets (Data, Packets, S);
         Check_Status (S, End_Of_Stream, "packets");
         Check_Equal (Long_Long_Integer (Packets.Length), 5, "packet count");
         for K in 1 .. Natural'Min (5, Natural (Packets.Length)) loop
            declare
               PI : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packets (K));
            begin
               Check (PI.PTS.Known and then PI.PTS.Value = Times (K), "PTS of frame" & Natural'Image (K - 1));
               Check (PI.Duration.Known and then PI.Duration.Value = Lengths (K),
                      "zero and nonzero delays kept for frame" & Natural'Image (K - 1));
            end;
         end loop;
      end;

      --  Finite and absent repetition.
      declare
         R : Videolib.Readers.Reader;
      begin
         Videolib.Readers.Open_Memory (R, Encode (Videolib_Fixtures.GIF_Set.Local_Palette_Animation),
                                       Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "local palette open");
         declare
            Info : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (R);
            Found_Comment : Boolean := False;
         begin
            Check (Info.Repetition.Kind = Videolib.Metadata.Finite_Repetition and then Info.Repetition.Count = 3,
                   "finite repetition count 3");
            for Item of Info.Tags loop
               if Ada.Strings.Unbounded.To_String (Item.Name) = "comment"
                 and then Ada.Strings.Unbounded.To_String (Item.Value) = "made by videolib_fixtures"
               then
                  Found_Comment := True;
               end if;
            end loop;
            Check (Found_Comment, "comment kept as a tag");
            Check (Has (Info.Diagnostics, Videolib.Diagnostics.Gif_Plain_Text_Not_Rendered),
                   "plain text reported as not rendered");
         end;
      end;
      declare
         R : Videolib.Readers.Reader;
      begin
         Videolib.Readers.Open_Memory (R, Encode (Videolib_Fixtures.GIF_Set.GIF87_Animation),
                                       Videolib.Readers.Default_Options, Defaults, S);
         Check (S = Ok and then Videolib.Readers.Inspect (R).Repetition.Kind = Videolib.Metadata.No_Repetition_Signal,
                "no repetition signalled");
      end;

      --  An endlessly repeating animation without duration: flagged, and the reader never loops.
      declare
         A : Animation := (Width => 2, Height => 2, Global => Ramp (2), Looping => Forever_Loop, others => <>);
         R : Videolib.Readers.Reader;
         P : Videolib.Packets.Packet;
         Count : Natural := 0;
      begin
         for K in 1 .. 3 loop
            A.Images.Append (Image'(Width => 2, Height => 2, Pixels => Index_Pattern (2, 2, 2, K), others => <>));
         end loop;
         Videolib.Readers.Open_Memory (R, Encode (A), Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "zero-duration open");
         declare
            Info : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (R);
         begin
            Check (not Info.Repetition.Progresses, "zero-duration repetition does not progress");
            Check (Has (Info.Diagnostics, Videolib.Diagnostics.Gif_Zero_Duration_Loop), "zero-duration loop warned");
         end;
         loop
            Videolib.Readers.Next_Packet (R, P, S);
            exit when S /= Ok;
            Count := Count + 1;
            exit when Count > 10;
         end loop;
         Check (Count = 3 and then S = End_Of_Stream, "every frame once, then the end");
         Videolib.Readers.Next_Packet (R, P, S);
         Check_Status (S, End_Of_Stream, "the end is stable");
      end;
   end Timing_And_Repetition;

   procedure Reset_Canvas (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      A       : constant Animation := Videolib_Fixtures.GIF_Set.Disposal_Animation;
      Want    : constant Canvas_Vectors.Vector := Compose (A);
      Packets : Packet_Vectors.Vector;
      R       : Videolib.Readers.Reader;
      D       : Videolib.Decoders.Decoder;
      F       : Videolib.Frames.Frame;
      S       : Status_Code;
   begin
      Read_Packets (Encode (A), Packets, S);
      Videolib.Readers.Open_Memory (R, Encode (A), Videolib.Readers.Default_Options, Defaults, S);
      Videolib.Decoders.Configure (D, Track_Of (R), GIF, Defaults, S, Workers => 1);
      Check_Status (S, Ok, "configure");
      for K in 1 .. 4 loop
         Videolib.Decoders.Submit (D, Packets (K), S);
         Videolib.Decoders.Receive (D, F, S);
      end loop;
      Check (S = Ok and then Same (F, Want (4), A.Width, A.Height), "fourth frame before the reset");

      --  After a reset the canvas is fresh: the first frame again composes exactly as the first time.
      Videolib.Decoders.Reset (D, S);
      Check_Status (S, Ok, "reset");
      Videolib.Decoders.Submit (D, Packets (1), S);
      Videolib.Decoders.Receive (D, F, S);
      Check (S = Ok and then Same (F, Want (1), A.Width, A.Height), "first frame after the reset, no stale canvas");
      Videolib.Decoders.Submit (D, Packets (2), S);
      Videolib.Decoders.Receive (D, F, S);
      Check (S = Ok and then Same (F, Want (2), A.Width, A.Height), "second frame after the reset");

      --  A frame that depends on earlier ones is refused on a fresh canvas instead of being composed wrongly.
      Videolib.Decoders.Reset (D, S);
      Videolib.Decoders.Submit (D, Packets (2), S);
      Check_Status (S, Malformed, "partial frame on a fresh canvas");
      Check (Has (Videolib.Decoders.Diagnostics (D), Videolib.Diagnostics.Codec_Missing_Reference),
             "missing reference diagnosed");
      Videolib.Decoders.Reset (D, S);
      Videolib.Decoders.Submit (D, Packets (1), S);
      Videolib.Decoders.Receive (D, F, S);
      Check (S = Ok and then Same (F, Want (1), A.Width, A.Height), "recovery from the sync point");
   end Reset_Canvas;

   ----------------------------------------------------------------------------------------------------------
   --  M5-03
   ----------------------------------------------------------------------------------------------------------

   procedure Hostile_Input (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Frames : Frame_Vectors.Vector;
      S      : Status_Code;
      A      : constant Animation := Videolib_Fixtures.GIF_Set.Disposal_Animation;
      Full   : constant Byte_Array := Encode (A);
   begin
      --  A stream cut inside the fourth image: three frames, then Truncated.
      declare
         Packets : Packet_Vectors.Vector;
         Cut     : Byte_Offset;
      begin
         Read_Packets (Full, Packets, S);
         Cut := Byte_Offset (Videolib.Packets.Info (Packets (4)).Source_Offset)
           + Videolib.Packets.Payload (Packets (4))'Length / 2;
         Decode_File (Full (Full'First .. Full'First + Cut - 1), Frames, S);
         Check_Status (S, Truncated, "cut stream");
         Check_Frames (Frames, A, 1, "cut stream (first frames)", Count => 3);
      exception
         when Constraint_Error =>
            Check (False, "cut stream: frames read");
      end;

      --  Image data whose codes stop early inside intact sub-blocks.
      declare
         B : Animation := (Width => 8, Height => 8, Global => Ramp (4), others => <>);
         R : Videolib.Readers.Reader;
         D : Videolib.Decoders.Decoder;
         P : Videolib.Packets.Packet;
      begin
         B.Images.Append (Image'(Width => 8, Height => 8, Pixels => Index_Pattern (8, 8, 4, 1), Truncate_Codes => True,
                           others => <>));
         Videolib.Readers.Open_Memory (R, Encode (B), Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "truncated LZW: open");
         Videolib.Decoders.Configure (D, Track_Of (R), GIF, Defaults, S, Workers => 1);
         Videolib.Readers.Next_Packet (R, P, S);
         Check_Status (S, Ok, "truncated LZW: framing intact");
         Videolib.Decoders.Submit (D, P, S);
         Check (S in Truncated | Malformed, "truncated LZW: refused (" & Status_Code'Image (S) & ")");
         Check (Has (Videolib.Decoders.Diagnostics (D), Videolib.Diagnostics.Gif_Decode_Failed),
                "truncated LZW: diagnosed");
      end;

      --  An oversized logical screen is refused before any allocation.
      declare
         B : Animation := (Width => 3000, Height => 2, Global => Ramp (2), others => <>);
         R : Videolib.Readers.Reader;
      begin
         B.Images.Append (Image'(Width => 1, Height => 1, Pixels => Index_Pattern (1, 1, 2), others => <>));
         Videolib.Readers.Open_Memory (R, Encode (B), Videolib.Readers.Default_Options,
                                       (Defaults with delta Max_Side => 2048), S);
         Check_Status (S, Over_Limit, "logical screen beyond Max_Side");
         Videolib.Readers.Open_Memory (R, Encode (B), Videolib.Readers.Default_Options,
                                       (Defaults with delta Max_Frame_Pixels => 5_000), S);
         Check_Status (S, Over_Limit, "logical screen beyond Max_Frame_Pixels");
      end;

      --  An extension flood: bounded work, bounded retained comments, and correct pixels within the limits.
      declare
         B : Animation := Videolib_Fixtures.GIF_Set.GIF87_Animation;
         R : Videolib.Readers.Reader;
      begin
         B.GIF87 := False;
         B.Flood := 60_000;
         Videolib.Readers.Open_Memory (R, Encode (B), Videolib.Readers.Default_Options,
                                       (Defaults with delta Max_Metadata_Bytes => 4_096), S);
         Check_Status (S, Ok, "flood: open");
         declare
            Info : constant Videolib.Metadata.Media_Info := Videolib.Readers.Inspect (R);
         begin
            Check (Has (Info.Diagnostics, Videolib.Diagnostics.Metadata_Limit), "flood: retention limited");
            Check (Natural (Info.Tags.Length) * 64 <= 4_096, "flood: few comments kept");
         end;
         Decode_File (Encode (B), Frames, S);
         Check_Status (S, End_Of_Stream, "flood: decode");
         Check_Frames (Frames, B, 1, "flood");
         Decode_File (Encode (B), Frames, S, (Defaults with delta Max_Work_Units => 50_000));
         Check_Status (S, Over_Limit, "flood: work limit");
      end;

      --  Cancellation.
      declare
         Token   : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
         Options : Videolib.Readers.Reader_Options := Videolib.Readers.Default_Options;
         R       : Videolib.Readers.Reader;
         D       : Videolib.Decoders.Decoder;
         P       : Videolib.Packets.Packet;
         F       : Videolib.Frames.Frame;
         Decoder_Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      begin
         Options.Token := Token;
         Videolib.Readers.Open_Memory (R, Full, Options, Defaults, S);
         Videolib.Decoders.Configure (D, Track_Of (R), GIF, Defaults, S, Decoder_Token, Workers => 1);
         Videolib.Readers.Next_Packet (R, P, S);
         Videolib.Decoders.Submit (D, P, S);
         Videolib.Decoders.Receive (D, F, S);
         Check_Status (S, Ok, "cancellation: first frame");
         Videolib.Readers.Next_Packet (R, P, S);
         Videolib.Limits.Cancel (Decoder_Token);
         Videolib.Decoders.Submit (D, P, S);
         Check_Status (S, Cancelled, "cancellation: decoder");
         Videolib.Limits.Cancel (Token);
         Videolib.Readers.Next_Packet (R, P, S);
         Check_Status (S, Cancelled, "cancellation: reader");
      end;

      --  giflib's working storage is reserved from the session before decoding: too little is refused, and
      --  nothing stays accounted after Close.
      declare
         Big  : Animation := (Width => 512, Height => 512, Global => Ramp (2), others => <>);
         R    : Videolib.Readers.Reader;
         D    : Videolib.Decoders.Decoder;
         Live, Peak : Byte_Count;
      begin
         Big.Images.Append (Image'(Width => 2, Height => 2, Pixels => Index_Pattern (2, 2, 2), others => <>));
         Videolib.Readers.Open_Memory (R, Encode (Big), Videolib.Readers.Default_Options, Defaults, S);
         Videolib.Decoders.Configure (D, Track_Of (R), GIF, (Defaults with delta Max_Session_Memory => 2_000_000), S,
                                      Workers => 1);
         Check_Status (S, Over_Limit, "memory: reservation beyond the session limit");
         Videolib.Decoders.Configure (D, Track_Of (R), GIF, (Defaults with delta Max_Session_Memory => 8_000_000), S,
                                      Workers => 1);
         Check_Status (S, Ok, "memory: within the limit");
         Videolib.Decoders.Accounting (D, Live, Peak);
         Check (Live >= 512 * 512 * 9 and then Peak <= 8_000_000, "memory: giflib storage accounted");
         Videolib.Decoders.Close (D);
         Videolib.Decoders.Accounting (D, Live, Peak);
         Check (Live = 0, "memory: released on close");
      end;
   end Hostile_Input;

   ----------------------------------------------------------------------------------------------------------
   --  M5-04
   ----------------------------------------------------------------------------------------------------------

   procedure Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      A      : constant Animation := Videolib_Fixtures.GIF_Set.Keyframe_Animation;
      Data   : constant Byte_Array := Encode (A);
      R      : Videolib.Readers.Reader;
      D      : Videolib.Decoders.Decoder;
      Frames : Frame_Vectors.Vector;
      Result : Videolib.Readers.Seek_Result;
      S      : Status_Code;
      Packets : Packet_Vectors.Vector;
      Keys    : constant array (1 .. 8) of Boolean := [True, False, False, True, False, False, False, False];
   begin
      Read_Packets (Data, Packets, S);
      for K in 1 .. 8 loop
         Check (Videolib.Packets.Info (Packets (K)).Keyframe = Keys (K), "sync point flag of frame" & K'Image);
      end loop;

      Videolib.Readers.Open_Memory (R, Data, Videolib.Readers.Default_Options, Defaults, S);
      Videolib.Decoders.Configure (D, Track_Of (R), GIF, Defaults, S, Workers => 1);
      Drain_Reader (R, D, Frames, S);
      Check_Status (S, End_Of_Stream, "first pass");
      Check_Frames (Frames, A, 1, "first pass");

      --  Back to 45 cs: the sync point at or before is frame 3 (30 cs); replay composes frames 3 to 7.
      Videolib.Readers.Seek (R, 1, 450_000_000, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Ok, "seek back");
      Check (Result.Sync_Time.Known and then Result.Sync_Time.Value = 300_000_000, "landed on frame 3");
      Videolib.Decoders.Reset (D, S);
      Frames.Clear;
      Drain_Reader (R, D, Frames, S);
      Check_Status (S, End_Of_Stream, "replay end");
      Check_Frames (Frames, A, 4, "replay from frame 3");
      Check (not Frames.Is_Empty and then Same (Frames.Last_Element, Compose (A).Last_Element, A.Width, A.Height),
             "final frame");

      --  Forward to 25 cs: the next sync point is frame 3.
      Videolib.Readers.Seek (R, 1, 250_000_000, Videolib.Readers.Next_Sync, Result, S);
      Check (S = Ok and then Result.Sync_Time.Value = 300_000_000, "next sync point");
      --  No sync point after 35 cs.
      Videolib.Readers.Seek (R, 1, 350_000_000, Videolib.Readers.Next_Sync, Result, S);
      Check_Status (S, End_Of_Stream, "no sync point after the target");

      --  To the start: everything replays.
      Videolib.Readers.Seek (R, 1, 0, Videolib.Readers.Previous_Sync, Result, S);
      Check_Status (S, Ok, "seek to the start");
      Videolib.Decoders.Reset (D, S);
      Frames.Clear;
      Drain_Reader (R, D, Frames, S);
      Check_Frames (Frames, A, 1, "replay from the start");

      --  A forward-only source reads every frame but cannot seek backwards.
      declare
         Adapter : aliased Chunked_Adapter (Data'Length);
         Source  : aliased Videolib.Sources.Source;
         R2      : Videolib.Readers.Reader;
         D2      : Videolib.Decoders.Decoder;
      begin
         Adapter.Data := Data;
         Adapter.Chunk := 7;
         Videolib.Sources.Open_Adapter (Source, Adapter'Access, (others => <>), Defaults, S);
         Videolib.Readers.Open (R2, Source, Videolib.Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "forward-only open");
         Check (not Videolib.Readers.Inspect (R2).Seekable, "forward-only is not seekable");
         Videolib.Decoders.Configure (D2, Track_Of (R2), GIF, Defaults, S, Workers => 1);
         Frames.Clear;
         Drain_Reader (R2, D2, Frames, S);
         Check_Status (S, End_Of_Stream, "forward-only end");
         Check_Frames (Frames, A, 1, "forward-only");
         Videolib.Readers.Seek (R2, 1, 0, Videolib.Readers.Previous_Sync, Result, S);
         Check_Status (S, Not_Seekable, "forward-only seek");
      end;
   end Seeking;

   procedure Capability_Truth (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check (Videolib.Capabilities.Container_Support (GIF) = Videolib.Capabilities.Verified, "GIF container");
      Check (Videolib.Capabilities.Is_Supported (GIF, GIF_Animation), "GIF animation binding");
      Check (not Videolib.Capabilities.Is_Supported (AVI, GIF_Animation), "no GIF in AVI");
   end Capability_Truth;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Composition'Access,
                        "M5-01 global and local palettes, interlace, transparency and disposal 0 to 3, pixel exact");
      Register_Routine (T, Timing_And_Repetition'Access,
                        "M5-02 zero and nonzero delays, repetition metadata and no-progress protection");
      Register_Routine (T, Reset_Canvas'Access, "M5-02 no stale canvas after reset");
      Register_Routine (T, Hostile_Input'Access,
                        "M5-03 truncated LZW, oversized canvas, extension flood, cancellation, bounded giflib memory");
      Register_Routine (T, Seeking'Access, "M5-04 seeking replays composed frames; final frame and end of stream");
      Register_Routine (T, Capability_Truth'Access, "M5-04 capability table claims the verified GIF binding");
   end Register_Tests;

end Videolib.Testing.Test_GIF;

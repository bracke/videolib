with Ada.Containers.Indefinite_Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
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
with Videolib.Readers.Testing;
with Videolib.Seeking;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.External;
with Videolib_Fixtures.VP8;

package body Videolib.Testing.Test_VP8 is

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Interfaces.Unsigned_64;
   use type Videolib.Decoders.Decoder_State;
   use type Videolib.Seeking.Position_State;
   use type Videolib.Timestamps.Timestamp;
   use type Videolib.Timestamps.Time_Base;
   use type Videolib.Diagnostics.Diagnostic_Code;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Seeking renames Videolib.Seeking;
   package TS renames Videolib.Timestamps;
   package Diag renames Videolib.Diagnostics;
   package Fix renames Videolib_Fixtures.VP8;
   package External renames Videolib_Fixtures.External;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M12 VP8 and IVF"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);
   package Data_Vectors is new Ada.Containers.Indefinite_Vectors (Natural, Byte_Array);

   ------------------------------------------------------------------------------------------------------------
   --  The external conformance corpus (docs/TESTING.md).

   --  VIDEOLIB_VP8_VECTORS, or the directory that fetch_vectors fills.
   function Corpus return String is
     (if Ada.Environment_Variables.Exists ("VIDEOLIB_VP8_VECTORS")
      then Ada.Environment_Variables.Value ("VIDEOLIB_VP8_VECTORS")
      else "fixtures/external/" & External.VP8_Directory);

   --  The corpus is present and equal to the pinned one.
   function Corpus_Ready return Boolean is
     (Ada.Directories.Exists (Corpus) and then External.Mismatches (Corpus, External.VP8_Files) = "");

   procedure Require_Corpus is
   begin
      Check (Ada.Directories.Exists (Corpus),
             "VP8 conformance corpus missing at " & Corpus & " (run fetch_vectors)");
      if Ada.Directories.Exists (Corpus) then
         declare
            Bad : constant String := External.Mismatches (Corpus, External.VP8_Files);
         begin
            Check (Bad = "", "VP8 corpus differs from the pinned commit: " & Bad);
         end;
      end if;
   end Require_Corpus;

   function Load (Path : String) return Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      declare
         Size   : constant Byte_Offset := Byte_Offset (Ada.Streams.Stream_IO.Size (File));
         Result : Byte_Array (1 .. Size);
         Last   : Byte_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result, Last);
         Ada.Streams.Stream_IO.Close (File);
         return Result (1 .. Last);
      end;
   end Load;

   --  The lines of a vector's .md5 file: "digest  name-WxH-NNNN.i420".
   function Lines (Path : String) return String_Vectors.Vector is
      File   : Ada.Text_IO.File_Type;
      Result : String_Vectors.Vector;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, Path);
      while not Ada.Text_IO.End_Of_File (File) loop
         declare
            Line : constant String := Ada.Text_IO.Get_Line (File);
         begin
            if Line'Length >= 32 then
               Result.Append (Line);
            end if;
         end;
      end loop;
      Ada.Text_IO.Close (File);
      return Result;
   end Lines;

   --  "WxH" from a .md5 line's file name.
   function Size_Of (Line : String) return String is
      Dash : constant Natural := Ada.Strings.Fixed.Index (Line, "-", Ada.Strings.Backward);
      Prev : constant Natural := Ada.Strings.Fixed.Index (Line (Line'First .. Dash - 1), "-", Ada.Strings.Backward);
   begin
      return Line (Prev + 1 .. Dash - 1);
   end Size_Of;

   --  MD5 of the visible I420 picture: Y, then U, then V, rows without padding.
   function Frame_Digest (F : Frames.Frame) return String is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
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
      for P in Videolib.Pixel_Formats.Plane_Number range 1 .. 3 loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      return GNAT.MD5.Digest (Context);
   end Frame_Digest;

   function Image (N : Natural) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   function Size_Image (F : Frames.Frame) return String is
     (Image (Frames.Info (F).Visible_Width) & "x" & Image (Frames.Info (F).Visible_Height));

   --  Decode one vector from its file and compare every frame digest and size with its .md5 file. Returns ""
   --  or what differs. Dimension_Changes counts Codec_Dimension_Change warnings.
   function Check_Vector (Path : String; Dimension_Changes : out Natural) return String is
      Want  : constant String_Vectors.Vector := Lines (Path & ".md5");
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;
      Count : Natural := 0;

      function Take_Frames return String is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Count := Count + 1;
            if Count > Natural (Want.Length) then
               return "more frames than digests";
            elsif Frame_Digest (F) /= Ada.Strings.Fixed.Head (Want (Count), 32) then
               return "frame" & Count'Image & " differs";
            elsif Size_Image (F) /= Size_Of (Want (Count)) then
               return "frame" & Count'Image & " is " & Size_Image (F) & ", not " & Size_Of (Want (Count));
            end if;
         end loop;
         return "";
      end Take_Frames;

      function Done return String is
      begin
         declare
            List : constant Diag.Diagnostic_List := Decoders.Diagnostics (D);
         begin
            for I in 1 .. List.Count loop
               if List.Items (I).Code = Diag.Codec_Dimension_Change then
                  Dimension_Changes := Dimension_Changes + 1;
               end if;
            end loop;
         end;
         return (if Count = Natural (Want.Length) then ""
                 else "decoded" & Count'Image & " frames, expected" & Want.Length'Image);
      end Done;
   begin
      Dimension_Changes := 0;
      Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
      if S /= Ok then
         return "open: " & Status_Image (S);
      end if;
      Decoders.Configure (D, Readers.Inspect (R).Tracks.First_Element, IVF, Defaults, S, Workers => 1);
      if S /= Ok then
         return "configure: " & Status_Image (S);
      end if;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Decoders.Submit (D, P, S);
         if S /= Ok then
            return "submit after" & Count'Image & " frames: " & Status_Image (S);
         end if;
         declare
            Bad : constant String := Take_Frames;
         begin
            if Bad /= "" then
               return Bad;
            end if;
         end;
      end loop;
      if S /= End_Of_Stream then
         return "reading: " & Status_Image (S);
      end if;
      Decoders.Drain (D, S);
      declare
         Bad : constant String := Take_Frames;
      begin
         return (if Bad /= "" then Bad else Done);
      end;
   end Check_Vector;

   --  Check every corpus vector whose name starts with one of Prefixes; returns the number checked.
   function Check_Vectors (Prefixes : String_Vectors.Vector; Label : String) return Natural is
      Count : Natural := 0;
      Moves : Natural;
   begin
      for F of External.VP8_Files loop
         declare
            Name : constant String := F.Name.all;
         begin
            if Ada.Strings.Fixed.Tail (Name, 4) = ".ivf"
              and then (for some P of Prefixes => Ada.Strings.Fixed.Head (Name, P'Length) = P)
            then
               Count := Count + 1;
               declare
                  Bad : constant String := Check_Vector (Corpus & "/" & Name, Moves);
               begin
                  Check (Bad = "", Label & ": " & Name & ": " & Bad);
               end;
            end if;
         end;
      end loop;
      return Count;
   end Check_Vectors;

   ------------------------------------------------------------------------------------------------------------
   --  The synthetic streams of Videolib_Fixtures.VP8.

   --  Whether a frame is the picture of packet Index: every luma sample its macroblock's value, chroma 128.
   function Matches (F : Frames.Frame; Kind : Fix.Sequence_Kind; Width, Height : Positive; Index : Natural)
      return Boolean
   is
      use type Videolib.Pixel_Formats.Pixel_Format;
      Grid : constant Fix.Luma_Grid := Fix.Macroblock_Luma (Kind, Width, Height, Index);
      Info : constant Frames.Frame_Info := Frames.Info (F);
   begin
      if Info.Visible_Width /= Width or else Info.Visible_Height /= Height
        or else Info.Layout.Format /= Videolib.Pixel_Formats.YUV420_8
      then
         return False;
      end if;
      for Y in 0 .. Height - 1 loop
         for X in 0 .. Width - 1 loop
            if Frames.Sample (F, 1, X, Y) /= Grid (Y / 16, X / 16) then
               return False;
            end if;
         end loop;
      end loop;
      for Plane in Videolib.Pixel_Formats.Plane_Number range 2 .. 3 loop
         for Y in 0 .. (Height + 1) / 2 - 1 loop
            for X in 0 .. (Width + 1) / 2 - 1 loop
               if Frames.Sample (F, Plane, X, Y) /= 128 then
                  return False;
               end if;
            end loop;
         end loop;
      end loop;
      return True;
   end Matches;

   --  An IVF file of the given frames, frame I at timestamp I * Step (1 ms ticks).
   function IVF_Of (Width, Height : Positive; List : Data_Vectors.Vector; Step : Natural := 40) return Byte_Array is
      B : Videolib_Fixtures.Builder;
   begin
      B.Text ("DKIF");
      B.U16_LE (0);
      B.U16_LE (32);
      B.Text ("VP80");
      B.U16_LE (Width);
      B.U16_LE (Height);
      B.U32_LE (1000);
      B.U32_LE (1);
      B.U32_LE (Interfaces.Unsigned_32 (List.Length));
      B.U32_LE (0);
      for I in List.First_Index .. List.Last_Index loop
         B.U32_LE (Interfaces.Unsigned_32 (Byte_Array'(List (I))'Length));
         B.U64_LE (Interfaces.Unsigned_64 (I * Step));
         B.Bytes (List (I));
      end loop;
      return Videolib_Fixtures.To_Array (B);
   end IVF_Of;

   function Nanoseconds (Value : TS.Timestamp; Base : TS.Time_Base) return Tick is
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Value.Value, Base, TS.Nanoseconds, Result, S);
      Check (S = Ok and then Value.Known, "time known and representable");
      return Result;
   end Nanoseconds;

   function Frame_Time (F : Frames.Frame) return Tick is
     (Nanoseconds (Frames.Info (F).PTS, Frames.Info (F).Time_Base));

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

   procedure Open_Pair
     (R : in out Readers.Reader; D : in out Decoders.Decoder; Data : Byte_Array; Label : String;
      Bounds : Videolib.Limits.Limit_Set := Defaults;
      Token  : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token)
   is
      S : Status_Code;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, S);
      Check_Status (S, Ok, Label & ": open");
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Bounds, S, Token, Workers => 1);
      Check_Status (S, Ok, Label & ": configure");
   end Open_Pair;

   --  Decode a whole stream whose packet I has time Time_Of (I); check each frame against packet I's picture
   --  and that the frames are exactly the shown packets, in order.
   procedure Check_Stream
     (R : in out Readers.Reader; D : in out Decoders.Decoder; Kind : Fix.Sequence_Kind; Width, Height : Positive;
      Time_Of : not null access function (Index : Natural) return Tick; Label : String)
   is
      P     : Videolib.Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;
      Next  : Natural := 0;
      procedure Take is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            while Next <= Fix.Packet_Index'Last and then not Fix.Is_Shown (Kind, Next) loop
               Next := Next + 1;
            end loop;
            if Next > Fix.Packet_Index'Last then
               Check (False, Label & ": a frame after the last shown packet");
               return;
            end if;
            Check (Frame_Time (F) = Time_Of (Next), Label & ": time of frame" & Next'Image);
            Check (Matches (F, Kind, Width, Height, Next), Label & ": picture of packet" & Next'Image);
            Check (Frames.Info (F).Keyframe = Fix.Is_Key (Kind, Next), Label & ": key flag of" & Next'Image);
            Next := Next + 1;
         end loop;
      end Take;
   begin
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         if Videolib.Packets.Info (P).Track = Decoders.Track (D) then
            Decoders.Submit (D, P, S);
            Check_Status (S, Ok, Label & ": submit");
            Take;
         end if;
      end loop;
      Check_Status (S, End_Of_Stream, Label & ": end of input");
      Decoders.Drain (D, S);
      Take;
      Check (Next = Fix.Sequence_Length, Label & ": every shown packet gave one frame");
   end Check_Stream;

   --  Seek to targets around every packet time in every mode and compare with the independent pictures.
   procedure Check_Seeks
     (Data : Byte_Array; Kind : Fix.Sequence_Kind; Width, Height : Positive;
      Time_Of : not null access function (Index : Natural) return Tick; Label : String)
   is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;

      --  The packet a mode should land on for Target, or -1 for End_Of_Stream.
      function Expected (Target : Tick; Mode : Readers.Seek_Mode) return Integer is
         Before, After : Integer := -1;
      begin
         for I in Fix.Packet_Index loop
            if Fix.Is_Shown (Kind, I) then
               if Time_Of (I) < Target then
                  Before := I;
               elsif After < 0 then
                  After := I;
               end if;
            end if;
         end loop;
         case Mode is
            when Readers.Exact_At_Or_After =>
               return After;
            when Readers.Nearest_Frame =>
               if After < 0 then
                  return Before;
               elsif Before < 0 then
                  return After;
               end if;
               return (if Target - Time_Of (Before) <= Time_Of (After) - Target then Before else After);
            when Readers.Previous_Sync =>
               declare
                  Chosen : Integer := -1;
               begin
                  for I in Fix.Packet_Index loop
                     if Fix.Is_Key (Kind, I) and then (Chosen < 0 or else Time_Of (I) <= Target) then
                        Chosen := I;
                     end if;
                  end loop;
                  return Chosen;
               end;
            when Readers.Next_Sync =>
               for I in Fix.Packet_Index loop
                  if Fix.Is_Key (Kind, I) and then Time_Of (I) >= Target then
                     return I;
                  end if;
               end loop;
               return -1;
         end case;
      end Expected;
   begin
      Open_Pair (R, D, Data, Label);
      Check (Readers.Can_Seek (R), Label & ": seekable");
      for Mode in Readers.Seek_Mode loop
         for I in Fix.Packet_Index loop
            for Offset in -1 .. 1 loop
               declare
                  Target : constant Tick := Tick'Max (0, Time_Of (I) + Tick (Offset) * Ms);
                  Want   : constant Integer := Expected (Target, Mode);
                  Tag    : constant String := Label & " " & Mode'Image & Target'Image;
               begin
                  Seeking.Seek_Frame (N, R, D, Target, Mode, F, Result, S);
                  if Want < 0 then
                     Check_Status (S, End_Of_Stream, Tag);
                  else
                     Check_Status (S, Ok, Tag);
                     if S = Ok then
                        Check (Matches (F, Kind, Width, Height, Want), Tag & ": picture of packet" & Want'Image);
                        Check (Result.Actual = TS.At_Tick (Time_Of (Want)), Tag & ": actual time");
                        Check (Seeking.State (N) = Seeking.At_Frame, Tag & ": positioned");
                     end if;
                  end if;
               end;
            end loop;
         end loop;
      end loop;
      Seeking.Seek_Frame (N, R, D, Time_Of (Fix.Packet_Index'Last) + 1000 * Ms, Readers.Exact_At_Or_After, F,
                          Result, S);
      Check_Status (S, End_Of_Stream, Label & ": beyond the end");
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Seeks;

   function IVF_Time (Index : Natural) return Tick is (Tick (Index) * 40 * Ms);

   function Matroska_Time (Index : Natural) return Tick is (Tick (Fix.Millisecond (Index)) * Ms);

   ------------------------------------------------------------------------------------------------------------
   --  M12-01 conformance vectors.

   procedure Conformance (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Failed  : Natural := 0;
      Checked : Natural := 0;
      Moves   : Natural;
   begin
      Require_Corpus;
      if not Corpus_Ready then
         return;
      end if;
      for F of External.VP8_Files loop
         if Ada.Strings.Fixed.Tail (F.Name.all, 4) = ".ivf" then
            Checked := Checked + 1;
            declare
               Bad : constant String := Check_Vector (Corpus & "/" & F.Name.all, Moves);
            begin
               if Bad /= "" then
                  Failed := Failed + 1;
                  Ada.Text_IO.Put_Line (F.Name.all & ": " & Bad);
               end if;
            end;
         end if;
      end loop;
      Check (Checked = 61, "61 vectors in the pinned corpus");
      Check (Failed = 0, Failed'Image & " of" & Checked'Image & " vectors differ");
   end Conformance;

   ------------------------------------------------------------------------------------------------------------
   --  M12-02 references, hidden frames, segmentation, filter, dimension changes, reference errors.

   type Size_Pair is array (1 .. 2) of Positive;
   type Size_List is array (Positive range <>) of Size_Pair;

   procedure References (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Sizes : constant Size_List := [[44, 30], [16, 16], [33, 47]];
   begin
      --  The synthetic sequence: golden and altref refresh, copies golden from last and altref from golden,
      --  a hidden altref-only frame, sign bias, last not refreshed, persistent and frame-local coefficient
      --  probability updates, two and four token partitions with empty ones, skipped macroblocks.
      for Size of Sizes loop
         declare
            R : Readers.Reader;
            D : Decoders.Decoder;
            W : constant Positive := Size (1);
            H : constant Positive := Size (2);
         begin
            Open_Pair (R, D, Fix.IVF_File (Fix.References, W, H, Rate => 1000, Step => 40), "references");
            Check_Stream (R, D, Fix.References, W, H, IVF_Time'Access, "references" & W'Image & H'Image);
         end;
      end loop;
      --  Bitstream versions 1 to 3 change only interpolation and loop filter type, which these streams do
      --  not use.
      for Version in 1 .. 3 loop
         declare
            List : Data_Vectors.Vector;
            R    : Readers.Reader;
            D    : Decoders.Decoder;
         begin
            for I in Fix.Packet_Index loop
               List.Append (Fix.Frame (Fix.References, 44, 30, I, Version));
            end loop;
            Open_Pair (R, D, IVF_Of (44, 30, List), "version" & Version'Image);
            Check_Stream (R, D, Fix.References, 44, 30, IVF_Time'Access, "version" & Version'Image);
         end;
      end loop;

      --  Conformance vectors (feature census of their frame headers): 009 copies golden from last and from
      --  altref, 011 copies altref from last and skips the last refresh, 018 has a hidden frame,
      --  sharpness-1439 refreshes the altref in a hidden frame with altref sign bias.
      Require_Corpus;
      if Corpus_Ready then
         declare
            Names : String_Vectors.Vector;
         begin
            Names.Append ("vp80-00-comprehensive-009");
            Names.Append ("vp80-00-comprehensive-011");
            Names.Append ("vp80-00-comprehensive-018");
            Names.Append ("vp80-05-sharpness-1439");
            Check (Check_Vectors (Names, "references") = 4, "four reference vectors");
         end;
      end if;
   end References;

   procedure Segmentation_And_Filter (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Names : String_Vectors.Vector;
   begin
      Require_Corpus;
      if not Corpus_Ready then
         return;
      end if;
      --  Segment maps and quantiser and filter levels per segment, loop filter deltas and sharpness, the
      --  simple filter (versions 1 to 3: 003, 005, 007) and filter level 0.
      Names.Append ("vp80-03-segmentation-");
      Names.Append ("vp80-05-sharpness-");
      Names.Append ("vp80-00-comprehensive-003");
      Names.Append ("vp80-00-comprehensive-005");
      Names.Append ("vp80-00-comprehensive-007");
      Check (Check_Vectors (Names, "segmentation and filter") = 35, "35 segmentation and filter vectors");
   end Segmentation_And_Filter;

   procedure Dimension_Changes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      List  : Data_Vectors.Vector;
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;
      Sizes : constant Size_List := [[32, 16], [48, 32], [17, 9]];
   begin
      --  Key frames of three sizes, each followed by an inter frame at its size.
      for Size of Sizes loop
         List.Append (Fix.Frame (Fix.Plain, Size (1), Size (2), 0));
         List.Append (Fix.Frame (Fix.Plain, Size (1), Size (2), 1));
      end loop;
      Open_Pair (R, D, IVF_Of (32, 16, List), "dimension change");
      for I in 0 .. 5 loop
         Readers.Next_Packet (R, P, S);
         Check_Status (S, Ok, "packet" & I'Image);
         Decoders.Submit (D, P, S);
         Check_Status (S, Ok, "submit" & I'Image);
         Decoders.Receive (D, F, S);
         Check_Status (S, Ok, "frame" & I'Image);
         if S = Ok then
            Check (Matches (F, Fix.Plain, Sizes (I / 2 + 1) (1), Sizes (I / 2 + 1) (2), I mod 2),
                   "picture and size of frame" & I'Image);
         end if;
      end loop;
      declare
         use type Diag.Severity_Level;
         Changes : Natural := 0;
         List    : constant Diag.Diagnostic_List := Decoders.Diagnostics (D);
      begin
         for I in 1 .. List.Count loop
            if List.Items (I).Code = Diag.Codec_Dimension_Change then
               Check (List.Items (I).Severity = Diag.Warning, "a dimension change is a warning");
               Changes := Changes + 1;
            end if;
         end loop;
         Check (Changes = 2, "two dimension changes reported");
      end;

      --  Conformance vectors whose key frames change size: every frame has the size its digest names.
      Require_Corpus;
      if Corpus_Ready then
         for Name of String_Vectors."&" ("vp80-03-segmentation-1425", "vp80-03-segmentation-1436") loop
            declare
               Moves : Natural;
               Bad   : constant String := Check_Vector (Corpus & "/" & Name & ".ivf", Moves);
            begin
               Check (Bad = "", Name & ": " & Bad);
               Check (Moves > 0, Name & ": the size change is reported");
            end;
         end loop;
      end if;
   end Dimension_Changes;

   procedure Reference_Errors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Key   : constant Byte_Array := Fix.Frame (Fix.Plain, 32, 16, 0);
      Inter : constant Byte_Array := Fix.Frame (Fix.Plain, 32, 16, 1);
      Bad   : Byte_Array := Key;
      List  : Data_Vectors.Vector;
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;

      procedure Next (Want : Status_Code; Label : String; Picture : Integer := -1) is
      begin
         Readers.Next_Packet (R, P, S);
         Check_Status (S, Ok, Label & ": packet");
         Decoders.Submit (D, P, S);
         Check_Status (S, Want, Label);
         if Want = Ok then
            Decoders.Receive (D, F, S);
            Check (S = Ok and then Matches (F, Fix.Plain, 32, 16, Picture), Label & ": picture");
         else
            Check (Decoders.State (D) = Decoders.Failed, Label & ": decoder failed");
         end if;
      end Next;

      function Has (Code : Diag.Diagnostic_Code) return Boolean is
        (Diag.Contains (Decoders.Diagnostics (D), Code));

      procedure Reset is
      begin
         Decoders.Reset (D, S);
         Check_Status (S, Ok, "reset");
      end Reset;
   begin
      Bad (Bad'First + 3) := 0;                      --  break the start code
      List.Append (Inter);
      List.Append (Key);
      List.Append (Inter);
      List.Append (Inter);
      List.Append (Bad);
      List.Append (Inter);
      List.Append (Key);
      List.Append (Inter);
      Open_Pair (R, D, IVF_Of (32, 16, List), "reference errors");
      Next (Malformed, "an inter frame first");
      Check (Has (Diag.Codec_Missing_Reference), "missing reference reported");
      Reset;
      Next (Ok, "the key frame after reset", 0);
      Next (Ok, "the inter frame after it", 1);
      Reset;
      Next (Malformed, "an inter frame after reset");
      Reset;
      Next (Malformed, "a key frame without its start code");
      Check (Has (Diag.Codec_Bad_Bitstream), "bad start code reported");
      Reset;
      Next (Malformed, "an inter frame after a failed key frame");
      Reset;
      Next (Ok, "the next key frame", 0);
      Next (Ok, "and its inter frame", 1);
   end Reference_Errors;

   ------------------------------------------------------------------------------------------------------------
   --  M12-03 IVF and Matroska/WebM integration.

   procedure IVF_Times (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Base : constant Interfaces.Unsigned_64 := 2 ** 33 + 5;
      Data : constant Byte_Array := Fix.IVF_File (Fix.Plain, 44, 30, Rate => 30_000, Scale => 1001, Base => Base);
      R    : Readers.Reader;
      D    : Decoders.Decoder;
      P    : Videolib.Packets.Packet;
      F    : Frames.Frame;
      S    : Status_Code;
   begin
      Open_Pair (R, D, Data, "IVF times");
      declare
         Track : constant Videolib.Tracks.Track_Info := Video_Track (R);
      begin
         Check (Readers.Container (R) = IVF, "IVF container");
         Check (Track.Codec = VP8 and then Ada.Strings.Unbounded.To_String (Track.Codec_Tag) = "VP80", "VP80");
         Check (Track.Time_Base = TS.Make (1001, 30_000), "time base is scale / rate seconds");
         Check (Track.Video.Rate_Known and then Track.Video.Frame_Rate = (30_000, 1001), "frame rate");
         Check (Track.Video.Size_Known and then Track.Video.Coded_Width = 44 and then Track.Video.Coded_Height = 30,
                "header size");
         Check (Track.Count_Known and then Track.Packet_Count = 12, "frame count");
         Check (Track.Support = Ok, "supported");
      end;
      for I in Fix.Packet_Index loop
         Readers.Next_Packet (R, P, S);
         Check_Status (S, Ok, "packet" & I'Image);
         declare
            Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
         begin
            Check (Info.PTS = TS.At_Tick (Tick (Base) + Tick (I)) and then Info.DTS = Info.PTS,
                   "64-bit timestamp of packet" & I'Image);
            Check (Info.Time_Base = TS.Make (1001, 30_000), "packet time base");
            Check (Info.Keyframe = Fix.Is_Key (Fix.Plain, I) and then Info.Random_Access = Info.Keyframe,
                   "key flag of packet" & I'Image);
            Check (Info.Index_Known and then Info.Sample_Index = Natural_64 (I), "sample index");
            Check (Info.Offset_Known, "offset known");
         end;
         Decoders.Submit (D, P, S);
         Decoders.Receive (D, F, S);
         Check (S = Ok and then Frames.Info (F).PTS = TS.At_Tick (Tick (Base) + Tick (I))
                and then Frames.Info (F).Time_Base = TS.Make (1001, 30_000), "frame time" & I'Image);
      end loop;
      Readers.Next_Packet (R, P, S);
      Check_Status (S, End_Of_Stream, "end");
      Readers.Close (R);

      --  A timestamp beyond the signed 64-bit range.
      declare
         Big : constant Byte_Array := Fix.IVF_File (Fix.Plain, 44, 30, Base => 2 ** 63, First => 0, Last => 1);
      begin
         Readers.Open_Memory (R, Big, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "open with a huge timestamp");
         Readers.Next_Packet (R, P, S);
         Check_Status (S, Malformed, "timestamp beyond the range");
         Readers.Close (R);
      end;

      --  No frame count; a header longer than 32 bytes.
      declare
         Plain  : constant Byte_Array := Fix.IVF_File (Fix.Plain, 44, 30, Rate => 1000, Step => 40);
         Counts : Byte_Array := Plain;
         Longer : Byte_Array (1 .. Plain'Length + 8) := [others => 16#EE#];
         D2     : Decoders.Decoder;
         D3     : Decoders.Decoder;
      begin
         Counts (Counts'First + 24 .. Counts'First + 27) := [0, 0, 0, 0];
         Open_Pair (R, D2, Counts, "no frame count");
         Check (not Video_Track (R).Count_Known, "count unknown");
         Check_Stream (R, D2, Fix.Plain, 44, 30, IVF_Time'Access, "no frame count");
         Readers.Close (R);
         Longer (1 .. 32) := Plain (Plain'First .. Plain'First + 31);
         Longer (7) := 40;
         Longer (41 .. Longer'Last) := Plain (Plain'First + 32 .. Plain'Last);
         Open_Pair (R, D3, Longer, "40-byte header");
         Check_Stream (R, D3, Fix.Plain, 44, 30, IVF_Time'Access, "40-byte header");
      end;
   end IVF_Times;

   procedure IVF_Seeking (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Kind in Fix.Sequence_Kind loop
         Check_Seeks (Fix.IVF_File (Kind, 44, 30, Rate => 1000, Step => 40), Kind, 44, 30, IVF_Time'Access,
                      "IVF " & Kind'Image);
      end loop;
   end IVF_Seeking;

   procedure Matroska_Bindings (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Doc of String_Vectors."&" ("webm", "matroska") loop
         for Kind in Fix.Sequence_Kind loop
            declare
               Data  : constant Byte_Array := Fix.Matroska_File (Kind, 48, 32, Doc);
               Label : constant String := Doc & " " & Kind'Image;
               R     : Readers.Reader;
               D     : Decoders.Decoder;
            begin
               Open_Pair (R, D, Data, Label);
               Check (Readers.Container (R) = (if Doc = "webm" then WebM else Matroska), Label & ": container");
               Check (Video_Track (R).Codec = VP8 and then Video_Track (R).Support = Ok, Label & ": VP8 track");
               Check_Stream (R, D, Kind, 48, 32, Matroska_Time'Access, Label);
               Readers.Close (R);
               Check_Seeks (Data, Kind, 48, 32, Matroska_Time'Access, Label);
            end;
         end loop;
      end loop;
   end Matroska_Bindings;

   procedure Partial_Input (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Byte_Array := Fix.IVF_File (Fix.References, 44, 30, Rate => 1000, Step => 40);
   begin
      for Chunk of Size_Pair'[1, 7] loop
         declare
            A   : aliased Chunked_Adapter (Data'Length);
            Src : aliased Videolib.Sources.Source;
            R   : Readers.Reader;
            D   : Decoders.Decoder;
            N   : Seeking.Navigator;
            F   : Frames.Frame;
            Res : Readers.Seek_Result;
            S   : Status_Code;
         begin
            A.Data := Data;
            A.Chunk := Byte_Offset (Chunk);
            Videolib.Sources.Open_Adapter (Src, A'Access, (others => <>), Defaults, S);
            Readers.Open (R, Src, Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, "forward-only open, reads of" & Chunk'Image);
            Check (not Readers.Can_Seek (R), "forward-only input is not seekable");
            Decoders.Configure (D, Video_Track (R), IVF, Defaults, S, Workers => 1);
            Check_Stream (R, D, Fix.References, 44, 30, IVF_Time'Access, "reads of" & Chunk'Image);
            Seeking.Seek_Frame (N, R, D, 0, Readers.Exact_At_Or_After, F, Res, S);
            Check_Status (S, Not_Seekable, "no seeking without a seekable source");
         end;
      end loop;
   end Partial_Input;

   procedure Truncation_And_Versions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data   : constant Byte_Array := Fix.IVF_File (Fix.Plain, 32, 16, Rate => 1000, Step => 40);
      First  : constant Byte_Offset := Data'First;
      Size_0 : constant Byte_Offset :=
        Byte_Offset (Data (First + 32)) + 256 * Byte_Offset (Data (First + 33));
      Second : constant Byte_Offset := First + 32 + 12 + Size_0;          --  the second frame header
      R      : Readers.Reader;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;

      procedure Expect_Open (Bytes : Byte_Array; Want : Status_Code; Label : String) is
      begin
         Readers.Open_Memory (R, Bytes, Readers.Default_Options, Defaults, S);
         Check_Status (S, Want, Label);
         Check (S in Ok | Unknown_Format or else Diag.Contains (Readers.Diagnostics (R), Diag.Ivf_Bad_Header),
                Label & ": reported");
         Readers.Close (R);
      end Expect_Open;

      procedure Expect_Cut (Length : Byte_Offset; Label : String) is
      begin
         Readers.Open_Memory (R, Data (First .. First + Length - 1), Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, Label & ": open");
         Readers.Next_Packet (R, P, S);
         Check_Status (S, Ok, Label & ": the whole first frame");
         Readers.Next_Packet (R, P, S);
         Check_Status (S, Truncated, Label);
         Readers.Close (R);
      end Expect_Cut;
   begin
      Expect_Open (Data (First .. First + 30), Truncated, "a 31-byte file header");
      declare
         V : Byte_Array := Data;
      begin
         V (First + 4) := 1;
         Expect_Open (V, Unsupported_Feature, "IVF version 1");
         V := Data;
         V (First + 6) := 31;
         Expect_Open (V, Unknown_Format, "header length 31 is not IVF");
         V := Data;
         V (First + 16 .. First + 19) := [0, 0, 0, 0];
         Expect_Open (V, Malformed, "rate 0");
         V := Data;
         V (First + 8 .. First + 11) := [16#58#, 16#56#, 16#49#, 16#44#];
         Readers.Testing.Accept_Any_Tracks (R);
         Readers.Open_Memory (R, V, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "unknown FourCC: open");
         Check (Readers.Inspect (R).Tracks.First_Element.Codec = Unknown_Codec
                and then Readers.Inspect (R).Tracks.First_Element.Support = Unsupported_Codec, "not claimed");
         Check (Diag.Contains (Readers.Diagnostics (R), Diag.Ivf_Bad_Header), "unknown FourCC reported");
         Readers.Close (R);
      end;
      Expect_Cut (Second - First + 5, "a cut frame header");
      Expect_Cut (Second - First + 12 + 3, "a cut frame");

      --  VP8 bitstream versions 4 to 7 are reserved.
      for Version in 4 .. 7 loop
         declare
            List : Data_Vectors.Vector;
            D    : Decoders.Decoder;
         begin
            List.Append (Fix.Frame (Fix.Plain, 32, 16, 0, Version));
            Open_Pair (R, D, IVF_Of (32, 16, List), "version" & Version'Image);
            Readers.Next_Packet (R, P, S);
            Decoders.Submit (D, P, S);
            Check_Status (S, Unsupported_Profile, "version" & Version'Image);
            Check (Diag.Contains (Decoders.Diagnostics (D), Diag.Codec_Unsupported_Tool), "reserved version noted");
            Readers.Close (R);
         end;
      end loop;
   end Truncation_And_Versions;

   ------------------------------------------------------------------------------------------------------------
   --  M12-04 malformed input, corruption, cancellation and limits.

   --  Decode Prefix (decoded normally) then Last; the status of Last and the decoder's diagnostics.
   procedure Try_Last
     (Prefix : Data_Vectors.Vector; Last : Byte_Array; Status : out Status_Code;
      Diags  : out Diag.Diagnostic_List; Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      List : Data_Vectors.Vector := Prefix;
      R    : Readers.Reader;
      D    : Decoders.Decoder;
      P    : Videolib.Packets.Packet;
      F    : Frames.Frame;
      S    : Status_Code;
   begin
      List.Append (Last);
      Open_Pair (R, D, IVF_Of (44, 30, List), "prefix", Bounds);
      for I in Prefix.First_Index .. Prefix.Last_Index loop
         Readers.Next_Packet (R, P, S);
         Decoders.Submit (D, P, S);
         Check_Status (S, Ok, "prefix packet" & I'Image);
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
         end loop;
      end loop;
      Readers.Next_Packet (R, P, S);
      Check_Status (S, Ok, "last packet read");
      Decoders.Submit (D, P, Status);
      Diags := Decoders.Diagnostics (D);
   end Try_Last;

   procedure Malformed_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      None   : Data_Vectors.Vector;
      Before : Data_Vectors.Vector;
      Key    : constant Byte_Array := Fix.Frame (Fix.References, 44, 30, 0);
      S      : Status_Code;
      L      : Diag.Diagnostic_List;

      function Part_0 (F : Byte_Array) return Byte_Offset is
        ((Byte_Offset (F (F'First)) + 256 * Byte_Offset (F (F'First + 1)) + 65_536 * Byte_Offset (F (F'First + 2)))
         / 32);

      procedure Expect (Prefix : Data_Vectors.Vector; Frame : Byte_Array; Want : Status_Code;
                        Code : Diag.Diagnostic_Code; Label : String;
                        Bounds : Videolib.Limits.Limit_Set := Defaults) is
      begin
         Try_Last (Prefix, Frame, S, L, Bounds);
         Check_Status (S, Want, Label);
         Check (Diag.Contains (L, Code), Label & ": diagnostic " & Code'Image);
      end Expect;
   begin
      Expect (None, Key (Key'First .. Key'First + 1), Malformed, Diag.Codec_Bad_Bitstream, "a 2-byte frame");
      Expect (None, Key (Key'First .. Key'First + 8), Malformed, Diag.Codec_Bad_Bitstream, "a cut key header");
      declare
         V : Byte_Array := Key;
      begin
         V (V'First + 2) := 16#FF#;                     --  first partition size beyond the frame
         Expect (None, V, Malformed, Diag.Codec_Bad_Bitstream, "first partition too large");
         V := Key;
         V (V'First + 6 .. V'First + 7) := [0, 0];
         Expect (None, V, Malformed, Diag.Codec_Bad_Bitstream, "zero width");
         V := Key;
         V (V'First + 6 .. V'First + 7) := [16#FF#, 16#3F#];
         Expect (None, V, Over_Limit, Diag.Generic_Limit, "width 16383");
         --  A coded value no bool encoder can produce (found by fuzz_video: it grew without bound).
         V := Key;
         V (V'First + 10 .. V'First + 11) := [16#FF#, 16#FF#];
         Expect (None, V, Malformed, Diag.Codec_Bad_Bitstream, "first partition starting at FF FF");
      end;
      declare
         Small : Videolib.Limits.Limit_Set := Defaults;
      begin
         Small.Max_Side := 40;
         Expect (None, Key, Over_Limit, Diag.Generic_Limit, "wider than Max_Side", Small);
         Small := Defaults;
         Small.Max_Frame_Pixels := 44 * 30 - 1;
         Expect (None, Key, Over_Limit, Diag.Generic_Limit, "more than Max_Frame_Pixels", Small);
         Small := Defaults;
         Small.Max_Reference_Frames := 2;
         Expect (None, Key, Over_Limit, Diag.Generic_Limit, "three references beyond the limit", Small);
         Small := Defaults;
         Small.Max_Session_Memory := 8192;
         Expect (None, Key, Over_Limit, Diag.Generic_Limit, "frame buffers beyond the memory budget", Small);
      end;

      --  Packet 8 has four token partitions: three 3-byte sizes after the first partition.
      for I in 0 .. 7 loop
         Before.Append (Fix.Frame (Fix.References, 44, 30, I));
      end loop;
      declare
         Eight : constant Byte_Array := Fix.Frame (Fix.References, 44, 30, 8);
         Table : constant Byte_Offset := Eight'First + 3 + Part_0 (Eight);
         V     : Byte_Array := Eight;
      begin
         Try_Last (Before, Eight, S, L);
         Check_Status (S, Ok, "packet 8 itself");
         Expect (Before, Eight (Eight'First .. Table + 4), Truncated, Diag.Codec_Bad_Bitstream,
                 "partition sizes cut");
         V (Table .. Table + 2) := [16#FF#, 16#FF#, 16#00#];
         Expect (Before, V, Truncated, Diag.Codec_Bad_Bitstream, "a partition size beyond the frame");
      end;
   end Malformed_Frames;

   --  A deterministic generator for the corruption runs.
   type Random is record
      State : Interfaces.Unsigned_64 := 16#9E37_79B9_7F4A_7C15#;
   end record;

   procedure Draw (G : in out Random; Bound : Positive; Value : out Natural) is
   begin
      G.State := G.State * 6_364_136_223_846_793_005 + 1_442_695_040_888_963_407;
      Value := Natural (Interfaces.Shift_Right (G.State, 33) mod Interfaces.Unsigned_64 (Bound));
   end Draw;

   --  Decode a mutated stream to its end: every failed packet must carry a reported failure status, and the
   --  decoder is reset and goes on.
   procedure Decode_Mutated (Data : Byte_Array; Frames_Seen : in out Natural; Failures : in out Natural) is
      R : Readers.Reader;
      D : Decoders.Decoder;
      P : Videolib.Packets.Packet;
      F : Frames.Frame;
      S : Status_Code;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      if S /= Ok then
         return;
      end if;
      Decoders.Configure (D, Readers.Inspect (R).Tracks.First_Element, IVF, Defaults, S, Workers => 1);
      if S /= Ok then
         return;
      end if;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Decoders.Submit (D, P, S);
         if S = Ok then
            loop
               Decoders.Receive (D, F, S);
               exit when S /= Ok;
               Frames_Seen := Frames_Seen + 1;
            end loop;
         else
            Check (S in Malformed | Truncated | Unsupported_Profile | Over_Limit,
                   "corrupted packet: " & Status_Image (S));
            Check (Decoders.Diagnostics (D).Count > 0, "a failure is reported");
            Failures := Failures + 1;
            Decoders.Reset (D, S);
            Check_Status (S, Ok, "reset after a failure");
         end if;
      end loop;
   end Decode_Mutated;

   procedure Corruption (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      G        : Random;
      Seen     : Natural := 0;
      Failures : Natural := 0;
      Sources  : Data_Vectors.Vector;
   begin
      Sources.Append (Fix.IVF_File (Fix.References, 44, 30));
      Sources.Append (Fix.IVF_File (Fix.Plain, 33, 17));
      --  Real streams with motion vectors, split macroblocks, all intra modes and eight partitions.
      Require_Corpus;
      if Corpus_Ready then
         Sources.Append (Load (Corpus & "/vp80-00-comprehensive-007.ivf"));
         Sources.Append (Load (Corpus & "/vp80-02-inter-1418.ivf"));
         Sources.Append (Load (Corpus & "/vp80-01-intra-1416.ivf"));
         Sources.Append (Load (Corpus & "/vp80-03-segmentation-1410.ivf"));
      end if;
      for Original of Sources loop
         for Round in 1 .. 60 loop
            declare
               V     : Byte_Array := Original;
               Flips : Natural;
               Pick  : Natural;
               Mask  : Natural;
            begin
               --  Corrupt frame data, never the 32-byte file header.
               Draw (G, 8, Flips);
               for I in 0 .. Flips loop
                  Draw (G, V'Length - 32, Pick);
                  Draw (G, 255, Mask);
                  V (V'First + 32 + Byte_Offset (Pick)) :=
                    V (V'First + 32 + Byte_Offset (Pick)) xor Ada.Streams.Stream_Element (Mask + 1);
               end loop;
               Decode_Mutated (V, Seen, Failures);
            end;
         end loop;
      end loop;
      Check (Seen > 0 and then Failures > 0, "corruption gave both frames and reported failures");
   end Corruption;

   procedure Cancellation_And_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data  : constant Byte_Array := Fix.IVF_File (Fix.Plain, 44, 30);
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      D2    : Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      S     : Status_Code;
      Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Small : Videolib.Limits.Limit_Set := Defaults;
   begin
      Open_Pair (R, D, Data, "cancellation", Token => Token);
      Readers.Next_Packet (R, P, S);
      Videolib.Limits.Cancel (Token);
      Decoders.Submit (D, P, S);
      Check_Status (S, Cancelled, "a cancelled decode");
      Readers.Close (R);

      Small.Max_Work_Units := 1_000;
      Open_Pair (R, D2, Data, "work limit", Small);
      Readers.Next_Packet (R, P, S);
      Decoders.Submit (D2, P, S);
      Check_Status (S, Over_Limit, "a decode beyond the work limit");

      --  Claims: exactly the verified bindings.
      Check (Videolib.Capabilities.Is_Supported (IVF, VP8), "IVF VP8");
      Check (Videolib.Capabilities.Is_Supported (WebM, VP8), "WebM VP8");
      Check (Videolib.Capabilities.Is_Supported (Matroska, VP8), "Matroska VP8");
      Check (Videolib.Capabilities.Is_Supported (AVI, VP8), "AVI VP8 is claimed");
      Check (Videolib.Capabilities.Is_Supported (AVI, VP9) = Build_Options.Patented, "AVI VP9 claimed when built in");
      Check (Videolib.Capabilities.Verified_Profile (IVF, VP8) /= "", "VP8 profile described");
   end Cancellation_And_Limits;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Conformance'Access, "M12-01 every VP8 test vector decodes to its frame digests");
      Register_Routine (T, References'Access,
                        "M12-02 golden and altref refresh and copies, hidden frames, probability persistence");
      Register_Routine (T, Segmentation_And_Filter'Access, "M12-02 segmentation and loop filter vectors");
      Register_Routine (T, Dimension_Changes'Access, "M12-02 dimension changes at key frames");
      Register_Routine (T, Reference_Errors'Access, "M12-02 missing and broken references, recovery after reset");
      Register_Routine (T, IVF_Times'Access, "M12-03 IVF time base, 64-bit timestamps and header rules");
      Register_Routine (T, IVF_Seeking'Access, "M12-03 exact IVF seeking in every mode");
      Register_Routine (T, Matroska_Bindings'Access, "M12-03 VP8 in WebM and Matroska: times and exact seeking");
      Register_Routine (T, Partial_Input'Access, "M12-03 forward-only partial reads");
      Register_Routine (T, Truncation_And_Versions'Access, "M12-03 truncated IVF and unsupported versions");
      Register_Routine (T, Malformed_Frames'Access, "M12-04 malformed frames, partition bounds and limits");
      Register_Routine (T, Corruption'Access, "M12-04 corrupted entropy and motion data are reported");
      Register_Routine (T, Cancellation_And_Limits'Access, "M12-04 cancellation, work limits and claims");
   end Register_Tests;

end Videolib.Testing.Test_VP8;

with Zlib;
with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with GNAT.MD5;
with Interfaces;
with Jpeglib;
with Jpeglib.Decoding;
with Jpeglib.Images;
with Jpeglib.Results;
with Jpeglib.Streams;
with Videolib.Capabilities;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Readers.Testing;
with Videolib.Seeking;
with Videolib.Sources;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.JSON;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.External;
with Videolib_Fixtures.JPEG;
with Videolib_Fixtures.MP4;
with Videolib_Fixtures.MP4_Set;

package body Videolib.Testing.Test_MP4 is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Timestamps.Timestamp;
   use type Videolib.Tracks.Track_Kind;
   use type Videolib.Frames.Orientation;
   use type Videolib.Packets.Payload_Framing;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Playback.Playback_State;
   use type Videolib.Tracks.Byte_Vectors.Vector;
   use type Videolib_Fixtures.Byte_Vectors.Vector;
   use type Videolib.Timestamps.Time_Base;
   use type Videolib.Colour.Matrix_Coefficients;
   use type Videolib.Colour.Value_Source;
   use type Videolib.Colour.Colour_Primaries;
   use type Videolib.Colour.Colour_Range;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Seeking renames Videolib.Seeking;
   package TS renames Videolib.Timestamps;
   package Diag renames Videolib.Diagnostics;
   package External renames Videolib_Fixtures.External;
   package F4 renames Videolib_Fixtures.MP4;
   package JS renames Videolib.Testing.JSON;
   subtype Builder is Videolib_Fixtures.Builder;

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M7 and M17 ISO BMFF, MP4, QuickTime and fragments"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   function Image (N : Long_Long_Integer) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Left));

   ------------------------------------------------------------------------------------------------------------
   --  Building fixtures

   --  Deterministic sample bytes.
   function Payload (Seed, Size : Natural) return Builder is
      B : Builder;
   begin
      for I in 0 .. Size - 1 loop
         B.U8 ((Seed * 31 + I * 7 + 3) mod 256);
      end loop;
      return B;
   end Payload;

   function Smp (Data : Builder; Duration : Natural := 1; Composition : Integer := 0; Sync : Boolean := True)
      return F4.Sample is ((Data => Data, Duration => Duration, Composition => Composition, Sync => Sync));

   function Pattern (Values : String) return F4.Count_Vectors.Vector is
      Result : F4.Count_Vectors.Vector;
      First  : Positive := Values'First;
   begin
      for I in Values'Range loop
         if Values (I) = ' ' or else I = Values'Last then
            Result.Append (Positive'Value (Values (First .. (if Values (I) = ' ' then I - 1 else I))));
            First := I + 1;
         end if;
      end loop;
      return Result;
   end Pattern;

   function To_Builder (Data : Byte_Array) return Builder is
      B : Builder;
   begin
      B.Bytes (Data);
      return B;
   end To_Builder;

   --  A video track of Count samples with sizes from Size_Of.
   function Video_Spec
     (Count     : Positive;
      Size_Of   : not null access function (I : Positive) return Natural;
      Scale     : Positive := 90_000;
      Duration  : Positive := 3_000;
      Sync_Each : Positive := 5;
      Entry_Box : Builder := F4.Visual_Entry ("jpeg", 16, 8)) return F4.Track_Spec
   is
      T : F4.Track_Spec;
   begin
      T.Handler := "vide";
      T.Sample_Entry := Entry_Box;
      T.Timescale := Scale;
      for I in 1 .. Count loop
         T.Samples.Append (Smp (Payload (I, Size_Of (I)), Duration, Sync => (I - 1) mod Sync_Each = 0));
      end loop;
      return T;
   end Video_Spec;

   function Audio_Spec (Count : Positive; Number : Positive := 2) return F4.Track_Spec is
      T : F4.Track_Spec;
   begin
      T.Handler := "soun";
      T.Sample_Entry := F4.Sound_Entry ("sowt", 2, 16, 48_000);
      T.Timescale := 48_000;
      T.Number := Number;
      T.Chunks := Pattern ("5");
      for I in 1 .. Count loop
         T.Samples.Append (Smp (Payload (1000 + I, 5 + I mod 9), 1024));
      end loop;
      return T;
   end Audio_Spec;

   function Movie (Tracks : F4.Track_Vectors.Vector; Brand : String := "isom"; Moov_First : Boolean := True)
      return F4.Movie_Spec
   is
      M : F4.Movie_Spec;
   begin
      M.Brand := Brand;
      M.Moov_First := Moov_First;
      M.Tracks := Tracks;
      return M;
   end Movie;

   function One (T : F4.Track_Spec) return F4.Track_Vectors.Vector is
      V : F4.Track_Vectors.Vector;
   begin
      V.Append (T);
      return V;
   end One;

   function Two (A, B : F4.Track_Spec) return F4.Track_Vectors.Vector is
      V : F4.Track_Vectors.Vector;
   begin
      V.Append (A);
      V.Append (B);
      return V;
   end Two;

   function Small_Size (I : Positive) return Natural is (10 + (I * 37) mod 200);
   function Tiny_Size (I : Positive) return Natural is (1 + I mod 13);
   function Fixed_Size (I : Positive) return Natural is (12 + 0 * I);

   --  A simple one-track movie of six samples.
   function Simple (Moov_First : Boolean := False) return F4.Fixture is
      T : F4.Track_Spec := Video_Spec (6, Small_Size'Access, Sync_Each => 3);
   begin
      T.Chunks := Pattern ("2");
      return F4.Build (Movie (One (T), Moov_First => Moov_First));
   end Simple;

   ------------------------------------------------------------------------------------------------------------
   --  Byte surgery on built files

   procedure Put_32 (File : in out Builder; Position : Natural; Value : Interfaces.Unsigned_32) is
   begin
      File.Patch_U32_BE (Position, Value);
   end Put_32;

   function Get_32 (File : Builder; Position : Natural) return Natural is
     (Natural (File.Data.Element (Position)) * 2 ** 24 + Natural (File.Data.Element (Position + 1)) * 2 ** 16
      + Natural (File.Data.Element (Position + 2)) * 2 ** 8 + Natural (File.Data.Element (Position + 3)));

   --  Insert Extra at the end of the box at Path and grow that box and each of its ancestors on the path.
   function Insert_Into (File : Builder; Path : String; Extra : Builder) return Builder is
      Result : Builder;
      Target : constant Natural := F4.Find (File, Path);
      Finish : constant Natural := Target + Get_32 (File, Target);
   begin
      for I in 0 .. Finish - 1 loop
         Result.U8 (Natural (File.Data.Element (I)));
      end loop;
      Result.Append (Extra);
      for I in Finish .. Videolib_Fixtures.Length (File) - 1 loop
         Result.U8 (Natural (File.Data.Element (I)));
      end loop;
      --  Every box on the path grows by the inserted length.
      declare
         Prefix_End : Natural := Path'First;
      begin
         loop
            while Prefix_End <= Path'Last and then Path (Prefix_End) /= '/' loop
               Prefix_End := Prefix_End + 1;
            end loop;
            declare
               Position : constant Natural := F4.Find (File, Path (Path'First .. Prefix_End - 1));
            begin
               Put_32 (Result, Position,
                       Interfaces.Unsigned_32 (Get_32 (File, Position) + Videolib_Fixtures.Length (Extra)));
            end;
            exit when Prefix_End > Path'Last;
            Prefix_End := Prefix_End + 1;
         end loop;
      end;
      return Result;
   end Insert_Into;

   ------------------------------------------------------------------------------------------------------------
   --  Reading

   type Got_Packet is record
      Info : Videolib.Packets.Packet_Info;
      Data : Builder;
   end record;

   package Got_Vectors is new Ada.Containers.Vectors (Positive, Got_Packet);

   procedure Select_All (R : in out Readers.Reader) is
      All_Tracks : Videolib.Tracks.Track_Id_Vectors.Vector;
      S          : Status_Code;
   begin
      for T of Readers.Inspect (R).Tracks loop
         All_Tracks.Append (T.Id);
      end loop;
      Readers.Select_Tracks (R, All_Tracks, S);
      Check_Status (S, Ok, "select every track");
   end Select_All;

   procedure Drain_Packets (R : in out Readers.Reader; Got : out Got_Vectors.Vector; Final : out Status_Code) is
      P : Videolib.Packets.Packet;
   begin
      Got.Clear;
      loop
         Readers.Next_Packet (R, P, Final);
         exit when Final /= Ok;
         Got.Append (Got_Packet'(Info => Videolib.Packets.Info (P), Data => To_Builder (Videolib.Packets.Payload (P))));
      end loop;
   end Drain_Packets;

   --  Open Data, select every track and read every packet.
   procedure Read_All
     (Data   : Byte_Array;
      Got    : out Got_Vectors.Vector;
      Info   : out Videolib.Metadata.Media_Info;
      Opened : out Status_Code;
      Final  : out Status_Code;
      Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      R : Readers.Reader;
   begin
      Got.Clear;
      Final := Ok;
      Readers.Testing.Accept_Any_Tracks (R);
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, Opened);
      Info := Readers.Inspect (R);
      Info.Diagnostics := Readers.Diagnostics (R);
      if Opened /= Ok then
         return;
      end if;
      Select_All (R);
      Drain_Packets (R, Got, Final);
      Info.Diagnostics := Readers.Diagnostics (R);
      Readers.Close (R);
   end Read_All;

   function Has (List : Diag.Diagnostic_List; Code : Diag.Diagnostic_Code) return Boolean
     renames Diag.Contains;

   --  Every delivered packet equals the fixture's, in order.
   procedure Compare (Fix : F4.Fixture; Got : Got_Vectors.Vector; Label : String) is
   begin
      Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Fix.Packets.Length), Label & ": packet count");
      for I in 1 .. Natural'Min (Natural (Got.Length), Natural (Fix.Packets.Length)) loop
         declare
            E : constant F4.Expected_Packet := Fix.Packets (I);
            G : constant Videolib.Packets.Packet_Info := Got (I).Info;
            At_I : constant String := Label & ": packet" & I'Image;
         begin
            if G.Track /= Track_Id (E.Track) or else not G.Offset_Known or else G.Source_Offset /= Byte_Count (E.Offset)
              or else G.Sample_Index /= Natural_64 (E.Index) or else G.PTS /= TS.At_Tick (Tick (E.PTS))
              or else G.DTS /= TS.At_Tick (Tick (E.DTS)) or else G.Duration /= TS.At_Tick (Tick (E.Duration))
              or else G.Keyframe /= E.Key or else G.Random_Access /= E.Key
              or else Got (I).Data.Data /= E.Data.Data
            then
               Check (False, At_I & " differs: track" & G.Track'Image & " offset" & G.Source_Offset'Image
                      & " want" & E.Offset'Image & " pts " & Image (Long_Long_Integer (G.PTS.Value)) & " want "
                      & Image (E.PTS) & " key " & G.Keyframe'Image);
               return;
            end if;
         end;
      end loop;
   end Compare;

   procedure Expect_Fixture (Fix : F4.Fixture; Label : String; Bounds : Videolib.Limits.Limit_Set := Defaults) is
      Got    : Got_Vectors.Vector;
      Info   : Videolib.Metadata.Media_Info;
      Opened : Status_Code;
      Final  : Status_Code;
   begin
      Read_All (Fix.File.To_Array, Got, Info, Opened, Final, Bounds);
      Check_Status (Opened, Ok, Label & ": open");
      Check_Status (Final, End_Of_Stream, Label & ": read to the end");
      Compare (Fix, Got, Label);
   end Expect_Fixture;

   function Open_Info (Data : Byte_Array; Opened : out Status_Code; Bounds : Videolib.Limits.Limit_Set := Defaults)
      return Videolib.Metadata.Media_Info
   is
      Got   : Got_Vectors.Vector;
      Info  : Videolib.Metadata.Media_Info;
      Final : Status_Code;
   begin
      Read_All (Data, Got, Info, Opened, Final, Bounds);
      return Info;
   end Open_Info;

   ------------------------------------------------------------------------------------------------------------
   --  M7-01

   procedure Sample_Tables (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cases : Natural := 0;
   begin
      for Moov_First in Boolean loop
         for Sizes in F4.Size_Table loop
            for Wide in Boolean loop
               declare
                  Label : constant String := "moov first " & Moov_First'Image & " " & Sizes'Image & " wide "
                    & Wide'Image;
                  V     : F4.Track_Spec :=
                    Video_Spec (23, (case Sizes is when F4.Compact_4 => Tiny_Size'Access,
                                                   when F4.Sizes_Constant => Fixed_Size'Access,
                                                   when others => Small_Size'Access));
                  M     : F4.Movie_Spec;
                  Fix   : F4.Fixture;
                  Got   : Got_Vectors.Vector;
                  Info  : Videolib.Metadata.Media_Info;
                  Opened, Final : Status_Code;
               begin
                  V.Sizes := Sizes;
                  V.Wide_Offsets := Wide;
                  V.Wide_Headers := Wide;
                  V.Chunks := Pattern ("3 1 4 2");
                  M := Movie (Two (V, Audio_Spec (17)), Moov_First => Moov_First);
                  M.Large_Mdat := Wide;
                  M.Wide_Movie_Header := Wide;
                  M.Free_Bytes := (if Wide then 13 else 0);
                  Fix := F4.Build (M);
                  Read_All (Fix.File.To_Array, Got, Info, Opened, Final);
                  Check_Status (Opened, Ok, Label & ": open");
                  Check_Status (Final, End_Of_Stream, Label & ": read to the end");
                  Compare (Fix, Got, Label);
                  Check (Natural (Info.Tracks.Length) = 2 and then Info.Tracks (1).Packet_Count = 23
                         and then Info.Tracks (2).Packet_Count = 17, Label & ": tracks and counts");
                  Check (Info.Tracks (1).Time_Base = TS.Make (1, 90_000), Label & ": media time base");
                  Check (Info.Tracks (1).Kind = Videolib.Tracks.Video_Track
                         and then Info.Tracks (2).Kind = Videolib.Tracks.Audio_Track, Label & ": track kinds");
                  Check (Ada.Strings.Unbounded.To_String (Info.Brand) = "isom", Label & ": brand");
                  Cases := Cases + 1;
               end;
            end loop;
         end loop;
      end loop;
      Check (Cases = 20, "every layout combination");

      --  The catalogue files.
      Expect_Fixture (Videolib_Fixtures.MP4_Set.MOV_Raw_RGB, "catalogue MOV raw RGB");
      Expect_Fixture (Videolib_Fixtures.MP4_Set.MP4_MJPEG_Audio, "catalogue MP4 JPEG and PCM");
      Expect_Fixture (Videolib_Fixtures.MP4_Set.MP4_VP8_Plain, "catalogue MP4 VP8");

      --  QuickTime without ftyp, and media data that runs to the end of the file.
      declare
         V : F4.Track_Spec := Video_Spec (9, Small_Size'Access);
         M : F4.Movie_Spec;
         Opened : Status_Code;
         Info   : Videolib.Metadata.Media_Info;
      begin
         V.Chunks := Pattern ("4");
         M := Movie (One (V), Brand => "qt  ");
         M.With_Ftyp := False;
         M.Mdat_To_End := True;
         M.Moov_First := True;
         Expect_Fixture (F4.Build (M), "QuickTime without ftyp, mdat to the end");
         Info := Open_Info (F4.Build (M).File.To_Array, Opened);
         Check (Info.Container = QuickTime, "no ftyp is QuickTime");
         M.With_Ftyp := True;
         Expect_Fixture (F4.Build (M), "qt brand");
      end;
   end Sample_Tables;

   procedure Composition_Offsets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Offsets : constant array (1 .. 10) of Integer := [200, 500, 0, 100, -100, 300, 0, 0, 400, -200];
   begin
      for Variant in 1 .. 3 loop
         declare
            V : F4.Track_Spec;
            Brand : constant String := (if Variant = 2 then "qt  " else "isom");
            Label : constant String := (case Variant is when 1 => "ctts version 1 in MP4",
                                                      when 2 => "ctts version 0 in QuickTime (signed)",
                                                      when others => "ctts version 0 in MP4");
            Fix   : F4.Fixture;
         begin
            V.Sample_Entry := F4.Visual_Entry ("avc1", 16, 16, Children => F4.AVC_Configuration (4));
            V.Timescale := 1000;
            V.Composition := True;
            V.Ctts_Version := (if Variant = 1 then 1 else 0);
            V.Chunks := Pattern ("3");
            for I in Offsets'Range loop
               V.Samples.Append (Smp (Payload (I, 20 + I), 100,
                                      (if Variant = 3 then abs Offsets (I) else Offsets (I)), Sync => I = 1));
            end loop;
            Fix := F4.Build (Movie (One (V), Brand => Brand));
            Expect_Fixture (Fix, Label);
            Check (Fix.Packets (5).PTS = (if Variant = 3 then 500 else 300), Label & ": the fixture's own times");
         end;
      end loop;
   end Composition_Offsets;

   ------------------------------------------------------------------------------------------------------------
   --  The MPEG conformance files

   function Corpus return String is
     (if Ada.Environment_Variables.Exists ("VIDEOLIB_MP4_VECTORS")
      then Ada.Environment_Variables.Value ("VIDEOLIB_MP4_VECTORS")
      else "fixtures/external/" & External.MP4_Directory);

   function Require_Corpus return Boolean is
      Ready : Boolean := Ada.Directories.Exists (Corpus);
   begin
      Check (Ready, "MP4 conformance corpus missing at " & Corpus & " (run fetch_vectors)");
      if Ready then
         declare
            Bad : constant String := External.Mismatches (Corpus, External.MP4_Media_Files)
              & External.Mismatches (Corpus, External.MP4_Dump_Files);
         begin
            Check (Bad = "", "MP4 corpus differs from the pinned list: " & Bad);
            Ready := Bad = "";
         end;
      end if;
      return Ready;
   end Require_Corpus;

   type Bytes_Access is access Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   --  The file's bytes, on the heap: conformance files exceed the stack.
   function Load (File_Path : String) return Bytes_Access is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      declare
         Result : constant Bytes_Access := new Byte_Array (1 .. Byte_Offset (Ada.Streams.Stream_IO.Size (File)));
         Last   : Byte_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result.all, Last);
         Ada.Streams.Stream_IO.Close (File);
         pragma Assert (Last = Result'Last);
         return Result;
      end;
   end Load;

   function Load_Text (File_Path : String) return String is
      Data   : Bytes_Access := Load (File_Path);
      Result : Ada.Strings.Unbounded.Unbounded_String;
   begin
      for B of Data.all loop
         Ada.Strings.Unbounded.Append (Result, Character'Val (B));
      end loop;
      Free (Data);
      return Ada.Strings.Unbounded.To_String (Result);
   end Load_Text;

   package Id_Vectors is new Ada.Containers.Vectors (Positive, JS.Value_Id, JS."=");

   --  The boxes of a type below V, in document order.
   procedure Boxes (Doc : JS.Document; V : JS.Value_Id; Kind : String; Into : in out Id_Vectors.Vector) is
      use type JS.Value_Id;
      use type JS.Value_Kind;
   begin
      if JS.Kind (Doc, V) = JS.Object_Value then
         declare
            T : constant JS.Value_Id := JS.Member (Doc, V, "@Type");
         begin
            if T /= JS.No_Value and then JS.Text (Doc, T) = Kind then
               Into.Append (V);
               return;
            end if;
         end;
      end if;
      if JS.Kind (Doc, V) in JS.Object_Value | JS.Array_Value then
         for I in 1 .. JS.Count (Doc, V) loop
            Boxes (Doc, JS.Item (Doc, V, I), Kind, Into);
         end loop;
      end if;
   end Boxes;

   function First_Box (Doc : JS.Document; V : JS.Value_Id; Kind : String) return JS.Value_Id is
      Found : Id_Vectors.Vector;
   begin
      Boxes (Doc, V, Kind, Found);
      return (if Found.Is_Empty then JS.No_Value else Found.First_Element);
   end First_Box;

   --  The entries Name of a box: an array, or a single object.
   function Entries (Doc : JS.Document; V : JS.Value_Id; Name : String) return Id_Vectors.Vector is
      use type JS.Value_Id;
      use type JS.Value_Kind;
      M      : constant JS.Value_Id := (if V = JS.No_Value then JS.No_Value else JS.Member (Doc, V, Name));
      Result : Id_Vectors.Vector;
   begin
      if M = JS.No_Value then
         return Result;
      elsif JS.Kind (Doc, M) = JS.Array_Value then
         for I in 1 .. JS.Count (Doc, M) loop
            Result.Append (JS.Item (Doc, M, I));
         end loop;
      else
         Result.Append (M);
      end if;
      return Result;
   end Entries;

   function Number (Doc : JS.Document; V : JS.Value_Id; Name : String) return Long_Long_Integer is
     (Long_Long_Integer'Value (JS.Text (Doc, JS.Member (Doc, V, Name))));

   type Oracle_Sample is record
      Offset : Long_Long_Integer := 0;
      Size   : Long_Long_Integer := 0;
      DTS    : Long_Long_Integer := 0;
      PTS    : Long_Long_Integer := 0;
      Key    : Boolean := True;
      --  For a fragment sample: the movie fragment's file offset and the 1-based track fragment, run and
      --  sample numbers, as a tfra entry names them.
      Moof   : Long_Long_Integer := -1;
      Traf   : Natural := 0;
      Run    : Natural := 0;
      Number : Natural := 0;
   end record;

   package Oracle_Vectors is new Ada.Containers.Vectors (Positive, Oracle_Sample);

   package Offset_Vectors is new Ada.Containers.Vectors (Positive, Long_Long_Integer);

   --  The file offsets of the top-level movie fragment boxes, read from the box headers of the file: the
   --  dump groups boxes by type and does not keep their interleaving.
   function Fragment_Offsets (Data : Byte_Array) return Offset_Vectors.Vector is
      Result : Offset_Vectors.Vector;
      At_B   : Long_Long_Integer := 0;
      Last   : constant Long_Long_Integer := Long_Long_Integer (Data'Length);

      function Byte (I : Long_Long_Integer) return Long_Long_Integer is
        (Long_Long_Integer (Data (Data'First + Byte_Offset (I))));

      function Word (I : Long_Long_Integer; N : Positive) return Long_Long_Integer is
         V : Long_Long_Integer := 0;
      begin
         for K in 0 .. Long_Long_Integer (N) - 1 loop
            V := V * 256 + Byte (I + K);
         end loop;
         return V;
      end Word;
   begin
      while At_B + 8 <= Last loop
         declare
            Size : Long_Long_Integer := Word (At_B, 4);
            Kind : constant String :=
              [Character'Val (Byte (At_B + 4)), Character'Val (Byte (At_B + 5)), Character'Val (Byte (At_B + 6)),
               Character'Val (Byte (At_B + 7))];
         begin
            if Size = 1 then
               Size := Word (At_B + 8, 8);
            elsif Size = 0 then
               Size := Last - At_B;
            end if;
            if Kind = "moof" then
               Result.Append (At_B);
            end if;
            exit when Size < 8;
            At_B := At_B + Size;
         end;
      end loop;
      return Result;
   end Fragment_Offsets;

   function Has_Member (Doc : JS.Document; V : JS.Value_Id; Name : String) return Boolean is
      use type JS.Value_Id;
   begin
      return V /= JS.No_Value and then JS.Member (Doc, V, Name) /= JS.No_Value;
   end Has_Member;

   --  Whether a dumped sample-flags object marks a sync sample.
   function Sync_Flag (Doc : JS.Document; Flags : JS.Value_Id) return Boolean is
     (Number (Doc, Flags, "@SampleSync") = 1);

   --  Append the samples of track Track_No in the movie fragments, as the dump lists them, to Samples.
   --  Decode times continue from Decode_End where a track fragment has no tfdt.
   procedure Expand_Fragments
     (Doc        : JS.Document;
      Track_No   : Long_Long_Integer;
      Moofs      : Offset_Vectors.Vector;
      Decode_End : Long_Long_Integer;
      Samples    : in out Oracle_Vectors.Vector)
   is
      use type JS.Value_Id;
      Root      : constant JS.Value_Id := JS.Root (Doc);
      Trexes    : Id_Vectors.Vector;
      Fragments : Id_Vectors.Vector;
      Trex      : JS.Value_Id := JS.No_Value;
      Next_Time : Long_Long_Integer := Decode_End;
   begin
      Boxes (Doc, Root, "trex", Trexes);
      Boxes (Doc, Root, "moof", Fragments);
      for X of Trexes loop
         if Number (Doc, X, "@TrackID") = Track_No then
            Trex := X;
         end if;
      end loop;
      Check (Natural (Fragments.Length) = Natural (Moofs.Length), "dump and file agree on the movie fragments");
      if Trex = JS.No_Value then
         return;
      end if;
      for M in 1 .. Natural'Min (Natural (Fragments.Length), Natural (Moofs.Length)) loop
         declare
            Trafs   : constant Id_Vectors.Vector := Entries (Doc, Fragments (M), "TrackFragmentBox");
            Prev    : Long_Long_Integer := Moofs (M);
         begin
            for Tn in 1 .. Natural (Trafs.Length) loop
               declare
                  Traf      : constant JS.Value_Id := Trafs (Tn);
                  Tfhd      : constant JS.Value_Id := First_Box (Doc, Traf, "tfhd");
                  Tfdt      : constant JS.Value_Id := First_Box (Doc, Traf, "tfdt");
                  Flags     : constant Long_Long_Integer := Number (Doc, Tfhd, "@Flags");
                  Mine      : constant Boolean := Number (Doc, Tfhd, "@TrackID") = Track_No;
                  Owner     : JS.Value_Id := JS.No_Value;
                  Runs      : Id_Vectors.Vector;
                  Base      : Long_Long_Integer;
                  Position  : Long_Long_Integer;
                  Time      : Long_Long_Integer := Next_Time;
                  Dur, Size : Long_Long_Integer;
                  Sync      : Boolean;
               begin
                  for X of Trexes loop
                     if Number (Doc, X, "@TrackID") = Number (Doc, Tfhd, "@TrackID") then
                        Owner := X;
                     end if;
                  end loop;
                  Check (Owner /= JS.No_Value, "every track fragment has its trex");
                  exit when Owner = JS.No_Value;
                  Dur := (if Flags / 8 mod 2 = 1 then Number (Doc, Tfhd, "@SampleDuration")
                          else Number (Doc, Owner, "@SampleDuration"));
                  Size := (if Flags / 16 mod 2 = 1 then Number (Doc, Tfhd, "@SampleSize")
                           else Number (Doc, Owner, "@SampleSize"));
                  Sync := (if Flags / 32 mod 2 = 1 and then Has_Member (Doc, Tfhd, "DefaultSampleFlags")
                           then Sync_Flag (Doc, JS.Member (Doc, Tfhd, "DefaultSampleFlags"))
                           else Sync_Flag (Doc, JS.Member (Doc, Owner, "DefaultSampleFlags")));
                  if Flags mod 2 = 1 then
                     Base := Number (Doc, Tfhd, "@BaseDataOffset");
                  elsif Flags / 16#2_0000# mod 2 = 1 or else Tn = 1 then
                     Base := Moofs (M);
                  else
                     Base := Prev;
                  end if;
                  if Mine and then Tfdt /= JS.No_Value then
                     Time := Number (Doc, Tfdt, "@baseMediaDecodeTime");
                  end if;
                  Position := Base;
                  Boxes (Doc, Traf, "trun", Runs);
                  for R in 1 .. Natural (Runs.Length) loop
                     declare
                        Run       : constant JS.Value_Id := Runs (R);
                        Run_Flags : constant Long_Long_Integer := Number (Doc, Run, "@Flags");
                        Items     : constant Id_Vectors.Vector := Entries (Doc, Run, "TrackRunEntry");
                        Count     : constant Long_Long_Integer := Number (Doc, Run, "@SampleCount");
                     begin
                        if Run_Flags mod 2 = 1 then
                           Position := Base + Number (Doc, Run, "@DataOffset");
                        end if;
                        for I in 1 .. Count loop
                           declare
                              E       : constant JS.Value_Id :=
                                (if Natural (I) <= Natural (Items.Length) then Items (Positive (I)) else JS.No_Value);
                              S_Dur   : constant Long_Long_Integer :=
                                (if Has_Member (Doc, E, "@Duration") then Number (Doc, E, "@Duration") else Dur);
                              S_Size  : constant Long_Long_Integer :=
                                (if Has_Member (Doc, E, "@Size") then Number (Doc, E, "@Size") else Size);
                              S_CTS   : constant Long_Long_Integer :=
                                (if Has_Member (Doc, E, "@CTSOffset") then Number (Doc, E, "@CTSOffset") else 0);
                              S_Sync  : constant Boolean :=
                                (if I = 1 and then Has_Member (Doc, Run, "FirstSampleFlags")
                                 then Sync_Flag (Doc, JS.Member (Doc, Run, "FirstSampleFlags"))
                                 elsif Has_Member (Doc, E, "@Sync") then Number (Doc, E, "@Sync") = 1
                                 else Sync);
                           begin
                              if Mine then
                                 Samples.Append
                                   (Oracle_Sample'(Offset => Position, Size => S_Size, DTS => Time,
                                                   PTS => Time + S_CTS, Key => S_Sync, Moof => Moofs (M), Traf => Tn,
                                                   Run => R, Number => Natural (I)));
                                 Time := Time + S_Dur;
                              end if;
                              Position := Position + S_Size;
                           end;
                        end loop;
                     end;
                  end loop;
                  Prev := Position;
                  if Mine then
                     Next_Time := Time;
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Expand_Fragments;

   --  Expand a track's tables as GPAC dumped them. Supported_Edits tells whether the edit list has the
   --  supported shape (leading empty edits, one unit-rate media edit); Shift is then its time shift.
   procedure Expand
     (Doc             : JS.Document;
      Trak            : JS.Value_Id;
      Movie_Scale     : Long_Long_Integer;
      Moofs           : Offset_Vectors.Vector;
      Samples         : out Oracle_Vectors.Vector;
      Scale           : out Long_Long_Integer;
      Supported_Edits : out Boolean)
   is
      use type JS.Value_Id;
      Stsz   : constant JS.Value_Id := First_Box (Doc, Trak, "stsz");
      Stz2   : constant JS.Value_Id := First_Box (Doc, Trak, "stz2");
      Stco   : constant JS.Value_Id := First_Box (Doc, Trak, "stco");
      Co64   : constant JS.Value_Id := First_Box (Doc, Trak, "co64");
      Stss   : constant JS.Value_Id := First_Box (Doc, Trak, "stss");
      Count  : Long_Long_Integer := 0;
      Shift  : Long_Long_Integer := 0;
      Decode_End : Long_Long_Integer := 0;
      Moov_Count : Natural;
   begin
      Samples.Clear;
      Scale := Number (Doc, First_Box (Doc, Trak, "mdhd"), "@TimeScale");
      Supported_Edits := True;
      if Stsz /= JS.No_Value then
         Count := Number (Doc, Stsz, "@SampleCount");
         declare
            Sizes : constant Id_Vectors.Vector := Entries (Doc, Stsz, "SampleSizeEntry");
         begin
            for I in 1 .. Count loop
               Samples.Append (Oracle_Sample'(Size => (if Sizes.Is_Empty then Number (Doc, Stsz, "@ConstantSampleSize")
                                         else Number (Doc, Sizes (Positive (I)), "@Size")),
                                others => <>));
            end loop;
         end;
      elsif Stz2 /= JS.No_Value then
         for E of Entries (Doc, Stz2, "SampleSizeEntry") loop
            Samples.Append (Oracle_Sample'(Size => Number (Doc, E, "@Size"), others => <>));
         end loop;
      end if;
      Moov_Count := Natural (Samples.Length);
      --  Decode times.
      declare
         N   : Positive := 1;
      begin
         for E of Entries (Doc, First_Box (Doc, Trak, "stts"), "TimeToSampleEntry") loop
            for K in 1 .. Number (Doc, E, "@SampleCount") loop
               Samples (N).DTS := Decode_End;
               Decode_End := Decode_End + Number (Doc, E, "@SampleDelta");
               N := N + 1;
            end loop;
         end loop;
      end;
      --  Composition offsets.
      declare
         N : Positive := 1;
      begin
         for I in 1 .. Natural (Samples.Length) loop
            Samples (I).PTS := Samples (I).DTS;
         end loop;
         for E of Entries (Doc, First_Box (Doc, Trak, "ctts"), "CompositionOffsetEntry") loop
            for K in 1 .. Number (Doc, E, "@SampleCount") loop
               Samples (N).PTS := Samples (N).DTS + Number (Doc, E, "@CompositionOffset");
               N := N + 1;
            end loop;
         end loop;
      end;
      --  Sync samples.
      if Stss /= JS.No_Value then
         for I in 1 .. Natural (Samples.Length) loop
            Samples (I).Key := False;
         end loop;
         for E of Entries (Doc, Stss, "SyncSampleEntry") loop
            Samples (Positive (Number (Doc, E, "@sampleNumber"))).Key := True;
         end loop;
      end if;
      --  Offsets: chunks with their sample counts from the sample-to-chunk runs.
      declare
         Chunks : constant Id_Vectors.Vector :=
           (if Stco /= JS.No_Value then Entries (Doc, Stco, "ChunkEntry") else Entries (Doc, Co64, "ChunkOffsetEntry"));
         Runs   : constant Id_Vectors.Vector := Entries (Doc, First_Box (Doc, Trak, "stsc"), "SampleToChunkEntry");
         N      : Positive := 1;
         Run    : Positive := 1;
      begin
         for C in 1 .. (if Moov_Count = 0 then 0 else Natural (Chunks.Length)) loop
            while Run < Natural (Runs.Length)
              and then Number (Doc, Runs (Run + 1), "@FirstChunk") <= Long_Long_Integer (C)
            loop
               Run := Run + 1;
            end loop;
            declare
               Offset : Long_Long_Integer := Number (Doc, Chunks (C), "@offset");
            begin
               for K in 1 .. Number (Doc, Runs (Run), "@SamplesPerChunk") loop
                  exit when N > Natural (Samples.Length);
                  Samples (N).Offset := Offset;
                  Offset := Offset + Samples (N).Size;
                  N := N + 1;
               end loop;
            end;
         end loop;
      end;
      Expand_Fragments (Doc, Number (Doc, First_Box (Doc, Trak, "tkhd"), "@TrackID"), Moofs, Decode_End, Samples);
      pragma Assert (Natural (Samples.Length) >= Moov_Count);
      --  The edit list, by the decision recorded in docs/SPECIFICATION.md.
      declare
         Edits : constant Id_Vectors.Vector := Entries (Doc, First_Box (Doc, Trak, "elst"), "EditListEntry");
         Empty : Long_Long_Integer := 0;
         I     : Positive := 1;
      begin
         if not Edits.Is_Empty then
            while I <= Natural (Edits.Length) and then Number (Doc, Edits (I), "@MediaTime") = -1 loop
               Empty := Empty + Number (Doc, Edits (I), "@Duration");
               I := I + 1;
            end loop;
            if I /= Natural (Edits.Length)
              or else Number (Doc, Edits (I), "@MediaTime") < 0
              or else Long_Float'Value (JS.Text (Doc, JS.Member (Doc, Edits (I), "@MediaRate"))) /= 1.0
            then
               Supported_Edits := False;
            else
               Shift := Empty * Scale / Movie_Scale - Number (Doc, Edits (I), "@MediaTime");
            end if;
         end if;
      end;
      for I in 1 .. Natural (Samples.Length) loop
         Samples (I).DTS := Samples (I).DTS + Shift;
         Samples (I).PTS := Samples (I).PTS + Shift;
      end loop;
   end Expand;

   --  The last diagnostic of Info, for failure messages.
   function Last_Diagnostic (Info : Videolib.Metadata.Media_Info) return String is
     (if Info.Diagnostics.Count = 0 then ""
      else " (" & Info.Diagnostics.Items (Info.Diagnostics.Count).Code'Image & ": "
        & Diag.Detail_Text (Info.Diagnostics.Items (Info.Diagnostics.Count)) & ")");

   --  Counted by Conformance_Files: delivered tracks of fragmented files and tfra entries checked.
   Fragmented_Tracks     : Natural := 0;
   Random_Access_Entries : Natural := 0;

   function Is_Fragmented (Name : String) return Boolean is
     (Ada.Strings.Fixed.Index (External.MP4_Fragmented, " " & Name & " ") > 0);

   function Base_Name (File : String) return String is (File (File'First .. File'Last - 4));

   --  Every tfra entry of the track names a delivered sync sample with the entry's decode time: the sample its
   --  movie fragment offset, track fragment, run and sample numbers designate in the dump.
   procedure Check_Random_Access
     (Doc     : JS.Document;
      Track   : Videolib.Tracks.Track_Info;
      Samples : Oracle_Vectors.Vector;
      Mine    : Got_Vectors.Vector;
      Label   : String)
   is
      Tables : Id_Vectors.Vector;
      Shift  : constant Long_Long_Integer :=
        (if Samples.Is_Empty then 0 else Long_Long_Integer (Mine.First_Element.Info.DTS.Value) - Samples (1).DTS);
   begin
      Boxes (Doc, JS.Root (Doc), "tfra", Tables);
      for Table of Tables loop
         declare
            Track_No : constant Long_Long_Integer := Number (Doc, Table, "@TrackId");
            Trak_No  : Long_Long_Integer := -1;
            Traks    : Id_Vectors.Vector;
         begin
            Boxes (Doc, JS.Root (Doc), "trak", Traks);
            if Natural (Track.Id) <= Natural (Traks.Length) then
               Trak_No := Number (Doc, First_Box (Doc, Traks (Natural (Track.Id)), "tkhd"), "@TrackID");
            end if;
            if Track_No = Trak_No then
               for E of Entries (Doc, Table, "RandomAccessEntry") loop
                  declare
                     Found : Natural := 0;
                  begin
                     for I in 1 .. Natural (Samples.Length) loop
                        if Samples (I).Moof = Number (Doc, E, "@moof_offset")
                          and then Long_Long_Integer (Samples (I).Traf) = Number (Doc, E, "@traf")
                          and then Long_Long_Integer (Samples (I).Run) = Number (Doc, E, "@trun")
                          and then Long_Long_Integer (Samples (I).Number) = Number (Doc, E, "@sample")
                        then
                           Found := I;
                        end if;
                     end loop;
                     Check (Found in 1 .. Natural (Mine.Length), Label & ": tfra entry names a delivered sample");
                     if Found in 1 .. Natural (Mine.Length) then
                        Check (Mine (Found).Info.Keyframe, Label & ": tfra sample is a sync sample");
                        Check_Equal (Long_Long_Integer (Mine (Found).Info.DTS.Value),
                                     Number (Doc, E, "@time") + Shift, Label & ": tfra time");
                     end if;
                     Random_Access_Entries := Random_Access_Entries + 1;
                  end;
               end loop;
            end if;
         end;
      end loop;
   end Check_Random_Access;

   --  Compare the corpus files that are (Fragmented) or are not movie-fragment files with their dumps.
   procedure Compare_Corpus (Fragmented : Boolean) is
      Delivered_Files : Natural := 0;
   begin
      Fragmented_Tracks := 0;
      Random_Access_Entries := 0;
      if not Require_Corpus then
         return;
      end if;
      for F of External.MP4_Media_Files loop
         if Is_Fragmented (Base_Name (F.Name.all)) = Fragmented then
         declare
            Name   : constant String := Base_Name (F.Name.all);
            Data   : Bytes_Access := Load (Corpus & "/" & F.Name.all);
            Doc    : JS.Document;
            Valid  : Boolean;
            Got    : Got_Vectors.Vector;
            Info   : Videolib.Metadata.Media_Info;
            Opened, Final : Status_Code;
            Traks  : Id_Vectors.Vector;
            Moofs  : constant Offset_Vectors.Vector := Fragment_Offsets (Data.all);
         begin
            Read_All (Data.all, Got, Info, Opened, Final);
            Free (Data);
            Check (Is_Fragmented (Name) = not Moofs.Is_Empty, Name & ": fragmented as listed");
            begin
               JS.Parse (Load_Text (Corpus & "/" & Name & "_gpac.json"), Doc, Valid);
               Check (Valid, Name & ": reference dump parses");
               Check_Status (Opened, Ok, Name & ": open");
               if Opened = Ok and then Valid then
                  Check_Status (Final, End_Of_Stream, Name & ": read to the end" & Last_Diagnostic (Info));
                  Boxes (Doc, JS.Root (Doc), "trak", Traks);
                  Check_Equal (Long_Long_Integer (Info.Tracks.Length), Long_Long_Integer (Traks.Length),
                               Name & ": track count");
                  for K in 1 .. Natural'Min (Natural (Traks.Length), Natural (Info.Tracks.Length)) loop
                     declare
                        Samples   : Oracle_Vectors.Vector;
                        Scale     : Long_Long_Integer;
                        Supported : Boolean;
                        Track     : constant Videolib.Tracks.Track_Info := Info.Tracks (K);
                        Mine      : Got_Vectors.Vector;
                        Label     : constant String := Name & " track" & K'Image;
                     begin
                        Expand (Doc, Traks (K), Number (Doc, First_Box (Doc, JS.Root (Doc), "mvhd"), "@TimeScale"),
                                Moofs, Samples, Scale, Supported);
                        Check_Equal (Long_Long_Integer (Track.Packet_Count), Long_Long_Integer (Samples.Length),
                                     Label & ": sample count");
                        Check (Track.Time_Base = TS.Make (1, Positive_64 (Scale)), Label & ": time scale");
                        for G of Got loop
                           if G.Info.Track = Track.Id then
                              Mine.Append (G);
                           end if;
                        end loop;
                        if not Supported then
                           Check (Track.Support = Unsupported_Feature and then Mine.Is_Empty,
                                  Label & ": unsupported edit list refused");
                        elsif not Mine.Is_Empty then
                           Check_Equal (Long_Long_Integer (Mine.Length), Long_Long_Integer (Samples.Length),
                                        Label & ": every sample delivered");
                           for I in 1 .. Natural'Min (Natural (Mine.Length), Natural (Samples.Length)) loop
                              declare
                                 G : constant Videolib.Packets.Packet_Info := Mine (I).Info;
                                 E : constant Oracle_Sample := Samples (I);
                              begin
                                 if Long_Long_Integer (G.Source_Offset) /= E.Offset
                                   or else Long_Long_Integer (Videolib_Fixtures.Length (Mine (I).Data)) /= E.Size
                                   or else G.DTS /= TS.At_Tick (Tick (E.DTS)) or else G.PTS /= TS.At_Tick (Tick (E.PTS))
                                   or else G.Keyframe /= E.Key or else G.Sample_Index /= Natural_64 (I - 1)
                                 then
                                    Check (False, Label & ": sample" & I'Image & " differs from the dump");
                                    exit;
                                 end if;
                              end;
                           end loop;
                           Delivered_Files := Delivered_Files + 1;
                           if not Moofs.Is_Empty then
                              Fragmented_Tracks := Fragmented_Tracks + 1;
                              Check_Random_Access (Doc, Track, Samples, Mine, Label);
                           end if;
                        else
                           Check (Samples.Is_Empty or else Track.Support not in Ok | Unsupported_Codec
                                  or else Track.Kind = Videolib.Tracks.Other_Track,
                                  Label & ": undelivered track has a reason");
                        end if;
                     end;
                  end loop;
               end if;
            end;
         end;
         end if;
      end loop;
      --  Every track the reader delivers is compared: 27 in the pinned corpus. The others are hint, scene
      --  description and metadata tracks, protected tracks, external data, two sample descriptions or a refused
      --  edit list, each checked above to carry its reason.
      --  The fragmented files deliver 7 tracks, whose 41 tfra entries are checked.
      if Fragmented then
         Check (Delivered_Files = 7 and then Fragmented_Tracks = 7,
                "fragmented conformance tracks compared:" & Delivered_Files'Image);
         Check (Random_Access_Entries = 41, "tfra entries checked:" & Random_Access_Entries'Image);
      else
         Check (Delivered_Files = 27, "conformance tracks compared:" & Delivered_Files'Image);
      end if;
   end Compare_Corpus;

   procedure Conformance_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Compare_Corpus (Fragmented => False);
   end Conformance_Files;

   procedure Fragmented_Conformance_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Compare_Corpus (Fragmented => True);
   end Fragmented_Conformance_Files;

   --  M17: synthetic fragmented files and the fragmented conformance files (in a subunit).
   package Fragment_Tests is
      procedure Inheritance (T : in out AUnit.Test_Cases.Test_Case'Class);
      procedure Forward_And_Invalid (T : in out AUnit.Test_Cases.Test_Case'Class);
      procedure Seeking (T : in out AUnit.Test_Cases.Test_Case'Class);
      procedure Conformance_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class);
   end Fragment_Tests;

   package body Fragment_Tests is separate;

   ------------------------------------------------------------------------------------------------------------
   --  M7-02

   procedure Edits_And_Timeline (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function Edited (Edits : F4.Edit_Vectors.Vector; Wide : Boolean := False) return F4.Fixture is
         V : F4.Track_Spec := Video_Spec (8, Small_Size'Access);
      begin
         V.Edits := Edits;
         V.Wide_Edits := Wide;
         return F4.Build (Movie (One (V)));
      end Edited;

      function List (A : F4.Edit; B : F4.Edit := (Duration => -5, others => <>); C : F4.Edit := (Duration => -5,
                     others => <>)) return F4.Edit_Vectors.Vector is
         V : F4.Edit_Vectors.Vector;
      begin
         V.Append (A);
         if B.Duration /= -5 then
            V.Append (B);
         end if;
         if C.Duration /= -5 then
            V.Append (C);
         end if;
         return V;
      end List;

      Empty_Then_Media : constant F4.Edit_Vectors.Vector :=
        List ((Duration => 500, Media_Time => -1, Rate => 16#1_0000#),
              (Duration => 3_000, Media_Time => 200, Rate => 16#1_0000#));
   begin
      for Wide in Boolean loop
         declare
            Fix    : constant F4.Fixture := Edited (Empty_Then_Media, Wide);
            Opened : Status_Code;
            Info   : constant Videolib.Metadata.Media_Info := Open_Info (Fix.File.To_Array, Opened);
         begin
            Expect_Fixture (Fix, "empty and media edit, version" & Boolean'Pos (Wide)'Image);
            Check (Fix.Packets (1).PTS = 500 * 90 - 200, "the edit shifts by the empty duration less the media time");
            Check (Info.Tracks (1).Start = TS.At_Tick (45_000), "track start after the empty edit");
            Check (Info.Tracks (1).Duration = TS.At_Tick (45_000 + 270_000), "track duration ends with the edit");
         end;
      end loop;
      Expect_Fixture (Edited (List ((Duration => 2_000, Media_Time => 0, Rate => 16#1_0000#))), "media edit only");
      --  Edits outside the subset: the track is refused, nothing is delivered.
      declare
         Refused : constant array (1 .. 5) of F4.Edit_Vectors.Vector :=
           [List ((Duration => 2_000, Media_Time => 0, Rate => 16#2_0000#)),
            List ((Duration => 1_000, Media_Time => 0, Rate => 16#1_0000#),
                  (Duration => 1_000, Media_Time => 3_000, Rate => 16#1_0000#)),
            List ((Duration => 1_000, Media_Time => -1, Rate => 16#1_0000#)),
            List ((Duration => 1_000, Media_Time => 0, Rate => 0)),
            List ((Duration => 1_000, Media_Time => -1, Rate => 16#1_0000#),
                  (Duration => 1_000, Media_Time => 0, Rate => 16#1_0000#),
                  (Duration => 1_000, Media_Time => -1, Rate => 16#1_0000#))];
      begin
         for I in Refused'Range loop
            declare
               Got    : Got_Vectors.Vector;
               Info   : Videolib.Metadata.Media_Info;
               Opened, Final : Status_Code;
            begin
               Read_All (Edited (Refused (I)).File.To_Array, Got, Info, Opened, Final);
               Check_Status (Opened, Ok, "refused edit" & I'Image & ": open");
               Check (Info.Tracks (1).Support = Unsupported_Feature and then Got.Is_Empty
                      and then Has (Info.Diagnostics, Diag.Mp4_Unsupported_Edit), "refused edit" & I'Image);
            end;
         end loop;
      end;
      --  Variable frame rate: durations differ, the rate is unknown, every time is exact.
      declare
         V   : F4.Track_Spec;
         Fix : F4.Fixture;
         Opened : Status_Code;
      begin
         V.Sample_Entry := F4.Visual_Entry ("jpeg", 16, 8);
         V.Timescale := 1000;
         for I in 1 .. 12 loop
            V.Samples.Append (Smp (Payload (I, 30), (if I mod 3 = 0 then 250 else 40)));
         end loop;
         Fix := F4.Build (Movie (One (V)));
         Expect_Fixture (Fix, "variable frame rate");
         Check (not Open_Info (Fix.File.To_Array, Opened).Tracks (1).Video.Rate_Known, "no single frame rate");
      end;
      --  Durations: known, and unknown in both headers.
      declare
         V      : constant F4.Track_Spec := Video_Spec (10, Small_Size'Access);
         M      : F4.Movie_Spec := Movie (One (V));
         Opened : Status_Code;
      begin
         --  The movie header holds 333 units of 1/1000 s (the fixture rounds the media duration down).
         Check (Open_Info (F4.Build (M).File.To_Array, Opened).Duration = TS.At_Tick (333_000_000),
                "movie duration in nanoseconds");
         M.Unknown_Duration := True;
         M.Tracks (1).Unknown_Duration := True;
         declare
            Info : constant Videolib.Metadata.Media_Info := Open_Info (F4.Build (M).File.To_Array, Opened);
         begin
            Check_Status (Opened, Ok, "unknown durations: open");
            Check (not Info.Duration.Known, "unknown movie duration");
            Check (Info.Tracks (1).Duration = TS.At_Tick (30_000), "track duration from its samples");
         end;
         Expect_Fixture (F4.Build (M), "unknown durations");
      end;
   end Edits_And_Timeline;

   procedure Orientation_And_Tracks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Frames;
      Turns : constant array (Orientation) of F4.Turn :=
        [Upright => (1, 0, 0, 1), Rotate_90 => (0, 1, -1, 0), Rotate_180 => (-1, 0, 0, -1),
         Rotate_270 => (0, -1, 1, 0), Mirror => (-1, 0, 0, 1), Mirror_Rotate_90 => (0, -1, -1, 0),
         Mirror_Rotate_180 => (1, 0, 0, -1), Mirror_Rotate_270 => (0, 1, 1, 0)];

      function Info_Of (V : F4.Track_Spec; Movie_Turn : F4.Turn := F4.Upright_Turn)
         return Videolib.Metadata.Media_Info
      is
         M      : F4.Movie_Spec := Movie (One (V));
         Opened : Status_Code;
      begin
         M.Matrix := Movie_Turn;
         return Result : constant Videolib.Metadata.Media_Info := Open_Info (F4.Build (M).File.To_Array, Opened) do
            Check_Status (Opened, Ok, "open");
         end return;
      end Info_Of;

      Base : constant F4.Track_Spec := Video_Spec (3, Small_Size'Access);
   begin
      for O in Orientation loop
         declare
            V : F4.Track_Spec := Base;
         begin
            V.Matrix := Turns (O);
            Check (Info_Of (V).Tracks (1).Video.Display = O, "track matrix " & O'Image);
         end;
      end loop;
      declare
         V : F4.Track_Spec := Base;
      begin
         V.Matrix := Turns (Rotate_90);
         Check (Info_Of (V, Turns (Rotate_90)).Tracks (1).Video.Display = Rotate_180, "track then movie matrix");
         V.Matrix := (2, 0, 0, 2);
         declare
            Info : constant Videolib.Metadata.Media_Info := Info_Of (V);
         begin
            Check (Info.Tracks (1).Video.Display = Upright and then Has (Info.Diagnostics, Diag.Mp4_Bad_Matrix),
                   "a scaling matrix is noted and not applied");
         end;
      end;
      --  Aspect, colour, display size, language, enabled flag.
      declare
         V        : F4.Track_Spec := Base;
         Children : Builder;
         Colr     : Builder;
         Pasp     : Builder;
      begin
         Pasp.U32_BE (4);
         Pasp.U32_BE (3);
         Colr.Text ("nclx");
         Colr.U16_BE (1);
         Colr.U16_BE (1);
         Colr.U16_BE (1);
         Colr.U8 (16#80#);
         Children.Append (F4.Box ("pasp", Pasp));
         Children.Append (F4.Box ("colr", Colr));
         V.Sample_Entry := F4.Visual_Entry ("jpeg", 16, 8, Children => Children);
         V.Display_Width := 32;
         V.Display_Height := 18;
         V.Language := "eng";
         V.Enabled := False;
         declare
            Info : constant Videolib.Tracks.Track_Info := Info_Of (V).Tracks (1);
         begin
            Check (Info.Video.Aspect_Known and then Info.Video.Sample_Aspect = (4, 3), "pasp aspect");
            Check (Info.Video.Colour.Matrix = Videolib.Colour.Matrix_From_Code (1)
                   and then Info.Video.Colour.Matrix_Source = Videolib.Colour.From_Container
                   and then Info.Video.Colour.Primaries = Videolib.Colour.Primaries_From_Code (1)
                   and then Info.Video.Colour.Sample_Range = Videolib.Colour.Full_Range, "nclx colour");
            Check (Info.Video.Display_Known and then Info.Video.Display_Width = 32
                   and then Info.Video.Display_Height = 18, "display size");
            Check (Info.Video.Coded_Width = 16 and then Info.Video.Coded_Height = 8, "coded size");
            Check (Ada.Strings.Unbounded.To_String (Info.Language) = "eng", "language");
            Check (not Info.Enabled, "disabled track");
            Check (Info.Video.Rate_Known and then Info.Video.Frame_Rate = (90_000, 3_000), "constant frame rate");
         end;
      end;
      --  Several tracks: the packets interleave in file order (checked by Sample_Tables); three tracks here.
      declare
         V3 : F4.Track_Spec := Video_Spec (5, Small_Size'Access);
         M  : F4.Movie_Spec;
      begin
         V3.Number := 7;
         M := Movie (Two (Video_Spec (4, Tiny_Size'Access), Audio_Spec (6)));
         M.Tracks.Append (V3);
         Expect_Fixture (F4.Build (M), "three tracks");
      end;
   end Orientation_And_Tracks;

   ------------------------------------------------------------------------------------------------------------
   --  M7-03

   procedure Expect_Open
     (Data : Byte_Array; Want : Status_Code; Code : Diag.Diagnostic_Code; Label : String;
      Bounds : Videolib.Limits.Limit_Set := Defaults)
   is
      Opened : Status_Code;
      Info   : constant Videolib.Metadata.Media_Info := Open_Info (Data, Opened, Bounds);
   begin
      Check_Status (Opened, Want, Label);
      Check (Has (Info.Diagnostics, Code), Label & ": diagnosed");
   end Expect_Open;

   procedure Expect_Track
     (Data : Byte_Array; Want : Status_Code; Code : Diag.Diagnostic_Code; Label : String)
   is
      Got    : Got_Vectors.Vector;
      Info   : Videolib.Metadata.Media_Info;
      Opened, Final : Status_Code;
   begin
      Read_All (Data, Got, Info, Opened, Final);
      Check_Status (Opened, Ok, Label & ": open");
      if Opened = Ok then
         Check (Info.Tracks (1).Support = Want, Label & ": track " & Info.Tracks (1).Support'Image);
         Check (Got.Is_Empty and then Final = End_Of_Stream, Label & ": no packets");
         Check (Has (Info.Diagnostics, Code), Label & ": diagnosed");
      end if;
   end Expect_Track;

   --  A file whose movie box is last, with that box compressed. Method names the compression.
   function Packed (File : Byte_Array; Moov_At : Byte_Offset; Method : String := "zlib"; Nested : Boolean := False)
      return Byte_Array
   is
      Code   : Zlib.Status_Code;
      Plain  : Builder;
      Method_Name, Coded, Parts, Result : Builder;
   begin
      Plain.Bytes (File (Moov_At .. File'Last));
      if Nested then
         Plain := F4.Box ("moov", F4.Box ("cmov", Plain));
      end if;
      declare
         Data  : constant Byte_Array := Plain.To_Array;
         Input : Zlib.Byte_Array (1 .. Data'Length);
      begin
         for I in Input'Range loop
            Input (I) := Zlib.Byte (Data (Byte_Offset (I)));
         end loop;
         Coded.U32_BE (Interfaces.Unsigned_32 (Input'Length));
         for B of Zlib.Deflate_Dynamic (Input, Code) loop
            Coded.U8 (Natural (B));
         end loop;
      end;
      Method_Name.Text (Method);
      Parts := F4.Box ("dcom", Method_Name);
      Parts.Append (F4.Box ("cmvd", Coded));
      Result.Bytes (File (File'First .. Moov_At - 1));
      Result.Append (F4.Box ("moov", F4.Box ("cmov", Parts)));
      return Result.To_Array;
   end Packed;

   procedure Compressed_Header (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Streams.Stream_Element;
      Name    : constant String := "fixtures/interop/mov_mjpeg_32x24.mov";
      File    : Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (Name)));
      Stream  : Ada.Streams.Stream_IO.File_Type;
      Last    : Byte_Offset;
      Moov_At : Byte_Offset := 0;
      Got_Plain, Got_Packed     : Got_Vectors.Vector;
      Info_Plain, Info_Packed   : Videolib.Metadata.Media_Info;
      Opened, Final             : Status_Code;
   begin
      Ada.Streams.Stream_IO.Open (Stream, Ada.Streams.Stream_IO.In_File, Name);
      Ada.Streams.Stream_IO.Read (Stream, File, Last);
      Ada.Streams.Stream_IO.Close (Stream);
      for I in reverse 5 .. File'Last - 3 loop
         if File (I) = Character'Pos ('m') and then File (I + 1) = Character'Pos ('o')
           and then File (I + 2) = Character'Pos ('o') and then File (I + 3) = Character'Pos ('v')
         then
            Moov_At := I - 4;
         end if;
      end loop;
      Check (Moov_At > 5, "the movie box is the last one");
      Read_All (File, Got_Plain, Info_Plain, Opened, Final);
      Check_Status (Opened, Ok, "the file opens");
      Read_All (Packed (File, Moov_At), Got_Packed, Info_Packed, Opened, Final);
      Check_Status (Opened, Ok, "with a compressed movie header it opens");
      Check_Status (Final, End_Of_Stream, "with a compressed movie header it is read to the end");
      Check (not Got_Plain.Is_Empty and then Got_Vectors."=" (Got_Plain, Got_Packed), "the same packets");
      Check (Info_Plain.Duration = Info_Packed.Duration and then Info_Packed.Seekable, "the same duration, seekable");
      Expect_Open (Packed (File, Moov_At, Method => "lzma"), Unsupported_Feature, Diag.Generic_Unsupported,
                   "another compression");
      Expect_Open (Packed (File, Moov_At, Nested => True), Malformed, Diag.Mp4_Bad_Box, "compressed twice");
      Expect_Open (Packed (File, Moov_At), Over_Limit, Diag.Metadata_Limit, "larger than the limit",
                   Bounds => (Defaults with delta Max_Metadata_Bytes => 400));
      declare
         Damaged : Byte_Array := Packed (File, Moov_At);
      begin
         Damaged (Damaged'Last) := Damaged (Damaged'Last) xor 1;
         Expect_Open (Damaged, Malformed, Diag.Mp4_Bad_Box, "a damaged compressed header");
      end;
   end Compressed_Header;

   procedure Malformed_Structure (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Fix  : constant F4.Fixture := Simple;
      File : constant Builder := Fix.File;
      Moov : constant Natural := F4.Find (File, "moov");
   begin
      declare
         B : Builder := File;
      begin
         Put_32 (B, Moov, 4);
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Bad_Box, "box size below its header");
      end;
      declare
         B : Builder := File;
      begin
         Put_32 (B, F4.Find (File, "moov/mvhd"), Interfaces.Unsigned_32 (Get_32 (File, Moov) + 8));
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Box_Overflow, "child beyond its parent");
      end;
      declare
         B : Builder := File;
      begin
         B.U32_BE (1);
         B.Text ("free");
         B.U32_BE (16#8000_0000#);
         B.U32_BE (0);
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Bad_Box, "64-bit size out of range");
      end;
      declare
         B : Builder := File;
      begin
         B.U32_BE (64);
         B.Text ("free");
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Box_Overflow, "last box beyond the file");
      end;
      declare
         B : Builder;
         M : constant Natural := F4.Find (File, "mdat");
      begin
         for I in 0 .. Moov - 1 loop
            B.U8 (Natural (File.Data.Element (I)));
         end loop;
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Missing_Moov, "no movie box");
         pragma Unreferenced (M);
      end;
      declare
         B : Builder := File;
         M : Builder;
      begin
         for I in Moov .. Videolib_Fixtures.Length (File) - 1 loop
            M.U8 (Natural (File.Data.Element (I)));
         end loop;
         B.Append (M);
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Bad_Box, "second movie box");
      end;
      declare
         B : Builder := File;
      begin
         B.Append (F4.Box ("moof", Payload (2, 16)));
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Bad_Fragment, "movie fragment without a movie extends box");
      end;
      Expect_Open (Insert_Into (File, "moov", F4.Box ("cmov", F4.Box ("dcom", Payload (3, 2)))).To_Array, Malformed,
                   Diag.Mp4_Bad_Box, "a compressed movie header that is none");
      Expect_Open (Insert_Into (File, "moov/trak/mdia/minf/stbl", Payload (4, 5)).To_Array, Malformed,
                   Diag.Mp4_Bad_Box, "stray bytes after the last box");
      declare
         Zeros : Builder;
      begin
         Zeros.U32_BE (0);
         declare
            Fixed : F4.Fixture := Fix;
         begin
            Fixed.File := Insert_Into (File, "moov/trak/mdia/minf/stbl", Zeros);
            Expect_Fixture (Fixed, "a four-byte QuickTime terminator");
         end;
      end;
      Expect_Open (File.To_Array, Over_Limit, Diag.Depth_Limit, "nesting beyond Max_Parse_Depth",
                   (Defaults with delta Max_Parse_Depth => 3));
      --  A track box without its media header.
      declare
         B : Builder := File;
      begin
         B.Data.Replace_Element (F4.Find (File, "moov/trak/mdia/mdhd") + 4, Character'Pos ('x'));
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Bad_Box, "track without mdhd");
      end;
      --  Every truncation of a small file ends with a status and only true packets.
      declare
         Head_Fix : constant F4.Fixture := Simple (Moov_First => True);
         Whole    : constant Byte_Array := Head_Fix.File.To_Array;
      begin
         for Length in 0 .. Whole'Length - 1 loop
            declare
               Got    : Got_Vectors.Vector;
               Info   : Videolib.Metadata.Media_Info;
               Opened, Final : Status_Code;
            begin
               Read_All (Whole (Whole'First .. Whole'First + Byte_Offset (Length) - 1), Got, Info, Opened, Final);
               if Opened = Ok then
                  Check (Final /= Ok, "truncated at" & Length'Image & ": ends with a status");
                  for I in 1 .. Natural'Min (Natural (Got.Length), Natural (Head_Fix.Packets.Length)) loop
                     if Got (I).Data.Data /= Head_Fix.Packets (I).Data.Data then
                        Check (False, "truncated at" & Length'Image & ": only true packets");
                        exit;
                     end if;
                  end loop;
               end if;
            end;
         end loop;
      end;
   end Malformed_Structure;

   procedure Malformed_Tables (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Fix  : constant F4.Fixture := Simple;
      File : constant Builder := Fix.File;
      Stbl : constant String := "moov/trak/mdia/minf/stbl/";

      --  The file with the 32-bit field at Offset bytes into the box at Path set to Value.
      function Patched (Path : String; Offset : Natural; Value : Natural) return Byte_Array is
         B : Builder := File;
      begin
         Put_32 (B, F4.Find (File, Path) + Offset, Interfaces.Unsigned_32 (Value));
         return B.To_Array;
      end Patched;
   begin
      --  stts: entry 1 at 16 (count) and 20 (delta).
      Expect_Track (Patched (Stbl & "stts", 16, 7), Malformed, Diag.Mp4_Bad_Sample_Table, "time-to-sample count");
      --  stsc: entry 1 at 16 (first chunk), 20 (samples per chunk), 24 (description).
      Expect_Track (Patched (Stbl & "stsc", 16, 2), Malformed, Diag.Mp4_Bad_Sample_Table, "first chunk not 1");
      Expect_Track (Patched (Stbl & "stsc", 20, 0), Malformed, Diag.Mp4_Bad_Sample_Table, "empty chunk");
      Expect_Track (Patched (Stbl & "stsc", 24, 2), Malformed, Diag.Mp4_Bad_Sample_Table, "description index");
      --  stco: the chunk count at 12; one chunk of two samples cannot hold six.
      Expect_Track (Patched (Stbl & "stco", 12, 1), Malformed, Diag.Mp4_Bad_Sample_Table, "too few chunks");
      --  stss: entries from 16 (samples 1 and 4); make them decrease.
      Expect_Track (Patched (Stbl & "stss", 16, 5), Malformed, Diag.Mp4_Bad_Sample_Table, "sync samples out of order");
      Expect_Track (Patched (Stbl & "stss", 20, 9), Malformed, Diag.Mp4_Bad_Sample_Table, "sync sample beyond count");
      --  stsz: a count beyond the entries is a box error.
      Expect_Open (Patched (Stbl & "stsz", 16, 1_000), Malformed, Diag.Mp4_Bad_Sample_Table, "sizes beyond the box");
      Expect_Open (Patched (Stbl & "stts", 12, 1_000), Malformed, Diag.Mp4_Bad_Sample_Table, "stts beyond the box");
      --  A composition table whose counts differ from the sample count.
      declare
         V : F4.Track_Spec := Video_Spec (6, Small_Size'Access);
         B : Builder;
      begin
         V.Composition := True;
         B := F4.Build (Movie (One (V), Moov_First => False)).File;
         Put_32 (B, F4.Find (B, Stbl & "ctts") + 16, 5);
         Expect_Track (B.To_Array, Malformed, Diag.Mp4_Bad_Sample_Table, "composition counts");
      end;
      --  stz2 with an invalid field size.
      declare
         V : F4.Track_Spec := Video_Spec (6, Tiny_Size'Access);
         B : Builder;
      begin
         V.Sizes := F4.Compact_8;
         B := F4.Build (Movie (One (V), Moov_First => False)).File;
         B.Data.Replace_Element (F4.Find (B, Stbl & "stz2") + 15, 12);
         Expect_Open (B.To_Array, Malformed, Diag.Mp4_Bad_Sample_Table, "stz2 field size 12");
      end;
      --  Samples outside the media data.
      declare
         Got    : Got_Vectors.Vector;
         Info   : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
      begin
         Read_All (Patched (Stbl & "stco", 16, 0), Got, Info, Opened, Final);
         Check (Opened = Ok and then Final = Malformed and then Got.Is_Empty
                and then Has (Info.Diagnostics, Diag.Mp4_Sample_Outside_Mdat), "chunk before the media data");
         Read_All (Patched (Stbl & "stsz", 20 + 4 * 5, 100_000), Got, Info, Opened, Final);
         Check (Opened = Ok and then Final = Malformed and then Natural (Got.Length) = 5
                and then Has (Info.Diagnostics, Diag.Mp4_Sample_Outside_Mdat), "last sample beyond the media data");
      end;
      --  External data, protection, unknown entries, other sample sizes.
      declare
         V : F4.Track_Spec := Video_Spec (4, Small_Size'Access);
      begin
         V.External := True;
         Expect_Track (F4.Build (Movie (One (V))).File.To_Array, Unsupported_Feature, Diag.Mp4_External_Reference,
                       "external data reference");
         V.External := False;
         V.Sample_Entry :=
           F4.Visual_Entry ("encv", 16, 8,
                            Children => F4.Box ("sinf", F4.Box ("frma", To_Builder ([16#61#, 16#76#, 16#63#,
                                                                                     16#31#]))));
         Expect_Track (F4.Build (Movie (One (V))).File.To_Array, Protected_Content, Diag.Mp4_Protected,
                       "protected sample entry");
         V.Sample_Entry := F4.Visual_Entry ("raw ", 16, 8, Depth => 32);
         Expect_Track (F4.Build (Movie (One (V), Brand => "qt  ")).File.To_Array, Unsupported_Feature,
                       Diag.Mp4_Unsupported_Sample_Entry, "RGB depth 32");
         V.Sample_Entry := F4.Visual_Entry ("zzzz", 16, 8);
         declare
            Got    : Got_Vectors.Vector;
            Info   : Videolib.Metadata.Media_Info;
            Opened, Final : Status_Code;
            Fixture_Of : constant F4.Fixture := F4.Build (Movie (One (V)));
         begin
            Read_All (Fixture_Of.File.To_Array, Got, Info, Opened, Final);
            Check (Info.Tracks (1).Support = Unsupported_Codec and then Info.Tracks (1).Codec = Unknown_Codec
                   and then Has (Info.Diagnostics, Diag.Mp4_Unsupported_Sample_Entry), "unknown sample entry");
            Compare (Fixture_Of, Got, "unknown sample entry: packets still delivered");
         end;
         --  Boxes without the bytes that they should have.
         declare
            Opened : Status_Code;
            Info   : Videolib.Metadata.Media_Info;
            Sound  : F4.Track_Spec := Audio_Spec (3, 1);
            Fields : Builder;
         begin
            V.Sample_Entry := F4.Visual_Entry ("vc-1", 16, 8, Children => F4.Box ("dvc1", (others => <>)));
            Info := Open_Info (F4.Build (Movie (One (V))).File.To_Array, Opened);
            Check_Status (Opened, Ok, "an empty dvc1");
            Check (Info.Tracks (1).Support /= Ok, "an empty dvc1 is no setup");
            --  Version 1 of a sound description, without the fields that it has more than version 0.
            Fields.Bytes ([0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 16, 0, 0, 0, 0,
                           16#BB#, 16#80#, 0, 0]);
            Sound.Sample_Entry := F4.Box (".mp3", Fields);
            Info := Open_Info (F4.Build (Movie (One (Sound))).File.To_Array, Opened);
            Check (Opened /= Invalid_State and then not Info.Tracks.Is_Empty, "a short version 1: " & Opened'Image);
         end;
      end;
   end Malformed_Tables;

   procedure Lazy_Bounds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Count : constant := 120_000;
      V     : F4.Track_Spec;
   begin
      V.Sample_Entry := F4.Visual_Entry ("jpeg", 16, 8);
      V.Timescale := 1000;
      V.Chunks := Pattern ("7 3");
      for I in 1 .. Count loop
         V.Samples.Append (Smp (Payload (I, 1 + I mod 3), 1 + I mod 2, Sync => I mod 100 = 1));
      end loop;
      declare
         Fix   : constant F4.Fixture := F4.Build (Movie (One (V)));
         Data  : constant Byte_Array := Fix.File.To_Array;
         R     : Readers.Reader;
         S     : Status_Code;
         Live, Peak : Byte_Count;
         Got   : Got_Vectors.Vector;
         Result : Readers.Seek_Result;
      begin
         Check (Data'Length > Count * 6, "the sample tables are large");
         Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "large tables: open");
         Readers.Accounting (R, Live, Peak);
         Check (Peak < 100_000, "large tables are read through windows, not loaded:" & Peak'Image);
         --  An exact seek to the middle lands on the sync sample before it.
         Readers.Seek (R, 1, Tick (Fix.Packets (Count / 2 + 50).PTS) * 1_000_000, Readers.Previous_Sync, Result, S);
         Check_Status (S, Ok, "large tables: seek");
         Check (Result.Sync_Time = TS.At_Tick (Tick (Fix.Packets (Count / 2 + 1).PTS) * 1_000_000), "seek landing");
         Drain_Packets (R, Got, S);
         Check_Status (S, End_Of_Stream, "large tables: read after the seek");
         Check (Natural (Got.Length) = Count / 2 and then Got (1).Info.Sample_Index = Count / 2
                and then Got (1).Data.Data = Fix.Packets (Count / 2 + 1).Data.Data
                and then Got.Last_Element.Data.Data = Fix.Packets (Count).Data.Data, "packets after the seek");
         Readers.Accounting (R, Live, Peak);
         Check (Peak < 200_000, "reading keeps memory bounded:" & Peak'Image);
         Readers.Close (R);
         Expect_Fixture (Fix, "120000 samples");
         Expect_Open (Data, Over_Limit, Diag.Work_Limit, "work limit",
                      (Defaults with delta Max_Work_Units => 5_000, Max_Probe_Read_Bytes => 1_000));
      end;
      --  Track limit: tracks beyond Max_Tracks are ignored with a warning.
      declare
         Opened : Status_Code;
         Info   : constant Videolib.Metadata.Media_Info :=
           Open_Info (F4.Build (Movie (Two (Video_Spec (3, Small_Size'Access), Audio_Spec (4)))).File.To_Array, Opened,
                      (Defaults with delta Max_Tracks => 1));
      begin
         Check (Opened = Ok and then Natural (Info.Tracks.Length) = 1 and then Has (Info.Diagnostics, Diag.Track_Limit),
                "tracks beyond Max_Tracks");
      end;
      --  Forward-only sources: the movie box must come first.
      for Moov_First in Boolean loop
         declare
            Fix  : constant F4.Fixture := F4.Build (Movie (Two (Video_Spec (9, Small_Size'Access), Audio_Spec (8)),
                                                       Moov_First => Moov_First));
            Data : constant Byte_Array := Fix.File.To_Array;
            A    : aliased Chunked_Adapter (Data'Length);
            Src  : aliased Videolib.Sources.Source;
            R    : Readers.Reader;
            S    : Status_Code;
            Got  : Got_Vectors.Vector;
         begin
            A.Data := Data;
            A.Chunk := 7;
            Videolib.Sources.Open_Adapter (Src, A'Access, (others => <>), Defaults, S);
            Check_Status (S, Ok, "forward-only source");
            Readers.Open (R, Src, Readers.Default_Options, Defaults, S);
            if Moov_First then
               Check_Status (S, Ok, "forward-only, movie first: open");
               Check (not Readers.Can_Seek (R), "forward-only is not seekable");
               Select_All (R);
               Drain_Packets (R, Got, S);
               Check_Status (S, End_Of_Stream, "forward-only: read to the end");
               Compare (Fix, Got, "forward-only");
               Readers.Close (R);
            else
               Check_Status (S, Not_Seekable, "forward-only, movie last");
            end if;
         end;
      end loop;
   end Lazy_Bounds;

   ------------------------------------------------------------------------------------------------------------
   --  M7-04

   --  Decode every frame of a track (the reader's default selection).
   procedure Frames_Of (Data : Byte_Array; Got : out Natural; Check_Frame : not null access procedure
                          (F : Frames.Frame; Index : Positive); Label : String)
   is
      R : Readers.Reader;
      D : Decoders.Decoder;
      P : Videolib.Packets.Packet;
      F : Frames.Frame;
      S : Status_Code;
      T : Videolib.Tracks.Track_Info;
      Found : Boolean;

      procedure Take is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Got := Got + 1;
            Check_Frame (F, Got);
         end loop;
      end Take;
   begin
      Got := 0;
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Label & ": open");
      T := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
      Check (Found, Label & ": a playable video track");
      if not Found then
         return;
      end if;
      Decoders.Configure (D, T, Readers.Container (R), Defaults, S, Workers => 1);
      Check_Status (S, Ok, Label & ": configure");
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Decoders.Submit (D, P, S);
         Check_Status (S, Ok, Label & ": submit");
         Take;
      end loop;
      Decoders.Drain (D, S);
      Take;
      Decoders.Close (D);
      Readers.Close (R);
   end Frames_Of;

   procedure Compare_With_Jpeglib (F : Frames.Frame; Picture : Byte_Array; Label : String) is
      Info  : constant Frames.Frame_Info := Frames.Info (F);
      Fmt   : constant Pixel_Format := Info.Layout.Format;
      Store : constant Jpeglib.Streams.Byte_Array_Access := new Jpeglib.Streams.Byte_Array (1 .. Picture'Length);
      Input : aliased Jpeglib.Streams.Memory_Source;
      Dec   : Jpeglib.Decoding.Decoder;
      Step  : Jpeglib.Results.Result;
      N     : constant Positive := Positive (Plane_Count (Fmt));
      Views : Jpeglib.Decoding.Raw_Component_View_Array (1 .. Jpeglib.Component_Index (N));
   begin
      for I in Picture'Range loop
         Store (Positive (I - Picture'First + 1)) := Jpeglib.Byte (Picture (I));
      end loop;
      Jpeglib.Streams.Open (Input, Jpeglib.Streams.Const_Byte_Array_Access (Store));
      Jpeglib.Decoding.Initialize
        (Dec, Input'Access,
         (Output_Format => Jpeglib.Images.RGB_24, Raw_Output_Precision => 8,
          Raw_Precision => Jpeglib.Decoding.Scale_To_Output_Precision,
          Raw_Byte_Order => Jpeglib.Decoding.Least_Significant_Byte_First, others => <>));
      Step := Jpeglib.Decoding.Read_Header (Dec);
      Check (Jpeglib.Results.Succeeded (Step), Label & ": reference header");
      for C in 1 .. N loop
         declare
            PL : constant Plane_Layout := Info.Layout.Planes (Plane_Number (C));
         begin
            Views (Jpeglib.Component_Index (C)) :=
              (Width => PL.Width, Height => PL.Height, Stride => Jpeglib.Row_Stride (PL.Width),
               Accessible_Bytes => Jpeglib.Byte_Count (PL.Width * PL.Height),
               Storage => new Jpeglib.Streams.Byte_Array (1 .. PL.Width * PL.Height));
         end;
      end loop;
      Step := Jpeglib.Decoding.Decode_Raw_Components (Dec, Views);
      Check (Jpeglib.Results.Succeeded (Step), Label & ": reference decode");
      for C in 1 .. N loop
         declare
            PL : constant Plane_Layout := Info.Layout.Planes (Plane_Number (C));
            V  : Jpeglib.Streams.Byte_Array renames Views (Jpeglib.Component_Index (C)).Storage.all;
         begin
            for Y in 0 .. PL.Height - 1 loop
               for X in 0 .. PL.Width - 1 loop
                  if Frames.Sample (F, Plane_Number (C), X, Y) /= Natural (V (Y * PL.Width + X + 1)) then
                     Check (False, Label & ": sample differs from jpeglib's in plane" & C'Image);
                     return;
                  end if;
               end loop;
            end loop;
         end;
      end loop;
      Jpeglib.Decoding.Finalize (Dec);
   end Compare_With_Jpeglib;

   procedure Sample_Entries (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      --  QuickTime uncompressed RGB, rows padded to an even length.
      declare
         V : F4.Track_Spec;
         Got : Natural;
         procedure Check_RGB (F : Frames.Frame; Index : Positive) is
         begin
            Check (Frames.Info (F).Layout.Format = RGB_24, "raw RGB frame format");
            for Y in 0 .. 2 loop
               for X in 0 .. 4 loop
                  for C in 1 .. 3 loop
                     if Frames.Sample (F, 1, X * 3 + C - 1, Y) /= F4.RGB_Value (5, X, Y, C, Index - 1) then
                        Check (False, "raw RGB sample differs in frame" & Index'Image);
                        return;
                     end if;
                  end loop;
               end loop;
            end loop;
         end Check_RGB;
      begin
         V.Sample_Entry := F4.Visual_Entry ("raw ", 5, 3, 24);
         V.Timescale := 600;
         for I in 1 .. 4 loop
            V.Samples.Append (Smp (F4.RGB_Frame (5, 3, I - 1), 20));
         end loop;
         Frames_Of (F4.Build (Movie (One (V), Brand => "qt  ")).File.To_Array, Got, Check_RGB'Access, "MOV raw RGB");
         Check (Got = 4, "every raw RGB frame decoded");
         declare
            Opened : Status_Code;
            Info   : constant Videolib.Metadata.Media_Info :=
              Open_Info (F4.Build (Movie (One (V))).File.To_Array, Opened);
         begin
            Check (Info.Tracks (1).Codec = Raw_Video and then Info.Tracks (1).Support = Unsupported_Codec,
                   "QuickTime raw RGB is not a verified MP4 binding");
         end;
      end;
      --  JPEG in QuickTime and MP4, and an MPEG-4 elementary stream of object type JPEG.
      for Variant in 1 .. 3 loop
         declare
            V    : F4.Track_Spec;
            Got  : Natural;
            Pics : String_Vectors.Vector;
            Label : constant String := (case Variant is when 1 => "MOV jpeg", when 2 => "MP4 jpeg",
                                                       when others => "MP4 mp4v of object type JPEG");
            procedure Check_JPEG (F : Frames.Frame; Index : Positive) is
               Pic : constant Byte_Array := Videolib_Fixtures.JPEG.Picture (32, 16, Index);
            begin
               Compare_With_Jpeglib (F, Pic, Label & " frame" & Index'Image);
            end Check_JPEG;
            Esds : Builder;
         begin
            Esds.U8 (0);
            Esds.U24_BE (0);
            Esds.U8 (3);
            Esds.U8 (18);
            Esds.U16_BE (1);
            Esds.U8 (0);
            Esds.U8 (4);
            Esds.U8 (13);
            Esds.U8 (16#6C#);
            Esds.U8 (16#11#);
            Esds.U24_BE (0);
            Esds.U32_BE (0);
            Esds.U32_BE (0);
            V.Sample_Entry := (if Variant = 3 then F4.Visual_Entry ("mp4v", 32, 16, Children => F4.Box ("esds", Esds))
                               else F4.Visual_Entry ("jpeg", 32, 16));
            V.Timescale := 25;
            for I in 1 .. 3 loop
               V.Samples.Append (Smp (To_Builder (Videolib_Fixtures.JPEG.Picture (32, 16, I)), 1));
            end loop;
            Frames_Of (F4.Build (Movie (One (V), Brand => (if Variant = 1 then "qt  " else "isom"))).File.To_Array,
                       Got, Check_JPEG'Access, Label);
            Check (Got = 3, Label & ": every frame decoded");
            pragma Unreferenced (Pics);
         end;
      end loop;
      --  Sound sample descriptions.
      declare
         type Sound_Case is record
            Brand    : String (1 .. 4);
            Format   : String (1 .. 4);
            Version  : Natural;
            Codec    : Codec_Id;
         end record;
         Cases : constant array (1 .. 5) of Sound_Case :=
           [("isom", "sowt", 0, PCM_Audio), ("qt  ", "twos", 0, PCM_Audio), ("qt  ", "sowt", 1, PCM_Audio),
            ("qt  ", "lpcm", 2, PCM_Audio), ("isom", "Opus", 0, Opus)];
      begin
         for C of Cases loop
            declare
               A      : F4.Track_Spec := Audio_Spec (4, Number => 1);
               Opened : Status_Code;
               Info   : Videolib.Tracks.Track_Info;
            begin
               A.Sample_Entry := F4.Sound_Entry (C.Format, 6, 24, 44_100, C.Version);
               Info := Open_Info (F4.Build (Movie (One (A), Brand => C.Brand)).File.To_Array, Opened).Tracks (1);
               Check (Opened = Ok and then Info.Kind = Videolib.Tracks.Audio_Track and then Info.Codec = C.Codec
                      and then Info.Audio.Channels = 6 and then Info.Audio.Bits_Per_Sample = 24
                      and then Info.Audio.Sample_Rate = 44_100,
                      "sound description " & C.Format & " version" & C.Version'Image);
            end;
         end loop;
      end;
      --  MPEG audio by its object type, also inside a QuickTime 'wave' box.
      declare
         type Brand_List is array (1 .. 2) of String (1 .. 4);
         Brands : constant Brand_List := ["isom", "qt  "];
         Esds : Builder;
      begin
         Esds.U8 (0);
         Esds.U24_BE (0);
         Esds.U8 (3);
         Esds.U8 (16#80#);
         Esds.U8 (16#80#);
         Esds.U8 (16#80#);
         Esds.U8 (18);
         Esds.U16_BE (1);
         Esds.U8 (0);
         Esds.U8 (4);
         Esds.U8 (13);
         Esds.U8 (16#6B#);
         Esds.U8 (16#15#);
         Esds.U24_BE (0);
         Esds.U32_BE (0);
         Esds.U32_BE (0);
         for Brand of Brands loop
            declare
               A      : F4.Track_Spec := Audio_Spec (3, Number => 1);
               Opened : Status_Code;
               Inner  : constant Builder :=
                 (if Brand = "qt  " then F4.Box ("wave", F4.Box ("esds", Esds)) else F4.Box ("esds", Esds));
            begin
               A.Sample_Entry := F4.Sound_Entry ("mp4a", 2, 16, 48_000, (if Brand = "qt  " then 1 else 0), Inner);
               Check (Open_Info (F4.Build (Movie (One (A), Brand => Brand)).File.To_Array, Opened).Tracks (1).Codec
                      = MP3, "MPEG audio object type in " & Brand);
            end;
         end loop;
      end;
      --  Timed text: reported and delivered.
      declare
         X      : F4.Track_Spec;
         Got    : Got_Vectors.Vector;
         Info   : Videolib.Metadata.Media_Info;
         Opened, Final : Status_Code;
         Fix    : F4.Fixture;
      begin
         X.Handler := "text";
         X.Sample_Entry := F4.Text_Entry ("tx3g");
         X.Timescale := 1000;
         for I in 1 .. 3 loop
            X.Samples.Append (Smp (Payload (I, 9), 1_500));
         end loop;
         Fix := F4.Build (Movie (One (X)));
         Read_All (Fix.File.To_Array, Got, Info, Opened, Final);
         Check (Info.Tracks (1).Kind = Videolib.Tracks.Subtitle_Track and then Info.Tracks (1).Codec = Timed_Text
                and then Info.Tracks (1).Support = Ok, "3GPP timed text track");
         Compare (Fix, Got, "timed text packets");
      end;
   end Sample_Entries;

   procedure AVC_Configuration_And_Claims (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Length_Sizes : constant array (1 .. 4) of Positive := [1, 2, 4, 3];
      type Format_List is array (1 .. 2) of String (1 .. 4);
      Formats : constant Format_List := ["avc1", "avc3"];
      use Videolib.Capabilities;
   begin
      for Length_Size of Length_Sizes loop
         for Format of Formats loop
            declare
               V      : F4.Track_Spec := Video_Spec (3, Small_Size'Access,
                                                     Entry_Box => F4.Visual_Entry (Format, 16, 16,
                                                       Children => F4.AVC_Configuration (Length_Size)));
               Fix    : constant F4.Fixture := F4.Build (Movie (One (V)));
               Got    : Got_Vectors.Vector;
               Info   : Videolib.Metadata.Media_Info;
               Opened, Final : Status_Code;
               Config : constant Builder := F4.AVC_Configuration (Length_Size);
               Want   : Videolib.Tracks.Byte_Vectors.Vector;
               Label  : constant String := Format & " NAL length" & Length_Size'Image;
            begin
               for I in 8 .. Videolib_Fixtures.Length (Config) - 1 loop
                  Want.Append (Config.Data.Element (I));
               end loop;
               Read_All (Fix.File.To_Array, Got, Info, Opened, Final);
               Check_Status (Opened, Ok, Label & ": open");
               if Length_Size = 3 then
                  Check (Info.Tracks (1).Support = Malformed
                         and then Has (Info.Diagnostics, Diag.Mp4_Unsupported_Sample_Entry), Label & ": refused");
               else
                  Check (Info.Tracks (1).Codec = AVC and then Ada.Strings.Unbounded.To_String
                           (Info.Tracks (1).Codec_Tag) = Format, Label & ": codec and tag");
                  Check (Info.Tracks (1).Codec_Private = Want, Label & ": avcC bytes kept");
                  Check (Info.Tracks (1).Support = (if Build_Options.Patented then Ok else Unsupported_Codec),
                         Label & ": AVC is decoded only when built in");
                  Compare (Fix, Got, Label);
                  Check (not Got.Is_Empty and then Got (1).Info.Framing =
                           (case Length_Size is when 1 => Videolib.Packets.Length_Prefixed_1,
                                                when 2 => Videolib.Packets.Length_Prefixed_2,
                                                when others => Videolib.Packets.Length_Prefixed_4),
                         Label & ": packet framing");
                  pragma Unreferenced (V);
               end if;
            end;
         end loop;
      end loop;
      Check (Container_Support (MP4) = Verified and then Container_Support (QuickTime) = Verified,
             "MP4 and QuickTime containers verified");
      Check (Is_Supported (MP4, MJPEG) and then Is_Supported (MP4, VP8)
             and then Is_Supported (MP4, VP9) = Build_Options.Patented
             and then Is_Supported (MP4, MPEG4_Part2)
             and then Is_Supported (QuickTime, MJPEG) and then Is_Supported (QuickTime, Raw_Video),
             "verified bindings");
      Check (Is_Supported (MP4, AVC) = Build_Options.Patented
             and then Is_Supported (QuickTime, AVC) = Build_Options.Patented, "AVC claimed only when built in");
      Check (not Is_Supported (MP4, HEVC) and then not Is_Supported (MP4, AV1)
             and then not Is_Supported (MP4, Raw_Video), "no claim for codecs that are not decoded");
   end AVC_Configuration_And_Claims;

   ------------------------------------------------------------------------------------------------------------
   --  VP8 and VP9 vectors in MP4: decoding, seeking and playback

   function Vector_Path (Directory, Name : String) return String is
     ((if Directory = External.VP8_Directory and then Ada.Environment_Variables.Exists ("VIDEOLIB_VP8_VECTORS")
       then Ada.Environment_Variables.Value ("VIDEOLIB_VP8_VECTORS")
       elsif Directory = External.VP9_Directory and then Ada.Environment_Variables.Exists ("VIDEOLIB_VP9_VECTORS")
       then Ada.Environment_Variables.Value ("VIDEOLIB_VP9_VECTORS")
       else "fixtures/external/" & Directory) & "/" & Name);

   --  The vector's packets rewritten as an MP4 file ('vp08' or 'vp09' with a vpcC box).
   function MP4_Of (Path : String; Codec : Codec_Id) return Byte_Array is
      R : Readers.Reader;
      P : Videolib.Packets.Packet;
      S : Status_Code;
      V : F4.Track_Spec;
      Times : String_Vectors.Vector;
      Previous : Tick := 0;
      First    : Boolean := True;
      Pending  : Builder;
      Key      : Boolean := True;
   begin
      Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Path & ": open");
      declare
         Found : Boolean;
         Track : constant Videolib.Tracks.Track_Info :=
           Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
      begin
         V.Sample_Entry := F4.Visual_Entry ((if Codec = VP8 then "vp08" else "vp09"), Track.Video.Coded_Width,
                                            Track.Video.Coded_Height,
                                            Children => F4.VP_Configuration (0, 2, 2, 2, False));
         V.Timescale := Positive (Track.Time_Base.Denominator / Track.Time_Base.Numerator);
      end;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         declare
            Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
         begin
            if not First then
               V.Samples.Append (Smp (Pending, Natural (Info.PTS.Value - Previous), Sync => Key));
            end if;
            First := False;
            Previous := Info.PTS.Value;
            Pending := To_Builder (Videolib.Packets.Payload (P));
            Key := Info.Keyframe;
         end;
      end loop;
      V.Samples.Append (Smp (Pending, 1, Sync => Key));
      Readers.Close (R);
      V.Chunks := Pattern ("4");
      pragma Unreferenced (Times);
      return F4.Build (Movie (One (V))).File.To_Array;
   end MP4_Of;

   function Digests_Of (Path : String) return String_Vectors.Vector is
      Result : String_Vectors.Vector;
      File   : Ada.Streams.Stream_IO.File_Type;
      Text   : constant String := Load_Text (Path);
      First  : Positive := Text'First;
   begin
      pragma Unreferenced (File);
      for I in Text'Range loop
         if Text (I) = ASCII.LF then
            if I - First >= 32 then
               Result.Append (Text (First .. First + 31));
            end if;
            First := I + 1;
         end if;
      end loop;
      return Result;
   end Digests_Of;

   function Frame_Digest (F : Frames.Frame) return String is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      procedure Add_Plane (Data : Byte_Array; Layout : Plane_Layout) is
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
      for P in Plane_Number range 1 .. 3 loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      return GNAT.MD5.Digest (Context);
   end Frame_Digest;

   procedure VP_In_MP4 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Vector_Case is record
         Directory : access constant String;
         Name      : access constant String;
         Codec     : Codec_Id;
      end record;
      VP8_Dir  : aliased constant String := External.VP8_Directory;
      VP9_Dir  : aliased constant String := External.VP9_Directory;
      VP8_Name : aliased constant String := "vp80-00-comprehensive-007.ivf";
      VP9_Name : aliased constant String := "vp90-2-02-size-66x66.webm";
      Cases    : constant array (1 .. 2) of Vector_Case :=
        [(VP8_Dir'Access, VP8_Name'Access, VP8), (VP9_Dir'Access, VP9_Name'Access, VP9)];
   begin
      for C of Cases when Build_Options.Patented or else C.Codec /= VP9 loop
         declare
            Source : constant String := Vector_Path (C.Directory.all, C.Name.all);
         begin
            Check (Ada.Directories.Exists (Source), Source & " missing (run fetch_vectors)");
            if Ada.Directories.Exists (Source) then
               declare
                  Data  : constant Byte_Array := MP4_Of (Source, C.Codec);
                  Want  : constant String_Vectors.Vector := Digests_Of (Source & ".md5");
                  Label : constant String := C.Name.all & " in MP4";
                  Got   : Natural;
                  Times : Videolib.Tracks.Track_Id_Vectors.Vector;
                  R     : Readers.Reader;
                  D     : Decoders.Decoder;
                  N     : Seeking.Navigator;
                  F     : Frames.Frame;
                  S     : Status_Code;
                  Result : Readers.Seek_Result;

                  procedure Check_Frame (F : Frames.Frame; Index : Positive) is
                  begin
                     if Index > Natural (Want.Length) or else Frame_Digest (F) /= Want (Index) then
                        Check (False, Label & ": frame" & Index'Image & " differs from its digest");
                     end if;
                  end Check_Frame;

                  Found : Boolean;
                  Track : Videolib.Tracks.Track_Info;
                  Pts   : Natural := 0;
               begin
                  Frames_Of (Data, Got, Check_Frame'Access, Label);
                  Check (Got = Natural (Want.Length), Label & ": every frame decoded:" & Got'Image);
                  --  Exact seeks to every tenth frame land on the golden picture.
                  Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
                  Track := Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
                  Decoders.Configure (D, Track, Readers.Container (R), Defaults, S, Workers => 1);
                  Check_Status (S, Ok, Label & ": configure for seeking");
                  declare
                     Fix_Times : Got_Vectors.Vector;
                     Info      : Videolib.Metadata.Media_Info;
                     Opened, Final : Status_Code;
                  begin
                     Read_All (Data, Fix_Times, Info, Opened, Final);
                     for I in reverse 1 .. Natural (Fix_Times.Length) loop
                        if I mod 3 = 1 or else I = Natural (Fix_Times.Length) then
                           declare
                              Target : constant Tick := Fix_Times (I).Info.PTS.Value * 1_000_000_000
                                / Tick (Track.Time_Base.Denominator / Track.Time_Base.Numerator);
                           begin
                              Seeking.Seek_Frame (N, R, D, Target, Readers.Exact_At_Or_After, F, Result, S);
                              Check (S = Ok and then Frame_Digest (F) = Want (I), Label & ": seek to frame" & I'Image);
                              Pts := Pts + 1;
                           end;
                        end if;
                     end loop;
                  end;
                  Check (Pts > 2, Label & ": seeks made");
                  Decoders.Close (D);
                  Readers.Close (R);
                  --  Playback on a manual clock presents every frame in order.
                  declare
                     use Videolib.Playback;
                     Ms     : constant := 1_000_000;
                     Clock  : aliased Manual_Clock;
                     Sess   : Session;
                     E      : Event;
                     Seen   : Natural := 0;
                  begin
                     Clock.Set (1_000 * Ms);
                     Open_Memory (Sess, Data, S, Default_Options, Time => Clock'Unchecked_Access);
                     Check_Status (S, Ok, Label & ": playback open");
                     Play (Sess, S);
                     for Step in 1 .. 50_000 loop
                        loop
                           Next_Event (Sess, E, S);
                           exit when S /= Ok;
                        end loop;
                        Poll (Sess, F, S);
                        if S = Ok then
                           Seen := Seen + 1;
                           Check (Seen <= Natural (Want.Length) and then Frame_Digest (F) = Want (Seen),
                                  Label & ": presented frame" & Seen'Image);
                        elsif S = End_Of_Stream then
                           exit;
                        else
                           Clock.Advance (Ms);
                        end if;
                     end loop;
                     Check (Seen = Natural (Want.Length) and then State (Sess) = Ended, Label & ": played to the end");
                     Close (Sess);
                  end;
                  pragma Unreferenced (Times);
               end;
            end if;
         end;
      end loop;
   end VP_In_MP4;

   --  A seek starts an MPEG audio track as many packets earlier as its bit reservoir and filters need.
   procedure Audio_Lead_In (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function One_Byte (I : Positive) return Natural is (1 + I mod 3);

      --  The first audio packet after a seek of the video track to Target seconds, counted from 0.
      function First_Packet
        (Format : String; Channels, Rate, Size, Frames : Positive; Target : Natural; Edited : Boolean;
         Profile : Natural) return Integer
      is
         A    : F4.Track_Spec := Audio_Spec (1);
         V    : constant F4.Track_Spec :=
           Video_Spec (10, One_Byte'Access, Scale => 1_000, Duration => 1_000, Sync_Each => 1);
         R    : Readers.Reader;
         S    : Status_Code;
         P    : Videolib.Packets.Packet;
         Land : Readers.Seek_Result;
      begin
         if Profile = 0 then
            A.Sample_Entry := F4.Sound_Entry (Format, Channels, 16, Rate);
         else
            declare
               Setup : Builder;
            begin
               --  ES descriptor, decoder configuration (MPEG-4 audio), AudioSpecificConfig (44.1 kHz, stereo).
               for B of Byte_Array'(3, 22, 0, 1, 0, 4, 17, 16#40#, 16#15#, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 2) loop
                  Setup.U8 (Natural (B));
               end loop;
               Setup.U8 (Profile * 8 + 2);
               Setup.U8 (16#10#);
               A.Sample_Entry := F4.Sound_Entry (Format, Channels, 16, Rate,
                                                 Children => F4.Full_Box ("esds", 0, 0, Setup));
            end;
         end if;
         A.Timescale := Rate;
         A.Samples.Clear;
         for I in 0 .. 10 * Rate / Frames loop
            declare
               Content : Builder := Payload (0, Size - 1);
            begin
               Content.U8 (I mod 256);
               A.Samples.Append (Smp (Content, Frames));
            end;
         end loop;
         if Edited then
            A.Edits.Append (F4.Edit'(Duration => 9_000, Media_Time => 1_105, others => <>));
         end if;
         Readers.Open_Memory (R, F4.Build (Movie (Two (V, A), Brand => "qt  ")).File.To_Array,
                              (Readers.Default_Options with delta Include_Audio => True), Defaults, S);
         Check_Status (S, Ok, Format & ": open");
         Readers.Seek (R, Readers.Selected_Video (R), Tick (Target) * 1_000_000_000, Readers.Previous_Sync, Land, S);
         Check_Status (S, Ok, Format & ": seek");
         loop
            Readers.Next_Packet (R, P, S);
            exit when S /= Ok or else Videolib.Packets.Info (P).Track /= Readers.Selected_Video (R);
         end loop;
         Check_Status (S, Ok, Format & ": an audio packet");
         return Integer (Videolib.Packets.Payload (P) (Videolib.Packets.Payload (P)'Last));
      end First_Packet;

      procedure Expect
        (Format : String; Channels, Rate, Size, Frames : Positive; Target, Want : Natural; Edited : Boolean := False;
         Profile : Natural := 0)
      is
         Got : constant Integer := First_Packet (Format, Channels, Rate, Size, Frames, Target, Edited, Profile);
      begin
         Check (Got = Want mod 256, Format & Rate'Image & Size'Image & Target'Image & ": from packet" & Got'Image
                & ", not" & Natural'Image (Want mod 256));
      end Expect;
   begin
      --  The packet that covers the target; one that is dropped; and those with 511 or 255 bytes of data.
      Expect (".mp3", 2, 44_100, 417, 1_152, 4, Want => 153 - 1 - 2);
      Expect (".mp3", 2, 48_000, 960, 1_152, 4, Want => 166 - 1 - 1);
      Expect (".mp3", 1, 44_100, 104, 1_152, 4, Want => 153 - 1 - 7);
      Expect (".mp3", 1, 22_050, 52, 576, 4, Want => 153 - 2 - 7);
      Expect (".mp2", 2, 48_000, 576, 1_152, 4, Want => 166 - 1);
      --  AAC: one block; what the predictors of Long Term Prediction and the Main profile remember.
      Expect ("mp4a", 2, 44_100, 400, 1_024, 9, Want => 387 - 1, Profile => 2);
      Expect ("mp4a", 2, 44_100, 400, 1_024, 9, Want => 387 - 128, Profile => 4);
      Expect ("mp4a", 2, 44_100, 400, 1_024, 9, Want => 387 - 360, Profile => 1);
      Expect ("mp4a", 2, 44_100, 400, 1_024, 4, Want => 0, Profile => 1);
      Expect ("sowt", 2, 48_000, 4, 1, 4, Want => 192_000);
      --  At the start, everything; also the packets of the encoder's delay, which are before time 0.
      Expect (".mp3", 1, 22_050, 52, 576, 0, Want => 0);
      Expect (".mp3", 2, 48_000, 960, 576, 0, Want => 0, Edited => True);
      Expect (".mp2", 1, 24_000, 192, 576, 0, Want => 0, Edited => True);
   end Audio_Lead_In;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Sample_Tables'Access,
                        "M7-01 hand-built sample tables: head and tail moov, stz2, co64, 64-bit sizes, exact packets");
      Register_Routine (T, Composition_Offsets'Access, "M7-01 signed composition offsets and exact PTS/DTS");
      Register_Routine (T, Conformance_Files'Access, "M7-01 MPEG conformance files against their reference dumps");
      Register_Routine (T, Edits_And_Timeline'Access,
                        "M7-02 empty and media edits, refused edits, variable frame rate, unknown duration");
      Register_Routine (T, Orientation_And_Tracks'Access,
                        "M7-02 orientation matrices, aspect, colour, display size and several tracks");
      Register_Routine (T, Compressed_Header'Access, "M28-02 compressed movie headers of QuickTime (cmov)");
      Register_Routine (T, Malformed_Structure'Access,
                        "M7-03 malformed box sizes, missing and repeated boxes, fragments, depth and truncation");
      Register_Routine (T, Malformed_Tables'Access,
                        "M7-03 inconsistent counts, samples outside mdat, external, protected and unknown entries");
      Register_Routine (T, Lazy_Bounds'Access,
                        "M7-03 lazy bounded sample tables, seeking, work and track limits, forward-only sources");
      Register_Routine (T, Sample_Entries'Access,
                        "M7-04 MOV and MP4 sample entries: raw RGB, JPEG, sound descriptions, timed text");
      Register_Routine (T, AVC_Configuration_And_Claims'Access,
                        "M7-04 avcC configuration, NAL length framing, avc1 and avc3, capability claims");
      Register_Routine (T, VP_In_MP4'Access,
                        "M7-04 VP8 and VP9 in MP4: golden digests, exact seeking and playback");
      Register_Routine (T, Fragment_Tests.Inheritance'Access,
                        "M17-01 fragment defaults from trex and tfhd, runs, two tracks, signed offsets, exact packets");
      Register_Routine (T, Fragmented_Conformance_Files'Access,
                        "M17-01 fragmented MPEG conformance files against their reference dumps and tfra boxes");
      Register_Routine (T, Fragment_Tests.Forward_And_Invalid'Access,
                        "M17-02 forward-only fragments, missing init and defaults, media data, overflow, protection");
      Register_Routine (T, Audio_Lead_In'Access, "M7-02 seeks lead MPEG audio and AAC tracks in");
      Register_Routine (T, Fragment_Tests.Seeking'Access,
                        "M17-03 seeking by the fragment scan with a verified sidx, AVC order across fragments");
      Register_Routine (T, Fragment_Tests.Conformance_Seeks'Access,
                        "M17-03 fragmented conformance files: AVC decode order and seeks to every sync sample");
   end Register_Tests;

end Videolib.Testing.Test_MP4;

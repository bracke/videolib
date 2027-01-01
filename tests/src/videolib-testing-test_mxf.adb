with Ada.Containers.Vectors;
with Ada.Streams.Stream_IO;
with GNAT.MD5;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Sources;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib_Fixtures.External;
with Videolib_Fixtures.MXF;

package body Videolib.Testing.Test_MXF is

   use Videolib.Testing.Support;
   use Videolib_Fixtures.MXF;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element_Array;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Diagnostics.Diagnostic_Code;
   use type Videolib.Tracks.Track_Kind;

   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Readers renames Videolib.Readers;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   overriding function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("MXF files"));

   --  A decoded picture: its time in nanoseconds and what it looks like.
   type Seen_Picture is record
      Time   : Tick := -1;
      Digest : String (1 .. 32) := [others => ' '];
   end record;
   package Seen_Vectors is new Ada.Containers.Vectors (Positive, Seen_Picture);
   use type Seen_Vectors.Vector;

   --  What a file gives.
   type Outcome is record
      Opened   : Status_Code := Ok;
      Status   : Status_Code := Ok;
      Info     : Videolib.Metadata.Media_Info;
      Pictures : Seen_Vectors.Vector;
      Sound    : Videolib_Fixtures.Builder;
      Orderly  : Boolean := True;
      Live     : Byte_Count := 0;
   end record;

   function Seen (F : Frames.Frame) return Seen_Picture is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Result  : Seen_Picture;
      S       : Status_Code;

      procedure Add (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
         First : Byte_Offset;
      begin
         for Y in 0 .. Layout.Height - 1 loop
            First := Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride);
            GNAT.MD5.Update (Context, Data (First .. First + Byte_Offset (Layout.Width * Layout.Element_Bytes) - 1));
         end loop;
      end Add;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Add'Access);
      end loop;
      Result.Digest := GNAT.MD5.Digest (Context);
      Videolib.Timestamps.Rescale
        (Frames.Info (F).PTS.Value, Frames.Info (F).Time_Base, Videolib.Timestamps.Nanoseconds, Result.Time, S);
      if S /= Ok or else not Frames.Info (F).PTS.Known then
         Result.Time := -1;
      end if;
      return Result;
   end Seen;

   --  Read an open file to its end.
   procedure Drain (R : in out Readers.Reader; Result : in out Outcome) is
      D      : Decoders.Decoder;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Peak   : Byte_Count;
      Next   : Tick := -1;
      Video  : Track_Id := No_Track;
      Sound  : Track_Id := No_Track;
      Ids    : Videolib.Tracks.Track_Id_Vectors.Vector;

      procedure Take is
         F : Frames.Frame;
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Result.Pictures.Append (Seen (F));
         end loop;
      end Take;
   begin
      Result.Info := Readers.Inspect (R);
      Video := Readers.Selected_Video (R);
      for T of Result.Info.Tracks loop
         if T.Kind = Videolib.Tracks.Audio_Track and then T.Support = Ok then
            Sound := T.Id;
            Ids.Append (T.Id);
         elsif T.Id = Video then
            Ids.Append (T.Id);
            Decoders.Configure (D, T, Readers.Container (R), Defaults, Result.Status, Workers => 1);
         end if;
      end loop;
      Readers.Select_Tracks (R, Ids, S);
      Check_Status (S, Ok, "tracks selected");
      while Result.Status = Ok loop
         Readers.Next_Packet (R, P, Result.Status);
         exit when Result.Status /= Ok;
         if P.Info.Track = Video then
            Decoders.Submit (D, P, Result.Status);
            Take;
         elsif P.Info.Track = Sound then
            Result.Orderly := Result.Orderly and then P.Info.PTS.Known
              and then (Next < 0 or else P.Info.PTS.Value = Next);
            Next := P.Info.PTS.Value + P.Info.Duration.Value;
            Videolib_Fixtures.Bytes (Result.Sound, Videolib.Packets.Payload (P));
         end if;
      end loop;
      if Result.Status = End_Of_Stream then
         Decoders.Drain (D, Result.Status);
         Take;
      end if;
      Decoders.Close (D);
      Decoders.Accounting (D, Result.Live, Peak);
   end Drain;

   function Read (Data : Byte_Array; Bounds : Videolib.Limits.Limit_Set := Defaults) return Outcome is
      R      : Readers.Reader;
      Result : Outcome;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, Result.Opened);
      Result.Status := Result.Opened;
      if Result.Opened = Ok then
         Drain (R, Result);
      end if;
      Result.Info.Diagnostics := Readers.Diagnostics (R);
      Readers.Close (R);
      return Result;
   end Read;

   --  The same from a source that cannot go back.
   function Read_Forward (Data : Byte_Array) return Outcome is
      A      : aliased Chunked_Adapter (Data'Length);
      Source : aliased Videolib.Sources.Source;
      R      : Readers.Reader;
      Result : Outcome;
      S      : Status_Code;
   begin
      A.Data := Data;
      A.Chunk := 509;
      Videolib.Sources.Open_Adapter (Source, A'Access, (others => <>), Defaults, S);
      Check_Status (S, Ok, "forward-only source");
      Readers.Open (R, Source, Readers.Default_Options, Defaults, Result.Opened);
      Result.Status := Result.Opened;
      if Result.Opened = Ok then
         Check (not Readers.Can_Seek (R), "forward-only is not seekable");
         Drain (R, Result);
      end if;
      Result.Info.Diagnostics := Readers.Diagnostics (R);
      Readers.Close (R);
      return Result;
   end Read_Forward;

   function Noted (Item : Outcome; Code : Videolib.Diagnostics.Diagnostic_Code) return Boolean is
     (for some K in 1 .. Item.Info.Diagnostics.Count => Item.Info.Diagnostics.Items (K).Code = Code);

   --  Seek to every picture of a file, and compare.
   procedure Check_Seeks (Data : Byte_Array; Want : Seen_Vectors.Vector; Label : String) is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Videolib.Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
      Found  : Boolean;
      Count  : constant Positive := Want.Last_Index;
      I      : Positive;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Decoders.Configure
        (D, Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found),
         Readers.Container (R), Defaults, S, Workers => 1);
      Check_Status (S, Ok, Label & ": configure");
      for Turn in 1 .. 2 * Count loop
         I := (if Turn <= Count then Count + 1 - Turn else 1 + 5 * Turn mod Count);
         Videolib.Seeking.Seek_Frame (N, R, D, Want (I).Time, Readers.Exact_At_Or_After, F, Result, S);
         Check_Status (S, Ok, Label & ": seek to picture" & I'Image);
         if S = Ok then
            Check (Seen (F) = Want (I), Label & ": picture and time after a seek to" & I'Image);
         end if;
      end loop;
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Seeks;

   ------------------------------------------------------------------------------------------------------------
   --  Pictures

   Many : constant := 13;

   --  Uncompressed pictures, as a file has them.
   function Plain (Item : Settings; Count : Natural := Many) return Picture_Vectors.Vector is
      Result : Picture_Vectors.Vector;

      function Value (Plane, X, Y, N : Natural) return Natural is ((X * 7 + Y * 13 + Plane * 50 + N * 17) mod 256);
   begin
      for N in 0 .. Count - 1 loop
         declare
            B : Videolib_Fixtures.Builder;
            R : Natural;
         begin
            for Line in 0 .. Item.Height - 1 loop
               --  The second field after the first one.
               R := (if Item.Two_Fields then (if Line < Item.Height / 2 then 2 * Line else 2 * Line - Item.Height + 1)
                     else Line);
               for X in 0 .. Item.Width - 1 loop
                  case Item.Form is
                     when Pairs   =>
                        B.U8 (Value (1 + X mod 2, X / 2, R, N));
                        B.U8 (Value (0, X, R, N));
                     when Letters =>
                        for P in 0 .. 2 loop
                           B.U8 (Value (P, X, R, N));
                        end loop;
                     when others  =>
                        B.U8 (Value (0, X, R, N));
                  end case;
               end loop;
            end loop;
            if Item.Form = Planar then
               for P in 1 .. 2 loop
                  for Y in 0 .. Item.Height / 2 - 1 loop
                     for X in 0 .. Item.Width / 2 - 1 loop
                        B.U8 (Value (P, X, Y, N));
                     end loop;
                  end loop;
               end loop;
            end if;
            Result.Append (Picture'(Data => B.Data, Shown => N, Key => True));
         end;
      end loop;
      return Result;
   end Plain;

   --  What the pictures of Plain are to look like.
   function Plain_Digest (Item : Settings; N : Natural) return String is
      B : Videolib_Fixtures.Builder;

      function Value (Plane, X, Y : Natural) return Natural is ((X * 7 + Y * 13 + Plane * 50 + N * 17) mod 256);
   begin
      for Y in 0 .. Item.Height - 1 loop
         for X in 0 .. Item.Width - 1 loop
            case Item.Form is
               when Pairs   =>
                  --  Luma before chroma.
                  B.U8 (Value (0, X, Y));
                  B.U8 (Value (1 + X mod 2, X / 2, Y));
               when Letters =>
                  for P in 0 .. 2 loop
                     B.U8 (Value (P, X, Y));
                  end loop;
               when others  =>
                  B.U8 (Value (0, X, Y));
            end case;
         end loop;
      end loop;
      if Item.Form = Planar then
         for P in 1 .. 2 loop
            for Y in 0 .. Item.Height / 2 - 1 loop
               for X in 0 .. Item.Width / 2 - 1 loop
                  B.U8 (Value (P, X, Y));
               end loop;
            end loop;
         end loop;
      end if;
      return GNAT.MD5.Digest (B.To_Array);
   end Plain_Digest;

   --  The coded pictures of a file made by another program, and its headers outside of them.
   function Coded_Pictures (File : String; Headers : out Videolib_Fixtures.Builder) return Picture_Vectors.Vector is
      package IO renames Ada.Streams.Stream_IO;
      Handle : IO.File_Type;
      R      : Readers.Reader;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Result : Picture_Vectors.Vector;
   begin
      IO.Open (Handle, IO.In_File, "fixtures/" & File);
      declare
         Data : Byte_Array (1 .. Byte_Offset (IO.Size (Handle)));
         Last : Byte_Offset;
      begin
         IO.Read (Handle, Data, Last);
         IO.Close (Handle);
         Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
         declare
            Info : constant Videolib.Metadata.Media_Info := Readers.Inspect (R);
         begin
            for B of Info.Tracks.Constant_Reference (1).Codec_Private loop
               Headers.U8 (Natural (B));
            end loop;
         end;
         while S = Ok loop
            Readers.Next_Packet (R, P, S);
            if S = Ok then
               declare
                  B : Videolib_Fixtures.Builder;
               begin
                  B.Bytes (Videolib.Packets.Payload (P));
                  Result.Append (Picture'(Data => B.Data, Shown => Natural (Tick'Max (0, P.Info.PTS.Value)),
                                          Key => P.Info.Keyframe));
               end;
            end if;
         end loop;
         Check_Status (S, End_Of_Stream, File & ": read to the end");
      end;
      Readers.Close (R);
      return Result;
   end Coded_Pictures;

   function Coded_Pictures (File : String) return Picture_Vectors.Vector is
      Ignored : Videolib_Fixtures.Builder;
   begin
      return Coded_Pictures ("coded/" & File, Ignored);
   end Coded_Pictures;

   --  The pictures of a file as they are.
   function Read_File (File : String) return Outcome is
      R      : Readers.Reader;
      Result : Outcome;
   begin
      Readers.Open_File (R, "fixtures/" & File, Readers.Default_Options, Defaults, Result.Opened);
      Check_Status (Result.Opened, Ok, File & ": open");
      Result.Status := Result.Opened;
      if Result.Opened = Ok then
         Drain (R, Result);
      end if;
      Readers.Close (R);
      return Result;
   end Read_File;

   --  Nanoseconds of a picture.
   Unit_Time : constant := 1_000_000_000 / Rate;

   --  Whether the pictures come in order, each at its time. Those before the first that is shown have times below 0.
   function Timely (Item : Seen_Vectors.Vector; First : Natural := 0) return Boolean is
     (for all K in 1 .. Item.Last_Index => Item (K).Time = Tick (K - 1 - First) * Unit_Time);

   procedure Check_Sound (Item : Settings; Got : Outcome; Count : Natural; Label : String) is
   begin
      Check (Got.Orderly and then Got.Sound.To_Array = Sound_Data (Item.Sound, 0, Count),
             Label & ": sound," & Got.Sound.Length'Image & " bytes");
   end Check_Sound;

   ------------------------------------------------------------------------------------------------------------

   function Image (Item : Settings) return String is
     ("MXF " & Item.Form'Image & " " & Item.Cut'Image & " " & Item.Sound'Image & " index " & Item.Index'Image
      & (if Item.Sized then " sized" else "") & " parts" & Item.Parts'Image & (if Item.Late then " late" else "")
      & (if Item.Listed then "" else " unlisted") & (if Item.Footer_Told then "" else " footer untold")
      & (if Item.Uncounted then " uncounted" else "") & (if Item.Filled then " filled" else "")
      & (if Item.Described then " described" else "") & (if Item.Two_Fields then " fields" else "")
      & (if Item.First > 0 then " from" & Item.First'Image else "")
      & (if Item.Run_In > 0 then " run-in" & Item.Run_In'Image else ""));

   --  Uncompressed pictures in every division, and from sources that cannot go back.
   procedure Divisions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (Item : Settings; Forward : Boolean := False) is
         Data : constant Byte_Array := Build (Item, Plain (Item));

         procedure Compare (Got : Outcome; Label : String) is
         begin
            Check_Status (Got.Opened, Ok, Label & ": open");
            if Got.Opened /= Ok then
               return;
            end if;
            Check_Status (Got.Status, Ok, Label & ": read");
            Check (Got.Live = 0, Label & ": memory left");
            Check (Natural (Got.Pictures.Length) = Many and then Timely (Got.Pictures, Item.First),
                   Label & ": times of" & Got.Pictures.Length'Image & " pictures");
            for K in 1 .. Got.Pictures.Last_Index loop
               Check (Got.Pictures (K).Digest = Plain_Digest (Item, K - 1), Label & ": picture" & K'Image);
            end loop;
            Check_Sound (Item, Got, Many, Label);
         end Compare;

         Got : constant Outcome := Read (Data);
      begin
         Compare (Got, Image (Item));
         if Got.Opened = Ok and then Natural (Got.Pictures.Length) = Many then
            Check (Got.Info.Duration.Known
                   and then Got.Info.Duration.Value = Tick (Many - Item.First) * Unit_Time,
                   Image (Item) & ": duration" & Got.Info.Duration.Value'Image);
            Check_Seeks (Data, Got.Pictures, Image (Item));
         end if;
         if Forward then
            Compare (Read_Forward (Data), Image (Item) & " forwards");
         end if;
      end Check_File;
   begin
      --  A piece for every picture.
      for Index in Index_Place loop
         for Parts in 1 .. 3 loop
            Check_File ((Index => Index, Parts => Parts, Sound => Linear, others => <>), Forward => Parts = 1);
         end loop;
      end loop;
      Check_File ((Index => At_End, Sized => True, others => <>));
      Check_File ((Index => At_End, Segment => 4, Parts => 2, others => <>));
      Check_File ((Index => At_Start, Filled => True, Described => True, Sound => Linear_24, others => <>),
                  Forward => True);
      --  One piece for all.
      Check_File ((Cut => Whole, others => <>));
      Check_File ((Cut => Whole, Sound => Linear, others => <>));
      Check_File ((Cut => Whole, Sound => A_Law, Index => At_End, others => <>));
      Check_File ((Cut => Whole, Index => At_End, Sized => True, others => <>));
      --  The other formats, and fields.
      Check_File ((Form => Pairs, Sound => A_Law, others => <>));
      Check_File ((Form => Pairs, Two_Fields => True, others => <>), Forward => True);
      Check_File ((Form => Pairs, Cut => Whole, Two_Fields => True, others => <>));
      Check_File ((Form => Letters, others => <>));
      Check_File ((Form => Letters, Cut => Whole, Two_Fields => True, others => <>));
      --  Partitions that are hard to find, metadata that come late, and bytes before the start.
      Check_File ((Parts => 3, Listed => False, Index => In_Parts, others => <>));
      Check_File ((Parts => 3, Listed => False, Footer_Told => False, Index => At_End, others => <>));
      Check_File ((Late => True, others => <>));
      Check_File ((Late => True, Listed => False, Index => At_End, Sound => Linear, others => <>));
      Check_File ((Uncounted => True, Late => True, others => <>));
      Check_File ((Uncounted => True, Index => At_Start, others => <>));
      Check_File ((Run_In => 1, others => <>));
      Check_File ((Run_In => 1_000, Parts => 2, Index => At_End, Sound => Linear, others => <>));
      --  Not from the first picture.
      Check_File ((First => 3, Sound => Linear, Index => At_End, others => <>), Forward => True);
      Check_File ((First => 5, Cut => Whole, Sound => Linear, others => <>));
   end Divisions;

   --  Pictures that need others, in every division: the pictures, times and seeks of the file they are from.
   procedure Predicted (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : constant Picture_Vectors.Vector := Coded_Pictures ("mxf_mpeg2.mxf");
      Want     : Outcome;

      procedure Check_File (Item : Settings; Forward : Boolean := False) is
         Data : constant Byte_Array := Build (Item, Pictures);
         Got  : constant Outcome := Read (Data);
      begin
         Check (Got.Opened = Ok and then Got.Status = Ok, Image (Item) & ": " & Got.Opened'Image & Got.Status'Image);
         if Want.Pictures.Is_Empty then
            Want := Got;
            Check (Natural (Want.Pictures.Length) = Many and then Timely (Want.Pictures),
                   "the pictures to compare with");
         end if;
         Check (Got.Pictures = Want.Pictures, Image (Item) & ": pictures and times," & Got.Pictures.Length'Image);
         Check_Sound (Item, Got, Many, Image (Item));
         if Got.Pictures = Want.Pictures then
            Check_Seeks (Data, Want.Pictures, Image (Item));
         end if;
         if Forward then
            Check (Read_Forward (Data).Pictures = Want.Pictures, Image (Item) & " forwards");
         end if;
      end Check_File;

      Base : constant Settings := (Form => MPEG, Width => 128, Height => 96, others => <>);
   begin
      for Index in Index_Place loop
         Check_File ((Base with delta Index => Index), Forward => True);
         Check_File ((Base with delta Index => Index, Sound => Linear, Parts => 2));
         Check_File ((Base with delta Index => Index, Cut => Whole));
         Check_File ((Base with delta Index => Index, Cut => Whole, Sound => Linear));
      end loop;
      Check_File ((Base with delta Cut => Anywhere), Forward => True);
      Check_File ((Base with delta Form => Camera, Sound => Words, Index => At_End));
      Check_File ((Base with delta Late => True, Run_In => 77, Index => At_End, Segment => 5));
   end Predicted;

   --  ProRes, whose pictures have many sizes: one piece for all needs an index.
   procedure Compressed (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : constant Picture_Vectors.Vector := Coded_Pictures ("prores_proxy.mov");
      Base     : constant Settings := (Form => Apple, Width => 144, Height => 96, others => <>);
      Listed   : Picture_Vectors.Vector;
      Want     : Outcome;
      Got      : Outcome;
   begin
      for K in 0 .. Pictures.Last_Index loop
         Listed.Append (Picture'(Data => Pictures (K).Data, Shown => K, Key => True));
      end loop;
      Want := Read (Build (Base, Listed));
      Check (Want.Status = Ok and then Natural (Want.Pictures.Length) = 4 and then Timely (Want.Pictures),
             "ProRes in pieces");
      Got := Read (Build ((Base with delta Cut => Whole, Index => At_End), Listed));
      Check (Got.Status = Ok and then Got.Pictures = Want.Pictures, "ProRes in one piece with an index");
      Check_Seeks (Build ((Base with delta Cut => Whole, Index => At_End), Listed), Want.Pictures, "ProRes, one piece");
      Got := Read (Build ((Base with delta Cut => Whole), Listed));
      Check (Got.Opened = Unsupported_Feature and then Noted (Got, Videolib.Diagnostics.Mxf_Bad_Index),
             "ProRes in one piece without an index: " & Got.Opened'Image);
   end Compressed;

   --  MPEG-4 and VC-1, whose pictures are counted in the stream: the pictures of the file they are from.
   procedure Other_Codecs (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (File : String; Form : Picture_Form; Codec : Codec_Id) is
         Headers  : Videolib_Fixtures.Builder;
         Pictures : constant Picture_Vectors.Vector := Coded_Pictures (File, Headers);
         Want     : constant Outcome := Read_File (File);
      begin
         Check (Want.Status = Ok and then not Want.Pictures.Is_Empty, File & ": the original");
         for Cut in Cutting loop
            declare
               Item  : constant Settings := (Form => Form, Cut => Cut, Width => 16, Height => 16, others => <>);
               Data  : constant Byte_Array := Build (Item, Pictures, Headers.To_Array);
               Got   : constant Outcome := Read (Data);
               Label : constant String := File & " in " & Image (Item);
            begin
               Check (Got.Opened = Ok and then Got.Status = Ok, Label & ": " & Got.Opened'Image & Got.Status'Image);
               Check (Got.Info.Tracks (1).Codec = Codec, Label & ": codec");
               Check (Got.Pictures.Length = Want.Pictures.Length and then Timely (Got.Pictures),
                      Label & ": times of" & Got.Pictures.Length'Image);
               Check (Got.Pictures.Length = Want.Pictures.Length
                      and then (for all K in 1 .. Got.Pictures.Last_Index =>
                                  Got.Pictures (K).Digest = Want.Pictures (K).Digest),
                      Label & ": the same pictures");
               if Got.Pictures.Length = Want.Pictures.Length then
                  Check_Seeks (Data, Got.Pictures, Label);
               end if;
            end;
         end loop;
      end Check_File;
   begin
      Check_File ("coded/mpeg4_simple.avi", Visual, MPEG4_Part2);
      --  This one has its headers beside the stream.
      Check_File ("coded/mpeg4_weighted.mp4", Visual, MPEG4_Part2);
      if Build_Options.Patented then
         Check_File ("external/" & Videolib_Fixtures.External.Windows_Directory & "/SA00040.vc1", Windows, VC1);
         Check_File ("external/" & Videolib_Fixtures.External.Windows_Directory & "/SA10143.vc1", Windows, VC1);
      end if;
   end Other_Codecs;

   --  Files that are refused, and those that are played with a warning.
   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Diagnostics;

      procedure Check_Refused (Item : Settings; Want : Status_Code; Code : Diagnostic_Code; Label : String) is
         Got : constant Outcome := Read (Build (Item, Plain (Item)));
      begin
         Check_Status (Got.Opened, Want, Label);
         Check (Noted (Got, Code), Label & ": " & Code'Image);
      end Check_Refused;

      Base   : constant Settings := (others => <>);
      Small  : Videolib.Limits.Limit_Set := Defaults;
      Edited : constant Outcome := Read (Build ((Base with delta Edited => True), Plain (Base)));
      Got    : Outcome;
   begin
      Check_Refused ((Base with delta Locked => True), Protected_Content, Mxf_Protected, "encrypted");
      Check_Refused ((Base with delta Elsewhere => True), Unsupported_Feature, Mxf_External_Essence,
                     "pictures in other files");
      Got := Read (Build ((Base with delta Form => Unknown), Plain (Base)));
      Check_Status (Got.Opened, Unsupported_Codec, "an unknown coding");
      Check (Edited.Status = Ok and then Natural (Edited.Pictures.Length) = Many
             and then Noted (Edited, Mxf_Edits_Ignored), "a track in two parts is played as stored");
      --  Limits.
      Small.Max_Metadata_Bytes := 500;
      Check_Status (Read (Build (Base, Plain (Base)), Small).Opened, Over_Limit, "metadata beyond the limit");
      Small := Defaults;
      Small.Max_Packet_Bytes := 300;
      Got := Read (Build (Base, Plain (Base)), Small);
      Check (Over_Limit in Got.Opened | Got.Status and then Noted (Got, Packet_Limit), "a picture beyond the limit");
      Small := Defaults;
      Small.Max_Index_Entries := 4;
      Got := Read (Build ((Base with delta Index => At_End), Plain (Base)), Small);
      Check (Got.Status = Ok and then Natural (Got.Pictures.Length) = Many and then Noted (Got, Metadata_Limit),
             "an index beyond the limit is left out");
   end Refusals;

   --  A file that ends early gives the pictures it has; one with a damaged piece goes on in the next partition.
   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Diagnostics;
      Item  : constant Settings := (Parts => 3, Index => In_Parts, others => <>);
      Data  : constant Byte_Array := Build (Item, Plain (Item));
      Got   : Outcome;
      Cut   : Byte_Offset;
      Hit   : Byte_Array := Data;
      Count : Natural;
      Seeds : Natural := 12_345;
      --  A piece is a key and length of 20 bytes and 384 bytes of samples.
      Place : Byte_Offset := 0;

      function Next (Bound : Positive) return Natural is
      begin
         Seeds := (Seeds * 1_103 + 12_345) mod 1_000_003;
         return Seeds mod Bound;
      end Next;
   begin
      for Tenths in 5 .. 9 loop
         Cut := Data'Length * Byte_Offset (Tenths) / 10;
         Got := Read (Data (1 .. Cut));
         Count := Natural (Got.Pictures.Length);
         Check (Got.Opened = Ok and then Got.Status = Ok and then Timely (Got.Pictures) and then Count < Many
                and then (for all K in 1 .. Count => Got.Pictures (K).Digest = Plain_Digest (Item, K - 1)),
                "cut at" & Tenths'Image & " tenths:" & Count'Image & Got.Opened'Image & Got.Status'Image);
         Check (Count >= Tenths - 4, "cut at" & Tenths'Image & " tenths gives what is there:" & Count'Image);
      end loop;
      --  The key of the second picture.
      for K in Data'First .. Data'Last - 16 loop
         if Data (K .. K + 15) = [6, 16#0E#, 16#2B#, 16#34#, 1, 2, 1, 1, 16#0D#, 1, 3, 1, 16#15#, 1, 2, 1] then
            Place := K + 404;
            exit;
         end if;
      end loop;
      --  With its length still there it is passed over.
      Hit (Place .. Place + 3) := [0, 0, 0, 0];
      Got := Read (Hit);
      Check (Got.Status = Ok and then Natural (Got.Pictures.Length) = Many - 1,
             "a wrong key:" & Got.Pictures.Length'Image & " pictures " & Got.Status'Image);
      Hit (Place .. Place + 19) := [others => 0];
      Got := Read (Hit);
      Check (Got.Opened = Ok and then Got.Status = Ok and then Natural (Got.Pictures.Length) in 9 .. Many - 1
             and then Noted (Got, Mxf_Bad_Element),
             "a lost key:" & Got.Pictures.Length'Image & " pictures " & Got.Status'Image);
      --  Bytes changed anywhere: no exception, no endless reading, no memory left.
      for Round in 1 .. 400 loop
         declare
            Item_2 : constant Settings :=
              (case Round mod 5 is
                  when 0 => (Parts => 2, Index => At_End, Sound => Linear, others => <>),
                  when 1 => (Cut => Whole, Index => At_End, Sound => Linear, others => <>),
                  when 2 => (Late => True, Listed => False, Index => At_Start, others => <>),
                  when 3 => (Form => Pairs, Two_Fields => True, Described => True, Filled => True, others => <>),
                  when others => (Form => Letters, Run_In => 20, Index => In_Parts, Parts => 3, others => <>));
            Bad    : Byte_Array := Build (Item_2, Plain (Item_2, 5));
         begin
            for Change in 1 .. 1 + Round mod 6 loop
               Bad (Bad'First + Byte_Offset (Next (if Round mod 2 = 0 then 3_500 else Bad'Length))) :=
                 Byte (if Change mod 3 = 0 then 255 else Next (256));
            end loop;
            Got := Read (Bad);
            Check (Got.Live = 0 and then Natural (Got.Pictures.Length) <= 40,
                   "damaged file" & Round'Image & ":" & Got.Pictures.Length'Image & Got.Status'Image);
            if Round mod 4 = 0 then
               Check (Read_Forward (Bad).Live = 0, "damaged file" & Round'Image & " forwards");
            end if;
         end;
      end loop;
   end Damage;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Divisions'Access, "M30-02 MXF: every division of a file, sound, times and seeks");
      Register_Routine (T, Predicted'Access, "M30-02 MXF: pictures that need others, with every kind of index");
      if Build_Options.Patented then
         Register_Routine (T, Compressed'Access, "M30-02 MXF: pictures of many sizes in one piece");
      end if;
      Register_Routine (T, Other_Codecs'Access, "M30-02 MXF: MPEG-4 and VC-1 pictures");
      Register_Routine (T, Refusals'Access, "M30-03 MXF: what is refused, and limits");
      Register_Routine (T, Damage'Access, "M30-03 MXF: truncated and damaged files");
   end Register_Tests;

end Videolib.Testing.Test_MXF;

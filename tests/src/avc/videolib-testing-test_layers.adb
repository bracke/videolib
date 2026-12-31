with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams;
with GNAT.MD5;
with Interfaces;
with Videolib.Copying;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Layers;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures.Layers;
with Videolib_Fixtures.MPEG;

package body Videolib.Testing.Test_Layers is

   use Videolib.Testing.Support;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Videolib.Decoders.Decoder_State;
   use type Videolib.Layers.View_Choice;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Packets renames Videolib.Packets;
   package Seeking renames Videolib.Seeking;
   package Corpus renames Videolib_Fixtures.Layers;

   overriding function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("M39 H.264 with several views and layers"));

   External : constant String := "fixtures/external";
   Folder   : constant String := External & "/" & Corpus.Directory;
   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Every    : constant Videolib.Layers.Layer_Choice :=
     (Views => Videolib.Layers.All_Views, others => <>);

   --  Two views, interlaced; eight views; three views, 290 pictures; three views, 60 pictures with several key ones.
   Two    : constant String := "MVDIL-2_r1.bit";
   Eight  : constant String := "MVCNV-2.264";
   Longer : constant String := "MVCNV1.264";
   Three  : constant String := "MVDIV-2_r1.bin";

   --  Fail unless the pinned corpus is present; True when the caller may use it.
   function Require_Corpus return Boolean is
      Bad : constant String := Corpus.Mismatches (External);
   begin
      Check (Bad = "", "conformance corpus of layers (run fetch_vectors): " & Bad);
      return Bad = "";
   end Require_Corpus;

   --  A decoded frame.
   type Picture is record
      View   : Natural;
      Id     : Natural;
      Count  : Positive;
      Time   : Tick;
      Digest : String (1 .. 32);
   end record;
   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Picture);
   package Data_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array);

   type Context_List is array (0 .. 15) of GNAT.MD5.Context;

   type Outcome is record
      Status : Status_Code := Ok;
      List   : Picture_Vectors.Vector;
      Sums   : Context_List := [others => GNAT.MD5.Initial_Context];
      Live   : Byte_Count := 0;
      Peak   : Byte_Count := 0;
   end record;

   --  Whether two runs gave the same pictures of a view.
   function Same_View (Left, Right : Outcome; View : Natural) return Boolean is
      Mine : constant String := GNAT.MD5.Digest (Left.Sums (View));
   begin
      return Mine = GNAT.MD5.Digest (Right.Sums (View));
   end Same_View;

   procedure Add_To (Sum : in out GNAT.MD5.Context; Digest : out String; F : Frames.Frame) is
      Own : GNAT.MD5.Context := GNAT.MD5.Initial_Context;

      procedure Add_Plane (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Row in 0 .. Layout.Height - 1 loop
            declare
               From : constant Byte_Offset := Data'First + Byte_Offset (Byte_Count (Row) * Layout.Stride);
               Line : Byte_Array renames Data (From .. From + Byte_Offset (Layout.Row_Bytes) - 1);
            begin
               GNAT.MD5.Update (Sum, Line);
               GNAT.MD5.Update (Own, Line);
            end;
         end loop;
      end Add_Plane;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      Digest := GNAT.MD5.Digest (Own);
   end Add_To;

   function Nanoseconds (F : Frames.Frame) return Tick is
      Time : constant Videolib.Timestamps.Timestamp := Seeking.Frame_Time (F);
   begin
      return (if Time.Known then Time.Value else Tick'First);
   end Nanoseconds;

   function Picture_Of (F : Frames.Frame) return Picture is
      Info   : constant Frames.Frame_Info := Frames.Info (F);
      Unused : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
   begin
      return Result : Picture := (Info.View, Info.View_Id, Info.View_Count, Nanoseconds (F), [others => ' ']) do
         Add_To (Unused, Result.Digest, F);
      end return;
   end Picture_Of;

   procedure Take (D : in out Decoders.Decoder; R : in out Outcome) is
      F : Frames.Frame;
      S : Status_Code;
      P : Picture;
   begin
      loop
         Decoders.Receive (D, F, S);
         exit when S /= Ok;
         P := (Frames.Info (F).View, Frames.Info (F).View_Id, Frames.Info (F).View_Count, Nanoseconds (F),
               [others => ' ']);
         Add_To (R.Sums (P.View), P.Digest, F);
         R.List.Append (P);
      end loop;
   end Take;

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

   --  Decode what an open reader has.
   function Decode
     (R : in out Readers.Reader; Layers : Videolib.Layers.Layer_Choice; Workers : Positive := 1;
      Bounds : Videolib.Limits.Limit_Set := Defaults) return Outcome
   is
      D      : Decoders.Decoder;
      P      : Packets.Packet;
      Result : Outcome;
   begin
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Bounds, Result.Status, Workers => Workers,
                          Layers => Layers);
      while Result.Status = Ok loop
         Readers.Next_Packet (R, P, Result.Status);
         if Result.Status = Ok then
            Decoders.Submit (D, P, Result.Status);
            Take (D, Result);
         end if;
      end loop;
      if Result.Status = End_Of_Stream then
         Decoders.Drain (D, Result.Status);
         Take (D, Result);
      end if;
      Decoders.Close (D);
      Decoders.Accounting (D, Result.Live, Result.Peak);
      return Result;
   end Decode;

   function Decode_File
     (Path : String; Layers : Videolib.Layers.Layer_Choice := Every; Workers : Positive := 1) return Outcome
   is
      R      : Readers.Reader;
      Result : Outcome;
   begin
      Readers.Open_File (R, Path, Readers.Default_Options, Defaults, Result.Status);
      if Result.Status = Ok then
         Result := Decode (R, Layers, Workers);
      end if;
      Readers.Close (R);
      return Result;
   end Decode_File;

   --  Each time has the base view's frame, then the others in their order, Views of them.
   procedure Check_Pairs (R : Outcome; Views : Positive; Label : String) is
      Good : Boolean := R.List.Length mod Ada.Containers.Count_Type (Views) = 0;
   begin
      for I in 1 .. R.List.Last_Index loop
         declare
            P : constant Picture := R.List (I);
            B : constant Picture := R.List (I - (I - 1) mod Views);
         begin
            Good := Good and then P.View = (I - 1) mod Views and then P.Count = Views and then P.Time = B.Time;
         end;
      end loop;
      Check (Good, Label & ": views in their order, with one time");
   end Check_Pairs;

   ------------------------------------------------------------------------------------------------------------
   --  Conformance.

   Parts : constant := 6;

   procedure Check_Views (Part : Positive) is
      Streams : Natural := 0;
      Done    : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for File of Corpus.Files loop
         Streams := Streams + 1;
         if Streams mod Parts + 1 = Part then
            declare
               Label : String renames File.File.Name.all;
               R     : constant Outcome :=
                 Decode_File (Folder & "/" & Label, Workers => (if Streams / Parts mod 2 = 0 then 4 else 1));
               Views : Natural := 0;
            begin
               Check_Status (R.Status, Ok, Label);
               Check (R.Live = 0, Label & ": memory left");
               for E of Corpus.Outputs loop
                  if E.Name.all = Label then
                     Views := Views + 1;
                     Check (GNAT.MD5.Digest (R.Sums (E.View)) = E.Digest, Label & ": pictures of view" & E.View'Image);
                     Check (E.View < R.List.Last_Index and then R.List (E.View + 1).Id = E.Id,
                            Label & ": view_id of view" & E.View'Image);
                     Check ((for some P of R.List => P.View = E.View)
                            and then R.List.Length mod Ada.Containers.Count_Type (E.Frames) = 0,
                            Label & ": number of frames");
                  end if;
               end loop;
               Check (Views > 0, Label & ": listed");
               Check_Pairs (R, Positive'Max (Views, 1), Label);
               Done := Done + 1;
            end;
         end if;
      end loop;
      Check (Streams = 35 and then Done >= Streams / Parts, "streams in this part");
   end Check_Views;

   generic
      Part : Positive;
   procedure Views_Part (T : in out AUnit.Test_Cases.Test_Case'Class);

   procedure Views_Part (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Views (Part);
   end Views_Part;

   procedure Views_1 is new Views_Part (1);
   procedure Views_2 is new Views_Part (2);
   procedure Views_3 is new Views_Part (3);
   procedure Views_4 is new Views_Part (4);
   procedure Views_5 is new Views_Part (5);
   procedure Views_6 is new Views_Part (6);

   function Digest_Of (Name : String; View : Natural) return String is
   begin
      for E of Corpus.Outputs loop
         if E.Name.all = Name and then E.View = View then
            return E.Digest;
         end if;
      end loop;
      return "";
   end Digest_Of;

   --  Decoders, playback and frame counts see one picture for each time unless they ask for more.
   procedure Base_Only (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Views : constant array (1 .. 2) of Positive := [2, 8];
   begin
      if not Require_Corpus then
         return;
      end if;
      for K in Views'Range loop
         declare
            Label : constant String := (if K = 1 then Two else Eight);
            Base  : constant Outcome := Decode_File (Folder & "/" & Label, (others => <>));
            Whole : constant Outcome := Decode_File (Folder & "/" & Label);
            P     : Videolib.Playback.Session;
            S     : Status_Code;
         begin
            Check_Status (Base.Status, Ok, Label);
            Check (GNAT.MD5.Digest (Base.Sums (0)) = Digest_Of (Label, 0), Label & ": the base view");
            Check_Pairs (Base, 1, Label);
            Check (Whole.List.Length = Base.List.Length * Ada.Containers.Count_Type (Views (K)), Label & ": all views");
            Videolib.Playback.Open_File (P, Folder & "/" & Label, S);
            Check_Status (S, Ok, Label & ": playback");
            Videolib.Playback.Close (P);
         end;
      end loop;
   end Base_Only;

   ------------------------------------------------------------------------------------------------------------
   --  Files.

   --  The NAL units of a byte stream, without start codes and trailing zero bytes.
   function Units_Of (Data : Byte_Array) return Data_Vectors.Vector is
      Result : Data_Vectors.Vector;
      First  : Byte_Offset := 0;
      P      : Byte_Offset := Data'First;

      procedure Take_Unit (Last : Byte_Offset) is
         Stop : Byte_Offset := Last;
      begin
         while Stop >= First and then Data (Stop) = 0 loop
            Stop := Stop - 1;
         end loop;
         if First > 0 and then Stop >= First then
            Result.Append (Data (First .. Stop));
         end if;
      end Take_Unit;
   begin
      while P + 2 <= Data'Last loop
         if Data (P) = 0 and then Data (P + 1) = 0 and then Data (P + 2) = 1 then
            if First > 0 then
               Take_Unit (P - 1);
            end if;
            First := P + 3;
            P := P + 3;
         else
            P := P + 1;
         end if;
      end loop;
      if First > 0 then
         Take_Unit (Data'Last);
      end if;
      return Result;
   end Units_Of;

   function Kind_Of (Unit : Byte_Array) return Natural is (Natural (Unit (Unit'First)) mod 32);

   --  The access units of a corpus file.
   function Access_Units (Name : String) return Data_Vectors.Vector is
      R      : Readers.Reader;
      P      : Packets.Packet;
      S      : Status_Code;
      Result : Data_Vectors.Vector;
   begin
      Readers.Open_File (R, Folder & "/" & Name, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Name);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Result.Append (Packets.Payload (P));
      end loop;
      Check_Status (S, End_Of_Stream, Name & ": read");
      Readers.Close (R);
      return Result;
   end Access_Units;

   --  A transport stream with the other views in a stream of their own, as on 3D discs. Every Lost-th unit of theirs
   --  is missing.
   function Apart (Units : Data_Vectors.Vector; Lost : Natural := 0) return Byte_Array is
      package Muxer renames Videolib_Fixtures.MPEG;
      List : Muxer.Unit_Vectors.Vector;
   begin
      for I in 1 .. Units.Last_Index loop
         declare
            Time  : constant Muxer.Ticks := 90_000 + 3_600 * Muxer.Ticks (I);
            Mine  : Muxer.Unit := (Source => 1, PTS => Time, others => <>);
            Other : Muxer.Unit := (Source => 2, PTS => Time, others => <>);

            procedure Add (Target : in out Muxer.Unit; Data : Byte_Array) is
            begin
               for B of Byte_Array'([0, 0, 0, 1] & Data) loop
                  Target.Data.Append (B);
               end loop;
            end Add;
         begin
            Add (Mine, [9, 16#F0#]);
            for U of Units_Of (Units (I)) loop
               if Kind_Of (U) in 8 | 15 | 20 then
                  Add (Other, U);
               end if;
               if Kind_Of (U) not in 9 | 15 | 20 then
                  Add (Mine, U);
               end if;
            end loop;
            List.Append (Mine);
            if Lost = 0 or else I mod Lost /= 0 then
               List.Append (Other);
            end if;
         end;
      end loop;
      return Muxer.Transport ([(PID => 16#100#, Kind => 16#1B#, others => <>),
                               (PID => 16#101#, Kind => 16#20#, Stream_Id => 16#E1#, others => <>)], List);
   end Apart;

   function Extension (Container : Container_Kind) return String is
     (case Container is when MP4 => "mp4", when QuickTime => "mov", when Matroska => "mkv", when others => "ts");

   type Container_List is array (Positive range <>) of Container_Kind;

   procedure Check_Pictures (Got, Want : Outcome; Label : String) is
   begin
      Check_Status (Got.Status, Ok, Label);
      Check (Got.List.Length = Want.List.Length
             and then (for all I in 1 .. Got.List.Last_Index =>
                         Got.List (I).View = Want.List (I).View and then Got.List (I).Count = Want.List (I).Count
                         and then Got.List (I).Digest = Want.List (I).Digest),
             Label & ": the same pictures of every view," & Got.List.Length'Image & " of" & Want.List.Length'Image);
      Check ((for all I in 2 .. Got.List.Last_Index =>
                (if Got.List (I).View = 0 then Got.List (I).Time > Got.List (I - 1).Time
                 else Got.List (I).Time = Got.List (I - 1).Time)),
             Label & ": times rise, and views share them");
   end Check_Pictures;

   --  A copy of a corpus file in another container.
   function Copy_Of (Name : String; Container : Container_Kind) return String is
      Path   : constant String :=
        Scratch_Path ("m39_" & Ada.Directories.Base_Name (Name) & "." & Extension (Container));
      Report : Videolib.Copying.Copy_Report;
      S      : Status_Code;
   begin
      Videolib.Copying.Copy_File (Folder & "/" & Name, Path, Report, S, Replace => True);
      Check_Status (S, Ok, Path & ": copied");
      return Path;
   end Copy_Of;

   function Holds (Data : Videolib.Tracks.Track_Info; Name : String) return Boolean is
      Place : Natural := 0;
   begin
      for B of Data.Codec_Private loop
         Place := (if B = Character'Pos (Name (Name'First + Place)) then Place + 1 else 0);
         exit when Place = Name'Length;
      end loop;
      return Place = Name'Length;
   end Holds;

   procedure Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if not Require_Corpus then
         return;
      end if;
      for K in 1 .. 2 loop
         declare
            Label : constant String := (if K = 1 then Two else Eight);
            Want  : constant Outcome := Decode_File (Folder & "/" & Label);
         begin
            for Container of Container_List'[MP4, QuickTime, Matroska, MPEG_TS] loop
               declare
                  Path : constant String := Copy_Of (Label, Container);
                  R    : Readers.Reader;
                  S    : Status_Code;
               begin
                  Check_Pictures (Decode_File (Path), Want, Path);
                  Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
                  Check (S = Ok and then Holds (Video_Track (R), "mvcC") = (Container /= MPEG_TS),
                         Path & ": the setup of the other views");
                  Readers.Close (R);
                  --  From there into another container and back.
                  declare
                     Report : Videolib.Copying.Copy_Report;
                     Next   : constant String := Scratch_Path ("m39_again." & Extension (Container));
                     Middle : constant String := Scratch_Path ("m39_middle.ts");
                  begin
                     Videolib.Copying.Copy_File (Path, Middle, Report, S, Replace => True);
                     Check_Status (S, Ok, Path & ": copied to a transport stream");
                     Videolib.Copying.Copy_File (Middle, Next, Report, S, Replace => True);
                     Check_Status (S, Ok, Path & ": copied back");
                     Check_Pictures (Decode_File (Next), Want, Path & " there and back");
                  end;
               end;
            end loop;
         end;
      end loop;

      --  The other views in a stream of their own.
      declare
         R     : Readers.Reader;
         S     : Status_Code;
         Data  : constant Byte_Array := Apart (Access_Units (Longer));
         Want  : constant Outcome := Decode_File (Folder & "/" & Longer, Workers => 4);
      begin
         Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "two streams");
         declare
            Got : constant Outcome := Decode (R, Every, Workers => 4);
         begin
            Check_Status (Got.Status, Ok, "two streams");
            Check_Pairs (Got, 3, "two streams");
            for V in 0 .. 2 loop
               Check (Same_View (Got, Want, V),
                      "two streams: view" & V'Image);
            end loop;
         end;
         Readers.Close (R);
      end;
   end Files;

   ------------------------------------------------------------------------------------------------------------
   --  Scalable video (M39-02).

   --  An interlaced lower layer; a layer that is a part of the picture; quality layers; two sizes with one key
   --  picture.
   Fields : constant String := "SVCHST-4-L1.264";
   Scales : constant String := "SVCBST-19-L1.264";
   Levels : constant String := "SVCBMST-3-L2.264";
   Keys   : constant String := "SVCBST-1-L1.264";

   Scaled_Parts : constant := 12;

   procedure Check_Scales (Part : Positive) is
      Done : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for K in Corpus.Scaled'Range loop
         if K mod Scaled_Parts + 1 = Part then
            declare
               E     : Corpus.Scaled_Output renames Corpus.Scaled (K);
               Label : constant String :=
                 E.Name.all & " layer" & E.Dependency'Image & E.Quality'Image & E.Temporal'Image;
               R     : constant Outcome :=
                 Decode_File
                   (Folder & "/" & E.Name.all,
                    (Max_Dependency => E.Dependency, Max_Quality => E.Quality, Max_Temporal => E.Temporal,
                     others         => <>),
                    Workers => (if K / Scaled_Parts mod 2 = 0 then 4 else 1));
            begin
               Check_Status (R.Status, Ok, Label);
               Check (R.Live = 0, Label & ": memory left");
               Check (R.List.Last_Index = E.Frames, Label & ": pictures" & R.List.Last_Index'Image);
               Check (GNAT.MD5.Digest (R.Sums (0)) = E.Digest, Label & ": the ITU's pictures");
               Check_Pairs (R, 1, Label);
               Done := Done + 1;
            end;
         end if;
      end loop;
      Check (Corpus.Scaled'Length = 185 and then Done >= 185 / Scaled_Parts, "layers in this part");
   end Check_Scales;

   generic
      Part : Positive;
   procedure Scales_Part (T : in out AUnit.Test_Cases.Test_Case'Class);

   procedure Scales_Part (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Scales (Part);
   end Scales_Part;

   procedure Scales_1 is new Scales_Part (1);
   procedure Scales_2 is new Scales_Part (2);
   procedure Scales_3 is new Scales_Part (3);
   procedure Scales_4 is new Scales_Part (4);
   procedure Scales_5 is new Scales_Part (5);
   procedure Scales_6 is new Scales_Part (6);
   procedure Scales_7 is new Scales_Part (7);
   procedure Scales_8 is new Scales_Part (8);
   procedure Scales_9 is new Scales_Part (9);
   procedure Scales_10 is new Scales_Part (10);
   procedure Scales_11 is new Scales_Part (11);
   procedure Scales_12 is new Scales_Part (12);

   --  Copies hold every layer, and the highest one comes unless a lower one is asked for.
   procedure Scaled_Copies (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Lowest : constant Videolib.Layers.Layer_Choice := (Max_Dependency => 0, Max_Quality => 0, others => <>);
      Report : Videolib.Copying.Copy_Report;
      S      : Status_Code;
   begin
      if not Require_Corpus then
         return;
      end if;
      for Name of Corpus.Name_List'[new String'(Fields), new String'(Scales), new String'(Levels), new String'(Keys)]
      loop
         declare
            Want : constant Outcome := Decode_File (Folder & "/" & Name.all, (others => <>), Workers => 4);
            Base : constant Outcome := Decode_File (Folder & "/" & Name.all, Lowest, Workers => 4);
         begin
            Check_Status (Want.Status, Ok, Name.all);
            Check (not Same_View (Want, Base, 0), Name.all & ": layers differ");
            for Container of Container_List'[MP4, QuickTime, Matroska, MPEG_TS] loop
               declare
                  Path   : constant String := Copy_Of (Name.all, Container);
                  Middle : constant String := Scratch_Path ("m39_scaled_middle.ts");
                  Next   : constant String := Scratch_Path ("m39_scaled_again." & Extension (Container));
                  R      : Readers.Reader;
               begin
                  Check_Pictures (Decode_File (Path, (others => <>)), Want, Path);
                  Check_Pictures (Decode_File (Path, Lowest), Base, Path & ", the lowest layer");
                  Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
                  Check (S = Ok and then Holds (Video_Track (R), "svcC") = (Container /= MPEG_TS),
                         Path & ": the setup of the layers");
                  Readers.Close (R);
                  Videolib.Copying.Copy_File (Path, Middle, Report, S, Replace => True);
                  Check_Status (S, Ok, Path & ": copied to a transport stream");
                  Videolib.Copying.Copy_File (Middle, Next, Report, S, Replace => True);
                  Check_Status (S, Ok, Path & ": copied back");
                  Check_Pictures (Decode_File (Next, (others => <>)), Want, Path & " there and back");
               end;
            end loop;
         end;
      end loop;
   end Scaled_Copies;

   procedure Check_Seeks (Name : String) is
      Path   : constant String := (if Require_Corpus then Copy_Of (Name, MP4) else "");
      Want   : Outcome;
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
   begin
      if Path = "" then
         return;
      end if;
      Want := Decode_File (Path, (others => <>), Workers => 4);
      Check_Status (Want.Status, Ok, Path);
      Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
      Decoders.Configure (D, Video_Track (R), MP4, Defaults, S, Workers => 4);
      Check_Status (S, Ok, "configure");
      for K in 0 .. 11 loop
         declare
            I     : constant Positive := 2 + (K * 97) mod (Want.List.Last_Index - 4);
            Label : constant String := "picture" & I'Image;
         begin
            Seeking.Seek_Frame (N, R, D, Want.List (I).Time, Readers.Exact_At_Or_After, F, Result, S);
            Check_Status (S, Ok, Label);
            Check (Picture_Of (F) = Want.List (I), Label);
            for Step in 1 .. 3 loop
               Seeking.Step_Forward (N, R, D, F, S);
               Check (S = Ok and then Picture_Of (F) = Want.List (I + Step), Label & " and" & Step'Image);
            end loop;
            Seeking.Seek_Frame (N, R, D, Want.List (I).Time, Readers.Exact_At_Or_After, F, Result, S);
            Seeking.Step_Backward (N, R, D, F, S);
            Check (S = Ok and then Picture_Of (F) = Want.List (I - 1), Label & ", back");
         end;
      end loop;
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Seeks;

   procedure Scaled_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Seeks ("SVCBMT-11-L1.264");
      Check_Seeks ("SVCHIS-1-L2.264");
      Check_Seeks (Keys);
   end Scaled_Seeks;

   ------------------------------------------------------------------------------------------------------------
   --  Seeks, missing views, damage and limits (M39-03).

   procedure Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Views  : constant := 3;
      Path   : constant String := (if Require_Corpus then Copy_Of (Three, MP4) else "");
      Want   : Outcome;
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;

      --  Frame F is view V of time I, and the forward steps give the views and pictures after it.
      procedure Check_From (I : Positive; Steps : Positive; Label : String) is
         First : constant Positive := 1 + (I - 1) * Views;
      begin
         for Step in 0 .. Steps loop
            exit when First + Step > Want.List.Last_Index;
            if Step > 0 then
               Seeking.Step_Forward (N, R, D, F, S);
               Check_Status (S, Ok, Label & ": step" & Step'Image);
               exit when S /= Ok;
            end if;
            Check (Picture_Of (F) = Want.List (First + Step), Label & ": view and picture after" & Step'Image);
         end loop;
      end Check_From;
   begin
      if Path = "" then
         return;
      end if;
      Want := Decode_File (Path, Workers => 4);
      Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
      Decoders.Configure (D, Video_Track (R), MP4, Defaults, S, Workers => 4, Layers => Every);
      Check_Status (S, Ok, "configure");
      for K in 0 .. 11 loop
         declare
            I      : constant Positive := 1 + (K * 97) mod (Want.List.Last_Index / Views - 1);
            Here   : constant Tick := Want.List (1 + (I - 1) * Views).Time;
            After  : constant Tick := Want.List (1 + I * Views).Time;
            Label  : constant String := "time" & I'Image;
         begin
            Seeking.Seek_Frame (N, R, D, Here, Readers.Exact_At_Or_After, F, Result, S);
            Check_Status (S, Ok, Label & ": exact");
            Check_From (I, 5, Label & ", exact");
            --  Nearer to this time than to the next: the next picture is decoded before that is known.
            Seeking.Seek_Frame (N, R, D, Here + (After - Here) / 4, Readers.Nearest_Frame, F, Result, S);
            Check_Status (S, Ok, Label & ": nearest");
            Check_From (I, 5, Label & ", nearest");
            Seeking.Seek_Frame (N, R, D, After, Readers.Exact_At_Or_After, F, Result, S);
            Seeking.Step_Backward (N, R, D, F, S);
            Check_Status (S, Ok, Label & ": back");
            Check_From (I, 5, Label & ", back");
         end;
      end loop;
      Seeking.Seek_Frame (N, R, D, Tick'Last / 4, Readers.Nearest_Frame, F, Result, S);
      Check_Status (S, Ok, "beyond the end");
      Check_From (Want.List.Last_Index / Views, 2, "beyond the end");
      Decoders.Close (D);
      Readers.Close (R);
   end Seeks;

   function AVC_Track return Videolib.Tracks.Track_Info is
      Result : Videolib.Tracks.Track_Info;
   begin
      Result.Kind := Videolib.Tracks.Video_Track;
      Result.Codec := AVC;
      Result.Support := Ok;
      return Result;
   end AVC_Track;

   function Decode_Units
     (Units  : Data_Vectors.Vector; Workers : Positive := 1; Bounds : Videolib.Limits.Limit_Set := Defaults;
      Layers : Videolib.Layers.Layer_Choice := Every) return Outcome
   is
      D : Decoders.Decoder;
      R : Outcome;
   begin
      Decoders.Configure (D, AVC_Track, MPEG_TS, Bounds, R.Status, Workers => Workers, Layers => Layers);
      for I in 1 .. Units.Last_Index loop
         exit when R.Status /= Ok;
         declare
            P : Packets.Packet;
         begin
            Packets.Create
              (P, (PTS => Videolib.Timestamps.At_Tick (Tick (I)), DTS => Videolib.Timestamps.At_Tick (Tick (I)),
                   Framing => Packets.Annex_B, others => <>), Units (I), 2 ** 30, R.Status);
            Check_Status (R.Status, Ok, "packet");
            Decoders.Submit (D, P, R.Status);
         end;
         Take (D, R);
      end loop;
      if R.Status = Ok then
         Decoders.Drain (D, R.Status);
         Take (D, R);
      else
         Check (Decoders.State (D) in Decoders.Failed | Decoders.Unconfigured, "a failed decode is reported");
      end if;
      Decoders.Close (D);
      Decoders.Accounting (D, R.Live, R.Peak);
      return R;
   end Decode_Units;

   --  A unit without its slices of the other views for which Drop holds.
   function Without
     (Data : Byte_Array; Drop : not null access function (Unit : Byte_Array) return Boolean) return Byte_Array
   is
      B : Videolib_Fixtures.Builder;
   begin
      for U of Units_Of (Data) loop
         if not Drop (U) then
            B.Bytes ([0, 0, 0, 1]);
            B.Bytes (U);
         end if;
      end loop;
      return Videolib_Fixtures.To_Array (B);
   end Without;

   procedure Missing (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function Is_Other (Unit : Byte_Array) return Boolean is (Kind_Of (Unit) = 20);
      function Is_Set (Unit : Byte_Array) return Boolean is (Kind_Of (Unit) = 15);

      Whole : Data_Vectors.Vector;
      Want  : Outcome;

      --  The base view is untouched whatever happens to the others.
      procedure Check_Base (Got : Outcome; Label : String) is
      begin
         Check_Status (Got.Status, Ok, Label);
         Check (Same_View (Got, Want, 0), Label & ": the base view");
         Check (Got.Live = 0, Label & ": memory left");
      end Check_Base;
   begin
      if not Require_Corpus then
         return;
      end if;
      Whole := Access_Units (Two);
      Want := Decode_Units (Whole);
      for Lost in 1 .. Whole.Last_Index loop
         declare
            Units : Data_Vectors.Vector := Whole;
         begin
            Units.Replace_Element (Lost, Without (Whole (Lost), Is_Other'Access));
            declare
               Got    : constant Outcome := Decode_Units (Units, Workers => 1 + Lost mod 2);
               Alone  : Natural := 0;
               Others_Came : Natural := 0;
            begin
               Check_Base (Got, "view lost at" & Lost'Image);
               for P of Got.List loop
                  Alone := Alone + Boolean'Pos (P.Count = 1);
                  Others_Came := Others_Came + Boolean'Pos (P.View = 1);
               end loop;
               Check (Alone >= 1 and then Alone + Others_Came = Natural (Want.List.Length) / 2,
                      "view lost at" & Lost'Image & ": alone" & Alone'Image & ", paired" & Others_Came'Image);
            end;
         end;
      end loop;
      --  No slices of the other view, and no description of it.
      for Kind in 1 .. 2 loop
         declare
            Units : Data_Vectors.Vector;
         begin
            for U of Whole loop
               Units.Append (Without (U, (if Kind = 1 then Is_Other'Access else Is_Set'Access)));
            end loop;
            declare
               Got : constant Outcome := Decode_Units (Units);
            begin
               Check_Base (Got, "never there" & Kind'Image);
               Check_Pairs (Got, 1, "never there" & Kind'Image);
            end;
         end;
      end loop;
      --  A stream of its own that loses units.
      declare
         R : Readers.Reader;
         S : Status_Code;
      begin
         Readers.Open_Memory (R, Apart (Access_Units (Longer), Lost => 50), Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "two streams with gaps");
         declare
            Got : constant Outcome := Decode (R, Every, Workers => 4);
         begin
            Check_Status (Got.Status, Ok, "two streams with gaps");
            Check (GNAT.MD5.Digest (Got.Sums (0)) = Digest_Of (Longer, 0), "two streams with gaps: the base view");
            Check ((for some P of Got.List => P.Count = 1) and then (for some P of Got.List => P.Count = 3),
                   "two streams with gaps: some pictures alone");
         end;
         Readers.Close (R);
      end;
   end Missing;

   --  A layer that is missing for a while, or always, leaves the lower ones whole.
   procedure Missing_Layers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Lowest : constant Videolib.Layers.Layer_Choice := (Max_Dependency => 0, Max_Quality => 0, others => <>);
      Whole  : Data_Vectors.Vector;
      Half   : Positive;
      Want   : Outcome;
      Base   : Outcome;

      function Is_Upper (Unit : Byte_Array) return Boolean is (Kind_Of (Unit) = 20);
      function Is_Set (Unit : Byte_Array) return Boolean is (Kind_Of (Unit) = 15);

      --  Whether a run has the pictures First .. Last of the whole one.
      function Has (Got : Outcome; First, Last : Natural) return Boolean is
        (for all K in First .. Last =>
           (for some P of Got.List => P.Time = Want.List (K).Time and then P.Digest = Want.List (K).Digest));
   begin
      if not Require_Corpus then
         return;
      end if;
      --  Twice, for a second key picture.
      Whole := Access_Units (Keys);
      Half := Whole.Last_Index;
      Whole.Append_Vector (Data_Vectors.Copy (Whole));
      Want := Decode_Units (Whole);
      Base := Decode_Units (Whole, Layers => Lowest);
      Check_Status (Want.Status, Ok, Keys);
      Check (Base.List.Length = Want.List.Length and then Base.Peak < Want.Peak, "the lowest layer needs less memory");
      for K in 1 .. 12 loop
         declare
            Lost  : constant Positive := 1 + (K * 37) mod Half;
            Units : Data_Vectors.Vector := Whole;
         begin
            Units.Replace_Element (Lost, Without (Whole (Lost), Is_Upper'Access));
            declare
               Got   : constant Outcome := Decode_Units (Units, Workers => 1 + K mod 2);
               Low   : constant Outcome := Decode_Units (Units, Layers => Lowest);
               Label : constant String := "layer lost at" & Lost'Image;
            begin
               Check_Status (Got.Status, Ok, Label);
               Check (Got.Live = 0 and then Low.Live = 0, Label & ": memory left");
               Check (Same_View (Low, Base, 0), Label & ": the lowest layer");
               --  What follows the loss may suffer, up to the next key picture.
               Check (Got.List.Length < Want.List.Length and then Has (Got, 1, Natural'Max (Lost - 17, 0))
                      and then Has (Got, Half + 1, 2 * Half), Label & ": pictures" & Got.List.Length'Image);
            end;
         end;
      end loop;
      for Kind in 1 .. 2 loop
         declare
            Units : Data_Vectors.Vector;
         begin
            for U of Whole loop
               Units.Append (Without (U, (if Kind = 1 then Is_Upper'Access else Is_Set'Access)));
            end loop;
            declare
               Got : constant Outcome := Decode_Units (Units);
            begin
               Check_Status (Got.Status, Ok, "never there" & Kind'Image);
               Check (Same_View (Got, Base, 0), "never there" & Kind'Image & ": the lowest layer");
            end;
         end;
      end loop;
   end Missing_Layers;

   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_64;
      use type Picture_Vectors.Vector;
      Random : Interfaces.Unsigned_64 := 16#9E37_79B9_7F4A_7C15#;
      Failed : Natural := 0;
      Runs   : Natural := 0;

      function Next (Bound : Positive) return Natural is
      begin
         Random := Random xor Interfaces.Shift_Left (Random, 13);
         Random := Random xor Interfaces.Shift_Right (Random, 7);
         Random := Random xor Interfaces.Shift_Left (Random, 17);
         return Natural (Interfaces.Shift_Right (Random, 16) mod Interfaces.Unsigned_64 (Bound));
      end Next;
   begin
      if not Require_Corpus then
         return;
      end if;
      for Seed in 1 .. 5 loop
         declare
            Name  : constant String :=
              (case Seed is when 1 => Two, when 2 => Eight, when 3 => Fields, when 4 => Scales, when others => Levels);
            Whole : constant Data_Vectors.Vector := Access_Units (Name);
         begin
            for Round in 1 .. 40 loop
               declare
                  Units : Data_Vectors.Vector;
               begin
                  for I in 1 .. Natural'Min (6, Whole.Last_Index) loop
                     Units.Append (Whole (I));
                  end loop;
                  for Change in 1 .. 1 + Round mod 3 loop
                     declare
                        I    : constant Positive := 1 + Next (Units.Last_Index);
                        Data : Byte_Array := Units (I);
                        --  Often in the first bytes, where the headers are.
                        At_B : constant Byte_Offset :=
                          Data'First + Byte_Offset (Next (if Round mod 2 = 0 then Data'Length
                                                          else Natural'Min (Data'Length, 80)));
                     begin
                        if Round mod 5 = 0 and then At_B > Data'First then
                           Units.Replace_Element (I, Data (Data'First .. At_B - 1));
                        else
                           Data (At_B) := Data (At_B) xor Byte (1 + Next (255));
                           Units.Replace_Element (I, Data);
                        end if;
                     end;
                  end loop;
                  declare
                     Serial   : constant Outcome := Decode_Units (Units);
                     Parallel : constant Outcome := Decode_Units (Units, Workers => 3);
                     Label    : constant String := Name & " round" & Round'Image;
                  begin
                     Runs := Runs + 1;
                     Failed := Failed + Boolean'Pos (Serial.Status /= Ok);
                     Check (Serial.Status in Ok | Malformed | Truncated | Over_Limit | Unsupported_Feature
                              | Unsupported_Profile, Label & ": bounded outcome " & Serial.Status'Image);
                     Check (Serial.Live = 0 and then Parallel.Live = 0, Label & ": memory left");
                     Check (Serial.Status = Parallel.Status and then Serial.List = Parallel.List,
                            Label & ": serial and parallel decoding agree");
                  end;
               end;
            end loop;
         end;
      end loop;
      Check (Failed > Runs / 8, "the damage was noticed" & Failed'Image & " times of" & Runs'Image);
   end Damage;

   procedure Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Units : Data_Vectors.Vector;
      One   : Outcome;

      procedure Check_Limited (Bounds : Videolib.Limits.Limit_Set; Label : String) is
         R : constant Outcome := Decode_Units (Units, Bounds => Bounds);
      begin
         Check_Status (R.Status, Over_Limit, Label);
         Check (R.Live = 0, Label & ": memory left");
      end Check_Limited;
   begin
      if not Require_Corpus then
         return;
      end if;
      Units := Access_Units (Eight);
      One := Decode_Units (Units);
      Check_Status (One.Status, Ok, "eight views");
      Check_Limited ((Defaults with delta Max_Session_Memory => One.Peak / 2), "memory for half of the views");
      Check_Limited ((Defaults with delta Max_Work_Units => 20_000), "work units");
      declare
         Base : constant Outcome := Decode_File (Folder & "/" & Eight, (others => <>));
      begin
         Check (Base.Peak < One.Peak, "the base view alone needs less memory");
      end;

      --  Layers.
      Units := Access_Units (Levels);
      One := Decode_Units (Units);
      Check_Status (One.Status, Ok, "three layers");
      for Part in 2 .. 8 loop
         Check_Limited ((Defaults with delta Max_Session_Memory => One.Peak * Byte_Count (Part) / 10),
                        "memory for layers," & Part'Image & " tenths");
      end loop;
      Check_Limited ((Defaults with delta Max_Work_Units => 5_000), "work units for layers");

      --  Reset in the middle, and cancellation.
      Units := Access_Units (Eight);
      One := Decode_Units (Units);
      declare
         Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
         D     : Decoders.Decoder;
         R     : Outcome;
         S     : Status_Code;

         function Packet_Of (I : Positive) return Packets.Packet is
         begin
            return P : Packets.Packet do
               Packets.Create (P, (PTS => Videolib.Timestamps.At_Tick (Tick (I)), Framing => Packets.Annex_B,
                                   others => <>), Units (I), 2 ** 30, S);
            end return;
         end Packet_Of;
      begin
         Decoders.Configure (D, AVC_Track, MPEG_TS, Defaults, S, Token, 2, Layers => Every);
         for I in 1 .. 3 loop
            Decoders.Submit (D, Packet_Of (I), S);
            Check_Status (S, Ok, "before the reset");
         end loop;
         Decoders.Reset (D, S);
         for I in 1 .. Units.Last_Index loop
            Decoders.Submit (D, Packet_Of (I), S);
            Check_Status (S, Ok, "after the reset");
            Take (D, R);
         end loop;
         Decoders.Drain (D, S);
         Take (D, R);
         Check (R.List.Length = One.List.Length
                and then (for all V in 0 .. 7 =>
                            Same_View (R, One, V)),
                "every view after a reset");
         Decoders.Reset (D, S);
         Decoders.Submit (D, Packet_Of (1), S);
         Videolib.Limits.Cancel (Token);
         Decoders.Submit (D, Packet_Of (2), S);
         Check_Status (S, Cancelled, "cancelled");
         Decoders.Close (D);
         Decoders.Accounting (D, R.Live, R.Peak);
         Check (R.Live = 0, "memory left after cancellation");
      end;
   end Limits;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Views_1'Access, "M39-01 conformance streams with several views, part 1");
      Register_Routine (T, Views_2'Access, "M39-01 conformance streams with several views, part 2");
      Register_Routine (T, Views_3'Access, "M39-01 conformance streams with several views, part 3");
      Register_Routine (T, Views_4'Access, "M39-01 conformance streams with several views, part 4");
      Register_Routine (T, Views_5'Access, "M39-01 conformance streams with several views, part 5");
      Register_Routine (T, Views_6'Access, "M39-01 conformance streams with several views, part 6");
      Register_Routine (T, Base_Only'Access, "M39-01 the base view alone unless all are asked for");
      Register_Routine (T, Files'Access, "M39-01 all views from MP4, QuickTime, Matroska and transport streams");
      Register_Routine (T, Seeks'Access, "M39-03 seeks and steps with several views");
      Register_Routine (T, Missing'Access, "M39-03 missing views leave the base view whole");
      Register_Routine (T, Damage'Access, "M39-03 damaged views and layers end alike on every worker count");
      Register_Routine (T, Limits'Access, "M39-03 limits, reset and cancellation with several views and layers");
      Register_Routine (T, Scales_1'Access, "M39-02 conformance streams at every layer, part 1");
      Register_Routine (T, Scales_2'Access, "M39-02 conformance streams at every layer, part 2");
      Register_Routine (T, Scales_3'Access, "M39-02 conformance streams at every layer, part 3");
      Register_Routine (T, Scales_4'Access, "M39-02 conformance streams at every layer, part 4");
      Register_Routine (T, Scales_5'Access, "M39-02 conformance streams at every layer, part 5");
      Register_Routine (T, Scales_6'Access, "M39-02 conformance streams at every layer, part 6");
      Register_Routine (T, Scales_7'Access, "M39-02 conformance streams at every layer, part 7");
      Register_Routine (T, Scales_8'Access, "M39-02 conformance streams at every layer, part 8");
      Register_Routine (T, Scales_9'Access, "M39-02 conformance streams at every layer, part 9");
      Register_Routine (T, Scales_10'Access, "M39-02 conformance streams at every layer, part 10");
      Register_Routine (T, Scales_11'Access, "M39-02 conformance streams at every layer, part 11");
      Register_Routine (T, Scales_12'Access, "M39-02 conformance streams at every layer, part 12");
      Register_Routine (T, Scaled_Copies'Access, "M39-02 all layers from MP4, QuickTime, Matroska, transport streams");
      Register_Routine (T, Scaled_Seeks'Access, "M39-03 seeks and steps at the highest layer");
      Register_Routine (T, Missing_Layers'Access, "M39-03 missing layers leave the lower ones whole");
   end Register_Tests;

end Videolib.Testing.Test_Layers;

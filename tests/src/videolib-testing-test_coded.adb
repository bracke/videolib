with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with GNAT.MD5;
with GNAT.SHA256;
with Imagelib;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Seeking;
with Videolib.Testing.Support;
with Videolib.Thumbnails;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.Coded;
with Videolib_Fixtures.External;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.MP4;

package body Videolib.Testing.Test_Coded is

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;

   package Coded renames Videolib_Fixtures.Coded;
   package Decoders renames Videolib.Decoders;
   package External renames Videolib_Fixtures.External;
   package Frames renames Videolib.Frames;
   package Readers renames Videolib.Readers;

   use type Coded.Group;

   package Data_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array);

   type Picture is record
      Digest : String (1 .. 32);
      Time   : Tick;
   end record;

   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Picture);
   use type Picture_Vectors.Vector;

   --  What decoding a file gave.
   type Outcome is record
      Pictures : Picture_Vectors.Vector;
      Whole    : String (1 .. 32) := [others => ' '];
      Status   : Status_Code := Ok;
      Live     : Byte_Count := 0;
      Peak     : Byte_Count := 0;
   end record;

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M23 MPEG-4 Part 2 and H.263"));

   function Path (Item : Coded.Case_Info) return String is ("fixtures/coded/" & Item.Name.all);

   function Load (File_Path : String) return Byte_Array is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (File_Path)));
      Last   : Byte_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      Ada.Streams.Stream_IO.Read (File, Result, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result (1 .. Last);
   end Load;

   procedure Add_Picture (F : Frames.Frame; Context : in out GNAT.MD5.Context) is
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
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
   end Add_Picture;

   --  A frame's digest and its time in nanoseconds, -1 if it has none.
   function Seen (F : Frames.Frame) return Picture is
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Result  : Picture;
      S       : Status_Code;
   begin
      Add_Picture (F, Context);
      Result.Digest := GNAT.MD5.Digest (Context);
      Videolib.Timestamps.Rescale
        (Frames.Info (F).PTS.Value, Frames.Info (F).Time_Base, Videolib.Timestamps.Nanoseconds, Result.Time, S);
      if S /= Ok or else not Frames.Info (F).PTS.Known then
         Result.Time := -1;
      end if;
      return Result;
   end Seen;

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

   --  Read and decode a file to its end or first failure.
   function Decode
     (Data    : Byte_Array;
      Workers : Positive := 1;
      Bounds  : Videolib.Limits.Limit_Set := Defaults) return Outcome
   is
      R       : Readers.Reader;
      D       : Decoders.Decoder;
      P       : Videolib.Packets.Packet;
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      Result  : Outcome;
      S       : Status_Code;

      procedure Take is
         F : Frames.Frame;
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Result.Pictures.Append (Seen (F));
            Add_Picture (F, Context);
         end loop;
      end Take;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, Result.Status);
      if Result.Status = Ok then
         Decoders.Configure (D, Video_Track (R), Readers.Container (R), Bounds, Result.Status, Workers => Workers);
      end if;
      while Result.Status = Ok loop
         Readers.Next_Packet (R, P, Result.Status);
         exit when Result.Status /= Ok;
         Decoders.Submit (D, P, Result.Status);
         Take;
      end loop;
      if Result.Status = End_Of_Stream then
         Decoders.Drain (D, Result.Status);
         Take;
      end if;
      Decoders.Close (D);
      Decoders.Accounting (D, Result.Live, Result.Peak);
      Readers.Close (R);
      Result.Whole := GNAT.MD5.Digest (Context);
      return Result;
   end Decode;

   --  The packets of a file.
   function Packets_Of (Data : Byte_Array) return Data_Vectors.Vector is
      R      : Readers.Reader;
      P      : Videolib.Packets.Packet;
      S      : Status_Code;
      Result : Data_Vectors.Vector;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      while S = Ok loop
         Readers.Next_Packet (R, P, S);
         if S = Ok then
            Result.Append (Videolib.Packets.Payload (P));
         end if;
      end loop;
      Check_Status (S, End_Of_Stream, "packets are read to the end");
      return Result;
   end Packets_Of;

   --  An AVI file of the packets, 25 a second. Every packet is marked as a random-access point if All_Keys.
   function AVI_Of
     (Packets : Data_Vectors.Vector; Tag : String; Width, Height : Positive; All_Keys : Boolean := False)
      return Byte_Array
   is
      package FA renames Videolib_Fixtures.AVI;
      Chunks : FA.Chunk_Vectors.Vector;
   begin
      for I in 1 .. Packets.Last_Index loop
         Chunks.Append (FA.Chunk'(Stream => 0, Data => FA.From (Packets (I)), Key => All_Keys or else I = 1));
      end loop;
      return FA.Build_Bytes
        ([1 => (Compression => Tag, Width => Width, Height => Height, others => <>)], Chunks, (others => <>));
   end AVI_Of;

   --  A QuickTime file of the packets, the first one a random-access point.
   function QuickTime_Of
     (Packets : Data_Vectors.Vector; Tag : String; Width, Height : Positive) return Byte_Array
   is
      package F4 renames Videolib_Fixtures.MP4;
      V : F4.Track_Spec;
      M : F4.Movie_Spec;
   begin
      V.Sample_Entry := F4.Visual_Entry (Tag, Width, Height);
      for I in 1 .. Packets.Last_Index loop
         V.Samples.Append
           (F4.Sample'(Data => Videolib_Fixtures.AVI.From (Packets (I)), Duration => 40, Sync => I = 1, others => <>));
      end loop;
      M.Brand := "qt  ";
      M.Tracks.Append (V);
      return Videolib_Fixtures.To_Array (F4.Build (M).File);
   end QuickTime_Of;

   --  A Matroska file of the packets with a Windows header that names the format.
   function Matroska_Of
     (Packets : Data_Vectors.Vector; Tag : String; Width, Height : Positive) return Byte_Array
   is
      use Videolib_Fixtures;
      use Videolib_Fixtures.Matroska;
      Windows : Builder;
      Content : Builder := UInt (Timestamp_Id, 0);
   begin
      Windows.U32_LE (40);
      Windows.U32_LE (Interfaces.Unsigned_32 (Width));
      Windows.U32_LE (Interfaces.Unsigned_32 (Height));
      Windows.U16_LE (1);
      Windows.U16_LE (24);
      Windows.Text (Tag);
      Windows.Bytes (Byte_Array'(1 .. 20 => 0));
      for I in 1 .. Packets.Last_Index loop
         Content.Append (Simple (1, 40 * (I - 1), Videolib_Fixtures.AVI.From (Packets (I)), Key => I = 1));
      end loop;
      return To_Array
        (Header ("matroska", Doc_Read => 2)
         & Element
             (Segment_Id,
              Element (Info_Id, UInt (Scale_Id, 1_000_000))
              & Element (Tracks_Id,
                         Element (Track_Entry_Id,
                                  UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                  & Str (Codec_Id_Id, "V_MS/VFW/FOURCC") & Element (Codec_Private_Id, Windows)
                                  & Element (Video_Id,
                                             UInt (Pixel_Width_Id, Interfaces.Unsigned_64 (Width))
                                             & UInt (Pixel_Height_Id, Interfaces.Unsigned_64 (Height)))))
              & Element (Cluster_Id, Content)));
   end Matroska_Of;

   ------------------------------------------------------------------------------------------------------------
   --  Pictures and times

   procedure Check_Group (Kind : Coded.Group) is
      Files : Natural := 0;
   begin
      for Item of Coded.Cases loop
         if Item.Kind = Kind then
            Files := Files + 1;
            declare
               Data : constant Byte_Array := Load (Path (Item));
               R    : Readers.Reader;
               S    : Status_Code;
            begin
               Check (GNAT.SHA256.Digest (Data) = Item.Digest.all, Item.Name.all & ": the pinned file");
               Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
               Check_Status (S, Ok, Item.Name.all & ": open");
               Check (Videolib.Capabilities.Is_Supported (Readers.Container (R), Video_Track (R).Codec),
                      Item.Name.all & ": the binding is claimed");
               Readers.Close (R);
               for Workers in 1 .. 4 loop
                  if Workers in 1 | 4 then
                     declare
                        Got : constant Outcome := Decode (Data, Workers);
                        Gap : Boolean := False;
                     begin
                        Check_Status (Got.Status, Ok, Item.Name.all & ": decoded");
                        Check (Natural (Got.Pictures.Length) = Item.Frames,
                               Item.Name.all & ":" & Got.Pictures.Length'Image & " pictures");
                        Check (Got.Whole = Item.Pictures.all,
                               Item.Name.all & ": pictures differ on" & Workers'Image & " workers, " & Got.Whole);
                        for I in 1 .. Got.Pictures.Last_Index loop
                           --  Xvid leaves a packet empty before the first one that holds two pictures: one gap.
                           Gap := Gap or else (Item.Name (1 .. 4) = "xvid"
                                               and then Got.Pictures (I).Time = Tick (I) * 40 * Ms);
                           Check (Got.Pictures (I).Time = (Tick (I - 1) + Boolean'Pos (Gap)) * 40 * Ms,
                                  Item.Name.all & ": time of picture" & I'Image & Got.Pictures (I).Time'Image);
                        end loop;
                        Check (Got.Live = 0, Item.Name.all & ": memory left");
                     end;
                  end if;
               end loop;
            end;
         end if;
      end loop;
      Check (Files > 0, "files of " & Kind'Image);
   end Check_Group;

   procedure MPEG4_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.MPEG4);
   end MPEG4_Pictures;

   procedure H263_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.H263);
   end H263_Pictures;

   procedure Microsoft_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.Microsoft);
   end Microsoft_Pictures;

   ------------------------------------------------------------------------------------------------------------
   --  Files of other encoders, fetched and never committed

   --  The pictures of an MPEG-4 elementary stream, each with the headers before it.
   function Split (Data : Byte_Array) return Data_Vectors.Vector is
      Result : Data_Vectors.Vector;
      First  : Byte_Offset := Data'First;
      Inside : Boolean := False;
   begin
      for P in Data'First .. Data'Last - 3 loop
         if Data (P) = 0 and then Data (P + 1) = 0 and then Data (P + 2) = 1 then
            if Inside then
               Result.Append (Data (First .. P - 1));
               First := P;
               Inside := False;
            end if;
            Inside := Data (P + 3) = 16#B6#;
         end if;
      end loop;
      Result.Append (Data (First .. Data'Last));
      return Result;
   end Split;

   procedure Foreign_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.MPEG4_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder)
         then External.Mismatches (Folder, External.MPEG4_Files)
              & External.Mismatches (Folder, External.Microsoft_Files)
         else "missing at " & Folder);
   begin
      Check (Bad = "", "MPEG-4 files (run fetch_vectors): " & Bad);
      if Bad /= "" then
         return;
      end if;
      for Item of External.MPEG4_Streams loop
         declare
            Data : constant Byte_Array := Load (Folder & "/" & Item.Name.all);
            Got  : constant Outcome :=
              Decode (if Item.Is_Stream then AVI_Of (Split (Data), "XVID", Item.Width, Item.Height) else Data);
         begin
            Check_Status (Got.Status, Ok, Item.Name.all & ": decoded");
            Check (Natural (Got.Pictures.Length) = Item.Frames and then Got.Whole = Item.Pictures,
                   Item.Name.all & ":" & Got.Pictures.Length'Image & " pictures, " & Got.Whole);
            for I in 2 .. Got.Pictures.Last_Index loop
               Check (Got.Pictures (I).Time > Got.Pictures (I - 1).Time,
                      Item.Name.all & ": time of picture" & I'Image);
            end loop;
         end;
      end loop;
   end Foreign_Files;

   ------------------------------------------------------------------------------------------------------------
   --  Every container that is claimed for a format

   procedure Containers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_Format (File_Path, Tag : String; Codec : Codec_Id) is
         Data    : constant Byte_Array := Load (File_Path);
         Packets : constant Data_Vectors.Vector := Packets_Of (Data);
         Want    : constant Outcome := Decode (Data);
         R       : Readers.Reader;
         S       : Status_Code;
         Width, Height : Positive;

         procedure Check_File (File : Byte_Array; Kind : Container_Kind) is
            Got : constant Outcome := Decode (File);
         begin
            Check (Videolib.Capabilities.Is_Supported (Kind, Codec), Tag & Kind'Image & ": claimed");
            Check_Status (Got.Status, Ok, Tag & Kind'Image & ": decoded");
            Check (Got.Whole = Want.Whole, Tag & Kind'Image & ": the same pictures");
            for I in 1 .. Got.Pictures.Last_Index loop
               Check (Got.Pictures (I).Time = Tick (I - 1) * 40 * Ms, Tag & Kind'Image & ": time" & I'Image);
            end loop;
            Readers.Open_Memory (R, File, Readers.Default_Options, Defaults, S);
            Check (S = Ok and then Readers.Container (R) = Kind and then Video_Track (R).Codec = Codec,
                   Tag & Kind'Image & ": container and codec");
            Readers.Close (R);
         end Check_File;
      begin
         Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
         Width := Video_Track (R).Video.Coded_Width;
         Height := Video_Track (R).Video.Coded_Height;
         Readers.Close (R);
         Check (Want.Status = Ok and then not Want.Pictures.Is_Empty, Tag & ": the original decodes");
         Check_File (AVI_Of (Packets, Tag, Width, Height), AVI);
         Check_File (Matroska_Of (Packets, Tag, Width, Height), Matroska);
         Check_File (QuickTime_Of (Packets, Tag, Width, Height), QuickTime);
      end Check_Format;
   begin
      Check_Format ("fixtures/coded/mpeg4_simple.avi", "XVID", MPEG4_Part2);
      Check_Format ("fixtures/coded/h263_baseline.3gp", "H263", H263);
      Check_Format ("fixtures/coded/sorenson_h263.avi", "FLV1", Sorenson_H263);
      Check_Format ("fixtures/coded/microsoft_v2.avi", "MP42", MS_MPEG4_V2);
      Check_Format ("fixtures/coded/microsoft_v3.avi", "DIV3", MS_MPEG4_V3);
      --  No encoder writes the first version any more.
      if Ada.Directories.Exists ("fixtures/external/" & External.MPEG4_Directory & "/mpg4.avi") then
         Check_Format ("fixtures/external/" & External.MPEG4_Directory & "/mpg4.avi", "MPG4", MS_MPEG4_V1);
      else
         Check (False, "MPEG-4 files are missing (run fetch_vectors)");
      end if;
   end Containers;

   ------------------------------------------------------------------------------------------------------------
   --  Seeks, thumbnails, playback

   --  Seek to every picture, last to first and then in jumps.
   procedure Check_Seeks (Data : Byte_Array; Want : Picture_Vectors.Vector; Label : String) is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Videolib.Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
      Count  : constant Positive := Want.Last_Index;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
      Check_Status (S, Ok, Label & ": configure");
      for Turn in 1 .. 2 * Count loop
         declare
            I : constant Positive := (if Turn <= Count then Count + 1 - Turn else 1 + 5 * Turn mod Count);
         begin
            Videolib.Seeking.Seek_Frame (N, R, D, Want (I).Time, Readers.Exact_At_Or_After, F, Result, S);
            Check_Status (S, Ok, Label & ": seek to picture" & I'Image);
            if S = Ok then
               Check (Seen (F) = Want (I), Label & ": picture and time after a seek to" & I'Image);
            end if;
         end;
      end loop;
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Seeks;

   procedure Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Coded.Cases loop
         declare
            Data : constant Byte_Array := Load (Path (Item));
         begin
            Check_Seeks (Data, Decode (Data).Pictures, Item.Name.all);
         end;
      end loop;
   end Seeks;

   --  Files that mark predicted pictures as random-access points: a seek goes back to one that decodes.
   procedure False_Marks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_File (Name, Tag : String) is
         Data : constant Byte_Array :=
           AVI_Of (Packets_Of (Load ("fixtures/coded/" & Name)), Tag, 128, 96, All_Keys => True);
         Want : constant Outcome := Decode (Data);
      begin
         Check (Want.Pictures.Last_Index = 12, Name & ": all pictures");
         Check_Seeks (Data, Want.Pictures, Name & " with every picture marked");
      end Check_File;
   begin
      Check_File ("h263_baseline.3gp", "H263");
      Check_File ("microsoft_v3.avi", "DIV3");
      Check_File ("mpeg4_simple.avi", "XVID");
   end False_Marks;

   procedure Thumbnail_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Imagelib.Image;
   begin
      for Item of Coded.Cases loop
         declare
            P             : Videolib.Playback.Session;
            F             : Frames.Frame;
            Wanted, Image : Imagelib.Image;
            Drawn         : Videolib.Rendering.Render_Report;
            Report        : Videolib.Thumbnails.Thumbnail_Report;
            S             : Status_Code;
         begin
            Videolib.Playback.Open_File (P, Path (Item), S);
            Check_Status (S, Ok, Item.Name.all & ": open for playback");
            Videolib.Playback.Seek (P, 0, Readers.Exact_At_Or_After, F, S);
            Check_Status (S, Ok, Item.Name.all & ": first picture");
            Videolib.Rendering.Render (F, Wanted, Drawn, S);
            Check_Status (S, Ok, Item.Name.all & ": rendered");
            Videolib.Thumbnails.Extract_File
              (Path (Item), Videolib.Thumbnails.Default_Request, Image, Report, S);
            Check_Status (S, Ok, Item.Name.all & ": thumbnail");
            Check (Image.Height = Item.Height
                   and then Image.Width in Item.Width | Item.Width * 12 / 11 .. Item.Width * 12 / 11 + 1,
                   Item.Name.all & ": thumbnail size" & Image.Width'Image & Image.Height'Image);
            Check (Item.Name.all /= "mpeg4_simple.avi" or else Image = Wanted, "the thumbnail is the first picture");
         end;
      end loop;
   end Thumbnail_Pictures;

   procedure Playback_Sessions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Playback;
   begin
      for Item of Coded.Cases loop
         if Item.Name.all in "xvid_packed.avi" | "h263_baseline.3gp" | "microsoft_v3.avi" then
            declare
               Data : constant Byte_Array := Load (Path (Item));
               Want : constant Picture_Vectors.Vector := Decode (Data).Pictures;
            begin
               for Mode in Execution_Mode loop
                  declare
                     S      : Session;
                     C      : aliased Manual_Clock;
                     F      : Frames.Frame;
                     E      : Event;
                     Status : Status_Code;
                     Shown  : Natural := 0;
                  begin
                     C.Set (1_000 * Ms);
                     Open_Memory
                       (S, Data, Status, (Default_Options with delta Mode => Mode), Time => C'Unchecked_Access);
                     Check_Status (Status, Ok, Item.Name.all & ": open");
                     Play (S, Status);
                     for Turn in 1 .. 60_000 loop
                        loop
                           Next_Event (S, E, Status);
                           exit when Status /= Ok;
                        end loop;
                        Poll (S, F, Status);
                        if Status = Ok then
                           Shown := Shown + 1;
                           Check (Shown <= Want.Last_Index and then Seen (F).Digest = Want (Shown).Digest,
                                  Item.Name.all & Mode'Image & ": presented picture" & Shown'Image);
                        elsif Status = End_Of_Stream then
                           exit;
                        elsif Has_Worker (S) and then Buffer_Depth (S) = 0
                          and then State (S) in Playing | Buffering
                        then
                           delay 0.000_5;
                        else
                           C.Advance (Ms);
                        end if;
                     end loop;
                     Check (Status = End_Of_Stream and then Shown = Want.Last_Index,
                            Item.Name.all & Mode'Image & ": every picture once:" & Shown'Image);
                     Close (S);
                  end;
               end loop;
            end;
         end if;
      end loop;
   end Playback_Sessions;

   ------------------------------------------------------------------------------------------------------------
   --  Damage and limits

   procedure Check_Bounded (Got : Outcome; Label : String) is
   begin
      Check (Got.Status in Ok | Malformed | Truncated | Over_Limit | Unsupported_Feature | Unsupported_Profile
                         | Unsupported_Codec,
             Label & ": outcome " & Status_Image (Got.Status));
      Check (Got.Live = 0, Label & ": memory left");
   end Check_Bounded;

   --  Changed and cut packets, alike on one worker and on several.
   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_64;
      Random       : Interfaces.Unsigned_64 := 16#9E37_79B9_7F4A_7C15#;
      Failed, Runs : Natural := 0;

      function Next (Bound : Positive) return Natural is
      begin
         Random := Random xor Interfaces.Shift_Left (Random, 13);
         Random := Random xor Interfaces.Shift_Right (Random, 7);
         Random := Random xor Interfaces.Shift_Left (Random, 17);
         return Natural (Interfaces.Shift_Right (Random, 16) mod Interfaces.Unsigned_64 (Bound));
      end Next;

      --  The AVI tag that names a case's format.
      function Tag_Of (Item : Coded.Case_Info) return String is
        (if Item.Kind = Coded.MPEG4 then "XVID"
         elsif Item.Name (1 .. 8) = "sorenson" then "FLV1"
         elsif Item.Kind = Coded.H263 then "H263"
         elsif Item.Name (1 .. 12) = "microsoft_v2" then "MP42"
         else "DIV3");
   begin
      for Item of Coded.Cases loop
         declare
            Whole : constant Data_Vectors.Vector := Packets_Of (Load (Path (Item)));
         begin
            for Round in 1 .. 12 loop
               declare
                  Packets : Data_Vectors.Vector := Whole;
               begin
                  for Change in 1 .. 1 + Round mod 4 loop
                     declare
                        --  Every third round damages the first packet's headers.
                        I    : constant Positive := (if Round mod 3 = 0 then 1 else 1 + Next (Packets.Last_Index));
                        Data : Byte_Array := Packets (I);
                        At_B : constant Byte_Offset :=
                          Data'First + Byte_Offset
                            (Next (if Round mod 3 = 0 then Natural'Min (48, Data'Length) else Data'Length));
                     begin
                        if Round mod 5 = 0 and then At_B > Data'First then
                           Packets.Replace_Element (I, Data (Data'First .. At_B - 1));
                        else
                           Data (At_B) := Data (At_B) xor Byte (1 + Next (255));
                           Packets.Replace_Element (I, Data);
                        end if;
                     end;
                  end loop;
                  declare
                     File     : constant Byte_Array := AVI_Of (Packets, Tag_Of (Item), Item.Width, Item.Height);
                     Serial   : constant Outcome := Decode (File);
                     Parallel : constant Outcome := Decode (File, Workers => 3);
                     Label    : constant String := Item.Name.all & " round" & Round'Image;
                  begin
                     Runs := Runs + 1;
                     Failed := Failed + Boolean'Pos (Serial.Status /= Ok);
                     Check_Bounded (Serial, Label);
                     Check_Bounded (Parallel, Label);
                     Check (Serial.Status = Parallel.Status and then Serial.Pictures = Parallel.Pictures,
                            Label & ": one worker and several agree");
                  end;
               end;
            end loop;
         end;
      end loop;
      Check (Failed > Runs / 8, "the damage was noticed" & Failed'Image & " times of" & Runs'Image);
   end Damage;

   procedure Resource_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Check_Limited (Data : Byte_Array; Bounds : Videolib.Limits.Limit_Set; Label : String) is
         Got : constant Outcome := Decode (Data, Bounds => Bounds);
      begin
         Check_Status (Got.Status, Over_Limit, Label);
         Check (Got.Live = 0, Label & ": memory left");
      end Check_Limited;
   begin
      for Item of Coded.Cases loop
         if Item.Name.all in "mpeg4_weighted.mp4" | "h263_baseline.3gp" | "h263_slices.avi" | "microsoft_v3.avi" then
            declare
               Data : constant Byte_Array := Load (Path (Item));
            begin
               Check_Limited (Data, (Defaults with delta Max_Side => 100), Item.Name.all & ": side");
               Check_Limited (Data, (Defaults with delta Max_Frame_Pixels => 10_000), Item.Name.all & ": pixels");
               Check_Limited (Data, (Defaults with delta Max_Session_Memory => 30_000), Item.Name.all & ": memory");
               Check_Limited (Data, (Defaults with delta Max_Work_Units => 200), Item.Name.all & ": work units");
               Check (Decode (Data).Peak in 1 .. 4 * 1024 * 1024, Item.Name.all & ": a small file needs little memory");
               for Workers in 1 .. 2 loop
                  declare
                     Token      : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
                     R          : Readers.Reader;
                     D          : Decoders.Decoder;
                     P          : Videolib.Packets.Packet;
                     S          : Status_Code;
                     Live, Peak : Byte_Count;
                  begin
                     Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
                     Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Token, Workers);
                     Readers.Next_Packet (R, P, S);
                     Decoders.Submit (D, P, S);
                     Check_Status (S, Ok, Item.Name.all & ": before cancellation");
                     Videolib.Limits.Cancel (Token);
                     Readers.Next_Packet (R, P, S);
                     Decoders.Submit (D, P, S);
                     Check_Status (S, Cancelled, Item.Name.all & ": cancelled");
                     Decoders.Close (D);
                     Decoders.Accounting (D, Live, Peak);
                     Check (Live = 0, Item.Name.all & ": memory left after cancellation");
                  end;
               end loop;
            end;
         end if;
      end loop;
   end Resource_Limits;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, MPEG4_Pictures'Access,
                        "M23-01, M23-02 MPEG-4 Part 2, packed B pictures: every picture once, in order, on time");
      Register_Routine (T, H263_Pictures'Access, "M23-03 H.263 and Sorenson H.263: pictures and times");
      Register_Routine (T, Microsoft_Pictures'Access, "M23-03 Microsoft MPEG-4: pictures and times");
      Register_Routine (T, Foreign_Files'Access, "M23-01, M23-02, M23-03 files of other encoders");
      Register_Routine (T, Containers'Access, "M23-03 AVI, Matroska and QuickTime carry every format");
      Register_Routine (T, Seeks'Access, "M23-03 seeks to every picture");
      Register_Routine (T, False_Marks'Access, "M23-03 seeks in files that mark predicted pictures as sync points");
      Register_Routine (T, Thumbnail_Pictures'Access, "M23-03 thumbnails");
      Register_Routine (T, Playback_Sessions'Access, "M23-02, M23-03 playback shows every picture once");
      Register_Routine (T, Damage'Access, "M23-04 damaged packets end with a status, alike on every worker count");
      Register_Routine (T, Resource_Limits'Access, "M23-04 limits and cancellation");
   end Register_Tests;

end Videolib.Testing.Test_Coded;

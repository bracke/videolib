with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Unchecked_Deallocation;
with GNAT.MD5;
with GNAT.SHA256;
with Imagelib;
with Interfaces;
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
with Videolib.Rendering;
with Videolib.Seeking;
with Videolib.Testing.Support;
with Videolib.Thumbnails;
with Videolib.Timestamps;
with Videolib.Testing.Build_Options;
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
   use type Videolib.Tracks.Track_Kind;

   --  Whether this build decodes the case.
   function Playable (Item : Coded.Case_Info) return Boolean is
     (Build_Options.Patented or else not Coded.Is_Patented (Item));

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

   function Name (T : Test) return AUnit.Message_String is
     (AUnit.Format ("Later video formats: MPEG-1, MPEG-2, MPEG-4 Part 2, H.263"));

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

   type Bytes_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   function Load_Whole (File_Path : String) return Bytes_Access is
      File   : Ada.Streams.Stream_IO.File_Type;
      Result : constant Bytes_Access := new Byte_Array (1 .. Byte_Offset (Ada.Directories.Size (File_Path)));
      Last   : Byte_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
      Ada.Streams.Stream_IO.Read (File, Result.all, Last);
      Ada.Streams.Stream_IO.Close (File);
      return Result;
   end Load_Whole;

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

   No_Setup : constant Byte_Array := [1 .. 0 => 0];

   --  An AVI file of the packets, 25 a second. Setup follows the format's header. Every packet
   --  is marked as a random-access point if All_Keys.
   function AVI_Of
     (Packets : Data_Vectors.Vector; Tag : String; Width, Height : Positive; All_Keys : Boolean := False;
      Setup   : Byte_Array := No_Setup) return Byte_Array
   is
      package FA renames Videolib_Fixtures.AVI;
      Chunks : FA.Chunk_Vectors.Vector;
   begin
      for I in 1 .. Packets.Last_Index loop
         Chunks.Append (FA.Chunk'(Stream => 0, Data => FA.From (Packets (I)), Key => All_Keys or else I = 1));
      end loop;
      return FA.Build_Bytes
        ([1 => (Compression => Tag, Setup => FA.From (Setup).Data, Width => Width, Height => Height,
                others => <>)], Chunks, (others => <>));
   end AVI_Of;

   --  A QuickTime file of the packets, the first one a random-access point.
   function QuickTime_Of
     (Packets : Data_Vectors.Vector; Tag : String; Width, Height : Positive; Brand : String := "qt  ")
      return Byte_Array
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
      M.Brand := Brand;
      M.Tracks.Append (V);
      return Videolib_Fixtures.To_Array (F4.Build (M).File);
   end QuickTime_Of;

   --  A Matroska file of the packets with a Windows header that names the format.
   function Matroska_Of
     (Packets : Data_Vectors.Vector; Tag : String; Width, Height : Positive; Setup : Byte_Array := No_Setup)
      return Byte_Array
   is
      use Videolib_Fixtures;
      use Videolib_Fixtures.Matroska;
      Windows : Builder;
      Content : Builder := UInt (Timestamp_Id, 0);
   begin
      Windows.U32_LE (Interfaces.Unsigned_32 (40 + Natural (Setup'Length)));
      Windows.U32_LE (Interfaces.Unsigned_32 (Width));
      Windows.U32_LE (Interfaces.Unsigned_32 (Height));
      Windows.U16_LE (1);
      Windows.U16_LE (24);
      Windows.Text (Tag);
      Windows.Bytes (Byte_Array'(1 .. 20 => 0));
      Windows.Bytes (Setup);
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
         if Item.Kind = Kind and then Playable (Item) then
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
                        --  In Flash video H.264 pictures start later by as much as they are reordered.
                        First : constant Tick := (if Item.Name.all = "flash_avc.flv" then 80 * Ms else 0);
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
                           Check (Got.Pictures (I).Time = First + (Tick (I - 1) + Boolean'Pos (Gap)) * 40 * Ms,
                                  Item.Name.all & ": time of picture" & I'Image & Got.Pictures (I).Time'Image);
                        end loop;
                        Check (Got.Live = 0, Item.Name.all & ": memory left");
                     end;
                  end if;
               end loop;
            end;
         end if;
      end loop;
      Check (Files > 0 or else (not Build_Options.Patented and then Kind in Coded.AVC_Group | Coded.Full_Studio),
             "files of " & Kind'Image);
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

   procedure MPEG_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.MPEG12);
   end MPEG_Pictures;

   procedure Stream_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.Streams);
      Check_Group (Coded.AVC_Streams);
   end Stream_Pictures;

   procedure Ogg_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.Ogg_Video);
   end Ogg_Pictures;

   procedure Flash_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.Flash);
      Check_Group (Coded.AVC_Flash);
   end Flash_Pictures;

   procedure Deep_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.VP9_HDR);
      Check_Group (Coded.AVC_HDR);
   end Deep_Pictures;

   procedure Studio_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.Studio);
      Check_Group (Coded.Deep_Studio);
      Check_Group (Coded.Full_Studio);
   end Studio_Pictures;

   procedure Windows_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (Coded.Windows);
   end Windows_Pictures;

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

   --  The frames of an MPEG-1 or MPEG-2 elementary stream, each with the headers before it; the two fields of a frame
   --  stay together.
   function Split_Frames (Data : Byte_Array) return Data_Vectors.Vector is
      Result  : Data_Vectors.Vector;
      First   : Byte_Offset := Data'First;
      Inside  : Boolean := False;
      Fields  : Natural := 0;
      Section : Byte_Offset := Data'First;
   begin
      for P in Data'First .. Data'Last - 7 loop
         if Data (P) = 0 and then Data (P + 1) = 0 and then Data (P + 2) = 1 then
            if Data (P + 3) in 0 | 16#B3# | 16#B8# and then Inside then
               --  What comes before a picture belongs to it.
               Section := P;
               Inside := False;
               if Fields /= 1 then
                  Result.Append (Data (First .. P - 1));
                  First := P;
                  Fields := 0;
               end if;
            end if;
            if Data (P + 3) = 0 then
               Inside := True;
            elsif Data (P + 3) = 16#B5# and then Data (P + 4) / 16 = 8 then
               --  picture_structure: a field, or both.
               if Data (P + 6) mod 4 = 3 then
                  if Fields = 1 then
                     Result.Append (Data (First .. Section - 1));
                     First := Section;
                  end if;
                  Fields := 2;
               else
                  Fields := Fields + 1;
               end if;
            end if;
         end if;
      end loop;
      Result.Append (Data (First .. Data'Last));
      return Result;
   end Split_Frames;

   --  The first place of a start code with the given last byte and, for an extension, its identifier; 0 if there is
   --  none.
   function Place_Of (Data : Byte_Array; Code : Byte; Extension : Natural := 0) return Byte_Offset is
   begin
      for P in Data'First .. Data'Last - 4 loop
         if Data (P .. P + 3) = [0, 0, 1, Code] and then (Code /= 16#B5# or else Data (P + 4) / 16 = Byte (Extension))
         then
            return P;
         end if;
      end loop;
      return 0;
   end Place_Of;

   --  The video of a transport stream (H.222.0): the payload of the packets with one identifier, without the headers
   --  of the PES packets.
   function Video_Of (Stream : Byte_Array; Identifier : Natural) return Byte_Array is
      Result : Byte_Array (1 .. Stream'Length);
      Last   : Byte_Offset := 0;
      Place  : Byte_Offset := Stream'First;
      From   : Byte_Offset;
   begin
      while Place + 187 <= Stream'Last loop
         if (Natural (Stream (Place + 1)) mod 32) * 256 + Natural (Stream (Place + 2)) = Identifier
           and then Stream (Place + 3) / 16 mod 2 = 1
         then
            From := Place + 4;
            if Stream (Place + 3) / 32 mod 2 = 1 then
               From := From + 1 + Byte_Offset (Stream (From));
            end if;
            if Stream (Place + 1) / 64 mod 2 = 1 then
               From := From + 9 + Byte_Offset (Stream (From + 8));
            end if;
            Result (Last + 1 .. Last + Place + 188 - From) := Stream (From .. Place + 187);
            Last := Last + Place + 188 - From;
         end if;
         Place := Place + 188;
      end loop;
      return Result (1 .. Last);
   end Video_Of;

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

   procedure Foreign_MPEG (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.MPEG2_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder)
         then External.Mismatches (Folder, External.MPEG1_Files)
              & External.Mismatches (Folder, External.MPEG2_Files)
         else "missing at " & Folder);

      function Frames_Of (Name : String) return Data_Vectors.Vector is
         Data   : constant Byte_Array := Load (Folder & "/" & Name);
         Result : Data_Vectors.Vector;
      begin
         if Name (Name'Last - 2 .. Name'Last) = ".ts" then
            --  It starts within a group of pictures.
            declare
               Video : constant Byte_Array := Video_Of (Data, 16#1023#);
            begin
               Result := Split_Frames (Video (Place_Of (Video, 16#B3#) .. Video'Last));
               Result.Delete_Last;
               return Result;
            end;
         end if;
         return Split_Frames (Data);
      end Frames_Of;
   begin
      Check (Bad = "", "MPEG-1 and MPEG-2 files (run fetch_vectors): " & Bad);
      if Bad /= "" then
         return;
      end if;
      for Item of External.MPEG2_Streams loop
         declare
            Tag  : constant String := (if Item.Name.all = "full_pel.m1v" then "MPG1" else "MPG2");
            File : constant Byte_Array := AVI_Of (Frames_Of (Item.Name.all), Tag, Item.Width, Item.Height);
         begin
            for Workers in 1 .. 4 loop
               if Workers in 1 | 4 then
                  declare
                     Got : constant Outcome := Decode (File, Workers);
                  begin
                     Check_Status (Got.Status, Ok, Item.Name.all & ": decoded");
                     Check (Natural (Got.Pictures.Length) = Item.Frames and then Got.Whole = Item.Pictures,
                            Item.Name.all & ":" & Got.Pictures.Length'Image & " pictures, " & Got.Whole);
                     for I in 2 .. Got.Pictures.Last_Index loop
                        Check (Got.Pictures (I).Time > Got.Pictures (I - 1).Time,
                               Item.Name.all & ": time of picture" & I'Image);
                     end loop;
                  end;
               end if;
            end loop;
         end;
      end loop;
   end Foreign_MPEG;

   --  Seek to every picture, last to first and then in jumps, or Most times altogether.
   procedure Check_Seeks
     (Data : Byte_Array; Want : Picture_Vectors.Vector; Label : String; Most : Positive := Positive'Last);

   procedure Foreign_Recordings (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.Streams_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder)
         then External.Mismatches (Folder, External.Recording_Files)
              & External.Mismatches (Folder, External.Transport_Files)
         else "missing at " & Folder);
   begin
      Check (Bad = "", "recordings (run fetch_vectors): " & Bad);
      if Bad /= "" then
         return;
      end if;
      for Item of External.Recordings loop
         if Item.Name.all /= "h264small.ts" or else Build_Options.Patented then
            declare
               Data  : constant Byte_Array := Load (Folder & "/" & Item.Name.all);
               Got   : constant Outcome := Decode (Data, 4);
               Early : Natural := 0;
            begin
               Check_Status (Got.Status, Ok, Item.Name.all & ": decoded");
               Check (Natural (Got.Pictures.Length) = Item.Frames and then Got.Whole = Item.Pictures,
                      Item.Name.all & ":" & Got.Pictures.Length'Image & " pictures, " & Got.Whole);
               for I in 2 .. Got.Pictures.Last_Index loop
                  Early := Early + Boolean'Pos (Got.Pictures (I).Time <= Got.Pictures (I - 1).Time);
               end loop;
               --  The recording t.mpg has one picture whose time is wrong in the file.
               Check (Early = Boolean'Pos (Item.Name.all = "t.mpg"), Item.Name.all & ": times" & Early'Image);
               if Item.Name.all /= "t.mpg" then
                  Check_Seeks (Data, Got.Pictures, Item.Name.all);
               end if;
            end;
         end if;
      end loop;
   end Foreign_Recordings;

   --  How a file opens in this build: refused when its pictures need a format that is left out.
   function Opens (Data : Byte_Array) return Status_Code is
      R     : Readers.Reader;
      S     : Status_Code;
      Codec : Codec_Id := Unknown_Codec;
   begin
      Readers.Open_Memory (R, Data, (Readers.Default_Options with delta Require_Video => False), Defaults, S);
      if S = Ok then
         for T of Readers.Inspect (R).Tracks loop
            if Codec = Unknown_Codec and then T.Kind = Videolib.Tracks.Video_Track then
               Codec := T.Codec;
            end if;
         end loop;
      end if;
      return (if Videolib.Capabilities.Is_Patented_Format (Codec) and then not Build_Options.Patented
              then Unsupported_Codec else Ok);
   end Opens;

   --  Files as other programs made them, opened as they are; Seeks of each.
   procedure Check_Foreign (Folder : String; Streams : External.MPEG4_Stream_List; Seeks : Positive) is
   begin
      for Item of Streams loop
         declare
            --  Too large for the stack.
            Whole : Bytes_Access := Load_Whole (Folder & "/" & Item.Name.all);
            Data  : Byte_Array renames Whole.all;
            R     : Readers.Reader;
            S     : Status_Code;
            Early : Natural := 0;
         begin
            Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
            Check_Status (S, Opens (Data), Item.Name.all & ": open");
            if S = Ok then
               Check (Videolib.Capabilities.Is_Supported (Readers.Container (R), Video_Track (R).Codec),
                      Item.Name.all & ": the binding is claimed");
               Readers.Close (R);
               declare
                  Got : constant Outcome := Decode (Data, 4);
               begin
                  Check_Status (Got.Status, Ok, Item.Name.all & ": decoded");
                  Check (Natural (Got.Pictures.Length) = Item.Frames and then Got.Whole = Item.Pictures,
                         Item.Name.all & ":" & Got.Pictures.Length'Image & " pictures, " & Got.Whole);
                  Check (Got.Live = 0, Item.Name.all & ": memory left");
                  for I in 2 .. Got.Pictures.Last_Index loop
                     Early := Early + Boolean'Pos (Got.Pictures (I).Time <= Got.Pictures (I - 1).Time);
                  end loop;
                  Check (Early = 0, Item.Name.all & ": times" & Early'Image);
                  Check_Seeks (Data, Got.Pictures, Item.Name.all, Most => Seeks);
               end;
            end if;
            Free (Whole);
         end;
      end loop;
   end Check_Foreign;

   procedure Theora_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.Theora_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder) then External.Mismatches (Folder, External.Theora_Files)
         else "missing at " & Folder);
   begin
      Check (Bad = "", "Theora test files (run fetch_vectors): " & Bad);
      if Bad = "" then
         Check_Foreign (Folder, External.Theora_Streams, Seeks => 12);
      end if;
   end Theora_Vectors;

   procedure Flash_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.Flash_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder)
         then External.Mismatches (Folder, External.VP3_Files) & External.Mismatches (Folder, External.Ogg_Files)
              & External.Mismatches (Folder, External.QuickTime_VP3_Files)
              & External.Mismatches (Folder, External.VP6_Files)
              & External.Mismatches (Folder, External.Flash_VP6_Files)
              & External.Mismatches (Folder, External.FLV_Files) & External.Mismatches (Folder, External.Screen_Files)
         else "missing at " & Folder);
   begin
      Check (Bad = "", "VP3, VP6, Ogg and Flash files (run fetch_vectors): " & Bad);
      if Bad = "" then
         Check_Foreign (Folder, External.Flash_Streams, Seeks => 40);
      end if;
   end Flash_Files;

   procedure Studio_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.Studio_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder)
         then External.Mismatches (Folder, External.Studio_ProRes_Files)
              & External.Mismatches (Folder, External.Studio_VC3_Files)
              & External.Mismatches (Folder, External.Studio_MXF_Files)
         else "missing at " & Folder);

      procedure Check_Refused (Name : String) is
         R : Readers.Reader;
         S : Status_Code;
      begin
         Readers.Open_File (R, Folder & "/" & Name, Readers.Default_Options, Defaults, S);
         Check_Status (S, Unsupported_Codec, Name & " is refused");
      end Check_Refused;

      --  Coding units of one size, one after the other.
      procedure Check_Units (Item : External.MPEG4_Stream) is
         Whole   : Bytes_Access := Load_Whole (Folder & "/" & Item.Name.all);
         Size    : constant Byte_Offset := Whole'Length / Byte_Offset (Item.Frames);
         Packets : Data_Vectors.Vector;
      begin
         for K in 1 .. Byte_Offset (Item.Frames) loop
            Packets.Append (Whole (Whole'First + (K - 1) * Size .. Whole'First + K * Size - 1));
         end loop;
         Free (Whole);
         declare
            Got : constant Outcome := Decode (AVI_Of (Packets, "AVdh", Item.Width, Item.Height), 4);
         begin
            Check (Got.Status = Ok and then Natural (Got.Pictures.Length) = Item.Frames
                   and then Got.Whole = Item.Pictures,
                   Item.Name.all & ": " & Got.Status'Image & Got.Pictures.Length'Image & " pictures, " & Got.Whole);
         end;
      end Check_Units;
   begin
      Check (Bad = "", "ProRes, VC-3 and MXF files (run fetch_vectors): " & Bad);
      if Bad /= "" then
         return;
      end if;
      for Item of External.Studio_Streams loop
         if Item.Is_Stream and then not Build_Options.Patented then
            null;  --  VC-3
         elsif Item.Is_Stream then
            Check_Units (Item);
         else
            Check_Foreign (Folder, [Item], Seeks => 6);
         end if;
      end loop;
      --  DV, and sound alone.
      Check_Refused ("Avid-00005.mxf");
      Check_Refused ("opatom_missing_index.mxf");
      Check_Refused ("track_02_a01.mxf");
   end Studio_Files;

   procedure Windows_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Folder : constant String := "fixtures/external/" & External.Windows_Directory;
      Bad    : constant String :=
        (if Ada.Directories.Exists (Folder)
         then External.Mismatches (Folder, External.Windows_VC1_Files)
              & External.Mismatches (Folder, External.Windows_8_Files)
              & External.Mismatches (Folder, External.Windows_ASF_Files)
              & External.Mismatches (Folder, External.Windows_Encoder_Files)
              & External.Mismatches (Folder, External.Windows_Sizes_Files)
              & External.Mismatches (Folder, External.Windows_X8_Files)
              & External.Mismatches (Folder, External.Windows_Phone_Files)
         else "missing at " & Folder);
   begin
      Check (Bad = "", "Windows Media files (run fetch_vectors): " & Bad);
      if Bad = "" then
         Check_Foreign (Folder, External.Windows_Streams, Seeks => 12);
         declare
            R : Readers.Reader;
            S : Status_Code;
         begin
            Readers.Open_File (R, Folder & "/wmv_drm.wmv", Readers.Default_Options, Defaults, S);
            Check_Status (S, Protected_Content, "a protected file is refused");
         end;
      end if;
   end Windows_Files;

   ------------------------------------------------------------------------------------------------------------
   --  Every container that is claimed for a format

   procedure Containers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      type Kind_List is array (Positive range <>) of Container_Kind;

      --  The pictures of a file in each of Kinds.
      procedure Check_Kinds (File_Path, Tag : String; Codec : Codec_Id; Kinds : Kind_List) is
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
         for Kind of Kinds loop
            Check_File
              ((case Kind is
                   when AVI => AVI_Of (Packets, Tag, Width, Height),
                   when Matroska => Matroska_Of (Packets, Tag, Width, Height),
                   when MP4 => QuickTime_Of (Packets, Tag, Width, Height, Brand => "isom"),
                   when others => QuickTime_Of (Packets, Tag, Width, Height)), Kind);
         end loop;
      end Check_Kinds;

      procedure Check_Format (File_Path, Tag : String; Codec : Codec_Id) is
      begin
         Check_Kinds (File_Path, Tag, Codec, [AVI, Matroska, QuickTime]);
      end Check_Format;
   begin
      Check_Format ("fixtures/coded/mpeg4_simple.avi", "XVID", MPEG4_Part2);
      Check_Format ("fixtures/coded/h263_baseline.3gp", "H263", H263);
      Check_Format ("fixtures/coded/sorenson_h263.avi", "FLV1", Sorenson_H263);
      Check_Format ("fixtures/coded/microsoft_v2.avi", "MP42", MS_MPEG4_V2);
      Check_Format ("fixtures/coded/microsoft_v3.avi", "DIV3", MS_MPEG4_V3);
      Check_Format ("fixtures/coded/mpeg1_simple.avi", "MPG1", MPEG1_Video);
      Check_Format ("fixtures/coded/mpeg2_fields.mkv", "MPG2", MPEG2_Video);
      if Build_Options.Patented then
         Check_Kinds ("fixtures/coded/prores_hq.mov", "apch", Videolib.ProRes, [MP4, Matroska, QuickTime]);
         Check_Kinds ("fixtures/coded/prores_4444_alpha8.mov", "ap4h", Videolib.ProRes, [MP4, QuickTime]);
         Check_Kinds ("fixtures/coded/dnxhr_hqx.mov", "AVdh", VC3, [AVI, MP4, Matroska, QuickTime]);
         Check_Kinds ("fixtures/coded/dnxhr_sq.mkv", "AVdn", VC3, [AVI, MP4, Matroska, QuickTime]);
      end if;
      --  VP3, VP6 and Screen Video: the pictures of fetched and generated files in the other containers.
      declare
         Folder : constant String := "fixtures/external/" & External.Flash_Directory;
      begin
         if Ada.Directories.Exists (Folder & "/vp31.avi")
           and then Ada.Directories.Exists (Folder & "/interlaced32x32.avi")
         then
            Check_Format (Folder & "/vp31.avi", "VP31", VP3);
            Check_Kinds (Folder & "/interlaced32x32.avi", "VP62", VP6, [AVI, Matroska]);
         else
            Check (False, "VP3 and VP6 files are missing (run fetch_vectors)");
         end if;
      end;
      --  No encoder writes the first version any more.
      if Ada.Directories.Exists ("fixtures/external/" & External.MPEG4_Directory & "/mpg4.avi") then
         Check_Format ("fixtures/external/" & External.MPEG4_Directory & "/mpg4.avi", "MPG4", MS_MPEG4_V1);
      else
         Check (False, "MPEG-4 files are missing (run fetch_vectors)");
      end if;
   end Containers;

   ------------------------------------------------------------------------------------------------------------
   --  Seeks, thumbnails, playback

   procedure Check_Seeks
     (Data : Byte_Array; Want : Picture_Vectors.Vector; Label : String; Most : Positive := Positive'Last)
   is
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
      for Turn in 1 .. Positive'Min (2 * Count, Most) loop
         declare
            I : constant Positive :=
              (if Most < 2 * Count then 1 + 7_919 * Turn mod Count
               elsif Turn <= Count then Count + 1 - Turn else 1 + 5 * Turn mod Count);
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
      for Item of Coded.Cases when Playable (Item) loop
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
      for Item of Coded.Cases when Playable (Item) loop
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
      for Item of Coded.Cases when Playable (Item) loop
         if Item.Name.all in "xvid_packed.avi" | "h263_baseline.3gp" | "microsoft_v3.avi" | "mpeg1_odd.mkv"
                             | "mpeg2_fields.mkv" | "wmv2.wmv" | "ts_mpeg2_wrap.ts" | "ps_mpeg1.mpg" | "es_mpeg2.m2v"
                             | "vp9_pq.webm" | "vp9_hlg.mp4"
         then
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
         elsif Item.Name (1 .. 5) = "mpeg1" then "MPG1"
         elsif Item.Kind = Coded.MPEG12 then "MPG2"
         elsif Item.Name (1 .. 12) = "microsoft_v2" then "MP42"
         else "DIV3");
   begin
      for Item of Coded.Cases when Item.Kind not in Coded.Windows .. Coded.Full_Studio loop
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

   --  Profiles that are refused, damage at chosen places, and frames shown for three fields.
   procedure Changed_Headers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Whole  : constant Data_Vectors.Vector := Packets_Of (Load ("fixtures/coded/mpeg2_simple.avi"));
      Woven  : constant Data_Vectors.Vector := Packets_Of (Load ("fixtures/coded/mpeg2_fields.mkv"));
      Old    : constant Data_Vectors.Vector := Packets_Of (Load ("fixtures/coded/mpeg1_simple.avi"));
      First  : constant Byte_Array := Whole (1);

      --  Decoding with another first packet.
      function Outcome_Of (Data : Byte_Array; Tag : String := "MPG2") return Status_Code is
         Packets : Data_Vectors.Vector := (if Tag = "MPG2" then Whole else Old);
      begin
         Packets.Replace_Element (1, Data);
         return Decode (AVI_Of (Packets, Tag, 128, 96)).Status;
      end Outcome_Of;

      Sequence : constant Byte_Offset := Place_Of (First, 16#B5#, 1);
      Coding   : constant Byte_Offset := Place_Of (First, 16#B5#, 8);
      Row_3    : constant Byte_Offset := Place_Of (First, 3);
      Row_4    : constant Byte_Offset := Place_Of (First, 4);
      Changed  : Byte_Array := First;
   begin
      Check (Sequence > 0 and then Coding > 0 and then Row_3 > 0 and then Row_4 > Row_3, "the headers are there");
      Check_Status (Outcome_Of (First), Ok, "unchanged");

      --  chroma_format 3.
      Changed (Sequence + 5) := Changed (Sequence + 5) or 6;
      Check_Status (Outcome_Of (Changed), Unsupported_Feature, "4:4:4 is refused");

      --  A scalable extension, for each scalable mode, after the sequence extension's ten bytes.
      for Mode in Byte range 0 .. 3 loop
         Check_Status
           (Outcome_Of (First (First'First .. Sequence + 9) & Byte_Array'[0, 0, 1, 16#B5#, 16#50# + 4 * Mode, 0, 0, 0]
                        & First (Sequence + 10 .. First'Last)),
            Unsupported_Feature, "scalable mode" & Mode'Image & " is refused");
      end loop;

      --  A row missing, cut in the middle, out of the picture; no slice at all; a header cut off.
      Check_Status (Outcome_Of (First (First'First .. Row_3 - 1) & First (Row_4 .. First'Last)), Malformed,
                    "a row is missing");
      Check_Status (Outcome_Of (First (First'First .. (Row_3 + Row_4) / 2) & First (Row_4 .. First'Last)), Malformed,
                    "a slice is cut");
      Changed := First;
      Changed (Row_3 + 3) := 16#90#;
      Check_Status (Outcome_Of (Changed), Malformed, "a slice below the picture");
      Check (Outcome_Of (First (First'First .. Coding + 5)) in Malformed | Truncated, "a cut picture header");
      Check (Outcome_Of (Old (1) (1 .. 40), "MPG1") /= Ok, "MPEG-1 without a slice");

      --  A vector out of the reference, in the first predicted picture: every motion code one of 16 steps.
      declare
         Packets : Data_Vectors.Vector := Whole;
         Data    : Byte_Array := Packets (2);
         P       : constant Byte_Offset := Place_Of (Data, 16#B5#, 8);
      begin
         --  f_code 9 for both forward components.
         Data (P + 4) := 16#89#;
         Data (P + 5) := (Data (P + 5) and 16#0F#) or 16#90#;
         Packets.Replace_Element (2, Data);
         Check_Status (Decode (AVI_Of (Packets, "MPG2", 128, 96)).Status, Malformed, "vectors out of range");
      end;

      --  progressive_frame and repeat_first_field in an interlaced sequence: three fields, 60 ms at 25 frames a second.
      declare
         Packets : Data_Vectors.Vector := Woven;
         R       : Readers.Reader;
         D       : Decoders.Decoder;
         P       : Videolib.Packets.Packet;
         F       : Frames.Frame;
         S       : Status_Code;
         Data    : Byte_Array := Packets (1);
         At_C    : constant Byte_Offset := Place_Of (Data, 16#B5#, 8);
      begin
         Data (At_C + 7) := Data (At_C + 7) or 2;
         Data (At_C + 8) := Data (At_C + 8) or 16#80#;
         Packets.Replace_Element (1, Data);
         Readers.Open_Memory (R, Matroska_Of (Packets, "MPG2", 128, 96), Readers.Default_Options, Defaults, S);
         Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
         for I in 1 .. 4 loop
            Readers.Next_Packet (R, P, S);
            Decoders.Submit (D, P, S);
            Check_Status (S, Ok, "a frame of three fields");
            Decoders.Receive (D, F, S);
            exit when S = Ok;
         end loop;
         Check_Status (S, Ok, "the first frame comes out");
         if S = Ok then
            Check (Frames.Info (F).Duration.Known and then Frames.Info (F).Duration.Value = 60 * Ms,
                   "shown for three fields:" & Frames.Info (F).Duration.Value'Image);
            Check (not Frames.Info (F).Interlaced, "a progressive frame of an interlaced sequence");
         end if;
      end;
   end Changed_Headers;

   --  MPEG-1's D pictures, which hold one value per block and which no encoder at hand writes: one of 32x16, bit by
   --  bit after the syntax of H.262 with Annex D.9.
   procedure Coarse_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function To_Bytes (Bits : String) return Byte_Array is
         Result : Byte_Array (1 .. Byte_Offset ((Bits'Length + 7) / 8)) := [others => 0];
      begin
         for I in Bits'Range loop
            if Bits (I) = '1' then
               Result (Byte_Offset ((I - Bits'First) / 8) + 1) :=
                 Result (Byte_Offset ((I - Bits'First) / 8) + 1) + 2 ** (7 - (I - Bits'First) mod 8);
            end if;
         end loop;
         return Result;
      end To_Bytes;

      --  32 wide, 16 high, square samples, 25 a second; bit rate, marker, buffer size, no matrices.
      Sequence : constant Byte_Array :=
        [0, 0, 1, 16#B3#]
        & To_Bytes ("000000100000" & "000000010000" & "0001" & "0011" & "111111111111111111" & "1" & "0000000001"
                    & "000");
      --  Temporal reference, type 4, delay.
      Header   : constant Byte_Array :=
        [0, 0, 1, 0] & To_Bytes ("0000000000" & "100" & "1111111111111111" & "0");
      --  Quantizer 1. Each macroblock: address 1, type, four blocks of Y, one of Cb and Cr, end. The first Y is 5
      --  above 128 and Cb 1 above, the second macroblock's first Y 2 below the last one and its Cr 3 below.
      Slice    : constant Byte_Array :=
        [0, 0, 1, 1]
        & To_Bytes ("00001" & "0"
                    & "1" & "1" & "101" & "101" & "100" & "100" & "100" & "01" & "1" & "00" & "1"
                    & "1" & "1" & "01" & "01" & "100" & "100" & "100" & "00" & "10" & "00" & "1");
      Packets  : Data_Vectors.Vector;
      R        : Readers.Reader;
      D        : Decoders.Decoder;
      P        : Videolib.Packets.Packet;
      F        : Frames.Frame;
      S        : Status_Code;

      procedure Check_Plane (Index : Videolib.Pixel_Formats.Plane_Number; Left, Right : Byte) is
         procedure Look (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
         begin
            for Y in 0 .. Layout.Height - 1 loop
               for X in 0 .. Layout.Width - 1 loop
                  Check (Data (Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride) + Byte_Offset (X))
                         = (if X < Layout.Width / 2 then Left else Right),
                         "plane" & Index'Image & " at" & X'Image & Y'Image);
               end loop;
            end loop;
         end Look;
      begin
         Frames.Read_Plane (F, Index, Look'Access);
      end Check_Plane;
   begin
      Packets.Append (Sequence & Header & Slice);
      Readers.Open_Memory (R, AVI_Of (Packets, "MPG1", 32, 16), Readers.Default_Options, Defaults, S);
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
      Readers.Next_Packet (R, P, S);
      Decoders.Submit (D, P, S);
      Check_Status (S, Ok, "a D picture");
      Decoders.Drain (D, S);
      Decoders.Receive (D, F, S);
      Check_Status (S, Ok, "the D picture comes out");
      if S = Ok then
         Check_Plane (1, 133, 131);
         Check_Plane (2, 129, 129);
         Check_Plane (3, 128, 125);
      end if;
   end Coarse_Pictures;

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
         if Item.Name.all in "mpeg4_weighted.mp4" | "h263_baseline.3gp" | "h263_slices.avi" | "microsoft_v3.avi"
                             | "mpeg1_simple.avi" | "mpeg2_422.mov"
         then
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

   ------------------------------------------------------------------------------------------------------------
   --  M25-03: high dynamic range from file to picture

   --  The levels of avc_pq.mp4, which the generated files repeat.
   HDR_Light : constant Videolib.Colour.Light_Metadata :=
     (Mastering => (Known   => True,
                    Red     => (34_000, 16_000),
                    Green   => (13_250, 34_500),
                    Blue    => (7_500, 3_000),
                    White   => (15_635, 16_450),
                    Maximum => 40_000_000,
                    Minimum => 50),
      Content   => (Known => True, Maximum_Content => 1200, Maximum_Average => 300));

   --  A box of 16-bit values, or with 32-bit ones after them.
   type Value_List is array (Positive range <>) of Natural;

   function Values (Short : Value_List; Long : Value_List := [1 .. 0 => 0]) return Videolib_Fixtures.Builder is
      Result : Videolib_Fixtures.Builder;
   begin
      for V of Short loop
         Result.U16_BE (V);
      end loop;
      for V of Long loop
         Result.U32_BE (Interfaces.Unsigned_32 (V));
      end loop;
      return Result;
   end Values;

   --  VP9 in MP4 with a vpcC box and the light levels in the boxes of ISO/IEC 14496-12 or of the VP codec binding.
   function HDR_MP4 (Packets : Data_Vectors.Vector; WebM_Boxes : Boolean) return Byte_Array is
      package F4 renames Videolib_Fixtures.MP4;
      V      : F4.Track_Spec;
      M      : F4.Movie_Spec;
      Extras : Videolib_Fixtures.Builder := F4.VP_Configuration (2, 9, 16, 9, False);
   begin
      if WebM_Boxes then
         Extras.Append
           (F4.Full_Box ("SmDm", 0, 0,
                         Values ([44_564, 20_972, 17_367, 45_220, 9_830, 3_932, 20_493, 21_561],
                                 [4000 * 256, 82])));
         Extras.Append (F4.Full_Box ("CoLL", 0, 0, Values ([1200, 300])));
      else
         Extras.Append
           (F4.Box ("mdcv", Values ([13_250, 34_500, 7_500, 3_000, 34_000, 16_000, 15_635, 16_450],
                                    [40_000_000, 50])));
         Extras.Append (F4.Box ("clli", Values ([1200, 300])));
      end if;
      V.Sample_Entry := F4.Visual_Entry ("vp09", 128, 96, Children => Extras);
      for I in 1 .. Packets.Last_Index loop
         V.Samples.Append
           (F4.Sample'(Data => Videolib_Fixtures.AVI.From (Packets (I)), Duration => 40, Sync => I = 1, others => <>));
      end loop;
      M.Tracks.Append (V);
      return Videolib_Fixtures.To_Array (F4.Build (M).File);
   end HDR_MP4;

   --  VP9 in Matroska with the light levels in the Colour element.
   function HDR_Matroska (Packets : Data_Vectors.Vector) return Byte_Array is
      use Videolib_Fixtures;
      use Videolib_Fixtures.Matroska;
      Content : Builder := UInt (Timestamp_Id, 0);
      Levels  : Builder;
      Points  : constant array (Interfaces.Unsigned_32 range 0 .. 9) of Long_Float :=
        [0.68, 0.32, 0.265, 0.69, 0.15, 0.06, 0.3127, 0.329, 4000.0, 0.005];
   begin
      for I in Points'Range loop
         Levels.Append (Float_64 (Interfaces."+" (16#55D1#, I), Points (I)));
      end loop;
      for I in 1 .. Packets.Last_Index loop
         Content.Append (Simple (1, 40 * (I - 1), Videolib_Fixtures.AVI.From (Packets (I)), Key => I = 1));
      end loop;
      return To_Array
        (Header ("webm", Doc_Read => 2)
         & Element
             (Segment_Id,
              Element (Info_Id, UInt (Scale_Id, 1_000_000))
              & Element (Tracks_Id,
                         Element (Track_Entry_Id,
                                  UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                                  & Str (Codec_Id_Id, "V_VP9")
                                  & Element (Video_Id,
                                             UInt (Pixel_Width_Id, 128) & UInt (Pixel_Height_Id, 96)
                                             & Element (Colour_Id,
                                                        UInt (Matrix_Id, 9) & UInt (Range_Id, 1)
                                                        & UInt (Transfer_Id, 16) & UInt (Primaries_Id, 9)
                                                        & UInt (16#55BC#, 1200) & UInt (16#55BD#, 300)
                                                        & Element (16#55D0#, Levels)))))
              & Element (Cluster_Id, Content)));
   end HDR_Matroska;

   procedure HDR_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Imagelib.Byte_Vectors.Vector;
      use type Videolib.Colour.Light_Metadata;
      use type Videolib.Colour.Colour_Primaries;
      use type Videolib.Colour.Matrix_Coefficients;
      use type Videolib.Colour.Transfer_Characteristics;
      use type Videolib.Pixel_Formats.Pixel_Format;
      use type Videolib.Timestamps.Timestamp;

      procedure Check_File
        (Data     : Byte_Array;
         Transfer : Videolib.Colour.Transfer_Characteristics;
         Light    : Videolib.Colour.Light_Metadata;
         Pictures : String;
         Label    : String;
         By_Track : Boolean)
      is
         Got    : constant Outcome := Decode (Data, 4);
         R      : Readers.Reader;
         S      : Status_Code;
         P      : Videolib.Playback.Session;
         F      : Frames.Frame;
         Deep   : Frames.Frame;
         Info   : Frames.Frame_Info;
         Wanted : Imagelib.Image;
         Image  : Imagelib.Image;
         Drawn  : Videolib.Rendering.Render_Report;
         Report : Videolib.Thumbnails.Thumbnail_Report;
      begin
         Check_Status (Got.Status, Ok, Label & ": decoded");
         Check (Got.Whole = Pictures and then Got.Pictures.Last_Index = 13, Label & ": the same pictures");
         Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
         Check (S = Ok and then (not By_Track or else Video_Track (R).Video.Light = Light),
                Label & ": light levels of the track");
         Readers.Close (R);
         Videolib.Playback.Open_Memory (P, Data, S);
         Check_Status (S, Ok, Label & ": open for playback");
         Videolib.Playback.Seek (P, 200 * Ms, Readers.Exact_At_Or_After, F, S);
         Check_Status (S, Ok, Label & ": a later picture");
         if S /= Ok then
            return;
         end if;
         Info := Frames.Info (F);
         Check (Info.Layout.Format = Videolib.Pixel_Formats.YUV420_16, Label & ": 10 bits kept");
         Check (Info.Light = Light, Label & ": light levels of the frame");
         Check (Info.Colour.Transfer = Transfer
                and then Info.Colour.Primaries = Videolib.Colour.BT2020_Primaries
                and then Info.Colour.Matrix = Videolib.Colour.BT2020_NCL_Matrix,
                Label & ": colour " & Info.Colour.Transfer'Image & Info.Colour.Primaries'Image);
         Videolib.Rendering.Render_Deep (F, Deep, Drawn, S);
         Check (S = Ok and then Frames.Info (Deep).Colour.Transfer = Transfer
                and then Frames.Info (Deep).PTS = Info.PTS, Label & ": 16-bit picture");
         Videolib.Rendering.Render (F, Wanted, Drawn, S);
         Check_Status (S, Ok, Label & ": rendered");
         Check (Videolib.Diagnostics.Contains (Drawn.Diagnostics, Videolib.Diagnostics.Render_HDR),
                Label & ": tone mapping reported");
         Videolib.Thumbnails.Extract_Memory
           (Data,
            (Videolib.Thumbnails.Default_Request with delta
               Policy => Videolib.Thumbnails.At_Time, Time => 200 * Ms),
            Image, Report, S);
         Check (S = Ok and then Image.Pixels = Wanted.Pixels, Label & ": the thumbnail is tone mapped alike");
         Check (Videolib.Diagnostics.Contains (Report.Render.Diagnostics, Videolib.Diagnostics.Render_HDR),
                Label & ": and says so");
      end Check_File;

      function Pictures_Of (Name : String) return String is
      begin
         for Item of Coded.Cases loop
            if Item.Name.all = Name then
               return Item.Pictures.all;
            end if;
         end loop;
         return "";
      end Pictures_Of;
      None : constant Videolib.Colour.Light_Metadata := (others => <>);
   begin
      declare
         Source  : constant Byte_Array := Load ("fixtures/coded/vp9_pq.webm");
         Packets : constant Data_Vectors.Vector := Packets_Of (Source);
         Want    : constant String := Pictures_Of ("vp9_pq.webm");
      begin
         Check_File (Source, Videolib.Colour.PQ_Transfer, None, Want, "WebM", True);
         Check_File (HDR_MP4 (Packets, False), Videolib.Colour.PQ_Transfer, HDR_Light, Want, "mdcv and clli", True);
         Check_File (HDR_MP4 (Packets, True), Videolib.Colour.PQ_Transfer, HDR_Light, Want, "SmDm and CoLL", True);
         Check_File (HDR_Matroska (Packets), Videolib.Colour.PQ_Transfer, HDR_Light, Want, "Colour element", True);
      end;
      Check_File (Load ("fixtures/coded/vp9_hlg.mp4"), Videolib.Colour.HLG_Transfer, None,
                  Pictures_Of ("vp9_hlg.mp4"), "HLG in MP4", True);
      if Build_Options.Patented then
         Check_File (Load ("fixtures/coded/avc_pq.mp4"), Videolib.Colour.PQ_Transfer, HDR_Light,
                     Pictures_Of ("avc_pq.mp4"), "H.264 messages", False);
         Check_File (Load ("fixtures/coded/avc_hlg.mkv"), Videolib.Colour.HLG_Transfer, None,
                     Pictures_Of ("avc_hlg.mkv"), "the preferred transfer of H.264", False);
      end if;
   end HDR_Files;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      if Build_Options.Patented then
         Register_Routine (T, Deep_Pictures'Access, "M25-03 10-bit HDR files decode to the pinned pictures");
         Register_Routine (T, HDR_Files'Access,
                           "M25-03 light levels of every container, playback, thumbnails and 16-bit pictures");
      end if;
      Register_Routine (T, MPEG4_Pictures'Access,
                        "M23-01, M23-02 MPEG-4 Part 2, packed B pictures: every picture once, in order, on time");
      Register_Routine (T, H263_Pictures'Access, "M23-03 H.263 and Sorenson H.263: pictures and times");
      Register_Routine (T, MPEG_Pictures'Access,
                        "M14-01, M14-02 MPEG-1 and MPEG-2, 4:2:0 and 4:2:2, frames of fields: pictures and times");
      Register_Routine (T, Foreign_Recordings'Access, "M24-01, M24-02 recordings of broadcasts, discs: pictures, seek");
      Register_Routine (T, Ogg_Pictures'Access, "M28-01 Theora in Ogg and Matroska, VP8 in Ogg: pictures, times");
      Register_Routine (T, Theora_Vectors'Access, "M28-01 Theora test files: pictures, times, seeks");
      Register_Routine (T, Flash_Pictures'Access, "M28-02 Flash video with H.263, H.264 and VP9: pictures and times");
      Register_Routine (T, Flash_Files'Access,
                        "M28-01, M28-02 VP3, VP6, Theora and Flash files of other programs: pictures, times, seeks");
      Register_Routine (T, Stream_Pictures'Access,
                        "M24-01 transport, disc and bare streams: pictures, and times across a wrap");
      Register_Routine (T, Foreign_MPEG'Access,
                        "M14-01, M14-02 streams of other encoders: field pictures, 16x8, dual prime, 4:2:2");
      Register_Routine (T, Coarse_Pictures'Access, "M14-01 D pictures");
      Register_Routine (T, Changed_Headers'Access,
                        "M14-03, M14-04 refused profiles, repeated fields, missing and damaged slices");
      Register_Routine (T, Microsoft_Pictures'Access, "M23-03 Microsoft MPEG-4: pictures and times");
      Register_Routine (T, Studio_Pictures'Access,
                        "M30-01, M30-02 ProRes, DNxHR and MXF: pictures and times");
      Register_Routine (T, Windows_Pictures'Access, "M29-02 Windows Media Video 7 and 8, ASF: pictures and times");
      Register_Routine (T, Studio_Files'Access,
                        "M30-01, M30-02 ProRes, VC-3 and MXF files of other programs: pictures, times, seeks");
      Register_Routine (T, Windows_Files'Access,
                        "M29-01, M29-02 VC-1 and Windows Media files of other encoders: pictures, times, seeks");
      Register_Routine (T, Foreign_Files'Access, "M23-01, M23-02, M23-03 files of other encoders");
      Register_Routine (T, Containers'Access, "M14-03, M23-03, M30-03 AVI, Matroska, MP4 and QuickTime carry them");
      Register_Routine (T, Seeks'Access, "M14-03, M23-03, M24-02, M29-02, M30-02 seeks to every picture");
      Register_Routine (T, False_Marks'Access, "M23-03 seeks in files that mark predicted pictures as sync points");
      Register_Routine (T, Thumbnail_Pictures'Access, "M14-03, M23-03, M29-02 thumbnails");
      Register_Routine (T, Playback_Sessions'Access, "M14-03, M23-02, M23-03 playback shows every picture once");
      Register_Routine (T, Damage'Access,
                        "M14-04, M23-04 damaged packets end with a status, alike on every worker count");
      Register_Routine (T, Resource_Limits'Access, "M14-04, M23-04 limits and cancellation");
   end Register_Tests;

end Videolib.Testing.Test_Coded;

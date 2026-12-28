with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Real_Time;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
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
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Seeking;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.External;
with Videolib_Fixtures.Matroska;

package body Videolib.Testing.Test_VP9 is

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Videolib.Decoders.Decoder_State;
   use type Videolib.Seeking.Position_State;
   use type Videolib.Timestamps.Timestamp;
   use type Videolib.Timestamps.Time_Base;
   use type Videolib.Playback.Playback_State;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Seeking renames Videolib.Seeking;
   package TS renames Videolib.Timestamps;
   package Diag renames Videolib.Diagnostics;
   package External renames Videolib_Fixtures.External;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M15 and M25 VP9"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);
   package Data_Vectors is new Ada.Containers.Indefinite_Vectors (Natural, Byte_Array);
   package Frame_Vectors is new Ada.Containers.Vectors (Positive, Frames.Frame, Frames."=");

   ------------------------------------------------------------------------------------------------------------
   --  The external conformance corpus (docs/TESTING.md).

   --  VIDEOLIB_VP9_VECTORS, or the directory that fetch_vectors fills.
   function Corpus return String is
     (if Ada.Environment_Variables.Exists ("VIDEOLIB_VP9_VECTORS")
      then Ada.Environment_Variables.Value ("VIDEOLIB_VP9_VECTORS")
      else "fixtures/external/" & External.VP9_Directory);

   function Corpus_Ready return Boolean is
     (Ada.Directories.Exists (Corpus) and then External.Mismatches (Corpus, External.VP9_Files) = "");

   --  Fail unless the pinned corpus is present; True when the caller may use it.
   function Require_Corpus return Boolean is
   begin
      Check (Ada.Directories.Exists (Corpus), "VP9 conformance corpus missing at " & Corpus & " (run fetch_vectors)");
      if Ada.Directories.Exists (Corpus) then
         declare
            Bad : constant String := External.Mismatches (Corpus, External.VP9_Files);
         begin
            Check (Bad = "", "VP9 corpus differs from the pinned list: " & Bad);
         end;
      end if;
      return Corpus_Ready;
   end Require_Corpus;

   function Path (Name : String) return String is (Corpus & "/" & Name);

   function Load (File_Path : String) return Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, File_Path);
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
   function Lines (File_Path : String) return String_Vectors.Vector is
      File   : Ada.Text_IO.File_Type;
      Result : String_Vectors.Vector;
   begin
      Ada.Text_IO.Open (File, Ada.Text_IO.In_File, File_Path);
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

   function Digest_Of (Line : String) return String is (Ada.Strings.Fixed.Head (Line, 32));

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

   function Starts (Name, Prefix : String) return Boolean is (Ada.Strings.Fixed.Head (Name, Prefix'Length) = Prefix);

   --  Profiles 1 to 3: other chroma formats, 10 and 12 bits.
   function Is_Profiled (Name : String) return Boolean is
     (Starts (Name, "vp91-2") or else Starts (Name, "vp92-2") or else Starts (Name, "vp93-2"));

   function Is_Stream (Name : String) return Boolean is
     (not Starts (Name, "invalid-")
      and then (Ada.Strings.Fixed.Tail (Name, 5) = ".webm" or else Ada.Strings.Fixed.Tail (Name, 4) = ".ivf"));

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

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

   --  The limits a vector needs: the large-scaling stream is wider than the default Max_Side.
   function Bounds_For (Name : String) return Videolib.Limits.Limit_Set is
     (if Starts (Name, "vp90-2-13-largescaling") then (Defaults with delta Max_Side => 32_768) else Defaults);

   ------------------------------------------------------------------------------------------------------------
   --  Decoding a vector.

   --  Decode one vector and compare every frame digest with its .md5 file. Returns "" or what differs. The digest
   --  covers the cropped picture, so it also fixes the frame size; the size in the .md5 file names is not compared
   --  (libvpx writes the render size there, which differs from the frame size in vp90-2-15-segkey_adpq).
   function Check_Vector (Name : String; Bounds : Videolib.Limits.Limit_Set) return String is
      Want  : constant String_Vectors.Vector := Lines (Path (Name) & ".md5");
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
            elsif Frame_Digest (F) /= Digest_Of (Want (Count)) then
               return "frame" & Count'Image & " (" & Size_Image (F) & ") differs";
            end if;
         end loop;
         return "";
      end Take_Frames;
   begin
      Readers.Open_File (R, Path (Name), Readers.Default_Options, Bounds, S);
      if S /= Ok then
         return "open: " & Status_Image (S);
      end if;
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Bounds, S, Workers => 1);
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
         if Bad /= "" then
            return Bad;
         end if;
      end;
      return (if Count = Natural (Want.Length) then ""
              else "decoded" & Count'Image & " frames, expected" & Want.Length'Image);
   end Check_Vector;

   --  Check every corpus stream that Member accepts; returns the number checked.
   function Check_Vectors (Member : not null access function (Name : String) return Boolean; Label : String)
      return Natural
   is
      Count : Natural := 0;
   begin
      for F of External.VP9_Files loop
         declare
            Name : constant String := F.Name.all;
         begin
            if Is_Stream (Name) and then Member (Name) then
               Count := Count + 1;
               declare
                  Bad : constant String := Check_Vector (Name, Bounds_For (Name));
               begin
                  Check (Bad = "", Label & ": " & Name & ": " & Bad);
               end;
            end if;
         end;
      end loop;
      return Count;
   end Check_Vectors;

   --  The packets of a corpus stream, with the reader's packet information.
   type Packet_Entry is record
      Info : Videolib.Packets.Packet_Info;
   end record;
   package Info_Vectors is new Ada.Containers.Vectors (Positive, Packet_Entry);

   procedure Packets_Of
     (Name : String; Payloads : out Data_Vectors.Vector; Infos : out Info_Vectors.Vector;
      Width, Height : out Natural)
   is
      R : Readers.Reader;
      P : Videolib.Packets.Packet;
      S : Status_Code;
   begin
      Payloads.Clear;
      Infos.Clear;
      Readers.Open_File (R, Path (Name), Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Name & ": open");
      Width := Video_Track (R).Video.Coded_Width;
      Height := Video_Track (R).Video.Coded_Height;
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Payloads.Append (Videolib.Packets.Payload (P));
         Infos.Append (Packet_Entry'(Info => Videolib.Packets.Info (P)));
      end loop;
      Check_Status (S, End_Of_Stream, Name & ": read to the end");
      Readers.Close (R);
   end Packets_Of;

   --  An IVF file of VP9 frames, frame I at time I * Step (time base 1/1000).
   function IVF_Of (Width, Height : Positive; List : Data_Vectors.Vector; Step : Natural := 40) return Byte_Array is
      B : Videolib_Fixtures.Builder;
   begin
      B.Text ("DKIF");
      B.U16_LE (0);
      B.U16_LE (32);
      B.Text ("VP90");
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

   --  The same frames in a Matroska (or WebM) file: one cluster per key frame, SimpleBlocks with the key
   --  flags given, times Millisecond (I), and Cues for every cluster.
   function Matroska_Of
     (Width, Height : Positive; List : Data_Vectors.Vector; Keys : Info_Vectors.Vector; Doc : String;
      Step : Natural := 40) return Byte_Array
   is
      use Videolib_Fixtures;
      use Videolib_Fixtures.Matroska;

      function Seek (Id : U32; Position : Natural) return Builder is
        (Element (Seek_Id, Element (Seek_ID_Id, Id_Bytes (Id)) & UInt (Seek_Pos_Id, U64 (Position), Width => 8)));

      function Is_Key (I : Natural) return Boolean is (Keys (I + 1).Info.Keyframe);

      Tracks : constant Builder :=
        Element (Tracks_Id,
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                          & Str (Codec_Id_Id, "V_VP9")
                          & Element (Video_Id, UInt (Pixel_Width_Id, U64 (Width))
                                               & UInt (Pixel_Height_Id, U64 (Height)))));
      Info : constant Builder :=
        Element (Info_Id,
                 UInt (Scale_Id, 1_000_000) & Float_64 (Duration_Id, Long_Float (Natural (List.Length) * Step)));

      Clusters  : Builder;
      Head_Size : constant Natural := Length (Element (Seek_Head_Id, Seek (Cues_Id, 0), Size_Length => 2));
      Position  : Natural := Head_Size + Length (Info) + Length (Tracks);
      First     : Natural := 0;
      Cues      : Builder;
   begin
      while First < Natural (List.Length) loop
         declare
            Last    : Natural := First;
            Content : Builder := UInt (Timestamp_Id, U64 (First * Step));
         begin
            while Last + 1 < Natural (List.Length) and then not Is_Key (Last + 1) loop
               Last := Last + 1;
            end loop;
            for I in First .. Last loop
               Content.Append (Simple (1, (I - First) * Step, From (List (I)), Key => Is_Key (I)));
            end loop;
            declare
               Cluster : constant Builder := Element (Cluster_Id, Content);
            begin
               Cues.Append
                 (Element (Cue_Point_Id,
                           UInt (Cue_Time_Id, U64 (First * Step))
                           & Element (Cue_Positions_Id,
                                      UInt (Cue_Track_Id, 1) & UInt (Cue_Cluster_Id, U64 (Position), 8))));
               Clusters.Append (Cluster);
               Position := Position + Length (Cluster);
            end;
            First := Last + 1;
         end;
      end loop;
      return To_Array
        (Header (Doc, Doc_Read => 2)
         & Element (Segment_Id,
                    Element (Seek_Head_Id, Seek (Cues_Id, Position), Size_Length => 2) & Info & Tracks & Clusters
                    & Element (Cues_Id, Cues)));
   end Matroska_Of;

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

   --  Decode bytes to the end; the frame digests in order, or the failure.
   procedure Decode_All
     (Data : Byte_Array; Digests : out String_Vectors.Vector; Times : out Data_Vectors.Vector;
      Status : out Status_Code; Label : String)
   is
      R : Readers.Reader;
      D : Decoders.Decoder;
      P : Videolib.Packets.Packet;
      F : Frames.Frame;
      S : Status_Code;

      procedure Take is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Digests.Append (Frame_Digest (F));
            declare
               T : constant Tick := Frame_Time (F);
               B : Videolib_Fixtures.Builder;
            begin
               B.U64_LE (Interfaces.Unsigned_64 (T));
               Times.Append (Videolib_Fixtures.To_Array (B));
            end;
         end loop;
      end Take;
   begin
      Digests.Clear;
      Times.Clear;
      Open_Pair (R, D, Data, Label);
      loop
         Readers.Next_Packet (R, P, Status);
         exit when Status /= Ok;
         Decoders.Submit (D, P, Status);
         exit when Status /= Ok;
         Take;
      end loop;
      if Status = End_Of_Stream then
         Decoders.Drain (D, S);
         Take;
         if S /= Ok then
            Status := S;
         end if;
      end if;
   end Decode_All;

   function Time_Value (Data : Byte_Array) return Tick is
      Value : Interfaces.Unsigned_64 := 0;
      use type Interfaces.Unsigned_64;
   begin
      for I in reverse Data'Range loop
         Value := Value * 256 + Interfaces.Unsigned_64 (Data (I));
      end loop;
      return Tick (Value);
   end Time_Value;

   ------------------------------------------------------------------------------------------------------------
   --  The vector groups. Every stream of the corpus belongs to one of them (checked by the first test).

   --  Key, inter and intra-only frames at every quantizer (index 0 is lossless), skipped blocks.
   function Is_Basic (Name : String) return Boolean is
     (Starts (Name, "vp90-2-00-quantizer-") or else Starts (Name, "vp90-2-16-intra-only")
      or else Starts (Name, "vp90-2-19-skip"));

   --  Frame sizes 2 to 66 and 196 to 226 and odd sizes: every block and transform size, transform selection,
   --  partial superblocks; the delta quantizers.
   function Is_Transform (Name : String) return Boolean is
     ((Starts (Name, "vp90-2-02-size-") and then not Starts (Name, "vp90-2-02-size-lf-"))
      or else Starts (Name, "vp90-2-03-") or else Starts (Name, "vp90-2-11-size-"));

   --  Loop filter sharpness, levels and deltas, segmentation (adaptive quantization, segment features on key
   --  frames), the bilinear and sub-pixel interpolation filters.
   function Is_Filter (Name : String) return Boolean is
     (Starts (Name, "vp90-2-01-sharpness-") or else Starts (Name, "vp90-2-02-size-lf-")
      or else Starts (Name, "vp90-2-06-bilinear") or else Starts (Name, "vp90-2-09-")
      or else Starts (Name, "vp90-2-15-segkey"));

   --  Reference slots and refresh, scaled references (resizing inter frames, the large scaling stream), hidden
   --  and droppable frames, show_existing_frame.
   function Is_Reference (Name : String) return Boolean is
     (Starts (Name, "vp90-2-05-resize") or else Starts (Name, "vp90-2-10-show-existing-frame")
      or else Starts (Name, "vp90-2-12-droppable") or else Starts (Name, "vp90-2-13-largescaling")
      or else Starts (Name, "vp90-2-17-show-existing-frame") or else Starts (Name, "vp90-2-18-resize")
      or else Starts (Name, "vp90-2-21-resize_inter_"));

   --  Tile columns and rows (1 to 64 columns, 4 rows, frame-parallel), resizing with tiles, superframes (big
   --  superframes, spatial layers).
   function Is_Tiled (Name : String) return Boolean is
     (Starts (Name, "vp90-2-07-frame_parallel") or else Starts (Name, "vp90-2-08-tile")
      or else Starts (Name, "vp90-2-14-resize-") or else Starts (Name, "vp90-2-20-big_superframe")
      or else Starts (Name, "vp90-2-22-svc_"));

   --  Streams whose frames use compound prediction (both references of a block), found by inspection of their
   --  headers (reference_select or compound reference mode).
   Compound_Streams : constant array (1 .. 5) of access constant String :=
     [new String'("vp90-2-02-size-66x66.webm"), new String'("vp90-2-07-frame_parallel.webm"),
      new String'("vp90-2-09-lf_deltas.webm"), new String'("vp90-2-10-show-existing-frame2.webm"),
      new String'("vp90-2-15-segkey_adpq.webm")];

   function Is_Compound (Name : String) return Boolean is (for some C of Compound_Streams => C.all = Name);

   ------------------------------------------------------------------------------------------------------------
   --  M15-01

   procedure Basic_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Streams : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for F of External.VP9_Files loop
         if Is_Stream (F.Name.all) then
            Streams := Streams + 1;
            Check (Is_Basic (F.Name.all) or else Is_Transform (F.Name.all) or else Is_Filter (F.Name.all)
                   or else Is_Reference (F.Name.all) or else Is_Tiled (F.Name.all)
                   or else Is_Profiled (F.Name.all),
                   F.Name.all & " belongs to a tested group");
         end if;
      end loop;
      Check (Streams = 315, "the corpus holds 315 streams:" & Streams'Image);
      Check (Check_Vectors (Is_Basic'Access, "key, inter and intra-only") = 68, "68 basic streams");
   end Basic_Vectors;

   procedure Transform_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if Require_Corpus then
         Check (Check_Vectors (Is_Transform'Access, "transforms and sizes") = 139, "139 size streams");
      end if;
   end Transform_Vectors;

   procedure Filter_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if Require_Corpus then
         Check (Check_Vectors (Is_Filter'Access, "segmentation and filters") = 14, "14 filter streams");
      end if;
   end Filter_Vectors;

   procedure Profile_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if Require_Corpus then
         Check (Check_Vectors (Is_Profiled'Access, "profiles 1 to 3") = 11, "11 streams of profiles 1 to 3");
      end if;
   end Profile_Vectors;

   ------------------------------------------------------------------------------------------------------------
   --  M15-02

   procedure Reference_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if not Require_Corpus then
         return;
      end if;
      Check (Check_Vectors (Is_Reference'Access, "references, scaling, hidden frames") = 33, "33 reference streams");
      Check (Check_Vectors (Is_Compound'Access, "compound prediction") = Compound_Streams'Length,
             "every compound stream checked");
      --  The large scaling stream is 20400 samples wide: refused under the default limits.
      declare
         R : Readers.Reader;
         D : Decoders.Decoder;
         P : Videolib.Packets.Packet;
         S : Status_Code;
      begin
         Readers.Open_File (R, Path ("vp90-2-13-largescaling.webm"), Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "large scaling: open");
         Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
         Readers.Next_Packet (R, P, S);
         Decoders.Submit (D, P, S);
         Check_Status (S, Over_Limit, "large scaling beyond Max_Side");
         Check (Diag.Contains (Decoders.Diagnostics (D), Diag.Generic_Limit), "limit reported");
      end;
   end Reference_Vectors;

   Ownership_Streams : constant array (1 .. 4) of access constant String :=
     [new String'("vp90-2-10-show-existing-frame.webm"), new String'("vp90-2-17-show-existing-frame.webm"),
      new String'("vp90-2-16-intra-only.webm"), new String'("vp90-2-22-svc_1280x720_3.ivf")];

   --  Every packet presents at most one picture at the packet's own time; pictures stay intact while later frames
   --  (and the reference slots they came from) are decoded; show_existing_frame pictures are not key frames.
   procedure Ownership_And_Timing (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if not Require_Corpus then
         return;
      end if;
      for Item of Ownership_Streams loop
         declare
            Name   : constant String := Item.all;
            Want   : constant String_Vectors.Vector := Lines (Path (Name) & ".md5");
            R      : Readers.Reader;
            D      : Decoders.Decoder;
            P      : Videolib.Packets.Packet;
            F      : Frames.Frame;
            S      : Status_Code;
            Held   : Frame_Vectors.Vector;
            Shown  : Natural := 0;
            Plain  : Natural := 0;
         begin
            Readers.Open_File (R, Path (Name), Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, Name & ": open");
            Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
            Check_Status (S, Ok, Name & ": configure");
            loop
               Readers.Next_Packet (R, P, S);
               exit when S /= Ok;
               declare
                  Info  : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P);
                  Count : Natural := 0;
               begin
                  Decoders.Submit (D, P, S);
                  Check_Status (S, Ok, Name & ": submit");
                  loop
                     Decoders.Receive (D, F, S);
                     exit when S /= Ok;
                     Count := Count + 1;
                     Held.Append (F);
                     Check (Frames.Info (F).PTS = Info.PTS and then Frames.Info (F).Time_Base = Info.Time_Base,
                            Name & ": frame" & Held.Length'Image & " has its packet's time");
                     if Frames.Info (F).Keyframe then
                        Shown := Shown + 1;
                     else
                        Plain := Plain + 1;
                     end if;
                  end loop;
                  Check (Count <= 1, Name & ": one picture per packet at most");
               end;
            end loop;
            Check_Status (S, End_Of_Stream, Name & ": read to the end");
            Decoders.Drain (D, S);
            Decoders.Receive (D, F, S);
            Check (S /= Ok, Name & ": nothing held back for the drain");
            Check (Natural (Held.Length) = Natural (Want.Length), Name & ": frame count");
            Check (Plain >= 1, Name & ": pictures that are not key frames (inter or shown again)");
            Check (Shown + Plain = Natural (Held.Length), Name & ": every picture counted");
            --  Every picture is still the one decoded, after everything else has been.
            for I in 1 .. Natural'Min (Natural (Held.Length), Natural (Want.Length)) loop
               Check (Frame_Digest (Held (I)) = Digest_Of (Want (I)), Name & ": held frame" & I'Image & " intact");
            end loop;
            Decoders.Close (D);
            Readers.Close (R);
         end;
      end loop;
   end Ownership_And_Timing;

   ------------------------------------------------------------------------------------------------------------
   --  M15-03

   procedure Tile_And_Superframe_Vectors (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if Require_Corpus then
         Check (Check_Vectors (Is_Tiled'Access, "tiles and superframes") = 50, "50 tile and superframe streams");
      end if;
   end Tile_And_Superframe_Vectors;

   --  A superframe index ends the chunk: its last byte, equal to its first, is 110 then the size width minus
   --  one (2 bits) and the frame count minus one (3 bits).
   function Has_Index (Data : Byte_Array) return Boolean is
     (Data'Length > 2 and then Data (Data'Last) / 32 = 2#110#);

   procedure Malformed_Profiles_And_Reset (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Name     : constant String := "vp90-2-02-size-16x10.webm";
      Payloads : Data_Vectors.Vector;
      Infos    : Info_Vectors.Vector;
      Width    : Natural;
      Height   : Natural;

      --  Submit one packet to a fresh decoder after the packets before it; the status of the last submit.
      function Outcome (List : Data_Vectors.Vector; Code : out Boolean; Want_Code : Diag.Diagnostic_Code)
         return Status_Code
      is
         R : Readers.Reader;
         D : Decoders.Decoder;
         P : Videolib.Packets.Packet;
         F : Frames.Frame;
         S : Status_Code := Ok;
      begin
         Open_Pair (R, D, IVF_Of (Width, Height, List), "variant");
         loop
            Readers.Next_Packet (R, P, S);
            exit when S /= Ok;
            Decoders.Submit (D, P, S);
            exit when S /= Ok;
            loop
               Decoders.Receive (D, F, S);
               exit when S /= Ok;
            end loop;
            S := Ok;
         end loop;
         Code := Diag.Contains (Decoders.Diagnostics (D), Want_Code);
         return S;
      end Outcome;

      Want : String_Vectors.Vector;
   begin
      if not Require_Corpus then
         return;
      end if;
      Want := Lines (Path (Name) & ".md5");
      Packets_Of (Name, Payloads, Infos, Width, Height);
      Check (Natural (Payloads.Length) >= 4, "packets read");

      --  A superframe index naming a frame larger than the chunk, and one naming an empty frame.
      for I in Payloads.First_Index .. Payloads.Last_Index loop
         if Has_Index (Payloads (I)) then
            declare
               Data       : constant Byte_Array := Payloads (I);
               Marker     : constant Natural := Natural (Data (Data'Last));
               Size_Bytes : constant Positive := (Marker / 8) mod 4 + 1;
               Number     : constant Positive := Marker mod 8 + 1;
               First_Size : constant Byte_Offset := Data'Last - Byte_Offset (Number * Size_Bytes) - 1;
               Big, Empty : Byte_Array := Data;
               List       : Data_Vectors.Vector;
               Found      : Boolean;
            begin
               Check (Natural (Data (First_Size)) = Marker, "the index starts with its marker");
               for J in 0 .. Size_Bytes - 1 loop
                  Big (First_Size + 1 + Byte_Offset (J)) := 16#FF#;
                  Empty (First_Size + 1 + Byte_Offset (J)) := 0;
               end loop;
               for J in Payloads.First_Index .. I - 1 loop
                  List.Append (Payloads (J));
               end loop;
               List.Append (Big);
               Check_Status (Outcome (List, Found, Diag.Codec_Bad_Bitstream), Malformed, "oversized superframe frame");
               Check (Found, "oversized superframe frame reported");
               List.Replace_Element (List.Last_Index, Empty);
               Check_Status (Outcome (List, Found, Diag.Codec_Bad_Bitstream), Malformed, "empty superframe frame");
               Check (Found, "empty superframe frame reported");
            end;
            exit;
         end if;
      end loop;

      --  Colour configurations that no profile allows, written bit by bit: frame marker 10, the profile (low bit
      --  first, a reserved bit after profile 3), show_existing_frame 0, key frame 0, show_frame 1,
      --  error_resilient_mode 0, the sync code, and color_config.
      declare
         Sync : constant String := "010010011000001101000010";

         procedure Refused (Header : String; Label : String) is
            Key   : Byte_Array := Payloads (Payloads.First_Index);
            List  : Data_Vectors.Vector;
            Found : Boolean;
         begin
            for I in 0 .. Header'Length - 1 loop
               declare
                  At_Byte : constant Byte_Offset := Key'First + Byte_Offset (I / 8);
                  Bit     : constant Byte := 2 ** (7 - I mod 8);
               begin
                  Key (At_Byte) := (Key (At_Byte) and not Bit) or (if Header (Header'First + I) = '1' then Bit else 0);
               end;
            end loop;
            List.Append (Key);
            Check_Status (Outcome (List, Found, Diag.Codec_Bad_Bitstream), Malformed, Label);
            Check (Found, Label & " reported");
         end Refused;
      begin
         Refused ("10" & "111", "the reserved bit after profile 3");
         Refused ("10" & "00" & "0010" & Sync & "111", "sRGB in profile 0");
         Refused ("10" & "10" & "0010" & Sync & "001" & "0" & "11" & "0", "4:2:0 in profile 1");
         Refused ("10" & "10" & "0010" & Sync & "001" & "0" & "10" & "1", "the reserved bit after 4:2:2");
         Refused ("10" & "01" & "0010" & Sync & "0" & "111", "sRGB in profile 2");
         Refused ("10" & "110" & "0010" & Sync & "1" & "111" & "1", "the reserved bit after RGB");
      end;

      --  A wrong frame marker and a broken sync code.
      declare
         Marker, Sync : Byte_Array := Payloads (Payloads.First_Index);
         List         : Data_Vectors.Vector;
         Found        : Boolean;
      begin
         Marker (Marker'First) := Marker (Marker'First) xor 2#1100_0000#;
         Sync (Sync'First + 1) := Sync (Sync'First + 1) xor 16#FF#;
         List.Append (Marker);
         Check_Status (Outcome (List, Found, Diag.Codec_Bad_Bitstream), Malformed, "frame marker");
         Check (Found, "frame marker reported");
         List.Replace_Element (List.First_Index, Sync);
         Check_Status (Outcome (List, Found, Diag.Codec_Bad_Bitstream), Malformed, "sync code");
      end;

      --  Reset: inter frames need their references again; the key frame restores decoding exactly.
      declare
         R : Readers.Reader;
         D : Decoders.Decoder;
         P : Videolib.Packets.Packet;
         F : Frames.Frame;
         S : Status_Code;
         Count : Natural := 0;

         procedure Submit_Packet (Index : Natural; Expect : Status_Code; Label : String) is
            Mem : Readers.Reader;
            Q   : Videolib.Packets.Packet;
            List : Data_Vectors.Vector;
            St   : Status_Code;
         begin
            List.Append (Payloads (Index));
            Readers.Open_Memory (Mem, IVF_Of (Width, Height, List), Readers.Default_Options, Defaults, St);
            Readers.Next_Packet (Mem, Q, St);
            Check_Status (St, Ok, Label & ": packet");
            Decoders.Submit (D, Q, St);
            Check_Status (St, Expect, Label);
            Readers.Close (Mem);
         end Submit_Packet;
      begin
         Open_Pair (R, D, IVF_Of (Width, Height, Payloads), "reset");
         for I in 1 .. 3 loop
            Readers.Next_Packet (R, P, S);
            Decoders.Submit (D, P, S);
            Check_Status (S, Ok, "before reset" & I'Image);
            loop
               Decoders.Receive (D, F, S);
               exit when S /= Ok;
               Count := Count + 1;
            end loop;
         end loop;
         Decoders.Reset (D, S);
         Check_Status (S, Ok, "reset");
         Submit_Packet (Payloads.First_Index + 3, Malformed, "an inter frame after reset");
         Check (Diag.Contains (Decoders.Diagnostics (D), Diag.Codec_Missing_Reference), "missing reference reported");
         Decoders.Reset (D, S);
         Check_Status (S, Ok, "second reset");
         Submit_Packet (Payloads.First_Index, Ok, "the key frame after reset");
         Decoders.Receive (D, F, S);
         Check (S = Ok and then Frame_Digest (F) = Digest_Of (Want (1)), "the key frame decodes exactly again");
         Submit_Packet (Payloads.First_Index + 1, Ok, "the next frame");
         Decoders.Receive (D, F, S);
         Check (S = Ok and then Frame_Digest (F) = Digest_Of (Want (2)), "and the frame after it");
         Check (Count = 3, "three frames before the reset");
      end;
   end Malformed_Profiles_And_Reset;

   --  The invalid streams of the corpus (fuzzed and truncated encodings of every profile) end with a status and
   --  diagnostics, never an exception or a hang; none is refused for its profile.
   procedure Invalid_Streams (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Checked : Natural := 0;
      Refused : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for E of External.VP9_Files loop
         declare
            Name : constant String := E.Name.all;
         begin
            if Starts (Name, "invalid-") and then Ada.Strings.Fixed.Tail (Name, 4) /= ".res" then
               Checked := Checked + 1;
               declare
                  R      : Readers.Reader;
                  D      : Decoders.Decoder;
                  P      : Videolib.Packets.Packet;
                  F      : Frames.Frame;
                  S      : Status_Code;
                  Failed : Boolean := False;
               begin
                  Readers.Open_File (R, Path (Name), Readers.Default_Options, Defaults, S);
                  if S = Ok then
                     Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
                  end if;
                  if S = Ok then
                     loop
                        Readers.Next_Packet (R, P, S);
                        exit when S /= Ok;
                        Decoders.Submit (D, P, S);
                        if S /= Ok then
                           Failed := True;
                           Check (Decoders.State (D) = Decoders.Failed, Name & ": decoder failed");
                           Check (Decoders.Diagnostics (D).Count > 0, Name & ": reported");
                           if S = Unsupported_Profile then
                              Refused := Refused + 1;
                           end if;
                           exit;
                        end if;
                        loop
                           Decoders.Receive (D, F, S);
                           exit when S /= Ok;
                        end loop;
                     end loop;
                  end if;
                  Check (Failed or else S in End_Of_Stream | Malformed | Truncated | Over_Limit | Unsupported_Codec,
                         Name & ": bounded outcome " & Status_Image (S));
               end;
            end if;
         end;
      end loop;
      Check (Checked = 21, "21 invalid streams:" & Checked'Image);
      Check (Refused = 0, "no profile is refused");
   end Invalid_Streams;

   ------------------------------------------------------------------------------------------------------------
   --  M15-04

   --  The three playback inputs: an IVF stream with frame size changes, a WebM stream with show_existing_frame,
   --  and a stream of superframes with hidden and compound-predicted frames rewritten as a Matroska file.
   type Input_Kind is (IVF_Input, WebM_Input, Matroska_Input);

   function Source_Of (Kind : Input_Kind) return String is
     (case Kind is
         when IVF_Input      => "vp90-2-05-resize.ivf",
         when WebM_Input     => "vp90-2-10-show-existing-frame.webm",
         when Matroska_Input => "vp90-2-02-size-66x66.webm");

   function Bytes_Of (Kind : Input_Kind) return Byte_Array is
   begin
      if Kind /= Matroska_Input then
         return Load (Path (Source_Of (Kind)));
      end if;
      declare
         Payloads : Data_Vectors.Vector;
         Infos    : Info_Vectors.Vector;
         Width    : Natural;
         Height   : Natural;
      begin
         Packets_Of (Source_Of (Kind), Payloads, Infos, Width, Height);
         return Matroska_Of (Width, Height, Payloads, Infos, "matroska");
      end;
   end Bytes_Of;

   procedure Playback_Sessions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Playback;
      Ms : constant := 1_000_000;
   begin
      if not Require_Corpus then
         return;
      end if;
      for Kind in Input_Kind loop
         for Mode in Execution_Mode loop
            declare
               Tag     : constant String := Kind'Image & " " & Mode'Image;
               Want    : constant String_Vectors.Vector := Lines (Path (Source_Of (Kind)) & ".md5");
               Data    : constant Byte_Array := Bytes_Of (Kind);
               Digests : String_Vectors.Vector;
               Times   : Data_Vectors.Vector;
               S       : Session;
               C       : aliased Manual_Clock;
               F       : Frames.Frame;
               E       : Event;
               Status  : Status_Code;
               Seen    : Natural := 0;
               Ended   : Boolean := False;
            begin
               --  The linear decode: golden digests and the presentation times.
               Decode_All (Data, Digests, Times, Status, Tag);
               Check_Status (Status, End_Of_Stream, Tag & ": linear decode");
               Check (Natural (Digests.Length) = Natural (Want.Length), Tag & ": linear frame count");
               for I in 1 .. Natural'Min (Natural (Digests.Length), Natural (Want.Length)) loop
                  Check (Digests (I) = Digest_Of (Want (I)), Tag & ": linear frame" & I'Image);
               end loop;

               C.Set (1_000 * Ms);
               Open_Memory (S, Data, Status, (Default_Options with delta Mode => Mode), Time => C'Unchecked_Access);
               Check_Status (Status, Ok, Tag & ": open");
               Play (S, Status);
               Check_Status (Status, Ok, Tag & ": play");
               for Step in 1 .. 20_000 loop
                  loop
                     Next_Event (S, E, Status);
                     exit when Status /= Ok;
                  end loop;
                  --  Asynchronous: let the worker decode the next frame before the clock moves on.
                  declare
                     use type Ada.Real_Time.Time;
                     Limit : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (30);
                  begin
                     while Has_Worker (S) and then Buffer_Depth (S) = 0 and then State (S) in Playing | Buffering
                       and then Ada.Real_Time.Clock < Limit
                     loop
                        delay 0.000_2;
                     end loop;
                  end;
                  Poll (S, F, Status);
                  if Status = Ok then
                     Seen := Seen + 1;
                     Check (Seen <= Natural (Want.Length) and then Frame_Digest (F) = Digest_Of (Want (Seen)),
                            Tag & ": presented frame" & Seen'Image);
                  elsif Status = End_Of_Stream then
                     Ended := True;
                     exit;
                  else
                     C.Advance (Ms);
                  end if;
               end loop;
               Check (Ended and then State (S) = Videolib.Playback.Ended, Tag & ": played to the end");
               Check (Seen = Natural (Want.Length), Tag & ": every frame presented:" & Seen'Image);

               --  Seeks within the session land on the exact pictures.
               for I in Times.First_Index .. Times.Last_Index loop
                  Seek (S, Time_Value (Times (I)), Readers.Exact_At_Or_After, F, Status);
                  Check_Status (Status, Ok, Tag & ": session seek to frame" & Natural'Image (I + 1));
                  if Status = Ok then
                     Check (Frame_Digest (F) = Digest_Of (Want (I + 1)), Tag & ": session seek picture" & I'Image);
                  end if;
               end loop;
               Close (S);
            end;
         end loop;
      end loop;
   end Playback_Sessions;

   procedure Seeking_Modes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if not Require_Corpus then
         return;
      end if;
      for Kind in Input_Kind loop
         declare
            Tag     : constant String := Kind'Image;
            Want    : constant String_Vectors.Vector := Lines (Path (Source_Of (Kind)) & ".md5");
            Data    : constant Byte_Array := Bytes_Of (Kind);
            Digests : String_Vectors.Vector;
            Times   : Data_Vectors.Vector;
            Status  : Status_Code;
            R       : Readers.Reader;
            D       : Decoders.Decoder;
            N       : Seeking.Navigator;
            F       : Frames.Frame;
            Result  : Readers.Seek_Result;
         begin
            Decode_All (Data, Digests, Times, Status, Tag);
            Open_Pair (R, D, Data, Tag);
            Check (Readers.Can_Seek (R), Tag & ": seekable");
            --  Exact seeks to every frame, forwards then backwards, and nearest-frame seeks just after each.
            for Pass in 1 .. 2 loop
               for K in Times.First_Index .. Times.Last_Index loop
                  declare
                     I      : constant Natural := (if Pass = 1 then K else Times.Last_Index - K);
                     Target : constant Tick := Time_Value (Times (I));
                  begin
                     Seeking.Seek_Frame (N, R, D, Target, Readers.Exact_At_Or_After, F, Result, Status);
                     Check_Status (Status, Ok, Tag & ": exact seek to frame" & Natural'Image (I + 1));
                     if Status = Ok then
                        Check (Frame_Digest (F) = Digest_Of (Want (I + 1)), Tag & ": exact picture" & I'Image);
                        Check (Result.Actual = TS.At_Tick (Target) and then Seeking.State (N) = Seeking.At_Frame,
                               Tag & ": exact position" & I'Image);
                     end if;
                     Seeking.Seek_Frame (N, R, D, Target + 1, Readers.Nearest_Frame, F, Result, Status);
                     Check (Status = Ok and then Frame_Digest (F) = Digest_Of (Want (I + 1)),
                            Tag & ": nearest picture" & I'Image);
                  end;
               end loop;
            end loop;
            Seeking.Seek_Frame (N, R, D, Time_Value (Times.Last_Element) + 1_000_000_000, Readers.Exact_At_Or_After,
                                F, Result, Status);
            Check_Status (Status, End_Of_Stream, Tag & ": beyond the end");
            --  The first key frame is a sync point.
            Seeking.Seek_Frame (N, R, D, 0, Readers.Previous_Sync, F, Result, Status);
            Check (Status = Ok and then Frame_Digest (F) = Digest_Of (Want (1)), Tag & ": previous sync at 0");
            Decoders.Close (D);
            Readers.Close (R);
         end;
      end loop;
   end Seeking_Modes;

   procedure Resource_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      function First_Submit (Data : Byte_Array; Bounds : Videolib.Limits.Limit_Set;
                             Token : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
                             Cancel : Boolean := False) return Status_Code
      is
         R : Readers.Reader;
         D : Decoders.Decoder;
         P : Videolib.Packets.Packet;
         S : Status_Code;
      begin
         Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "open");
         Decoders.Configure (D, Video_Track (R), Readers.Container (R), Bounds, S, Token, Workers => 1);
         if S /= Ok then
            return S;
         end if;
         Readers.Next_Packet (R, P, S);
         if Cancel then
            Videolib.Limits.Cancel (Token);
         end if;
         Decoders.Submit (D, P, S);
         if S /= Ok then
            Check (Decoders.State (D) = Decoders.Failed or else S = Cancelled, "decoder stops");
         end if;
         return S;
      end First_Submit;
   begin
      if not Require_Corpus then
         return;
      end if;
      declare
         Data : constant Byte_Array := Load (Path ("vp90-2-03-size-226x226.webm"));
      begin
         Check_Status (First_Submit (Data, Defaults), Ok, "default limits");
         Check_Status (First_Submit (Data, (Defaults with delta Max_Work_Units => 10_000)), Over_Limit, "work units");
         Check_Status (First_Submit (Data, (Defaults with delta Max_Side => 200)), Over_Limit, "side");
         Check_Status (First_Submit (Data, (Defaults with delta Max_Frame_Pixels => 50_000)), Over_Limit, "pixels");
         Check_Status (First_Submit (Data, (Defaults with delta Max_Reference_Frames => 4)), Over_Limit,
                       "eight reference slots");
         Check_Status (First_Submit (Data, (Defaults with delta Max_Session_Memory => 100_000)), Over_Limit,
                       "memory budget");
         Check_Status (First_Submit (Data, Defaults, Videolib.Limits.New_Token, Cancel => True), Cancelled,
                       "cancellation");
      end;
      --  Claims: exactly the verified bindings.
      Check (Videolib.Capabilities.Is_Supported (IVF, VP9), "IVF VP9");
      Check (Videolib.Capabilities.Is_Supported (WebM, VP9), "WebM VP9");
      Check (Videolib.Capabilities.Is_Supported (Matroska, VP9), "Matroska VP9");
      Check (not Videolib.Capabilities.Is_Supported (AVI, VP9), "no AVI VP9 claim");
      Check (Videolib.Capabilities.Verified_Profile (WebM, VP9) /= "", "VP9 profile described");
   end Resource_Limits;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Profile_Vectors'Access, "M25-01 profiles 1 to 3: 4:2:2, 4:4:0, 4:4:4, 10 and 12 bits");
      Register_Routine (T, Basic_Vectors'Access,
                        "M15-01 key, inter and intra-only frames at every quantizer, lossless and skip vectors");
      Register_Routine (T, Transform_Vectors'Access, "M15-01 every block and transform size and delta-q vector");
      Register_Routine (T, Filter_Vectors'Access, "M15-01 segmentation, loop filter and interpolation vectors");
      Register_Routine (T, Reference_Vectors'Access,
                        "M15-02 reference slots, compound prediction, scaled references and hidden frames");
      Register_Routine (T, Ownership_And_Timing'Access, "M15-02 show_existing_frame ownership and timing");
      Register_Routine (T, Tile_And_Superframe_Vectors'Access, "M15-03 tile and superframe vectors");
      Register_Routine (T, Malformed_Profiles_And_Reset'Access,
                        "M15-03 malformed superframe index, impossible colour formats, reset");
      Register_Routine (T, Invalid_Streams'Access, "M15-03 invalid streams end with a bounded status");
      Register_Routine (T, Playback_Sessions'Access, "M15-04 IVF, WebM and Matroska playback to the golden digests");
      Register_Routine (T, Seeking_Modes'Access, "M15-04 exact and nearest seeking to every frame");
      Register_Routine (T, Resource_Limits'Access, "M15-04 resource limits, cancellation and claims");
   end Register_Tests;

end Videolib.Testing.Test_VP9;

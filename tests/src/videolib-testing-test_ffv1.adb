with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Real_Time;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with GNAT.SHA256;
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
with Videolib_Fixtures.FFV1;

package body Videolib.Testing.Test_FFV1 is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Videolib.Seeking.Position_State;
   use type Videolib.Playback.Playback_State;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Seeking renames Videolib.Seeking;
   package TS renames Videolib.Timestamps;
   package Diag renames Videolib.Diagnostics;
   package Oracle renames Videolib_Fixtures.FFV1;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M11 FFV1 version 3"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;
   Ms       : constant := 1_000_000;

   --  Every oracle file is encoded at 25 frames per second.
   function Frame_Tick (Index : Natural) return Tick is (Tick (Index) * 40 * Ms);

   type Bytes_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   type String_Access is access constant String;
   type String_List is array (Positive range <>) of String_Access;

   package Payload_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array);
   package Info_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet_Info, Videolib.Packets."=");

   ------------------------------------------------------------------------------------------------------------
   --  The oracle files.

   --  The tests run in tests/, the files are under the repository's tests/fixtures/ffv1/.
   function Path (Item : Oracle.Case_Info) return String is ("fixtures/ffv1/" & Item.Name.all);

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
         return Result;
      end;
   end Load;

   --  The committed file of a case, checked against its digest; null when missing or different.
   function Oracle_File (Item : Oracle.Case_Info) return Bytes_Access is
   begin
      if not Ada.Directories.Exists (Path (Item)) then
         Check (False, Item.Name.all & " missing");
         return null;
      end if;
      declare
         Data : Bytes_Access := Load (Path (Item));
      begin
         if GNAT.SHA256.Digest (Data.all) /= Item.Digest.all then
            Check (False, Item.Name.all & " differs from its pinned SHA-256");
            Free (Data);
            return null;
         end if;
         return Data;
      end;
   end Oracle_File;

   --  The case whose file name starts with Prefix.
   function Find (Prefix : String) return Oracle.Case_Info is
   begin
      for Item of Oracle.Cases loop
         if Item.Name'Length >= Prefix'Length
           and then Item.Name (Item.Name'First .. Item.Name'First + Prefix'Length - 1) = Prefix
         then
            return Item;
         end if;
      end loop;
      raise Program_Error with "no oracle case " & Prefix;
   end Find;

   --  The format a layout is delivered in, by the rule of docs/SPECIFICATION.md: that of its subsampling, or the next
   --  finer one there is.
   function Expected_Format (Kind : Oracle.Shape) return Pixel_Format is
      use type Oracle.Colour_Model;
      Deep : constant Boolean := Kind.Bits > 8;
   begin
      case Kind.Model is
         when Oracle.Luma_Only =>
            return (if Kind.Alpha then (if Deep then Gray_Alpha_16 else Gray_Alpha_8)
                    else (if Deep then Gray_16 else Gray_8));
         when Oracle.RCT =>
            return (if Kind.Alpha then (if Deep then GBRA_16 else GBRA_8) else (if Deep then GBR_16 else GBR_8));
         when Oracle.YCbCr =>
            if Kind.Alpha then
               return (if Kind.Log2_H = 0 then (if Deep then YUVA444_16 else YUVA444_8)
                       elsif Kind.Log2_V = 0 then (if Deep then YUVA422_16 else YUVA422_8)
                       else (if Deep then YUVA420_16 else YUVA420_8));
            elsif Kind.Log2_H >= 2 and then not Deep and then Kind.Log2_V /= 1 then
               return (if Kind.Log2_V = 0 then YUV411_8 else YUV410_8);
            elsif Kind.Log2_H = 0 then
               return (if Kind.Log2_V = 0 then (if Deep then YUV444_16 else YUV444_8)
                       else (if Deep then YUV440_16 else YUV440_8));
            else
               return (if Kind.Log2_V = 0 then (if Deep then YUV422_16 else YUV422_8)
                       else (if Deep then YUV420_16 else YUV420_8));
            end if;
      end case;
   end Expected_Format;

   --  Whether every sample of F equals the formula of frame Index; the first difference is reported.
   function Exact
     (F : Frames.Frame; Kind : Oracle.Shape; Width, Height : Positive; Index : Natural; Label : String;
      Halved : Boolean := False) return Boolean
   is
      Info : constant Frames.Frame_Info := Frames.Info (F);

      --  With the picture halved into slices, RFC 9043 sections 4.7 and 4.8 leave the last chroma column or row
      --  uncoded when the second half starts between two chroma samples; it then repeats the one before.
      function Last_Coded (Size : Positive; Shift : Natural) return Natural is
         Unit  : constant Positive := 2 ** Shift;
         Start : constant Natural := (if Halved then Size / 2 else 0);
      begin
         return Start / Unit + (Size - Start + Unit - 1) / Unit - 1;
      end Last_Coded;
   begin
      if Info.Layout.Format /= Expected_Format (Kind) or else Info.Layout.Bit_Depth /= Kind.Bits
        or else Info.Visible_Width /= Width or else Info.Visible_Height /= Height
      then
         Check (False, Label & ": format or size " & Info.Layout.Format'Image & Info.Layout.Bit_Depth'Image);
         return False;
      end if;
      for P in 1 .. Plane_Count (Info.Layout.Format) loop
         declare
            Plane  : constant Positive := Positive (P);
            Chroma : constant Boolean := Is_Chroma (Info.Layout.Format, P);
            --  How often a coded chroma sample is repeated.
            Across : constant Positive :=
              (if Chroma then 2 ** (Kind.Log2_H - Chroma_Shift_X (Info.Layout.Format)) else 1);
            Down   : constant Positive :=
              (if Chroma then 2 ** (Kind.Log2_V - Chroma_Shift_Y (Info.Layout.Format)) else 1);
            Last_X : constant Natural := Last_Coded (Width, (if Chroma then Kind.Log2_H else 0));
            Last_Y : constant Natural := Last_Coded (Height, (if Chroma then Kind.Log2_V else 0));

            function Want (X, Y : Natural) return Natural is
              (Oracle.Pixel (Kind, Plane, Natural'Min (Last_X, X / Across), Natural'Min (Last_Y, Y / Down), Index));
         begin
            for Y in 0 .. Info.Layout.Planes (P).Height - 1 loop
               for X in 0 .. Info.Layout.Planes (P).Width - 1 loop
                  if Frames.Sample (F, P, X, Y) /= Want (X, Y) then
                     Check (False, Label & ": plane" & Plane'Image & " sample (" & X'Image & "," & Y'Image
                            & ") is" & Natural'Image (Frames.Sample (F, P, X, Y)) & ", formula"
                            & Natural'Image (Want (X, Y)));
                     return False;
                  end if;
               end loop;
            end loop;
         end;
      end loop;
      return True;
   end Exact;

   function Exact (F : Frames.Frame; Item : Oracle.Case_Info; Index : Natural; Label : String) return Boolean is
     (Exact (F, Oracle.Shape_Of (Item.Kind), Item.Width, Item.Height, Index, Label,
             Halved => Item.Slices = 4));

   function Frame_Time (F : Frames.Frame) return Tick is
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Frames.Info (F).PTS.Value, Frames.Info (F).Time_Base, TS.Nanoseconds, Result, S);
      return (if S = Ok then Result else -1);
   end Frame_Time;

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

   --  The last diagnostic of a decoder, for failure messages.
   function Last_Detail (D : Decoders.Decoder) return String is
      List : constant Diag.Diagnostic_List := Decoders.Diagnostics (D);
   begin
      return (if List.Count = 0 then "(no diagnostic)" else Diag.Detail_Text (List.Items (List.Count)));
   end Last_Detail;

   --  The packets, track and container of an oracle file.
   procedure Packets_Of
     (Data      : Byte_Array;
      Track     : out Videolib.Tracks.Track_Info;
      Container : out Container_Kind;
      Payloads  : out Payload_Vectors.Vector;
      Infos     : out Info_Vectors.Vector)
   is
      R : Readers.Reader;
      P : Videolib.Packets.Packet;
      S : Status_Code;
   begin
      Payloads.Clear;
      Infos.Clear;
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, "open");
      Track := Video_Track (R);
      Container := Readers.Container (R);
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Payloads.Append (Videolib.Packets.Payload (P));
         Infos.Append (Videolib.Packets.Info (P));
      end loop;
      Check_Status (S, End_Of_Stream, "read every packet");
      Readers.Close (R);
   end Packets_Of;

   --  Submit one payload; Got tells whether a frame came out, in F.
   procedure Submit
     (D       : in out Decoders.Decoder;
      Payload : Byte_Array;
      Info    : Videolib.Packets.Packet_Info;
      F       : out Frames.Frame;
      Got     : out Boolean;
      Status  : out Status_Code)
   is
      P : Videolib.Packets.Packet;
      S : Status_Code;
   begin
      Got := False;
      Videolib.Packets.Create (P, Info, Payload, Payload'Length + 1, Status);
      if Status /= Ok then
         return;
      end if;
      Decoders.Submit (D, P, Status);
      if Status = Ok then
         Decoders.Receive (D, F, S);
         Got := S = Ok;
      end if;
   end Submit;

   --  Decode every frame of Data; Exact_Count counts the exact ones.
   procedure Decode_All
     (Data        : Byte_Array;
      Item        : Oracle.Case_Info;
      Exact_Count : out Natural;
      Final       : out Status_Code;
      Detail      : out Ada.Strings.Unbounded.Unbounded_String;
      Bounds      : Videolib.Limits.Limit_Set := Defaults)
   is
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      P     : Videolib.Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;
      Index : Natural := 0;

      procedure Take is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            if Exact (F, Item, Index, Item.Name.all & " frame" & Index'Image) then
               Exact_Count := Exact_Count + 1;
            end if;
            Check (Frame_Time (F) = Frame_Tick (Index), Item.Name.all & ": presentation time of frame" & Index'Image);
            Check (Frames.Info (F).Keyframe = (Index mod Item.GOP = 0), Item.Name.all & ": key flag" & Index'Image);
            Index := Index + 1;
         end loop;
      end Take;
   begin
      Exact_Count := 0;
      Detail := Ada.Strings.Unbounded.Null_Unbounded_String;
      Readers.Open_Memory (R, Data, Readers.Default_Options, Bounds, Final);
      if Final /= Ok then
         return;
      end if;
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Bounds, Final, Workers => 1);
      if Final /= Ok then
         Detail := Ada.Strings.Unbounded.To_Unbounded_String (Last_Detail (D));
         return;
      end if;
      loop
         Readers.Next_Packet (R, P, Final);
         exit when Final /= Ok;
         Decoders.Submit (D, P, Final);
         exit when Final /= Ok;
         Take;
      end loop;
      if Final = End_Of_Stream then
         Decoders.Drain (D, S);
         Take;
      else
         Detail := Ada.Strings.Unbounded.To_Unbounded_String (Last_Detail (D));
      end if;
      Decoders.Close (D);
      Readers.Close (R);
   end Decode_All;

   ------------------------------------------------------------------------------------------------------------
   --  M11-01

   procedure Oracle_Cases (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Coverage is array (Oracle.Layout, Oracle.Coder) of Boolean;
      Seen      : Coverage := [others => [others => False]];
      Slices    : Boolean := False;
      CRCs      : Boolean := False;
      Two_Pass  : Boolean := False;
      Dependent : Boolean := False;
   begin
      for Item of Oracle.Cases loop
         if Item.Kind in Oracle.YUV420 .. Oracle.RGB and then Item.Level = 3 then
            declare
               Data  : Bytes_Access := Oracle_File (Item);
               Count : Natural;
               Final : Status_Code;
               Why   : Ada.Strings.Unbounded.Unbounded_String;
            begin
               if Data /= null then
                  Decode_All (Data.all, Item, Count, Final, Why);
                  Check_Status (Final, End_Of_Stream,
                                Item.Name.all & ": decoded to the end " & Ada.Strings.Unbounded.To_String (Why));
                  Check (Count = Item.Frames,
                         Item.Name.all & ": exact frames" & Count'Image & " of" & Item.Frames'Image);
                  if Final = End_Of_Stream and then Count = Item.Frames then
                     Seen (Item.Kind, Item.Entropy) := True;
                     Slices := Slices or else Item.Slices > 1;
                     CRCs := CRCs or else Item.Slice_CRC;
                     Two_Pass := Two_Pass or else Item.Two_Pass;
                     Dependent := Dependent or else Item.GOP > 1;
                  end if;
                  Free (Data);
               end if;
            end;
         end if;
      end loop;
      --  Every required sample layout and every entropy mode, with slices, CRCs, coded initial states and
      --  non-key frames among them.
      for Kind in Oracle.Layout range Oracle.YUV420 .. Oracle.RGB loop
         Check ((for some C in Oracle.Coder => Seen (Kind, C)), Kind'Image & " verified");
      end loop;
      for C in Oracle.Coder loop
         Check (Seen (Oracle.YUV420, C) or else Seen (Oracle.YUV422, C) or else Seen (Oracle.YUV444, C)
                or else Seen (Oracle.Gray, C), C'Image & " verified on YCbCr");
         Check (Seen (Oracle.RGB, C), C'Image & " verified on RGB");
      end loop;
      Check (Slices and then CRCs and then Two_Pass and then Dependent,
             "multiple slices, slice CRCs, initial states and non-key frames verified");
   end Oracle_Cases;

   ------------------------------------------------------------------------------------------------------------
   --  M11-02

   --  The slice footer length of a file: 8 bytes with slice CRCs, 3 without.
   function Footer (Item : Oracle.Case_Info) return Byte_Offset is (if Item.Slice_CRC then 8 else 3);

   --  The size of the last slice of a frame, from its footer.
   function Last_Slice_Size (Payload : Byte_Array; Item : Oracle.Case_Info) return Byte_Offset is
      F : constant Byte_Offset := Payload'Last + 1 - Footer (Item);
   begin
      return Byte_Offset (Payload (F)) * 65_536 + Byte_Offset (Payload (F + 1)) * 256 + Byte_Offset (Payload (F + 2));
   end Last_Slice_Size;

   procedure Slices_And_State (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Prefix of String_List'(new String'("ffv1_yuv420_range_crc_slices4"),
                                 new String'("ffv1_rgb_rice_crc_slices4"),
                                 new String'("ffv1_yuv420_rice_crc_slices4_gop4"),
                                 new String'("ffv1_yuv422_custom_crc_slices6"),
                                 new String'("ffv1_yuv444_rice_large_slices9"))
      loop
         declare
            Item      : constant Oracle.Case_Info := Find (Prefix.all);
            Data      : Bytes_Access := Oracle_File (Item);
            Track     : Videolib.Tracks.Track_Info;
            Container : Container_Kind;
            Payloads  : Payload_Vectors.Vector;
            Infos     : Info_Vectors.Vector;
            D         : Decoders.Decoder;
            F         : Frames.Frame;
            Got       : Boolean;
            S         : Status_Code;
            Tag       : constant String := Item.Name.all;

            --  Submit packet Index (from 0) as it is.
            procedure Send (Index : Natural) is
            begin
               Submit (D, Payloads (Index + 1), Infos (Index + 1), F, Got, S);
            end Send;

            --  Submit Replaced in place of packet Index.
            procedure Send (Index : Natural; Replaced : Byte_Array) is
            begin
               Submit (D, Replaced, Infos (Index + 1), F, Got, S);
            end Send;

            --  Packet Index decodes to its exact frame.
            procedure Expect_Exact (Index : Natural; What : String) is
            begin
               Send (Index);
               Check_Status (S, Ok, Tag & ": " & What & " frame" & Index'Image & " " & Last_Detail (D));
               Check (Got and then Exact (F, Item, Index, Tag & ": " & What), Tag & ": " & What & " exact");
            end Expect_Exact;

            procedure Expect_Failure (Want : Status_Code; Code : Diag.Diagnostic_Code; What : String) is
            begin
               Check_Status (S, Want, Tag & ": " & What);
               Check (not Got, Tag & ": " & What & " gives no frame");
               Check (Diag.Contains (Decoders.Diagnostics (D), Code), Tag & ": " & What & " diagnostic "
                      & Last_Detail (D));
               Decoders.Reset (D, S);
               Check_Status (S, Ok, Tag & ": reset after " & What);
            end Expect_Failure;

            Key_Two : constant Natural := Item.GOP;
         begin
            if Data /= null then
               Packets_Of (Data.all, Track, Container, Payloads, Infos);
               Decoders.Configure (D, Track, Container, Defaults, S, Workers => 1);
               Check_Status (S, Ok, Tag & ": configure");

               --  Multiple slices decode in any frame; key frames reset the context state, so decoding
               --  resumes at the second key frame after the first.
               if Item.GOP > 1 then
                  --  A non-key frame first has no state to continue.
                  Send (1);
                  Expect_Failure (Malformed, Diag.Codec_Missing_Reference, "a non-key frame without its key");
                  Expect_Exact (Key_Two, "the next key frame");
                  Expect_Exact (Key_Two + 1, "a dependent frame after it");
                  --  The state of one key frame's sequence does not leak across the next key frame.
                  Decoders.Reset (D, S);
                  Expect_Exact (0, "key frame 0");
                  Expect_Exact (Key_Two, "a key frame skipping the dependent ones");
               end if;

               declare
                  Original : constant Byte_Array := Payloads (1);
                  Size     : constant Byte_Offset := Last_Slice_Size (Original, Item);
               begin
                  --  slice_size beyond the frame start.
                  declare
                     V : Byte_Array := Original;
                     At_F : constant Byte_Offset := V'Last + 1 - Footer (Item);
                  begin
                     V (At_F .. At_F + 2) := [16#FF#, 16#FF#, 16#FF#];
                     Send (0, V);
                     Expect_Failure (Malformed, Diag.Codec_Bad_Bitstream, "slice_size beyond the frame");
                  end;
                  --  A frame missing one slice of the raster.
                  Send (0, Original (Original'First .. Original'Last - Footer (Item) - Size));
                  Expect_Failure (Malformed, Diag.Codec_Bad_Bitstream, "a slice missing");
                  --  A frame without any slice footer.
                  Send (0, Original (Original'First .. Original'First + 1));
                  Expect_Failure (Malformed, Diag.Codec_Bad_Bitstream, "a two-byte frame");
                  if Item.Slice_CRC then
                     --  A damaged slice: its CRC fails.
                     declare
                        V : Byte_Array := Original;
                        I : constant Byte_Offset := V'Last - Footer (Item) - Size / 2;
                     begin
                        V (I) := V (I) xor 16#40#;
                        Send (0, V);
                        Expect_Failure (Integrity_Error, Diag.Codec_Checksum_Mismatch, "a damaged slice");
                        --  The failed key frame leaves no state: the frame after it has no reference.
                        if Item.GOP > 1 then
                           Send (1);
                           Expect_Failure (Malformed, Diag.Codec_Missing_Reference, "a frame after a failed key");
                        end if;
                     end;
                     --  A nonzero error_status.
                     declare
                        V : Byte_Array := Original;
                     begin
                        V (V'Last - 4) := 1;
                        Send (0, V);
                        Expect_Failure (Malformed, Diag.Codec_Bad_Bitstream, "error_status 1");
                     end;
                     --  A damaged footer CRC.
                     declare
                        V : Byte_Array := Original;
                     begin
                        V (V'Last) := V (V'Last) xor 1;
                        Send (0, V);
                        Expect_Failure (Integrity_Error, Diag.Codec_Checksum_Mismatch, "a damaged slice CRC");
                     end;
                  end if;
                  --  And the stream recovers at its first key frame.
                  Expect_Exact (0, "after the failures");
               end;
               Decoders.Close (D);
               Free (Data);
            end if;
         end;
      end loop;
   end Slices_And_State;

   ------------------------------------------------------------------------------------------------------------
   --  M11-03

   --  The frame index a seek mode lands on for Target in a file of Frames frames with key interval GOP, or -1.
   function Expected
     (Target : Tick; Mode : Readers.Seek_Mode; Count : Positive; GOP : Positive) return Integer
   is
      Before, After : Integer := -1;
   begin
      for I in 0 .. Count - 1 loop
         if Frame_Tick (I) < Target then
            Before := I;
         elsif After < 0 then
            After := I;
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
            return (if Target - Frame_Tick (Before) <= Frame_Tick (After) - Target then Before else After);
         when Readers.Previous_Sync =>
            declare
               Chosen : Integer := 0;
            begin
               for I in 0 .. Count - 1 loop
                  if I mod GOP = 0 and then Frame_Tick (I) <= Target then
                     Chosen := I;
                  end if;
               end loop;
               return Chosen;
            end;
         when Readers.Next_Sync =>
            for I in 0 .. Count - 1 loop
               if I mod GOP = 0 and then Frame_Tick (I) >= Target then
                  return I;
               end if;
            end loop;
            return -1;
      end case;
   end Expected;

   --  Seek to around every frame of a case in every mode, play it whole, and seek within the session.
   procedure Seek_And_Play (Item : Oracle.Case_Info) is
      use Videolib.Playback;
      Data : Bytes_Access := Oracle_File (Item);
      Tag  : constant String := Item.Name.all;
   begin
      if Data /= null then
         --  Seeking in every mode to around every frame.
         declare
            R      : Readers.Reader;
            D      : Decoders.Decoder;
            N      : Seeking.Navigator;
            F      : Frames.Frame;
            Result : Readers.Seek_Result;
            S      : Status_Code;
         begin
            Readers.Open_Memory (R, Data.all, Readers.Default_Options, Defaults, S);
            Check_Status (S, Ok, Tag & ": open");
            Check (Readers.Can_Seek (R), Tag & ": seekable");
            Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
            Check_Status (S, Ok, Tag & ": configure");
            for Mode in Readers.Seek_Mode loop
               for I in 0 .. Item.Frames - 1 loop
                  for Offset in -1 .. 1 loop
                     declare
                        Target : constant Tick := Tick'Max (0, Frame_Tick (I) + Tick (Offset) * Ms);
                        Want   : constant Integer := Expected (Target, Mode, Item.Frames, Item.GOP);
                        Label  : constant String := Tag & " " & Mode'Image & Target'Image;
                     begin
                        Seeking.Seek_Frame (N, R, D, Target, Mode, F, Result, S);
                        if Want < 0 then
                           Check_Status (S, End_Of_Stream, Label);
                        else
                           Check_Status (S, Ok, Label);
                           if S = Ok then
                              Check (Exact (F, Item, Want, Label), Label & ": frame" & Want'Image);
                              Check (Frame_Time (F) = Frame_Tick (Want), Label & ": time");
                              Check (Seeking.State (N) = Seeking.At_Frame, Label & ": positioned");
                           end if;
                        end if;
                     end;
                  end loop;
               end loop;
            end loop;
            Decoders.Close (D);
            Readers.Close (R);
         end;

         --  A full playback session, then session seeks, each presented frame exact.
         for Mode in Execution_Mode loop
            declare
               S      : Session;
               C      : aliased Manual_Clock;
               F      : Frames.Frame;
               E      : Event;
               Status : Status_Code;
               Seen   : Natural := 0;
               Ended  : Boolean := False;
               Label  : constant String := Tag & " " & Mode'Image;
            begin
               C.Set (1_000 * Ms);
               Open_Memory (S, Data.all, Status, (Default_Options with delta Mode => Mode),
                            Time => C'Unchecked_Access);
               Check_Status (Status, Ok, Label & ": session open");
               Play (S, Status);
               Check_Status (Status, Ok, Label & ": play");
               for Step in 1 .. 20_000 loop
                  loop
                     Next_Event (S, E, Status);
                     exit when Status /= Ok;
                  end loop;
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
                     Check (Seen < Item.Frames and then Exact (F, Item, Seen, Label & ": presented"),
                            Label & ": presented frame" & Seen'Image);
                     Seen := Seen + 1;
                  elsif Status = End_Of_Stream then
                     Ended := True;
                     exit;
                  else
                     C.Advance (Ms);
                  end if;
               end loop;
               Check (Ended and then State (S) = Videolib.Playback.Ended, Label & ": played to the end");
               Check (Seen = Item.Frames, Label & ": every frame presented:" & Seen'Image);
               for I in reverse 0 .. Item.Frames - 1 loop
                  Seek (S, Frame_Tick (I), Readers.Exact_At_Or_After, F, Status);
                  Check_Status (Status, Ok, Label & ": session seek to frame" & I'Image);
                  if Status = Ok then
                     Check (Exact (F, Item, I, Label & ": session seek"), Label & ": session seek" & I'Image);
                  end if;
               end loop;
               Close (S);
            end;
         end loop;
         Free (Data);
      end if;
   end Seek_And_Play;

   procedure Seek_And_Playback (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Prefix of String_List'(new String'("ffv1_yuv420_rice_crc_slices4_gop4"),
                                 new String'("ffv1_yuv422_custom_crc_slices6_gop3"),
                                 new String'("ffv1_rgb_rice_crc_slices4_gop2"),
                                 new String'("ffv1_yuv420_custom_large_twopass_gop2"))
      loop
         Seek_And_Play (Find (Prefix.all));
      end loop;
   end Seek_And_Playback;

   --  Configure a decoder for the track of Base with Codec_Private replaced by Record_Bytes.
   function Configure_With
     (Base   : Videolib.Tracks.Track_Info;
      From   : Container_Kind;
      Bytes  : Byte_Array;
      Detail : out Ada.Strings.Unbounded.Unbounded_String;
      Bounds : Videolib.Limits.Limit_Set := Defaults) return Status_Code
   is
      Track : Videolib.Tracks.Track_Info := Base;
      D     : Decoders.Decoder;
      S     : Status_Code;
   begin
      Track.Codec_Private.Clear;
      for B of Bytes loop
         Track.Codec_Private.Append (B);
      end loop;
      Decoders.Configure (D, Track, From, Bounds, S, Workers => 1);
      Detail := Ada.Strings.Unbounded.To_Unbounded_String (Last_Detail (D));
      Decoders.Close (D);
      return S;
   end Configure_With;

   procedure Invalid_Parameters (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Base_Item : constant Oracle.Case_Info := Find ("ffv1_yuv420_rice_32x24");
      Data      : Bytes_Access := Oracle_File (Base_Item);
      Track     : Videolib.Tracks.Track_Info;
      Container : Container_Kind;
      Payloads  : Payload_Vectors.Vector;
      Infos     : Info_Vectors.Vector;
      Why       : Ada.Strings.Unbounded.Unbounded_String;

      procedure Expect (P : Oracle.Parameters; Want : Status_Code; What : String) is
         Got : constant Status_Code := Configure_With (Track, Container, Oracle.Configuration_Record (P), Why);
      begin
         Check_Status (Got, Want, What & " " & Ada.Strings.Unbounded.To_String (Why));
         if Want /= Ok then
            Check (Ada.Strings.Unbounded.Length (Why) > 0 and then Ada.Strings.Unbounded.To_String (Why)
                   /= "(no diagnostic)", What & ": reported");
         end if;
      end Expect;

      Valid : constant Oracle.Parameters := (others => <>);
   begin
      if Data = null then
         return;
      end if;
      Packets_Of (Data.all, Track, Container, Payloads, Infos);

      --  The records the fixture encoder builds are accepted in every supported layout.
      Expect (Valid, Ok, "4:2:0");
      Expect ((Valid with delta Log2_V => 0), Ok, "4:2:2");
      Expect ((Valid with delta Log2_H => 0, Log2_V => 0), Ok, "4:4:4");
      Expect ((Valid with delta Chroma_Planes => False, Log2_H => 0, Log2_V => 0), Ok, "gray");
      Expect ((Valid with delta Colorspace => 1, Log2_H => 0, Log2_V => 0), Ok, "RGB");
      Expect ((Valid with delta Coder_Type => 0), Ok, "Golomb-Rice");
      Expect ((Valid with delta Coder_Type => 2), Ok, "a custom transition table");
      Expect ((Valid with delta Set_Count => 2, Num_H => 2, Num_V => 2, EC => 1, Intra => 1), Ok,
              "two table sets, four slices, CRCs and intra");
      Expect ((Valid with delta Bits => 0), Ok, "bits_per_raw_sample 0 (8)");
      Expect ((Valid with delta Bits => 10), Ok, "10-bit");
      Expect ((Valid with delta Bits => 16), Ok, "16-bit");
      Expect ((Valid with delta Extra_Plane => True), Ok, "an alpha plane");
      Expect ((Valid with delta Log2_H => 2, Log2_V => 0), Ok, "4:1:1");

      --  Unsupported versions, depths and layouts are explicit.
      Expect ((Valid with delta Version => 0), Malformed, "version 0 with a configuration record");
      Expect ((Valid with delta Version => 1), Malformed, "version 1 with a configuration record");
      Expect ((Valid with delta Version => 2), Unsupported_Profile, "version 2");
      Expect ((Valid with delta Version => 4), Unsupported_Profile, "version 4");
      Expect ((Valid with delta Micro_Version => 3), Unsupported_Profile, "micro_version 3");
      Expect ((Valid with delta Bits => 7), Unsupported_Profile, "7-bit");
      Expect ((Valid with delta Bits => 17), Unsupported_Profile, "17-bit");
      Expect ((Valid with delta Log2_H => 5), Unsupported_Profile, "a chroma sample for 32 columns");
      Expect ((Valid with delta Colorspace => 2), Unsupported_Profile, "colorspace_type 2");

      --  Invalid parameters are malformed.
      Expect ((Valid with delta Coder_Type => 3), Malformed, "coder_type 3");
      Expect ((Valid with delta Colorspace => 1), Malformed, "RGB with chroma subsampling");
      Expect ((Valid with delta Set_Count => 0), Malformed, "no quantization table set");
      Expect ((Valid with delta Set_Count => 9), Malformed, "nine quantization table sets");
      Expect ((Valid with delta Overlong_Run => True), Malformed, "a table run past 128 entries");
      Expect ((Valid with delta Many_Contexts => True), Malformed, "more than 32768 contexts");
      Expect ((Valid with delta EC => 2), Malformed, "ec 2");
      Expect ((Valid with delta Intra => 2), Malformed, "intra 2");
      Expect ((Valid with delta Num_H => 33), Malformed, "more slice columns than pixels");
      Expect ((Valid with delta Bad_CRC => True), Integrity_Error, "a record CRC mismatch");
      declare
         Good : constant Byte_Array := Oracle.Configuration_Record (Valid);
      begin
         Check_Status (Configure_With (Track, Container, Good (Good'First .. Good'Last - 3), Why), Integrity_Error,
                       "a truncated record");
         Check_Status
           (Configure_With (Track, Container, Good, Why, (Defaults with delta Max_Metadata_Field => 8)), Over_Limit,
            "a record beyond Max_Metadata_Field");
      end;

      --  Without a record the frames have to be of version 0 or 1, whose key frames begin with the parameters.
      declare
         Bare : Videolib.Tracks.Track_Info := Track;
         D    : Decoders.Decoder;
         F    : Frames.Frame;
         Got  : Boolean;
         S    : Status_Code;
      begin
         Bare.Codec_Private.Clear;
         Decoders.Configure (D, Bare, Container, Defaults, S, Workers => 1);
         Check_Status (S, Ok, "no record");
         Submit (D, Payloads (1), Infos (1), F, Got, S);
         Check (S in Malformed | Unsupported_Profile and then not Got, "a version 3 frame without its record: "
                & Status_Image (S));
         Decoders.Close (D);
      end;
      Free (Data);
   end Invalid_Parameters;

   ------------------------------------------------------------------------------------------------------------
   --  M11-04

   type Random is record
      State : Interfaces.Unsigned_64 := 16#FF_0001#;
   end record;

   procedure Draw (G : in out Random; Bound : Positive; Value : out Natural) is
      use type Interfaces.Unsigned_64;
   begin
      G.State := G.State * 6_364_136_223_846_793_005 + 1_442_695_040_888_963_407;
      Value := Natural (Interfaces.Shift_Right (G.State, 33) mod Interfaces.Unsigned_64 (Bound));
   end Draw;

   procedure Bounds_And_Fuzz (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      G        : Random;
      Frames_N : Natural := 0;
      Failures : Natural := 0;
      Why      : Ada.Strings.Unbounded.Unbounded_String;
   begin
      --  Work and size bounds.
      declare
         Item  : constant Oracle.Case_Info := Find ("ffv1_yuv420_rice_crc_slices4_gop4");
         Data  : Bytes_Access := Oracle_File (Item);
         Count : Natural;
         Final : Status_Code;
      begin
         if Data /= null then
            Decode_All (Data.all, Item, Count, Final, Why, (Defaults with delta Max_Work_Units => 500));
            Check_Status (Final, Over_Limit,
                          "Max_Work_Units bounds one frame " & Ada.Strings.Unbounded.To_String (Why));
            Decode_All (Data.all, Item, Count, Final, Why, (Defaults with delta Max_Side => 40));
            Check (Final in Over_Limit | Unsupported_Profile, "Max_Side bounds the frame: " & Status_Image (Final));
            Check (Count = 0, "no frame beyond Max_Side");
            Decode_All (Data.all, Item, Count, Final, Why, (Defaults with delta Max_Frame_Pixels => 1_000));
            Check (Final in Over_Limit | Unsupported_Profile, "Max_Frame_Pixels bounds the frame: "
                   & Status_Image (Final));
            Decode_All (Data.all, Item, Count, Final, Why, (Defaults with delta Max_Session_Memory => 8_000));
            Check (Final in Over_Limit | Out_Of_Memory,
                   "Max_Session_Memory bounds the planes: " & Status_Image (Final));
            Free (Data);
         end if;
      end;

      --  Mutated frames: every slice field, symbol and context index the damage reaches. Each failed packet
      --  is a reported failure, the decoder resets and goes on.
      for Item of Oracle.Cases loop
         begin
            declare
               Data      : Bytes_Access := Oracle_File (Item);
               Track     : Videolib.Tracks.Track_Info;
               Container : Container_Kind;
               Payloads  : Payload_Vectors.Vector;
               Infos     : Info_Vectors.Vector;
               D         : Decoders.Decoder;
               F         : Frames.Frame;
               Got       : Boolean;
               S         : Status_Code;
            begin
               if Data /= null then
                  Packets_Of (Data.all, Track, Container, Payloads, Infos);
                  Decoders.Configure (D, Track, Container, Defaults, S, Workers => 1);
                  Check_Status (S, Ok, Item.Name.all & ": configure");
                  for Round in 1 .. 25 loop
                     for I in Payloads.First_Index .. Payloads.Last_Index loop
                        declare
                           V     : Byte_Array := Payloads (I);
                           Flips : Natural;
                           Pick  : Natural;
                           Mask  : Natural;
                        begin
                           Draw (G, 6, Flips);
                           for K in 0 .. Flips loop
                              Draw (G, V'Length, Pick);
                              Draw (G, 255, Mask);
                              V (V'First + Byte_Offset (Pick)) :=
                                V (V'First + Byte_Offset (Pick)) xor Ada.Streams.Stream_Element (Mask + 1);
                           end loop;
                           if Round mod 5 = 0 then
                              --  Truncated as well.
                              Draw (G, V'Length, Pick);
                              Submit (D, V (V'First .. V'First + Byte_Offset (Pick)), Infos (I), F, Got, S);
                           else
                              Submit (D, V, Infos (I), F, Got, S);
                           end if;
                           if S = Ok then
                              Frames_N := Frames_N + 1;
                           else
                              Check (S in Malformed | Integrity_Error | Unsupported_Feature | Unsupported_Profile
                                       | Over_Limit, Item.Name.all & ": corrupted frame: " & Status_Image (S));
                              Check (Decoders.Diagnostics (D).Count > 0, Item.Name.all & ": a failure is reported");
                              Failures := Failures + 1;
                              Decoders.Reset (D, S);
                              Check_Status (S, Ok, "reset after a failure");
                           end if;
                        end;
                     end loop;
                  end loop;
                  Decoders.Close (D);

                  --  Mutated configuration records with a valid CRC: other table sets, context counts,
                  --  transition tables and slice rasters, against the real frames.
                  for Round in 1 .. (if Track.Codec_Private.Is_Empty then 0 else 30) loop
                     declare
                        Original : Byte_Array (1 .. Byte_Offset (Track.Codec_Private.Length));
                        Pick     : Natural;
                        Mask     : Natural;
                        Value    : Interfaces.Unsigned_32 := 0;
                        T2       : Videolib.Tracks.Track_Info := Track;
                     begin
                        for K in Original'Range loop
                           Original (K) := Track.Codec_Private.Element (Natural (K) - 1);
                        end loop;
                        Draw (G, Original'Length - 4, Pick);
                        Draw (G, 255, Mask);
                        Original (1 + Byte_Offset (Pick)) :=
                          Original (1 + Byte_Offset (Pick)) xor Ada.Streams.Stream_Element (Mask + 1);
                        --  Recompute the CRC over the parameters.
                        for B of Original (1 .. Original'Last - 4) loop
                           declare
                              use type Interfaces.Unsigned_32;
                           begin
                              Value := Value xor Interfaces.Shift_Left (Interfaces.Unsigned_32 (B), 24);
                              for Bit in 1 .. 8 loop
                                 Value := (if (Value and 16#8000_0000#) /= 0
                                           then Interfaces.Shift_Left (Value, 1) xor 16#04C1_1DB7#
                                           else Interfaces.Shift_Left (Value, 1));
                              end loop;
                           end;
                        end loop;
                        declare
                           use type Interfaces.Unsigned_32;
                        begin
                           Original (Original'Last - 3 .. Original'Last) :=
                             [Ada.Streams.Stream_Element (Interfaces.Shift_Right (Value, 24)),
                              Ada.Streams.Stream_Element (Interfaces.Shift_Right (Value, 16) and 255),
                              Ada.Streams.Stream_Element (Interfaces.Shift_Right (Value, 8) and 255),
                              Ada.Streams.Stream_Element (Value and 255)];
                        end;
                        T2.Codec_Private.Clear;
                        for B of Original loop
                           T2.Codec_Private.Append (B);
                        end loop;
                        Decoders.Configure (D, T2, Container, Defaults, S, Workers => 1);
                        if S = Ok then
                           for I in Payloads.First_Index .. Payloads.Last_Index loop
                              Submit (D, Payloads (I), Infos (I), F, Got, S);
                              if S /= Ok then
                                 Check (S in Malformed | Integrity_Error | Unsupported_Feature | Over_Limit,
                                        Item.Name.all & ": frame under a mutated record: " & Status_Image (S));
                                 Check (Decoders.Diagnostics (D).Count > 0, Item.Name.all & ": reported");
                                 Decoders.Reset (D, S);
                              end if;
                           end loop;
                        else
                           Check (S in Malformed | Integrity_Error | Unsupported_Profile | Over_Limit,
                                  Item.Name.all & ": mutated record: " & Status_Image (S));
                           Check (Decoders.Diagnostics (D).Count > 0, Item.Name.all & ": record failure reported");
                        end if;
                        Decoders.Close (D);
                     end;
                  end loop;
                  Free (Data);
               end if;
            end;
         end;
      end loop;
      Check (Frames_N > 0 and then Failures > 0, "corruption gave both frames and reported failures:"
             & Frames_N'Image & Failures'Image);

      --  The capability covers the verified subset only.
      Check (Videolib.Capabilities.Is_Supported (Matroska, FFV1), "Matroska FFV1");
      Check (Videolib.Capabilities.Verified_Profile (Matroska, FFV1) /= "", "FFV1 subset described");
   end Bounds_And_Fuzz;

   ------------------------------------------------------------------------------------------------------------
   --  M27

   procedure Every_Layout (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Seen    : array (Oracle.Layout, 0 .. 3) of Boolean := [others => [others => False]];
      Coders  : array (0 .. 3, Oracle.Coder) of Boolean := [others => [others => False]];
      Payload : Payload_Vectors.Vector;
      Infos   : Info_Vectors.Vector;
   begin
      for Item of Oracle.Cases loop
         declare
            Data      : Bytes_Access := Oracle_File (Item);
            Track     : Videolib.Tracks.Track_Info;
            Container : Container_Kind;
            Count     : Natural;
            Final     : Status_Code;
            Why       : Ada.Strings.Unbounded.Unbounded_String;
         begin
            if Data /= null then
               Packets_Of (Data.all, Track, Container, Payload, Infos);
               Check (Track.Codec_Private.Is_Empty = (Item.Level < 3), Item.Name.all & ": a record from version 3 on");
               Decode_All (Data.all, Item, Count, Final, Why);
               Check_Status (Final, End_Of_Stream,
                             Item.Name.all & ": decoded to the end " & Ada.Strings.Unbounded.To_String (Why));
               Check (Count = Item.Frames, Item.Name.all & ": exact frames" & Count'Image & " of" & Item.Frames'Image);
               if Final = End_Of_Stream and then Count = Item.Frames then
                  Seen (Item.Kind, Item.Level) := True;
                  Coders (Item.Level, Item.Entropy) := True;
               end if;
               Free (Data);
            end if;
         end;
      end loop;
      for Kind in Oracle.Layout loop
         Check (Seen (Kind, 1) and then Seen (Kind, 3), Kind'Image & " verified in versions 1 and 3");
         Check (Oracle.Shape_Of (Kind).Bits > 8 or else Seen (Kind, 0), Kind'Image & " verified in version 0");
      end loop;
      for Level in 0 .. 3 when Level /= 2 loop
         Check ((for all C in Oracle.Coder => Coders (Level, C)), "every coder verified in version" & Level'Image);
      end loop;
   end Every_Layout;

   procedure Unusual_Layouts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Oracle;
      Shapes : constant array (Positive range <>) of Shape :=
        [(Luma_Only, 10, 0, 0, True), (Luma_Only, 16, 0, 0, True), (Luma_Only, 11, 0, 0, False),
         (YCbCr, 13, 1, 1, False), (YCbCr, 15, 1, 0, True), (YCbCr, 10, 2, 0, False), (YCbCr, 16, 2, 2, False),
         (YCbCr, 8, 0, 1, True), (YCbCr, 8, 2, 0, True), (YCbCr, 8, 2, 1, False), (YCbCr, 8, 1, 2, False),
         (YCbCr, 8, 3, 0, False), (YCbCr, 12, 0, 2, False), (YCbCr, 8, 4, 4, False), (YCbCr, 9, 0, 1, True),
         (RCT, 11, 0, 0, False), (RCT, 15, 0, 0, False), (RCT, 15, 0, 0, True), (RCT, 16, 0, 0, True)];
      W : constant := 21;
      H : constant := 13;
   begin
      for Kind of Shapes loop
         for Version in 0 .. 3 when Version /= 2 and then (Version > 0 or else Kind.Bits = 8) loop
            declare
               Track : Videolib.Tracks.Track_Info;
               D     : Decoders.Decoder;
               F     : Frames.Frame;
               Got   : Boolean;
               S     : Status_Code;
               Label : constant String :=
                 "version" & Version'Image & " " & Kind.Model'Image & Kind.Bits'Image & Kind.Log2_H'Image
                 & Kind.Log2_V'Image & " " & Kind.Alpha'Image;
            begin
               Track.Id := 1;
               Track.Kind := Videolib.Tracks.Video_Track;
               Track.Codec := Videolib.FFV1;
               Track.Video.Size_Known := True;
               Track.Video.Coded_Width := W;
               Track.Video.Coded_Height := H;
               if Version = 3 then
                  for B of Configuration_Record (Parameters_Of (Kind)) loop
                     Track.Codec_Private.Append (B);
                  end loop;
               end if;
               Decoders.Configure (D, Track, Matroska, Defaults, S, Workers => 1);
               Check_Status (S, Ok, Label & ": configure " & Last_Detail (D));
               for Index in 0 .. 1 loop
                  Submit (D, Encoded_Frame (Kind, W, H, Index, Version), (Track => 1, others => <>), F, Got, S);
                  Check_Status (S, Ok, Label & ": decode " & Last_Detail (D));
                  Check (Got and then Exact (F, Kind, W, H, Index, Label), Label & ": exact");
               end loop;
               Decoders.Close (D);
            end;
         end loop;
      end loop;

      --  The parameters may change at any key frame of version 0 or 1.
      declare
         Track : Videolib.Tracks.Track_Info;
         D     : Decoders.Decoder;
         F     : Frames.Frame;
         Got   : Boolean;
         S     : Status_Code;
      begin
         Track.Id := 1;
         Track.Kind := Videolib.Tracks.Video_Track;
         Track.Codec := Videolib.FFV1;
         Track.Video.Size_Known := True;
         Track.Video.Coded_Width := W;
         Track.Video.Coded_Height := H;
         Decoders.Configure (D, Track, Matroska, Defaults, S, Workers => 1);
         for Kind of Shapes when Kind.Bits > 8 loop
            Submit (D, Encoded_Frame (Kind, W, H, 0, 1), (Track => 1, others => <>), F, Got, S);
            Check_Status (S, Ok, "changed parameters " & Last_Detail (D));
            Check (Got and then Exact (F, Kind, W, H, 0, "changed parameters"), "exact after changed parameters");
         end loop;
         Decoders.Close (D);
      end;
   end Unusual_Layouts;

   procedure Bindings (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Seen : array (Oracle.Container, Boolean) of Boolean := [others => [others => False]];
   begin
      for Item of Oracle.Cases when Item.Frames >= 6 and then Item.Inside in Oracle.AVI .. Oracle.MP4 loop
         declare
            Data      : Bytes_Access := Oracle_File (Item);
            Track     : Videolib.Tracks.Track_Info;
            Container : Container_Kind;
            Payloads  : Payload_Vectors.Vector;
            Infos     : Info_Vectors.Vector;
         begin
            if Data /= null then
               Packets_Of (Data.all, Track, Container, Payloads, Infos);
               Check (Container = (case Item.Inside is when Oracle.AVI => AVI, when Oracle.QuickTime => QuickTime,
                                                      when Oracle.MP4 => MP4, when Oracle.Matroska => Matroska),
                      Item.Name.all & ": container " & Container'Image);
               Check (Track.Codec = Videolib.FFV1 and then Track.Support = Ok, Item.Name.all & ": claimed");
               Check (Videolib.Capabilities.Is_Supported (Container, Videolib.FFV1), Item.Name.all & ": advertised");
               Seen (Item.Inside, Item.Level = 3) := True;
               Free (Data);
               Seek_And_Play (Item);
            end if;
         end;
      end loop;
      Check ((for all C in Oracle.AVI .. Oracle.MP4 => Seen (C, True) and then Seen (C, False)),
             "AVI, QuickTime and MP4 with and without a configuration record");
   end Bindings;

   procedure Damaged_Old_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Kind  : constant Oracle.Shape := (Oracle.YCbCr, 10, 1, 0, True);
      Track : Videolib.Tracks.Track_Info;
      D     : Decoders.Decoder;
      F     : Frames.Frame;
      Got   : Boolean;
      S     : Status_Code;
      Good  : constant Byte_Array := Oracle.Encoded_Frame (Kind, 21, 13, 0, 1);

      procedure Refused (Data : Byte_Array; What : String) is
      begin
         Submit (D, Data, (Track => 1, others => <>), F, Got, S);
         Check (S in Malformed | Unsupported_Profile and then not Got, What & ": " & Status_Image (S));
         Check (Decoders.Diagnostics (D).Count > 0, What & ": reported");
         Decoders.Reset (D, S);
      end Refused;
   begin
      Track.Id := 1;
      Track.Kind := Videolib.Tracks.Video_Track;
      Track.Codec := Videolib.FFV1;
      Track.Video.Size_Known := True;
      Track.Video.Coded_Width := 21;
      Track.Video.Coded_Height := 13;
      Decoders.Configure (D, Track, Matroska, Defaults, S, Workers => 1);
      Check_Status (S, Ok, "configure");
      Refused (Good (1 .. 4), "parameters cut off");
      Refused ([1 .. 40 => 0], "a non-key frame first");
      Refused ([1 .. 40 => 16#FF#], "no parameters");
      Refused (Oracle.Encoded_Frame (Kind, 21, 13, 0, 3), "a version 3 frame without its record");
      --  A failed key frame leaves nothing to continue; the next key frame decodes.
      Submit (D, Good, (Track => 1, others => <>), F, Got, S);
      Check (Got and then Exact (F, Kind, 21, 13, 0, "after the failures"), "decoding resumes at a key frame");
      Decoders.Close (D);
   end Damaged_Old_Frames;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Oracle_Cases'Access,
                        "M11-01 every sample layout and entropy mode decodes to the oracle's exact samples");
      Register_Routine (T, Slices_And_State'Access,
                        "M11-02 slices, key and dependent state, CRC and malformed footers");
      Register_Routine (T, Seek_And_Playback'Access, "M11-03 Matroska FFV1 seeking and full playback, exact");
      Register_Routine (T, Invalid_Parameters'Access,
                        "M11-03 invalid parameters, unsupported versions and depths are explicit");
      Register_Routine (T, Bounds_And_Fuzz'Access,
                        "M11-04 work bounds, fuzzed slices and records, capability for the verified subset");
      Register_Routine (T, Every_Layout'Access,
                        "M27-01 versions 0, 1 and 3 at every depth and subsampling, with and without alpha, exact");
      Register_Routine (T, Unusual_Layouts'Access,
                        "M27-01 layouts FFmpeg has no format for, and parameters that change");
      Register_Routine (T, Bindings'Access, "M27-02 AVI, QuickTime and MP4: seeks and playback, exact");
      Register_Routine (T, Damaged_Old_Frames'Access, "M27-02 damaged frames of versions without slices");
   end Register_Tests;

end Videolib.Testing.Test_FFV1;

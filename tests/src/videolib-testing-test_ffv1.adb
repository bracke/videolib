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

   function Expected_Format (Kind : Oracle.Layout) return Pixel_Format is
     (case Kind is
         when Oracle.YUV420 => YUV420_8,
         when Oracle.YUV422 => YUV422_8,
         when Oracle.YUV444 => YUV444_8,
         when Oracle.Gray   => Gray_8,
         when others        => GBR_8);

   --  Whether every sample of F equals the formula of frame Index; the first difference is reported.
   function Exact (F : Frames.Frame; Item : Oracle.Case_Info; Index : Natural; Label : String) return Boolean is
      Info : constant Frames.Frame_Info := Frames.Info (F);
   begin
      if Info.Layout.Format /= Expected_Format (Item.Kind) or else Info.Visible_Width /= Item.Width
        or else Info.Visible_Height /= Item.Height
      then
         Check (False, Label & ": format or size " & Info.Layout.Format'Image);
         return False;
      end if;
      for P in 1 .. Plane_Count (Info.Layout.Format) loop
         declare
            Plane : constant Positive := Positive (P);
         begin
            for Y in 0 .. Oracle.Plane_Height (Item.Kind, Plane, Item.Height) - 1 loop
               for X in 0 .. Oracle.Plane_Width (Item.Kind, Plane, Item.Width) - 1 loop
                  if Frames.Sample (F, P, X, Y) /= Oracle.Pixel (Item.Kind, Plane, X, Y, Index) then
                     Check (False, Label & ": plane" & Plane'Image & " sample (" & X'Image & "," & Y'Image
                            & ") is" & Natural'Image (Frames.Sample (F, P, X, Y)) & ", formula"
                            & Natural'Image (Oracle.Pixel (Item.Kind, Plane, X, Y, Index)));
                     return False;
                  end if;
               end loop;
            end loop;
         end;
      end loop;
      return True;
   end Exact;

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
         if Oracle.Supported (Item.Kind) and then Item.Level = 3 then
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

   procedure Seek_And_Playback (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Playback;
   begin
      for Prefix of String_List'(new String'("ffv1_yuv420_rice_crc_slices4_gop4"),
                                 new String'("ffv1_yuv422_custom_crc_slices6_gop3"),
                                 new String'("ffv1_rgb_rice_crc_slices4_gop2"),
                                 new String'("ffv1_yuv420_custom_large_twopass_gop2"))
      loop
         declare
            Item : constant Oracle.Case_Info := Find (Prefix.all);
            Data : Bytes_Access := Oracle_File (Item);
            Tag  : constant String := Item.Name.all;
         begin
            if Data /= null then
               --  Matroska seeking in every mode to around every frame.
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
         end;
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

      --  Unsupported versions, depths and layouts are explicit.
      Expect ((Valid with delta Version => 2), Unsupported_Profile, "version 2");
      Expect ((Valid with delta Version => 4), Unsupported_Profile, "version 4");
      Expect ((Valid with delta Micro_Version => 3), Unsupported_Profile, "micro_version 3");
      Expect ((Valid with delta Bits => 10), Unsupported_Profile, "10-bit");
      Expect ((Valid with delta Bits => 16), Unsupported_Profile, "16-bit");
      Expect ((Valid with delta Extra_Plane => True), Unsupported_Profile, "a transparency plane");
      Expect ((Valid with delta Log2_H => 2, Log2_V => 0), Unsupported_Profile, "4:1:1");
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
         Check_Status (Configure_With (Track, Container, Good (Good'First .. Good'First - 1), Why), Unsupported_Profile,
                       "no record (version 0 or 1)");
         Check_Status
           (Configure_With (Track, Container, Good, Why, (Defaults with delta Max_Metadata_Field => 8)), Over_Limit,
            "a record beyond Max_Metadata_Field");
      end;

      --  The oracle's refused files: 4:1:1, 10-bit, a transparency plane and version 1.
      for Prefix of String_List'(new String'("ffv1_yuv411"), new String'("ffv1_yuv420p10"),
                                 new String'("ffv1_yuva420"), new String'("ffv1_version1"))
      loop
         declare
            Item  : constant Oracle.Case_Info := Find (Prefix.all);
            File  : Bytes_Access := Oracle_File (Item);
            Count : Natural;
            Final : Status_Code;
         begin
            if File /= null then
               Decode_All (File.all, Item, Count, Final, Why);
               Check_Status (Final, Unsupported_Profile, Item.Name.all & " " & Ada.Strings.Unbounded.To_String (Why));
               Check (Count = 0, Item.Name.all & ": no frame");
               Free (File);
            end if;
         end;
      end loop;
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
         if Oracle.Supported (Item.Kind) and then Item.Level = 3 then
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
                              Check (S in Malformed | Integrity_Error | Unsupported_Feature | Over_Limit,
                                     Item.Name.all & ": corrupted frame: " & Status_Image (S));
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
                  for Round in 1 .. 30 loop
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
         end if;
      end loop;
      Check (Frames_N > 0 and then Failures > 0, "corruption gave both frames and reported failures:"
             & Frames_N'Image & Failures'Image);

      --  The capability covers the verified subset only.
      Check (Videolib.Capabilities.Is_Supported (Matroska, FFV1), "Matroska FFV1");
      Check (Videolib.Capabilities.Verified_Profile (Matroska, FFV1) /= "", "FFV1 subset described");
      Check (not Videolib.Capabilities.Is_Supported (AVI, FFV1), "no AVI FFV1 claim");
      Check (not Videolib.Capabilities.Is_Supported (MP4, FFV1), "no MP4 FFV1 claim");
   end Bounds_And_Fuzz;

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
   end Register_Tests;

end Videolib.Testing.Test_FFV1;

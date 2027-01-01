with Ada.Strings.Unbounded;
with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Unchecked_Deallocation;
with GNAT.MD5;
with Imagelib;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Copying;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Outputs;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Seeking;
with Videolib.Thumbnails;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Testing.Support;
with Videolib_Fixtures;
with Videolib_Fixtures.AVC;
with Videolib_Fixtures.AVI;
with Videolib_Fixtures.External;
with Videolib_Fixtures.Interop;
with Videolib_Fixtures.Matroska;
with Videolib_Fixtures.MP4;

package body Videolib.Testing.Test_AVC is

   use Videolib.Testing.Support;
   use type Ada.Containers.Count_Type;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;
   use type Videolib.Decoders.Decoder_State;
   use type Videolib_Fixtures.External.AVC_Group;

   package Readers renames Videolib.Readers;
   package Decoders renames Videolib.Decoders;
   package Frames renames Videolib.Frames;
   package Packets renames Videolib.Packets;
   package Seeking renames Videolib.Seeking;
   package TS renames Videolib.Timestamps;
   package External renames Videolib_Fixtures.External;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M13 AVC restricted subset"));

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);
   package Data_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, Byte_Array);
   package Tick_Vectors is new Ada.Containers.Vectors (Positive, Tick);

   type Name_List is array (Positive range <>) of External.Name_Access;
   type Tick_List is array (Positive range <>) of Tick;

   --  Small streams with B pictures and I pictures that are not IDR pictures; CAVLC, then CABAC.
   Grouped : constant String_Vectors.Vector := ["CANL4_SVA_B.264", "CABA3_SVA_B.264"];

   --  Without and with B pictures.
   AVI_Streams : constant String_Vectors.Vector := ["CANL2_SVA_B.264", "CANL4_SVA_B.264"];

   --  Different sizes, profiles, sample formats and depths, frames and fields.
   Changing : constant String_Vectors.Vector :=
     ["CANL4_SVA_B.264", "Hi422FR13_SONY_B.264", "MIDR_MW_D.264", "FRExt_MMCO4_Sony_B.264", "MR6_BT_B.h264",
      "Hi422FR10_SONY_B.264", "CABA3_SVA_B.264"];

   ------------------------------------------------------------------------------------------------------------
   --  The external conformance corpus (docs/TESTING.md).

   Corpus : constant String := "fixtures/external/" & External.AVC_Directory;

   --  Fail unless the pinned corpus is present; True when the caller may use it.
   function Require_Corpus return Boolean is
      Bad : constant String :=
        (if Ada.Directories.Exists (Corpus)
         then External.Mismatches (Corpus, External.AVC_Files) & External.Mismatches (Corpus, External.AVC_High_Files)
         else "missing at " & Corpus);
   begin
      Check (Bad = "", "AVC conformance corpus (run fetch_vectors): " & Bad);
      return Bad = "";
   end Require_Corpus;

   ------------------------------------------------------------------------------------------------------------
   --  Byte streams.

   function Kind_Of (Header : Byte) return Natural is (Natural (Header) mod 32);

   --  The NAL units of a byte stream, without start codes and trailing zero bytes.
   function Units_Of (Data : Byte_Array) return Data_Vectors.Vector is
      Result : Data_Vectors.Vector;
      First  : Byte_Offset := 0;
      P      : Byte_Offset := Data'First;

      procedure Take (Last : Byte_Offset) is
         Stop : Byte_Offset := Last;
      begin
         while Stop >= First and then Data (Stop) = 0 loop
            Stop := Stop - 1;
         end loop;
         if First > 0 and then Stop >= First then
            Result.Append (Data (First .. Stop));
         end if;
      end Take;
   begin
      while P + 2 <= Data'Last loop
         if Data (P) = 0 and then Data (P + 1) = 0 and then Data (P + 2) = 1 then
            if First > 0 then
               Take (P - 1);
            end if;
            First := P + 3;
            P := P + 3;
         else
            P := P + 1;
         end if;
      end loop;
      if First > 0 then
         Take (Data'Last);
      end if;
      return Result;
   end Units_Of;

   Start_Code : constant Byte_Array := [0, 0, 0, 1];

   --  An access unit: its NAL units, each with a start code.
   --  @field IDR Whether it holds an IDR picture.
   --  @field Intra Whether its first slice is an I slice.
   type Unit_Info is record
      IDR   : Boolean := False;
      Intra : Boolean := False;
   end record;
   package Info_Vectors is new Ada.Containers.Vectors (Positive, Unit_Info);

   --  Whether the first slice of a slice NAL unit is an I slice of macroblock 0: first_mb_in_slice is "1" and
   --  slice_type 2 (011) or 7 (0001000).
   function Is_Intra (Slice : Byte_Array) return Boolean is
     (Slice'Length > 2
      and then (Slice (Slice'First + 1) / 16 = 2#1011# or else Slice (Slice'First + 1) = 2#1000_1000#));

   --  Reads the first bytes of a NAL unit's payload, without its emulation prevention bytes, bit by bit.
   type Head_Reader is record
      Bits  : String (1 .. 512) := [others => '0'];
      Place : Positive := 1;
   end record;

   function Open_Head (Unit : Byte_Array) return Head_Reader is
      Result : Head_Reader;
      Count  : Natural := 0;
      Zeros  : Natural := 0;
   begin
      for B of Unit (Unit'First + 1 .. Unit'Last) loop
         exit when Count = Result.Bits'Last;
         if Zeros >= 2 and then B = 3 then
            Zeros := 0;
         else
            Zeros := (if B = 0 then Zeros + 1 else 0);
            for I in reverse 0 .. 7 loop
               Count := Count + 1;
               Result.Bits (Count) := (if (Natural (B) / 2 ** I) mod 2 = 1 then '1' else '0');
            end loop;
         end if;
      end loop;
      return Result;
   end Open_Head;

   --  Exp-Golomb code number.
   procedure Read_Code (Head : in out Head_Reader; Value : out Natural) is
      Zeros : Natural := 0;
   begin
      while Zeros < 16 and then Head.Bits (Head.Place) = '0' loop
         Zeros := Zeros + 1;
         Head.Place := Head.Place + 1;
      end loop;
      Value := 0;
      for I in 0 .. Zeros loop
         Value := 2 * Value + (if Head.Bits (Head.Place) = '1' then 1 else 0);
         Head.Place := Head.Place + 1;
      end loop;
      Value := Value - 1;
   end Read_Code;

   --  What tells the pictures of a stream apart whose slices may come in any order (a Baseline or Extended one) or
   --  belong to planes that are coded apart: the
   --  lengths of frame_num and pic_order_cnt_lsb, and whether a slice says that it belongs to a field, from its
   --  sequence parameter set.
   type Order_Fields is record
      Any_Order   : Boolean := False;
      Apart       : Boolean := False;
      Number_Bits : Natural := 0;
      Count_Bits  : Natural := 0;
      Has_Fields  : Boolean := False;
   end record;

   function Fields_Of (Set : Byte_Array) return Order_Fields is
      Head  : Head_Reader := Open_Head (Set);
      Value : Natural;
   begin
      return Result : Order_Fields do
         Result.Any_Order := Set (Set'First + 1) in 66 | 88;
         Head.Place := 25;
         Read_Code (Head, Value);
         if Set (Set'First + 1) in 100 | 110 | 122 | 244 | 44 then
            Read_Code (Head, Value);
            if Value = 3 then
               Result.Apart := Head.Bits (Head.Place) = '1';
               Head.Place := Head.Place + 1;
            end if;
            if not Result.Apart then
               return;
            end if;
            --  The depths, qpprime_y_zero_transform_bypass_flag and the absent scaling matrix.
            Read_Code (Head, Value);
            Read_Code (Head, Value);
            Head.Place := Head.Place + 2;
            Result.Any_Order := True;
         end if;
         Read_Code (Head, Value);
         Result.Number_Bits := Value + 4;
         Read_Code (Head, Value);
         if Value = 0 then
            Read_Code (Head, Value);
            Result.Count_Bits := Value + 4;
         elsif Value = 1 then
            --  delta_pic_order_always_zero_flag, two offsets and those of the cycle.
            Head.Place := Head.Place + 1;
            Read_Code (Head, Value);
            Read_Code (Head, Value);
            Read_Code (Head, Value);
            for I in 1 .. Value loop
               Read_Code (Head, Value);
            end loop;
         end if;
         --  The reference frames, gaps_in_frame_num_value_allowed_flag, the size and frame_mbs_only_flag.
         Read_Code (Head, Value);
         Head.Place := Head.Place + 1;
         Read_Code (Head, Value);
         Read_Code (Head, Value);
         Result.Has_Fields := Head.Bits (Head.Place) = '0';
      end return;
   end Fields_Of;

   --  The bit of a slice's payload after pic_order_cnt_lsb, where redundant_pic_cnt goes.
   function Count_Place (Slice : Byte_Array; Fields : Order_Fields) return Positive is
      Head  : Head_Reader := Open_Head (Slice);
      Value : Natural;
   begin
      for I in 1 .. 3 loop
         Read_Code (Head, Value);
      end loop;
      Head.Place := Head.Place + (if Fields.Apart then 2 else 0) + Fields.Number_Bits;
      if Fields.Has_Fields then
         --  field_pic_flag and bottom_field_flag.
         Head.Place := Head.Place + (if Head.Bits (Head.Place) = '1' then 2 else 1);
      end if;
      if Kind_Of (Slice (Slice'First)) = 5 then
         Read_Code (Head, Value);
      end if;
      return Head.Place + Fields.Count_Bits;
   end Count_Place;

   --  nal_ref_idc being zero, the unit type, frame_num, the field, idr_pic_id and pic_order_cnt_lsb of a slice.
   function Picture_Key (Slice : Byte_Array; Fields : Order_Fields) return String is
      Head  : Head_Reader := Open_Head (Slice);
      Value : Natural;
   begin
      for I in 1 .. 3 loop
         Read_Code (Head, Value);
      end loop;
      return Boolean'Image (Natural (Slice (Slice'First)) / 32 = 0) & Kind_Of (Slice (Slice'First))'Image & " "
        & Head.Bits (Head.Place + (if Fields.Apart then 2 else 0) .. Count_Place (Slice, Fields) - 1);
   end Picture_Key;

   --  Split a byte stream of one-picture access units: after a slice, a new one starts at the first of the units
   --  that may precede a picture, and at a slice of macroblock 0, or of another picture where slices may come in any
   --  order.
   procedure Split
     (Data : Byte_Array; Units : out Data_Vectors.Vector; Infos : out Info_Vectors.Vector)
   is
      Current : Videolib_Fixtures.Builder;
      Info    : Unit_Info;
      Seen    : Boolean := False;
      Fields  : Order_Fields;
      Key     : Ada.Strings.Unbounded.Unbounded_String;

      procedure Finish is
      begin
         if Videolib_Fixtures.Length (Current) > 0 then
            Units.Append (Videolib_Fixtures.To_Array (Current));
            Infos.Append (Info);
         end if;
         Current := (others => <>);
         Info := (others => <>);
         Seen := False;
      end Finish;
   begin
      Units.Clear;
      Infos.Clear;
      for Unit of Units_Of (Data) loop
         declare
            Kind : constant Natural := Kind_Of (Unit (Unit'First));
         begin
            if Seen
              and then (Kind in 6 .. 9 | 14 .. 18
                        or else (Kind in 1 | 2 | 5 and then Unit'Length > 1
                                 and then (if Fields.Any_Order
                                           then Ada.Strings.Unbounded."/=" (Key, Picture_Key (Unit, Fields))
                                           else Unit (Unit'First + 1) >= 128)))
            then
               Finish;
            end if;
            if Kind = 7 then
               Fields := Fields_Of (Unit);
            elsif Kind in 1 | 2 | 5 and then Fields.Any_Order then
               Key := Ada.Strings.Unbounded.To_Unbounded_String (Picture_Key (Unit, Fields));
            end if;
            if Kind in 1 .. 5 then
               if not Seen then
                  Info := (IDR => Kind = 5, Intra => Is_Intra (Unit));
               end if;
               Seen := True;
            end if;
            Current.Bytes (Start_Code);
            Current.Bytes (Unit);
         end;
      end loop;
      Finish;
   end Split;

   type Bytes_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   --  Split a corpus stream; the largest does not fit on the stack.
   procedure Split_File
     (Name : String; Units : out Data_Vectors.Vector; Infos : out Info_Vectors.Vector; Folder : String := Corpus) is
      File : Ada.Streams.Stream_IO.File_Type;
      Data : Bytes_Access;
      Last : Byte_Offset;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Folder & "/" & Name);
      Data := new Byte_Array (1 .. Byte_Offset (Ada.Streams.Stream_IO.Size (File)));
      Ada.Streams.Stream_IO.Read (File, Data.all, Last);
      Ada.Streams.Stream_IO.Close (File);
      Split (Data (1 .. Last), Units, Infos);
      Free (Data);
   end Split_File;

   ------------------------------------------------------------------------------------------------------------
   --  Decoding packets of a byte stream.

   function MD5_Of (Context : in out GNAT.MD5.Context; F : Frames.Frame) return String is
      Own : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      procedure Add_Plane (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Row in 0 .. Layout.Height - 1 loop
            declare
               From : constant Byte_Offset := Data'First + Byte_Offset (Byte_Count (Row) * Layout.Stride);
               Line : Byte_Array renames Data (From .. From + Byte_Offset (Layout.Row_Bytes) - 1);
            begin
               GNAT.MD5.Update (Context, Line);
               GNAT.MD5.Update (Own, Line);
            end;
         end loop;
      end Add_Plane;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Frames.Info (F).Layout.Format) loop
         Frames.Read_Plane (F, P, Add_Plane'Access);
      end loop;
      return GNAT.MD5.Digest (Own);
   end MD5_Of;

   function Frame_Digest (F : Frames.Frame) return String is
      Unused : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
   begin
      return MD5_Of (Unused, F);
   end Frame_Digest;

   function AVC_Track (Private_Data : Byte_Array := [1 .. 0 => 0]) return Videolib.Tracks.Track_Info is
      Result : Videolib.Tracks.Track_Info;
   begin
      Result.Kind := Videolib.Tracks.Video_Track;
      Result.Codec := AVC;
      Result.Support := Ok;
      for B of Private_Data loop
         Result.Codec_Private.Append (B);
      end loop;
      return Result;
   end AVC_Track;

   function Packet_Of
     (Data : Byte_Array; Time : Tick := 0; Framing : Packets.Payload_Framing := Packets.Annex_B;
      Key  : Boolean := False) return Packets.Packet
   is
      Result : Packets.Packet;
      S      : Status_Code;
   begin
      Packets.Create (Result,
                      (PTS => TS.At_Tick (Time), DTS => TS.At_Tick (Time), Framing => Framing, Keyframe => Key,
                       others => <>),
                      Data, 2 ** 30, S);
      Check_Status (S, Ok, "packet created");
      return Result;
   end Packet_Of;

   --  What a run of packets decodes to.
   type Outcome is record
      Status  : Status_Code := Ok;
      Digests : String_Vectors.Vector;
      Times   : Tick_Vectors.Vector;
      All_MD5 : String (1 .. 32) := [others => ' '];
      Live    : Byte_Count := 0;
      Peak    : Byte_Count := 0;
      --  Frames with a part that was coded as fields.
      Woven   : Natural := 0;
   end record;

   --  Decode access units From .. To; unit I has the time I. The frames a packet gives are taken at once.
   function Decode
     (Units  : Data_Vectors.Vector; From, To : Natural; Workers : Positive := 1;
      Bounds : Videolib.Limits.Limit_Set := Defaults) return Outcome
   is
      D       : Decoders.Decoder;
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      R       : Outcome;

      procedure Take is
         F : Frames.Frame;
         S : Status_Code;
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            R.Digests.Append (MD5_Of (Context, F));
            R.Times.Append (Frames.Info (F).PTS.Value);
            R.Woven := R.Woven + Boolean'Pos (Frames.Info (F).Interlaced);
         end loop;
      end Take;
   begin
      Decoders.Configure (D, AVC_Track, MP4, Bounds, R.Status, Workers => Workers);
      if R.Status /= Ok then
         return R;
      end if;
      for I in From .. To loop
         Decoders.Submit (D, Packet_Of (Units (I), Tick (I)), R.Status);
         Take;
         exit when R.Status /= Ok;
      end loop;
      if R.Status = Ok then
         Decoders.Drain (D, R.Status);
         Take;
      else
         Check (Decoders.State (D) = Decoders.Failed
                and then (R.Status = Over_Limit or else Decoders.Diagnostics (D).Count > 0),
                "a failed decode is reported");
      end if;
      R.All_MD5 := GNAT.MD5.Digest (Context);
      Decoders.Close (D);
      Decoders.Accounting (D, R.Live, R.Peak);
      return R;
   end Decode;

   function Decode_Stream (Name : String; Workers : Positive := 1) return Outcome is
      Units : Data_Vectors.Vector;
      Infos : Info_Vectors.Vector;
   begin
      Split_File (Name, Units, Infos);
      return Decode (Units, 1, Units.Last_Index, Workers);
   end Decode_Stream;

   ------------------------------------------------------------------------------------------------------------
   --  Conformance groups (M13-02 to M13-04): each stream's whole output against the ITU's decoded pictures.

   --  Part Part of Parts of a group, on one worker for every other stream and on four for the rest.
   procedure Check_Group (Group : External.AVC_Group; Part, Parts : Positive; Want : Positive) is
      Count : Natural := 0;
      Total : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for E of External.AVC_Streams loop
         if E.Group = Group then
            Total := Total + 1;
            if Total mod Parts + 1 = Part then
               Count := Count + 1;
               declare
                  R : constant Outcome := Decode_Stream (E.Name.all, Workers => (if Count mod 2 = 0 then 4 else 1));
               begin
                  Check_Status (R.Status, Ok, E.Name.all & ": decode");
                  Check (R.All_MD5 = E.Digest, E.Name.all & ": differs from the ITU's pictures");
                  Check (R.Live = 0, E.Name.all & ": memory left");
               end;
            end if;
         end if;
      end loop;
      Check (Total = Want, Group'Image & " streams:" & Total'Image);
      Check (Count > 0, "streams in this part");
   end Check_Group;

   procedure Baseline_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Baseline, 1, 2, 35);
   end Baseline_1;

   procedure Baseline_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Baseline, 2, 2, 35);
   end Baseline_2;

   procedure Main_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Main, 1, 3, 42);
   end Main_1;

   procedure Main_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Main, 2, 3, 42);
   end Main_2;

   procedure Main_3 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Main, 3, 3, 42);
   end Main_3;

   procedure High_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_High, 1, 3, 18);
   end High_1;

   procedure High_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_High, 2, 3, 18);
   end High_2;

   procedure High_3 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_High, 3, 3, 18);
   end High_3;

   procedure Interlaced_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Interlaced, 1, 4, 67);
   end Interlaced_1;

   procedure Interlaced_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Interlaced, 2, 4, 67);
   end Interlaced_2;

   procedure Interlaced_3 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Interlaced, 3, 4, 67);
   end Interlaced_3;

   procedure Interlaced_4 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Interlaced, 4, 4, 67);
   end Interlaced_4;

   procedure Deep_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Deep, 1, 2, 20);
   end Deep_1;

   procedure Deep_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Deep, 2, 2, 20);
   end Deep_2;

   procedure Extended_Streams (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Group (External.AVC_Extended, 1, 1, 5);
   end Extended_Streams;

   ------------------------------------------------------------------------------------------------------------
   --  M13-01: parameter sets written bit by bit.

   type Bit_Writer is tagged record
      Bits : Videolib_Fixtures.Builder;
      Held : Natural := 0;
      Used : Natural := 0;
   end record;

   procedure Put (W : in out Bit_Writer; Value : Natural; Count : Natural) is
   begin
      for I in reverse 0 .. Count - 1 loop
         W.Held := W.Held * 2 + (if I < 31 then (Value / 2 ** I) mod 2 else 0);
         W.Used := W.Used + 1;
         if W.Used = 8 then
            W.Bits.U8 (W.Held);
            W.Held := 0;
            W.Used := 0;
         end if;
      end loop;
   end Put;

   --  Unsigned Exp-Golomb (9.1).
   procedure UE (W : in out Bit_Writer; Value : Natural) is
      Length : Natural := 0;
   begin
      while 2 ** (Length + 1) <= Value + 1 loop
         Length := Length + 1;
      end loop;
      Put (W, 0, Length);
      Put (W, Value + 1, Length + 1);
   end UE;

   procedure SE (W : in out Bit_Writer; Value : Integer) is
   begin
      UE (W, (if Value > 0 then 2 * Value - 1 else 2 * (-Value)));
   end SE;

   --  The NAL unit: its header byte, the bits with the stop bit, and emulation prevention (7.4.1).
   function Unit (W : Bit_Writer; Header : Natural) return Byte_Array is
      Full   : Bit_Writer := W;
      Result : Videolib_Fixtures.Builder;
      Zeros  : Natural := 0;
   begin
      Put (Full, 1, 1);
      while Full.Used /= 0 loop
         Put (Full, 0, 1);
      end loop;
      Result.U8 (Header);
      for B of Videolib_Fixtures.To_Array (Full.Bits) loop
         if Zeros >= 2 and then B <= 3 then
            Result.U8 (3);
            Zeros := 0;
         end if;
         Result.U8 (Natural (B));
         Zeros := (if B = 0 then Zeros + 1 else 0);
      end loop;
      return Videolib_Fixtures.To_Array (Result);
   end Unit;

   type VUI_Kind is (No_VUI, Plain_VUI, Full_VUI);

   --  The fields of a sequence parameter set (7.3.2.1.1) that the cases vary.
   type SPS_Spec is record
      Profile     : Natural := 66;
      Constraints : Natural := 16#C0#;
      Level       : Natural := 30;
      Id          : Natural := 0;
      Chroma      : Natural := 1;
      Luma_Depth  : Natural := 0;
      Colour_Depth : Natural := 0;
      Apart       : Boolean := False;
      Bypass      : Boolean := False;
      Num_Bits    : Natural := 0;
      POC_Type    : Natural := 0;
      POC_Bits    : Natural := 2;
      Cycle       : Natural := 1;
      References  : Natural := 1;
      Width       : Natural := 4;
      Height      : Natural := 3;
      Progressive : Boolean := True;
      Crop        : Natural := 0;
      VUI         : VUI_Kind := No_VUI;
      Reorder     : Natural := 0;
      Buffering   : Natural := 1;
   end record;

   function SPS (Item : SPS_Spec) return Byte_Array is
      W : Bit_Writer;

      procedure HRD is
      begin
         UE (W, 1);
         Put (W, 16#24#, 8);
         for I in 1 .. 2 loop
            UE (W, 999);
            UE (W, 1999);
            Put (W, 1, 1);
         end loop;
         Put (W, 23, 5);
         Put (W, 23, 5);
         Put (W, 23, 5);
         Put (W, 24, 5);
      end HRD;
   begin
      Put (W, Item.Profile, 8);
      Put (W, Item.Constraints, 8);
      Put (W, Item.Level, 8);
      UE (W, Item.Id);
      if Item.Profile in 100 | 110 | 122 | 244 then
         UE (W, Item.Chroma);
         if Item.Chroma = 3 then
            Put (W, (if Item.Apart then 1 else 0), 1);
         end if;
         UE (W, Item.Luma_Depth);
         UE (W, Item.Colour_Depth);
         Put (W, (if Item.Bypass then 1 else 0), 1);
         Put (W, 0, 1);
      end if;
      UE (W, Item.Num_Bits);
      UE (W, Item.POC_Type);
      if Item.POC_Type = 0 then
         UE (W, Item.POC_Bits);
      elsif Item.POC_Type = 1 then
         Put (W, 0, 1);
         SE (W, -2);
         SE (W, 1);
         UE (W, Item.Cycle);
         for I in 1 .. Natural'Min (Item.Cycle, 256) loop
            SE (W, 2);
         end loop;
      end if;
      UE (W, Item.References);
      Put (W, 1, 1);
      UE (W, Item.Width - 1);
      UE (W, Item.Height - 1);
      Put (W, (if Item.Progressive then 1 else 0), 1);
      if not Item.Progressive then
         Put (W, 0, 1);
      end if;
      Put (W, 1, 1);
      Put (W, (if Item.Crop > 0 then 1 else 0), 1);
      if Item.Crop > 0 then
         UE (W, 0);
         UE (W, Item.Crop);
         UE (W, 0);
         UE (W, Item.Crop);
      end if;
      Put (W, (if Item.VUI = No_VUI then 0 else 1), 1);
      if Item.VUI /= No_VUI then
         --  Extended_SAR 4:3, overscan, video signal type with colours, chroma location.
         Put (W, 1, 1);
         Put (W, 255, 8);
         Put (W, 4, 16);
         Put (W, 3, 16);
         Put (W, 2#11#, 2);
         Put (W, 1, 1);
         Put (W, 5, 3);
         Put (W, 1, 1);
         Put (W, 1, 1);
         Put (W, 16#01_01#, 16);
         Put (W, 1, 8);
         Put (W, 1, 1);
         UE (W, 1);
         UE (W, 1);
         --  Timing: 1 / 50, whose zero bytes need emulation prevention.
         Put (W, 1, 1);
         Put (W, 1, 32);
         Put (W, 50, 32);
         Put (W, 1, 1);
         for I in 1 .. 2 loop
            Put (W, (if Item.VUI = Full_VUI then 1 else 0), 1);
            if Item.VUI = Full_VUI then
               HRD;
            end if;
         end loop;
         if Item.VUI = Full_VUI then
            Put (W, 0, 1);
         end if;
         Put (W, 0, 1);
         Put (W, 1, 1);
         Put (W, 1, 1);
         UE (W, 0);
         UE (W, 0);
         UE (W, 16);
         UE (W, 16);
         UE (W, Item.Reorder);
         UE (W, Item.Buffering);
      end if;
      return Unit (W, 16#67#);
   end SPS;

   --  The fields of a picture parameter set (7.3.2.2) that the cases vary.
   type PPS_Spec is record
      Id        : Natural := 0;
      Sequence  : Natural := 0;
      Groups    : Natural := 0;
      List_0    : Natural := 0;
      Bi_Mode   : Natural := 0;
      QP        : Integer := 0;
      Chroma_QP : Integer := 0;
      Redundant : Boolean := False;
   end record;

   function PPS (Item : PPS_Spec) return Byte_Array is
      W : Bit_Writer;
   begin
      UE (W, Item.Id);
      UE (W, Item.Sequence);
      Put (W, 0, 2);
      UE (W, Item.Groups);
      if Item.Groups > 0 then
         UE (W, 1);
      end if;
      UE (W, Item.List_0);
      UE (W, 0);
      Put (W, 0, 1);
      Put (W, Item.Bi_Mode, 2);
      SE (W, Item.QP);
      SE (W, 0);
      SE (W, Item.Chroma_QP);
      Put (W, 0, 2);
      Put (W, (if Item.Redundant then 1 else 0), 1);
      return Unit (W, 16#68#);
   end PPS;

   ------------------------------------------------------------------------------------------------------------
   --  M13-10: redundant slices.

   Baseline_Stream : constant String := "BA_MW_D.264";

   --  A NAL unit of Baseline_Stream changed for a parameter set with redundant_pic_cnt_present_flag: the picture
   --  parameter set with that flag, or a slice with the count Redundant in its header.
   function With_Count (Data : Byte_Array; Fields : Order_Fields; Redundant : Natural) return Byte_Array is
      Kind   : constant Natural := Natural (Data (Data'First)) mod 32;
      Bits   : String (1 .. 8 * Data'Length);
      Last   : Natural := 0;
      Zeros  : Natural := 0;
      Place  : Natural;
      Result : Bit_Writer;
   begin
      for B of Data (Data'First + 1 .. Data'Last) loop
         if Zeros >= 2 and then B = 3 then
            Zeros := 0;
         else
            Zeros := (if B = 0 then Zeros + 1 else 0);
            for I in reverse 0 .. 7 loop
               Last := Last + 1;
               Bits (Last) := (if (Natural (B) / 2 ** I) mod 2 = 1 then '1' else '0');
            end loop;
         end if;
      end loop;
      --  Unit adds the stop bit again.
      while Bits (Last) = '0' loop
         Last := Last - 1;
      end loop;
      Last := Last - 1;
      if Kind = 8 then
         Place := Last;
      else
         Place := Count_Place (Data, Fields) - 1;
      end if;
      for I in 1 .. Last loop
         if Kind = 8 and then I = Last then
            Put (Result, 1, 1);
         else
            Put (Result, (if Bits (I) = '1' then 1 else 0), 1);
            if I = Place then
               UE (Result, Redundant);
            end if;
         end if;
      end loop;
      return Unit (Result, Natural (Data (Data'First)));
   end With_Count;

   procedure Redundant_Slices (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type String_Vectors.Vector;
      Units  : Data_Vectors.Vector;
      Infos  : Info_Vectors.Vector;
      Fields : Order_Fields;
      Doubled, Alone : Data_Vectors.Vector;
   begin
      if not Require_Corpus then
         return;
      end if;
      Split_File (Baseline_Stream, Units, Infos);
      for Item of Units loop
         declare
            Both, Second : Videolib_Fixtures.Builder;
         begin
            for U of Units_Of (Item) loop
               if Kind_Of (U (U'First)) = 7 then
                  Fields := Fields_Of (U);
               end if;
               Both.Bytes (Start_Code);
               Second.Bytes (Start_Code);
               if Kind_Of (U (U'First)) in 1 | 5 | 8 then
                  Both.Bytes (With_Count (U, Fields, 0));
               else
                  Both.Bytes (U);
               end if;
               if Kind_Of (U (U'First)) in 1 | 5 then
                  Both.Bytes (Start_Code);
                  Both.Bytes (With_Count (U, Fields, 1));
                  Second.Bytes (With_Count (U, Fields, 1));
               elsif Kind_Of (U (U'First)) = 8 then
                  Second.Bytes (With_Count (U, Fields, 0));
               else
                  Second.Bytes (U);
               end if;
            end loop;
            Doubled.Append (Videolib_Fixtures.To_Array (Both));
            Alone.Append (Videolib_Fixtures.To_Array (Second));
         end;
      end loop;
      declare
         Want : constant Outcome := Decode (Units, 1, Units.Last_Index);
         Got  : constant Outcome := Decode (Doubled, 1, Doubled.Last_Index);
         Lost : constant Outcome := Decode (Alone, 1, Alone.Last_Index);
      begin
         Check_Status (Got.Status, Ok, "a redundant copy of every slice");
         Check (Got.Digests = Want.Digests and then Natural (Want.Digests.Length) = Units.Last_Index,
                "the copies change no picture");
         Check (Lost.Digests.Is_Empty and then Lost.Live = 0, "redundant slices do not stand in for lost ones");
      end;
   end Redundant_Slices;

   ------------------------------------------------------------------------------------------------------------
   --  M13-11 and M13-12: the committed streams of tests/fixtures/avc/ (docs/TESTING.md).

   Samples : constant String := "fixtures/avc";

   function Sample_Units (Name : String) return Data_Vectors.Vector is
      Units : Data_Vectors.Vector;
      Infos : Info_Vectors.Vector;
   begin
      Split_File (Name, Units, Infos, Samples);
      return Units;
   end Sample_Units;

   Switching_Words : constant Name_List := [new String'("partitions"), new String'("avc_si"), new String'("switching")];

   --  Every stream whose name is of the kind asked for, against its oracle, on one worker and on four.
   procedure Check_Samples (Partitions_Or_Switching : Boolean; Want : Positive) is
      Count : Natural := 0;
   begin
      for Item of Videolib_Fixtures.AVC.Cases loop
         if Partitions_Or_Switching
           = (for some Word of Switching_Words =>
                Ada.Strings.Fixed.Index (Item.Name.all, Word.all) > 0)
         then
            Count := Count + 1;
            for Workers in 1 .. 4 loop
               if Workers in 1 | 4 then
                  declare
                     Units : constant Data_Vectors.Vector := Sample_Units (Item.Name.all);
                     R     : constant Outcome := Decode (Units, 1, Units.Last_Index, Workers);
                  begin
                     Check_Status (R.Status, Ok, Item.Name.all & ": decode");
                     Check (Natural (R.Digests.Length) = Videolib_Fixtures.AVC.Frames,
                            Item.Name.all & ": pictures" & R.Digests.Length'Image);
                     Check (R.All_MD5 = Item.Pictures.all, Item.Name.all & ": differs from its oracle, on"
                            & Workers'Image & " workers");
                     Check (R.Live = 0, Item.Name.all & ": memory left");
                     Check ((R.Woven > 0) = Item.Woven,
                            Item.Name.all & ": frames with fields" & R.Woven'Image);
                  end;
               end if;
            end loop;
         end if;
      end loop;
      Check (Count = Want, "streams:" & Count'Image);
   end Check_Samples;

   procedure Full_Chroma_And_Lossless (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Samples (Partitions_Or_Switching => False, Want => 15);
   end Full_Chroma_And_Lossless;

   procedure Partitions_And_Switching (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Samples (Partitions_Or_Switching => True, Want => 5);
   end Partitions_And_Switching;

   --  A NAL unit with its payload bits From .. From + Cut - 1 (counted from 1) replaced by Bits.
   function Edited (Data : Byte_Array; From, Cut : Natural; Bits : String) return Byte_Array is
      Source : String (1 .. 8 * Data'Length);
      Last   : Natural := 0;
      Zeros  : Natural := 0;
      Result : Bit_Writer;

      procedure Copy (Text : String) is
      begin
         for C of Text loop
            Put (Result, (if C = '1' then 1 else 0), 1);
         end loop;
      end Copy;
   begin
      for B of Data (Data'First + 1 .. Data'Last) loop
         if Zeros >= 2 and then B = 3 then
            Zeros := 0;
         else
            Zeros := (if B = 0 then Zeros + 1 else 0);
            for I in reverse 0 .. 7 loop
               Last := Last + 1;
               Source (Last) := (if (Natural (B) / 2 ** I) mod 2 = 1 then '1' else '0');
            end loop;
         end if;
      end loop;
      --  Unit adds the stop bit again.
      while Source (Last) = '0' loop
         Last := Last - 1;
      end loop;
      Copy (Source (1 .. From - 1));
      Copy (Bits);
      Copy (Source (From + Cut .. Last - 1));
      return Unit (Result, Natural (Data (Data'First)));
   end Edited;

   --  A gray stream with every slice sent for each of three planes that are coded apart: each plane is the gray one.
   procedure Planes_Apart (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Units, Tripled : Data_Vectors.Vector;

      type Plane_List is array (Videolib.Pixel_Formats.Plane_Number range <>) of Data_Vectors.Vector;

      --  The planes of every picture.
      procedure Decode_Planes (Data : Data_Vectors.Vector; Planes : out Plane_List; Label : String) is
         D : Decoders.Decoder;
         S : Status_Code;

         procedure Take is
            F : Frames.Frame;
            R : Status_Code;
         begin
            loop
               Decoders.Receive (D, F, R);
               exit when R /= Ok;
               for P in Planes'Range loop
                  declare
                     Layout : constant Videolib.Pixel_Formats.Plane_Layout := Frames.Info (F).Layout.Planes (P);
                     Bytes  : Byte_Array (1 .. Byte_Offset (Layout.Width * Layout.Height));
                  begin
                     Frames.Copy_Plane (F, P, Bytes, Byte_Count (Layout.Width), R);
                     Check_Status (R, Ok, Label & ": plane");
                     Planes (P).Append (Bytes);
                  end;
               end loop;
            end loop;
         end Take;
      begin
         Decoders.Configure (D, AVC_Track, MP4, Defaults, S);
         for I in 1 .. Data.Last_Index loop
            Decoders.Submit (D, Packet_Of (Data (I), Tick (I)), S);
            Check_Status (S, Ok, Label & ": packet" & I'Image
                          & (if S = Ok then ""
                             else " " & Videolib.Diagnostics.Detail_Text (Decoders.Diagnostics (D).Items (1))));
            Take;
         end loop;
         Decoders.Drain (D, S);
         Take;
         Decoders.Close (D);
      end Decode_Planes;

      Gray   : Plane_List (1 .. 1);
      Colour : Plane_List (1 .. 3);
      use type Data_Vectors.Vector;
   begin
      Units := Sample_Units ("avc_gray_mbaff_cavlc.264");
      for Item of Units loop
         declare
            B    : Videolib_Fixtures.Builder;
            List : constant Data_Vectors.Vector := Units_Of (Item);

            --  The slices of plane P, with its colour_plane_id after the first three fields.
            procedure Add_Plane (P : Natural) is
            begin
               for U of List loop
                  if Kind_Of (U (U'First)) in 1 | 5 then
                     declare
                        Head  : Head_Reader := Open_Head (U);
                        Value : Natural;
                     begin
                        for I in 1 .. 3 loop
                           Read_Code (Head, Value);
                        end loop;
                        B.Bytes (Start_Code);
                        B.Bytes (Edited (U, Head.Place, 0,
                                         [(if P = 2 then '1' else '0'), (if P = 1 then '1' else '0')]));
                     end;
                  end if;
               end loop;
            end Add_Plane;
         begin
            for U of List loop
               if Kind_Of (U (U'First)) = 7 then
                  --  After the level and the number 0: chroma_format_idc 0 becomes 3 with the flag.
                  B.Bytes (Start_Code);
                  declare
                     Set : Byte_Array := Edited (U, 26, 1, "001001");
                  begin
                     Set (Set'First + 1) := 244;
                     B.Bytes (Set);
                  end;
               elsif Kind_Of (U (U'First)) not in 1 | 5 then
                  B.Bytes (Start_Code);
                  B.Bytes (U);
               end if;
            end loop;
            for P in 0 .. 2 loop
               Add_Plane (P);
            end loop;
            Tripled.Append (Videolib_Fixtures.To_Array (B));
         end;
      end loop;
      Decode_Planes (Units, Gray, "gray");
      Decode_Planes (Tripled, Colour, "planes apart");
      Check (Gray (1).Last_Index = Videolib_Fixtures.AVC.Frames, "pictures" & Gray (1).Last_Index'Image);
      for P in Colour'Range loop
         Check (Colour (P) = Gray (1), "plane" & P'Image & " is the gray picture");
      end loop;
   end Planes_Apart;

   --  A stream with a data partition lost: its packet is refused, whichever partition it is.
   procedure Lost_Partitions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Lose (Name : String; Kind : Positive) is
         Units : Data_Vectors.Vector := Sample_Units (Name);
         Lost  : Boolean := False;
      begin
         for I in 2 .. Units.Last_Index loop
            declare
               B : Videolib_Fixtures.Builder;
            begin
               for U of Units_Of (Units (I)) loop
                  if not Lost and then Kind_Of (U (U'First)) = Kind then
                     Lost := True;
                  else
                     B.Bytes (Start_Code);
                     B.Bytes (U);
                  end if;
               end loop;
               Units.Replace_Element (I, Videolib_Fixtures.To_Array (B));
            end;
         end loop;
         Check (Lost, Name & ": there is a partition to lose");
         declare
            R : constant Outcome := Decode (Units, 1, Units.Last_Index);
         begin
            Check_Status (R.Status, Malformed, Name & " without a unit of type" & Kind'Image);
            Check (R.Live = 0, "memory left");
         end;
      end Lose;
   begin
      Lose ("avc_partitions.264", 2);
      Lose ("avc_partitions.264", 3);
      Lose ("avc_partitions.264", 4);
      Lose ("avc_si_partitions.264", 3);
   end Lost_Partitions;

   --  RGB video, drawn: the pixels are the source's.
   procedure RGB_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Source renames Videolib_Fixtures.AVC;
      Units  : constant Data_Vectors.Vector := Sample_Units ("avc_rgb_lossless.264");
      Raw    : constant Byte_Array := Source.Raw_Frames (Source.Green_First);
      Size   : constant Byte_Offset := Source.Width * Source.Height;
      D      : Decoders.Decoder;
      F      : Frames.Frame;
      S      : Status_Code;
      Image  : Imagelib.Image;
      Wrong  : Natural := 0;
   begin
      Decoders.Configure (D, AVC_Track, MP4, Defaults, S);
      for I in 1 .. Units.Last_Index loop
         Decoders.Submit (D, Packet_Of (Units (I), Tick (I)), S);
         Decoders.Receive (D, F, S);
         exit when S = Ok;
      end loop;
      Check_Status (S, Ok, "the first picture");
      declare
         Report : Videolib.Rendering.Render_Report;
      begin
         Videolib.Rendering.Render (F, Image, Report, S);
      end;
      Check_Status (S, Ok, "drawn");
      Check (Image.Width = Source.Width and then Image.Height = Source.Height, "size of the drawing");
      for I in 0 .. Natural (Size) - 1 loop
         --  The source has the planes green, blue and red.
         if Natural (Image.Pixels.Element (4 * I)) /= Natural (Raw (Raw'First + 2 * Size + Byte_Offset (I)))
           or else Natural (Image.Pixels.Element (4 * I + 1)) /= Natural (Raw (Raw'First + Byte_Offset (I)))
           or else Natural (Image.Pixels.Element (4 * I + 2)) /= Natural (Raw (Raw'First + Size + Byte_Offset (I)))
         then
            Wrong := Wrong + 1;
         end if;
      end loop;
      Check (Wrong = 0, "pixels that differ from the source:" & Wrong'Image);
      Decoders.Close (D);
   end RGB_Pictures;

   --  An AVCDecoderConfigurationRecord (ISO/IEC 14496-15, 5.3.3).
   function Configuration (Sequence, Picture : Byte_Array; Length_Size : Positive := 4) return Byte_Array is
      B : Videolib_Fixtures.Builder;
   begin
      B.U8 (1);
      B.Bytes (Sequence (Sequence'First + 1 .. Sequence'First + 3));
      B.U8 (16#FC# + Length_Size - 1);
      B.U8 (16#E1#);
      B.U16_BE (Sequence'Length);
      B.Bytes (Sequence);
      B.U8 (1);
      B.U16_BE (Picture'Length);
      B.Bytes (Picture);
      return Videolib_Fixtures.To_Array (B);
   end Configuration;

   --  The status of configuring a decoder with a record; nothing stays allocated afterwards.
   function Configured (Data : Byte_Array; Label : String; Bounds : Videolib.Limits.Limit_Set := Defaults)
      return Status_Code
   is
      D    : Decoders.Decoder;
      S    : Status_Code;
      Live : Byte_Count;
      Peak : Byte_Count;
   begin
      Decoders.Configure (D, AVC_Track (Data), MP4, Bounds, S, Workers => 1);
      Decoders.Close (D);
      Decoders.Accounting (D, Live, Peak);
      Check (Live = 0, Label & ": memory left");
      return S;
   end Configured;

   procedure Parameter_Sets (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Sequence (Item : SPS_Spec; Want : Status_Code; Label : String) is
      begin
         Check_Status (Configured (Configuration (SPS (Item), PPS ((Sequence => Item.Id, others => <>))), Label),
                       Want, Label);
      end Sequence;

      procedure Picture (Item : PPS_Spec; Want : Status_Code; Label : String) is
      begin
         Check_Status (Configured (Configuration (SPS ((others => <>)), PPS (Item)), Label), Want, Label);
      end Picture;
   begin
      Sequence ((others => <>), Ok, "Constrained Baseline");
      Sequence ((Profile => 77, Constraints => 0, VUI => Plain_VUI, others => <>), Ok, "Main with VUI");
      Sequence ((Profile => 100, Constraints => 0, VUI => Full_VUI, References => 4, Reorder => 2, Buffering => 4,
                 others => <>), Ok, "High with VUI and HRD parameters");
      Sequence ((POC_Type => 1, Cycle => 3, others => <>), Ok, "order count type 1");
      Sequence ((POC_Type => 2, others => <>), Ok, "order count type 2");
      Sequence ((Id => 31, others => <>), Ok, "the last sequence parameter set number");
      Sequence ((Level => 51, others => <>), Ok, "level 5.1");

      Sequence ((Profile => 88, Constraints => 0, others => <>), Ok, "Extended profile");
      Sequence ((Profile => 110, Luma_Depth => 2, Colour_Depth => 2, others => <>), Ok, "10 bits");
      Sequence ((Profile => 110, Luma_Depth => 1, Colour_Depth => 1, others => <>), Ok, "9 bits");
      Sequence ((Profile => 122, Chroma => 2, others => <>), Ok, "4:2:2");
      Sequence ((Profile => 122, Chroma => 2, Luma_Depth => 2, Colour_Depth => 2, Progressive => False,
                 others => <>), Ok, "interlaced 4:2:2 of 10 bits");
      Sequence ((Profile => 110, Luma_Depth => 3, Colour_Depth => 3, others => <>), Ok, "11 bits");
      Sequence ((Profile => 244, Luma_Depth => 6, Colour_Depth => 6, others => <>), Ok, "14 bits");
      Sequence ((Profile => 110, Luma_Depth => 2, Colour_Depth => 0, others => <>), Ok, "luma deeper than chroma");
      Sequence ((Profile => 244, Chroma => 3, others => <>), Ok, "4:4:4");
      Sequence ((Profile => 244, Chroma => 3, Apart => True, others => <>), Ok, "4:4:4 with planes coded apart");
      Sequence ((Profile => 100, Chroma => 0, others => <>), Ok, "gray");
      Sequence ((Profile => 100, Chroma => 0, Luma_Depth => 2, Colour_Depth => 0, others => <>), Ok,
                "gray of 10 bits, whose chroma depth does not count");
      Sequence ((Profile => 244, Bypass => True, others => <>), Ok, "lossless coding");
      Sequence ((Profile => 77, Constraints => 0, Progressive => False, others => <>), Ok,
                "interlaced coding");
      Sequence ((Profile => 99, others => <>), Unsupported_Feature, "unknown profile");

      Sequence ((Id => 32, others => <>), Malformed, "sequence parameter set number 32");
      Sequence ((Num_Bits => 13, others => <>), Malformed, "frame_num of 17 bits");
      Sequence ((POC_Type => 3, others => <>), Malformed, "order count type 3");
      Sequence ((POC_Bits => 13, others => <>), Malformed, "order count of 17 bits");
      Sequence ((POC_Type => 1, Cycle => 256, others => <>), Malformed, "256 frames in the order count cycle");
      Sequence ((References => 17, others => <>), Malformed, "17 reference frames");
      Sequence ((Crop => 32, others => <>), Malformed, "crop of the whole picture");
      Sequence ((Profile => 100, Luma_Depth => 7, others => <>), Malformed, "15-bit samples");
      Sequence ((Profile => 100, Chroma => 4, others => <>), Malformed, "chroma format 4");

      Picture ((Id => 255, QP => -26, Chroma_QP => 12, Bi_Mode => 2, others => <>), Ok, "extreme picture set");
      Picture ((Groups => 8, others => <>), Malformed, "nine slice groups");
      Picture ((Id => 256, others => <>), Malformed, "picture parameter set number 256");
      Picture ((Sequence => 32, others => <>), Malformed, "sequence number 32 in a picture set");
      Picture ((List_0 => 32, others => <>), Malformed, "33 active references");
      Picture ((Bi_Mode => 3, others => <>), Malformed, "bi-prediction mode 3");
      Picture ((QP => -62, others => <>), Ok, "the lowest quantiser of 14-bit video");
      Picture ((QP => -63, others => <>), Malformed, "quantiser below that of 14-bit video");
      Picture ((Chroma_QP => 13, others => <>), Malformed, "chroma quantiser offset 13");

      --  Every truncation of a record fails cleanly, and every single-bit error gives a status.
      declare
         Good    : constant Byte_Array :=
           Configuration (SPS ((Profile => 100, Constraints => 0, VUI => Full_VUI, others => <>)),
                          PPS ((others => <>)));
         Changed : Byte_Array := Good;
         Kept    : Natural := 0;
      begin
         Check_Status (Configured (Good, "record"), Ok, "the whole record");
         for Last in Good'First .. Good'Last - 1 loop
            Check (Configured (Good (Good'First .. Last), "cut") = Malformed,
                   "record cut after" & Last'Image & " bytes is malformed");
         end loop;
         for I in Good'Range loop
            for Bit in 0 .. 7 loop
               Changed (I) := Good (I) xor Byte (2 ** Bit);
               if Configured (Changed, "bit error") = Ok then
                  Kept := Kept + 1;
               end if;
               Changed (I) := Good (I);
            end loop;
         end loop;
         Check (Kept in 1 .. Good'Length * 8 - 1, "some bit errors pass and some are refused:" & Kept'Image);
         Check_Status (Configured (Good, "limit", (Defaults with delta Max_Metadata_Field => 16)), Over_Limit,
                       "record beyond the metadata limit");
      end;
   end Parameter_Sets;

   --  Framing: start codes, length prefixes, and what breaks them.
   procedure Framing (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Small : constant String := "CANL4_SVA_B.264";
      Units : Data_Vectors.Vector;
      Infos : Info_Vectors.Vector;

      --  The first access unit with another framing, each NAL unit made longer by Excess in its prefix.
      function Prefixed (Data : Byte_Array; Size : Positive; Excess : Natural := 0) return Byte_Array is
         B : Videolib_Fixtures.Builder;
      begin
         for U of Units_Of (Data) loop
            for I in reverse 0 .. Size - 1 loop
               B.U8 (((U'Length + Excess) / 256 ** I) mod 256);
            end loop;
            B.Bytes (U);
         end loop;
         return Videolib_Fixtures.To_Array (B);
      end Prefixed;

      function First_Status (Data : Byte_Array; Kind : Packets.Payload_Framing) return Status_Code is
         D : Decoders.Decoder;
         S : Status_Code;
      begin
         Decoders.Configure (D, AVC_Track, MP4, Defaults, S, Workers => 1);
         Check_Status (S, Ok, "configured without parameter sets");
         Decoders.Submit (D, Packet_Of (Data, Framing => Kind), S);
         return S;
      end First_Status;
   begin
      if not Require_Corpus then
         return;
      end if;
      Split_File (Small, Units, Infos);
      declare
         First : constant Byte_Array := Units (1);
         Three : Videolib_Fixtures.Builder;
         List  : constant Data_Vectors.Vector := Units_Of (First);
      begin
         Check_Status (First_Status (First, Packets.Annex_B), Ok, "four-byte start codes");
         Check_Status (First_Status (First, Packets.Unframed), Ok, "unframed data with start codes");
         --  Three-byte start codes, trailing zeros, a delimiter and an unknown NAL unit type between.
         Three.Bytes ([0, 0, 1, 9, 16#F0#, 0, 0, 0, 0, 1, 24, 1, 2, 3]);
         for U of List loop
            Three.Bytes ([0, 0, 1]);
            Three.Bytes (U);
            Three.Bytes ([0, 0]);
         end loop;
         Check_Status (First_Status (Videolib_Fixtures.To_Array (Three), Packets.Annex_B), Ok,
                       "three-byte start codes, trailing zeros, ignored units");
         Check_Status (First_Status (Prefixed (First, 2), Packets.Length_Prefixed_2), Ok, "two-byte lengths");
         Check_Status (First_Status (Prefixed (First, 4), Packets.Length_Prefixed_4), Ok, "four-byte lengths");
         Check_Status (First_Status (Prefixed (First, 4, Excess => 100_000), Packets.Length_Prefixed_4), Malformed,
                       "a length beyond the packet");
         Check_Status (First_Status ([0, 0], Packets.Length_Prefixed_4), Malformed, "a length cut short");
         Check_Status (First_Status ([1, 2, 3, 4], Packets.Annex_B), Malformed, "no start code");
         Check_Status (First_Status ([0, 0, 1, 16#E5#, 1], Packets.Annex_B), Malformed, "forbidden bit");
         Check_Status (First_Status ([0, 0, 1, 16#62#, 1], Packets.Annex_B), Malformed,
                       "a data partition without parameter sets");
         Check_Status (First_Status (Byte_Array'(0, 0, 1) & List.Last_Element, Packets.Annex_B), Malformed,
                       "a slice without parameter sets");
      end;
   end Framing;

   ------------------------------------------------------------------------------------------------------------
   --  M13-05: picture order, the picture buffer, drain and reset.

   --  Streams with reordering, order count types 0 to 2, long-term references, list modification, gaps in
   --  frame_num and memory management commands.
   Ordered : constant Name_List :=
     [new String'("CANL4_SVA_B.264"), new String'("CABA3_SVA_B.264"), new String'("CVSE3_Sony_H.jsv"),
      new String'("HCMP1_HHI_A.264"), new String'("MR1_BT_A.h264"), new String'("MR2_MW_A.264"),
      new String'("MR3_TANDBERG_B.264"), new String'("MR9_BT_B.h264"), new String'("LS_SVA_D.264"),
      new String'("FRExt_MMCO4_Sony_B.264"), new String'("BA3_SVA_C.264")];

   ------------------------------------------------------------------------------------------------------------
   --  The conformance streams as files without a container (M24), and their copies in containers (M35)

   --  A stream in another container.
   function Copy_Of (Path : String; Container : Container_Kind) return Byte_Array is
      Target  : aliased Videolib.Outputs.Output;
      Strands : Videolib.Copying.Strand_Vectors.Vector;
      Strand  : Videolib.Copying.Strand;
      Report  : Videolib.Copying.Copy_Report;
      S       : Status_Code;
   begin
      Strand.Pieces.Append
        (Videolib.Copying.Piece'(Path => Ada.Strings.Unbounded.To_Unbounded_String (Path), others => <>));
      Strands.Append (Strand);
      Videolib.Outputs.Open_Memory (Target, S);
      Check_Status (S, Ok, "memory opens");
      Videolib.Copying.Copy (Strands, Target'Access, Container, Report, S);
      Check_Status (S, Ok, Path & ": copied to " & Container'Image);
      return Videolib.Outputs.Contents (Target);
   end Copy_Of;

   procedure Check_Files (Part, Parts : Positive; Copies : Boolean := False) is
      R       : Readers.Reader;
      D       : Decoders.Decoder;
      P       : Packets.Packet;
      F       : Frames.Frame;
      S       : Status_Code;
      Context : GNAT.MD5.Context;
      Last    : Tick;
      Ordered : Boolean;
      Count   : Natural := 0;

      procedure Take is
         G : Status_Code;
      begin
         loop
            Decoders.Receive (D, F, G);
            exit when G /= Ok;
            declare
               Ignored : constant String := MD5_Of (Context, F);
            begin
               Ordered := Ordered and then Frames.Info (F).PTS.Known and then Frames.Info (F).PTS.Value > Last;
               Last := Frames.Info (F).PTS.Value;
            end;
         end loop;
      end Take;
   begin
      if not Require_Corpus then
         return;
      end if;
      for E of External.AVC_Streams loop
         Count := Count + 1;
         if Count mod Parts + 1 = Part then
            Context := GNAT.MD5.Initial_Context;
            Last := Tick'First;
            Ordered := True;
            declare
               Path : constant String := "fixtures/external/" & External.AVC_Directory & "/" & E.Name.all;
               Into : constant Container_Kind :=
                 (if not Copies then Elementary_Video
                  else (case Count mod 3 is when 0 => MP4, when 1 => Matroska, when others => MPEG_TS));
            begin
               if Copies then
                  Readers.Open_Memory (R, Copy_Of (Path, Into), Readers.Default_Options, Defaults, S);
               else
                  Readers.Open_File (R, Path, Readers.Default_Options, Defaults, S);
               end if;
               Check_Status (S, Ok, E.Name.all & ": open as a file");
               Check (Readers.Container (R) = Into, E.Name.all & ": in " & Into'Image);
            end;
            if S = Ok then
               Decoders.Configure
                 (D, Readers.Inspect (R).Tracks.First_Element, Readers.Container (R), Defaults, S,
                  Workers => (if Count mod 2 = 0 then 4 else 1));
               while S = Ok loop
                  Readers.Next_Packet (R, P, S);
                  exit when S /= Ok;
                  Decoders.Submit (D, P, S);
                  Take;
               end loop;
               Check_Status (S, End_Of_Stream, E.Name.all & ": read to the end");
               Decoders.Drain (D, S);
               Take;
               Check (GNAT.MD5.Digest (Context) = E.Digest, E.Name.all & ": differs from the ITU's pictures");
               Check (Ordered, E.Name.all & ": every picture later than the one before");
               Decoders.Close (D);
            end if;
            Readers.Close (R);
         end if;
      end loop;
   end Check_Files;

   procedure Copies_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (1, 4, Copies => True);
   end Copies_1;

   procedure Copies_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (2, 4, Copies => True);
   end Copies_2;

   procedure Copies_3 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (3, 4, Copies => True);
   end Copies_3;

   procedure Copies_4 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (4, 4, Copies => True);
   end Copies_4;

   procedure Files_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (1, 4);
   end Files_1;

   procedure Files_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (2, 4);
   end Files_2;

   procedure Files_3 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (3, 4);
   end Files_3;

   procedure Files_4 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Files (4, 4);
   end Files_4;

   procedure Order_And_Drain (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Reordered : Natural := 0;
      Tested    : Natural := 0;
   begin
      if not Require_Corpus then
         return;
      end if;
      for Name of Ordered loop
         if (for some E of External.AVC_Streams => E.Name.all = Name.all) then
            Tested := Tested + 1;
            declare
               Units : Data_Vectors.Vector;
               Infos : Info_Vectors.Vector;
            begin
               Split_File (Name.all, Units, Infos);
               declare
                  Count : constant Natural := Natural (Units.Length);
                  R     : constant Outcome := Decode (Units, 1, Count);
                  Seen  : array (1 .. Count) of Boolean := [others => False];
                  Moved : Boolean := False;
                  Laced : constant Boolean :=
                    (for some E of External.AVC_Streams =>
                       E.Name.all = Name.all and then E.Group in External.AVC_Interlaced);

                  --  Whether unit U gave a frame, or is the second field of the frame of the unit before it.
                  function Accounted (U : Positive) return Boolean is
                    (Seen (U) or else (Laced and then U > 1 and then Seen (U - 1)));
               begin
                  Check_Status (R.Status, Ok, Name.all & ": decode");
                  --  Every access unit's picture leaves once, with that unit's time, IDR periods in order.
                  Check (Laced or else Natural (R.Times.Length) = Count, Name.all & ": a frame for every access unit");
                  for I in 1 .. Natural (R.Times.Length) loop
                     declare
                        Unit : constant Positive := Positive (R.Times.Element (I));
                     begin
                        Check (not Seen (Unit), Name.all & ": picture" & Unit'Image & " once");
                        Seen (Unit) := True;
                        Moved := Moved or else Unit /= I;
                        Check (not Infos (Unit).IDR or else (for all J in 1 .. Unit - 1 => Accounted (J)),
                               Name.all & ": everything before IDR picture" & Unit'Image & " has left");
                     end;
                  end loop;
                  Check ((for all U in 1 .. Count => Accounted (U)), Name.all & ": no picture is lost");
                  if Moved then
                     Reordered := Reordered + 1;
                  end if;
               end;
            end;
         end if;
      end loop;
      Check (Tested >= 9, "streams tested:" & Tested'Image);
      Check (Reordered >= 4, "streams with reordering:" & Reordered'Image);
   end Order_And_Drain;

   procedure Reset_And_Starts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Units : Data_Vectors.Vector;
      Infos : Info_Vectors.Vector;
      Whole : Outcome;
      D     : Decoders.Decoder;
      F     : Frames.Frame;
      S     : Status_Code;
      Taken : Natural := 0;

      procedure Take (Want_From : Natural) is
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Taken := Taken + 1;
            Check (Frame_Digest (F) = Whole.Digests (Want_From + Taken), "frame" & Taken'Image & " after the reset");
         end loop;
      end Take;
   begin
      if not Require_Corpus then
         return;
      end if;
      for Name of Grouped loop
         Split_File (Name, Units, Infos);
         Whole := Decode (Units, 1, Units.Last_Index);
         --  A reset in the middle forgets the waiting pictures; the stream then decodes from its start again.
         Decoders.Configure (D, AVC_Track, MP4, Defaults, S, Workers => 1);
         for I in 1 .. 10 loop
            Decoders.Submit (D, Packet_Of (Units (I), Tick (I)), S);
            Check_Status (S, Ok, Name & ": before the reset");
            loop
               Decoders.Receive (D, F, S);
               exit when S /= Ok;
            end loop;
         end loop;
         Decoders.Reset (D, S);
         Check_Status (S, Ok, Name & ": reset");
         Taken := 0;
         for I in 1 .. Units.Last_Index loop
            Decoders.Submit (D, Packet_Of (Units (I), Tick (I)), S);
            Check_Status (S, Ok, Name & ": after the reset");
            Take (0);
         end loop;
         Decoders.Drain (D, S);
         Take (0);
         Check (Taken = Natural (Whole.Digests.Length), Name & ": every frame after the reset" & Taken'Image);
         Decoders.Close (D);

         --  A start at an I picture that is not an IDR picture (an open group): the pictures that lead it are
         --  left out, and the first frame is that picture. A start at an inter picture is refused.
         for I in 2 .. Units.Last_Index loop
            if Infos (I).Intra and then not Infos (I).IDR then
               declare
                  Cut : Data_Vectors.Vector := Units;
                  R   : Outcome;
                  Set : Videolib_Fixtures.Builder;
               begin
                  for U of Units_Of (Units (1)) loop
                     if Kind_Of (U (U'First)) in 7 | 8 then
                        Set.Bytes (Start_Code);
                        Set.Bytes (U);
                     end if;
                  end loop;
                  Cut.Replace_Element (I, Videolib_Fixtures.To_Array (Set) & Units (I));
                  R := Decode (Cut, I, Cut.Last_Index);
                  Check (R.Times.Is_Empty or else R.Times (1) = Tick (I),
                         Name & ": the open start's first frame is its I picture");
                  if not R.Times.Is_Empty then
                     Check (R.Digests (1) = Whole.Digests (Whole.Times.Find_Index (Tick (I))),
                            Name & ": the open start's first frame is exact");
                  end if;
               end;
            end if;
         end loop;
         declare
            R : constant Outcome := Decode (Units, 2, 2);
         begin
            Check (R.Status = Malformed and then R.Digests.Is_Empty, Name & ": a start without parameter sets");
         end;
      end loop;
   end Reset_And_Starts;

   ------------------------------------------------------------------------------------------------------------
   --  M13-06: containers.

   Step : constant := 40;

   --  Three closed groups with B pictures (one stream three times) and what they decode to, as access units
   --  with their presentation position (0, 1, ...).
   type Movie_Input is record
      Units    : Data_Vectors.Vector;
      Infos    : Info_Vectors.Vector;
      Position : Tick_Vectors.Vector;
      Digests  : String_Vectors.Vector;
      Sequence : Byte_Array (1 .. 64) := [others => 0];
      Seq_Last : Byte_Offset := 0;
      Picture  : Byte_Array (1 .. 64) := [others => 0];
      Pic_Last : Byte_Offset := 0;
      Width    : Positive := 176;
      Height   : Positive := 144;
   end record;

   --  Paired joins the two field pictures of every frame, as files hold them.
   function Input_Of
     (Name : String; Repeats : Positive := 3; Paired : Boolean := False; Folder : String := Corpus) return Movie_Input
   is
      One     : Data_Vectors.Vector;
      One_Inf : Info_Vectors.Vector;
      Result  : Movie_Input;
   begin
      Split_File (Name, One, One_Inf, Folder);
      if Paired then
         declare
            Units : Data_Vectors.Vector;
            Infos : Info_Vectors.Vector;
         begin
            for I in 1 .. One.Last_Index / 2 loop
               Units.Append (One (2 * I - 1) & One (2 * I));
               Infos.Append (One_Inf (2 * I - 1));
            end loop;
            One := Units;
            One_Inf := Infos;
         end;
      end if;
      for I in 1 .. Repeats loop
         Result.Units.Append_Vector (One);
         Result.Infos.Append_Vector (One_Inf);
      end loop;
      for U of Units_Of (One (1)) loop
         if Kind_Of (U (U'First)) = 7 then
            Result.Seq_Last := U'Length;
            Result.Sequence (1 .. U'Length) := U;
         elsif Kind_Of (U (U'First)) = 8 then
            Result.Pic_Last := U'Length;
            Result.Picture (1 .. U'Length) := U;
         end if;
      end loop;
      declare
         R : constant Outcome := Decode (Result.Units, 1, Result.Units.Last_Index);
      begin
         Check_Status (R.Status, Ok, Name & ": repeated stream");
         Result.Digests := R.Digests;
         Result.Position.Append (0, Result.Units.Length);
         for I in 1 .. Natural (R.Times.Length) loop
            Result.Position.Replace_Element (Positive (R.Times.Element (I)), Tick (I - 1));
         end loop;
      end;
      return Result;
   end Input_Of;

   --  An access unit with length prefixes, with or without its parameter sets.
   function To_Prefixed (Data : Byte_Array; Size : Positive; Keep_Sets : Boolean) return Byte_Array is
      B : Videolib_Fixtures.Builder;
   begin
      for U of Units_Of (Data) loop
         if Keep_Sets or else Kind_Of (U (U'First)) not in 7 | 8 then
            for I in reverse 0 .. Size - 1 loop
               B.U8 ((U'Length / 256 ** I) mod 256);
            end loop;
            B.Bytes (U);
         end if;
      end loop;
      return Videolib_Fixtures.To_Array (B);
   end To_Prefixed;

   function From (Data : Byte_Array) return Videolib_Fixtures.Builder is
      B : Videolib_Fixtures.Builder;
   begin
      B.Bytes (Data);
      return B;
   end From;

   --  An MP4 or QuickTime file. Signed offsets keep presentation time 0 at the first picture; unsigned ones
   --  delay every picture by Delay_Steps, which an edit list takes back.
   function MP4_Of
     (Item : Movie_Input; Brand, Format : String; Size : Positive; Signed : Boolean) return Byte_Array
   is
      package F4 renames Videolib_Fixtures.MP4;
      Delay_Steps : constant := 4;
      V     : F4.Track_Spec;
      M     : F4.Movie_Spec;
      Boxed : constant Videolib_Fixtures.Builder :=
        F4.Box ("avcC", From (Configuration (Item.Sequence (1 .. Item.Seq_Last), Item.Picture (1 .. Item.Pic_Last),
                                             Size)));
   begin
      V.Sample_Entry := F4.Visual_Entry (Format, Item.Width, Item.Height, Children => Boxed);
      V.Composition := True;
      V.Ctts_Version := (if Signed then 1 else 0);
      for I in 1 .. Item.Units.Last_Index loop
         V.Samples.Append
           (F4.Sample'(Data        => From (To_Prefixed (Item.Units (I), Size, Keep_Sets => Format = "avc3")),
                       Duration    => Step,
                       Composition => Step * (Integer (Item.Position.Element (I)) - (I - 1)
                                              + (if Signed then 0 else Delay_Steps)),
                       Sync        => Item.Infos (I).IDR));
      end loop;
      if not Signed then
         V.Edits.Append (F4.Edit'(Duration   => Long_Long_Integer (Item.Units.Length) * Step,
                                  Media_Time => Delay_Steps * Step, others => <>));
      end if;
      M.Brand := Brand;
      M.Tracks.Append (V);
      return Videolib_Fixtures.To_Array (F4.Build (M).File);
   end MP4_Of;

   --  A Matroska file: a cluster for each group, with Cues, CodecPrivate as in MP4 and length prefixes.
   function Matroska_Of (Item : Movie_Input; Size : Positive) return Byte_Array is
      use Videolib_Fixtures;
      use Videolib_Fixtures.Matroska;

      function Seek (Id : U32; Position : Natural) return Builder is
        (Element (Seek_Id, Element (Seek_ID_Id, Id_Bytes (Id)) & UInt (Seek_Pos_Id, U64 (Position), Width => 8)));

      Count  : constant Natural := Natural (Item.Units.Length);
      Tracks : constant Builder :=
        Element (Tracks_Id,
                 Element (Track_Entry_Id,
                          UInt (Track_Number_Id, 1) & UInt (Track_UID_Id, 1) & UInt (Track_Type_Id, 1)
                          & Str (Codec_Id_Id, "V_MPEG4/ISO/AVC")
                          & Element (Codec_Private_Id,
                                     From (Configuration (Item.Sequence (1 .. Item.Seq_Last),
                                                          Item.Picture (1 .. Item.Pic_Last), Size)))
                          & Element (Video_Id, UInt (Pixel_Width_Id, U64 (Item.Width))
                                               & UInt (Pixel_Height_Id, U64 (Item.Height)))));
      Info   : constant Builder :=
        Element (Info_Id, UInt (Scale_Id, 1_000_000) & Float_64 (Duration_Id, Long_Float (Count * Step)));
      Head_Size : constant Natural := Length (Element (Seek_Head_Id, Seek (Cues_Id, 0), Size_Length => 2));
      Position  : Natural := Head_Size + Length (Info) + Length (Tracks);
      Clusters, Cues : Builder;
      First     : Positive := 1;
   begin
      while First <= Count loop
         declare
            Last    : Positive := First;
            Content : Builder := UInt (Timestamp_Id, U64 ((First - 1) * Step));
         begin
            while Last < Count and then not Item.Infos (Last + 1).IDR loop
               Last := Last + 1;
            end loop;
            for I in First .. Last loop
               Content.Append (Simple (1, (Natural (Item.Position.Element (I)) - (First - 1)) * Step,
                                       From (To_Prefixed (Item.Units (I), Size, Keep_Sets => False)),
                                       Key => Item.Infos (I).IDR));
            end loop;
            declare
               Cluster : constant Builder := Element (Cluster_Id, Content);
            begin
               Cues.Append
                 (Element (Cue_Point_Id,
                           UInt (Cue_Time_Id, U64 ((First - 1) * Step))
                           & Element (Cue_Positions_Id,
                                      UInt (Cue_Track_Id, 1) & UInt (Cue_Cluster_Id, U64 (Position), 8))));
               Clusters.Append (Cluster);
               Position := Position + Length (Cluster);
            end;
            First := Last + 1;
         end;
      end loop;
      return To_Array
        (Header ("matroska", Doc_Read => 2)
         & Element (Segment_Id,
                    Element (Seek_Head_Id, Seek (Cues_Id, Position), Size_Length => 2) & Info & Tracks & Clusters
                    & Element (Cues_Id, Cues)));
   end Matroska_Of;

   function Video_Track (R : Readers.Reader) return Videolib.Tracks.Track_Info is
      Found : Boolean;
   begin
      return Videolib.Metadata.Find_Track (Readers.Inspect (R), Readers.Selected_Video (R), Found);
   end Video_Track;

   function Nanoseconds (F : Frames.Frame) return Tick is
      Result : Tick;
      S      : Status_Code;
   begin
      TS.Rescale (Frames.Info (F).PTS.Value, Frames.Info (F).Time_Base, TS.Nanoseconds, Result, S);
      Check (S = Ok and then Frames.Info (F).PTS.Known, "time known and representable");
      return Result;
   end Nanoseconds;

   --  Read and decode a file to the end: each frame's picture and time (frame I at I * Step ms).
   procedure Check_File (Data : Byte_Array; Item : Movie_Input; Label : String; Workers : Positive := 1) is
      R     : Readers.Reader;
      D     : Decoders.Decoder;
      P     : Packets.Packet;
      F     : Frames.Frame;
      S     : Status_Code;
      Count : Natural := 0;

      procedure Take is
         Got : Status_Code;
      begin
         loop
            Decoders.Receive (D, F, Got);
            exit when Got /= Ok;
            Count := Count + 1;
            if Count <= Natural (Item.Digests.Length) then
               Check (Frame_Digest (F) = Item.Digests (Count), Label & ": picture" & Count'Image);
               Check (Nanoseconds (F) = Tick (Count - 1) * Step * 1_000_000,
                      Label & ": time of picture" & Count'Image & Nanoseconds (F)'Image);
            end if;
         end loop;
      end Take;
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Check_Status (S, Ok, Label & ": open");
      Check (Videolib.Capabilities.Is_Supported (Readers.Container (R), AVC), Label & ": the binding is claimed");
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => Workers);
      Check_Status (S, Ok, Label & ": configure");
      loop
         Readers.Next_Packet (R, P, S);
         exit when S /= Ok;
         Decoders.Submit (D, P, S);
         Check_Status (S, Ok, Label & ": submit");
         exit when S /= Ok;
         Take;
      end loop;
      Check_Status (S, End_Of_Stream, Label & ": read to the end");
      Decoders.Drain (D, S);
      Take;
      Check (Count = Natural (Item.Digests.Length), Label & ":" & Count'Image & " frames");
      Decoders.Close (D);
      Readers.Close (R);
   end Check_File;

   --  Exact seeks to every third frame, forwards and backwards across the groups, and to a frame between two.
   procedure Check_Seeks (Data : Byte_Array; Item : Movie_Input; Label : String) is
      R      : Readers.Reader;
      D      : Decoders.Decoder;
      N      : Seeking.Navigator;
      F      : Frames.Frame;
      Result : Readers.Seek_Result;
      S      : Status_Code;
      Count  : constant Natural := Natural (Item.Digests.Length);
   begin
      Readers.Open_Memory (R, Data, Readers.Default_Options, Defaults, S);
      Decoders.Configure (D, Video_Track (R), Readers.Container (R), Defaults, S, Workers => 1);
      Check_Status (S, Ok, Label & ": configure");
      for Pass in 1 .. 2 loop
         for K in 0 .. (Count - 1) / 3 loop
            declare
               I      : constant Natural := (if Pass = 1 then 3 * K else Count - 1 - 3 * K);
               Target : constant Tick := Tick (I) * Step * 1_000_000;
            begin
               Seeking.Seek_Frame (N, R, D, Target, Readers.Exact_At_Or_After, F, Result, S);
               Check_Status (S, Ok, Label & ": seek to frame" & I'Image);
               if S = Ok then
                  Check (Frame_Digest (F) = Item.Digests (I + 1) and then Nanoseconds (F) = Target,
                         Label & ": picture and time of frame" & I'Image);
               end if;
            end;
         end loop;
      end loop;
      Seeking.Step_Backward (N, R, D, F, S);
      Check (S = Ok and then Frame_Digest (F) = Item.Digests (Natural (Nanoseconds (F) / 1_000_000 / Step) + 1),
             Label & ": step back " & Status_Image (S));
      Decoders.Close (D);
      Readers.Close (R);
   end Check_Seeks;

   procedure Containers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      if not Require_Corpus then
         return;
      end if;
      for Name of Grouped loop
         declare
            Item : constant Movie_Input := Input_Of (Name);
         begin
            Check (Item.Digests.Length = 99 and then Item.Position (2) /= 1, Name & ": three groups, reordered");
            Check_File (MP4_Of (Item, "isom", "avc1", 4, Signed => True), Item, Name & " MP4 avc1 signed offsets");
            Check_File (MP4_Of (Item, "isom", "avc1", 2, Signed => False), Item, Name & " MP4 avc1 with an edit");
            Check_File (MP4_Of (Item, "isom", "avc3", 4, Signed => True), Item, Name & " MP4 avc3", Workers => 4);
            Check_File (MP4_Of (Item, "qt  ", "avc1", 4, Signed => True), Item, Name & " QuickTime");
            Check_File (Matroska_Of (Item, 4), Item, Name & " Matroska");
            Check_File (Matroska_Of (Item, 2), Item, Name & " Matroska, two-byte lengths", Workers => 4);
            Check_Seeks (MP4_Of (Item, "isom", "avc1", 4, Signed => True), Item, Name & " MP4");
            Check_Seeks (Matroska_Of (Item, 4), Item, Name & " Matroska");
         end;
      end loop;

      --  AVI: start codes, decode order only. Without B pictures decode and presentation order agree; with them
      --  the frames still leave in presentation order, at increasing times.
      for Name of AVI_Streams loop
         declare
            package FA renames Videolib_Fixtures.AVI;
            Item   : constant Movie_Input := Input_Of (Name, Repeats => 2);
            Chunks : FA.Chunk_Vectors.Vector;
         begin
            for I in 1 .. Item.Units.Last_Index loop
               Chunks.Append (FA.Chunk'(Stream => 0, Data => From (Item.Units (I)), Key => Item.Infos (I).IDR));
            end loop;
            Check_File
              (FA.Build_Bytes ([1 => (Compression => "H264", Width => 176, Height => 144, others => <>)], Chunks,
                               (others => <>)),
               Item, Name & " AVI");
         end;
      end loop;
   end Containers;

   --  Field pairs that share a packet, 10-bit 4:2:2, 4:4:4 and data-partitioned video, from files: pictures, times,
   --  seeks, thumbnails.
   procedure Other_Formats (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      --  First_Shows: whether the first frame shows if the video is interlaced.
      procedure Check_Movie
        (Item : Movie_Input; Name : String; Interlaced : Boolean; First_Shows : Boolean := True)
      is
         Files : constant array (1 .. 2) of Data_Vectors.Vector :=
           [[MP4_Of (Item, "isom", "avc1", 4, Signed => True)], [Matroska_Of (Item, 4)]];
      begin
         for I in Files'Range loop
            declare
               Data   : constant Byte_Array := Files (I).First_Element;
               Label  : constant String := Name & (if I = 1 then " MP4" else " Matroska");
               Image  : Imagelib.Image;
               Report : Videolib.Thumbnails.Thumbnail_Report;
               S      : Status_Code;
            begin
               Check_File (Data, Item, Label);
               Check_File (Data, Item, Label & " on four workers", Workers => 4);
               Check_Seeks (Data, Item, Label);
               Videolib.Thumbnails.Extract_Memory (Data, Videolib.Thumbnails.Default_Request, Image, Report, S);
               Check_Status (S, Ok, Label & ": thumbnail");
               Check (Image.Width in 1 .. 256 and then Image.Height in 1 .. 256, Label & ": thumbnail size");
            end;
         end loop;
         declare
            D : Decoders.Decoder;
            F : Frames.Frame;
            S : Status_Code;
         begin
            Decoders.Configure (D, AVC_Track, MP4, Defaults, S, Workers => 1);
            for I in 1 .. Item.Units.Last_Index loop
               Decoders.Submit (D, Packet_Of (Item.Units (I), Tick (I)), S);
               Decoders.Receive (D, F, S);
               exit when S = Ok;
            end loop;
            Check (S = Ok and then (Frames.Info (F).Interlaced = Interlaced or else not First_Shows),
                   Name & ": interlacing is reported");
            Decoders.Close (D);
         end;
      end Check_Movie;
   begin
      if not Require_Corpus then
         return;
      end if;
      declare
         Fields : Movie_Input := Input_Of ("MR6_BT_B.h264", Repeats => 2, Paired => True);
         Deep   : Movie_Input := Input_Of ("Hi422FR13_SONY_B.264");
      begin
         Fields.Width := 192;
         Fields.Height := 128;
         Check (Fields.Digests.Length = 120, "a frame for every pair of fields" & Fields.Digests.Length'Image);
         Check_Movie (Fields, "field pairs", Interlaced => True);
         Deep.Width := 352;
         Deep.Height := 288;
         Check_Movie (Deep, "10-bit 4:2:2", Interlaced => False);
         for Name of Name_List'(new String'("avc_444_cabac.264"), new String'("avc_444_10bit_mbaff_cavlc.264"),
                                new String'("avc_partitions.264"))
         loop
            declare
               Item : Movie_Input := Input_Of (Name.all, Folder => Samples);
            begin
               Item.Width := Videolib_Fixtures.AVC.Width;
               Item.Height := Videolib_Fixtures.AVC.Height;
               Check_Movie (Item, Name.all, Interlaced => False,
                            First_Shows => Ada.Strings.Fixed.Index (Name.all, "mbaff") = 0);
            end;
         end loop;
      end;
   end Other_Formats;

   --  New parameter sets in the stream: other sizes and profiles, and back.
   procedure Configuration_Changes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Units, One : Data_Vectors.Vector;
      Infos      : Info_Vectors.Vector;
      Want       : String_Vectors.Vector;
   begin
      if not Require_Corpus then
         return;
      end if;
      for Name of Changing loop
         Split_File (Name, One, Infos);
         Units.Append_Vector (One);
         Want.Append_Vector (Decode (One, 1, One.Last_Index).Digests);
      end loop;
      for Workers in 1 .. 2 loop
         declare
            R : constant Outcome := Decode (Units, 1, Units.Last_Index, Workers);
            use type String_Vectors.Vector;
         begin
            Check_Status (R.Status, Ok, "changing streams");
            Check (R.Digests = Want, "every picture of every stream, in order");
         end;
      end loop;
   end Configuration_Changes;

   procedure Playback_Sessions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Playback;
      Ms : constant := 1_000_000;
   begin
      if not Require_Corpus then
         return;
      end if;
      declare
         Item : constant Movie_Input := Input_Of ("CABA3_SVA_B.264");
         Data : constant Byte_Array := MP4_Of (Item, "isom", "avc1", 4, Signed => True);
      begin
         for Mode in Execution_Mode loop
            declare
               S      : Session;
               C      : aliased Manual_Clock;
               F      : Frames.Frame;
               E      : Event;
               Status : Status_Code;
               Seen   : Natural := 0;
            begin
               C.Set (1_000 * Ms);
               Open_Memory (S, Data, Status, (Default_Options with delta Mode => Mode), Time => C'Unchecked_Access);
               Check_Status (Status, Ok, Mode'Image & ": open");
               Play (S, Status);
               for Turn in 1 .. 60_000 loop
                  loop
                     Next_Event (S, E, Status);
                     exit when Status /= Ok;
                  end loop;
                  Poll (S, F, Status);
                  if Status = Ok then
                     Seen := Seen + 1;
                     Check (Seen <= Natural (Item.Digests.Length) and then Frame_Digest (F) = Item.Digests (Seen),
                            Mode'Image & ": presented frame" & Seen'Image);
                  elsif Status = End_Of_Stream then
                     exit;
                  elsif Has_Worker (S) and then Buffer_Depth (S) = 0 and then State (S) in Playing | Buffering then
                     --  Let the worker decode before the clock moves on.
                     delay 0.000_5;
                  else
                     C.Advance (Ms);
                  end if;
               end loop;
               Check (Status = End_Of_Stream and then Seen = Natural (Item.Digests.Length),
                      Mode'Image & ": every frame presented:" & Seen'Image);
               for I of Tick_List'[50, 0, 98, 33, 32] loop
                  Seek (S, I * Step * Ms, Readers.Exact_At_Or_After, F, Status);
                  Check (Status = Ok and then Frame_Digest (F) = Item.Digests (Natural (I) + 1),
                         Mode'Image & ": session seek to" & I'Image);
               end loop;
               Close (S);
            end;
         end loop;
      end;
   end Playback_Sessions;

   ------------------------------------------------------------------------------------------------------------
   --  M13-07: damaged input, limits, cancellation, workers.

   Seeds : constant Name_List :=
     [new String'("CANL4_SVA_B.264"), new String'("CABA3_SVA_B.264"), new String'("BASQP1_Sony_C.jsv"),
      new String'("CACQP3_Sony_D.jsv"), new String'("MIDR_MW_D.264"), new String'("CABA1_SVA_B.264"),
      new String'("MR6_BT_B.h264"), new String'("CVSEFDFT3_Sony_E.jsv"), new String'("Hi422FR13_SONY_B.264"),
      new String'("CAPAMA3_Sand_F.264"), new String'("FM1_BT_B.h264"), new String'("FM1_FT_E.264"),
      new String'("FM2_SVA_C.264"), new String'("sp1_bt_a.h264")];

   procedure Damage (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_64;
      use type String_Vectors.Vector;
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
      for Name of Seeds loop
         declare
            Whole, Units : Data_Vectors.Vector;
            Infos        : Info_Vectors.Vector;
         begin
            Split_File (Name.all, Whole, Infos);
            for Round in 1 .. 25 loop
               Units.Clear;
               for I in 1 .. Natural'Min (12, Whole.Last_Index) loop
                  Units.Append (Whole (I));
               end loop;
               for Change in 1 .. 1 + Round mod 4 loop
                  declare
                     I    : constant Positive := 1 + Next (Units.Last_Index);
                     Data : Byte_Array := Units (I);
                     At_B : constant Byte_Offset := Data'First + Byte_Offset (Next (Data'Length));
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
                  Serial   : constant Outcome := Decode (Units, 1, Units.Last_Index);
                  Parallel : constant Outcome := Decode (Units, 1, Units.Last_Index, Workers => 3);
               begin
                  Runs := Runs + 1;
                  if Serial.Status /= Ok then
                     Failed := Failed + 1;
                     Check (Serial.Status in Malformed | Truncated | Over_Limit | Unsupported_Feature
                              | Unsupported_Profile,
                            Name.all & ": bounded outcome " & Status_Image (Serial.Status));
                  end if;
                  Check (Serial.Live = 0 and then Parallel.Live = 0, Name.all & ": memory left after damage");
                  Check (Serial.Status = Parallel.Status and then Serial.Digests = Parallel.Digests,
                         Name.all & " round" & Round'Image & ": serial and parallel decoding agree");
               end;
            end loop;
         end;
      end loop;
      Check (Failed > Runs / 4, "the damage was noticed" & Failed'Image & " times of" & Runs'Image);
   end Damage;

   procedure Resource_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Units : Data_Vectors.Vector;
      Infos : Info_Vectors.Vector;

      procedure Check_Limited (Bounds : Videolib.Limits.Limit_Set; Label : String) is
         R : constant Outcome := Decode (Units, 1, Units.Last_Index, Bounds => Bounds);
      begin
         Check_Status (R.Status, Over_Limit, Label);
         Check (R.Live = 0, Label & ": memory left");
      end Check_Limited;
   begin
      if not Require_Corpus then
         return;
      end if;
      Split_File ("CANL4_SVA_B.264", Units, Infos);
      Check_Limited ((Defaults with delta Max_Side => 160), "side");
      Check_Limited ((Defaults with delta Max_Frame_Pixels => 20_000), "pixels");
      Check_Limited ((Defaults with delta Max_Session_Memory => 200_000), "memory");
      Check_Limited ((Defaults with delta Max_Work_Units => 10_000), "work units");
      declare
         R : constant Outcome := Decode (Units, 1, Units.Last_Index);
      begin
         Check (R.Peak in 1 .. 8 * 1024 * 1024, "a small stream needs little memory:" & R.Peak'Image);
      end;

      --  Header bombs: the largest picture and picture buffer that a level allows, and a picture beyond every
      --  limit, cost nothing until a slice needs them.
      declare
         Slice : constant Byte_Array := [16#65#, 16#88#, 16#84#, 0, 1, 2];

         function Bomb (Width, Height, References : Positive) return Status_Code is
            B : Videolib_Fixtures.Builder;
            D : Decoders.Decoder;
            S : Status_Code;
            Live, Peak : Byte_Count;
         begin
            B.Bytes (Start_Code);
            B.Bytes (SPS ((Level => 51, Width => Width, Height => Height, References => References, others => <>)));
            B.Bytes (Start_Code);
            B.Bytes (PPS ((others => <>)));
            B.Bytes (Start_Code);
            B.Bytes (Slice);
            Decoders.Configure (D, AVC_Track, MP4, Defaults, S, Workers => 1);
            Decoders.Submit (D, Packet_Of (Videolib_Fixtures.To_Array (B)), S);
            Decoders.Accounting (D, Live, Peak);
            Check (Peak <= Defaults.Max_Session_Memory, "bomb within the memory limit");
            return S;
         end Bomb;
      begin
         Check (Bomb (256, 144, 16) in Malformed | Over_Limit, "4096x2304 with 16 references");
         Check (Bomb (600, 600, 16) in Malformed | Over_Limit, "9600x9600");
         Check (Bomb (65_000, 65_000, 1) in Malformed | Over_Limit, "a million samples wide");
      end;

      --  Cancellation, before and in the middle, serial and parallel.
      for Workers in 1 .. 2 loop
         declare
            Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
            D     : Decoders.Decoder;
            F     : Frames.Frame;
            S     : Status_Code;
            Live, Peak : Byte_Count;
         begin
            Decoders.Configure (D, AVC_Track, MP4, Defaults, S, Token, Workers);
            for I in 1 .. 5 loop
               Decoders.Submit (D, Packet_Of (Units (I)), S);
               Check_Status (S, Ok, "before cancellation");
               loop
                  Decoders.Receive (D, F, S);
                  exit when S /= Ok;
               end loop;
            end loop;
            Videolib.Limits.Cancel (Token);
            Decoders.Submit (D, Packet_Of (Units (6)), S);
            Check_Status (S, Cancelled, "cancelled");
            Frames.Release (F);
            Decoders.Close (D);
            Decoders.Accounting (D, Live, Peak);
            Check (Live = 0, "memory left after cancellation");
         end;
      end loop;
   end Resource_Limits;

   --  A key frame at a tenth of the length, and the first frame, both equal to the rendered first picture.
   procedure Thumbnail_Pictures (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Imagelib.Image;
      use type Videolib_Fixtures.Interop.Codec;
      Files : Natural := 0;
   begin
      for Item of Videolib_Fixtures.Interop.Cases loop
         if Item.Kind = Videolib_Fixtures.Interop.AVC_Codec then
            Files := Files + 1;
            declare
               Path    : constant String := "fixtures/interop/" & Item.Name.all;
               P       : Videolib.Playback.Session;
               F       : Videolib.Frames.Frame;
               Wanted  : Imagelib.Image;
               Image   : Imagelib.Image;
               Drawn   : Videolib.Rendering.Render_Report;
               Report  : Videolib.Thumbnails.Thumbnail_Report;
               Request : Videolib.Thumbnails.Thumbnail_Request := Videolib.Thumbnails.Default_Request;
               S       : Status_Code;
            begin
               Videolib.Playback.Open_File (P, Path, S);
               Check_Status (S, Ok, Path & ": open");
               Videolib.Playback.Seek (P, 0, Videolib.Readers.Exact_At_Or_After, F, S);
               Check_Status (S, Ok, Path & ": first picture");
               Videolib.Rendering.Render (F, Wanted, Drawn, S);
               Check_Status (S, Ok, Path & ": rendered");
               Videolib.Thumbnails.Extract_File (Path, Request, Image, Report, S);
               Check_Status (S, Ok, Path & ": thumbnail of the first frame");
               Check (Image.Width = 32 and then Image.Height = 24 and then Image = Wanted, Path & ": first frame");
               Request.Policy := Videolib.Thumbnails.At_Fraction;
               Request.Numerator := 1;
               Request.Denominator := 10;
               Request.Mode := Videolib.Readers.Previous_Sync;
               Videolib.Thumbnails.Extract_File (Path, Request, Image, Report, S);
               Check_Status (S, Ok, Path & ": thumbnail at a tenth");
               Check (Image = Wanted, Path & ": key frame before a tenth");
            end;
         end if;
      end loop;
      Check (Files = 4, "AVC samples");
   end Thumbnail_Pictures;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Parameter_Sets'Access, "M13-01 parameter sets, VUI, profile restrictions, damaged records");
      Register_Routine (T, Framing'Access, "M13-01 start codes, length prefixes and unit types");
      Register_Routine (T, Baseline_1'Access, "M13-02 Constrained Baseline conformance streams, part 1");
      Register_Routine (T, Baseline_2'Access, "M13-02 Constrained Baseline conformance streams, part 2");
      Register_Routine (T, Main_1'Access, "M13-03 Main conformance streams, part 1");
      Register_Routine (T, Main_2'Access, "M13-03 Main conformance streams, part 2");
      Register_Routine (T, Main_3'Access, "M13-03 Main conformance streams, part 3");
      Register_Routine (T, High_1'Access, "M13-04 High conformance streams, part 1");
      Register_Routine (T, High_2'Access, "M13-04 High conformance streams, part 2");
      Register_Routine (T, High_3'Access, "M13-04 High conformance streams, part 3");
      Register_Routine (T, Interlaced_1'Access, "M13-08 interlaced conformance streams, part 1");
      Register_Routine (T, Interlaced_2'Access, "M13-08 interlaced conformance streams, part 2");
      Register_Routine (T, Interlaced_3'Access, "M13-08 interlaced conformance streams, part 3");
      Register_Routine (T, Interlaced_4'Access, "M13-08 interlaced conformance streams, part 4");
      Register_Routine (T, Deep_1'Access, "M13-09 10-bit, 4:2:2 and gray conformance streams, part 1");
      Register_Routine (T, Deep_2'Access, "M13-09 10-bit, 4:2:2 and gray conformance streams, part 2");
      Register_Routine (T, Extended_Streams'Access, "M13-10 slice groups, slices in any order, SP slices: exact");
      Register_Routine (T, Redundant_Slices'Access, "M13-10 redundant slices change nothing");
      Register_Routine (T, Full_Chroma_And_Lossless'Access,
                        "M13-11 4:4:4, lossless, deeper and mixed-depth streams: exact");
      Register_Routine (T, Planes_Apart'Access, "M13-11 planes coded apart, with inter pictures");
      Register_Routine (T, RGB_Pictures'Access, "M13-11 RGB pictures are drawn with the source's pixels");
      Register_Routine (T, Partitions_And_Switching'Access,
                        "M13-12 data partitions, SI slices and switching SP slices: exact");
      Register_Routine (T, Lost_Partitions'Access, "M13-12 a lost data partition is reported");
      Register_Routine (T, Files_1'Access, "M24-01 conformance streams opened as files, part 1");
      Register_Routine (T, Files_2'Access, "M24-01 conformance streams opened as files, part 2");
      Register_Routine (T, Files_3'Access, "M24-01 conformance streams opened as files, part 3");
      Register_Routine (T, Files_4'Access, "M24-01 conformance streams opened as files, part 4");
      Register_Routine
        (T, Copies_1'Access, "M35-01 bare H.264 streams copied into containers: pictures and times, part 1");
      Register_Routine
        (T, Copies_2'Access, "M35-01 bare H.264 streams copied into containers: pictures and times, part 2");
      Register_Routine
        (T, Copies_3'Access, "M35-01 bare H.264 streams copied into containers: pictures and times, part 3");
      Register_Routine
        (T, Copies_4'Access, "M35-01 bare H.264 streams copied into containers: pictures and times, part 4");
      Register_Routine (T, Order_And_Drain'Access, "M13-05 every picture once, in order, with its packet's time");
      Register_Routine (T, Reset_And_Starts'Access, "M13-05 reset, and starts at I pictures of open groups");
      Register_Routine (T, Containers'Access, "M13-06 MP4, QuickTime, Matroska and AVI: pictures, times and seeks");
      Register_Routine (T, Other_Formats'Access,
                        "M13-08, M13-09, M13-11, M13-12 field pairs, 10-bit 4:2:2, 4:4:4, partitions from files");
      Register_Routine (T, Configuration_Changes'Access, "M13-06 parameter sets that change within a stream");
      Register_Routine (T, Playback_Sessions'Access, "M13-06 playback and session seeks in both modes");
      Register_Routine (T, Thumbnail_Pictures'Access, "M13-06 thumbnails from MP4, QuickTime, Matroska and AVI");
      Register_Routine (T, Damage'Access, "M13-07 damaged streams end with a status, alike on every worker count");
      Register_Routine (T, Resource_Limits'Access, "M13-07 limits, header bombs and cancellation");
   end Register_Tests;

end Videolib.Testing.Test_AVC;

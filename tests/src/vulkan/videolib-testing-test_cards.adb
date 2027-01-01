with Ada.Containers.Indefinite_Vectors;
with Ada.Execution_Time;
with Ada.Real_Time;
with Ada.Streams;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Ada.Unchecked_Deallocation;
with GNAT.MD5;
with Interfaces;
with System;
with Videolib.Capabilities;
with Videolib.Card_Rendering;
with Videolib.Cards;
with Videolib.Colour;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Stores;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Playback;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Tracks;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib_Fixtures.External;

--  The graphics card. What needs a card that decodes or draws tests the way back to the processor where there is none,
--  as on the computers of continuous integration; Card_Note prints which it was. docs/GRAPHICS_CARD.md names the
--  card that the results were recorded with.
package body Videolib.Testing.Test_Cards is

   use Videolib.Testing.Support;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Cards.Card_Use;

   package Cards renames Videolib.Cards;
   package Card_Rendering renames Videolib.Card_Rendering;
   package Decoders renames Videolib.Decoders;
   package Devices renames Videolib.Internal.Vulkan.Devices;
   package External renames Videolib_Fixtures.External;
   package Frames renames Videolib.Frames;
   package Readers renames Videolib.Readers;
   package Rendering renames Videolib.Rendering;
   use type Devices.Device_Access;
   use type Videolib.Internal.Vulkan.API.Result_Code;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);
   use type String_Vectors.Vector;

   type Bytes is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes);

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   AVC_Place : constant String := "fixtures/external/" & External.AVC_Directory & "/";
   VP8_Place : constant String := "fixtures/external/" & External.VP8_Directory & "/";
   VP9_Place : constant String := "fixtures/external/" & External.VP9_Directory & "/";

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M33 graphics card"));

   function Image (Text : Ada.Strings.Unbounded.Unbounded_String) return String renames
     Ada.Strings.Unbounded.To_String;

   function Has_Decoder return Boolean is (Build_Options.Patented and then Cards.Report.Decodes_AVC);

   procedure Card_Note (Text : String) is
      R : constant Cards.Card_Report := Cards.Report;
   begin
      Ada.Text_IO.Put_Line
        ("graphics card: " & Text & "; "
         & (if R.Found then Image (R.Name) & ", " & Image (R.Driver) else "none, " & Image (R.Reason)));
   end Card_Note;

   --  Ask for the validation layer, where it is installed, while something runs on the card.
   procedure Watch is
   begin
      Devices.Validate := True;
   end Watch;

   Heard : Natural := 0;

   procedure Check_Silence (Where : String) is
      Now : constant Natural := Devices.Complaints;
   begin
      Check (Now = Heard, Where & ": the validation layer complains: " & Devices.First_Complaint);
      Heard := Now;
      Devices.Validate := False;
   end Check_Silence;

   ------------------------------------------------------------------------------------------------------------
   --  Decoding files.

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

   function Digest_Of (F : Frames.Frame) return String is
      Unused : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
   begin
      return MD5_Of (Unused, F);
   end Digest_Of;

   type Outcome is record
      Status  : Status_Code := Ok;
      Digests : String_Vectors.Vector;
      All_MD5 : String (1 .. 32) := [others => ' '];
      On_Card : Natural := 0;            --  packets after which the card was in use
      Not_Used, Lost : Natural := 0;     --  diagnostics
      Reason  : Ada.Strings.Unbounded.Unbounded_String;
      Live    : Byte_Count := 0;
   end record;

   --  Decode a file. After Break_At packets the device is declared lost; before packet Reset_At the decoder is
   --  reset and the file read again from its start. The frames of what came before are counted too.
   function Decode
     (Path     : String;
      Card     : Cards.Card_Use;
      Bounds   : Videolib.Limits.Limit_Set := Defaults;
      Break_At : Natural := 0;
      Reset_At : Natural := 0) return Outcome
   is
      Reader  : Readers.Reader;
      D       : Decoders.Decoder;
      P       : Videolib.Packets.Packet;
      Context : GNAT.MD5.Context := GNAT.MD5.Initial_Context;
      R       : Outcome;
      Count   : Natural := 0;
      Peak    : Byte_Count;

      procedure Take is
         F : Frames.Frame;
         S : Status_Code;
      begin
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            R.Digests.Append (MD5_Of (Context, F));
         end loop;
      end Take;

      procedure Start is
      begin
         Readers.Open_File (Reader, Path, Readers.Default_Options, Bounds, R.Status);
         Check_Status (R.Status, Ok, Path & ": open");
      end Start;
   begin
      Start;
      if R.Status /= Ok then
         return R;
      end if;
      Decoders.Configure
        (D, Readers.Inspect (Reader).Tracks.First_Element, Readers.Container (Reader), Bounds, R.Status, Card => Card);
      while R.Status = Ok loop
         Readers.Next_Packet (Reader, P, R.Status);
         exit when R.Status /= Ok;
         Decoders.Submit (D, P, R.Status);
         Take;
         R.On_Card := R.On_Card + Boolean'Pos (Decoders.On_Card (D));
         Count := Count + 1;
         if Count = Break_At and then Decoders.On_Card (D) then
            declare
               Shared : Devices.Device_Access;
               Reason : Ada.Strings.Unbounded.Unbounded_String;
            begin
               Devices.Acquire (Shared, Reason);
               if Shared /= null then
                  --  What a real loss leaves unfinished on the card must not be freed under it here.
                  Check (Shared.D.Device_Wait_Idle (Shared.Logical) = Videolib.Internal.Vulkan.API.Success, "idle");
                  Shared.Lost := True;
                  Devices.Release (Shared);
               end if;
            end;
         end if;
         if Count = Reset_At then
            Decoders.Reset (D, R.Status);
            Readers.Close (Reader);
            Start;
         end if;
      end loop;
      if R.Status = End_Of_Stream then
         Decoders.Drain (D, R.Status);
         Take;
      end if;
      for K in 1 .. Decoders.Diagnostics (D).Count loop
         declare
            use type Videolib.Diagnostics.Diagnostic_Code;
            One : constant Videolib.Diagnostics.Diagnostic := Decoders.Diagnostics (D).Items (K);
         begin
            if One.Code = Videolib.Diagnostics.Codec_Card_Not_Used then
               R.Not_Used := R.Not_Used + 1;
               R.Reason := Ada.Strings.Unbounded.To_Unbounded_String (Videolib.Diagnostics.Detail_Text (One));
            elsif One.Code = Videolib.Diagnostics.Codec_Card_Lost then
               R.Lost := R.Lost + 1;
            end if;
         end;
      end loop;
      R.All_MD5 := GNAT.MD5.Digest (Context);
      Decoders.Close (D);
      Decoders.Accounting (D, R.Live, Peak);
      Readers.Close (Reader);
      return R;
   end Decode;

   ------------------------------------------------------------------------------------------------------------
   --  M33-01: every conformance stream, preferring the card.

   procedure Check_Part (Part, Parts : Positive) is
      Count, Taken : Natural := 0;
      Number       : Natural := 0;
      Decodes      : constant Boolean := Has_Decoder;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Watch;
      for E of External.AVC_Streams loop
         Number := Number + 1;
         --  Without a card the streams that M13 decodes already would only be decoded again: some are enough.
         if Number mod Parts + 1 = Part and then (Decodes or else Number / Parts mod 4 = 0) then
            Count := Count + 1;
            declare
               R : constant Outcome := Decode (AVC_Place & E.Name.all, Cards.Prefer);
            begin
               Check_Status (R.Status, Ok, E.Name.all & ": decode");
               Check (R.All_MD5 = E.Digest, E.Name.all & ": differs from the ITU's pictures"
                      & (if R.On_Card > 0 then " on the card" else ""));
               Check (R.Live = 0, E.Name.all & ": memory left");
               Check (R.On_Card > 0 or else R.Not_Used > 0, E.Name.all & ": not on the card, without a reason");
               Check (R.Lost = 0, E.Name.all & ": lost the card");
               Taken := Taken + Boolean'Pos (R.On_Card > 0);
            end;
         end if;
      end loop;
      Check (Count > 0, "streams in this part");
      Check ((Taken > Count / 2) = Decodes, "streams on the card:" & Taken'Image & " of" & Count'Image);
      Card_Note (Taken'Image & " of" & Count'Image & " H.264 conformance streams decoded on it");
      Check_Silence ("conformance streams");
   end Check_Part;

   procedure Conformance_1 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Part (1, 4);
   end Conformance_1;

   procedure Conformance_2 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Part (2, 4);
   end Conformance_2;

   procedure Conformance_3 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Part (3, 4);
   end Conformance_3;

   procedure Conformance_4 (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Part (4, 4);
   end Conformance_4;

   ------------------------------------------------------------------------------------------------------------
   --  M33-02: without a card, and when it fails.

   type Tick_List is array (Positive range <>) of Tick;

   Small : constant String := "CABA3_SVA_B.264";

   procedure No_Driver (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Report : Cards.Card_Report;
      Ren    : Card_Rendering.Renderer;
      S      : Status_Code;
   begin
      Devices.No_Library := True;
      Report := Cards.Report;
      Check (not Report.Found and then not Report.Decodes_AVC and then not Report.Renders
             and then Image (Report.Reason) /= "", "no card without a driver, with a reason");
      if Build_Options.Patented then
         declare
            Want : constant Outcome := Decode (AVC_Place & Small, Cards.Off);
            Got  : constant Outcome := Decode (AVC_Place & Small, Cards.Prefer);
            None : constant Outcome := Decode (AVC_Place & Small, Cards.Require);
            Session : Videolib.Playback.Session;
         begin
            Check (Got.Status = Ok and then Got.Digests = Want.Digests and then Got.On_Card = 0,
                   "the processor decodes when a card is preferred");
            Check (Got.Not_Used = 1 and then Image (Got.Reason) = Image (Report.Reason), "one note says why");
            Check_Status (None.Status, Unsupported_Feature, "a required card");
            Check (None.Digests.Is_Empty and then None.Not_Used = 1 and then Image (None.Reason) /= "",
                   "refused with the reason: " & Image (None.Reason));
            Videolib.Playback.Open_File
              (Session, AVC_Place & Small, S, (Videolib.Playback.Default_Options with delta Card => Cards.Require));
            Check_Status (S, Unsupported_Feature, "a session that requires a card does not open");
            Videolib.Playback.Open_File
              (Session, AVC_Place & Small, S, (Videolib.Playback.Default_Options with delta Card => Cards.Prefer));
            Check_Status (S, Ok, "a session that prefers one does");
            Videolib.Playback.Close (Session);
         end;
      end if;
      Card_Rendering.Open (Ren, S, Cards.Require);
      Check (S = Unsupported_Feature and then Card_Rendering.Reason (Ren) /= "", "a renderer that requires a card");
      Card_Rendering.Open (Ren, S, Cards.Prefer);
      Check (S = Ok and then not Card_Rendering.On_Card (Ren), "a renderer that prefers one");
      Card_Rendering.Close (Ren);
      Devices.No_Library := False;
   exception
      when others =>
         Devices.No_Library := False;
         raise;
   end No_Driver;

   --  4:2:2, slice groups, the Extended profile, pictures below the card's smallest, and other codecs.
   procedure Unsuited (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      VP9_On_Card : constant Boolean := Cards.Report.Decodes_VP9;

      procedure Try (Path : String; By_Codec : Boolean := False) is
         Want : constant Outcome := Decode (Path, Cards.Off);
         Got  : constant Outcome := Decode (Path, Cards.Prefer);
         None : constant Outcome := Decode (Path, Cards.Require);
      begin
         Check (Want.Status = Ok and then Got.Status = Ok and then Got.Digests = Want.Digests, Path & ": pictures");
         Check (Want.Not_Used = 0, Path & ": nothing said without a card asked for");
         Check (Got.On_Card = 0 and then Got.Not_Used >= 1 and then Image (Got.Reason) /= "",
                Path & ": decoded on the processor, with a reason");
         Check (None.Status = Unsupported_Feature and then None.Digests.Is_Empty and then None.Not_Used >= 1,
                Path & ": refused where a card is required" & None.Status'Image);
         Check (not By_Codec or else Got.Not_Used = 1, Path & ": one note for a codec that never uses it");
      end Try;
   begin
      Watch;
      if Build_Options.Patented then
         Try (AVC_Place & "Hi422FR13_SONY_B.264");
         Try (AVC_Place & "FM1_BT_B.h264");
         Try (AVC_Place & "sp1_bt_a.h264");
         Try ("fixtures/interop/mkv_avc_32x24.mkv");
      end if;
      Try (VP8_Place & "vp80-00-comprehensive-001.ivf", By_Codec => True);
      if Build_Options.Patented and then not VP9_On_Card then
         Try (VP9_Place & "vp90-2-02-size-16x16.webm");
      end if;
      Check_Silence ("unsuited videos");
   end Unsuited;

   --  A device that is lost in the middle: the pictures up to the next one that decoding can start at are lost, and
   --  the others are right; the next decoder gets a new device.
   procedure Lost_Device (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Path : constant String := AVC_Place & "MIDR_MW_D.264";
   begin
      if not Has_Decoder then
         Card_Note ("losing it was not tested");
         return;
      end if;
      declare
         Want  : constant Outcome := Decode (Path, Cards.Off);
         Got   : constant Outcome := Decode (Path, Cards.Prefer, Break_At => 20);
         Stop  : constant Outcome := Decode (Path, Cards.Require, Break_At => 20);
         After : constant Outcome := Decode (Path, Cards.Require);
         Place : Positive := 1;
         Right : Boolean := True;
      begin
         Check_Status (Got.Status, Ok, "decoding goes on");
         Check (Got.Lost = 1 and then Got.On_Card in 19 .. 21, "the loss is said once:" & Got.On_Card'Image);
         Check (Got.Digests.Last_Index < Want.Digests.Last_Index
                and then Got.Digests.Last_Index > Want.Digests.Last_Index / 2, "some pictures are lost, most are not");
         for D of Got.Digests loop
            while Place <= Want.Digests.Last_Index and then Want.Digests (Place) /= D loop
               Place := Place + 1;
            end loop;
            Right := Right and then Place <= Want.Digests.Last_Index;
            Place := Place + 1;
         end loop;
         Check (Right and then Got.Digests.Last_Element = Want.Digests.Last_Element,
                "every picture shown is right and in order, the last one too");
         Check_Status (Stop.Status, Io_Error, "a required card that is lost");
         Check (Stop.Lost = 1, "and it says so");
         Check (After.Status = Ok and then After.Digests = Want.Digests, "the next video has a new device");
      end;
   end Lost_Device;

   ------------------------------------------------------------------------------------------------------------
   --  M33-03: use over time.

   procedure Resets_And_Seeks (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Playback;
      Decodes : constant Boolean := Has_Decoder;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Watch;
      for Path of String_Vectors.Vector'[Small, "CVSEFDFT3_Sony_E.jsv", "MIDR_MW_D.264"] loop
         declare
            Want : constant Outcome := Decode (AVC_Place & Path, Cards.Off);
            Got  : constant Outcome := Decode (AVC_Place & Path, Cards.Prefer, Reset_At => 9);
            Tail : String_Vectors.Vector;
         begin
            Check (Got.Status = Ok and then (Got.On_Card > 0) = Decodes, Path & ": reset");
            for K in Got.Digests.Last_Index - Want.Digests.Last_Index + 1 .. Got.Digests.Last_Index loop
               Tail.Append (Got.Digests (K));
            end loop;
            Check (Tail = Want.Digests, Path & ": the same pictures after a reset");
         end;
      end loop;
      for Mode in Execution_Mode loop
         declare
            Plain, Carded  : Session;
            A, B           : Frames.Frame;
            Status, Status_2 : Status_Code;
            Clock_1, Clock_2 : aliased Manual_Clock;
         begin
            Open_File (Plain, AVC_Place & Small, Status, (Default_Options with delta Mode => Mode),
                       Time => Clock_1'Unchecked_Access);
            Open_File (Carded, AVC_Place & Small, Status_2,
                       (Default_Options with delta Mode => Mode,
                                                   Card => (if Decodes then Cards.Require else Cards.Prefer)),
                       Time => Clock_2'Unchecked_Access);
            Check (Status = Ok and then Status_2 = Ok, Mode'Image & ": open");
            for Time of Tick_List'[700, 0, 900, 40, 80, 760, 120, 400] loop
               Seek (Plain, Time * 1_000_000, Readers.Exact_At_Or_After, A, Status);
               Seek (Carded, Time * 1_000_000, Readers.Exact_At_Or_After, B, Status_2);
               Check (Status = Status_2 and then (Status /= Ok or else Digest_Of (A) = Digest_Of (B)),
                      Mode'Image & ": seek to" & Time'Image & Status'Image & Status_2'Image);
            end loop;
            Close (Plain);
            Close (Carded);
         end;
      end loop;
      Check_Silence ("resets and seeks");
   end Resets_And_Seeks;

   --  One decoder gets streams of different sizes, profiles and depths one after the other.
   procedure Changes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      D       : array (1 .. 2) of Decoders.Decoder;
      Track   : Videolib.Tracks.Track_Info;
      Got     : array (1 .. 2) of String_Vectors.Vector;
      On, Off : Natural := 0;
      S       : Status_Code;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Watch;
      Track.Kind := Videolib.Tracks.Video_Track;
      Track.Codec := AVC;
      Track.Support := Ok;
      Track.Id := 1;
      for K in D'Range loop
         Decoders.Configure (D (K), Track, MP4, Defaults, S,
                             Card => (if K = 1 then Cards.Off else Cards.Prefer));
         Check_Status (S, Ok, "configure");
      end loop;
      for Path of String_Vectors.Vector'["CANL4_SVA_B.264", "Hi422FR13_SONY_B.264", "MIDR_MW_D.264",
                                         "FRExt_MMCO4_Sony_B.264", "MR6_BT_B.h264", "CABA3_SVA_B.264"]
      loop
         declare
            Reader : Readers.Reader;
            P      : Videolib.Packets.Packet;
            F      : Frames.Frame;
         begin
            Readers.Open_File (Reader, AVC_Place & Path, Readers.Default_Options, Defaults, S);
            loop
               Readers.Next_Packet (Reader, P, S);
               exit when S /= Ok;
               for K in D'Range loop
                  Decoders.Submit (D (K), P, S);
                  Check_Status (S, Ok, Path & ": decode");
                  loop
                     Decoders.Receive (D (K), F, S);
                     exit when S /= Ok;
                     Got (K).Append (Digest_Of (F));
                  end loop;
               end loop;
               if Decoders.On_Card (D (2)) then
                  On := On + 1;
               else
                  Off := Off + 1;
               end if;
            end loop;
            Readers.Close (Reader);
         end;
      end loop;
      Check (Got (1) = Got (2) and then not Got (1).Is_Empty, "the same pictures through every change");
      Check ((On > 0) = Has_Decoder and then Off > 0, "on the card and off it:" & On'Image & Off'Image);
      for K in D'Range loop
         Decoders.Close (D (K));
      end loop;
      Check_Silence ("changes of parameters");
   end Changes;

   procedure Several_At_Once (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Files : constant String_Vectors.Vector :=
        ["CABA3_SVA_B.264", "MIDR_MW_D.264", "CVSEFDFT3_Sony_E.jsv", "MR6_BT_B.h264"];
      protected Results is
         procedure Put (Good : Boolean);
         function Right return Natural;
      private
         Count : Natural := 0;
      end Results;

      protected body Results is
         procedure Put (Good : Boolean) is
         begin
            Count := Count + Boolean'Pos (Good);
         end Put;

         function Right return Natural is (Count);
      end Results;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Watch;
      declare
         task type Player (Index : Positive) with Storage_Size => 8 * 1_048_576;

         task body Player is
         begin
            for Round in 1 .. 2 loop
               declare
                  Path : constant String := AVC_Place & Files ((Index + Round) mod 4 + 1);
                  Want : constant Outcome := Decode (Path, Cards.Off);
                  Got  : constant Outcome := Decode (Path, Cards.Prefer);
               begin
                  Results.Put (Got.Status = Ok and then Got.Digests = Want.Digests and then Got.Lost = 0);
               end;
            end loop;
         exception
            when others =>
               Results.Put (False);
         end Player;

         One : Player (1);
         Two : Player (2);
         Three : Player (3);
         Four : Player (4);
         pragma Unreferenced (One, Two, Three, Four);
      begin
         null;
      end;
      Check_Equal (Long_Long_Integer (Results.Right), 8, "videos decoded side by side");
      Check_Silence ("several decoders");
   end Several_At_Once;

   --  The memory on the card counts: too little room for the card leaves the video to the processor, which needs less,
   --  or refuses it, and never takes more than is allowed.
   procedure Memory_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Want    : Outcome;
      Refused, Taken, Left : Natural := 0;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Watch;
      Want := Decode (AVC_Place & Small, Cards.Off);
      for Step in 0 .. 24 loop
         declare
            Bounds : constant Videolib.Limits.Limit_Set :=
              (Defaults with delta Max_Session_Memory => 2 ** 19 * 2 ** (Step / 3) * (4 + Byte_Count (Step mod 3)) / 4);
            Got    : constant Outcome := Decode (AVC_Place & Small, Cards.Prefer, Bounds);
            Only   : constant Outcome := Decode (AVC_Place & Small, Cards.Require, Bounds);
         begin
            Check (Got.Live = 0 and then Only.Live = 0, "nothing stays reserved");
            Check (Got.Status in Ok | Over_Limit, "status" & Got.Status'Image);
            Check (Got.Status /= Ok or else Got.Digests = Want.Digests, "right pictures within" &
                   Bounds.Max_Session_Memory'Image);
            Check (Only.Status in Ok | Over_Limit | Unsupported_Feature, "required, status" & Only.Status'Image);
            if Got.Status /= Ok then
               Refused := Refused + 1;
            elsif Got.On_Card > 0 then
               Taken := Taken + 1;
            else
               Left := Left + 1;
            end if;
         end;
      end loop;
      Check (Refused > 0 and then Left > 0 and then (Taken > 0) = Has_Decoder,
             "limits that refuse, leave to the processor, and are enough:" & Refused'Image & Left'Image & Taken'Image);
      Check_Silence ("memory limits");
   end Memory_Limits;

   ------------------------------------------------------------------------------------------------------------
   --  M33-04: painting and images.

   use Videolib.Colour;
   use Videolib.Pixel_Formats;

   Random : Interfaces.Unsigned_64 := 16#2545_F491_4F6C_DD1D#;

   function Pick (Bound : Positive) return Natural is
      use Interfaces;
   begin
      Random := Random xor Shift_Left (Random, 13);
      Random := Random xor Shift_Right (Random, 7);
      Random := Random xor Shift_Left (Random, 17);
      return Natural (Shift_Right (Random, 16) mod Unsigned_64 (Bound));
   end Pick;

   Paint_Account : constant Videolib.Internal.Memory_Budget.Account :=
     Videolib.Internal.Memory_Budget.Create (2 ** 30);

   function Noise (Format : Pixel_Format; Width, Height, Depth : Positive) return Frames.Frame is
      Info   : Frames.Frame_Info;
      S      : Status_Code;
      Buffer : Videolib.Internal.Buffers.Shared_Buffer;
   begin
      Compute_Layout (Format, Width, Height, Depth, 16, Info.Layout, S);
      Check_Status (S, Ok, "layout");
      Videolib.Internal.Buffers.Allocate (Buffer, Paint_Account, Info.Layout.Total_Bytes, S);
      Check_Status (S, Ok, "storage");
      declare
         Data : Byte_Array renames Buffer.Data.all;
      begin
         for I in Data'Range loop
            Data (I) := Byte (Pick (256));
            if Depth in 9 .. 15 and then I mod 2 = 0 then
               Data (I) := Data (I) mod 2 ** (Depth - 8);
            end if;
         end loop;
      end;
      Info.Visible_Width := Width;
      Info.Visible_Height := Height;
      return Videolib.Internal.Frame_Bridge.Make (Info, Buffer);
   end Noise;

   --  Change everything about a picture of 47 x 33 that the conversion depends on, and the options.
   procedure Vary (F : in out Frames.Frame; Options : out Rendering.Render_Options; Scaled : Boolean) is
      Info : Frames.Frame_Info := Frames.Info (F);
   begin
      Info.Crop_Left := Pick (5);
      Info.Crop_Top := Pick (5);
      Info.Visible_Width := 42 - Pick (20);
      Info.Visible_Height := 28 - Pick (12);
      Info.Display := Frames.Orientation'Val (Pick (8));
      Info.Colour.Matrix :=
        (if Info.Layout.Format = GBR_8 then Identity_Matrix
         else (case Pick (6) is
                  when 0 => BT601_Matrix, when 1 => BT709_Matrix, when 2 => BT2020_NCL_Matrix,
                  when 3 => YCgCo_Matrix, when 4 => SMPTE240M_Matrix, when others => FCC_Matrix));
      Info.Colour.Sample_Range := (if Pick (2) = 0 then Full_Range else Limited_Range);
      Info.Colour.Location := Chroma_Location'Val (Pick (Chroma_Location'Pos (Chroma_Location'Last) + 1));
      Info.Colour.Transfer :=
        (case Pick (4) is when 0 => PQ_Transfer, when 1 => HLG_Transfer, when others => BT709_Transfer);
      Info.Colour.Primaries := (if Pick (2) = 0 then BT2020_Primaries else BT709_Primaries);
      Options := Rendering.Default_Options;
      Options.Chroma := (if Pick (3) = 0 then Rendering.Nearest_Chroma else Rendering.Linear_Chroma);
      Options.Orient := Pick (4) /= 0;
      if Scaled then
         Options.Mode := Rendering.Exact_Size;
         Options.Width := 1 + Pick (90);
         Options.Height := 1 + Pick (70);
      end if;
      Videolib.Internal.Frame_Bridge.Update (F, Info);
   end Vary;

   --  The largest difference between a rendering on the card and Videolib.Rendering.
   function Difference (A, B : Byte_Array) return Natural is
      Result : Natural := 0;
   begin
      for I in A'Range loop
         Result := Natural'Max (Result, abs (Integer (A (I)) - Integer (B (I - A'First + B'First))));
      end loop;
      return Result;
   end Difference;

   procedure Check_Painter (On_Processor : Boolean) is
      Ren         : Card_Rendering.Renderer;
      S, S_2      : Status_Code;
      Cases, Bad  : Natural := 0;
   begin
      Watch;
      Devices.Processor_Only := On_Processor;
      Card_Rendering.Open (Ren, S, Cards.Prefer);
      Check_Status (S, Ok, "open");
      if not Card_Rendering.On_Card (Ren) then
         Ada.Text_IO.Put_Line ("graphics card: no " & (if On_Processor then "software " else "")
                               & "driver that paints: " & Card_Rendering.Reason (Ren));
         Devices.Processor_Only := False;
         Devices.Validate := False;
         return;
      end if;
      for Format in Pixel_Format when Format in YUV420_8 .. YUV444_16 | Gray_8 | Gray_16 | GBR_8 loop
         for Depth in 8 .. 16 when (Depth = 8) = not Is_Deep (Format) and then Depth in 8 | 10 | 12 | 16 loop
            declare
               F : Frames.Frame := Noise (Format, 47, 33, Depth);
            begin
               for Round in 1 .. 60 loop
                  declare
                     Options       : Rendering.Render_Options;
                     Width, Height : Natural;
                     Scaled        : constant Boolean := Round mod 3 = 0;
                     R_1, R_2      : Rendering.Render_Report;
                  begin
                     Vary (F, Options, Scaled);
                     Rendering.Output_Size (Frames.Info (F), Options, Width, Height, S);
                     declare
                        A, B : Byte_Array (1 .. Byte_Offset (Width * Height * 4)) := [others => 0];
                     begin
                        Rendering.Render_To (F, A, Byte_Count (Width * 4), R_1, S, Options);
                        Card_Rendering.Render_To (Ren, F, B, Byte_Count (Width * 4), R_2, S_2, Options);
                        Cases := Cases + 1;
                        if S /= S_2 or else (S = Ok and then not Card_Rendering.On_Card (Ren))
                          or else R_1.Width /= R_2.Width or else R_1.Height /= R_2.Height
                          or else Difference (A, B) > (if Scaled then 1 else 0)
                        then
                           Bad := Bad + 1;
                        end if;
                     end;
                  end;
               end loop;
            end;
         end loop;
      end loop;
      Check (Bad = 0, "pictures that differ from the processor's:" & Bad'Image & " of" & Cases'Image & " on "
             & Card_Rendering.Card_Name (Ren));
      Check (Cases > 500, "cases:" & Cases'Image);
      Ada.Text_IO.Put_Line ("graphics card:" & Cases'Image & " pictures painted by " & Card_Rendering.Card_Name (Ren));
      Card_Rendering.Close (Ren);
      Devices.Processor_Only := False;
      Check_Silence ("painting");
   exception
      when others =>
         Devices.Processor_Only := False;
         raise;
   end Check_Painter;

   procedure Painting (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Painter (False);
   end Painting;

   procedure Painting_In_Software (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Painter (True);
   end Painting_In_Software;

   --  Another device of the same card, as a user interface has one: it imports the images and copies them out.
   package Viewer is

      procedure Open (Works : out Boolean);

      --  Wait for the picture, copy it out, and set the semaphore to what is promised.
      procedure Look (Image : Card_Rendering.Card_Image; Pixels : out Byte_Array);

      procedure Close;

   end Viewer;

   package body Viewer is

      use Interfaces;
      use Videolib.Internal.Vulkan.API;
      use type Devices.Verdict;

      Nothing : constant System.Address := System.Null_Address;

      type Import is record
         Identity  : Natural_64 := 0;
         Image     : aliased Handle := 0;
         Memory    : aliased Handle := 0;
         Semaphore : aliased Handle := 0;
      end record;
      Imports : array (1 .. 16) of Import;
      Count   : Natural := 0;
      Dev     : Devices.Device_Access;

      procedure Need (Code : Result_Code; Name : String) is
      begin
         Check (Code = Success, "the viewer: " & Name & Code'Image);
      end Need;

      procedure Open (Works : out Boolean) is
         Reason : Ada.Strings.Unbounded.Unbounded_String;
      begin
         Count := 0;
         Imports := [others => <>];
         Devices.Acquire_Apart (Dev, Reason);
         Works := Dev /= null;
      end Open;

      procedure Bring_In (Image : Card_Rendering.Card_Image; Into : in out Import) is
         F        : constant Card_Rendering.Image_Facts := Card_Rendering.Facts (Image);
         Outside  : aliased constant External_Memory_Image_Create_Info := (Handle_Types => 1, others => <>);
         Shape    : aliased constant Image_Create_Info :=
           (Next => Outside'Address, Image_Type => 1, Format => 37,
            Extent => (Unsigned_32 (F.Width), Unsigned_32 (F.Height), 1), Mip_Levels => 1, Array_Layers => 1,
            Samples => 1, Usage => Image_Usage_Transfer_Src or Image_Usage_Transfer_Dst or Image_Usage_Sampled,
            others => <>);
         Needs    : aliased Memory_Requirements;
         Kind     : Unsigned_32;
         Found    : Boolean;
         File     : Integer_64;
         S        : Status_Code;
      begin
         Into.Identity := F.Identity;
         Need (Dev.D.Create_Image (Dev.Logical, Shape'Address, Nothing, Into.Image'Address), "image");
         Dev.D.Get_Image_Memory_Requirements (Dev.Logical, Into.Image, Needs'Address);
         Check (Needs.Size = F.Memory_Bytes, "the size of the memory");
         Devices.Find_Memory (Dev.all, Needs.Memory_Type_Bits, 0, Memory_Property_Device_Local, Kind, Found);
         Card_Rendering.Export_Memory (Image, File, S);
         Check (S = Ok and then Found, "a handle to the memory");
         declare
            Own  : aliased constant Memory_Dedicated_Allocate_Info := (Image => Into.Image, others => <>);
            From : aliased constant Import_Memory_Fd_Info :=
              (Next => Own'Address, Handle_Type => 1, Fd => Integer_32 (File), others => <>);
            Info : aliased constant Memory_Allocate_Info :=
              (Next => From'Address, Allocation_Size => F.Memory_Bytes, Memory_Type_Index => Kind, others => <>);
         begin
            Need (Dev.D.Allocate_Memory (Dev.Logical, Info'Address, Nothing, Into.Memory'Address), "memory");
            Need (Dev.D.Bind_Image_Memory (Dev.Logical, Into.Image, Into.Memory, 0), "binding");
         end;
         declare
            Kind : aliased constant Semaphore_Type_Create_Info := (Semaphore_Type => 1, others => <>);
            Info : aliased constant Semaphore_Create_Info := (Next => Kind'Address, others => <>);
         begin
            Need (Dev.D.Create_Semaphore (Dev.Logical, Info'Address, Nothing, Into.Semaphore'Address), "semaphore");
         end;
         Card_Rendering.Export_Semaphore (Image, File, S);
         Check_Status (S, Ok, "a handle to the semaphore");
         declare
            From : aliased constant Import_Semaphore_Fd_Info :=
              (Semaphore => Into.Semaphore, Handle_Type => 1, Fd => Integer_32 (File), others => <>);
         begin
            Need (Dev.D.Import_Semaphore_Fd (Dev.Logical, From'Address), "importing the semaphore");
         end;
      end Bring_In;

      procedure Look (Image : Card_Rendering.Card_Image; Pixels : out Byte_Array) is
         F     : constant Card_Rendering.Image_Facts := Card_Rendering.Facts (Image);
         Whole : constant Image_Subresource_Range := (Image_Aspect_Color, 0, 1, 0, 1);
         Place : Natural := 0;
         Read  : Videolib.Internal.Vulkan.Stores.Buffer;
         Good  : Devices.Verdict;
         Works : Boolean;
         S     : Status_Code;
         Pool  : aliased Handle := 0;
         Commands : aliased System.Address := Nothing;
      begin
         Pixels := [others => 0];
         Check ((for all K in F.Card'Range => F.Card (K) = Dev.Device_UUID (K - 1))
                and then (for all K in F.Driver'Range => F.Driver (K) = Dev.Driver_UUID (K - 1)),
                "the marks of the card and the driver");
         for K in 1 .. Count loop
            if Imports (K).Identity = F.Identity then
               Place := K;
            end if;
         end loop;
         if Place = 0 then
            Count := Count + 1;
            Place := Count;
            Bring_In (Image, Imports (Place));
         end if;
         Videolib.Internal.Vulkan.Stores.Provide
           (Dev.all, Paint_Account, Unsigned_64 (F.Width * F.Height * 4), Buffer_Usage_Transfer_Dst,
            Videolib.Internal.Vulkan.Stores.From_Card, Read, Good);
         Check (Good = Devices.Fine, "a buffer for the viewer");
         declare
            Family : aliased constant Command_Pool_Create_Info :=
              (Queue_Family_Index => Dev.Compute_Family, others => <>);
            Once   : aliased constant Command_Buffer_Begin_Info := (Flags => 1, others => <>);
            Part   : aliased constant Buffer_Image_Copy :=
              (Image_Subresource => (Image_Aspect_Color, 0, 0, 1),
               Image_Extent => (Unsigned_32 (F.Width), Unsigned_32 (F.Height), 1), others => <>);
            Take   : aliased constant Image_Memory_Barrier2 :=
              (Dst_Stage_Mask => Pipeline_Stage_2_All_Transfer, Dst_Access_Mask => Access_2_Transfer_Read,
               Old_Layout => Image_Layout_General, New_Layout => Image_Layout_Transfer_Src_Optimal,
               --  VK_QUEUE_FAMILY_EXTERNAL.
               Src_Queue_Family_Index => Unsigned_32'Last - 1, Dst_Queue_Family_Index => Dev.Compute_Family,
               Image => Imports (Place).Image, Subresource_Range => Whole, others => <>);
            Host   : aliased constant Memory_Barrier2 :=
              (Src_Stage_Mask => Pipeline_Stage_2_All_Transfer, Src_Access_Mask => Access_2_Transfer_Write,
               Dst_Stage_Mask => Pipeline_Stage_2_Host, Dst_Access_Mask => Access_2_Host_Read, others => <>);
            Before : aliased constant Dependency_Info :=
              (Image_Memory_Barrier_Count => 1, Image_Memory_Barriers => Take'Address, others => <>);
            After  : aliased constant Dependency_Info :=
              (Memory_Barrier_Count => 1, Memory_Barriers => Host'Address, others => <>);
            Done   : aliased constant Unsigned_64 := F.Ready + 1;
            Signal : aliased constant Handle := Imports (Place).Semaphore;
            Wait   : aliased constant Semaphore_Wait_Info :=
              (Semaphore_Count => 1, Semaphores => Signal'Address, Values => Done'Address, others => <>);
         begin
            Need (Dev.D.Create_Command_Pool (Dev.Logical, Family'Address, Nothing, Pool'Address), "commands");
            declare
               Info : aliased constant Command_Buffer_Allocate_Info :=
                 (Command_Pool => Pool, Command_Buffer_Count => 1, others => <>);
            begin
               Need (Dev.D.Allocate_Command_Buffers (Dev.Logical, Info'Address, Commands'Address), "commands");
            end;
            Need (Dev.D.Begin_Command_Buffer (Commands, Once'Address), "begin");
            Dev.D.Cmd_Pipeline_Barrier2 (Commands, Before'Address);
            Dev.D.Cmd_Copy_Image_To_Buffer
              (Commands, Imports (Place).Image, Image_Layout_Transfer_Src_Optimal, Read.Object, 1, Part'Address);
            Dev.D.Cmd_Pipeline_Barrier2 (Commands, After'Address);
            Need (Dev.D.End_Command_Buffer (Commands), "end");
            Card_Rendering.Drawn_Until (Image, F.Ready, S);
            Check_Status (S, Invalid_Argument, "a promise of the past");
            Card_Rendering.Drawn_Until (Image, Done, S);
            Check_Status (S, Ok, "a promise");
            Devices.Submit (Dev.all, Dev.Compute_Queue, Commands, Signal, F.Ready, Done, Works);
            Check (Works, "drawing");
            Need (Dev.D.Wait_Semaphores (Dev.Logical, Wait'Address, 5_000_000_000), "waiting");
         end;
         declare
            Source : Byte_Array (Pixels'Range) with Import, Address => Read.Place;
         begin
            Pixels := Source;
         end;
         Videolib.Internal.Vulkan.Stores.Free (Dev.all, Paint_Account, Read);
         Dev.D.Destroy_Command_Pool (Dev.Logical, Pool, Nothing);
      end Look;

      procedure Close is
      begin
         for K in 1 .. Count loop
            Dev.D.Destroy_Semaphore (Dev.Logical, Imports (K).Semaphore, Nothing);
            Dev.D.Destroy_Image (Dev.Logical, Imports (K).Image, Nothing);
            Dev.D.Free_Memory (Dev.Logical, Imports (K).Memory, Nothing);
         end loop;
         Count := 0;
         Devices.Release (Dev);
      end Close;

   end Viewer;

   procedure Shared_Images (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Interfaces.Unsigned_64;
      Ren    : Card_Rendering.Renderer;
      S      : Status_Code;
      Works  : Boolean;
      Report : Rendering.Render_Report;
      Shown  : Natural := 0;
      Last   : Frames.Frame;

      procedure Try (F : Frames.Frame) is
         Options       : Rendering.Render_Options;
         Width, Height : Natural;
         Kept, Copy    : Card_Rendering.Card_Image;
      begin
         for Scaled in Boolean loop
            if Scaled then
               Options.Mode := Rendering.Exact_Size;
               Options.Width := 200;
               Options.Height := 100;
            end if;
            Rendering.Output_Size (Frames.Info (F), Options, Width, Height, S);
            Card_Rendering.Render_Image (Ren, F, Kept, Report, S, Options);
            Check_Status (S, Ok, "an image " & Card_Rendering.Reason (Ren));
            if S = Ok then
               Copy := Kept;
               Card_Rendering.Release (Kept);
               declare
                  A, B : Bytes := new Byte_Array'(1 .. Byte_Offset (Width * Height * 4) => 0);
               begin
                  Viewer.Look (Copy, A.all);
                  Rendering.Render_To (F, B.all, Byte_Count (Width * 4), Report, S, Options);
                  Check (Difference (A.all, B.all) <= (if Scaled then 1 else 0), "the picture seen by another device");
                  Shown := Shown + 1;
                  Free (A);
                  Free (B);
               end;
               Card_Rendering.Release (Copy);
            end if;
         end loop;
      end Try;
   begin
      if not Cards.Report.Shares_Images then
         Card_Note ("sharing images was not tested");
         return;
      end if;
      Watch;
      Card_Rendering.Open (Ren, S, Cards.Require);
      Check_Status (S, Ok, "open");
      Viewer.Open (Works);
      Check (Works, "a second device");
      if not Works or else S /= Ok then
         return;
      end if;
      for Card in Cards.Card_Use range Cards.Off .. Cards.Prefer loop
         exit when not Build_Options.Patented;
         declare
            Reader : Readers.Reader;
            D      : Decoders.Decoder;
            P      : Videolib.Packets.Packet;
            F      : Frames.Frame;
            N      : Natural := 0;
         begin
            Readers.Open_File (Reader, AVC_Place & "MIDR_MW_D.264", Readers.Default_Options, Defaults, S);
            Decoders.Configure (D, Readers.Inspect (Reader).Tracks.First_Element, Readers.Container (Reader), Defaults,
                                S, Card => Card);
            while N < 12 loop
               Readers.Next_Packet (Reader, P, S);
               exit when S /= Ok;
               Decoders.Submit (D, P, S);
               loop
                  Decoders.Receive (D, F, S);
                  exit when S /= Ok;
                  N := N + 1;
                  Try (F);
                  Last := F;
               end loop;
            end loop;
            Decoders.Close (D);
         end;
         Check (Frames.Sample (Last, 1, 5, 5) in 0 .. 255, "a frame can be read after its decoder was closed");
      end loop;
      if Frames.Is_Null (Last) then
         Last := Noise (YUV420_8, 64, 48, 8);
         Try (Last);
      end if;

      --  Images in use are not rendered to: eight can be held, all different.
      declare
         Held : array (1 .. 9) of Card_Rendering.Card_Image;
         function Id (K : Positive) return Natural_64 is (Card_Rendering.Facts (Held (K)).Identity);
      begin
         for K in Held'Range loop
            Card_Rendering.Render_Image (Ren, Last, Held (K), Report, S);
            Check_Status (S, (if K <= 8 then Ok else Would_Block), "image" & K'Image & " held");
         end loop;
         Check ((for all A in 1 .. 8 => (for all B in A + 1 .. 8 => Id (A) /= Id (B))), "all different");
         declare
            Promised : constant Natural_64 := Id (3);
         begin
            Card_Rendering.Drawn_Until (Held (3), Card_Rendering.Facts (Held (3)).Ready + 1, S);
            Card_Rendering.Release (Held (3));
            Card_Rendering.Render_Image (Ren, Last, Held (9), Report, S);
            Check_Status (S, Would_Block, "a promised drawing has not ended");
            Card_Rendering.Release (Held (5));
            Card_Rendering.Render_Image (Ren, Last, Held (9), Report, S);
            Check (S = Ok and then Id (9) /= Promised, "a released image is used again, and only that");
         end;
         for H of Held loop
            Card_Rendering.Release (H);
         end loop;
      end;
      Card_Rendering.Close (Ren);
      Viewer.Close;
      Card_Note (Shown'Image & " images seen by a second device");
      Check_Silence ("shared images");
   end Shared_Images;

   ------------------------------------------------------------------------------------------------------------
   --  M33-05: what the card is for. docs/GRAPHICS_CARD.md has the figures.

   procedure Processor_Load (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Execution_Time.CPU_Time;
      use type Ada.Real_Time.Time_Span;
      Spent : array (Boolean) of Ada.Real_Time.Time_Span := [others => Ada.Real_Time.Time_Span_Zero];

      --  The processor time to decode a video on this task, its pictures left where they are.
      procedure Run (On_Card : Boolean) is
         Reader : Readers.Reader;
         D      : Decoders.Decoder;
         P      : Videolib.Packets.Packet;
         F      : Frames.Frame;
         S      : Status_Code;
         Start  : Ada.Execution_Time.CPU_Time;
         Count  : Natural := 0;
      begin
         Readers.Open_File (Reader, AVC_Place & "CAMA1_TOSHIBA_B.264", Readers.Default_Options, Defaults, S);
         Check_Status (S, Ok, "open");
         Decoders.Configure (D, Readers.Inspect (Reader).Tracks.First_Element, Readers.Container (Reader), Defaults, S,
                             Workers => 1, Card => (if On_Card then Cards.Require else Cards.Off));
         loop
            Readers.Next_Packet (Reader, P, S);
            exit when S /= Ok;
            Start := Ada.Execution_Time.Clock;
            Decoders.Submit (D, P, S);
            Check_Status (S, Ok, "decode");
            loop
               Decoders.Receive (D, F, S);
               exit when S /= Ok;
               Count := Count + 1;
            end loop;
            Spent (On_Card) := Spent (On_Card) + (Ada.Execution_Time.Clock - Start);
         end loop;
         Decoders.Drain (D, S);
         loop
            Decoders.Receive (D, F, S);
            exit when S /= Ok;
            Count := Count + 1;
         end loop;
         Check (Count > 0, "pictures" & On_Card'Image & S'Image);
         Decoders.Close (D);
      end Run;
   begin
      Check (Videolib.Capabilities.Card_Support (VP9) /= Videolib.Capabilities.Verified, "VP9 on a card: no claim");
      if not Has_Decoder then
         Card_Note ("speed was not measured");
         return;
      end if;
      for On_Card in Boolean loop
         Run (On_Card);
      end loop;
      Card_Note
        ("processor time for a video" & Duration'Image (Ada.Real_Time.To_Duration (Spent (False))) & " s without it,"
         & Duration'Image (Ada.Real_Time.To_Duration (Spent (True))) & " s with it");
      Check (Spent (True) * 2 < Spent (False), "the card saves at least half of the processor's work");
   end Processor_Load;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Conformance_1'Access, "M33-01 H.264 conformance streams on the card, part 1");
      Register_Routine (T, Conformance_2'Access, "M33-01 H.264 conformance streams on the card, part 2");
      Register_Routine (T, Conformance_3'Access, "M33-01 H.264 conformance streams on the card, part 3");
      Register_Routine (T, Conformance_4'Access, "M33-01 H.264 conformance streams on the card, part 4");
      Register_Routine (T, No_Driver'Access, "M33-02 without a driver: the processor decodes, Require refuses");
      Register_Routine (T, Unsuited'Access, "M33-02 videos that cards do not decode");
      Register_Routine (T, Lost_Device'Access, "M33-02 a device that is lost while decoding");
      Register_Routine (T, Resets_And_Seeks'Access, "M33-03 resets and seeks");
      Register_Routine (T, Changes'Access, "M33-03 sizes, profiles and depths that change");
      Register_Routine (T, Several_At_Once'Access, "M33-03 several decoders at once");
      Register_Routine (T, Memory_Limits'Access, "M33-03 limits on the memory of the card");
      Register_Routine (T, Painting'Access, "M33-04 painting on the card equals the processor's");
      Register_Routine (T, Painting_In_Software'Access, "M33-04 painting with a driver in software");
      Register_Routine (T, Shared_Images'Access, "M33-04 images for another device, never reused while in use");
      Register_Routine (T, Processor_Load'Access, "M33-05 the card relieves the processor");
   end Register_Tests;

end Videolib.Testing.Test_Cards;

with Interfaces;
with Videolib.Decoders;
with Videolib.Frames;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;
with Videolib.Tracks;
with Videolib.Internal.Bit_Readers;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Testing.Support;

package body Videolib.Testing.Test_Core is

   use Videolib.Testing.Support;
   use Videolib.Pixel_Formats;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Integer_32;
   use type Videolib.Decoders.Decoder_State;
   use type Ada.Streams.Stream_Element;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M2 core"));

   ------------------------------------------------------------------------------------------------------------
   --  M2-01 bit readers.

   procedure Bit_Readers (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Internal.Bit_Readers;
      Data : aliased constant Byte_Array := [2#1010_0110#, 2#0100_1100#, 16#FF#, 16#00#, 16#12#, 16#34#];
   begin
      declare
         R : Reader (Data'Access);
      begin
         Check (Read_Bits (R, 3) = 2#101# and then Read_Bits (R, 5) = 2#00110#, "MSB first across fields");
         --  0100 1100: ue reads 010 -> 1, then 011 -> 2.
         Check (Read_UE (R) = 1 and then Read_UE (R) = 2, "ue(v) values");
         Check (Read_Bits (R, 2) = 0, "remaining bits of the byte");
         Check (Byte_Aligned (R) and then Read_Bits (R, 16) = 16#FF00#, "aligned 16 bits");
         Check (Read_Bits (R, 16) = 16#1234# and then Bits_Left (R) = 0, "the last bits");
         Check (Read_Bits (R, 1) = 0 and then R.Failed, "reading past the end fails and sticks");
      end;
      declare
         R : Reader (Data'Access);
      begin
         R.Order := LSB_First;
         --  2#1010_0110#: LSB first the bits are 0,1,1,0,0,1,0,1.
         Check (Read_Bits (R, 3) = 2#110# and then Read_Bits (R, 5) = 2#10100#, "LSB first");
      end;
      declare
         --  se(v): codes 1 -> 1, 2 -> -1, 3 -> 2, 4 -> -2: 010 011 00100 00101 then padding.
         V : aliased constant Byte_Array := [2#0100_1100#, 2#1000_0101#];
         R : Reader (V'Access);
      begin
         Check (Read_SE (R) = 1 and then Read_SE (R) = -1 and then Read_SE (R) = 2 and then Read_SE (R) = -2,
                "se(v) values");
      end;
      declare
         --  32 leading zeros: no legal 32-bit code; it fails rather than wraps.
         Z : aliased constant Byte_Array := [0, 0, 0, 0, 16#80#, 0, 0, 0, 0];
         R : Reader (Z'Access);
         Ignored : Interfaces.Unsigned_32;
      begin
         Ignored := Read_UE (R);
         Check (R.Failed, "overlong Exp-Golomb prefix fails");
      end;
      declare
         --  31 leading zeros and 31 ones: the largest value, 2**32 - 2.
         M : aliased constant Byte_Array := [0, 0, 0, 1, 16#FF#, 16#FF#, 16#FF#, 16#FE#];
         R : Reader (M'Access);
      begin
         Check (Read_UE (R) = 16#FFFF_FFFE# and then not R.Failed, "maximum-length ue(v)");
      end;
      declare
         --  A truncated code word: the prefix promises more bits than there are.
         C : aliased constant Byte_Array := [2#0000_0001#];
         R : Reader (C'Access);
         Ignored : Interfaces.Unsigned_32;
      begin
         Ignored := Read_UE (R);
         Check (R.Failed, "truncated ue(v) fails");
      end;
      declare
         Table : constant VLC_Table := [(1, 2#1#, 10), (2, 2#01#, 20), (3, 2#001#, 30)];
         V     : aliased constant Byte_Array := [2#1010_0100#];
         R     : Reader (V'Access);
      begin
         Check (Read_VLC (R, Table, 3) = 10 and then Read_VLC (R, Table, 3) = 20
                and then Read_VLC (R, Table, 3) = 30, "VLC symbols");
         Check (Read_VLC (R, Table, 3) = 0 and then R.Failed, "an unmatched code fails");
      end;
      declare
         R : Reader (Data'Access);
      begin
         Restrict (R, Data'First + 2, Data'First + 3);
         Check (Read_Bits (R, 16) = 16#FF00# and then Bits_Left (R) = 0, "restricted range");
         Check (Read_Signed (R, 4) = 0 and then R.Failed, "restricted end");
      end;
   end Bit_Readers;

   ------------------------------------------------------------------------------------------------------------
   --  M2-02 geometry.

   procedure Geometry (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      L : Frame_Layout;
      S : Status_Code;
   begin
      Compute_Layout (YUV420_8, 1, 1, 8, 1, L, S);
      Check (S = Ok and then L.Planes (2).Width = 1 and then L.Planes (2).Height = 1 and then L.Total_Bytes = 3,
             "1x1 4:2:0");
      Compute_Layout (YUV420_8, 5, 3, 8, 1, L, S);
      Check (S = Ok and then L.Planes (2).Width = 3 and then L.Planes (3).Height = 2
             and then L.Total_Bytes = 15 + 6 + 6, "odd 4:2:0 rounds chroma up");
      Compute_Layout (YUV422_8, 5, 3, 8, 16, L, S);
      Check (S = Ok and then L.Planes (1).Stride = 16 and then L.Planes (2).Width = 3 and then L.Planes (2).Height = 3,
             "4:2:2 with aligned stride");
      --  The last row needs only its row bytes, not the stride padding.
      Check (Is_Valid (L, L.Total_Bytes - 13) and then not Is_Valid (L, L.Total_Bytes - 14), "layout fits its storage");
      Compute_Layout (YUV420_16, 4, 4, 10, 1, L, S);
      Check (S = Ok and then L.Planes (1).Row_Bytes = 8 and then L.Bit_Depth = 10, "16-bit storage");
      Compute_Layout (YUV420_16, 4, 4, 8, 1, L, S);
      Check_Status (S, Invalid_Argument, "16-bit storage needs depth 9 .. 16");
      Compute_Layout (YUYV_422, 5, 2, 8, 1, L, S);
      Check_Status (S, Invalid_Argument, "YUY2 needs an even width");
      Compute_Layout (RGB_24, 0, 2, 8, 1, L, S);
      Check_Status (S, Invalid_Argument, "zero width");
      Compute_Layout (RGBA_32, Natural'Last, Natural'Last, 8, 1, L, S);
      Check_Status (S, Over_Limit, "integer maxima refused");
      Compute_Layout (YUV444_8, 4, 4, 8, 1, L, S);
      L.Planes (2).Offset := 8;
      Check (not Is_Valid (L, 1_000), "overlapping planes refused");
      Compute_Layout (YUV444_8, 4, 4, 8, 1, L, S);
      L.Planes (1).Stride := 3;
      Check (not Is_Valid (L, 1_000), "stride shorter than a row refused");
   end Geometry;

   --  A frame of Format filled from a formula, built through the bridge as a decoder would.
   function Make_Frame (Format : Pixel_Format; W, H : Positive; Account : Videolib.Internal.Memory_Budget.Account)
      return Videolib.Frames.Frame
   is
      use Videolib.Internal;
      L       : Frame_Layout;
      S       : Status_Code;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
   begin
      Compute_Layout (Format, W, H, 8, 16, L, S);
      Buffers.Allocate (Storage, Account, L.Total_Bytes, S);
      for I in Storage.Data'Range loop
         Storage.Data (I) := Byte (I mod 256);
      end loop;
      Info.Layout := L;
      Info.Visible_Width := W;
      Info.Visible_Height := H;
      return Frame_Bridge.Make (Info, Storage);
   end Make_Frame;

   procedure Frame_Views (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Videolib.Internal;
      Account : constant Memory_Budget.Account := Memory_Budget.Create (1_000_000);
      F       : Videolib.Frames.Frame := Make_Frame (YUV420_8, 5, 3, Account);
      Target  : Byte_Array (1 .. 100) := [others => 0];
      S       : Status_Code;
      Rows    : Natural := 0;
      procedure Visit (Data : Byte_Array; Layout : Plane_Layout) is
      begin
         Rows := Layout.Height;
         Check (Data'Length = Natural (Byte_Count (Layout.Height - 1) * Layout.Stride + Layout.Row_Bytes),
                "the view covers exactly the plane");
      end Visit;
   begin
      Videolib.Frames.Read_Plane (F, 2, Visit'Access);
      Check (Rows = 2, "chroma plane rows");
      Videolib.Frames.Copy_Plane (F, 1, Target, 5, S);
      Check (S = Ok and then Target (6) = Byte ((16 + 1) mod 256), "copy with a packed stride");
      Videolib.Frames.Copy_Plane (F, 1, Target, 4, S);
      Check_Status (S, Invalid_Argument, "stride shorter than a row");
      Videolib.Frames.Copy_Plane (F, 1, Target (1 .. 14), 5, S);
      Check_Status (S, Invalid_Argument, "storage too small");
      Check (Videolib.Frames.Sample (F, 1, 4, 2) = Natural ((2 * 16 + 4 + 1) mod 256), "sample at the corner");
      Videolib.Frames.Release (F);
      Check (Videolib.Frames.Is_Null (F) and then Memory_Budget.Live (Account) = 0, "release frees and uncharges");
   end Frame_Views;

   ------------------------------------------------------------------------------------------------------------
   --  A fake codec with one frame of reordering delay, hidden pictures and injected errors.
   --  Payload byte 1: 'P' visible picture, 'H' hidden (reference only), 'E' error; byte 2 the sample value.

   type Fake_Codec is new Videolib.Internal.Codecs.Codec_Decoder with record
      Held     : Videolib.Frames.Frame;
      Consumed : Natural := 0;
   end record;

   overriding procedure Configure
     (Codec  : in out Fake_Codec;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Status : out Status_Code);

   overriding procedure Decode
     (Codec  : in out Fake_Codec;
      Item   : Videolib.Packets.Packet;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Flush
     (Codec  : in out Fake_Codec;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code);

   overriding procedure Reset (Codec : in out Fake_Codec; Env : in out Videolib.Internal.Codecs.Environment);

   overriding procedure Close (Codec : in out Fake_Codec);

   overriding procedure Configure
     (Codec  : in out Fake_Codec;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Configure;

   overriding procedure Decode
     (Codec  : in out Fake_Codec;
      Item   : Videolib.Packets.Packet;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code)
   is
      Data : constant Byte_Array := Videolib.Packets.Payload (Item);
   begin
      Codec.Consumed := Codec.Consumed + 1;
      if Data'Length /= 2 or else Data (1) = Character'Pos ('E') then
         Status := Malformed;
         return;
      elsif Data (1) = Character'Pos ('H') then
         Status := Ok;
         return;
      end if;
      declare
         F : Videolib.Frames.Frame := Make_Frame (Gray_8, 1, 1, Env.Account);
         S : Videolib.Internal.Buffers.Shared_Buffer := Videolib.Internal.Frame_Bridge.Storage (F);
         Info : Videolib.Frames.Frame_Info := Videolib.Frames.Info (F);
      begin
         S.Data (1) := Data (2);
         Info.PTS := Videolib.Packets.Info (Item).PTS;
         Videolib.Internal.Frame_Bridge.Update (F, Info);
         if not Videolib.Frames.Is_Null (Codec.Held) then
            Sink.Emit (Codec.Held);
         end if;
         Codec.Held := F;
         S.Clear;
      end;
      Status := Ok;
   end Decode;

   overriding procedure Flush
     (Codec  : in out Fake_Codec;
      Env    : in out Videolib.Internal.Codecs.Environment;
      Sink   : in out Videolib.Internal.Codecs.Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      if not Videolib.Frames.Is_Null (Codec.Held) then
         Sink.Emit (Codec.Held);
         Videolib.Frames.Release (Codec.Held);
      end if;
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out Fake_Codec; Env : in out Videolib.Internal.Codecs.Environment) is
   begin
      Videolib.Frames.Release (Codec.Held);
   end Reset;

   overriding procedure Close (Codec : in out Fake_Codec) is
   begin
      Videolib.Frames.Release (Codec.Held);
   end Close;

   type Fake_Access is access all Fake_Codec;

   Last_Fake : Fake_Access := null;

   function New_Fake return Videolib.Internal.Codecs.Codec_Access is
      Result : constant Videolib.Internal.Codecs.Codec_Access := new Fake_Codec;
   begin
      Last_Fake := Fake_Access (Result);
      return Result;
   end New_Fake;

   function Fake_Packet (Kind : Character; Value : Natural; PTS : Tick) return Videolib.Packets.Packet is
      P : Videolib.Packets.Packet;
      S : Status_Code;
   begin
      Videolib.Packets.Create
        (P, (Track => 1, PTS => Videolib.Timestamps.At_Tick (PTS), others => <>),
         [Byte (Character'Pos (Kind)), Byte (Value)], 1_000, S);
      return P;
   end Fake_Packet;

   procedure Decoder_State_Machine (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      D      : Videolib.Decoders.Decoder;
      Track  : Videolib.Tracks.Track_Info;
      S      : Status_Code;
      F      : Videolib.Frames.Frame;
      Bounds : constant Videolib.Limits.Limit_Set :=
        (Videolib.Limits.Default_Limits with delta Max_Output_Queue_Frames => 1);
      Seen   : array (1 .. 10) of Boolean := [others => False];
      procedure Take (Expected : Natural) is
      begin
         Videolib.Decoders.Receive (D, F, S);
         Check_Status (S, Ok, "receive frame" & Natural'Image (Expected));
         Check (Videolib.Frames.Sample (F, 1, 0, 0) = Expected, "frame value" & Natural'Image (Expected));
         Check (not Seen (Expected), "no duplicate frame");
         Seen (Expected) := True;
      end Take;
   begin
      Videolib.Internal.Codecs.Test_Factory := New_Fake'Access;
      Track.Id := 1;
      Track.Kind := Videolib.Tracks.Video_Track;
      Track.Codec := Other_Video;
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 1, 0), S);
      Check_Status (S, Invalid_State, "submit before configure");
      Videolib.Decoders.Configure (D, Track, Unknown_Container, Bounds, S, Workers => 1);
      Check (S = Ok and then Videolib.Decoders.State (D) = Videolib.Decoders.Ready, "configured");
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 1, 0), S);
      Check_Status (S, Ok, "first packet");
      Videolib.Decoders.Receive (D, F, S);
      Check_Status (S, Need_Input, "delayed output");
      Videolib.Decoders.Submit (D, Fake_Packet ('H', 9, 1), S);
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 2, 2), S);
      Check (Videolib.Decoders.Queued (D) = 1, "the hidden picture made no frame");
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 3, 3), S);
      Check_Status (S, Need_Output, "queue full");
      Check (Last_Fake.Consumed = 3, "a refused packet is not consumed");
      Take (1);
      Check (Videolib.Frames.Info (F).Sequence = 0 and then Videolib.Frames.Info (F).Generation = 0, "stamped");
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 3, 3), S);
      Check_Status (S, Ok, "resubmitted after receiving");
      Take (2);
      Videolib.Decoders.Drain (D, S);
      Check (S = Ok and then Videolib.Decoders.State (D) = Videolib.Decoders.Draining, "draining");
      Videolib.Decoders.Drain (D, S);
      Check_Status (S, Ok, "drain is idempotent");
      Take (3);
      Videolib.Decoders.Receive (D, F, S);
      Check_Status (S, End_Of_Stream, "end after the drain");
      Videolib.Decoders.Receive (D, F, S);
      Check_Status (S, End_Of_Stream, "end is stable");
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 4, 4), S);
      Check_Status (S, Invalid_State, "submit after drain");
      Videolib.Decoders.Reset (D, S);
      Check (S = Ok and then Videolib.Decoders.Generation (D) = 1, "reset increments the generation");
      Videolib.Decoders.Submit (D, Fake_Packet ('E', 0, 5), S);
      Check (S = Malformed and then Videolib.Decoders.State (D) = Videolib.Decoders.Failed, "fatal error");
      Videolib.Decoders.Receive (D, F, S);
      Check_Status (S, Malformed, "failure is reported by receive");
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 5, 6), S);
      Check_Status (S, Invalid_State, "no decoding after failure");
      Videolib.Decoders.Reset (D, S);
      Videolib.Decoders.Submit (D, Fake_Packet ('P', 5, 6), S);
      Videolib.Decoders.Drain (D, S);
      Take (5);
      Check (Videolib.Frames.Info (F).Generation = 2, "new generation after reset");
      Videolib.Decoders.Close (D);
      Videolib.Internal.Codecs.Test_Factory := null;
   end Decoder_State_Machine;

   ------------------------------------------------------------------------------------------------------------
   --  M2-03 retained frames.

   function Raw_Track (Format : Pixel_Format; W, H : Positive) return Videolib.Tracks.Track_Info is
      T : Videolib.Tracks.Track_Info;
   begin
      T.Id := 1;
      T.Kind := Videolib.Tracks.Video_Track;
      T.Codec := Raw_Video;
      T.Video.Size_Known := True;
      T.Video.Coded_Width := W;
      T.Video.Coded_Height := H;
      T.Video.Format_Known := True;
      T.Video.Native_Format := Format;
      T.Video.Bit_Depth := 8;
      return T;
   end Raw_Track;

   procedure Retained_Frames (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      F     : Videolib.Frames.Frame;
      S     : Status_Code;
      Live, Peak : Byte_Count;
      P     : Videolib.Packets.Packet;
      Data  : constant Byte_Array (1 .. 16) := [others => 77];
   begin
      Videolib.Packets.Create (P, (Track => 1, others => <>), Data, 1_000, S);
      declare
         D : Videolib.Decoders.Decoder;
      begin
         Videolib.Decoders.Configure (D, Raw_Track (Gray_8, 4, 4), Unknown_Container, Videolib.Limits.Default_Limits,
                                      S, Workers => 1);
         Videolib.Decoders.Submit (D, P, S);
         Videolib.Decoders.Receive (D, F, S);
         Check_Status (S, Ok, "raw frame");
         Videolib.Decoders.Accounting (D, Live, Peak);
         Check (Live >= Videolib.Frames.Storage_Bytes (F), "the retained frame is charged");
         Videolib.Decoders.Close (D);
      end;
      Check (Videolib.Frames.Sample (F, 1, 3, 3) = 77, "frame valid after the decoder is gone");
      Videolib.Frames.Release (F);
      --  Exhaustion: a session too small for one frame.
      declare
         D : Videolib.Decoders.Decoder;
      begin
         Videolib.Decoders.Configure (D, Raw_Track (Gray_8, 4, 4), Unknown_Container,
                                      (Videolib.Limits.Default_Limits with delta Max_Session_Memory => 32), S,
                                      Workers => 1);
         Videolib.Decoders.Submit (D, P, S);
         Check_Status (S, Over_Limit, "bounded exhaustion");
         Videolib.Decoders.Accounting (D, Live, Peak);
         Check (Live = 0, "nothing left charged after the refusal");
      end;
   end Retained_Frames;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Bit_Readers'Access, "M2-01 bit order, Exp-Golomb, VLC and boundaries");
      Register_Routine (T, Geometry'Access, "M2-02 plane geometry, odd sizes, maxima and aliasing");
      Register_Routine (T, Frame_Views'Access, "M2-02 read-only plane views and checked copies");
      Register_Routine (T, Retained_Frames'Access, "M2-03 frames outlive their decoder; exhaustion is bounded");
      Register_Routine (T, Decoder_State_Machine'Access, "M2-04 decoder state machine with a delaying fake codec");
   end Register_Tests;

end Videolib.Testing.Test_Core;

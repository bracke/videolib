with Ada.Containers.Vectors;
with Ada.Numerics.Elementary_Functions;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with Videolib.Cards;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Encoders;
with Videolib.Frames;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Testing.Build_Options;
with Videolib.Testing.Support;
with Videolib.Tracks;
with Videolib_Fixtures.Encoded;

--  What needs a card that encodes tests the way back to the processor where there is none, as on the computers of
--  continuous integration; Card_Note prints which it was. docs/GRAPHICS_CARD.md names the card that the results were
--  recorded with. That FFmpeg decodes the same pictures is what tools/confirm_encoders shows.
package body Videolib.Testing.Test_Card_Encoders is

   use Videolib.Encoders;
   use Videolib.Testing.Support;
   use type Byte_Offset;
   use type Byte_Array;
   use type Videolib.Cards.Card_Use;
   use type Videolib.Diagnostics.Diagnostic_Code;
   package Cards renames Videolib.Cards;
   package Devices renames Videolib.Internal.Vulkan.Devices;
   package Encoded renames Videolib_Fixtures.Encoded;
   use type Devices.Device_Access;
   use type Videolib.Internal.Vulkan.API.Result_Code;

   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Frames.Frame, Videolib.Frames."=");
   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   Defaults : constant Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits;

   function Name (T : Test) return AUnit.Message_String is (AUnit.Format ("M38 encoding on the graphics card"));

   function Has_Encoder return Boolean is (Build_Options.Patented and then Cards.Report.Encodes_AVC);

   procedure Card_Note (Text : String) is
      R : constant Cards.Card_Report := Cards.Report;
   begin
      Ada.Text_IO.Put_Line
        ("graphics card: " & Text & "; "
         & (if R.Encodes_AVC then Ada.Strings.Unbounded.To_String (R.Name) else "none that encodes"));
   end Card_Note;

   type Numbers is array (Positive range <>) of Positive;
   subtype Kilobits is Numbers;

   Heard : Natural := 0;

   procedure Check_Silence (Where : String) is
      Now : constant Natural := Devices.Complaints;
   begin
      Check (Now = Heard, Where & ": the validation layer complains: " & Devices.First_Complaint);
      Heard := Now;
      Devices.Validate := False;
   end Check_Silence;

   function Pictures_Of (Width, Height, Count : Positive) return Picture_Vectors.Vector is
      Result : Picture_Vectors.Vector;
      Status : Status_Code;

      procedure Keep (Picture : Videolib.Frames.Frame) is
      begin
         Result.Append (Picture);
      end Keep;
   begin
      Encoded.Decode (Encoded.Moving (Width, Height, Count), Keep'Access, Status);
      Check_Status (Status, Ok, "making pictures");
      return Result;
   end Pictures_Of;

   type Stream is record
      Track    : Videolib.Tracks.Track_Info;
      Packets  : Packet_Vectors.Vector;
      Status   : Status_Code := Ok;
      On_Card  : Natural := 0;             --  pictures after which the card was in use
      Not_Used, Lost : Natural := 0;       --  diagnostics
      Reason   : Ada.Strings.Unbounded.Unbounded_String;
      Live     : Byte_Count := 0;
   end record;

   function Bytes (Item : Stream) return Natural_64 is
      Total : Natural_64 := 0;
   begin
      for P of Item.Packets loop
         Total := Total + Natural_64 (P.Size);
      end loop;
      return Total;
   end Bytes;

   function Data_Of (P : Videolib.Packets.Packet) return Byte_Array is
      Result : Byte_Array (1 .. Byte_Offset (P.Size));

      procedure Copy (Data : Byte_Array) is
      begin
         Result := Data;
      end Copy;
   begin
      P.Read_Payload (Copy'Access);
      return Result;
   end Data_Of;

   procedure Lose_Device is
      Shared : Devices.Device_Access;
      Reason : Ada.Strings.Unbounded.Unbounded_String;
   begin
      Devices.Acquire (Shared, Reason, Devices.Encoding);
      if Shared /= null then
         --  What a real loss leaves unfinished on the card must not be freed under it here.
         Check (Shared.D.Device_Wait_Idle (Shared.Logical) = Videolib.Internal.Vulkan.API.Success, "idle");
         Shared.Lost := True;
         Devices.Release (Shared);
      end if;
   end Lose_Device;

   --  After Break_At pictures the device is declared lost.
   function Encode
     (Pictures : Picture_Vectors.Vector;
      Settings : Encoder_Settings;
      Card     : Cards.Card_Use := Cards.Prefer;
      Bounds   : Videolib.Limits.Limit_Set := Defaults;
      Break_At : Natural := 0) return Stream
   is
      Coder  : Encoder;
      Result : Stream;
      Status : Status_Code;
      Peak   : Byte_Count;

      procedure Take is
         Packet : Videolib.Packets.Packet;
         Answer : Status_Code;
      begin
         loop
            Receive (Coder, Packet, Answer);
            exit when Answer /= Ok;
            Result.Packets.Append (Packet);
         end loop;
      end Take;

      procedure Look is
      begin
         for K in 1 .. Videolib.Encoders.Diagnostics (Coder).Count loop
            declare
               One : constant Videolib.Diagnostics.Diagnostic := Videolib.Encoders.Diagnostics (Coder).Items (K);
            begin
               if One.Code = Videolib.Diagnostics.Codec_Card_Not_Used then
                  Result.Not_Used := Result.Not_Used + 1;
                  Result.Reason := Ada.Strings.Unbounded.To_Unbounded_String (Videolib.Diagnostics.Detail_Text (One));
               elsif One.Code = Videolib.Diagnostics.Codec_Card_Lost then
                  Result.Lost := Result.Lost + 1;
               end if;
            end;
         end loop;
      end Look;
   begin
      Configure (Coder, Pictures.First_Element.Info, Settings, Bounds, Status, Card => Card);
      if Status = Ok then
         Result.Track := Track (Coder);
         for K in 1 .. Pictures.Last_Index loop
            Submit (Coder, Pictures (K), Status);
            exit when Status /= Ok;
            Result.On_Card := Result.On_Card + Boolean'Pos (On_Card (Coder));
            Take;
            if K = Break_At then
               Lose_Device;
            end if;
         end loop;
         if Status = Ok then
            Drain (Coder, Status);
            Take;
         end if;
      end if;
      Result.Status := Status;
      Look;
      Close (Coder);
      Accounting (Coder, Result.Live, Peak);
      --  The packets are still there, each with 64 bytes to look after it.
      Result.Live := Result.Live - Byte_Count (Bytes (Result)) - 64 * Byte_Count (Result.Packets.Length);
      return Result;
   end Encode;

   --  The mean square error of luma.
   function Error_Of (Left, Right : Videolib.Frames.Frame) return Float is
      Info : constant Videolib.Frames.Frame_Info := Left.Info;
      Kept : Byte_Array (1 .. Byte_Offset (Info.Visible_Width * Info.Visible_Height));
      Sum  : Float := 0.0;

      procedure Keep (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Y in 0 .. Info.Visible_Height - 1 loop
            for X in 0 .. Info.Visible_Width - 1 loop
               Kept (Byte_Offset (Y * Info.Visible_Width + X) + 1) :=
                 Data (Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride) + Byte_Offset (X));
            end loop;
         end loop;
      end Keep;

      procedure Compare (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
      begin
         for Y in 0 .. Info.Visible_Height - 1 loop
            for X in 0 .. Info.Visible_Width - 1 loop
               Sum := Sum
                 + (Float (Kept (Byte_Offset (Y * Info.Visible_Width + X) + 1))
                    - Float (Data (Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride) + Byte_Offset (X)))) ** 2;
            end loop;
         end loop;
      end Compare;
   begin
      Left.Read_Plane (1, Keep'Access);
      Right.Read_Plane (1, Compare'Access);
      return Sum / Float (Kept'Length);
   end Error_Of;

   function Decoded (Item : Stream; Name : String; Card : Cards.Card_Use := Cards.Off) return Picture_Vectors.Vector is
      D      : Videolib.Decoders.Decoder;
      Result : Picture_Vectors.Vector;
      Status : Status_Code;

      procedure Take is
         F      : Videolib.Frames.Frame;
         Answer : Status_Code;
      begin
         loop
            Videolib.Decoders.Receive (D, F, Answer);
            exit when Answer /= Ok;
            Result.Append (F);
         end loop;
      end Take;
   begin
      Videolib.Decoders.Configure (D, Item.Track, Unknown_Container, Defaults, Status, Card => Card);
      Check_Status (Status, Ok, Name & ": configuring the decoder");
      for P of Item.Packets loop
         exit when Status /= Ok;
         Videolib.Decoders.Submit (D, P, Status);
         Check_Status (Status, Ok, Name & ": decoding");
         Take;
      end loop;
      Videolib.Decoders.Drain (D, Status);
      Take;
      Check (Videolib.Decoders.Diagnostics (D).Count = 0 or else Card /= Cards.Off, Name & ": the decoder complains");
      return Result;
   end Decoded;

   --  Every picture is there, at its time, and looks like the source.
   procedure Check_Pictures
     (Pictures : Picture_Vectors.Vector; Item : Stream; Name : String; Least : Float; Key_Interval : Positive := 250)
   is
      Got  : constant Picture_Vectors.Vector := Decoded (Item, Name);
      Last : Tick := Tick'First;
      Keys : Natural := 0;
   begin
      Check_Status (Item.Status, Ok, Name);
      Check (Item.Live = 0, Name & ": memory left" & Item.Live'Image & " of" & Bytes (Item)'Image);
      Check (Item.Packets.Last_Index = Pictures.Last_Index, Name & ": packets" & Item.Packets.Last_Index'Image);
      for P of Item.Packets loop
         Check (P.Info.DTS.Known and then P.Info.DTS.Value > Last, Name & ": times of decoding rise");
         Check (P.Info.DTS.Value <= P.Info.PTS.Value, Name & ": decoded before it is shown");
         Last := P.Info.DTS.Value;
         Keys := Keys + Boolean'Pos (P.Info.Keyframe);
      end loop;
      Check (Item.Packets.First_Element.Info.Keyframe, Name & ": begins with a key picture");
      if Item.Lost = 0 and then Item.On_Card > 0 then
         Check (Keys = (Pictures.Last_Index + Key_Interval - 1) / Key_Interval, Name & ": key pictures" & Keys'Image);
      end if;
      Check (Got.Last_Index = Pictures.Last_Index, Name & ": pictures" & Got.Last_Index'Image);
      for K in 1 .. Natural'Min (Got.Last_Index, Pictures.Last_Index) loop
         declare
            Error : constant Float := Float'Max (Error_Of (Pictures (K), Got (K)), 0.001);
            PSNR  : constant Float := 10.0 * Ada.Numerics.Elementary_Functions.Log (65_025.0 / Error, 10.0);
         begin
            Check (Got (K).Info.PTS.Value = Pictures (K).Info.PTS.Value, Name & ": time of" & K'Image);
            Check (PSNR >= Least, Name & ": picture" & K'Image & " has" & Integer (PSNR)'Image & " dB");
         end;
      end loop;
   end Check_Pictures;

   Usual : constant Encoder_Settings :=
     (Codec => AVC, Quality => 70, Rate_Known => True, Frame_Rate => (25, 1), others => <>);

   ------------------------------------------------------------------------------------------------------------
   --  M38-01

   procedure Settings_Of_All_Kinds (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Picture_Vectors.Vector;
      Taken    : Natural := 0;
      Count    : Natural := 0;

      procedure Try (Name : String; Settings : Encoder_Settings; Least : Float) is
         Made : constant Stream := Encode (Pictures, Settings);
      begin
         Check_Pictures
           (Pictures, Made, Name, Least, (if Settings.Key_Interval = 0 then 250 else Settings.Key_Interval));
         Check ((Made.On_Card = Pictures.Last_Index) = Has_Encoder and then Made.Lost = 0, Name & ": on the card");
         Check ((Made.Not_Used = 0) = Has_Encoder, Name & ": a note where there is no card: "
                & Ada.Strings.Unbounded.To_String (Made.Reason));
         Count := Count + 1;
         Taken := Taken + Boolean'Pos (Made.On_Card > 0);
      end Try;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Devices.Validate := True;
      Pictures := Pictures_Of (320, 240, 20);
      Try ("usual", Usual, 32.0);
      for Effort in Effort_Level loop
         for Profile in H264_Profile loop
            Try (Profile'Image & " " & Effort'Image,
                 (Usual with delta Profile => Profile, Effort => Effort), 30.0);
         end loop;
      end loop;
      Try ("without pictures between", (Usual with delta Between => False), 32.0);
      Try ("every picture a key", (Usual with delta Key_Interval => 1), 32.0);
      Try ("short groups", (Usual with delta Key_Interval => 5), 32.0);
      Try ("groups of two", (Usual with delta Key_Interval => 2), 32.0);
      Try ("best quality", (Usual with delta Quality => 100), 42.0);
      Try ("worst quality", (Usual with delta Quality => 1), 15.0);
      Pictures := Pictures_Of (322, 242, 7);
      Try ("322x242", Usual, 32.0);
      Pictures := Pictures_Of (1_920, 1_080, 5);
      Try ("1920x1080", Usual, 32.0);
      Pictures := Pictures_Of (130, 144, 4);
      Try ("130x144", Usual, 30.0);
      Pictures := Pictures_Of (320, 240, 1);
      Try ("a single picture", Usual, 32.0);
      Card_Note (Taken'Image & " of" & Count'Image & " streams encoded on it");
      Check_Silence ("settings");
   end Settings_Of_All_Kinds;

   procedure Bit_Rates (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Picture_Vectors.Vector;
   begin
      if not Has_Encoder then
         return;
      end if;
      Pictures := Pictures_Of (352, 288, 200);
      for Rate of Kilobits'[300, 1_000, 3_000] loop
         for Between in Boolean loop
            declare
               Made : constant Stream :=
                 Encode (Pictures, (Usual with delta Bit_Rate => 1_000 * Natural_64 (Rate), Between => Between));
               Got  : constant Float := Float (Bytes (Made)) * 8.0 / 8.0 / 1_000.0;
            begin
               Check_Pictures (Pictures, Made, Rate'Image & " kbit/s", 18.0);
               Check (abs (Got / Float (Rate) - 1.0) < 0.15,
                      Rate'Image & " kbit/s asked, got" & Integer (Got)'Image);
               Card_Note (Rate'Image & " kbit/s asked," & Integer (Got)'Image & " made");
            end;
         end loop;
      end loop;
   end Bit_Rates;

   --  Pictures that the card decoded are encoded where they are, and become the same packets as from memory.
   procedure From_Card_To_Card (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Picture_Vectors.Vector;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Devices.Validate := True;
      Pictures := Pictures_Of (320, 240, 10);
      declare
         First : constant Stream := Encode (Pictures, Usual);
         There : constant Picture_Vectors.Vector := Decoded (First, "on the card", Cards.Prefer);
         Here  : constant Picture_Vectors.Vector := Decoded (First, "on the processor");
         From_There : constant Stream := Encode (There, Usual);
         From_Here  : constant Stream := Encode (Here, Usual);
      begin
         Check_Pictures (Here, From_There, "decoded and encoded on the card", 32.0);
         Check (From_There.Packets.Last_Index = From_Here.Packets.Last_Index, "as many packets");
         for K in 1 .. From_Here.Packets.Last_Index loop
            Check (Data_Of (From_There.Packets (K)) = Data_Of (From_Here.Packets (K)),
                   "the same packet" & K'Image);
         end loop;
      end;
      Check_Silence ("from card to card");
   end From_Card_To_Card;

   ------------------------------------------------------------------------------------------------------------
   --  M38-02

   procedure Without_Card (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : constant Picture_Vectors.Vector := Pictures_Of (176, 144, 6);

      procedure Try (Name : String; Source : Picture_Vectors.Vector; Settings : Encoder_Settings) is
         Off    : constant Stream := Encode (Source, Settings, Cards.Off);
         Prefer : constant Stream := Encode (Source, Settings, Cards.Prefer);
         Need   : constant Stream := Encode (Source, Settings, Cards.Require);
      begin
         Check_Status (Prefer.Status, Ok, Name & ": Prefer");
         Check (Prefer.On_Card = 0 and then Prefer.Not_Used = 1
                and then Ada.Strings.Unbounded.Length (Prefer.Reason) > 0, Name & ": one note says why");
         Check (Prefer.Packets.Last_Index = Off.Packets.Last_Index
                and then (for all K in 1 .. Off.Packets.Last_Index =>
                            Data_Of (Off.Packets (K)) = Data_Of (Prefer.Packets (K))),
                Name & ": the same packets as without asking");
         Check_Status (Need.Status, Unsupported_Feature, Name & ": Require");
         Check (Need.Packets.Is_Empty and then Need.Not_Used = 1 and then Need.Live = 0,
                Name & ": refused, with a reason");
      end Try;
   begin
      Try ("WebM", Pictures, (Usual with delta Codec => (if Build_Options.Patented then VP9 else VP8)));
      Try ("FFV1", Pictures, (Codec => FFV1, others => <>));
      if Build_Options.Patented then
         Try ("too small for any card", Pictures_Of (32, 32, 4), Usual);
         Devices.No_Library := True;
         Check (not Cards.Report.Encodes_AVC, "no encoder without a driver");
         Try ("no driver", Pictures, Usual);
         Devices.No_Library := False;
      end if;
   exception
      when others =>
         Devices.No_Library := False;
         raise;
   end Without_Card;

   procedure Lost_Device (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Picture_Vectors.Vector;
   begin
      if not Has_Encoder then
         return;
      end if;
      Pictures := Pictures_Of (320, 240, 24);
      for Between in Boolean loop
         for Break_At of Numbers'[1, 2, 3, 4, 5, 9, 14, 23, 24] loop
            declare
               Name : constant String := "lost after" & Break_At'Image & (if Between then " with B" else "");
               Made : constant Stream :=
                 Encode (Pictures, (Usual with delta Between => Between, Key_Interval => 10), Break_At => Break_At);
            begin
               Check (Made.Lost = 1, Name & ": a note");
               Check_Pictures (Pictures, Made, Name, 32.0);
            end;
         end loop;
      end loop;
      declare
         Made : constant Stream := Encode (Pictures, Usual, Cards.Require, Break_At => 8);
      begin
         Check_Status (Made.Status, Io_Error, "a card that is required and lost");
         Check (Made.Lost = 1 and then Made.Live = 0, "with a note, and nothing left");
      end;
      --  The next one opens the device anew.
      Check (Encode (Pictures, Usual, Cards.Require).Status = Ok, "the card is back");
      Card_Note ("lost 19 times and replaced");
   end Lost_Device;

   procedure Several_At_Once (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Picture_Vectors.Vector;
      Want     : Stream;
   begin
      if not Build_Options.Patented then
         return;
      end if;
      Devices.Validate := True;
      Pictures := Pictures_Of (320, 240, 30);
      Want := Encode (Pictures, Usual);
      declare
         protected Results is
            procedure Put (Good : Boolean);
            function Count return Natural;
         private
            Total : Natural := 0;
         end Results;

         protected body Results is
            procedure Put (Good : Boolean) is
            begin
               Total := Total + Boolean'Pos (Good);
            end Put;
            function Count return Natural is (Total);
         end Results;

         Copies : Picture_Vectors.Vector renames Pictures;
      begin
         declare
            task type Worker;
            task body Worker is
               Good : Boolean := True;
            begin
               for Turn in 1 .. 3 loop
                  declare
                     Made : constant Stream := Encode (Copies, Usual);
                  begin
                     Good := Good and then Made.Status = Ok and then Made.On_Card = Want.On_Card
                       and then Made.Packets.Last_Index = Want.Packets.Last_Index
                       and then (for all K in 1 .. Want.Packets.Last_Index =>
                                   Data_Of (Made.Packets (K)) = Data_Of (Want.Packets (K)));
                  end;
               end loop;
               Results.Put (Good);
            exception
               when others =>
                  Results.Put (False);
            end Worker;
            Workers : array (1 .. 4) of Worker;
            pragma Unreferenced (Workers);
         begin
            null;
         end;
         Check (Results.Count = 4, "encoders at once that made what one makes:" & Results.Count'Image & " of 4");
      end;
      Check_Silence ("several at once");
   end Several_At_Once;

   procedure Memory_Limits (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Pictures : Picture_Vectors.Vector;
      Refused, Fallen, Done : Natural := 0;
      MiB      : constant := 2 ** 20;
   begin
      if not Has_Encoder then
         return;
      end if;
      Pictures := Pictures_Of (640, 480, 6);
      for Size of Numbers'[1, 2, 4, 8, 12, 16, 24, 32, 64, 128] loop
         declare
            Bounds : constant Videolib.Limits.Limit_Set :=
              (Defaults with delta
                 Max_Session_Memory => Byte_Count (Size) * MiB,
                 Max_Packet_Bytes   => Byte_Count'Min (Byte_Count (Size) * MiB, Defaults.Max_Packet_Bytes));
         begin
            if Videolib.Limits.Is_Valid (Bounds) then
               declare
                  Need : constant Stream := Encode (Pictures, Usual, Cards.Require, Bounds);
                  Like : constant Stream := Encode (Pictures, Usual, Cards.Prefer, Bounds);
               begin
                  Check (Need.Status in Ok | Over_Limit, Size'Image & " MiB, Require: " & Need.Status'Image);
                  Check (Like.Status in Ok | Over_Limit, Size'Image & " MiB, Prefer: " & Like.Status'Image);
                  Check (Need.Live = 0 and then Like.Live = 0, Size'Image & " MiB: memory left");
                  Refused := Refused + Boolean'Pos (Need.Status = Over_Limit);
                  Fallen := Fallen + Boolean'Pos (Need.Status /= Ok and then Like.Status = Ok);
                  Done := Done + Boolean'Pos (Need.Status = Ok);
               end;
            end if;
         end;
      end loop;
      Check (Refused > 0 and then Done > 0, "limits that refuse and that allow the card");
      Card_Note ("limits on memory:" & Refused'Image & " refused," & Fallen'Image & " of them encoded without it,"
                 & Done'Image & " encoded on it");
   end Memory_Limits;

   overriding procedure Register_Tests (T : in out Test) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Settings_Of_All_Kinds'Access, "M38-01 settings and sizes: pictures, times and order");
      Register_Routine (T, Bit_Rates'Access, "M38-01 bit rates on the card");
      Register_Routine (T, From_Card_To_Card'Access, "M38-01 pictures that are on the card already");
      Register_Routine (T, Without_Card'Access, "M38-02 what the card does not encode, and no card");
      Register_Routine (T, Lost_Device'Access, "M38-02 a device that is lost while encoding");
      Register_Routine (T, Several_At_Once'Access, "M38-02 several encoders at once");
      Register_Routine (T, Memory_Limits'Access, "M38-02 limits on the memory of the card");
   end Register_Tests;

end Videolib.Testing.Test_Card_Encoders;

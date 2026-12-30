with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Numerics.Elementary_Functions;
with Interfaces;
with Videolib.Capabilities;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Encoders;
with Videolib.Frames;
with Videolib.Internal.Picture_Samples;
with Videolib.Internal.Muxing;
with Videolib.Limits;
with Videolib.Metadata;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Testing.Support;
with Videolib.Tracks;
with Videolib_Fixtures.Encoded;
with Videolib_Fixtures.FFV1;

package body Videolib.Testing.Test_Encoders is

   use Videolib.Encoders;
   use Videolib.Pixel_Formats;
   use Videolib.Testing.Support;
   use type Byte;
   use type Byte_Offset;
   use type Byte_Array;
   use type Interfaces.Unsigned_16;
   use type Videolib.Capabilities.Support_Level;
   use type Videolib.Diagnostics.Diagnostic_Code;
   package Caps renames Videolib.Capabilities;
   package Encoded renames Videolib_Fixtures.Encoded;
   package Muxing renames Videolib.Internal.Muxing;
   package Samples renames Videolib.Internal.Picture_Samples;

   type Codec_Array is array (Positive range <>) of Codec_Id;

   Millisecond : constant := 1_000_000;

   Folder : constant String := "fixtures/ffv1/";

   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Frames.Frame, Videolib.Frames."=");
   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");

   Wide_Bounds : constant Videolib.Limits.Limit_Set :=
     (Videolib.Limits.Default_Limits with delta Max_Work_Units => 2 ** 36);

   function Pictures_Of (Source : Byte_Array) return Picture_Vectors.Vector is
      Result : Picture_Vectors.Vector;
      Status : Status_Code;

      procedure Keep (Picture : Videolib.Frames.Frame) is
      begin
         Result.Append (Picture);
      end Keep;
   begin
      Encoded.Decode (Source, Keep'Access, Status);
      Check_Status (Status, Ok, "decoding a source");
      return Result;
   end Pictures_Of;

   --  When a picture is shown, in nanoseconds.
   function Time_Of (Item : Videolib.Frames.Frame) return Tick is
     (Muxing.Nanoseconds (Item.Info.PTS.Value, Item.Info.Time_Base));

   function Oracle (Name : String) return Picture_Vectors.Vector is
     (Pictures_Of (Encoded.Contents (Folder & Name)));

   --  The scene, kept.
   Scene_Kept : Picture_Vectors.Vector;

   function Scene return Picture_Vectors.Vector is
   begin
      if Scene_Kept.Is_Empty then
         Scene_Kept := Pictures_Of (Encoded.Scene);
      end if;
      return Scene_Kept;
   end Scene;

   type Stream is record
      Track   : Videolib.Tracks.Track_Info;
      Packets : Packet_Vectors.Vector;
      Notes   : Videolib.Diagnostics.Diagnostic_List;
      Status  : Status_Code := Ok;
   end record;

   function Bytes (Item : Stream) return Natural_64 is
      Total : Natural_64 := 0;
   begin
      for P of Item.Packets loop
         Total := Total + Natural_64 (P.Size);
      end loop;
      return Total;
   end Bytes;

   function Encode
     (Pictures : Picture_Vectors.Vector; Settings : Encoder_Settings; Workers : Positive := 4) return Stream
   is
      Coder  : Encoder;
      Packet : Videolib.Packets.Packet;
      Result : Stream;
      Status : Status_Code;
      Live, Peak : Byte_Count;

      procedure Take is
      begin
         loop
            Receive (Coder, Packet, Status);
            exit when Status /= Ok;
            Result.Packets.Append (Packet);
         end loop;
         if Status not in Need_Input | End_Of_Stream then
            Result.Status := Status;
         end if;
      end Take;
   begin
      Configure (Coder, Pictures.First_Element.Info, Settings, Wide_Bounds, Status, Workers => Workers);
      Result.Notes := Videolib.Encoders.Diagnostics (Coder);
      Result.Status := Status;
      if Status /= Ok then
         return Result;
      end if;
      Result.Track := Track (Coder);
      for Picture of Pictures loop
         loop
            Submit (Coder, Picture, Status);
            exit when Status /= Need_Output;
            Take;
         end loop;
         exit when Status /= Ok;
         Take;
      end loop;
      Result.Status := Status;
      if Status in Ok | Need_Input then
         Drain (Coder, Status);
         Check_Status (Status, Ok, "drain");
         Take;
         Result.Status := (if Status = End_Of_Stream then Ok else Status);
         Check (State (Coder) = Ended, "at the end");
      end if;
      Result.Notes := Videolib.Encoders.Diagnostics (Coder);
      Close (Coder);
      Packet := Videolib.Packets.Null_Packet;
      Check (State (Coder) = Unconfigured, "closed");
      Accounting (Coder, Live, Peak);
      Check (Live >= Byte_Count (Bytes (Result))
             and then Live <= Byte_Count (Bytes (Result) + 1_024 * Natural_64 (Result.Packets.Length)),
             "only the packets are still held:" & Live'Image & Bytes (Result)'Image);
      return Result;
   end Encode;

   function Decode (Item : Stream; Container : Container_Kind := Matroska) return Picture_Vectors.Vector is
      Decoder : Videolib.Decoders.Decoder;
      Picture : Videolib.Frames.Frame;
      Result  : Picture_Vectors.Vector;
      Status  : Status_Code;

      procedure Take is
      begin
         loop
            Videolib.Decoders.Receive (Decoder, Picture, Status);
            exit when Status /= Ok;
            Result.Append (Picture);
         end loop;
         Check (Status in Need_Input | End_Of_Stream, "decoding: " & Status'Image);
      end Take;
   begin
      Check_Status (Item.Status, Ok, "encoding");
      Videolib.Decoders.Configure (Decoder, Item.Track, Container, Wide_Bounds, Status);
      Check_Status (Status, Ok, "a decoder for the encoder's track");
      for Packet of Item.Packets loop
         loop
            Videolib.Decoders.Submit (Decoder, Packet, Status);
            exit when Status /= Need_Output;
            Take;
         end loop;
         Check_Status (Status, Ok, "decoding a packet");
         Take;
      end loop;
      Videolib.Decoders.Drain (Decoder, Status);
      Take;
      return Result;
   end Decode;

   --  Every sample of the visible part, read through the public interface where the planes are alike.
   procedure Check_Same (Got, Want : Videolib.Frames.Frame; What : String) is
      G : constant Videolib.Frames.Frame_Info := Got.Info;
      W : constant Videolib.Frames.Frame_Info := Want.Info;
      function Row (Item : Videolib.Frames.Frame; C : Samples.Component; Y : Natural) return Samples.Sample_Row is
         I      : constant Videolib.Frames.Frame_Info := Item.Info;
         S      : constant Samples.Shape := Samples.Shape_Of (I.Layout.Format);
         P      : Samples.Place renames S.Where_Is (C);
         Result : Samples.Sample_Row (1 .. Samples.Columns (I, S, C)) := [others => 0];

         procedure Read (Data : Byte_Array; Layout : Plane_Layout) is
            At_Byte : Byte_Offset;
         begin
            for K in Result'Range loop
               At_Byte := Data'First + Byte_Offset (Byte_Count (Y) * Layout.Stride + P.Shift
                                                    + Byte_Count (K - 1) * P.Step);
               Result (K) := Interfaces.Unsigned_16 (Data (At_Byte));
               if S.Deep then
                  Result (K) := Result (K) + 256 * Interfaces.Unsigned_16 (Data (At_Byte + 1));
               end if;
            end loop;
         end Read;
      begin
         Videolib.Frames.Read_Plane (Item, P.Plane, Read'Access);
         return Result;
      end Row;
      S : constant Samples.Shape := Samples.Shape_Of (W.Layout.Format);
      T : constant Samples.Shape := Samples.Shape_Of (G.Layout.Format);
      use type Samples.Sample_Row;
      use type Samples.Present;
   begin
      Check (G.Visible_Width = W.Visible_Width and then G.Visible_Height = W.Visible_Height
             and then G.Layout.Bit_Depth = W.Layout.Bit_Depth and then S.Has = T.Has,
             What & ": another size or format, " & G.Layout.Format'Image);
      for C in Samples.Component loop
         if S.Has (C) then
            for Y in 0 .. Samples.Rows (W, S, C) - 1 loop
               if Row (Got, C, Y) /= Row (Want, C, Y) then
                  Check (False, What & ": component" & C'Image & " row" & Y'Image & " differs");
               end if;
            end loop;
         end if;
      end loop;
   end Check_Same;

   procedure Check_Same (Got, Want : Picture_Vectors.Vector; What : String) is
   begin
      Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Want.Length), What & ": pictures");
      for K in Want.First_Index .. Want.Last_Index loop
         Check_Same (Got (K), Want (K), What & " picture" & K'Image);
         Check (Time_Of (Got (K)) = Time_Of (Want (K)), What & ": time of picture" & K'Image);
      end loop;
   end Check_Same;

   ---------------------------------------------------------------------------------------------------------------

   procedure Every_Layout (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cases : constant Videolib_Fixtures.FFV1.Case_List := Videolib_Fixtures.FFV1.Cases;
      Used  : constant Encoded.Case_Numbers := Encoded.Layout_Cases;
      Known : Natural := 0;
   begin
      Check_Equal (Used'Length, 38, "sample layouts");
      for Number of Used loop
         declare
            Path     : constant String := Folder & Cases (Number).Name.all;
            Source   : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Contents (Path));
            Digests  : String (1 .. 4 * 32);
            Pictures : Natural;
            Stored   : Boolean;
            Status   : Status_Code;
         begin
            for Kind in Encoded.Way loop
               Check_Same
                 (Decode (Encode (Source, Encoded.Settings_Of (Kind))), Source, Path & " " & Kind'Image);
               Encoded.Encode
                 (Encoded.Contents (Path), Encoded.Settings_Of (Kind), Matroska, "",
                  Digests (32 * Encoded.Way'Pos (Kind) + 1 .. 32 * Encoded.Way'Pos (Kind) + 32), Pictures, Stored,
                  Status);
               Check_Status (Status, Ok, Path);
            end loop;
            Check (Encoded.Together (Digests) = Encoded.Layout_Digest (Number),
                   Path & ": not the streams that FFmpeg confirmed");
            Known := Known + 1;
         end;
      end loop;
      Check_Equal (Long_Long_Integer (Known), 38, "layouts");
   end Every_Layout;

   procedure Confirmed_Streams (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Digest   : String (1 .. 32);
      Pictures : Natural;
      Stored   : Boolean;
      Status   : Status_Code;
   begin
      for Item of Encoded.Scene_Cases loop
         for Workers of Encoded.Case_Numbers'[1, 2, 5] loop
            Encoded.Encode
              (Encoded.Scene, Item.Settings, Item.Container, "", Digest, Pictures, Stored, Status, Workers);
            Check_Status (Status, Ok, Item.Name.all);
            Check (Digest = Item.Digest.all,
                   Item.Name.all & " with" & Workers'Image & " workers: not the stream that FFmpeg confirmed");
         end loop;
      end loop;
   end Confirmed_Streams;

   --  Write every case into its container, read it, and look at the times.
   procedure Through_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Item of Encoded.Scene_Cases loop
         declare
            Path     : constant String := Ada.Directories.Full_Name (Scratch_Path ("m36_" & Item.Name.all));
            Digest   : String (1 .. 32);
            Pictures : Natural;
            Stored   : Boolean;
            Status   : Status_Code;
            Reader   : Videolib.Readers.Reader;
            Media    : Videolib.Metadata.Media_Info;
            Got      : Picture_Vectors.Vector;
         begin
            Encoded.Encode (Encoded.Scene, Item.Settings, Item.Container, Path, Digest, Pictures, Stored, Status);
            Check_Status (Status, Ok, Path);
            Check (Stored, Path & ": written");
            Got := Pictures_Of (Encoded.Contents (Path));
            if Item.Settings.Codec in Raw_Video | FFV1 then
               Check_Same (Got, Scene, Path);
            else
               Check_Equal (Long_Long_Integer (Got.Length), Encoded.Scene_Frames, Path & ": pictures");
               for K in Got.First_Index .. Got.Last_Index loop
                  Check_Equal (Long_Long_Integer (Time_Of (Got (K))), Long_Long_Integer (K - 1) * 40 * Millisecond,
                               Path & ": time");
               end loop;
            end if;
            Videolib.Readers.Open_File (Reader, Path, Videolib.Readers.Default_Options, Wide_Bounds, Status);
            Check_Status (Status, Ok, Path);
            Media := Videolib.Readers.Inspect (Reader);
            Check (Videolib.Readers.Container (Reader) = Item.Container, Path & ": container");
            Check (not Media.Duration.Known or else Media.Duration.Value = 480 * Millisecond,
                   Path & ": lasts" & Media.Duration.Value'Image);
            Check (Media.Tracks.First_Element.Codec = Item.Settings.Codec, Path & ": codec");
         end;
      end loop;
   end Through_Files;

   ---------------------------------------------------------------------------------------------------------------

   function Pixels (Item : Videolib.Frames.Frame) return Byte_Array is
      I      : constant Videolib.Frames.Frame_Info := Item.Info;
      Report : Videolib.Rendering.Render_Report;
      Status : Status_Code;
   begin
      return Result : Byte_Array (1 .. 4 * Byte_Offset (I.Visible_Width * I.Visible_Height)) := [others => 0] do
         Videolib.Rendering.Render_To (Item, Result, 4 * Byte_Count (I.Visible_Width), Report, Status);
         Check_Status (Status, Ok, "rendering");
      end return;
   end Pixels;

   --  The least peak signal-to-noise ratio of the pictures as they are displayed, in decibels; 99 for no difference.
   function Quality (Got, Want : Picture_Vectors.Vector) return Float is
      Least : Float := 99.0;
   begin
      Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Want.Length), "pictures");
      for K in Want.First_Index .. Want.Last_Index loop
         declare
            A   : constant Byte_Array := Pixels (Got (K));
            B   : constant Byte_Array := Pixels (Want (K));
            Sum : Natural_64 := 0;
         begin
            for P in A'Range loop
               if P mod 4 /= 0 then
                  Sum := Sum + Natural_64 ((Integer (A (P)) - Integer (B (P))) ** 2);
               end if;
            end loop;
            if Sum > 0 then
               Least := Float'Min
                 (Least,
                  10.0 * Ada.Numerics.Elementary_Functions.Log
                           (255.0 ** 2 * Float (A'Length / 4 * 3) / Float (Sum), 10.0));
            end if;
         end;
      end loop;
      return Least;
   end Quality;

   --  What docs/ENCODING.md states.
   procedure JPEG_Quality (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Level is record
         Quality : Positive;
         Least   : Float;
      end record;
      type Level_Array is array (Positive range <>) of Level;
      Before : Natural_64 := 0;
   begin
      for Item of Level_Array'[(10, 26.0), (50, 32.0), (75, 35.0), (90, 40.0), (95, 42.0), (100, 49.0)] loop
         declare
            Usual : constant Stream := Encode (Scene, (MJPEG, Quality => Item.Quality, others => <>));
            Small : constant Stream :=
              Encode (Scene, (MJPEG, Quality => Item.Quality, Effort => Best, others => <>));
            Is_So : constant Float := Quality (Decode (Usual), Scene);
         begin
            Check (Is_So >= Item.Least, "quality" & Item.Quality'Image & " gives" & Is_So'Image & " dB");
            Check (Bytes (Usual) > Before, "more quality needs more bytes");
            Check (Bytes (Small) <= Bytes (Usual), "own tables are not used when they are worse");
            Check (abs (Quality (Decode (Small), Scene) - Is_So) < 0.001, "and don't change the pictures");
            Before := Bytes (Usual);
         end;
      end loop;
   end JPEG_Quality;

   --  Motion JPEG from every sample layout: what it cannot hold is converted.
   procedure JPEG_Sources (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cases : constant Videolib_Fixtures.FFV1.Case_List := Videolib_Fixtures.FFV1.Cases;
      Want  : Encoder_Settings := (MJPEG, Quality => 100, others => <>);
   begin
      for Number of Encoded.Layout_Cases loop
         declare
            Source : constant Picture_Vectors.Vector := Oracle (Cases (Number).Name.all);
            Alpha  : constant Boolean := Videolib_Fixtures.FFV1.Shape_Of (Cases (Number).Kind).Alpha;
            Made   : Stream;
         begin
            Want.Drop_Alpha := False;
            if Alpha then
               Made := Encode (Source, Want);
               Check_Status (Made.Status, Unsupported_Feature, Cases (Number).Name.all & ": alpha");
               Check (Made.Notes.Items (1).Code = Videolib.Diagnostics.Encode_Unsupported, "and says so");
               Want.Drop_Alpha := True;
            end if;
            Made := Encode (Source, Want);
            declare
               Got : constant Picture_Vectors.Vector := Decode (Made);
            begin
               Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Source.Length), "pictures");
               for K in Got.First_Index .. Got.Last_Index loop
                  Check (Got (K).Info.Layout.Bit_Depth = 8
                         and then Got (K).Info.Visible_Width = Source (K).Info.Visible_Width
                         and then Got (K).Info.Visible_Height = Source (K).Info.Visible_Height,
                         Cases (Number).Name.all & ": size and depth");
               end loop;
            end;
         end;
      end loop;
   end JPEG_Sources;

   procedure GIF_Quality (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Quick    : constant Stream := Encode (Scene, (GIF_Animation, Effort => Fast, others => <>));
      Usual    : constant Stream := Encode (Scene, (GIF_Animation, others => <>));
      Careful  : constant Stream := Encode (Scene, (GIF_Animation, Effort => Best, others => <>));
      Dithered : constant Stream := Encode (Scene, (GIF_Animation, Dither => True, others => <>));

      procedure Look (Item : Stream; Name : String; Least : Float) is
         Is_So : constant Float := Quality (Decode (Item, GIF), Scene);
      begin
         Check (Is_So >= Least, Name & " gives" & Is_So'Image & " dB");
      end Look;
   begin
      Look (Quick, "fast", 41.5);
      Look (Usual, "normal", 41.5);
      Look (Careful, "best", 41.5);
      Look (Dithered, "dithered", 40.5);
   end GIF_Quality;

   --  247 pixels have fewer than 256 colours, so that GIF keeps them, and which are transparent, exactly: when things
   --  appear, vanish and let the ground through again.
   procedure GIF_Exact (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Look (Name : String; Transparent : Boolean) is
         Source : constant Picture_Vectors.Vector := Oracle (Name);
         Holes  : Natural := 0;
      begin
         for Effort in Effort_Level loop
            declare
               Got : constant Picture_Vectors.Vector :=
                 Decode (Encode (Source, (GIF_Animation, Effort => Effort, others => <>)), GIF);
            begin
               Check_Equal (Long_Long_Integer (Got.Length), Long_Long_Integer (Source.Length), Name & ": pictures");
               for K in Got.First_Index .. Got.Last_Index loop
                  declare
                     A : constant Byte_Array := Pixels (Got (K));
                     B : constant Byte_Array := Pixels (Source (K));
                     P : Byte_Offset := 1;
                  begin
                     while P < A'Last loop
                        if B (P + 3) < 128 then
                           Holes := Holes + 1;
                           Check (A (P + 3) = 0, Name & " " & Effort'Image & ": a hole, picture" & K'Image);
                        else
                           Check (A (P .. P + 2) = B (P .. P + 2) and then A (P + 3) = 255,
                                  Name & " " & Effort'Image & ": pixel" & P'Image & " of picture" & K'Image);
                        end if;
                        P := P + 4;
                     end loop;
                  end;
               end loop;
            end;
         end loop;
         Check ((Holes > 0) = Transparent, Name & ": transparent pixels" & Holes'Image);
      end Look;
   begin
      Look ("ffv1_bgra_rice_large_crc_slices4_gop3_19x13.mkv", Transparent => True);
      Look ("ffv1_v1_bgra_range_gop2_19x13.mkv", Transparent => True);
      Look ("ffv1_rgb_rice_crc_slices4_gop2_20x12.mkv", Transparent => False);
   end GIF_Exact;

   --  Pictures that GIF cannot show long enough are left out, and equal ones become one.
   procedure GIF_Times (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Fast_Source : constant Picture_Vectors.Vector :=
        Pictures_Of (Videolib_Fixtures.Y4M_Stream (16, 16, "420jpeg", 100, 1, 10));
      Still       : constant Picture_Vectors.Vector :=
        Pictures_Of (Videolib_Fixtures.Y4M_Stream (16, 16, "420jpeg", 25, 1, 10, Videolib_Fixtures.Bars));
      Made        : Stream := Encode (Fast_Source, (GIF_Animation, others => <>));
      Total       : Tick := 0;
   begin
      Check_Equal (Long_Long_Integer (Made.Packets.Length), 5, "every second picture");
      Check (Made.Notes.Count > 0 and then Made.Notes.Items (1).Code = Videolib.Diagnostics.Encode_Left_Out,
             "it is told");
      for Packet of Made.Packets loop
         Total := Total + Muxing.Nanoseconds (Packet.Info.Duration.Value, Packet.Info.Time_Base);
      end loop;
      Check_Equal (Long_Long_Integer (Total), 100 * Millisecond, "the length stays");
      Made := Encode (Still, (GIF_Animation, others => <>));
      Check_Equal (Long_Long_Integer (Made.Packets.Length), 1, "one picture");
      Check_Equal
        (Long_Long_Integer (Made.Packets.First_Element.Info.Duration.Value), 10, "as long as all, in units of 1/25 s");
   end GIF_Times;

   ---------------------------------------------------------------------------------------------------------------

   procedure Keys (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Made : constant Stream := Encode (Scene, (FFV1, Key_Interval => 5, others => <>));
      Part : Stream := Made;
      All_Of_It : constant Picture_Vectors.Vector := Scene;
      Rest      : Picture_Vectors.Vector;
   begin
      for K in Made.Packets.First_Index .. Made.Packets.Last_Index loop
         Check (Made.Packets (K).Info.Keyframe = (K mod 5 = 1), "key pictures: every fifth");
      end loop;
      Part.Packets.Delete_First (5);
      for K in 6 .. All_Of_It.Last_Index loop
         Rest.Append (All_Of_It (K));
      end loop;
      Check_Same (Decode (Part), Rest, "from the second key picture on");
   end Keys;

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      First  : constant Videolib.Frames.Frame := Scene.First_Element;
      Other  : constant Videolib.Frames.Frame := Oracle ("ffv1_gray_custom_large_31x19.mkv").First_Element;
      Coder  : Encoder;
      Packet : Videolib.Packets.Packet;
      Token  : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
      Status : Status_Code;
      Live, Peak : Byte_Count;
   begin
      Check (State (Coder) = Unconfigured, "at first");
      Check (Caps.Feature_Support (Caps.Encoding) = Caps.Verified, "what is claimed");
      Submit (Coder, First, Status);
      Check_Status (Status, Invalid_State, "submit before configure");
      Drain (Coder, Status);
      Check_Status (Status, Invalid_State, "drain before configure");
      Receive (Coder, Packet, Status);
      Check_Status (Status, Invalid_State, "receive before configure");
      Configure (Coder, First.Info, (Theora, others => <>), Wide_Bounds, Status);
      Check (Status = Unsupported_Codec and then not Can_Encode (Theora), "a codec without an encoder");
      Configure (Coder, First.Info, (others => <>), Wide_Bounds, Status, Workers => Wide_Bounds.Max_Workers + 2);
      Check_Status (Status, Over_Limit, "too many workers");
      declare
         Narrow : constant Videolib.Limits.Limit_Set := (Wide_Bounds with delta Max_Side => 128);
      begin
         Configure (Coder, First.Info, (others => <>), Narrow, Status);
         Check_Status (Status, Over_Limit, "too large a picture");
      end;
      for Codec of Codec_Array'[Raw_Video, FFV1, MJPEG, GIF_Animation] loop
         declare
            Poor : constant Videolib.Limits.Limit_Set :=
              (Wide_Bounds with delta Max_Session_Memory => 70_000, Max_Packet_Bytes => 65_536,
                                      Max_Compressed_Queue_Bytes => 65_536);
         begin
            Check (Videolib.Limits.Is_Valid (Poor), "limits");
            Configure (Coder, First.Info, (Codec, others => <>), Poor, Status);
            if Status = Ok then
               Submit (Coder, First, Status);
               if Status = Ok then
                  Drain (Coder, Status);
               end if;
            end if;
            Check (Status in Over_Limit | Out_Of_Memory, Codec'Image & " with little memory: " & Status'Image);
            Close (Coder);
            Accounting (Coder, Live, Peak);
            Check (Live = 0 and then Peak <= 70_000, Codec'Image & ": memory" & Live'Image & Peak'Image);
         end;
         Configure (Coder, First.Info, (Codec, others => <>), Wide_Bounds, Status, Token);
         Check_Status (Status, Ok, Codec'Image);
         Configure (Coder, First.Info, (Codec, others => <>), Wide_Bounds, Status);
         Check_Status (Status, Invalid_State, "configure twice");
         Submit (Coder, Videolib.Frames.Null_Frame, Status);
         Check_Status (Status, Invalid_Argument, "no picture");
         Submit (Coder, Other, Status);
         Check_Status (Status, Unsupported_Feature, "another kind of picture");
         Submit (Coder, First, Status);
         Check_Status (Status, Ok, "the encoder goes on");
         Submit (Coder, First, Status);
         Check_Status (Status, Invalid_Argument, "the same time again");
         declare
            Notes : constant Videolib.Diagnostics.Diagnostic_List := Videolib.Encoders.Diagnostics (Coder);
         begin
            Check ((for some N of Notes.Items => N.Code = Videolib.Diagnostics.Encode_Not_Like)
                   and then (for some N of Notes.Items => N.Code = Videolib.Diagnostics.Encode_Time),
                   "what was wrong is told");
         end;
         Close (Coder);
      end loop;

      Configure (Coder, First.Info, (others => <>), Wide_Bounds, Status, Token);
      Check_Status (Status, Ok, "to be cancelled");
      Videolib.Limits.Cancel (Token);
      Submit (Coder, First, Status);
      Check_Status (Status, Cancelled, "cancelled");
      Check (State (Coder) = Failed, "for good");
      Receive (Coder, Packet, Status);
      Check_Status (Status, Cancelled, "and stays so");
      Close (Coder);
   end Refusals;

   --  An encoder takes no more pictures than may wait.
   procedure Waiting (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Coder  : Encoder;
      Packet : Videolib.Packets.Packet;
      Status : Status_Code;
      Taken  : Natural := 0;
      Live, Peak : Byte_Count;
   begin
      Configure (Coder, Scene.First_Element.Info, (others => <>), Wide_Bounds, Status);
      Check (Status = Ok and then State (Coder) = Ready and then Helper_Tasks (Coder) = 3, "ready");
      Receive (Coder, Packet, Status);
      Check_Status (Status, Need_Input, "nothing yet");
      for Picture of Scene loop
         Submit (Coder, Picture, Status);
         exit when Status /= Ok;
         Taken := Taken + 1;
      end loop;
      Check_Status (Status, Need_Output, "full");
      Check (Taken = Wide_Bounds.Max_Output_Queue_Frames and then State (Coder) = Encoding, "as many as may wait");
      Drain (Coder, Status);
      Check (Status = Ok and then State (Coder) = Draining, "draining");
      Submit (Coder, Scene.First_Element, Status);
      Check_Status (Status, Invalid_State, "no more");
      for K in 1 .. Taken loop
         Receive (Coder, Packet, Status);
         Check (Status = Ok and then Packet.Info.Sample_Index = Natural_64 (K - 1), "packet" & K'Image);
      end loop;
      Receive (Coder, Packet, Status);
      Check (Status = End_Of_Stream and then State (Coder) = Ended, "the end");
      Close (Coder);
      Accounting (Coder, Live, Peak);
      Check (Live = 0 and then Peak > 0, "nothing is held:" & Live'Image);
   end Waiting;

   overriding function Name (T : Test_Case) return AUnit.Message_String is (AUnit.Format ("encoders"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Every_Layout'Access, "M36-01 raw video and FFV1 keep every sample of every layout");
      Register_Routine (T, Confirmed_Streams'Access,
                        "M36-01 M36-02 streams that FFmpeg confirmed, the same for every number of workers");
      Register_Routine (T, Through_Files'Access, "M36-01 encoded pictures through every container");
      Register_Routine (T, Keys'Access, "M36-01 FFV1 decodes from every key picture");
      Register_Routine (T, JPEG_Quality'Access, "M36-02 Motion JPEG reaches the stated qualities");
      Register_Routine (T, JPEG_Sources'Access, "M36-02 Motion JPEG of every sample layout");
      Register_Routine (T, GIF_Quality'Access, "M36-02 GIF reaches the stated qualities");
      Register_Routine (T, GIF_Exact'Access, "M36-02 GIF keeps few colours and transparency exactly");
      Register_Routine (T, GIF_Times'Access, "M36-02 GIF pictures that are too short or alike");
      Register_Routine (T, Refusals'Access, "M36-02 what encoders refuse, and cancellation");
      Register_Routine (T, Waiting'Access, "M36-02 encoders bound what waits");
   end Register_Tests;

end Videolib.Testing.Test_Encoders;

with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Numerics.Elementary_Functions;
with Videolib.Decoders;
with Videolib.Diagnostics;
with Videolib.Encoders;
with Videolib.Frames;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Codecs.VP9.Encoding;
with Videolib.Internal.Encoders.AVC_Option;
with Videolib.Internal.Encoders.VP8;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Muxing;
with Videolib.Internal.Sample_Filters;
with Videolib.Internal.Work_Budget;
with Videolib.Limits;
with Videolib.Packets;
with Videolib.Pixel_Formats;
with Videolib.Readers;
with Videolib.Rendering;
with Videolib.Testing.Support;
with Videolib.Tracks;
with Videolib_Fixtures.Encoded;
with Videolib_Fixtures.FFV1;

package body Videolib.Testing.Test_Lossy_Encoders is

   use Videolib.Encoders;
   use Videolib.Testing.Support;
   use type Ada.Containers.Count_Type;
   use type Byte;
   use type Byte_Array;
   use type Byte_Offset;
   use type Videolib.Diagnostics.Diagnostic_Code;
   use type Videolib.Pixel_Formats.Plane_Number;
   package Coders renames Videolib.Internal.Encoders;
   package Encoded renames Videolib_Fixtures.Encoded;

   package Picture_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Frames.Frame, Videolib.Frames."=");
   package Packet_Vectors is new Ada.Containers.Vectors (Positive, Videolib.Packets.Packet, Videolib.Packets."=");
   package Byte_Vectors is new Ada.Containers.Vectors (Natural, Byte);
   package Sample_Vectors is new Ada.Containers.Vectors (Natural, Byte_Vectors.Vector, Byte_Vectors."=");

   type Codec_Array is array (Positive range <>) of Codec_Id;
   type Natural_Array is array (Positive range <>) of Natural;

   Bounds : constant Videolib.Limits.Limit_Set :=
     (Videolib.Limits.Default_Limits with delta Max_Work_Units => 2 ** 40);

   --  Those that this build writes.
   function Lossy return Codec_Array is
     (if Can_Encode (AVC) then [AVC, VP8, VP9] else [VP8, VP9]);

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

   type Stream is record
      Track   : Videolib.Tracks.Track_Info;
      Packets : Packet_Vectors.Vector;
   end record;

   function Bytes (Item : Stream) return Natural is
      Total : Natural := 0;
   begin
      for P of Item.Packets loop
         Total := Total + Natural (P.Size);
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
         Check (Status in Need_Input | End_Of_Stream, "encoding: " & Status'Image);
      end Take;
   begin
      Configure (Coder, Pictures.First_Element.Info, Settings, Bounds, Status, Workers => Workers);
      Check_Status (Status, Ok, "configure " & Settings.Codec'Image);
      Result.Track := Track (Coder);
      for Picture of Pictures loop
         loop
            Submit (Coder, Picture, Status);
            exit when Status /= Need_Output;
            Take;
         end loop;
         Check_Status (Status, Ok, "submit");
         Take;
      end loop;
      Drain (Coder, Status);
      Check_Status (Status, Ok, "drain");
      Take;
      Check (State (Coder) = Ended, "at the end");
      Close (Coder);
      Accounting (Coder, Live, Peak);
      Check (Peak > 0 and then Live <= Byte_Count (Bytes (Result) + 1_024 * Natural (Result.Packets.Length)),
             "only the packets are still held:" & Live'Image);
      return Result;
   end Encode;

   function Decode (Item : Stream; First : Positive := 1) return Picture_Vectors.Vector is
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
      Videolib.Decoders.Configure (Decoder, Item.Track, Matroska, Bounds, Status);
      Check_Status (Status, Ok, "a decoder for the encoder's track");
      for K in First .. Item.Packets.Last_Index loop
         loop
            Videolib.Decoders.Submit (Decoder, Item.Packets (K), Status);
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

   --  The visible samples of an 8-bit 4:2:0 picture, plane by plane.
   function Samples_Of (Picture : Videolib.Frames.Frame) return Byte_Vectors.Vector is
      Info   : constant Videolib.Frames.Frame_Info := Picture.Info;
      Result : Byte_Vectors.Vector;
   begin
      for P in 1 .. Videolib.Pixel_Formats.Plane_Count (Info.Layout.Format) loop
         declare
            Wide : constant Positive := (if P = 1 then Info.Visible_Width else (Info.Visible_Width + 1) / 2);
            High : constant Positive := (if P = 1 then Info.Visible_Height else (Info.Visible_Height + 1) / 2);

            procedure Read (Data : Byte_Array; Layout : Videolib.Pixel_Formats.Plane_Layout) is
               From : Byte_Offset;
            begin
               for Y in 0 .. High - 1 loop
                  From := Data'First + Byte_Offset (Y) * Byte_Offset (Layout.Stride);
                  for B of Data (From .. From + Byte_Offset (Wide) - 1) loop
                     Result.Append (B);
                  end loop;
               end loop;
            end Read;
         begin
            Videolib.Frames.Read_Plane (Picture, P, Read'Access);
         end;
      end loop;
      return Result;
   end Samples_Of;

   function Nanoseconds (Item : Videolib.Frames.Frame) return Tick is
     (Videolib.Internal.Muxing.Nanoseconds (Item.Info.PTS.Value, Item.Info.Time_Base));

   --  How much two pictures differ as they are displayed: the mean over red, green and blue.
   function Picture_Distance (A, B : Videolib.Frames.Frame) return Natural is
      function Pixels (Item : Videolib.Frames.Frame) return Byte_Array is
         Info   : constant Videolib.Frames.Frame_Info := Item.Info;
         Result : Byte_Array (1 .. 4 * Byte_Offset (Info.Visible_Width * Info.Visible_Height)) := [others => 0];
         Report : Videolib.Rendering.Render_Report;
         Status : Status_Code;
      begin
         Videolib.Rendering.Render_To (Item, Result, 4 * Byte_Count (Info.Visible_Width), Report, Status);
         Check_Status (Status, Ok, "rendering");
         return Result;
      end Pixels;

      P : constant Byte_Array := Pixels (A);
      Q : constant Byte_Array := Pixels (B);
      Sum : Natural := 0;
   begin
      for K in P'Range loop
         if K mod 4 /= 0 then
            Sum := Sum + abs (Integer (P (K)) - Integer (Q (K)));
         end if;
      end loop;
      return Sum / (P'Length / 4 * 3);
   end Picture_Distance;

   ---------------------------------------------------------------------------------------------------------------
   --  An encoder's own reconstruction.

   type Collector is limited new Coders.Packet_Sink with record
      Width, Height : Positive := 1;
      Packets : Sample_Vectors.Vector;                 --  their bytes
      Planes  : Sample_Vectors.Vector;                 --  three for each picture
   end record;

   overriding procedure Emit
     (Sink    : in out Collector;
      Data    : Videolib.Internal.Byte_Lists.Byte_List;
      Picture : Natural_64;
      Key     : Boolean;
      Length  : Tick := -1);
   overriding procedure Rebuilt
     (Sink    : in out Collector;
      Picture : Natural_64;
      Plane   : Natural;
      Samples : Videolib.Internal.Sample_Filters.Pixel_Array;
      First   : Natural;
      Stride  : Positive);

   overriding procedure Emit
     (Sink    : in out Collector;
      Data    : Videolib.Internal.Byte_Lists.Byte_List;
      Picture : Natural_64;
      Key     : Boolean;
      Length  : Tick := -1)
   is
      pragma Unreferenced (Picture, Key, Length);
      Copy : Byte_Vectors.Vector;
   begin
      for B of Byte_Array'(Data.Data) loop
         Copy.Append (B);
      end loop;
      Sink.Packets.Append (Copy);
   end Emit;

   overriding procedure Rebuilt
     (Sink    : in out Collector;
      Picture : Natural_64;
      Plane   : Natural;
      Samples : Videolib.Internal.Sample_Filters.Pixel_Array;
      First   : Natural;
      Stride  : Positive)
   is
      Wide  : constant Positive := (if Plane = 0 then Sink.Width else (Sink.Width + 1) / 2);
      High  : constant Positive := (if Plane = 0 then Sink.Height else (Sink.Height + 1) / 2);
      Place : constant Natural := 3 * Natural (Picture) + Plane;
      Copy  : Byte_Vectors.Vector;
   begin
      for Y in 0 .. High - 1 loop
         for X in 0 .. Wide - 1 loop
            Copy.Append (Byte (Samples (First + Y * Stride + X)));
         end loop;
      end loop;
      while Natural (Sink.Planes.Length) <= Place loop
         Sink.Planes.Append (Byte_Vectors.Empty_Vector);
      end loop;
      Sink.Planes (Place) := Copy;
   end Rebuilt;

   --  Encode as Videolib.Encoders does, but keep what the encoder thinks that decoders show.
   procedure Rebuild (Pictures : Picture_Vectors.Vector; Settings : Encoder_Settings; Sink : in out Collector) is
      use type Coders.Encoder_Access;
      Like   : constant Videolib.Frames.Frame_Info := Pictures.First_Element.Info;
      Coder  : constant Coders.Encoder_Access :=
        (case Settings.Codec is
            when AVC    => Coders.AVC_Option.Create,
            when VP8    => new Coders.VP8.VP8_Encoder,
            when others => new Videolib.Internal.Codecs.VP9.Encoding.VP9_Encoder);
      Track  : Videolib.Tracks.Track_Info;
      Status : Status_Code;
      Env    : Videolib.Internal.Codecs.Environment :=
        (Account     => Videolib.Internal.Memory_Budget.Create (Bounds.Max_Session_Memory),
         Bounds      => Bounds,
         Work        => Videolib.Internal.Work_Budget.Start (Bounds.Max_Work_Units, Videolib.Limits.No_Token),
         Diagnostics => Videolib.Diagnostics.Empty,
         others      => <>);
   begin
      Sink.Width := Like.Visible_Width;
      Sink.Height := Like.Visible_Height;
      Check (Coder /= null, "an encoder");
      Coder.Configure
        (Like,
         (Quality      => Settings.Quality,
          Effort_Level => Coders.Effort'Val (Effort_Level'Pos (Settings.Effort)),
          Key_Interval => (if Settings.Key_Interval > 0 then Settings.Key_Interval else 250),
          Bit_Rate     => Settings.Bit_Rate,
          Rate_Known   => Settings.Rate_Known,
          Rate         => Settings.Frame_Rate,
          Between      => (if Settings.Between then 1 else 0),
          Profile      => Coders.AVC_Profile'Val (H264_Profile'Pos (Settings.Profile)),
          Rebuild      => True,
          others       => <>),
         Env, Track, Status);
      Check_Status (Status, Ok, "configure");
      for Picture of Pictures loop
         Coder.Encode (Picture, Env, Sink, Status);
         Check_Status (Status, Ok, "encode");
      end loop;
      Coder.Flush (Env, Sink, Status);
      Check_Status (Status, Ok, "flush");
      Coder.Close;
   end Rebuild;

   --  Decode what is encoded, and compare with what the encoder thinks.
   procedure Check_Rebuilt (Pictures : Picture_Vectors.Vector; Settings : Encoder_Settings; What : String) is
      use type Byte_Vectors.Vector;
      Coded : constant Stream := Encode (Pictures, Settings);
      Shown : constant Picture_Vectors.Vector := Decode (Coded);
      Sink  : Collector;
   begin
      Rebuild (Pictures, Settings, Sink);
      Check_Equal (Long_Long_Integer (Shown.Length), Long_Long_Integer (Pictures.Length), What & ": pictures");
      Check_Equal (Long_Long_Integer (Sink.Packets.Length), Long_Long_Integer (Coded.Packets.Length),
                   What & ": packets");
      for K in Coded.Packets.First_Index .. Coded.Packets.Last_Index loop
         declare
            Data : constant Byte_Array := Videolib.Packets.Payload (Coded.Packets (K));
            Mine : Byte_Vectors.Vector renames Sink.Packets (K - 1);
         begin
            Check (Data'Length = Natural (Mine.Length)
                   and then (for all I in Data'Range => Data (I) = Mine (Natural (I - Data'First))),
                   What & ": packet" & K'Image & " is not the same without helper tasks");
         end;
      end loop;
      for K in Shown.First_Index .. Shown.Last_Index loop
         Check (Shown (K).Info.PTS.Value = Pictures (K).Info.PTS.Value, What & ": time of picture" & K'Image);
         Check (Samples_Of (Shown (K))
                = Sink.Planes (3 * K - 3) & Sink.Planes (3 * K - 2) & Sink.Planes (3 * K - 1),
                What & ": picture" & K'Image & " is not what the encoder expected");
      end loop;
   end Check_Rebuilt;

   ---------------------------------------------------------------------------------------------------------------

   procedure Scene_Rebuilt (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Scene : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Scene);
   begin
      for Item of Encoded.Lossy_Cases loop
         Check_Rebuilt (Scene, Item.Settings, Item.Name.all);
      end loop;
   end Scene_Rebuilt;

   --  Sizes that are no multiple of a block, some smaller than one, some of several rows of 64; a cut.
   procedure Sizes_Rebuilt (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Size is record
         Width, Height, Frames : Positive;
      end record;
      type Size_List is array (Positive range <>) of Size;
      Even : constant Size_List := [(2, 2, 3), (18, 34, 10), (130, 66, 9), (66, 450, 3)];
      Odd  : constant Size_List := [(1, 1, 3), (33, 17, 10), (7, 91, 6)];
   begin
      for Codec of Lossy loop
         for Item of Size_List'(if Codec = AVC then Even else Even & Odd) loop
            declare
               Source : constant Picture_Vectors.Vector :=
                 Pictures_Of (Encoded.Moving (Item.Width, Item.Height, Item.Frames, Cut => 5));
            begin
               for Effort in Effort_Level loop
                  Check_Rebuilt
                    (Source, (Codec, Quality => (case Effort is when Fast => 40, when Normal => 85, when Best => 100),
                              Effort => Effort, others => <>),
                     Codec'Image & Item.Width'Image & " x" & Item.Height'Image & " " & Effort'Image);
               end loop;
               Check_Rebuilt
                 (Source, (Codec, Quality => 1, Effort => Fast, Between => False, others => <>),
                  Codec'Image & Item.Width'Image & " x" & Item.Height'Image & " at the lowest quality");
            end;
         end loop;
      end loop;
   end Sizes_Rebuilt;

   --  Tiles need pictures of some width.
   procedure Wide_Rebuilt (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Source : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Moving (1_850, 38, 4));
   begin
      for Codec of Lossy loop
         Check_Rebuilt (Source, (Codec, Quality => 60, Effort => Fast, others => <>), Codec'Image & " wide");
      end loop;
   end Wide_Rebuilt;

   procedure Every_Worker_Count (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Videolib.Tracks.Track_Info;
      Source : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Moving (208, 144, 10, Cut => 7));
   begin
      for Codec of Lossy loop
         for Rate of Natural_Array'[0, 400_000] loop
            declare
               Settings : constant Encoder_Settings :=
                 (Codec, Quality => 70, Bit_Rate => Natural_64 (Rate), Rate_Known => True, others => <>);
               Alone    : constant Stream := Encode (Source, Settings, 1);
               Together : Stream;
            begin
               for Workers of Natural_Array'[2, 5] loop
                  Together := Encode (Source, Settings, Workers);
                  Check (Together.Track = Alone.Track and then Together.Packets.Length = Alone.Packets.Length,
                         Codec'Image & Workers'Image);
                  for K in Alone.Packets.First_Index .. Alone.Packets.Last_Index loop
                     Check (Videolib.Packets.Payload (Alone.Packets (K))
                               = Videolib.Packets.Payload (Together.Packets (K)),
                            Codec'Image & " with" & Workers'Image & " workers: packet" & K'Image);
                  end loop;
               end loop;
            end;
         end loop;
      end loop;
   end Every_Worker_Count;

   --  Write every case into its container and read it again.
   procedure Through_Files (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Byte_Vectors.Vector;
      Scene : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Scene);
   begin
      for Item of Encoded.Lossy_Cases loop
         declare
            Path     : constant String := Ada.Directories.Full_Name (Scratch_Path ("m37_" & Item.Name.all));
            Digest   : String (1 .. 32);
            Pictures : Natural;
            Stored   : Boolean;
            Status   : Status_Code;
            Got      : Picture_Vectors.Vector;
            Want     : constant Picture_Vectors.Vector := Decode (Encode (Scene, Item.Settings));
            Reader   : Videolib.Readers.Reader;
         begin
            Encoded.Encode (Encoded.Scene, Item.Settings, Item.Container, Path, Digest, Pictures, Stored, Status);
            Check_Status (Status, Ok, Path);
            Check (Stored and then Pictures = Encoded.Scene_Frames, Path & ": written");
            Got := Pictures_Of (Encoded.Contents (Path));
            Check_Equal (Long_Long_Integer (Got.Length), Encoded.Scene_Frames, Path & ": pictures");
            for K in Got.First_Index .. Got.Last_Index loop
               Check (Samples_Of (Got (K)) = Samples_Of (Want (K)), Path & ": picture" & K'Image);
               if K > 1 then
                  Check_Equal
                    (Long_Long_Integer (Nanoseconds (Got (K)) - Nanoseconds (Got (1))),
                     Long_Long_Integer (K - 1) * 40_000_000, Path & ": time of picture" & K'Image);
               end if;
            end loop;
            Videolib.Readers.Open_File (Reader, Path, Videolib.Readers.Default_Options, Bounds, Status);
            Check_Status (Status, Ok, Path);
            Check (Videolib.Readers.Container (Reader) = Item.Container
                   and then Videolib.Readers.Inspect (Reader).Tracks.First_Element.Codec = Item.Settings.Codec,
                   Path & ": container and codec");
         end;
      end loop;
   end Through_Files;

   --  Where decoding can start, and in what order packets come.
   procedure Keys_And_Order (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Byte_Vectors.Vector;
      Source : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Moving (96, 80, 25));
   begin
      for Codec of Lossy loop
         for Between in Boolean loop
            declare
               Name  : constant String := Codec'Image & " between: " & Between'Image;
               Coded : constant Stream := Encode
                 (Source, (Codec, Quality => 70, Key_Interval => 10, Between => Between, others => <>));
               Whole : constant Picture_Vectors.Vector := Decode (Coded);
               Keys  : Natural := 0;
               Moved : Boolean := False;
               Rest  : Picture_Vectors.Vector;
            begin
               for K in Coded.Packets.First_Index .. Coded.Packets.Last_Index loop
                  declare
                     Info : constant Videolib.Packets.Packet_Info := Coded.Packets (K).Info;
                  begin
                     Check (Info.DTS.Known and then Info.DTS.Value <= Info.PTS.Value
                            and then (K = 1 or else Info.DTS.Value > Coded.Packets (K - 1).Info.DTS.Value),
                            Name & ": decoding times of packet" & K'Image);
                     Moved := Moved or else (K > 1 and then Info.PTS.Value < Coded.Packets (K - 1).Info.PTS.Value);
                     if Info.Keyframe then
                        Check (Natural (Info.PTS.Value) mod 10 = 0, Name & ": a key picture at" & Info.PTS.Value'Image);
                        Keys := Keys + 1;
                        Rest := Decode (Coded, K);
                        Check (Natural (Rest.Length) = 25 - Natural (Info.PTS.Value)
                               and then (for all I in Rest.First_Index .. Rest.Last_Index =>
                                           Samples_Of (Rest (I))
                                           = Samples_Of (Whole (Natural (Info.PTS.Value) + I))),
                               Name & ": decoding from" & Info.PTS.Value'Image);
                     end if;
                  end;
               end loop;
               Check_Equal (Long_Long_Integer (Keys), 3, Name & ": key pictures");
               Check (Moved = (Between and then Codec = AVC), Name & ": order");
            end;
         end loop;
      end loop;
   end Keys_And_Order;

   ---------------------------------------------------------------------------------------------------------------

   function PSNR (Got, Want : Picture_Vectors.Vector) return Float is
      Sum   : Long_Long_Integer := 0;
      Count : Long_Long_Integer := 0;
   begin
      for K in Want.First_Index .. Want.Last_Index loop
         declare
            A : constant Byte_Vectors.Vector := Samples_Of (Got (K));
            B : constant Byte_Vectors.Vector := Samples_Of (Want (K));
         begin
            for I in A.First_Index .. A.Last_Index loop
               Sum := Sum + (Long_Long_Integer (A.Element (I)) - Long_Long_Integer (B.Element (I))) ** 2;
            end loop;
            Count := Count + Long_Long_Integer (A.Length);
         end;
      end loop;
      return 10.0 * Ada.Numerics.Elementary_Functions.Log
        (255.0 ** 2 * Float (Count) / Float (Long_Long_Integer'Max (1, Sum)), 10.0);
   end PSNR;

   procedure Qualities (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Level_Array is array (Positive range 1 .. 5) of Natural;
      Levels : constant Level_Array := [30, 50, 75, 90, 100];
      --  In hundredths of a decibel, as ENCODING.md states them.
      Least  : constant Level_Array := [3_000, 3_400, 3_950, 4_100, 4_950];
      Scene  : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Scene);
   begin
      for Codec of Lossy loop
         for Effort in Effort_Level loop
            declare
               Before_Size : Natural := 0;
               Before      : Float := 0.0;
            begin
               for K in Levels'Range loop
                  declare
                     Coded : constant Stream := Encode (Scene, (Codec, Quality => Levels (K), Effort => Effort,
                                                                others => <>));
                     Size  : constant Natural := Bytes (Coded);
                     Got   : constant Float := PSNR (Decode (Coded), Scene);
                     Name  : constant String := Codec'Image & " " & Effort'Image & " quality" & Levels (K)'Image & ":"
                       & Size'Image & " bytes," & Integer (100.0 * Got)'Image;
                  begin
                     Check (Got >= Float (Least (K)) / 100.0, Name & " is below" & Least (K)'Image);
                     Check (Size > Before_Size and then Got > Before, Name & " is no more than one level lower");
                     Before_Size := Size;
                     Before := Got;
                  end;
               end loop;
            end;
         end loop;
      end loop;
   end Qualities;

   --  More effort makes smaller packets, and predicting makes them much smaller than key pictures alone.
   procedure Sizes (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Source : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Moving (176, 144, 20));
      Scene  : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Scene);
   begin
      for Codec of Lossy loop
         declare
            function Size (Effort : Effort_Level; Keys : Natural := 0) return Natural is
              (Bytes (Encode (Source, (Codec, Quality => 60, Effort => Effort, Key_Interval => Keys,
                                       others => <>))));
         begin
            Check (Size (Best) < Size (Fast), Codec'Image & ": effort does not help");
            Check (Size (Normal) * 2 < Size (Normal, 1), Codec'Image & ": prediction does not help");
         end;
         --  A picture that does not move costs next to nothing.
         declare
            Still : Picture_Vectors.Vector;
            Coded : Stream;
            One   : Videolib.Frames.Frame;
         begin
            One := Scene.First_Element;
            Still.Append (One);
            for K in 2 .. 6 loop
               declare
                  Info : Videolib.Frames.Frame_Info := One.Info;
               begin
                  Info.PTS.Value := Info.PTS.Value + Tick (K - 1);
                  Still.Append
                    (Videolib.Internal.Frame_Bridge.Make (Info, Videolib.Internal.Frame_Bridge.Storage (One)));
               end;
            end loop;
            Coded := Encode (Still, (Codec, Quality => 50, others => <>));
            Check (Natural (Coded.Packets.First_Element.Size) * 4 > Bytes (Coded) * 3,
                   Codec'Image & ": a still picture takes" & Bytes (Coded)'Image & " bytes");
         end;
      end loop;
   end Sizes;

   --  Over some seconds the bits are within a tenth of what is wanted.
   procedure Bit_Rates (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Seconds : constant := 6;
      Source  : constant Picture_Vectors.Vector :=
        Pictures_Of (Encoded.Moving (176, 144, 25 * Seconds, Cut => 40));
   begin
      for Codec of Lossy loop
         for Rate of Natural_Array'[150_000, 600_000] loop
            for Effort in Fast .. Normal loop
               declare
                  Got : constant Natural := 8 * Bytes
                    (Encode (Source, (Codec, Bit_Rate => Natural_64 (Rate), Rate_Known => True, Effort => Effort,
                                      others => <>))) / Seconds;
               begin
                  Check (abs (Got - Rate) <= Rate / 10,
                         Codec'Image & " " & Effort'Image & ": wanted" & Rate'Image & " bit/s, got" & Got'Image);
               end;
            end loop;
         end loop;
      end loop;
   end Bit_Rates;

   --  A picture of every pixel format.
   procedure Every_Layout (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Cases : constant Videolib_Fixtures.FFV1.Case_List := Videolib_Fixtures.FFV1.Cases;
   begin
      for Number of Encoded.Layout_Cases loop
         declare
            Path   : constant String := "fixtures/ffv1/" & Cases (Number).Name.all;
            Source : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Contents (Path));
            Info   : constant Videolib.Frames.Frame_Info := Source.First_Element.Info;
            Shown  : Picture_Vectors.Vector;
         begin
            for Codec of Lossy loop
               if Codec /= AVC or else (Info.Visible_Width mod 2 = 0 and then Info.Visible_Height mod 2 = 0) then
                  Shown := Decode (Encode (Source, (Codec, Drop_Alpha => True, others => <>)));
                  Check (Shown.Length = Source.Length
                         and then Shown.First_Element.Info.Visible_Width = Info.Visible_Width
                         and then Shown.First_Element.Info.Visible_Height = Info.Visible_Height,
                         Path & " in " & Codec'Image);
                  --  Small test charts lose much by the halved chroma alone.
                  Check (Picture_Distance (Shown.First_Element, Source.First_Element) < 36,
                         Path & " in " & Codec'Image & ": looks different, by"
                         & Picture_Distance (Shown.First_Element, Source.First_Element)'Image);
               end if;
            end loop;
         end;
      end loop;
   end Every_Layout;

   procedure Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Source : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Moving (64, 48, 12));
      Odd    : constant Picture_Vectors.Vector := Pictures_Of (Encoded.Moving (33, 48, 1));
      Alpha  : constant Picture_Vectors.Vector :=
        Pictures_Of (Encoded.Contents ("fixtures/ffv1/ffv1_yuva420_range_16x16.mkv"));
      Coder  : Encoder;
      Status : Status_Code;
      Live, Peak : Byte_Count;

      procedure Refused (What : String; Want : Status_Code) is
      begin
         Check_Status (Status, Want, What);
         Check (State (Coder) = Unconfigured and then Videolib.Encoders.Diagnostics (Coder).Count > 0
                and then Videolib.Encoders.Diagnostics (Coder).Items (1).Code = Videolib.Diagnostics.Encode_Unsupported,
                What & ": told");
      end Refused;
   begin
      for Codec of Lossy loop
         Configure (Coder, Alpha.First_Element.Info, (Codec, others => <>), Bounds, Status);
         Refused (Codec'Image & " with alpha", Unsupported_Feature);
         Configure (Coder, Source.First_Element.Info, (Codec, Bit_Rate => 100_000, others => <>), Bounds, Status);
         Refused (Codec'Image & ": a bit rate without a frame rate", Invalid_Argument);
         Configure
           (Coder, Source.First_Element.Info, (Codec, others => <>),
            (Bounds with delta Max_Session_Memory => 100_000, Max_Packet_Bytes => 65_536,
                               Max_Compressed_Queue_Bytes => 65_536), Status);
         Check_Status (Status, Over_Limit, Codec'Image & " with little memory");
         Accounting (Coder, Live, Peak);
         Check (Live = 0 and then Peak <= 100_000, Codec'Image & ": memory" & Live'Image & Peak'Image);
         declare
            Token : constant Videolib.Limits.Cancellation_Token := Videolib.Limits.New_Token;
         begin
            Configure (Coder, Source.First_Element.Info, (Codec, others => <>), Bounds, Status, Token);
            Check_Status (Status, Ok, Codec'Image);
            Check (Helper_Tasks (Coder) = 3, Codec'Image & ": helper tasks");
            Submit (Coder, Source.First_Element, Status);
            Check_Status (Status, Ok, Codec'Image);
            Videolib.Limits.Cancel (Token);
            Submit (Coder, Source.Element (2), Status);
            Check_Status (Status, Cancelled, Codec'Image);
            Check (State (Coder) = Failed, Codec'Image & ": cancelled");
            Close (Coder);
            Accounting (Coder, Live, Peak);
            Check (Live = 0, Codec'Image & ": holds" & Live'Image);
         end;
         --  A budget of work that does not suffice.
         Configure
           (Coder, Source.First_Element.Info, (Codec, others => <>), (Bounds with delta Max_Work_Units => 1_000),
            Status);
         if Status = Ok then
            for Picture of Source loop
               Submit (Coder, Picture, Status);
               exit when Status /= Ok;
            end loop;
            if Status = Ok then
               Drain (Coder, Status);
            end if;
            Close (Coder);
         end if;
         Check_Status (Status, Over_Limit, Codec'Image & " with little work");
      end loop;
      if Can_Encode (AVC) then
         Configure (Coder, Odd.First_Element.Info, (AVC, others => <>), Bounds, Status);
         Refused ("an odd width", Unsupported_Feature);
      else
         Configure (Coder, Source.First_Element.Info, (AVC, others => <>), Bounds, Status);
         Check_Status (Status, Unsupported_Codec, "H.264 in a build without it");
      end if;
   end Refusals;

   overriding function Name (T : Test_Case) return AUnit.Message_String is (AUnit.Format ("lossy encoders"));

   overriding procedure Register_Tests (T : in out Test_Case) is
      use AUnit.Test_Cases.Registration;
   begin
      Register_Routine (T, Scene_Rebuilt'Access, "M37-01 decoding gives what the encoder expected");
      Register_Routine (T, Sizes_Rebuilt'Access, "M37-01 pictures of every size give what the encoder expected");
      Register_Routine (T, Wide_Rebuilt'Access, "M37-01 wide pictures give what the encoder expected");
      Register_Routine (T, Every_Worker_Count'Access, "M37-01 the same packets for every number of workers");
      Register_Routine (T, Through_Files'Access, "M37-01 H.264, VP8 and VP9 through their containers");
      Register_Routine (T, Keys_And_Order'Access, "M37-01 key pictures and the order of packets");
      Register_Routine (T, Every_Layout'Access, "M37-01 lossy encoders take every pixel format");
      Register_Routine (T, Qualities'Access, "M37-02 the stated qualities");
      Register_Routine (T, Sizes'Access, "M37-02 effort, prediction and still pictures");
      Register_Routine (T, Bit_Rates'Access, "M37-02 bit rates");
      Register_Routine (T, Refusals'Access, "M37-02 what the lossy encoders refuse, and cancellation");
   end Register_Tests;

end Videolib.Testing.Test_Lossy_Encoders;

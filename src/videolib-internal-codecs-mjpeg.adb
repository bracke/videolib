with Ada.Exceptions;
with Ada.Task_Attributes;
with Ada.Unchecked_Deallocation;
with Jpeglib.Decoding;
with Jpeglib.Errors;
with Jpeglib.Images;
with Jpeglib.Limits;
with Jpeglib.Results;
with Jpeglib.Streams;
with Videolib.Colour;
with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Codecs.MJPEG is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Array;
   use type Jpeglib.Encoded_Color_Model;
   use type Jpeglib.Errors.Error_Code;
   use type Worker_Pools.Pool_Access;
   use Videolib.Pixel_Formats;
   use Videolib.Diagnostics;

   --  Row alignment of decoded frames.
   Output_Alignment : constant := 16;

   --  The working storage jpeglib may use beyond its input and output: per sample of every component.
   Work_Per_Sample : constant := 8;
   Work_Slack      : constant := 1_048_576;

   ----------------------------------------------------------------------------------------------------------
   --  T.81 Annex K.3: the typical Huffman tables (Tables K.3 to K.6), as BITS counts then HUFFVAL values.
   ----------------------------------------------------------------------------------------------------------

   DC_Luma_Bits : constant Byte_Array (1 .. 16) := [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
   DC_Chroma_Bits : constant Byte_Array (1 .. 16) := [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0];
   DC_Values : constant Byte_Array (1 .. 12) := [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

   AC_Luma_Bits : constant Byte_Array (1 .. 16) := [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 16#7D#];
   AC_Luma_Values : constant Byte_Array (1 .. 162) :=
     [16#01#, 16#02#, 16#03#, 16#00#, 16#04#, 16#11#, 16#05#, 16#12#, 16#21#, 16#31#, 16#41#, 16#06#,
      16#13#, 16#51#, 16#61#, 16#07#, 16#22#, 16#71#, 16#14#, 16#32#, 16#81#, 16#91#, 16#A1#, 16#08#,
      16#23#, 16#42#, 16#B1#, 16#C1#, 16#15#, 16#52#, 16#D1#, 16#F0#, 16#24#, 16#33#, 16#62#, 16#72#,
      16#82#, 16#09#, 16#0A#, 16#16#, 16#17#, 16#18#, 16#19#, 16#1A#, 16#25#, 16#26#, 16#27#, 16#28#,
      16#29#, 16#2A#, 16#34#, 16#35#, 16#36#, 16#37#, 16#38#, 16#39#, 16#3A#, 16#43#, 16#44#, 16#45#,
      16#46#, 16#47#, 16#48#, 16#49#, 16#4A#, 16#53#, 16#54#, 16#55#, 16#56#, 16#57#, 16#58#, 16#59#,
      16#5A#, 16#63#, 16#64#, 16#65#, 16#66#, 16#67#, 16#68#, 16#69#, 16#6A#, 16#73#, 16#74#, 16#75#,
      16#76#, 16#77#, 16#78#, 16#79#, 16#7A#, 16#83#, 16#84#, 16#85#, 16#86#, 16#87#, 16#88#, 16#89#,
      16#8A#, 16#92#, 16#93#, 16#94#, 16#95#, 16#96#, 16#97#, 16#98#, 16#99#, 16#9A#, 16#A2#, 16#A3#,
      16#A4#, 16#A5#, 16#A6#, 16#A7#, 16#A8#, 16#A9#, 16#AA#, 16#B2#, 16#B3#, 16#B4#, 16#B5#, 16#B6#,
      16#B7#, 16#B8#, 16#B9#, 16#BA#, 16#C2#, 16#C3#, 16#C4#, 16#C5#, 16#C6#, 16#C7#, 16#C8#, 16#C9#,
      16#CA#, 16#D2#, 16#D3#, 16#D4#, 16#D5#, 16#D6#, 16#D7#, 16#D8#, 16#D9#, 16#DA#, 16#E1#, 16#E2#,
      16#E3#, 16#E4#, 16#E5#, 16#E6#, 16#E7#, 16#E8#, 16#E9#, 16#EA#, 16#F1#, 16#F2#, 16#F3#, 16#F4#,
      16#F5#, 16#F6#, 16#F7#, 16#F8#, 16#F9#, 16#FA#];

   AC_Chroma_Bits : constant Byte_Array (1 .. 16) := [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 16#77#];
   AC_Chroma_Values : constant Byte_Array (1 .. 162) :=
     [16#00#, 16#01#, 16#02#, 16#03#, 16#11#, 16#04#, 16#05#, 16#21#, 16#31#, 16#06#, 16#12#, 16#41#,
      16#51#, 16#07#, 16#61#, 16#71#, 16#13#, 16#22#, 16#32#, 16#81#, 16#08#, 16#14#, 16#42#, 16#91#,
      16#A1#, 16#B1#, 16#C1#, 16#09#, 16#23#, 16#33#, 16#52#, 16#F0#, 16#15#, 16#62#, 16#72#, 16#D1#,
      16#0A#, 16#16#, 16#24#, 16#34#, 16#E1#, 16#25#, 16#F1#, 16#17#, 16#18#, 16#19#, 16#1A#, 16#26#,
      16#27#, 16#28#, 16#29#, 16#2A#, 16#35#, 16#36#, 16#37#, 16#38#, 16#39#, 16#3A#, 16#43#, 16#44#,
      16#45#, 16#46#, 16#47#, 16#48#, 16#49#, 16#4A#, 16#53#, 16#54#, 16#55#, 16#56#, 16#57#, 16#58#,
      16#59#, 16#5A#, 16#63#, 16#64#, 16#65#, 16#66#, 16#67#, 16#68#, 16#69#, 16#6A#, 16#73#, 16#74#,
      16#75#, 16#76#, 16#77#, 16#78#, 16#79#, 16#7A#, 16#82#, 16#83#, 16#84#, 16#85#, 16#86#, 16#87#,
      16#88#, 16#89#, 16#8A#, 16#92#, 16#93#, 16#94#, 16#95#, 16#96#, 16#97#, 16#98#, 16#99#, 16#9A#,
      16#A2#, 16#A3#, 16#A4#, 16#A5#, 16#A6#, 16#A7#, 16#A8#, 16#A9#, 16#AA#, 16#B2#, 16#B3#, 16#B4#,
      16#B5#, 16#B6#, 16#B7#, 16#B8#, 16#B9#, 16#BA#, 16#C2#, 16#C3#, 16#C4#, 16#C5#, 16#C6#, 16#C7#,
      16#C8#, 16#C9#, 16#CA#, 16#D2#, 16#D3#, 16#D4#, 16#D5#, 16#D6#, 16#D7#, 16#D8#, 16#D9#, 16#DA#,
      16#E2#, 16#E3#, 16#E4#, 16#E5#, 16#E6#, 16#E7#, 16#E8#, 16#E9#, 16#EA#, 16#F2#, 16#F3#, 16#F4#,
      16#F5#, 16#F6#, 16#F7#, 16#F8#, 16#F9#, 16#FA#];

   Segment_Length : constant := 2 + 4 * 17 + 12 + 162 + 12 + 162;

   function Default_Huffman_Segment return Byte_Array is
      --  Tc/Th: 0x00 luminance DC, 0x10 luminance AC, 0x01 chrominance DC, 0x11 chrominance AC.
      Head : constant Byte_Array (1 .. 4) :=
        [16#FF#, 16#C4#, Byte (Segment_Length / 256), Byte (Segment_Length mod 256)];
   begin
      return Head
        & Byte_Array'(1 => 16#00#) & DC_Luma_Bits & DC_Values
        & Byte_Array'(1 => 16#10#) & AC_Luma_Bits & AC_Luma_Values
        & Byte_Array'(1 => 16#01#) & DC_Chroma_Bits & DC_Values
        & Byte_Array'(1 => 16#11#) & AC_Chroma_Bits & AC_Chroma_Values;
   end Default_Huffman_Segment;

   ----------------------------------------------------------------------------------------------------------
   --  Cancellation: jpeglib's Continue callback reads the decoding task's work budget.
   ----------------------------------------------------------------------------------------------------------

   --  Set to make the pictures under way stop.
   type Flag is new Boolean with Atomic;
   type Flag_Access is access all Flag;

   type Watch is record
      Work      : Work_Budget.Budget;
      Abandoned : Flag_Access := null;
   end record;

   No_Watch : constant Watch := (others => <>);

   package Watch_Attributes is new Ada.Task_Attributes (Watch, No_Watch);

   function Keep_Going return Boolean is
      Item   : Watch := Watch_Attributes.Value;
      Status : Status_Code := Ok;
   begin
      if Item.Abandoned /= null and then Boolean (Item.Abandoned.all) then
         return False;
      end if;
      Work_Budget.Check (Item.Work, Status);
      Watch_Attributes.Set_Value (Item);
      return Status = Ok;
   end Keep_Going;

   ----------------------------------------------------------------------------------------------------------
   --  Marker walk.
   ----------------------------------------------------------------------------------------------------------

   type Factor_Array is array (1 .. 4) of Natural;

   --  What the marker walk found before the first scan.
   type Picture_Summary is record
      Frame_Marker   : Byte := 0;
      Precision      : Natural := 0;
      Width          : Natural := 0;
      Height         : Natural := 0;
      Components     : Natural := 0;
      H, V           : Factor_Array := [others => 0];
      Has_Tables     : Boolean := False;
      Scan_At        : Byte_Offset := 0;
      AVI1           : Boolean := False;
      Polarity       : Natural := 0;
      JFIF           : Boolean := False;
      Second_Picture : Boolean := False;
   end record;

   procedure Inspect
     (Data   : Byte_Array;
      Pic    : out Picture_Summary;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      P         : Byte_Offset := Data'First;
      Marker_At : Byte_Offset;
      M         : Byte;
      L         : Natural;

      procedure Bad (Detail : String) is
      begin
         Add (Env.Diagnostics, Jpeg_Decode_Failed, Detail => Detail);
         Status := Malformed;
      end Bad;

      procedure Short is
      begin
         Add (Env.Diagnostics, Jpeg_Decode_Failed, Detail => "picture ends before its first scan");
         Status := Truncated;
      end Short;
   begin
      Pic := (others => <>);
      Status := Ok;
      if Data'Length < 4 or else Data (P) /= 16#FF# or else Data (P + 1) /= 16#D8# then
         Bad ("packet does not start with SOI");
         return;
      end if;
      P := P + 2;
      loop
         if P >= Data'Last then
            Short;
            return;
         elsif Data (P) /= 16#FF# then
            Bad ("marker expected");
            return;
         end if;
         Marker_At := P;
         while P <= Data'Last and then Data (P) = 16#FF# loop
            P := P + 1;
         end loop;
         if P > Data'Last then
            Short;
            return;
         end if;
         M := Data (P);
         P := P + 1;
         case M is
            when 16#D8# =>
               Bad ("second SOI before the first scan");
               return;
            when 16#D9# =>
               Bad ("EOI before the first scan");
               return;
            when 16#00# | 16#D0# .. 16#D7# =>
               Bad ("restart marker or stuffed byte in the header");
               return;
            when 16#01# =>
               null;
            when others =>
               if P >= Data'Last then
                  Short;
                  return;
               end if;
               L := Natural (Data (P)) * 256 + Natural (Data (P + 1));
               if L < 2 then
                  Bad ("segment length below 2");
                  return;
               elsif Byte_Offset (L) > Data'Last - P + 1 then
                  Short;
                  return;
               end if;
               declare
                  First : constant Byte_Offset := P + 2;
                  Last  : constant Byte_Offset := P + Byte_Offset (L) - 1;
               begin
                  case M is
                     when 16#C4# =>
                        Pic.Has_Tables := True;
                     when 16#C0# .. 16#C3# | 16#C5# .. 16#C7# | 16#C9# .. 16#CB# | 16#CD# .. 16#CF# =>
                        if Pic.Frame_Marker /= 0 then
                           Bad ("second frame header");
                           return;
                        elsif L < 8 then
                           Bad ("frame header too short");
                           return;
                        end if;
                        Pic.Frame_Marker := M;
                        Pic.Precision := Natural (Data (First));
                        Pic.Height := Natural (Data (First + 1)) * 256 + Natural (Data (First + 2));
                        Pic.Width := Natural (Data (First + 3)) * 256 + Natural (Data (First + 4));
                        Pic.Components := Natural (Data (First + 5));
                        if Pic.Components = 0 or else L /= 8 + 3 * Pic.Components then
                           Bad ("frame header length does not match its components");
                           return;
                        end if;
                        for C in 1 .. Natural'Min (Pic.Components, 4) loop
                           declare
                              HV : constant Natural := Natural (Data (First + 6 + Byte_Offset (3 * (C - 1)) + 1));
                           begin
                              Pic.H (C) := HV / 16;
                              Pic.V (C) := HV mod 16;
                           end;
                        end loop;
                     when 16#E0# =>
                        if L >= 7 and then Data (First) = Character'Pos ('A')
                          and then Data (First + 1) = Character'Pos ('V')
                          and then Data (First + 2) = Character'Pos ('I')
                          and then Data (First + 3) = Character'Pos ('1')
                        then
                           Pic.AVI1 := True;
                           Pic.Polarity := Natural (Data (First + 4));
                        elsif L >= 7 and then Data (First) = Character'Pos ('J')
                          and then Data (First + 1) = Character'Pos ('F')
                          and then Data (First + 2) = Character'Pos ('I')
                          and then Data (First + 3) = Character'Pos ('F') and then Data (First + 4) = 0
                        then
                           Pic.JFIF := True;
                        end if;
                     when 16#DA# =>
                        Pic.Scan_At := Marker_At;
                     when others =>
                        null;
                  end case;
                  P := Last + 1;
               end;
               exit when M = 16#DA#;
         end case;
      end loop;
      if Pic.Frame_Marker = 0 then
         Bad ("no frame header before the first scan");
         return;
      end if;
      --  Entropy-coded data never holds FF D8: a second SOI is a second picture (a field pair).
      for I in P .. Data'Last - 1 loop
         if Data (I) = 16#FF# and then Data (I + 1) = 16#D8# then
            Pic.Second_Picture := True;
            exit;
         end if;
      end loop;
   end Inspect;

   ----------------------------------------------------------------------------------------------------------

   ----------------------------------------------------------------------------------------------------------
   --  Pictures under way.
   ----------------------------------------------------------------------------------------------------------

   --  One picture: what its decode needs, and what came of it.
   type Picture is limited record
      Item      : Videolib.Packets.Packet;
      --  Its own diagnostics and work count, and the decoder's account and limits.
      Env       : Environment;
      --  The bytes reserved for it that it has not drawn yet.
      Pledge    : Byte_Count := 0;

      Status    : Status_Code := Ok;
      --  Whether the output format was reached, with the diagnostics there were by then.
      Formatted : Boolean := False;
      Early     : Natural := 0;
      Format    : Pixel_Format := Gray_8;
      Depth     : Positive := 8;
      Layout    : Frame_Layout;
      Storage   : Buffers.Shared_Buffer;
      Colour    : Videolib.Colour.Colour_Description;
      --  A programming error to raise when its turn comes.
      Raised    : Boolean := False;
      Error     : Ada.Exceptions.Exception_Occurrence;
   end record;

   type Picture_Array is array (Natural range <>) of Picture;

   --  Picture N, counted from the first after Configure or Reset, is in slot N mod (Last + 1), and is decoded once
   --  Done has N + 1 for its slot. Pictures Collected .. Started - 1 are under way.
   type Picture_Ring (Last : Natural) is limited new Worker_Pools.Job with record
      Width, Height : Natural := 0;
      Slots         : Picture_Array (0 .. Last);
      Done          : Worker_Pools.Progress (Last);
      Started       : Natural := 0;
      Collected     : Natural := 0;
      Streaming     : Boolean := False;
      Abandoned     : aliased Flag := False;
   end record;

   --  Decode picture Part, on whichever task; raises nothing.
   overriding procedure Run (Item : in out Picture_Ring; Part : Natural);

   procedure Free is new Ada.Unchecked_Deallocation (Picture_Ring, Ring_Access);

   overriding procedure Configure
     (Codec  : in out MJPEG_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      V : Videolib.Tracks.Video_Description renames Track.Video;
   begin
      if not V.Size_Known or else V.Coded_Width = 0 or else V.Coded_Height = 0 then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "MJPEG track without a known size");
         Status := Malformed;
         return;
      elsif V.Coded_Width > Env.Bounds.Max_Side or else V.Coded_Height > Env.Bounds.Max_Side
        or else V.Coded_Width > 65_535 or else V.Coded_Height > 65_535
        or else Positive_64 (V.Coded_Width) * Positive_64 (V.Coded_Height) > Env.Bounds.Max_Frame_Pixels
      then
         Add (Env.Diagnostics, Generic_Limit, Detail => "MJPEG frame larger than the limits");
         Status := Over_Limit;
         return;
      end if;
      Codec.Width := V.Coded_Width;
      Codec.Height := V.Coded_Height;
      Codec.Format_Known := False;
      Codec.Track := Track;
      Codec.Pool := Env.Pool;
      Codec.Ring := new Picture_Ring (Last => (if Env.Pool = null then 0 else Worker_Pools.Helpers (Env.Pool.all)));
      Status := Ok;
   end Configure;

   type Jpeg_Bytes_Access is access Jpeglib.Streams.Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Jpeglib.Streams.Byte_Array, Jpeg_Bytes_Access);
   procedure Free is new Ada.Unchecked_Deallocation
     (Jpeglib.Streams.Byte_Array, Jpeglib.Streams.Byte_Array_Access);

   type Plane_Storage is array (1 .. 3) of Jpeglib.Streams.Byte_Array_Access;

   --  Decode P in the calling task. Everything it needs is in P; Abandoned stops it.
   procedure Decode_Picture (P : in out Picture; Width, Height : Natural; Abandoned : Flag_Access) is
      Env    : Environment renames P.Env;
      Status : Status_Code renames P.Status;

      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Pic         : Picture_Summary;
      Insert      : Boolean := False;

      Input_Bytes : Jpeg_Bytes_Access;
      Planes      : Plane_Storage := [others => null];
      Input       : aliased Jpeglib.Streams.Memory_Source;
      Decoder     : Jpeglib.Decoding.Decoder;
      Started     : Boolean := False;
      Charged     : Byte_Count := 0;
      Drawn       : Byte_Count := 0;

      --  Charge Bytes until Clean_Up: from what was reserved for the picture while that lasts.
      procedure Charge (Bytes : Byte_Count) is
      begin
         if Bytes <= P.Pledge then
            P.Pledge := P.Pledge - Bytes;
            Drawn := Drawn + Bytes;
            Status := Ok;
            return;
         end if;
         Memory_Budget.Reserve (Env.Account, Bytes, Status);
         if Status = Ok then
            Charged := Charged + Bytes;
         end if;
      end Charge;

      procedure Clean_Up is
      begin
         if Started then
            Jpeglib.Decoding.Finalize (Decoder);
            Started := False;
         end if;
         Free (Input_Bytes);
         for Plane of Planes loop
            Free (Plane);
         end loop;
         if Charged > 0 then
            Memory_Budget.Release (Env.Account, Charged);
            Charged := 0;
         end if;
         P.Pledge := P.Pledge + Drawn;
         Drawn := 0;
         Watch_Attributes.Set_Value (No_Watch);
      end Clean_Up;

      procedure Failed (Step : Jpeglib.Results.Result) is
         Code : constant Jpeglib.Errors.Error_Code := Step.First_Error.Code;
         Name : constant String := Jpeglib.Errors.Error_Code'Image (Code);
      begin
         case Code is
            when Jpeglib.Errors.Pixel_Count_Exceeded | Jpeglib.Errors.Output_Limit_Exceeded
               | Jpeglib.Errors.Metadata_Limit_Exceeded =>
               Add (Env.Diagnostics, Memory_Limit, Detail => "jpeglib limit: " & Name);
               Status := Over_Limit;
            when Jpeglib.Errors.Unsupported_Feature =>
               Add (Env.Diagnostics, Jpeg_Unsupported_Variant, Detail => "jpeglib: unsupported JPEG feature");
               Status := Unsupported_Feature;
            when Jpeglib.Errors.Operation_Cancelled =>
               Status := Ok;
               Work_Budget.Check (Env.Work, Status);
               if Status = Ok then
                  Status := Cancelled;
               end if;
            when Jpeglib.Errors.Source_Unexpected_EOI =>
               Add (Env.Diagnostics, Jpeg_Decode_Failed, Detail => "picture truncated");
               Status := Truncated;
            when Jpeglib.Errors.Internal_Invariant_Failed =>
               Clean_Up;
               raise Program_Error with "jpeglib reported an internal invariant failure";
            when others =>
               Add (Env.Diagnostics, Jpeg_Decode_Failed, Detail => "jpeglib: " & Name);
               Status := Malformed;
         end case;
      end Failed;
   begin
      Packet_Bridge.Storage_Of (P.Item, Payload, First, Last);
      Inspect (Payload.Data (First .. Last), Pic, Env, Status);
      if Status /= Ok then
         return;
      end if;
      if Pic.Second_Picture or else (Pic.AVI1 and then Pic.Polarity in 1 | 2) then
         Add (Env.Diagnostics, Avi_Field_Pair_Unsupported, Detail => "packet holds a field pair");
         Status := Unsupported_Feature;
         return;
      elsif Pic.Height = 0 then
         Add (Env.Diagnostics, Jpeg_Unsupported_Variant, Detail => "height given by a DNL marker");
         Status := Unsupported_Feature;
         return;
      elsif Pic.Width /= Width or else Pic.Height /= Height then
         Add (Env.Diagnostics, Jpeg_Geometry_Changed,
              Detail => "picture" & Natural'Image (Pic.Width) & " x" & Natural'Image (Pic.Height)
                        & " in a" & Natural'Image (Width) & " x" & Natural'Image (Height) & " track");
         Status := Unsupported_Feature;
         return;
      elsif Pic.Precision > 12 or else Pic.Precision < 2 then
         Add (Env.Diagnostics, Jpeg_Unsupported_Variant, Detail => "sample precision beyond 12 bits");
         Status := Unsupported_Profile;
         return;
      end if;
      if not Pic.Has_Tables then
         if Pic.Frame_Marker in 16#C0# | 16#C1# then
            Insert := True;
         elsif Pic.Frame_Marker not in 16#C9# .. 16#CB# | 16#CD# .. 16#CF# then
            Add (Env.Diagnostics, Jpeg_Missing_Huffman_Tables,
                 Detail => "no Huffman tables before the first scan of a non-sequential picture");
            Status := Unsupported_Feature;
            return;
         end if;
      end if;

      --  Choose the output format.
      declare
         W      : constant Natural := Width;
         H      : constant Natural := Height;
         Deep   : constant Boolean := Pic.Precision > 8;
         Format : Pixel_Format := Gray_8;
         Native : Boolean := True;
         Depth  : Positive := (if Deep then Pic.Precision else 8);
      begin
         if Pic.Components = 1 then
            Format := (if Deep then Gray_16 else Gray_8);
         elsif Pic.Components = 3 then
            declare
               Chroma_Equal : constant Boolean := Pic.H (2) = Pic.H (3) and then Pic.V (2) = Pic.V (3);
               Rx : constant Natural := (if Chroma_Equal and then Pic.H (2) > 0 and then Pic.H (1) mod Pic.H (2) = 0
                                         then Pic.H (1) / Pic.H (2) else 0);
               Ry : constant Natural := (if Chroma_Equal and then Pic.V (2) > 0 and then Pic.V (1) mod Pic.V (2) = 0
                                         then Pic.V (1) / Pic.V (2) else 0);
            begin
               if Rx = 1 and then Ry = 1 then
                  Format := (if Deep then YUV444_16 else YUV444_8);
               elsif Rx = 2 and then Ry = 1 then
                  Format := (if Deep then YUV422_16 else YUV422_8);
               elsif Rx = 2 and then Ry = 2 then
                  Format := (if Deep then YUV420_16 else YUV420_8);
               else
                  Native := False;
               end if;
            end;
         else
            Add (Env.Diagnostics, Jpeg_Unsupported_Variant,
                 Detail => Natural'Image (Pic.Components) & "-component picture");
            Status := Unsupported_Feature;
            return;
         end if;

         Status := Ok;
         Work_Budget.Charge (Env.Work, Natural_64 (Last - First + 1) + Natural_64 (W) * Natural_64 (H), Status);
         if Status /= Ok then
            return;
         end if;

         begin
            --  The picture as jpeglib reads it, with the default tables inserted before the first scan.
            declare
               Data   : Byte_Array renames Payload.Data (First .. Last);
               Tables : constant Byte_Array := (if Insert then Default_Huffman_Segment else Byte_Array'(1 .. 0 => 0));
               Total  : constant Natural := Natural (Data'Length) + Natural (Tables'Length);
               K      : Positive := 1;
            begin
               Charge (Byte_Count (Total));
               if Status /= Ok then
                  return;
               end if;
               Input_Bytes := new Jpeglib.Streams.Byte_Array (1 .. Total);
               for I in Data'Range loop
                  if Insert and then I = Pic.Scan_At then
                     for T of Tables loop
                        Input_Bytes (K) := Jpeglib.Byte (T);
                        K := K + 1;
                     end loop;
                  end if;
                  Input_Bytes (K) := Jpeglib.Byte (Data (I));
                  K := K + 1;
               end loop;
            end;

            --  jpeglib's working storage: capped and charged before it starts.
            declare
               Limit     : constant Byte_Count := Memory_Budget.Limit (Env.Account);
               Live      : constant Byte_Count := Memory_Budget.Live (Env.Account);
               Available : constant Byte_Count := (if Limit > Live then Limit - Live else 0);
               Wanted    : constant Byte_Count :=
                 Work_Per_Sample * Byte_Count (W) * Byte_Count (H) * Byte_Count (Pic.Components) + Work_Slack;
               Cap       : constant Byte_Count :=
                 (if P.Pledge >= Wanted then Wanted else Byte_Count'Min (Wanted, Available));
               Bound     : constant Jpeglib.Limits.Limit_Set :=
                 (Jpeglib.Limits.Default_Limits with delta
                    Max_Width             => Jpeglib.Image_Width (Natural'Max (W, 1)),
                    Max_Height            => Jpeglib.Image_Height (Natural'Max (H, 1)),
                    Max_Pixels            => Jpeglib.Pixel_Count (Positive_64 (W) * Positive_64 (H)),
                    Max_Components        => 3,
                    Max_Metadata_Bytes    => Jpeglib.Byte_Count (Env.Bounds.Max_Metadata_Bytes),
                    Max_ICC_Profile_Bytes => Jpeglib.Byte_Count (Env.Bounds.Max_Metadata_Bytes),
                    Max_Coefficient_Bytes => Jpeglib.Byte_Count (Cap),
                    Max_Output_Bytes      => Jpeglib.Byte_Count (Cap),
                    Max_Allocation_Bytes  => Jpeglib.Byte_Count (Cap));
               Options   : constant Jpeglib.Decoding.Options :=
                 (Output_Format        => Jpeglib.Images.RGB_24,
                  Raw_Output_Precision => Jpeglib.Sample_Precision (Depth),
                  Raw_Precision        => (if Deep then Jpeglib.Decoding.Preserve_Source_Precision
                                           else Jpeglib.Decoding.Scale_To_Output_Precision),
                  Raw_Byte_Order       => Jpeglib.Decoding.Least_Significant_Byte_First,
                  Continue             => Keep_Going'Access,
                  others               => <>);
               Step      : Jpeglib.Results.Result;
            begin
               Charge (Cap);
               if Status /= Ok then
                  Add (Env.Diagnostics, Memory_Limit, Detail => "no memory left for jpeglib");
                  Clean_Up;
                  return;
               end if;
               Watch_Attributes.Set_Value ((Env.Work, Abandoned));
               Jpeglib.Streams.Open (Input, Jpeglib.Streams.Const_Byte_Array_Access (Input_Bytes));
               Jpeglib.Decoding.Initialize (Decoder, Input'Access, Options, Bound);
               Started := True;
               Step := Jpeglib.Decoding.Read_Header (Decoder);
               if not Jpeglib.Results.Succeeded (Step) then
                  Failed (Step);
                  Clean_Up;
                  return;
               end if;
               declare
                  Head : constant Jpeglib.Decoding.Image_Info := Jpeglib.Decoding.Header (Decoder);
               begin
                  if Pic.Components = 3 and then Head.Color_Model /= Jpeglib.YCbCr then
                     --  RGB (or a sampling with no native layout): jpeglib converts.
                     Native := False;
                  end if;
               end;
               if not Native then
                  Format := RGB_24;
                  Depth := 8;
               end if;
               P.Format := Format;
               P.Depth := Depth;
               P.Early := Env.Diagnostics.Count;
               P.Formatted := True;

               declare
                  Layout  : Frame_Layout renames P.Layout;
                  Storage : Buffers.Shared_Buffer renames P.Storage;
                  Per     : constant Natural := (if Depth > 8 then 2 else 1);
               begin
                  Compute_Layout (Format, W, H, Depth, Output_Alignment, Layout, Status);
                  if Status /= Ok then
                     Clean_Up;
                     return;
                  end if;
                  declare
                     Need : constant Byte_Count := Layout.Total_Bytes + Buffers.Overhead;
                     Paid : constant Boolean := Need <= P.Pledge;
                  begin
                     if Paid then
                        P.Pledge := P.Pledge - Need;
                     end if;
                     Buffers.Allocate (Storage, Env.Account, Layout.Total_Bytes, Status, Reserved => Paid);
                  end;
                  if Status /= Ok then
                     Clean_Up;
                     return;
                  end if;
                  if Native then
                     declare
                        Count : constant Jpeglib.Component_Index := Jpeglib.Component_Index (Pic.Components);
                        Views : Jpeglib.Decoding.Raw_Component_View_Array (1 .. Count);
                     begin
                        for C in 1 .. Pic.Components loop
                           declare
                              PL    : constant Plane_Layout := Layout.Planes (Plane_Number (C));
                              Bytes : constant Natural := PL.Width * Per * PL.Height;
                           begin
                              Charge (Byte_Count (Bytes));
                              if Status /= Ok then
                                 Clean_Up;
                                 return;
                              end if;
                              Planes (C) := new Jpeglib.Streams.Byte_Array (1 .. Natural'Max (Bytes, 1));
                              Views (Jpeglib.Component_Index (C)) :=
                                (Width            => PL.Width,
                                 Height           => PL.Height,
                                 Stride           => Jpeglib.Row_Stride (PL.Width * Per),
                                 Accessible_Bytes => Jpeglib.Byte_Count (Bytes),
                                 Storage          => Planes (C));
                           end;
                        end loop;
                        Step := Jpeglib.Decoding.Decode_Raw_Components (Decoder, Views);
                     end;
                  else
                     Charge (Byte_Count (W) * Byte_Count (H) * 3);
                     if Status /= Ok then
                        Clean_Up;
                        return;
                     end if;
                     Planes (1) := new Jpeglib.Streams.Byte_Array (1 .. W * H * 3);
                     declare
                        View : Jpeglib.Images.Mutable_Image_View :=
                          (Descriptor => (Width            => Jpeglib.Image_Width (W),
                                          Height           => Jpeglib.Image_Height (H),
                                          Format           => Jpeglib.Images.RGB_24,
                                          Stride           => Jpeglib.Row_Stride (W * 3),
                                          Accessible_Bytes => Jpeglib.Byte_Count (W * H * 3)),
                           Storage    => Planes (1));
                     begin
                        Step := Jpeglib.Decoding.Decode_Image (Decoder, View);
                     end;
                  end if;
                  if not Jpeglib.Results.Succeeded (Step) then
                     Failed (Step);
                     Clean_Up;
                     return;
                  end if;

                  --  Rows into the frame's aligned planes.
                  declare
                     Target : Byte_Array renames Storage.Data.all;
                  begin
                     for C in 1 .. Plane_Count (Format) loop
                        declare
                           PL  : constant Plane_Layout := Layout.Planes (C);
                           Row : constant Natural := Natural (PL.Row_Bytes);
                           Src : Jpeglib.Streams.Byte_Array renames Planes (Natural (C)).all;
                        begin
                           for Y in 0 .. PL.Height - 1 loop
                              declare
                                 To   : constant Byte_Offset :=
                                   1 + Byte_Offset (PL.Offset + Byte_Count (Y) * PL.Stride);
                                 From : constant Positive := 1 + Y * Row;
                              begin
                                 for X in 0 .. Row - 1 loop
                                    Target (To + Byte_Offset (X)) := Byte (Src (From + X));
                                 end loop;
                              end;
                           end loop;
                        end;
                     end loop;
                  end;

                  if Format /= RGB_24 then
                     --  JFIF YCbCr: full-range BT.601 with centred chroma.
                     declare
                        Origin : constant Videolib.Colour.Value_Source :=
                          (if Pic.JFIF or else Pic.AVI1 then Videolib.Colour.From_Codec else Videolib.Colour.Assumed);
                     begin
                        P.Colour.Sample_Range := Videolib.Colour.Full_Range;
                        P.Colour.Range_Source := Origin;
                        if Pic.Components = 3 then
                           P.Colour.Matrix := Videolib.Colour.BT601_Matrix;
                           P.Colour.Matrix_Source := Origin;
                           P.Colour.Location := Videolib.Colour.Center_Location;
                           P.Colour.Location_Source := Origin;
                        end if;
                     end;
                  end if;
                  Clean_Up;
                  Status := Ok;
               end;
            end;
         exception
            when Storage_Error =>
               Clean_Up;
               Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "allocation for jpeglib failed");
               Status := Out_Of_Memory;
         end;
      end;
   end Decode_Picture;

   overriding procedure Run (Item : in out Picture_Ring; Part : Natural) is
      Slot : constant Natural := Part mod (Item.Last + 1);
      P    : Picture renames Item.Slots (Slot);
   begin
      begin
         Decode_Picture (P, Item.Width, Item.Height, Item.Abandoned'Unchecked_Access);
      exception
         when E : others =>
            P.Raised := True;
            Ada.Exceptions.Save_Occurrence (P.Error, E);
      end;
      Memory_Budget.Release (P.Env.Account, P.Pledge);
      P.Pledge := 0;
      Worker_Pools.Publish (Item.Done, Slot, Part + 1);
   end Run;

   --  Finish the oldest picture under way: wait for it, then emit its frame or report why there is none, exactly
   --  as if it had been decoded here and now.
   procedure Collect
     (Codec  : in out MJPEG_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Ring    : Picture_Ring renames Codec.Ring.all;
      Slot    : constant Natural := Ring.Collected mod (Ring.Last + 1);
      P       : Picture renames Ring.Slots (Slot);
      Reached : Natural;

      --  Add the picture's first Count diagnostics to the decoder's.
      procedure Report (Count : Natural) is
      begin
         for K in 1 .. Count loop
            Add (Env.Diagnostics, P.Env.Diagnostics.Items (K));
         end loop;
      end Report;
   begin
      if Ring.Streaming then
         Worker_Pools.Wait (Ring.Done, Slot, 0, Reached);
         if Reached <= Ring.Collected then
            --  Not decoded yet: help with the next picture nobody has taken, if any, rather than just wait.
            Worker_Pools.Run_Next_Part (Codec.Pool.all);
            Worker_Pools.Wait (Ring.Done, Slot, Ring.Collected + 1, Reached);
         end if;
      end if;
      Ring.Collected := Ring.Collected + 1;

      if P.Raised then
         Ada.Exceptions.Reraise_Occurrence (P.Error);
      end if;
      if P.Formatted and then Codec.Format_Known and then (P.Format /= Codec.Format or else P.Depth /= Codec.Depth) then
         Report (P.Early);
         Add (Env.Diagnostics, Codec_Format_Changed, Detail => "MJPEG picture format changed");
         Status := Unsupported_Feature;
      else
         Report (P.Env.Diagnostics.Count);
         Status := P.Status;
      end if;
      if Status = Ok then
         declare
            P_Info : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (P.Item);
            V      : Videolib.Tracks.Video_Description renames Codec.Track.Video;
            Info   : Videolib.Frames.Frame_Info;
         begin
            Info.Layout := P.Layout;
            Info.Visible_Width := Codec.Width;
            Info.Visible_Height := Codec.Height;
            Info.Aspect_Known := V.Aspect_Known;
            Info.Sample_Aspect := V.Sample_Aspect;
            Info.Display := V.Display;
            Info.Interlaced := Videolib.Tracks."=" (V.Scan, Videolib.Tracks.Interlaced);
            Info.Top_First := V.Top_First;
            Info.Colour := Videolib.Colour.Merge (P.Colour, V.Colour, Env.Diagnostics);
            Info.PTS := (if P_Info.PTS.Known then P_Info.PTS else P_Info.DTS);
            Info.Duration := P_Info.Duration;
            Info.Time_Base := P_Info.Time_Base;
            Info.Keyframe := True;
            Codec.Format_Known := True;
            Codec.Format := P.Format;
            Codec.Depth := P.Depth;
            Sink.Emit (Frame_Bridge.Make (Info, P.Storage));
         end;
      end if;
      P.Storage.Clear;
      P.Item := Videolib.Packets.Null_Packet;
   end Collect;

   --  Drop the pictures under way, stopping the ones being decoded.
   procedure Abandon (Codec : in out MJPEG_Decoder) is
   begin
      if Codec.Ring = null then
         return;
      end if;
      declare
         Ring : Picture_Ring renames Codec.Ring.all;
      begin
         if Ring.Streaming then
            Ring.Abandoned := True;
            Worker_Pools.Close_Stream (Codec.Pool.all);
            Ring.Abandoned := False;
            Ring.Streaming := False;
            Worker_Pools.Reset (Ring.Done);
         end if;
         for P of Ring.Slots loop
            --  A picture no task had taken still holds its reservation.
            Memory_Budget.Release (P.Env.Account, P.Pledge);
            P.Pledge := 0;
            P.Storage.Clear;
            P.Item := Videolib.Packets.Null_Packet;
         end loop;
         Ring.Started := 0;
         Ring.Collected := 0;
      end;
   end Abandon;

   --  The most a picture of Bytes bytes can need at once: its copy with the default tables, jpeglib's working
   --  storage for three components, the planes it writes and the frame, both up to 16 bits a sample.
   function Largest_Need (Width, Height : Natural; Bytes : Byte_Count) return Byte_Count is
     (Bytes + Byte_Count (Default_Huffman_Segment'Length)
      + 3 * Work_Per_Sample * Byte_Count (Width) * Byte_Count (Height) + Work_Slack
      + 2 * 6 * Byte_Count (Width) * Byte_Count (Height)
      + 3 * Output_Alignment * (Byte_Count (Height) + 1) + Buffers.Overhead);

   overriding procedure Decode
     (Codec  : in out MJPEG_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Ring  : Picture_Ring renames Codec.Ring.all;
      --  How many pictures may stay under way afterwards.
      Delay_Most : Natural := Ring.Last;
      Need       : Byte_Count := 0;
   begin
      Status := Ok;
      if Ring.Last > 0 then
         Work_Budget.Check (Env.Work, Status);
         if Status /= Ok then
            return;
         end if;
         Need := Largest_Need (Codec.Width, Codec.Height, Videolib.Packets.Size (Item));
         loop
            Memory_Budget.Reserve (Env.Account, Need, Status);
            exit when Status = Ok;
            if Ring.Started = Ring.Collected then
               --  Alone, it takes what it turns out to need, as on the serial path.
               Need := 0;
               Delay_Most := 0;
               exit;
            end if;
            Collect (Codec, Env, Sink, Status);
            if Status /= Ok then
               return;
            end if;
         end loop;
         if not Ring.Streaming then
            Worker_Pools.Open_Stream (Codec.Pool.all, Ring);
            Ring.Streaming := True;
         end if;
      end if;

      Ring.Width := Codec.Width;
      Ring.Height := Codec.Height;
      declare
         P : Picture renames Ring.Slots (Ring.Started mod (Ring.Last + 1));
      begin
         P.Item := Item;
         P.Env := Env;
         P.Env.Diagnostics := Videolib.Diagnostics.Empty;
         P.Env.Pool := null;
         P.Pledge := Need;
         P.Status := Ok;
         P.Formatted := False;
         P.Early := 0;
         P.Colour := (others => <>);
         P.Raised := False;
      end;
      Ring.Started := Ring.Started + 1;
      if Ring.Streaming then
         Worker_Pools.Add_Part (Codec.Pool.all);
      else
         Ring.Run (Ring.Started - 1);
      end if;

      Status := Ok;
      while Status = Ok and then Ring.Started - Ring.Collected > Delay_Most loop
         Collect (Codec, Env, Sink, Status);
      end loop;
   end Decode;

   overriding procedure Catch_Up
     (Codec  : in out MJPEG_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      --  Every picture stands alone, so nothing but the pictures under way is held back.
      Codec.Flush (Env, Sink, Status);
   end Catch_Up;

   overriding procedure Flush
     (Codec  : in out MJPEG_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      while Status = Ok and then Codec.Ring.Started > Codec.Ring.Collected loop
         Collect (Codec, Env, Sink, Status);
      end loop;
   end Flush;

   overriding procedure Reset (Codec : in out MJPEG_Decoder; Env : in out Environment) is
   begin
      Abandon (Codec);
      Codec.Format_Known := False;
   end Reset;

   overriding procedure Close (Codec : in out MJPEG_Decoder) is
   begin
      Abandon (Codec);
      Free (Codec.Ring);
      Codec.Format_Known := False;
   end Close;

end Videolib.Internal.Codecs.MJPEG;

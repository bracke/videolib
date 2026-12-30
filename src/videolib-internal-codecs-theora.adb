with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Row_Copies;

package body Videolib.Internal.Codecs.Theora is

   use Interfaces;
   use Theora_Headers;
   use Theora_Pictures;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element_Offset;
   use type Theora_Frames.Dialect;
   use type Byte;

   procedure Free is new Ada.Unchecked_Deallocation (Theora_Headers.Setup, Setup_Access);
   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Unsigned_8, Theora_Pictures.Pixel_Array);

   function Name (Codec : Theora_Decoder) return String is
     (if Codec.Form = Theora_Frames.Standard then "Theora" else "VP3");

   procedure Release_Storage (Codec : in out Theora_Decoder) is
   begin
      Release (Codec.Pictures, Codec.Account);
      Free (Codec.Tables);
      if Codec.Tables_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Tables_Bytes);
      end if;
      Codec.Tables_Bytes := 0;
      Codec.Has_Reference := False;
   end Release_Storage;

   procedure Allocate_Tables (Codec : in out Theora_Decoder; Status : out Status_Code) is
      Need : constant Byte_Count := Byte_Count (Theora_Headers.Setup'Max_Size_In_Storage_Elements);
   begin
      Memory_Budget.Reserve (Codec.Account, Need, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Tables_Bytes := Need;
      Codec.Tables := new Theora_Headers.Setup;
   exception
      when Storage_Error =>
         Memory_Budget.Release (Codec.Account, Need);
         Codec.Tables_Bytes := 0;
         Status := Out_Of_Memory;
   end Allocate_Tables;

   --  Read the identification and the tables from the track's private data.
   procedure Read_Headers (Codec : in out Theora_Decoder; Env : in out Environment; Status : out Status_Code) is
      Bytes   : Videolib.Tracks.Byte_Vectors.Vector renames Codec.Track.Codec_Private;
      Spans   : Span_List;
      Storage : Buffers.Shared_Buffer;
      Result  : Fault;

      function Source (S : Span) return MPEG4_Bits.Bit_Source is
        ((Data  => Storage.Data, First => 1 + Byte_Offset (S.First), Last => 1 + Byte_Offset (S.Last),
          others => <>));

      Bits : MPEG4_Bits.Bit_Source;
   begin
      Status := Malformed;
      if not Find_Packets (Bytes, Spans) then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "Theora: no headers");
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Byte_Count (Bytes.Length), Status);
      if Status /= Ok then
         return;
      end if;
      for I in 1 .. Byte_Offset (Bytes.Length) loop
         Storage.Data (I) := Bytes.Element (Natural (I) - 1);
      end loop;
      Bits := Source (Spans (1));
      Read_Identification (Bits, Codec.Identity, Result);
      if Result = None then
         Bits := Source (Spans (3));
         Read_Setup (Bits, Codec.Tables.all, Result);
      end if;
      case Result is
         when None =>
            Status := Ok;
         when Damaged =>
            Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "Theora: damaged header");
            Status := Malformed;
         when Unsupported =>
            Add (Env.Diagnostics, Codec_Unsupported_Tool, Detail => "Theora: unknown version or picture format");
            Status := Unsupported_Feature;
      end case;
   end Read_Headers;

   overriding procedure Configure
     (Codec  : in out Theora_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Id  : Identification renames Codec.Identity;
   begin
      if Track.Codec not in Videolib.Theora | Videolib.VP3 then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Form :=
        (if Track.Codec = Videolib.Theora then Theora_Frames.Standard
         else Theora_Frames.VP31);
      Allocate_Tables (Codec, Status);
      if Status /= Ok then
         return;
      end if;
      if Codec.Form = Theora_Frames.Standard then
         Read_Headers (Codec, Env, Status);
      else
         Set_VP3 (Codec.Tables.all);
         Id := (Width  => Track.Video.Coded_Width,
                Height => Track.Video.Coded_Height,
                others => <>);
         if Id.Width = 0 or else Id.Height = 0 or else Id.Width > 65_520 or else Id.Height > 65_520 then
            Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "VP3: unknown picture size");
            Status := Malformed;
            return;
         end if;
         Id.Columns := (Id.Width + 15) / 16;
         Id.Rows := (Id.Height + 15) / 16;
         --  The part shown begins at the top.
         Id.Bottom := 16 * Id.Rows - Id.Height;
      end if;
      if Status /= Ok then
         return;
      elsif Id.Width > Env.Bounds.Max_Side or else Id.Height > Env.Bounds.Max_Side
        or else 256 * Positive_64 (Id.Columns) * Positive_64 (Id.Rows) > Env.Bounds.Max_Frame_Pixels
        or else Id.Columns > Most_Macroblocks / Id.Rows
      then
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => Name (Codec) & ": picture larger than the limits allow");
         Status := Over_Limit;
      end if;
   end Configure;

   ---------------------------------------------------------------------------------------------------------------

   function Format_Of (Item : Subsampling) return Videolib.Pixel_Formats.Pixel_Format is
     (case Item is
         when Sampling_420 => Videolib.Pixel_Formats.YUV420_8,
         when Sampling_422 => Videolib.Pixel_Formats.YUV422_8,
         when Sampling_444 => Videolib.Pixel_Formats.YUV444_8);

   function Colour_Of (Codec : Theora_Decoder) return Videolib.Colour.Colour_Description is
      use Videolib.Colour;
      Result : Colour_Description;
   begin
      if Codec.Identity.Colour_Space in 1 .. 2 then
         Result.Primaries :=
           (if Codec.Identity.Colour_Space = 1 then BT470M_Primaries else BT470BG_Primaries);
         Result.Primaries_Source := From_Codec;
         Result.Transfer := BT709_Transfer;
         Result.Transfer_Source := From_Codec;
      end if;
      --  All of Theora's colour spaces have these.
      Result.Matrix := BT601_Matrix;
      Result.Matrix_Source := From_Codec;
      Result.Sample_Range := Limited_Range;
      Result.Range_Source := From_Codec;
      if Codec.Identity.Sampling /= Sampling_444 then
         Result.Location := Center_Location;
         Result.Location_Source := From_Codec;
      end if;
      return Result;
   end Colour_Of;

   --  Show the picture in a slot.
   procedure Show
     (Codec  : in out Theora_Decoder;
      Env    : in out Environment;
      Source : Slot;
      Key    : Boolean;
      Packet : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Id      : Identification renames Codec.Identity;
      V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
   begin
      Compute_Layout (Format_Of (Id.Sampling), Id.Width, Id.Height, 8, 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      for P in Theora_Headers.Plane_Number loop
         declare
            Shape : Plane_Shape renames Codec.Pictures.Shapes (P);
            O     : constant Plane_Layout := Output.Planes (Videolib.Pixel_Formats.Plane_Number (P));
            Width : constant Positive := 8 * Shape.Columns;
            Left  : constant Natural := (if Shape.Halved_X then Id.Left / 2 else Id.Left);
            --  Rows are counted from the bottom here and from the top in a frame.
            Above : constant Natural := 16 * Id.Rows - Id.Bottom - Id.Height;
            Top   : constant Natural := 8 * Shape.Rows - 1 - (if Shape.Halved_Y then Above / 2 else Above);
         begin
            for Row in 0 .. O.Height - 1 loop
               declare
                  To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                  From : constant Natural := (Top - Row) * Width + Left;
               begin
                  Copy_Row (Codec.Pictures.Pool (Source) (P) (From .. From + O.Width - 1),
                            Storage.Data (To .. To + Byte_Offset (O.Width) - 1));
               end;
            end loop;
         end;
      end loop;
      Info.Layout := Output;
      Info.Visible_Width := Id.Width;
      Info.Visible_Height := Id.Height;
      if V.Aspect_Known then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := V.Sample_Aspect;
      elsif Id.Aspect_Width > 0 and then Id.Aspect_Height > 0 then
         Info.Aspect_Known := True;
         Info.Sample_Aspect := (Positive_64 (Id.Aspect_Width), Positive_64 (Id.Aspect_Height));
      end if;
      Info.Display := V.Display;
      Info.Colour := Videolib.Colour.Merge (Colour_Of (Codec), V.Colour, Env.Diagnostics);
      Info.PTS := (if Packet.PTS.Known then Packet.PTS else Packet.DTS);
      Info.Duration := Packet.Duration;
      Info.Time_Base := Packet.Time_Base;
      Info.Keyframe := Key;
      Sink.Emit (Frame_Bridge.Make (Info, Storage));
   end Show;

   --  Go on with other headers. The same ones again change nothing.
   procedure Renew
     (Codec : in out Theora_Decoder; Headers : Byte_Array; Env : in out Environment; Status : out Status_Code)
   is
      Track : Videolib.Tracks.Track_Info := Codec.Track;
   begin
      if Natural (Track.Codec_Private.Length) = Headers'Length
        and then (for all K in 0 .. Headers'Length - 1 =>
                    Track.Codec_Private (K) = Headers (Headers'First + Byte_Offset (K)))
      then
         Status := Ok;
         return;
      end if;
      Track.Codec_Private.Clear;
      for B of Headers loop
         Track.Codec_Private.Append (B);
      end loop;
      --  The aspect ratio is in the headers.
      Track.Video.Aspect_Known := False;
      Configure (Codec, Track, Env, Status);
   end Renew;

   overriding procedure Decode
     (Codec  : in out Theora_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Pictures    : Theora_Pictures.Store renames Codec.Pictures;
      Packet      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Header      : Theora_Frames.Picture_Header;
      Result      : Fault;
      Valid       : Boolean;
      Steps       : Step_Table;
   begin
      if Codec.Form = Theora_Frames.Standard and then Videolib.Packets.Has_Side_Data (Item)
        and then Videolib.Packets.Side_Data_Id (Item) = Videolib.Packets.New_Headers
      then
         Renew (Codec, Videolib.Packets.Side_Data (Item), Env, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last < First then
         if Codec.Has_Reference then
            Show (Codec, Env, Pictures.Previous_Slot, False, Packet, Sink, Status);
         else
            Add (Env.Diagnostics, Codec_Missing_Reference,
                 Detail => Name (Codec) & ": an empty packet needs a preceding key picture");
            Status := Malformed;
         end if;
         return;
      end if;
      if not Ready (Pictures) then
         Allocate (Pictures, Codec.Account, Codec.Identity.Columns, Codec.Identity.Rows, Codec.Identity.Sampling,
                   Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Work_Budget.Charge (Env.Work, Natural_64 (Pictures.Blocks) * 64, Status);
      if Status /= Ok then
         return;
      end if;
      declare
         S : MPEG4_Bits.Bit_Source := (Data => Payload.Data, First => First, Last => Last, others => <>);
      begin
         Theora_Frames.Read_Header (S, Codec.Form, Header, Result);
         if Result /= None then
            Add (Env.Diagnostics, (if Result = Damaged then Codec_Bad_Bitstream else Codec_Unsupported_Tool),
                 Detail => Name (Codec) & ": picture header");
            Status := (if Result = Damaged then Malformed else Unsupported_Feature);
            return;
         elsif not Header.Key and then not Codec.Has_Reference then
            Add (Env.Diagnostics, Codec_Missing_Reference,
                 Detail => Name (Codec) & ": a predicted picture needs a preceding key picture");
            Status := Malformed;
            return;
         end if;
         for Free_Slot in Slot loop
            if Free_Slot not in Pictures.Golden_Slot | Pictures.Previous_Slot then
               Pictures.Target := Free_Slot;
            end if;
         end loop;
         Theora_Frames.Read_Blocks (S, Codec.Form, Header, Codec.Tables.all, Pictures, Valid);
      end;
      if not Valid then
         Codec.Has_Reference := False;
         Add (Env.Diagnostics, Codec_Bad_Bitstream, Detail => Name (Codec) & ": damaged picture");
         Status := Malformed;
         return;
      end if;
      for Kind in Block_Kind loop
         for P in Theora_Headers.Plane_Number loop
            for Q in 0 .. Header.Count - 1 loop
               Compute_Steps (Codec.Tables.all, Kind, P, Header.Qualities (Q), Steps (Kind, P, Q));
            end loop;
         end loop;
      end loop;
      Reconstruct (Pictures, Steps);
      Filter (Pictures, Codec.Tables.Limits (Header.Qualities (0)));
      if Header.Key then
         Pictures.Golden_Slot := Pictures.Target;
      end if;
      Pictures.Previous_Slot := Pictures.Target;
      Codec.Has_Reference := True;
      Show (Codec, Env, Pictures.Target, Header.Key, Packet, Sink, Status);
   end Decode;

   overriding procedure Flush
     (Codec  : in out Theora_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out Theora_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Codec.Has_Reference := False;
   end Reset;

   overriding procedure Close (Codec : in out Theora_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.Theora;

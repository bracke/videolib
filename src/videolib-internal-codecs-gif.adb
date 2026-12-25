with Ada.Unchecked_Deallocation;
with Giflib.Errors;
with Giflib.Limits;
with Giflib.Metadata;
with Giflib.Results;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Codecs.GIF is

   use type Ada.Streams.Stream_Element_Offset;
   use type Giflib.Byte_Count;
   use type Giflib.Source_Offset;
   use type Giflib.Decoding.Event_Kind;
   use type Giflib.Errors.Error_Code;
   use Videolib.Pixel_Formats;
   use Videolib.Diagnostics;

   --  Row alignment of decoded frames.
   Output_Alignment : constant := 16;

   --  giflib's fixed working storage besides the canvas-sized buffers (LZW tables, palettes, state).
   Fixed_Work : constant := 1_048_576;

   --  Canvas-sized buffers giflib keeps: the RGBA canvas and restore snapshot (4 bytes per pixel each) and
   --  the indexed frame (1 byte per pixel).
   Work_Per_Pixel : constant := 9;

   procedure Free is new Ada.Unchecked_Deallocation (Giflib.Streams.Byte_Array, Bytes_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Feed_Source, Feed_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Giflib.Decoding.Decoder, Decoder_Access);


   ----------------------------------------------------------------------------------------------------------
   --  The feed.
   ----------------------------------------------------------------------------------------------------------

   function Unread (Object : Feed_Source) return Natural is
     (if Object.Data = null or else Object.Last < Object.First then 0 else Object.Last - Object.First + 1);

   overriding function Read
     (Object : in out Feed_Source;
      Buffer : out Giflib.Streams.Byte_Array) return Giflib.Streams.Source_Result
   is
      Count : constant Natural := Natural'Min (Buffer'Length, Unread (Object));
   begin
      if Count = 0 then
         return (Error => Giflib.Errors.No_Error_Value, Count => 0, End_Of_Input => True);
      end if;
      Buffer (Buffer'First .. Buffer'First + Count - 1) := Object.Data (Object.First .. Object.First + Count - 1);
      Object.First := Object.First + Count;
      Object.Consumed := Object.Consumed + Giflib.Source_Offset (Count);
      return (Error => Giflib.Errors.No_Error_Value, Count => Giflib.Byte_Count (Count), End_Of_Input => False);
   end Read;

   overriding function Offset (Object : Feed_Source) return Giflib.Source_Offset is (Object.Consumed);

   overriding function Skip
     (Object : in out Feed_Source;
      Count  : Giflib.Byte_Count) return Giflib.Streams.Source_Result
   is
      Done : constant Natural := Natural (Giflib.Byte_Count'Min (Count, Giflib.Byte_Count (Unread (Object))));
   begin
      Object.First := Object.First + Done;
      Object.Consumed := Object.Consumed + Giflib.Source_Offset (Done);
      return (Error => Giflib.Errors.No_Error_Value, Count => Giflib.Byte_Count (Done),
              End_Of_Input => Done = 0 and then Count > 0);
   end Skip;

   --  Append Bytes after the unread ones, keeping the buffer charged to Account.
   procedure Supply
     (Object  : in out Feed_Source;
      Account : Memory_Budget.Account;
      Bytes   : Byte_Array;
      Status  : out Status_Code)
   is
      Keep : constant Natural := Unread (Object);
      Need : constant Natural := Keep + Natural (Bytes'Length);
   begin
      Status := Ok;
      if Object.Data = null or else Object.Data'Length < Need then
         declare
            Capacity : constant Natural := Natural'Max (Need, 4_096);
            Grown    : Bytes_Access;
         begin
            Memory_Budget.Reserve (Account, Byte_Count (Capacity), Status);
            if Status /= Ok then
               return;
            end if;
            Grown := new Giflib.Streams.Byte_Array (1 .. Capacity);
            if Keep > 0 then
               Grown (1 .. Keep) := Object.Data (Object.First .. Object.Last);
            end if;
            Free (Object.Data);
            if Object.Charged > 0 then
               Memory_Budget.Release (Account, Object.Charged);
            end if;
            Object.Data := Grown;
            Object.Charged := Byte_Count (Capacity);
         end;
      elsif Keep > 0 and then Object.First > 1 then
         Object.Data (1 .. Keep) := Object.Data (Object.First .. Object.Last);
      end if;
      Object.First := 1;
      Object.Last := Keep;
      for B of Bytes loop
         Object.Last := Object.Last + 1;
         Object.Data (Object.Last) := Giflib.Byte (B);
      end loop;
   end Supply;

   procedure Empty (Object : in out Feed_Source; Account : Memory_Budget.Account) is
   begin
      Free (Object.Data);
      if Object.Charged > 0 then
         Memory_Budget.Release (Account, Object.Charged);
         Object.Charged := 0;
      end if;
      Object.First := 1;
      Object.Last := 0;
      Object.Consumed := 0;
   end Empty;

   ----------------------------------------------------------------------------------------------------------
   --  giflib sessions.
   ----------------------------------------------------------------------------------------------------------

   function Pixels (Codec : GIF_Decoder) return Byte_Count is (Byte_Count (Codec.Width) * Byte_Count (Codec.Height));

   --  giflib's limits for this logical screen.
   function Constraints (Codec : GIF_Decoder; Env : Environment) return Giflib.Limits.Limit_Set is
      Canvas_Bytes : constant Giflib.Byte_Count := Giflib.Byte_Count (Pixels (Codec) * 4);
      Side         : constant Natural := Natural'Min (Env.Bounds.Max_Side, 65_535);
   begin
      return
        (Max_Logical_Width              => Giflib.Image_Width (Side),
         Max_Logical_Height             => Giflib.Image_Height (Side),
         Max_Canvas_Pixels              => Giflib.Pixel_Count (Pixels (Codec)),
         Max_Canvas_Bytes               => Canvas_Bytes,
         --  Frames, compressed bytes and decoded pixels accumulate over a whole animation; the session's work
         --  limit and Max_Packet_Bytes bound them instead.
         Max_Frames                     => Giflib.Frame_Ordinal'Last,
         Max_Frame_Pixels               => Giflib.Pixel_Count (Pixels (Codec)),
         Max_Total_Decoded_Frame_Pixels => Giflib.Pixel_Count'Last,
         Max_Compressed_Bytes           => Giflib.Byte_Count'Last,
         Max_Extensions                 => Natural'Last,
         Max_Retained_Metadata_Bytes    => 0,
         Max_Per_Extension_Bytes        => Giflib.Byte_Count (Env.Bounds.Max_Packet_Bytes),
         Max_Allocation_Bytes           => Giflib.Byte_Count (Codec.Reserved - Pixels (Codec) * 4),
         Max_Output_Bytes               => Canvas_Bytes,
         Max_LZW_Work                   => 2 ** 62,
         Max_Quantization_Work          => 0,
         Max_Optimization_Work          => 0,
         Max_Warning_Records            => 16,
         Max_Compositor_Snapshot_Bytes  => Canvas_Bytes);
   end Constraints;

   --  Map a giflib failure.
   procedure Failed (Codec : GIF_Decoder; Env : in out Environment; Status : out Status_Code) is
      Code : constant Giflib.Errors.Error_Code :=
        (if Codec.Session = null then Giflib.Errors.Internal_Invariant_Failed
         else Giflib.Decoding.First_Error (Codec.Session.all).Code);
      Name : constant String := Giflib.Errors.Error_Code'Image (Code);
   begin
      case Code is
         when Giflib.Errors.Limit_Exceeded =>
            Add (Env.Diagnostics, Memory_Limit, Detail => "giflib limit: " & Name);
            Status := Over_Limit;
         when Giflib.Errors.Allocation_Failed =>
            Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "giflib allocation failed");
            Status := Out_Of_Memory;
         when Giflib.Errors.Source_Unexpected_End | Giflib.Errors.Truncated_Block
            | Giflib.Errors.LZW_Missing_End_Code =>
            Add (Env.Diagnostics, Gif_Decode_Failed, Detail => "image data incomplete: " & Name);
            Status := Truncated;
         when Giflib.Errors.Unsupported_Feature =>
            Add (Env.Diagnostics, Gif_Decode_Failed, Detail => "giflib: " & Name);
            Status := Unsupported_Feature;
         when Giflib.Errors.Operation_Cancelled =>
            Add (Env.Diagnostics, Cancelled_By_Caller, Detail => "giflib decode cancelled");
            Status := Cancelled;
         when Giflib.Errors.Internal_Invariant_Failed | Giflib.Errors.Invalid_State
            | Giflib.Errors.Buffer_Size_Mismatch | Giflib.Errors.Output_Variant_Mismatch =>
            raise Program_Error with "giflib contract violated: " & Name;
         when others =>
            Add (Env.Diagnostics, Gif_Decode_Failed, Detail => "giflib: " & Name);
            Status := Malformed;
      end case;
   end Failed;

   --  Drop the giflib session and its input.
   procedure End_Session (Codec : in out GIF_Decoder) is
   begin
      if Codec.Session /= null then
         Giflib.Decoding.Finalize (Codec.Session.all);
         Free (Codec.Session);
      end if;
      if Codec.Feed /= null then
         Empty (Codec.Feed.all, Codec.Account);
      end if;
      Codec.Fresh := True;
   end End_Session;

   --  Start a giflib session on the codec private data.
   procedure Start_Session (Codec : in out GIF_Decoder; Env : in out Environment; Status : out Status_Code) is
      Step   : Giflib.Results.Result;
      Header : Giflib.Decoding.Header_Info;
   begin
      End_Session (Codec);
      declare
         Prefix : Byte_Array (1 .. Byte_Offset (Codec.Prefix.Length));
         K      : Byte_Offset := 0;
      begin
         for B of Codec.Prefix loop
            K := K + 1;
            Prefix (K) := B;
         end loop;
         Supply (Codec.Feed.all, Codec.Account, Prefix, Status);
         if Status /= Ok then
            Add (Env.Diagnostics, Memory_Limit, Detail => "GIF decoder input");
            return;
         end if;
      end;
      Codec.Session := new Giflib.Decoding.Decoder (Input => Codec.Feed);
      Step := Giflib.Decoding.Initialize
        (Codec.Session.all,
         (Mode       => Giflib.Decoding.Composited_RGBA,
          Strictness => Giflib.Strict,
          Retention  => Giflib.Metadata.Discard_All),
         Constraints (Codec, Env));
      if Giflib.Results.Succeeded (Step) then
         Step := Giflib.Decoding.Read_Header (Codec.Session.all, Header);
      end if;
      if not Giflib.Results.Succeeded (Step) then
         Failed (Codec, Env, Status);
         End_Session (Codec);
         return;
      end if;
      if Natural (Header.Width) /= Codec.Width or else Natural (Header.Height) /= Codec.Height then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "GIF logical screen differs from the track");
         End_Session (Codec);
         Status := Malformed;
         return;
      end if;
      Codec.Fresh := True;
      Status := Ok;
   end Start_Session;

   overriding procedure Configure
     (Codec  : in out GIF_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      P : Videolib.Tracks.Byte_Vectors.Vector renames Track.Codec_Private;
   begin
      Close (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      if Natural (P.Length) < 13
        or else Character'Val (P.Element (0)) /= 'G' or else Character'Val (P.Element (1)) /= 'I'
        or else Character'Val (P.Element (2)) /= 'F'
      then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "GIF private data lacks the header");
         Status := Malformed;
         return;
      end if;
      Codec.Width := Natural (P.Element (6)) + 256 * Natural (P.Element (7));
      Codec.Height := Natural (P.Element (8)) + 256 * Natural (P.Element (9));
      if Codec.Width = 0 or else Codec.Height = 0 then
         Add (Env.Diagnostics, Codec_Bad_Configuration, Detail => "GIF logical screen of zero size");
         Status := Malformed;
         return;
      elsif Codec.Width > Env.Bounds.Max_Side or else Codec.Height > Env.Bounds.Max_Side
        or else Positive_64 (Codec.Width) * Positive_64 (Codec.Height) > Env.Bounds.Max_Frame_Pixels
      then
         Add (Env.Diagnostics, Generic_Limit, Detail => "GIF logical screen beyond the limits");
         Status := Over_Limit;
         return;
      end if;
      Codec.Prefix := P;

      --  giflib's working storage and the output canvas, reserved for the decoder's life.
      Codec.Reserved := Pixels (Codec) * Work_Per_Pixel + Fixed_Work + Pixels (Codec) * 4;
      Memory_Budget.Reserve (Codec.Account, Codec.Reserved, Status);
      if Status /= Ok then
         Codec.Reserved := 0;
         Add (Env.Diagnostics, Memory_Limit, Detail => "GIF decoder working storage");
         return;
      end if;
      Codec.Canvas := new Giflib.Streams.Byte_Array (1 .. Natural (Pixels (Codec) * 4));
      Codec.Feed := new Feed_Source;
      Start_Session (Codec, Env, Status);
      if Status /= Ok then
         Close (Codec);
      end if;
   exception
      when Storage_Error =>
         Close (Codec);
         Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "GIF decoder allocation failed");
         Status := Out_Of_Memory;
   end Configure;

   overriding procedure Decode
     (Codec  : in out GIF_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      P_Info      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Step        : Giflib.Results.Result;
      Event       : Giflib.Decoding.Decode_Event;
   begin
      if Codec.Canvas = null then
         Status := Invalid_State;
         return;
      end if;
      if Codec.Session = null then
         Start_Session (Codec, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Codec.Fresh and then not P_Info.Keyframe then
         Add (Env.Diagnostics, Codec_Missing_Reference,
              Detail => "a GIF frame that is not a sync point needs the frames before it");
         Status := Malformed;
         return;
      end if;
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      Status := Ok;
      Work_Budget.Charge (Env.Work, Natural_64 (Last - First + 1) + Natural_64 (Pixels (Codec)), Status);
      if Status /= Ok then
         return;
      end if;
      Supply (Codec.Feed.all, Codec.Account, Payload.Data (First .. Last), Status);
      if Status /= Ok then
         Add (Env.Diagnostics, Memory_Limit, Detail => "GIF decoder input");
         return;
      end if;

      --  Extensions, then the image.
      loop
         Work_Budget.Check (Env.Work, Status);
         if Status /= Ok then
            End_Session (Codec);
            return;
         end if;
         if Unread (Codec.Feed.all) = 0 then
            Add (Env.Diagnostics, Gif_Bad_Block, Detail => "packet without an image");
            End_Session (Codec);
            Status := Malformed;
            return;
         end if;
         declare
            Before : constant Giflib.Source_Offset := Codec.Feed.Consumed;
         begin
            Step := Giflib.Decoding.Next_Event (Codec.Session.all, Event);
            if not Giflib.Results.Succeeded (Step) then
               Failed (Codec, Env, Status);
               End_Session (Codec);
               return;
            elsif Event.Kind = Giflib.Decoding.End_Event then
               Add (Env.Diagnostics, Gif_Bad_Block, Detail => "trailer inside a packet");
               End_Session (Codec);
               Status := Malformed;
               return;
            elsif Codec.Feed.Consumed = Before then
               --  Every event consumes input; anything else would loop.
               raise Program_Error with "giflib event without progress";
            end if;
         end;
         Work_Budget.Charge (Env.Work, 1, Status);
         if Status /= Ok then
            End_Session (Codec);
            return;
         end if;
         exit when Event.Kind = Giflib.Decoding.Image_Event;
      end loop;

      declare
         Frame : Giflib.Decoding.Frame_Info;
      begin
         Step := Giflib.Decoding.Decode_Composited_Frame (Codec.Session.all, Codec.Canvas.all, Frame);
         if not Giflib.Results.Succeeded (Step) then
            Failed (Codec, Env, Status);
            End_Session (Codec);
            return;
         end if;
      end;
      if Unread (Codec.Feed.all) /= 0 then
         Add (Env.Diagnostics, Gif_Bad_Block, Detail => "bytes after the image in a packet");
         End_Session (Codec);
         Status := Malformed;
         return;
      end if;
      Codec.Fresh := False;

      --  The canvas into a frame with aligned rows.
      declare
         Layout  : Frame_Layout;
         Storage : Buffers.Shared_Buffer;
         Info    : Videolib.Frames.Frame_Info;
         Row     : constant Natural := Codec.Width * 4;
      begin
         Compute_Layout (RGBA_32, Codec.Width, Codec.Height, 8, Output_Alignment, Layout, Status);
         if Status /= Ok then
            return;
         end if;
         Buffers.Allocate (Storage, Env.Account, Layout.Total_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Target : Byte_Array renames Storage.Data.all;
            PL     : constant Plane_Layout := Layout.Planes (1);
         begin
            for Y in 0 .. Codec.Height - 1 loop
               declare
                  To   : constant Byte_Offset := 1 + Byte_Offset (PL.Offset + Byte_Count (Y) * PL.Stride);
                  From : constant Positive := 1 + Y * Row;
               begin
                  for X in 0 .. Row - 1 loop
                     Target (To + Byte_Offset (X)) := Byte (Codec.Canvas (From + X));
                  end loop;
               end;
            end loop;
         end;
         Info.Layout := Layout;
         Info.Visible_Width := Codec.Width;
         Info.Visible_Height := Codec.Height;
         Info.Aspect_Known := Codec.Track.Video.Aspect_Known;
         Info.Sample_Aspect := Codec.Track.Video.Sample_Aspect;
         Info.Display := Codec.Track.Video.Display;
         Info.Colour := Codec.Track.Video.Colour;
         Info.PTS := (if P_Info.PTS.Known then P_Info.PTS else P_Info.DTS);
         Info.Duration := P_Info.Duration;
         Info.Time_Base := P_Info.Time_Base;
         Info.Keyframe := P_Info.Keyframe;
         Sink.Emit (Frame_Bridge.Make (Info, Storage));
         Status := Ok;
      end;
   exception
      when Storage_Error =>
         End_Session (Codec);
         Add (Env.Diagnostics, Out_Of_Memory_Condition, Detail => "GIF decoding allocation failed");
         Status := Out_Of_Memory;
   end Decode;

   overriding procedure Flush
     (Codec  : in out GIF_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out GIF_Decoder; Env : in out Environment) is
   begin
      --  A new session starts at the next packet, with a fresh canvas.
      End_Session (Codec);
   end Reset;

   overriding procedure Close (Codec : in out GIF_Decoder) is
   begin
      End_Session (Codec);
      if Codec.Feed /= null then
         Free (Codec.Feed);
      end if;
      Free (Codec.Canvas);
      if Codec.Reserved > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Reserved);
         Codec.Reserved := 0;
      end if;
   end Close;

end Videolib.Internal.Codecs.GIF;

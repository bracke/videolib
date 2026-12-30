with Ada.Characters.Handling;
with Ada.Streams;
with Ada.Strings.Unbounded;
with Interfaces;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Internal.Buffers;
with Videolib.Internal.Codecs.Theora_Headers;
with Videolib.Internal.Codecs.Theora_Pictures;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Row_Copies;

package body Videolib.Internal.Codecs.VP6 is

   use Theora_Headers;
   use Videolib.Diagnostics;
   use type Ada.Streams.Stream_Element_Offset;

   procedure Copy_Row is new
     Videolib.Internal.Row_Copies (Natural, Interfaces.Unsigned_8, Theora_Pictures.Pixel_Array);

   procedure Release_Storage (Codec : in out VP6_Decoder) is
   begin
      VP6_Streams.Release (Codec.Colours, Codec.Account);
      VP6_Streams.Release (Codec.Alpha, Codec.Account);
   end Release_Storage;

   overriding procedure Configure
     (Codec  : in out VP6_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Tag : constant String :=
        Ada.Characters.Handling.To_Upper (Ada.Strings.Unbounded.To_String (Track.Codec_Tag));
   begin
      if Track.Codec /= Videolib.VP6 then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Has_Alpha := Tag = "VP6A";
      Codec.Turned := Tag not in "VP6A" | "VP6F";
      Codec.Colours := (others => <>);
      Codec.Alpha := (Luma_Only => True, others => <>);
      Status := Ok;
   end Configure;

   ---------------------------------------------------------------------------------------------------------------

   function Colour_Of return Videolib.Colour.Colour_Description is
      use Videolib.Colour;
      Result : Colour_Description;
   begin
      Result.Matrix := BT601_Matrix;
      Result.Matrix_Source := From_Codec;
      Result.Sample_Range := Limited_Range;
      Result.Range_Source := From_Codec;
      return Result;
   end Colour_Of;

   --  Show the last picture.
   procedure Show
     (Codec  : in out VP6_Decoder;
      Env    : in out Environment;
      Key    : Boolean;
      Packet : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      S       : VP6_Streams.Stream renames Codec.Colours;
      V       : Videolib.Tracks.Video_Description renames Codec.Track.Video;
      Width   : Positive := 16 * S.Columns;
      Height  : Positive := 16 * S.Rows;
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Info    : Videolib.Frames.Frame_Info;
   begin
      if Natural (Codec.Track.Codec_Private.Length) = 1 then
         declare
            Cut : constant Natural := Natural (Codec.Track.Codec_Private.First_Element);
         begin
            Width := Width - Cut / 16;
            Height := Height - Cut mod 16;
         end;
      elsif V.Coded_Width in Width - 15 .. Width and then V.Coded_Height in Height - 15 .. Height then
         Width := V.Coded_Width;
         Height := V.Coded_Height;
      end if;
      Compute_Layout ((if Codec.Has_Alpha then YUVA420_8 else YUV420_8), Width, Height, 8, 16, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      for P in 0 .. (if Codec.Has_Alpha then 3 else 2) loop
         declare
            O     : constant Plane_Layout := Output.Planes (Videolib.Pixel_Formats.Plane_Number (P + 1));
            Small : constant Boolean := P in 1 .. 2;
            Wide  : constant Positive := (if Small then 8 else 16) * S.Columns;
            Last  : constant Natural := (if Small then 8 else 16) * S.Rows - 1;
            Plane : constant Theora_Pictures.Pixel_Access :=
              (if P = 3 then Codec.Alpha.Pool (Codec.Alpha.Previous_Slot) (0) else S.Pool (S.Previous_Slot) (P));
         begin
            for Row in 0 .. O.Height - 1 loop
               declare
                  To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                  From : constant Natural := (if Codec.Turned then Last - Row else Row) * Wide;
               begin
                  Copy_Row (Plane (From .. From + O.Width - 1), Storage.Data (To .. To + Byte_Offset (O.Width) - 1));
               end;
            end loop;
         end;
      end loop;
      Info.Layout := Output;
      Info.Visible_Width := Width;
      Info.Visible_Height := Height;
      Info.Aspect_Known := V.Aspect_Known;
      Info.Sample_Aspect := V.Sample_Aspect;
      Info.Display := V.Display;
      Info.Colour := Videolib.Colour.Merge (Colour_Of, V.Colour, Env.Diagnostics);
      Info.PTS := (if Packet.PTS.Known then Packet.PTS else Packet.DTS);
      Info.Duration := Packet.Duration;
      Info.Time_Base := Packet.Time_Base;
      Info.Keyframe := Key;
      Sink.Emit (Frame_Bridge.Make (Info, Storage));
   end Show;

   overriding procedure Decode
     (Codec  : in out VP6_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Packet      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;

      procedure Fail (Code : Diagnostic_Code; Text : String; Result : Status_Code) is
      begin
         Codec.Colours.Has_Reference := False;
         Codec.Alpha.Has_Reference := False;
         Add (Env.Diagnostics, Code, Detail => "VP6: " & Text);
         Status := Result;
      end Fail;

      --  Decode a stream's part of the packet. Status tells whether to go on.
      procedure Read_Part (Stream : in out VP6_Streams.Stream; From, To : Byte_Offset) is
         Resized : Boolean;
         Result  : Fault;
         Valid   : Boolean;
      begin
         Status := Ok;
         VP6_Streams.Read_Header (Stream, Payload.Data, From, To, Resized, Result);
         case Result is
            when None =>
               null;
            when Damaged =>
               Fail (Codec_Bad_Bitstream, "damaged picture header", Malformed);
               return;
            when Unsupported =>
               Fail (Codec_Unsupported_Tool, "unknown version", Unsupported_Feature);
               return;
         end case;
         if not Stream.Header.Key and then not Stream.Has_Reference then
            Fail (Codec_Missing_Reference, "a predicted picture needs a preceding key picture", Malformed);
            return;
         elsif 16 * Stream.Columns > Env.Bounds.Max_Side or else 16 * Stream.Rows > Env.Bounds.Max_Side
           or else 256 * Positive_64 (Stream.Columns) * Positive_64 (Stream.Rows) > Env.Bounds.Max_Frame_Pixels
         then
            VP6_Streams.Release (Stream, Codec.Account);
            Fail (Codec_Bad_Bitstream, "picture larger than the limits allow", Over_Limit);
            return;
         end if;
         if Resized then
            VP6_Streams.Allocate (Stream, Codec.Account, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Work_Budget.Charge
           (Env.Work, Natural_64 (Stream.Columns * Stream.Rows) * (if Stream.Luma_Only then 256 else 384), Status);
         if Status /= Ok then
            Stream.Has_Reference := False;
            return;
         end if;
         VP6_Streams.Read_Picture (Stream, Valid);
         if not Valid then
            Fail (Codec_Bad_Bitstream, "damaged picture", Malformed);
         end if;
      end Read_Part;

      function Byte_At (Offset : Byte_Offset) return Byte_Offset is (Byte_Offset (Payload.Data (First + Offset)));
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last < First then
         if Codec.Colours.Has_Reference and then (Codec.Alpha.Has_Reference or else not Codec.Has_Alpha) then
            Show (Codec, Env, False, Packet, Sink, Status);
         else
            Fail (Codec_Missing_Reference, "an empty packet needs a preceding key picture", Malformed);
         end if;
         return;
      end if;
      if Codec.Has_Alpha then
         if Last - First < 3 or else 65_536 * Byte_At (0) + 256 * Byte_At (1) + Byte_At (2) > Last - First - 2 then
            Fail (Codec_Bad_Bitstream, "damaged length of the picture without alpha", Malformed);
            return;
         end if;
         declare
            Alpha : constant Byte_Offset := First + 3 + 65_536 * Byte_At (0) + 256 * Byte_At (1) + Byte_At (2);
         begin
            Read_Part (Codec.Colours, First + 3, Alpha - 1);
            if Status = Ok then
               Read_Part (Codec.Alpha, Alpha, Last);
            end if;
         end;
         if Status = Ok and then (Codec.Alpha.Columns /= Codec.Colours.Columns
                                  or else Codec.Alpha.Rows /= Codec.Colours.Rows)
         then
            Fail (Codec_Bad_Bitstream, "the alpha picture has another size", Malformed);
         end if;
      else
         Read_Part (Codec.Colours, First, Last);
      end if;
      if Status = Ok then
         Show (Codec, Env, Codec.Colours.Header.Key, Packet, Sink, Status);
      end if;
   end Decode;

   overriding procedure Flush
     (Codec  : in out VP6_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Codec, Env, Sink);
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out VP6_Decoder; Env : in out Environment) is
      pragma Unreferenced (Env);
   begin
      Codec.Colours.Has_Reference := False;
      Codec.Alpha.Has_Reference := False;
   end Reset;

   overriding procedure Close (Codec : in out VP6_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.VP6;

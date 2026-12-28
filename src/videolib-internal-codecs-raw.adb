with Videolib.Frames;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;

package body Videolib.Internal.Codecs.Raw is

   use type Ada.Streams.Stream_Element_Offset;
   use Videolib.Pixel_Formats;

   --  Row alignment of decoded frames.
   Output_Alignment : constant := 16;

   procedure Source_Layout
     (Format    : Videolib.Pixel_Formats.Pixel_Format;
      Width     : Natural;
      Height    : Natural;
      Depth     : Positive;
      Alignment : Positive;
      Layout    : out Videolib.Pixel_Formats.Frame_Layout;
      Status    : out Status_Code) is
   begin
      Compute_Layout (Format, Width, Height, Depth, Alignment, Layout, Status);
   end Source_Layout;

   overriding procedure Configure
     (Codec  : in out Raw_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      V : Videolib.Tracks.Video_Description renames Track.Video;
   begin
      if not V.Size_Known or else not V.Format_Known then
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Raw_Unsupported_Layout,
                                   Detail => "raw track without a known size and format");
         Status := Malformed;
         return;
      elsif V.Coded_Width = 0 or else V.Coded_Height = 0 then
         Status := Malformed;
         return;
      elsif V.Coded_Width > Env.Bounds.Max_Side or else V.Coded_Height > Env.Bounds.Max_Side
        or else Positive_64 (V.Coded_Width) * Positive_64 (V.Coded_Height) > Env.Bounds.Max_Frame_Pixels
      then
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Generic_Limit,
                                   Detail => "raw frame larger than the limits");
         Status := Over_Limit;
         return;
      end if;
      Codec.Width := V.Coded_Width;
      Codec.Height := V.Coded_Height;
      Codec.Format := V.Native_Format;
      Codec.Depth := (if Is_Deep (V.Native_Format) then V.Bit_Depth else 8);
      Codec.Alignment := V.Raw_Row_Alignment;
      Codec.Bottom_Up := V.Raw_Bottom_Up;
      Codec.Swap_Chroma := V.Raw_Swap_Chroma and then Plane_Count (V.Native_Format) = 3
        and then Is_YCbCr (V.Native_Format);
      Codec.Track := Track;
      Source_Layout (Codec.Format, Codec.Width, Codec.Height, Codec.Depth, Codec.Alignment, Codec.Source, Status);
      if Status /= Ok then
         Videolib.Diagnostics.Add (Env.Diagnostics, Videolib.Diagnostics.Raw_Unsupported_Layout,
                                   Detail => "raw layout cannot be represented");
         Status := (if Status = Over_Limit then Over_Limit else Malformed);
      end if;
   end Configure;

   overriding procedure Decode
     (Codec  : in out Raw_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Output      : Frame_Layout;
      Storage     : Buffers.Shared_Buffer;
      P_Info      : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Last - First + 1 /= Byte_Offset (Codec.Source.Total_Bytes) then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Raw_Size_Mismatch,
            Detail => "raw picture of" & Byte_Offset'Image (Last - First + 1) & " bytes, expected"
                      & Byte_Count'Image (Codec.Source.Total_Bytes));
         Status := Malformed;
         return;
      end if;
      Status := Ok;
      Work_Budget.Charge (Env.Work, Natural_64 (Codec.Source.Total_Bytes), Status);
      if Status /= Ok then
         return;
      end if;
      Compute_Layout (Codec.Format, Codec.Width, Codec.Height, Codec.Depth, Output_Alignment, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      declare
         Source : Byte_Array renames Payload.Data (First .. Last);
         Target : Byte_Array renames Storage.Data.all;
      begin
         for P in 1 .. Plane_Count (Codec.Format) loop
            declare
               From_Plane : constant Plane_Number :=
                 (if Codec.Swap_Chroma and then P = 2 then 3
                  elsif Codec.Swap_Chroma and then P = 3 then 2 else P);
               S : constant Plane_Layout := Codec.Source.Planes (From_Plane);
               O : constant Plane_Layout := Output.Planes (P);
               Row_Size : constant Byte_Offset := Byte_Offset (O.Row_Bytes);
            begin
               for Row in 0 .. O.Height - 1 loop
                  declare
                     Source_Row : constant Natural := (if Codec.Bottom_Up then O.Height - 1 - Row else Row);
                     From : constant Byte_Offset :=
                       Source'First + Byte_Offset (S.Offset + Byte_Count (Source_Row) * S.Stride);
                     To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                  begin
                     Target (To .. To + Row_Size - 1) := Source (From .. From + Row_Size - 1);
                  end;
               end loop;
            end;
         end loop;
      end;
      declare
         Info : Videolib.Frames.Frame_Info;
         V    : Videolib.Tracks.Video_Description renames Codec.Track.Video;
      begin
         Info.Layout := Output;
         Info.Visible_Width := Codec.Width;
         Info.Visible_Height := Codec.Height;
         Info.Aspect_Known := V.Aspect_Known;
         Info.Sample_Aspect := V.Sample_Aspect;
         Info.Display := V.Display;
         Info.Interlaced := Videolib.Tracks."=" (V.Scan, Videolib.Tracks.Interlaced);
         Info.Top_First := V.Top_First;
         Info.Colour := V.Colour;
         Info.PTS := (if P_Info.PTS.Known then P_Info.PTS else P_Info.DTS);
         Info.Duration := P_Info.Duration;
         Info.Time_Base := P_Info.Time_Base;
         Info.Keyframe := True;
         Sink.Emit (Frame_Bridge.Make (Info, Storage));
      end;
   end Decode;

   overriding procedure Flush
     (Codec  : in out Raw_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
   end Flush;

   overriding procedure Reset (Codec : in out Raw_Decoder; Env : in out Environment) is
   begin
      null;
   end Reset;

   overriding procedure Close (Codec : in out Raw_Decoder) is
   begin
      null;
   end Close;

end Videolib.Internal.Codecs.Raw;

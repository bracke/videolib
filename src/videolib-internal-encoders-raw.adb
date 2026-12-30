with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Picture_Samples;
with Videolib.Internal.Work_Budget;
with Videolib.Pixel_Formats;

package body Videolib.Internal.Encoders.Raw is

   use Videolib.Pixel_Formats;
   use type Byte_Offset;

   overriding procedure Configure
     (Coder  : in out Raw_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      pragma Unreferenced (Want, Env);
      Trial  : Frame_Layout;
      Format : constant Pixel_Format :=
        (if Like.Layout.Format = GBR_8 then BGR_24
         elsif Like.Layout.Format = YUV422_8 and then Like.Visible_Width mod 2 = 0 then YUYV_422
         else Like.Layout.Format);
   begin
      Coder.Interleave := Format /= Like.Layout.Format;
      Coder.Number := 0;
      Track.Codec := Videolib.Raw_Video;
      Track.Video.Format_Known := True;
      Track.Video.Native_Format := Format;
      Track.Video.Bit_Depth := Like.Layout.Bit_Depth;
      Track.Video.Raw_Row_Alignment := 1;
      Track.Video.Alpha := Has_Alpha (Like.Layout.Format);
      Compute_Layout (Format, Like.Visible_Width, Like.Visible_Height, Like.Layout.Bit_Depth, 1, Trial,
                      Status);
   end Configure;

   --  Add the picture with the samples of its three planes side by side.
   procedure Add_Interleaved
     (Packet : in out Byte_Lists.Byte_List; Info : Videolib.Frames.Frame_Info; Storage : Buffers.Shared_Buffer)
   is
      package Samples renames Videolib.Internal.Picture_Samples;
      S     : constant Samples.Shape := Samples.Shape_Of (Info.Layout.Format);
      Width : constant Positive := Info.Visible_Width;
      RGB   : constant Boolean := Info.Layout.Format = GBR_8;
      Row   : Byte_Array (0 .. Byte_Offset (if RGB then 3 * Width else 2 * Width) - 1);
      First : Samples.Sample_Row (0 .. Width - 1);
      Other : Samples.Sample_Row (0 .. Samples.Columns (Info, S, 2) - 1);
      Third : Samples.Sample_Row (0 .. Samples.Columns (Info, S, 3) - 1);
   begin
      for Y in 0 .. Info.Visible_Height - 1 loop
         Samples.Read_Row (Storage, Info, S, 1, Y, 0, First);
         Samples.Read_Row (Storage, Info, S, 2, Y, 0, Other);
         Samples.Read_Row (Storage, Info, S, 3, Y, 0, Third);
         for X in 0 .. Width - 1 loop
            if RGB then
               Row (3 * Byte_Offset (X)) := Byte (Other (X));
               Row (3 * Byte_Offset (X) + 1) := Byte (First (X));
               Row (3 * Byte_Offset (X) + 2) := Byte (Third (X));
            else
               Row (2 * Byte_Offset (X)) := Byte (First (X));
               Row (2 * Byte_Offset (X) + 1) := Byte (if X mod 2 = 0 then Other (X / 2) else Third (X / 2));
            end if;
         end loop;
         Packet.Add (Row);
      end loop;
   end Add_Interleaved;

   overriding procedure Encode
     (Coder  : in out Raw_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Info    : constant Videolib.Frames.Frame_Info := Frame.Info;
      Format  : Pixel_Format renames Info.Layout.Format;
      Storage : constant Buffers.Shared_Buffer := Frame_Bridge.Storage (Frame);
      Data    : Byte_Array renames Buffers.Data (Storage).all;
      Packet  : Byte_Lists.Byte_List;
      Shape   : Frame_Layout;
   begin
      Compute_Layout (Format, Info.Visible_Width, Info.Visible_Height, Info.Layout.Bit_Depth, 1, Shape, Status);
      Work_Budget.Charge (Env.Work, Natural_64 (Shape.Total_Bytes), Status);
      if Status /= Ok then
         return;
      end if;
      if Coder.Interleave then
         Add_Interleaved (Packet, Info, Storage);
      else
         for P in 1 .. Plane_Count (Format) loop
            declare
               Source : Plane_Layout renames Info.Layout.Planes (P);
               Target : Plane_Layout renames Shape.Planes (P);
               Fewer  : constant Boolean := Is_Chroma (Format, P);
               Left   : constant Natural := Info.Crop_Left / (if Fewer then 2 ** Chroma_Shift_X (Format) else 1);
               Top    : constant Natural := Info.Crop_Top / (if Fewer then 2 ** Chroma_Shift_Y (Format) else 1);
               Size   : constant Byte_Offset := Byte_Offset (Target.Row_Bytes);
               From   : Byte_Offset :=
                 Data'First + Byte_Offset (Source.Offset + Byte_Count (Top) * Source.Stride
                                           + Byte_Count (Left) * (Target.Row_Bytes / Byte_Count (Target.Width)));
            begin
               for Row in 1 .. Target.Height loop
                  Packet.Add (Data (From .. From + Size - 1));
                  From := From + Byte_Offset (Source.Stride);
               end loop;
            end;
         end loop;
      end if;
      Sink.Emit (Packet, Coder.Number, True);
      Coder.Number := Coder.Number + 1;
   end Encode;

   overriding procedure Flush
     (Coder  : in out Raw_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      pragma Unreferenced (Coder, Env, Sink);
   begin
      Status := Ok;
   end Flush;

end Videolib.Internal.Encoders.Raw;

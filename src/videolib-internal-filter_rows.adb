with Videolib.Internal.Frame_Bridge;
with Videolib.Limits;

package body Videolib.Internal.Filter_Rows is

   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_16;
   use type Sample;
   use type Worker_Pools.Pool_Access;
   use Videolib.Pixel_Formats;

   --  Rows made by one part of a job.
   Band : constant := 16;

   function Open (Item : Videolib.Frames.Frame) return View is
     ((Storage => Frame_Bridge.Storage (Item), Info => Videolib.Frames.Info (Item)));

   function Format (Item : View) return Pixel_Format is
     (case Item.Info.Layout.Format is
         when YUYV_422 | YUV411_8 => YUV422_8,
         when YUV410_8            => YUV420_8,
         when others              => Item.Info.Layout.Format);

   --  How many samples of a row, and of a column, a stored chroma sample stands for in the format read.
   function Repeat_X (Item : View; Plane : Plane_Number) return Positive is
     (if Item.Info.Layout.Format in YUV411_8 | YUV410_8 and then Plane in 2 .. 3 then 2 else 1);
   function Repeat_Y (Item : View; Plane : Plane_Number) return Positive is
     (if Item.Info.Layout.Format = YUV410_8 and then Plane in 2 .. 3 then 2 else 1);

   function Channels (Format : Pixel_Format) return Positive is
     (case Format is
         when RGB_24 | BGR_24 => 3,
         when RGBX_32 | BGRX_32 | RGBA_32 | BGRA_32 | RGBA_64 => 4,
         when YUYV_422 => 2,
         when Planar_Format => 1);

   function Shift_X (Format : Pixel_Format; Plane : Plane_Number) return Natural is
     (if Is_Chroma (Format, Plane) then Chroma_Shift_X (Format) else 0);
   function Shift_Y (Format : Pixel_Format; Plane : Plane_Number) return Natural is
     (if Is_Chroma (Format, Plane) then Chroma_Shift_Y (Format) else 0);

   function Halved (Size : Positive; Shift : Natural) return Positive is ((Size - 1) / 2 ** Shift + 1);

   function Width (Item : View; Plane : Plane_Number) return Positive is
     (Halved (Item.Info.Visible_Width, Shift_X (Format (Item), Plane)));
   function Height (Item : View; Plane : Plane_Number) return Positive is
     (Halved (Item.Info.Visible_Height, Shift_Y (Format (Item), Plane)));

   procedure Load (Item : View; Plane : Plane_Number; Row : Integer; Into : out Sample_Row) is
      Kind   : constant Pixel_Format := Format (Item);
      Packed : constant Boolean := Item.Info.Layout.Format = YUYV_422;
      P      : constant Plane_Layout := Item.Info.Layout.Planes (if Packed then 1 else Plane);
      Inside : constant Natural := Integer'Max (0, Integer'Min (Row, Height (Item, Plane) - 1));
      Y      : constant Natural :=
        (Item.Info.Crop_Top / 2 ** Shift_Y (Kind, Plane) + Inside) / Repeat_Y (Item, Plane);
      X      : constant Natural := Item.Info.Crop_Left / 2 ** Shift_X (Kind, Plane);
      Start  : constant Byte_Offset := 1 + Byte_Offset (P.Offset + Byte_Count (Y) * P.Stride);
      Data   : Byte_Array renames Item.Storage.Data.all;
   begin
      if Packed then
         declare
            Step  : constant Byte_Offset := (if Plane = 1 then 2 else 4);
            First : constant Byte_Offset :=
              Start + Byte_Offset (X) * Step + (case Plane is when 1 => 0, when 2 => 1, when others => 3);
         begin
            for I in Into'Range loop
               Into (I) := Sample (Data (First + Byte_Offset (I - Into'First) * Step));
            end loop;
         end;
      elsif Is_Deep (Kind) then
         declare
            First : constant Byte_Offset := Start + Byte_Offset (X) * Byte_Offset (P.Element_Bytes);
         begin
            for I in Into'Range loop
               Into (I) := Sample (Data (First + 2 * Byte_Offset (I - Into'First)))
                 + 256 * Sample (Data (First + 2 * Byte_Offset (I - Into'First) + 1));
            end loop;
         end;
      else
         declare
            First : constant Byte_Offset := Start + Byte_Offset (X) * Byte_Offset (P.Element_Bytes);
         begin
            if Repeat_X (Item, Plane) = 1 then
               for I in Into'Range loop
                  Into (I) := Sample (Data (First + Byte_Offset (I - Into'First)));
               end loop;
            else
               for I in Into'Range loop
                  Into (I) := Sample (Data (Start + Byte_Offset ((X + I - Into'First) / Repeat_X (Item, Plane))));
               end loop;
            end if;
         end;
      end if;
   end Load;

   function Value (Item : View; Plane : Plane_Number; Row, Column : Integer; Channel : Natural) return Sample is
      Kind   : constant Pixel_Format := Format (Item);
      Packed : constant Boolean := Item.Info.Layout.Format = YUYV_422;
      P      : constant Plane_Layout := Item.Info.Layout.Planes (if Packed then 1 else Plane);
      Y      : constant Natural :=
        (Item.Info.Crop_Top / 2 ** Shift_Y (Kind, Plane)
         + Integer'Max (0, Integer'Min (Row, Height (Item, Plane) - 1))) / Repeat_Y (Item, Plane);
      X      : constant Natural :=
        (Item.Info.Crop_Left / 2 ** Shift_X (Kind, Plane)
         + Integer'Max (0, Integer'Min (Column, Width (Item, Plane) - 1))) / Repeat_X (Item, Plane);
      Start  : constant Byte_Offset := 1 + Byte_Offset (P.Offset + Byte_Count (Y) * P.Stride);
      Data   : Byte_Array renames Item.Storage.Data.all;
   begin
      if Packed then
         return Sample
           (Data (Start + (case Plane is
                              when 1 => 2 * Byte_Offset (X),
                              when 2 => 4 * Byte_Offset (X) + 1,
                              when others => 4 * Byte_Offset (X) + 3)));
      elsif Is_Deep (Kind) then
         declare
            First : constant Byte_Offset :=
              Start + Byte_Offset (X) * Byte_Offset (P.Element_Bytes) + 2 * Byte_Offset (Channel);
         begin
            return Sample (Data (First)) + 256 * Sample (Data (First + 1));
         end;
      else
         return Sample (Data (Start + Byte_Offset (X) * Byte_Offset (P.Element_Bytes) + Byte_Offset (Channel)));
      end if;
   end Value;

   procedure Make_Frame
     (Maker  : Row_Maker'Class;
      Info   : Videolib.Frames.Frame_Info;
      Cost   : Positive;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code)
   is
      Final   : Videolib.Frames.Frame_Info := Info;
      Storage : Buffers.Shared_Buffer;
      Rows    : Natural := 0;
      Samples : Natural_64 := 0;
   begin
      Result := Videolib.Frames.Null_Frame;
      Compute_Layout (Info.Layout.Format, Info.Layout.Width, Info.Layout.Height, Info.Layout.Bit_Depth, 16,
                      Final.Layout, Status);
      if Status /= Ok then
         return;
      end if;
      Final.Crop_Left := 0;
      Final.Crop_Top := 0;
      Final.Visible_Width := Final.Layout.Width;
      Final.Visible_Height := Final.Layout.Height;
      for P in 1 .. Plane_Count (Final.Layout.Format) loop
         Rows := Rows + Final.Layout.Planes (P).Height;
         Samples := Samples + Natural_64 (Final.Layout.Planes (P).Height) * Natural_64 (Final.Layout.Planes (P).Width);
      end loop;
      Work_Budget.Charge (Space.Work, Samples * Natural_64 (Cost), Status);
      if Status /= Ok then
         return;
      end if;
      Work_Budget.Check (Space.Work, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Space.Account, Final.Layout.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      declare
         Data  : Byte_Array renames Storage.Data.all;
         Token : constant Videolib.Limits.Cancellation_Token := Space.Work.Token;
         Top   : constant Sample := 2 ** Final.Layout.Bit_Depth - 1;
         Deep  : constant Boolean := Is_Deep (Final.Layout.Format);

         --  Rows are numbered through all planes.
         procedure Make_Row (Number : Natural) is
            Plane : Plane_Number := 1;
            Row   : Natural := Number;
         begin
            while Row >= Final.Layout.Planes (Plane).Height loop
               Row := Row - Final.Layout.Planes (Plane).Height;
               Plane := Plane + 1;
            end loop;
            declare
               P      : constant Plane_Layout := Final.Layout.Planes (Plane);
               Values : Sample_Row (0 .. P.Width * Channels (Final.Layout.Format) - 1);
               First  : constant Byte_Offset := 1 + Byte_Offset (P.Offset + Byte_Count (Row) * P.Stride);
            begin
               Maker.Make (Plane, Row, Values);
               if Deep then
                  for I in Values'Range loop
                     declare
                        V : constant Interfaces.Unsigned_16 :=
                          Interfaces.Unsigned_16 (Sample'Max (0, Sample'Min (Top, Values (I))));
                     begin
                        Data (First + 2 * Byte_Offset (I)) := Byte (V and 255);
                        Data (First + 2 * Byte_Offset (I) + 1) := Byte (V / 256);
                     end;
                  end loop;
               else
                  for I in Values'Range loop
                     Data (First + Byte_Offset (I)) := Byte (Sample'Max (0, Sample'Min (Top, Values (I))));
                  end loop;
               end if;
            end;
         end Make_Row;

         type Bands is limited new Worker_Pools.Job with null record;
         overriding procedure Run (Item : in out Bands; Part : Natural);
         overriding procedure Run (Item : in out Bands; Part : Natural) is
         begin
            if not Videolib.Limits.Is_Cancelled (Token) then
               for Number in Part * Band .. Natural'Min (Rows, (Part + 1) * Band) - 1 loop
                  Make_Row (Number);
               end loop;
            end if;
         end Run;

         Work  : aliased Bands;
         Parts : constant Positive := (Rows + Band - 1) / Band;
      begin
         if Space.Pool = null then
            for Part in 0 .. Parts - 1 loop
               Work.Run (Part);
            end loop;
         else
            Worker_Pools.Execute (Space.Pool.all, Work, Parts);
         end if;
         if Videolib.Limits.Is_Cancelled (Token) then
            Status := Cancelled;
            return;
         end if;
      end;
      Result := Frame_Bridge.Make (Final, Storage);
   end Make_Frame;

end Videolib.Internal.Filter_Rows;

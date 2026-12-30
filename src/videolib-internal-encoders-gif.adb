with Ada.Unchecked_Deallocation;
with Giflib.Encoding;
with Giflib.Errors;
with Giflib.Limits;
with Giflib.Palettes;
with Giflib.Results;
with Giflib.Streams;
with Interfaces;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Internal.Muxing;
with Videolib.Internal.Work_Budget;
with Videolib.Pixel_Formats;
with Videolib.Rendering;

package body Videolib.Internal.Encoders.GIF is

   use type Byte;
   use type Byte_Array;
   use type Byte_Offset;

   --  Browsers show a picture with a shorter delay for a tenth of a second.
   Shortest : constant := 2;
   Longest  : constant := 65_535;

   --  Pictures with an alpha up to this are transparent.
   Threshold : constant := 127;

   --  What giflib writes before and after the images: header and logical screen, trailer.
   Head_Size : constant := 13;
   Tail_Size : constant := 1;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Canvas_Access);

   type Indices_Access is access Colour_Reduction.Index_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Colour_Reduction.Index_Array, Indices_Access);

   type Pixels_Access is access Giflib.Streams.Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Giflib.Streams.Byte_Array, Pixels_Access);

   type Collector is limited new Giflib.Streams.Destination with record
      Bytes : Byte_Lists.Byte_List;
   end record;

   overriding function Write
     (Object : in out Collector; Buffer : Giflib.Streams.Byte_Array) return Giflib.Streams.Destination_Result;
   overriding function Offset (Object : Collector) return Giflib.Destination_Offset is
     (Giflib.Destination_Offset (Object.Bytes.Length));
   overriding function Flush (Object : in out Collector) return Giflib.Errors.Error is (Giflib.Errors.No_Error_Value);

   overriding function Write
     (Object : in out Collector; Buffer : Giflib.Streams.Byte_Array) return Giflib.Streams.Destination_Result
   is
      Copy : Byte_Array (1 .. Buffer'Length);
      K    : Byte_Offset := 0;
   begin
      for B of Buffer loop
         K := K + 1;
         Copy (K) := Byte (B);
      end loop;
      Object.Bytes.Add (Copy);
      return (Error => Giflib.Errors.No_Error_Value, Count => Buffer'Length);
   end Write;

   procedure Release (Coder : in out GIF_Encoder) is
   begin
      for P of Coder.Pictures loop
         Free (P);
      end loop;
      Colour_Reduction.Free (Coder.Work);
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
   end Release;

   overriding procedure Configure
     (Coder  : in out GIF_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Width, Height : Natural;
      Room          : Byte_Count;
      Header        : Byte_Lists.Byte_List;
   begin
      Release (Coder);
      Coder.Want := Want;
      Coder.Blank := True;
      Coder.Holding := False;
      Coder.Number := 0;
      Coder.Last_Delay := 10;
      Coder.Base := Like.Time_Base;
      Videolib.Rendering.Output_Size (Like, Videolib.Rendering.Default_Options, Width, Height, Status);
      if Status = Ok and then (Width > 65_535 or else Height > 65_535) then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported,
            Detail => "a GIF picture has at most 65535 rows and columns");
         Status := Unsupported_Feature;
      end if;
      if Status /= Ok then
         return;
      end if;
      Coder.Width := Width;
      Coder.Height := Height;
      --  Three pictures, a copy of the part to store, its colours' numbers twice, what comes out, and what is needed
      --  to choose the colours.
      Room := Byte_Count (Width) * Byte_Count (Height) * 20 + Colour_Reduction.Workspace_Bytes + 2 ** 20;
      Memory_Budget.Reserve (Env.Account, Room, Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Account := Env.Account;
      Coder.Reserved := Room;
      for P of Coder.Pictures loop
         P := new Byte_Array'(1 .. 4 * Byte_Offset (Width) * Byte_Offset (Height) => 0);
      end loop;

      Header.Add_Text ("GIF89a");
      Header.Add_LE (Interfaces.Unsigned_64 (Width), 2);
      Header.Add_LE (Interfaces.Unsigned_64 (Height), 2);
      Header.Add ([16#70#, 0, 0]);
      Track.Codec := GIF_Animation;
      Track.Codec_Private.Clear;
      for B of Byte_Array'(Header.Data) loop
         Track.Codec_Private.Append (B);
      end loop;
      Track.Video.Coded_Width := Width;
      Track.Video.Coded_Height := Height;
      Track.Video.Display_Width := Width;
      Track.Video.Display_Height := Height;
      Track.Video.Aspect_Known := False;
      Track.Video.Sample_Aspect := (1, 1);
      Track.Video.Display := Videolib.Frames.Upright;
      Track.Video.Scan := Videolib.Tracks.Progressive;
      Track.Video.Format_Known := True;
      Track.Video.Native_Format := Videolib.Pixel_Formats.RGBA_32;
      Track.Video.Bit_Depth := 8;
      Track.Video.Alpha := True;
      Track.Video.Colour := Videolib.Colour.Unspecified;
      Track.Video.Light := (others => <>);
   exception
      when Storage_Error =>
         Release (Coder);
         Status := Out_Of_Memory;
   end Configure;

   --  Whether a pixel, which begins at K, is seen.
   function Seen (P : Canvas_Access; K : Byte_Offset) return Boolean is (P (K + 3) > Threshold);

   --  Whether the same is seen at K.
   function Same (A, B : Canvas_Access; K : Byte_Offset) return Boolean is
     (if Seen (A, K) then Seen (B, K) and then A (K .. K + 2) = B (K .. K + 2) else not Seen (B, K));

   --  Write the picture held, which is shown for Shown hundredths of a second. With Clear the canvas is empty after it.
   procedure Put_Held
     (Coder  : in out GIF_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Shown  : Tick;
      Clear  : Boolean;
      Until_Time : Tick;
      Status : out Status_Code)
   is
      Before : Canvas_Access renames Coder.Pictures (0);
      Now    : Canvas_Access renames Coder.Pictures (1);
      Left   : Natural := 0;
      Top    : Natural := 0;
      Right  : Natural := Coder.Width - 1;
      Bottom : Natural := Coder.Height - 1;

      function Place (X, Y : Natural) return Byte_Offset is
        (1 + 4 * (Byte_Offset (Y) * Byte_Offset (Coder.Width) + Byte_Offset (X)));

      function Row_Changed (Y : Natural) return Boolean is
        (for some X in 0 .. Coder.Width - 1 => not Same (Before, Now, Place (X, Y)));
      function Column_Changed (X : Natural) return Boolean is
        (for some Y in Top .. Bottom => not Same (Before, Now, Place (X, Y)));

      Source  : Canvas_Access;
      Indices : Indices_Access;
      Pixels  : Pixels_Access;
      Into    : aliased Collector;
      Good    : Boolean;
      Failure : Giflib.Results.Result;
   begin
      Status := Ok;
      if not Coder.Blank and then not Clear then
         --  The rectangle that differs; pictures that do not differ at all are not held.
         while Top < Bottom and then not Row_Changed (Top) loop
            Top := Top + 1;
         end loop;
         while Bottom > Top and then not Row_Changed (Bottom) loop
            Bottom := Bottom - 1;
         end loop;
         while Left < Right and then not Column_Changed (Left) loop
            Left := Left + 1;
         end loop;
         while Right > Left and then not Column_Changed (Right) loop
            Right := Right - 1;
         end loop;
      end if;
      declare
         Wide : constant Positive := Right - Left + 1;
         High : constant Positive := Bottom - Top + 1;
         --  Best leaves out what does not change within the rectangle too.
         Thin : constant Boolean := Coder.Want.Effort_Level = Best and then not Coder.Blank and then not Clear;
         K    : Byte_Offset := 1;
         Constraints : constant Giflib.Limits.Limit_Set :=
           (Giflib.Limits.High_Capacity_Limits with delta
              Max_Logical_Width => Giflib.Image_Width'Last, Max_Logical_Height => Giflib.Image_Height'Last);
      begin
         Source := new Byte_Array (1 .. 4 * Byte_Offset (Wide) * Byte_Offset (High));
         for Y in Top .. Bottom loop
            for X in Left .. Right loop
               declare
                  P : constant Byte_Offset := Place (X, Y);
               begin
                  if Seen (Now, P) and then not (Thin and then Same (Before, Now, P)) then
                     Source (K .. K + 3) := [Now (P), Now (P + 1), Now (P + 2), 255];
                  else
                     Source (K .. K + 3) := [others => 0];
                  end if;
                  K := K + 4;
               end;
            end loop;
         end loop;
         declare
            Coding   : Giflib.Encoding.Encoder (Into'Access);
            Chosen   : Colour_Reduction.Palette;
            Colours  : Giflib.Palettes.Palette;
            Count    : Positive;
            Has_Hole : Boolean;

            procedure Try (Result : Giflib.Results.Result) is
            begin
               if Good and then not Giflib.Results.Succeeded (Result) then
                  Good := False;
                  Failure := Result;
               end if;
            end Try;
         begin
            Indices := new Colour_Reduction.Index_Array (1 .. Wide * High);
            Colour_Reduction.Reduce
              (Coder.Work, Source.all, Wide,
               (case Coder.Want.Effort_Level is when Fast => 0, when Normal => 2, when Best => 8),
               Coder.Want.Dither, Chosen, Count, Has_Hole, Indices.all);
            Free (Source);
            Pixels := new Giflib.Streams.Byte_Array (Indices'Range);
            for N in Pixels'Range loop
               Pixels (N) := Giflib.Byte (Indices (N));
            end loop;
            Free (Indices);
            Colours.Length := 2;
            while Colours.Length < Count loop
               Colours.Length := 2 * Colours.Length;
            end loop;
            for N in 0 .. Count - 1 loop
               Colours.Colors (Giflib.Palette_Index (N)) :=
                 (Giflib.Byte (Chosen (Byte (N)).Red), Giflib.Byte (Chosen (Byte (N)).Green),
                  Giflib.Byte (Chosen (Byte (N)).Blue));
            end loop;

            Good := True;
            Try (Giflib.Encoding.Initialize
                   (Coding, (Version => Giflib.Encoding.Force_GIF89a, others => <>), Constraints));
            if Good then
               Try (Giflib.Encoding.Define_Screen
                      (Coding, (Width  => Giflib.Image_Width (Coder.Width),
                                Height => Giflib.Image_Height (Coder.Height), others => <>)));
            end if;
            if Good and then Coder.Held = 0 and then Coder.Want.Loops /= 1 then
               --  Viewers count the showings after the first.
               Try (Giflib.Encoding.Set_Loop_Count (Coding, Natural'Max (Coder.Want.Loops, 1) - 1));
            end if;
            if Good then
               Try (Giflib.Encoding.Add_Indexed_Frame
                      (Coding,
                       (Left    => Giflib.Coordinate (Left),
                        Top     => Giflib.Coordinate (Top),
                        Width   => Giflib.Image_Width (Wide),
                        Height  => Giflib.Image_Height (High),
                        Control =>
                          (if Has_Hole
                           then (Has_Transparency  => True,
                                 Disposal          => (if Clear then 2 else 1),
                                 Delay_CS          => Giflib.Delay_Centiseconds (Shown),
                                 Transparent_Index => 0,
                                 others            => <>)
                           else (Has_Transparency  => False,
                                 Disposal          => (if Clear then 2 else 1),
                                 Delay_CS          => Giflib.Delay_Centiseconds (Shown),
                                 others            => <>)),
                        others  => <>),
                       (Selection => Giflib.Encoding.Use_Local_Palette, Value => Colours),
                       Pixels.all));
            end if;
            if Good then
               Try (Giflib.Encoding.Finish (Coding));
            end if;
         end;
      end;
      Free (Pixels);
      if not Good then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Failed,
            Detail => "giflib: " & Failure.First_Error.Code'Image);
         Status := Over_Limit;
         return;
      end if;
      declare
         Whole  : constant Byte_Array := Into.Bytes.Data;
         Packet : Byte_Lists.Byte_List;
      begin
         Packet.Add (Whole (Whole'First + Head_Size .. Whole'Last - Tail_Size));
         Sink.Emit (Packet, Coder.Held, Coder.Blank, Until_Time - Coder.Held_At);
      end;
      Coder.Blank := Clear;
      Coder.Last_Delay := Shown;
   exception
      when others =>
         Free (Source);
         Free (Indices);
         Free (Pixels);
         raise;
   end Put_Held;

   overriding procedure Encode
     (Coder  : in out GIF_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Info   : constant Videolib.Frames.Frame_Info := Frame.Info;
      Report : Videolib.Rendering.Render_Report;
      Oldest : constant Canvas_Access := Coder.Pictures (0);
      Time   : Tick;
      Shown  : Tick;
   begin
      Status := Ok;
      Work_Budget.Charge (Env.Work, 4 * Natural_64 (Coder.Width) * Natural_64 (Coder.Height), Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Ends_Known := Info.Duration.Known;
      Coder.Ends := Info.PTS.Value + (if Info.Duration.Known then Info.Duration.Value else 0);
      if not Coder.Holding then
         Coder.Start := Info.PTS.Value;
      end if;
      Time := Muxing.Convert (Info.PTS.Value - Coder.Start, Coder.Base, (1, 100));
      Shown := Time - Coder.Held_CS;
      if Coder.Holding and then Shown < Shortest then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Left_Out, Videolib.Diagnostics.Warning,
            "GIF shows a picture for at least two hundredths of a second");
         Coder.Number := Coder.Number + 1;
         return;
      end if;

      Videolib.Rendering.Render_To
        (Frame, Coder.Pictures (2).all, 4 * Byte_Count (Coder.Width), Report, Status, Bounds => Env.Bounds);
      if Status /= Ok then
         for K in 1 .. Report.Diagnostics.Count loop
            Videolib.Diagnostics.Add (Env.Diagnostics, Report.Diagnostics.Items (K));
         end loop;
         return;
      end if;

      if Coder.Holding then
         declare
            Old, New_One : Canvas_Access;
            Differs      : Boolean := False;
            Vanishes     : Boolean := False;   --  something becomes transparent
            K            : Byte_Offset := 1;
         begin
            Old := Coder.Pictures (1);
            New_One := Coder.Pictures (2);
            while K < Old'Last loop
               Differs := Differs or else not Same (Old, New_One, K);
               Vanishes := Vanishes or else (Seen (Old, K) and then not Seen (New_One, K));
               exit when Vanishes;
               K := K + 4;
            end loop;
            if not Differs and then Shown <= Longest / 2 then
               --  The picture held is just shown for longer.
               Coder.Number := Coder.Number + 1;
               return;
            end if;
            Put_Held (Coder, Env, Sink, Tick'Min (Shown, Longest), Vanishes, Info.PTS.Value, Status);
            if Status /= Ok then
               return;
            end if;
         end;
      end if;
      Coder.Pictures := [Coder.Pictures (1), Coder.Pictures (2), Oldest];
      Coder.Holding := True;
      Coder.Held := Coder.Number;
      Coder.Held_At := Info.PTS.Value;
      Coder.Held_CS := Time;
      Coder.Number := Coder.Number + 1;
   end Encode;

   overriding procedure Flush
     (Coder  : in out GIF_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Shown : Tick := Coder.Last_Delay;
   begin
      Status := Ok;
      if Coder.Holding then
         if Coder.Ends_Known then
            Shown := Muxing.Convert (Coder.Ends - Coder.Start, Coder.Base, (1, 100)) - Coder.Held_CS;
         end if;
         Shown := Tick'Max (Shortest, Tick'Min (Shown, Longest));
         Put_Held (Coder, Env, Sink, Shown, False,
                   (if Coder.Ends_Known then Coder.Ends
                    else Coder.Held_At + Muxing.Convert (Shown, (1, 100), Coder.Base)),
                   Status);
         Coder.Holding := False;
      end if;
   end Flush;

   overriding procedure Close (Coder : in out GIF_Encoder) is
   begin
      Release (Coder);
   end Close;

end Videolib.Internal.Encoders.GIF;

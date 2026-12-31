with Ada.Streams;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with System;
with Videolib.Diagnostics;
with Videolib.Layers;
with Videolib.Pixel_Formats;
with Videolib.Internal.Codecs.AVC.Card;
with Videolib.Internal.Codecs.AVC.Resampling;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Codecs.AVC_Samples;
with Videolib.Internal.Codecs.AVC_Tables;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Row_Copies;

package body Videolib.Internal.Codecs.AVC is

   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Unsigned_8, Pixel_Array);

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;
   use type Videolib.Cards.Card_Use;
   use type Videolib.Layers.View_Choice;
   use type Videolib.Packets.Payload_Framing;
   use Videolib.Diagnostics;

   procedure Free is new Ada.Unchecked_Deallocation (Group_Map, Group_Map_Access);
   procedure Free is new Ada.Unchecked_Deallocation (AVC_Decoder, View_Access);
   procedure Free is new Ada.Unchecked_Deallocation (View_Group, Group_Access);

   View_Bytes  : constant Byte_Count := Byte_Count (AVC_Decoder'Max_Size_In_Storage_Elements);
   Group_Bytes : constant Byte_Count :=
     Byte_Count (View_Group'Max_Size_In_Storage_Elements) + Byte_Count (SPS_Table'Max_Size_In_Storage_Elements);
   procedure Free is new Ada.Unchecked_Deallocation (Layer_Group, Layer_Group_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Layer_Store, Layer_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Layer_Slice, Layer_Slice_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Layer_Macroblocks, Layer_Macroblocks_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Residual_Array, Residual_Access);
   Layering_Bytes : constant Byte_Count :=
     Byte_Count (Layer_Group'Max_Size_In_Storage_Elements) + Byte_Count (SPS_Table'Max_Size_In_Storage_Elements);
   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Deep_Array, Deep_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Motion_Array, Motion_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Macroblock_Array, Macroblock_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Context_Array, Context_Access);
   procedure Free is new Ada.Unchecked_Deallocation (SPS_Table, SPS_Table_Access);
   procedure Free is new Ada.Unchecked_Deallocation (PPS_Table, PPS_Table_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Buffers.Byte_Array_Access);

   Output_Alignment : constant := 16;

   No_Bytes : constant Byte_Array (1 .. 0) := [others => 0];

   --  QPc as a function of qPI (Table 8-15).
   type Quantiser_Map is array (Natural range 0 .. 51) of Natural range 0 .. 39;
   Chroma_Quantiser : constant Quantiser_Map :=
     [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29,
      29, 30, 31, 32, 32, 33, 34, 34, 35, 35, 36, 36, 37, 37, 37, 38, 38, 38, 39, 39, 39, 39];

   --  QPc for qPI, which is negative for some samples of more than 8 bits (8-311).
   function Chroma_QP (Luma_QP, Offset : Integer; Depth : Positive) return Integer is
     (if Luma_QP + Offset < 0 then Integer'Max (-6 * (Depth - 8), Luma_QP + Offset)
      else Chroma_Quantiser (Integer'Min (51, Luma_QP + Offset)));

   function Pixels_Of (P : Plane) return Pixel_Access is (P.Data);
   function Deep_Of (P : Plane) return Deep_Access is (P.Deep);

   --  The planes that are coded apart.
   function Last_Apart (Sequence : Sequence_Parameters) return Plane_Index is
     (if Sequence.Separate_Planes then 2 else 0);


   --  Decode the macroblocks of one slice into the current picture; Next_MB of its grid is where it ends.
   --  Parts are the other partitions of a slice in data partitions.
   generic
      with package Samples is new AVC_Samples (<>);
      type Sample_Access is access all Samples.Sample_Array;
      with function Data_Of (P : Plane) return Sample_Access;
      Work : Slice_Task := Decoding;
   procedure Decode_Slice
     (Codec  : in out AVC_Decoder;
      Source : in out Bit_Source;
      Header : Slice_Header;
      Lists  : Reference_Lists;
      Parts  : in out Partition_Set;
      Result : out Outcome);

   procedure Decode_Slice
     (Codec  : in out AVC_Decoder;
      Source : in out Bit_Source;
      Header : Slice_Header;
      Lists  : Reference_Lists;
      Parts  : in out Partition_Set;
      Result : out Outcome) is separate;

   procedure Decode_Pixel_Slice is new Decode_Slice (AVC_Planes.Pixel_Samples, Pixel_Access, Pixels_Of);
   procedure Decode_Deep_Slice is new Decode_Slice (AVC_Planes.Deep_Samples, Deep_Access, Deep_Of);
   procedure Parse_Layer_Slice is new Decode_Slice (AVC_Planes.Pixel_Samples, Pixel_Access, Pixels_Of, Parsing);
   procedure Rebuild_Slice is new Decode_Slice (AVC_Planes.Pixel_Samples, Pixel_Access, Pixels_Of, Rebuilding);

   --  Filter the edges of macroblocks First .. Last of a row of the current picture (8.7), or of its plane Colour
   --  when the planes are coded apart. Those before First
   --  must be done, and in the row above those up to Last + 1.
   generic
      with package Samples is new AVC_Samples (<>);
      type Sample_Access is access all Samples.Sample_Array;
      with function Data_Of (P : Plane) return Sample_Access;
   procedure Deblock_Row_Of (Codec : AVC_Decoder; Colour : Plane_Index; Row, First, Last : Natural);

   procedure Deblock_Row_Of
     (Codec : AVC_Decoder; Colour : Plane_Index; Row, First, Last : Natural) is separate;

   procedure Deblock_Pixels is new Deblock_Row_Of (AVC_Planes.Pixel_Samples, Pixel_Access, Pixels_Of);
   procedure Deblock_Deep is new Deblock_Row_Of (AVC_Planes.Deep_Samples, Deep_Access, Deep_Of);

   procedure Deblock_Row (Codec : AVC_Decoder; Colour : Plane_Index; Row, First, Last : Natural) is
   begin
      if Is_Deep (Codec.Active) then
         Deblock_Deep (Codec, Colour, Row, First, Last);
      else
         Deblock_Pixels (Codec, Colour, Row, First, Last);
      end if;
   end Deblock_Row;

   --  Filter the whole picture, or its plane Colour, on the worker tasks when there are any. The rows follow each
   --  other at a distance of one macroblock, which gives the order that clause 8.7 asks for.
   procedure Deblock_Picture (Codec : AVC_Decoder; Colour : Plane_Index) is
      use type Worker_Pools.Pool_Access;
      Width : constant Positive := Codec.Active.Width_MBs;
      --  Rows of macroblocks of the field, or of pairs in an adaptive frame.
      Rows  : constant Positive :=
        Codec.Active.Height_MBs / (if Codec.Header.Field or else Codec.Header.Adaptive then 2 else 1);
      Step  : constant := 8;
   begin
      if (for all MB of Codec.Grids (Colour).Macroblocks.all => MB.Filter = 1) then
         return;
      elsif Codec.Workers = null or else Worker_Pools.Helpers (Codec.Workers.all) = 0 then
         for Row in 0 .. Rows - 1 loop
            Deblock_Row (Codec, Colour, Row, 0, Width - 1);
         end loop;
         return;
      end if;
      declare
         Filtered : Worker_Pools.Progress (Rows - 1);

         type Row_Job is new Worker_Pools.Job with null record;
         overriding procedure Run (Item : in out Row_Job; Part : Natural);

         overriding procedure Run (Item : in out Row_Job; Part : Natural) is
            pragma Unreferenced (Item);
            First : Natural := 0;
            Last  : Natural;
            Above : Natural := 0;
         begin
            while First < Width loop
               Last := Natural'Min (First + Step, Width) - 1;
               if Part > 0 and then Above < Natural'Min (Last + 2, Width) then
                  Worker_Pools.Wait (Filtered, Part - 1, Natural'Min (Last + 2, Width), Above);
               end if;
               Deblock_Row (Codec, Colour, Part, First, Last);
               Worker_Pools.Publish (Filtered, Part, Last + 1);
               First := Last + 1;
            end loop;
         exception
            when others =>
               --  Let the rows that wait for this one end; Execute reports the failure.
               Worker_Pools.Publish (Filtered, Part, Width);
               raise;
         end Run;

         Work : aliased Row_Job;
      begin
         Worker_Pools.Execute (Codec.Workers.all, Work, Rows);
      end;
   end Deblock_Picture;

   ---------------------------------------------------------------------------------------------------------------
   --  Failures.

   procedure Fail
     (Env    : in out Environment;
      Status : out Status_Code;
      Code   : Diagnostic_Code;
      Detail : String;
      Result : Status_Code := Malformed) is
   begin
      Add (Env.Diagnostics, Code, Detail => "AVC: " & Detail);
      Status := Result;
   end Fail;

   procedure Fail (Env : in out Environment; Status : out Status_Code; Result : Outcome) is
   begin
      case Result.Kind is
         when Fine =>
            Status := Ok;
         when Malformed =>
            Fail (Env, Status, Codec_Bad_Bitstream, Text (Result));
         when Unsupported =>
            Fail (Env, Status, Codec_Unsupported_Tool, Text (Result), Unsupported_Feature);
         when Missing_Parameters | Missing_Reference =>
            Fail (Env, Status, Codec_Missing_Reference, Text (Result));
      end case;
   end Fail;

   ---------------------------------------------------------------------------------------------------------------
   --  Storage.

   --  Forget the pictures of the views before; their storage is not that of Codec.
   procedure Detach_Views (Codec : in out AVC_Decoder) is
   begin
      if Codec.Order = 0 then
         return;
      end if;
      for View in Earlier_View loop
         Codec.Pool (Slot_Of (View)) := (others => <>);
      end loop;
   end Detach_Views;

   procedure Free_Picture (Codec : in out AVC_Decoder; Index : Picture_Index) is
      Pic : Picture renames Codec.Pool (Index);
   begin
      for P of Pic.Planes loop
         Free (P.Data);
         Free (P.Deep);
      end loop;
      for M of Pic.Motions loop
         Free (M);
      end loop;
      if Pic.Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Pic.Bytes);
      end if;
      Pic := (others => <>);
   end Free_Picture;

   procedure Release_Grids (Codec : in out AVC_Decoder) is
   begin
      for Grid of Codec.Grids loop
         Free (Grid.Macroblocks);
         Free (Grid.Contexts);
      end loop;
      Free (Codec.Groups);
      if Codec.Grid_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Grid_Bytes);
      end if;
      Codec.Grid_Bytes := 0;
   end Release_Grids;

   --  Decode on the processor from now on.
   procedure Leave_Card (Codec : in out AVC_Decoder; Env : in out Environment) is
   begin
      Card.Close (Codec);
      Env.On_Card := False;
   end Leave_Card;

   --  Forget all pictures and the position in the stream, but not the parameter sets.
   procedure Clear_State (Codec : in out AVC_Decoder) is
   begin
      for Pic of Codec.Pool loop
         Pic.Markings := [others => Unused];
         Pic.Waiting := False;
      end loop;
      Detach_Views (Codec);
      Codec.Current := No_Picture;
      Codec.Pending := No_Picture;
      Codec.Done := No_Picture;
      Codec.Held := False;
      Codec.Slices := 0;
      Codec.Decoded_MBs := 0;
      Codec.Started := False;
      Codec.Open_Start := False;
      Codec.Next_Time := Videolib.Timestamps.Unknown;
      Codec.Dropping := False;
      Codec.Previous_Reference_Num := 0;
      Codec.Previous_Num := 0;
      Codec.Previous_Offset := 0;
      Codec.Previous_MSB := 0;
      Codec.Previous_LSB := 0;
      Codec.Max_Long_Index := -1;
   end Clear_State;

   --  Forget the pictures of all views.
   procedure Clear_Views (Codec : in out AVC_Decoder) is
   begin
      Clear_State (Codec);
      if Codec.Views /= null then
         for D of Codec.Views.Decoders loop
            if D /= null then
               Clear_State (D.all);
            end if;
         end loop;
         for Queue of Codec.Views.Queues loop
            Queue.Clear;
         end loop;
         Codec.Views.Prefixed := False;
      end if;
      if Codec.Layering /= null then
         for D of Codec.Layering.Decoders loop
            if D /= null then
               Clear_State (D.all);
            end if;
         end loop;
         Codec.Layering.Target := -1;
         Codec.Layering.Units.Clear;
         Codec.Layering.Prefixed := False;
         Codec.Layering.Warned := False;
      end if;
   end Clear_Views;

   procedure Forget_Slices (Store : in out Layer_Store) is
   begin
      for S of Store.Slices loop
         Free (S);
      end loop;
      Store.Slices.Clear;
   end Forget_Slices;

   --  Give back what the decoder of a dependency_id keeps of the layers.
   procedure Release_Store (Codec : in out AVC_Decoder) is
   begin
      if Codec.Layer /= null then
         Forget_Slices (Codec.Layer.all);
         Free (Codec.Layer.Macroblocks);
         for P of Codec.Layer.Residuals loop
            Free (P);
         end loop;
         Free (Codec.Layer.Lowest);
         if Codec.Layer.Bytes > 0 then
            Memory_Budget.Release (Codec.Account, Codec.Layer.Bytes);
         end if;
         Free (Codec.Layer);
      end if;
   end Release_Store;

   procedure Release_Storage (Codec : in out AVC_Decoder) is
   begin
      Clear_State (Codec);
      if Codec.Order > 0 then
         --  A view that is not the base view: the rest belongs to the decoder of that.
         Codec.Sequences := null;
         Codec.Picture_Sets := null;
         Codec.Views := null;
      elsif Codec.Layer /= null then
         --  Of one dependency_id.
         Release_Store (Codec);
         Codec.Sequences := null;
         Codec.Picture_Sets := null;
      end if;
      if Codec.Layering /= null then
         for D of Codec.Layering.Decoders loop
            if D /= null then
               Release_Storage (D.all);
               Free (D);
               Memory_Budget.Release (Codec.Account, View_Bytes);
            end if;
         end loop;
         Free (Codec.Layering.Sets);
         Free (Codec.Layering);
         Memory_Budget.Release (Codec.Account, Layering_Bytes);
      end if;
      if Codec.Order = 0 and then Codec.Views /= null then
         Clear_Views (Codec);
         for D of Codec.Views.Decoders loop
            if D /= null then
               Release_Storage (D.all);
               Free (D);
               Memory_Budget.Release (Codec.Account, View_Bytes);
            end if;
         end loop;
         Free (Codec.Views.Sets);
         Free (Codec.Views);
         Memory_Budget.Release (Codec.Account, Group_Bytes);
      end if;
      Card.Close (Codec);
      Codec.Card_Broken := False;
      Codec.Card_Given_Up := False;
      Codec.Recovering := False;
      for Index in Picture_Index loop
         Free_Picture (Codec, Index);
      end loop;
      Release_Grids (Codec);
      Free (Codec.Sequences);
      Free (Codec.Picture_Sets);
      for Map of Codec.Explicit_Maps loop
         Free (Map);
      end loop;
      if Codec.Map_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Map_Bytes);
      end if;
      Codec.Map_Bytes := 0;
      if Codec.Table_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Table_Bytes);
      end if;
      Codec.Table_Bytes := 0;
      for Id in Payload_Id loop
         Free (Codec.RBSP (Id));
         if Codec.RBSP_Bytes (Id) > 0 then
            Memory_Budget.Release (Codec.Account, Codec.RBSP_Bytes (Id));
         end if;
      end loop;
      Codec.RBSP_Bytes := [others => 0];
      Codec.Active := (others => <>);
   end Release_Storage;

   --  Make sure that a picture has storage for the active sequence.
   procedure Prepare_Picture (Codec : in out AVC_Decoder; Index : Picture_Index; Status : out Status_Code) is
      Pic    : Picture renames Codec.Pool (Index);
      MBs    : constant Positive := Codec.Active.Width_MBs * Codec.Active.Height_MBs;
      Stride : constant Positive := Codec.Active.Width_MBs * 16;
      Deep   : constant Boolean := Is_Deep (Codec.Active);
      Full   : constant Boolean := Is_Full (Codec.Active);
      --  Samples of a macroblock in each chroma plane.
      Chroma : constant Natural :=
        (if Full then 256 else (case Codec.Active.Chroma_Format is when 1 => 64, when 2 => 128, when others => 0));
      Bytes  : constant Byte_Count :=
        Byte_Count (MBs) * (Byte_Count (256 + 2 * Chroma) * (if Deep then 2 else 1)
                            + Byte_Count (Motion'Max_Size_In_Storage_Elements)
                              * Byte_Count (Last_Apart (Codec.Active) + 1));
   begin
      Status := Ok;
      if Codec.Card /= null or else Pic.Motions (0) /= null then
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Pic.Bytes := Bytes;
      for P in Plane_Index loop
         declare
            Size : constant Natural := MBs * (if P = 0 then 256 else Chroma);
         begin
            Pic.Planes (P).Stride := (if P = 0 or else Full then Stride else Stride / 2);
            if Size = 0 then
               null;
            elsif Deep then
               --  Filled in place, so that no copy of this size is ever on the stack.
               Pic.Planes (P).Deep := new Deep_Array (0 .. Size - 1);
               for Item of Pic.Planes (P).Deep.all loop
                  Item := 0;
               end loop;
            else
               Pic.Planes (P).Data := new Pixel_Array'(0 .. Size - 1 => 0);
            end if;
         end;
      end loop;
      for P in 0 .. Last_Apart (Codec.Active) loop
         Pic.Motions (P) := new Motion_Array (0 .. MBs - 1);
      end loop;
   exception
      when Storage_Error =>
         Free_Picture (Codec, Index);
         Status := Out_Of_Memory;
   end Prepare_Picture;

   ---------------------------------------------------------------------------------------------------------------
   --  Output (clause C.4).

   --  Whether a packet tells when its picture is decoded and not when it is shown.
   function Only_Decoding (Item : Videolib.Packets.Packet_Info; Box : Container_Kind) return Boolean is
     (Item.DTS.Known
      and then (not Item.PTS.Known or else (Box = FLV and then Item.PTS.Value = Item.DTS.Value)));

   procedure Emit_Picture
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Index  : Picture_Index;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      use Videolib.Pixel_Formats;
      Pic     : Picture renames Codec.Pool (Index);
      SPS     : Sequence_Parameters renames Codec.Active;
      Output  : Frame_Layout;
      Storage : Buffers.Shared_Buffer;
      Visible_Width  : constant Positive := SPS.Width_MBs * 16 - SPS.Crop_Left - SPS.Crop_Right;
      Visible_Height : constant Positive := SPS.Height_MBs * 16 - SPS.Crop_Top - SPS.Crop_Bottom;
      Deep           : constant Boolean := Is_Deep (SPS);
      --  A frame has one depth: the samples of a plane that has fewer bits are shifted up.
      Depth          : constant Positive := Integer'Max (SPS.Bit_Depth, SPS.Chroma_Depth);
      Samples        : System.Address := System.Null_Address;
   begin
      if Codec.Card /= null then
         Card.Fetch (Codec, Index, Samples, Status);
         if Status = Io_Error then
            --  The card failed: the picture is lost.
            Status := Ok;
            return;
         elsif Status /= Ok then
            Fail (Env, Status, Codec_Bad_Bitstream, "the graphics card could not decode a picture");
            return;
         end if;
      end if;
      Compute_Layout
        ((if Is_Full (SPS) then YUV_Format (0, 0, Deep)
          else
            (case SPS.Chroma_Format is
                when 1      => YUV_Format (1, 1, Deep),
                when 2      => YUV_Format (1, 0, Deep),
                when others => (if Deep then Gray_16 else Gray_8))),
         Visible_Width, Visible_Height, Depth, Output_Alignment, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      if Codec.Card /= null then
         Card.Hand_Out (Codec, Index, Samples, Output, Storage);
      end if;
      if Codec.Card = null then
         for P in Plane_Index range 0 .. Plane_Index (Plane_Count (Output.Format) - 1) loop
            declare
               Target : Byte_Array renames Storage.Data.all;
               Source : Plane renames Pic.Planes (P);
               O      : constant Plane_Layout := Output.Planes (Plane_Number (P + 1));
               Scale  : constant Positive := (if P = 0 or else Is_Full (SPS) then 1 else 2);
               Down   : constant Positive := (if P > 0 and then SPS.Chroma_Format = 1 then 2 else 1);
               Up     : constant Natural := Depth - (if P = 0 then SPS.Bit_Depth else SPS.Chroma_Depth);
               Value  : Unsigned_16;
            begin
               for Row in 0 .. O.Height - 1 loop
                  declare
                     To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                     From : constant Natural :=
                       (Row + SPS.Crop_Top / Down) * Source.Stride + SPS.Crop_Left / Scale;
                  begin
                     if not Deep then
                        Copy_Row (Source.Data (From .. From + O.Width - 1),
                                  Target (To .. To + Byte_Offset (O.Width) - 1));
                     else
                        for X in 0 .. O.Width - 1 loop
                           Value := Shift_Left (Source.Deep (From + X), Up);
                           Target (To + 2 * Byte_Offset (X)) := Ada.Streams.Stream_Element (Value and 255);
                           Target (To + 2 * Byte_Offset (X) + 1) :=
                             Ada.Streams.Stream_Element (Shift_Right (Value, 8));
                        end loop;
                     end if;
                  end;
               end loop;
            end;
         end loop;
      end if;
      --  Without presentation times (AVI), or with decoding times in their place (some Flash files), the decoding times
      --  of the waiting pictures are given out in order. Where the times are right, none of these waits with an earlier
      --  one.
      if Only_Decoding (Pic.Info, Env.Container) then
         declare
            First : Picture_Index := Index;
            Own   : constant Videolib.Packets.Packet_Info := Pic.Info;
            Taken : Videolib.Packets.Packet_Info;
         begin
            for I in Picture_Index loop
               if Codec.Pool (I).Waiting and then Only_Decoding (Codec.Pool (I).Info, Env.Container)
                 and then Codec.Pool (I).Info.DTS.Value < Codec.Pool (First).Info.DTS.Value
               then
                  First := I;
               end if;
            end loop;
            Taken := Codec.Pool (First).Info;
            Codec.Pool (First).Info := Own;
            Pic.Info := Taken;
         end;
      end if;
      declare
         use Videolib.Colour;
         Info  : Videolib.Frames.Frame_Info;
         V     : Videolib.Tracks.Video_Description renames Codec.Track.Video;
         Coded : Colour_Description;
      begin
         if SPS.Signal_Known then
            Coded.Sample_Range := (if SPS.Full_Range then Full_Range else Limited_Range);
            Coded.Range_Source := From_Codec;
         end if;
         if SPS.Colour_Known then
            Coded.Matrix := Matrix_From_Code (SPS.Matrix_Coefficients);
            Coded.Primaries := Primaries_From_Code (SPS.Primaries);
            Coded.Transfer := Transfer_From_Code (SPS.Transfer);
         end if;
         if Transfer_From_Code (Pic.Messages.Transfer) /= Unknown_Transfer then
            --  The preferred transfer takes the place of the one in the sequence parameters (D.2.32).
            Coded.Transfer := Transfer_From_Code (Pic.Messages.Transfer);
            Coded.Transfer_Source := From_Codec;
         end if;
         if SPS.Colour_Known then
            if Coded.Matrix /= Unknown_Matrix then
               Coded.Matrix_Source := From_Codec;
            end if;
            if Coded.Primaries /= Unknown_Primaries then
               Coded.Primaries_Source := From_Codec;
            end if;
            if Coded.Transfer /= Unknown_Transfer then
               Coded.Transfer_Source := From_Codec;
            end if;
         end if;
         Info.Layout := Output;
         Info.Visible_Width := Visible_Width;
         Info.Visible_Height := Visible_Height;
         if V.Aspect_Known then
            Info.Aspect_Known := True;
            Info.Sample_Aspect := V.Sample_Aspect;
         elsif SPS.Aspect_Known then
            Info.Aspect_Known := True;
            Info.Sample_Aspect := (Positive_64 (SPS.Aspect_Width), Positive_64 (SPS.Aspect_Height));
         end if;
         Info.Display := V.Display;
         Info.Colour := Merge (Coded, V.Colour, Env.Diagnostics);
         Info.Light := Pic.Messages.Light;
         Info.PTS := (if Pic.Info.PTS.Known then Pic.Info.PTS else Pic.Info.DTS);
         if Info.PTS.Known then
            Codec.Next_Time := Videolib.Timestamps.Unknown;
            if Pic.Info.Duration.Known then
               Codec.Next_Time := Videolib.Timestamps.At_Tick (Info.PTS.Value + Pic.Info.Duration.Value);
            end if;
         elsif Codec.Next_Time.Known then
            --  A packet header told no time for it: it follows the picture before.
            Info.PTS := Codec.Next_Time;
            if Pic.Info.Duration.Known then
               Codec.Next_Time := Videolib.Timestamps.At_Tick (Info.PTS.Value + Pic.Info.Duration.Value);
            end if;
         end if;
         Info.Duration := Pic.Info.Duration;
         Info.Time_Base := Pic.Info.Time_Base;
         Info.Keyframe := Pic.Key;
         Info.Interlaced := Pic.Interlaced;
         Info.Top_First := not (Pic.Present (0) and then Pic.Present (1)) or else Pic.Orders (0) <= Pic.Orders (1);
         if Codec.Views = null then
            Sink.Emit (Frame_Bridge.Make (Info, Storage));
         else
            Info.View := Codec.Order;
            Info.View_Id := Codec.Extension.Id;
            Codec.Views.Queues (Codec.Order).Append ((Pic.Unit, Frame_Bridge.Make (Info, Storage)));
         end if;
      end;
      Status := Ok;
   end Emit_Picture;

   function Waiting_Count (Codec : AVC_Decoder) return Natural is
     ([for Pic of Codec.Pool => (if Pic.Waiting then 1 else 0)]'Reduce ("+", 0));

   function Stored_Count (Codec : AVC_Decoder) return Natural is
     ([for Pic of Codec.Pool => (if Pic.Waiting or else Is_Reference (Pic) then 1 else 0)]'Reduce ("+", 0));

   --  Output the waiting picture that comes first ("bumping", C.4.5.3).
   procedure Output_First
     (Codec : in out AVC_Decoder; Env : in out Environment; Sink : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      First : Picture_Count := No_Picture;
   begin
      Status := Ok;
      for I in Picture_Index loop
         if Codec.Pool (I).Waiting
           and then (First = No_Picture or else Frame_Order (Codec.Pool (I)) < Frame_Order (Codec.Pool (First)))
         then
            First := I;
         end if;
      end loop;
      if First /= No_Picture then
         Emit_Picture (Codec, Env, First, Sink, Status);
         Codec.Pool (First).Waiting := False;
      end if;
   end Output_First;

   procedure Output_All
     (Codec : in out AVC_Decoder; Env : in out Environment; Sink : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      while Status = Ok and then Waiting_Count (Codec) > 0 loop
         Output_First (Codec, Env, Sink, Status);
      end loop;
   end Output_All;

   function Buffer_Size (Codec : AVC_Decoder) return Positive is
     (Integer'Max (1, Integer'Max (Codec.Active.Buffer_Frames, Codec.Active.Max_References)));

   --  Output pictures until the frames kept fit the decoded picture buffer.
   procedure Make_Room
     (Codec : in out AVC_Decoder; Env : in out Environment; Sink : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Delay_Frames : constant Natural :=
        (if Codec.Active.POC_Type = 2 then 0 elsif Codec.Active.Reorder_Known then Codec.Active.Reorder_Frames
         else 16);
   begin
      Status := Ok;
      while Status = Ok and then Waiting_Count (Codec) > 0
        and then (Stored_Count (Codec) > Buffer_Size (Codec) or else Waiting_Count (Codec) > Delay_Frames)
      loop
         Output_First (Codec, Env, Sink, Status);
      end loop;
   end Make_Room;

   ---------------------------------------------------------------------------------------------------------------
   --  Picture order count (8.2.1).

   --  Set Codec.POC_MSB, Frame_Num_Offset, and the order counts of the frame with this header. Of a field only
   --  its own count is meant.
   procedure Count_Order
     (Codec : in out AVC_Decoder; Header : Slice_Header; Top, Bottom : out Integer; Good : out Boolean)
   is
      SPS     : Sequence_Parameters renames Codec.Active;
      Max_Num : constant Positive := 2 ** SPS.Frame_Num_Bits;
      Upper, Lower : Integer_64;
      Limit   : constant := 2 ** 29;
   begin
      if SPS.POC_Type = 0 then
         declare
            Max_LSB : constant Positive := 2 ** SPS.POC_LSB_Bits;
            MSB     : Integer_64;
            Before  : constant Integer := (if Header.IDR then 0 else Codec.Previous_LSB);
         begin
            MSB := (if Header.IDR then 0 else Integer_64 (Codec.Previous_MSB));
            if Header.POC_LSB < Before and then Before - Header.POC_LSB >= Max_LSB / 2 then
               MSB := MSB + Integer_64 (Max_LSB);
            elsif Header.POC_LSB > Before and then Header.POC_LSB - Before > Max_LSB / 2 then
               MSB := MSB - Integer_64 (Max_LSB);
            end if;
            Upper := MSB + Integer_64 (Header.POC_LSB);
            --  A bottom field has the count that a top field would have; Delta_Bottom is then 0.
            Lower := Upper + Integer_64 (Header.Delta_Bottom);
            if abs MSB < Limit then
               Codec.POC_MSB := Integer (MSB);
            end if;
         end;
      else
         declare
            Offset : Integer_64 := 0;
            Number : Integer_64;
         begin
            if not Header.IDR then
               Offset := Integer_64 (Codec.Previous_Offset);
               if Codec.Previous_Num > Header.Frame_Num then
                  Offset := Offset + Integer_64 (Max_Num);
               end if;
            end if;
            if Offset < Limit then
               Codec.Frame_Num_Offset := Integer (Offset);
            end if;
            Number := Offset + Integer_64 (Header.Frame_Num);
            if SPS.POC_Type = 1 then
               if SPS.Cycle_Length = 0 then
                  Number := 0;
               end if;
               if Header.Reference_Idc = 0 and then Number > 0 then
                  Number := Number - 1;
               end if;
               Upper := 0;
               if Number > 0 then
                  declare
                     Cycles : constant Integer_64 := (Number - 1) / Integer_64 (SPS.Cycle_Length);
                     Place  : constant Natural := Natural ((Number - 1) mod Integer_64 (SPS.Cycle_Length));
                     Whole  : Integer_64 := 0;
                  begin
                     for I in 0 .. SPS.Cycle_Length - 1 loop
                        Whole := Whole + Integer_64 (SPS.Offset_For_Ref (I));
                        if I <= Place then
                           Upper := Upper + Integer_64 (SPS.Offset_For_Ref (I));
                        end if;
                     end loop;
                     --  Neither factor exceeds 2 ** 40 and 2 ** 21; larger sums are refused below.
                     if abs Whole > 2 ** 30 then
                        Whole := 2 ** 30;
                     end if;
                     Upper := Upper + Cycles * Whole;
                  end;
               end if;
               if Header.Reference_Idc = 0 then
                  Upper := Upper + Integer_64 (SPS.Offset_Non_Ref);
               end if;
               Upper := Upper + Integer_64 (Header.Delta_POC (0));
               Lower := Upper + Integer_64 (SPS.Offset_Top_To_Bottom) + Integer_64 (Header.Delta_POC (1));
            else
               Upper := 2 * Number - (if Header.Reference_Idc = 0 then 1 else 0);
               if Header.IDR then
                  Upper := 0;
               end if;
               Lower := Upper;
            end if;
         end;
      end if;
      Good := abs Upper < Limit and then abs Lower < Limit;
      Top := (if Good then Integer (Upper) else 0);
      Bottom := (if Good then Integer (Lower) else 0);
   end Count_Order;

   ---------------------------------------------------------------------------------------------------------------
   --  Reference marking (8.2.5).

   procedure Number_Frames (Codec : in out AVC_Decoder; Frame_Num : Natural) is
   begin
      for Pic of Codec.Pool loop
         if Has_Field (Pic, Short_Term) then
            Pic.Frame_Num_Wrap :=
              (if Pic.Frame_Num > Frame_Num then Pic.Frame_Num - 2 ** Codec.Active.Frame_Num_Bits
               else Pic.Frame_Num);
         end if;
      end loop;
   end Number_Frames;

   --  The sliding window (8.2.5.3), which also bounds the references of a stream that marks too many.
   --  Before the reference base picture is marked, the current picture is a reference already: Marked.
   procedure Slide_Window (Codec : in out AVC_Decoder; Marked : Boolean := False) is
      Limit : constant Positive := Integer'Max (1, Codec.Active.Max_References);
      Count : Natural;
      First : Picture_Count;
   begin
      loop
         Count := 0;
         First := No_Picture;
         for I in Picture_Index loop
            if I = Codec.Current then
               Count := Count + Boolean'Pos (Marked);
            elsif Is_Reference (Codec.Pool (I)) then
               Count := Count + 1;
               --  Of a picture and its reference base picture, this goes first (F.8.2.4.2).
               if Has_Field (Codec.Pool (I), Short_Term)
                 and then (First = No_Picture
                           or else Codec.Pool (I).Frame_Num_Wrap < Codec.Pool (First).Frame_Num_Wrap
                           or else (Codec.Pool (I).Frame_Num_Wrap = Codec.Pool (First).Frame_Num_Wrap
                                    and then Codec.Pool (I).Basic))
               then
                  First := I;
               end if;
            end if;
         end loop;
         exit when Count < Limit;
         if First = No_Picture then
            --  Only long-term pictures are left: the highest index goes.
            for I in Picture_Index loop
               if I /= Codec.Current and then Is_Reference (Codec.Pool (I))
                 and then (First = No_Picture or else Codec.Pool (I).Long_Index > Codec.Pool (First).Long_Index)
               then
                  First := I;
               end if;
            end loop;
         end if;
         --  Nothing is left where only the current picture may stay.
         exit when First = No_Picture;
         Codec.Pool (First).Markings := [others => Unused];
      end loop;
   end Slide_Window;

   --  Which of the pictures count where reference base pictures are about: none of them, only these, or these in place
   --  of the pictures that they belong to (F.8.2.2).
   type Sight is (Without_Base, Only_Base, Base_First);

   function Sight_Of (Header : Slice_Header) return Sight is
     (if Header.Layer.Head.Uses_Base then Base_First else Without_Base);

   function Seen (Codec : AVC_Decoder; Index : Picture_Index; Sees : Sight) return Boolean is
     (case Sees is
         when Without_Base => not Codec.Pool (Index).Basic,
         when Only_Base    => Codec.Pool (Index).Basic,
         when Base_First   =>
           Codec.Pool (Index).Basic
           or else not (for some Other of Codec.Pool =>
                          Other.Basic and then Is_Reference (Other)
                          and then Other.Identity = Codec.Pool (Index).Identity));

   --  The reference base picture of a picture, or none.
   function Base_Of (Codec : AVC_Decoder; Index : Picture_Count) return Picture_Count is
   begin
      if Index /= No_Picture then
         for I in Picture_Index loop
            if I /= Index and then Codec.Pool (I).Basic and then Is_Reference (Codec.Pool (I))
              and then Codec.Pool (I).Identity = Codec.Pool (Index).Identity
            then
               return I;
            end if;
         end loop;
      end if;
      return No_Picture;
   end Base_Of;

   --  The reference with this picture number (8.2.4.1), or for Long_Term with this long-term picture number,
   --  as pictures of the kind that Header starts see it: frames, or single fields.
   function Located
     (Codec : AVC_Decoder; Header : Slice_Header; Kind : Reference_Marking; Number : Integer; Sees : Sight)
      return Reference_Picture
   is
      Same   : constant Parity := (if Header.Bottom then 1 else 0);
      Wanted : constant Integer := (if Header.Field then (Number - Number mod 2) / 2 else Number);
      Field  : constant Parity := (if Number mod 2 = 1 then Same else 1 - Same);
   begin
      for I in Picture_Index loop
         declare
            Pic : Picture renames Codec.Pool (I);
         begin
            if Seen (Codec, I, Sees)
              and then (if Header.Field then Pic.Markings (Field) = Kind
                else I /= Codec.Current and then Is_Frame (Pic, Kind))
              and then (if Kind = Short_Term then Pic.Frame_Num_Wrap else Pic.Long_Index) = Wanted
            then
               return (Index => I, Part => (if Header.Field then Part_Of (Field) else Whole));
            end if;
         end;
      end loop;
      return (others => <>);
   end Located;

   --  Mark the current picture, a reference, and the others as its header says. Reset is set by
   --  memory_management_control_operation 5.
   procedure Mark_References (Codec : in out AVC_Decoder; Reset : out Boolean) is
      H   : Slice_Header renames Codec.Header;
      Pic : Picture renames Codec.Pool (Codec.Current);

      procedure Mark (Which : Reference_Picture; Marking : Reference_Marking) is
      begin
         for F in Parity loop
            if Which.Part = Whole or else Which.Part = Part_Of (F) then
               Codec.Pool (Which.Index).Markings (F) := Marking;
            end if;
         end loop;
      end Mark;

      --  Release a long-term frame index, except where the picture Except has it.
      procedure Free_Long_Index (Index : Natural; Except : Picture_Count) is
      begin
         for I in Picture_Index loop
            if Codec.Pool (I).Long_Index = Index
              and then (Except = No_Picture or else Codec.Pool (I).Identity /= Codec.Pool (Except).Identity)
            then
               for M of Codec.Pool (I).Markings loop
                  if M = Long_Term then
                     M := Unused;
                  end if;
               end loop;
            end if;
         end loop;
      end Free_Long_Index;

      --  CurrPicNum.
      Number : constant Natural := (if H.Field then 2 * H.Frame_Num + 1 else H.Frame_Num);
      Which  : Reference_Picture;
      Own    : Reference_Marking := Short_Term;
      Self   : constant Reference_Picture := (Codec.Current, Structure_Of (H));
      --  The reference base picture to be stored.
      Twin   : constant Reference_Picture := (Codec.Twin, Structure_Of (H));
      Again  : Reference_Picture;
   begin
      Reset := False;
      if H.IDR then
         if H.Long_Term then
            Mark (Self, Long_Term);
            Pic.Long_Index := 0;
            Codec.Max_Long_Index := 0;
         else
            Mark (Self, Short_Term);
            Codec.Max_Long_Index := -1;
         end if;
         if Twin.Index /= No_Picture then
            Mark (Twin, (if H.Long_Term then Long_Term else Short_Term));
         end if;
         return;
      end if;
      if H.Layer.Base.Adaptive then
         --  F.8.2.4.3.
         for C of H.Layer.Base.Commands (1 .. H.Layer.Base.Count) loop
            Which :=
              (if C.Operation = 1 then Located (Codec, H, Short_Term, Number - C.Value - 1, Only_Base)
               else Located (Codec, H, Long_Term, C.Value, Only_Base));
            if Which.Index /= No_Picture then
               Mark (Which, Unused);
            end if;
         end loop;
      end if;
      if H.Adaptive_Marking then
         for C of H.Marking (1 .. H.Marking_Count) loop
            case C.Operation is
               when 1 | 3 =>
                  Which := Located (Codec, H, Short_Term, Number - C.Value - 1, Without_Base);
                  if C.Operation = 3 then
                     --  The other field of the same frame may have the index already.
                     Free_Long_Index (C.Long_Idx, Except => (if H.Field then Which.Index else No_Picture));
                  end if;
                  if Which.Index /= No_Picture then
                     if C.Operation = 1 then
                        Mark (Which, Unused);
                     else
                        Again := Located (Codec, H, Short_Term, Number - C.Value - 1, Only_Base);
                        Mark (Which, Long_Term);
                        Codec.Pool (Which.Index).Long_Index := C.Long_Idx;
                        if Again.Index /= No_Picture then
                           Mark (Again, Long_Term);
                           Codec.Pool (Again.Index).Long_Index := C.Long_Idx;
                        end if;
                     end if;
                  end if;
               when 2 =>
                  Which := Located (Codec, H, Long_Term, C.Value, Without_Base);
                  if Which.Index /= No_Picture then
                     Mark (Which, Unused);
                  end if;
               when 4 =>
                  Codec.Max_Long_Index := C.Value - 1;
                  for Other of Codec.Pool loop
                     if Other.Long_Index > Codec.Max_Long_Index then
                        for M of Other.Markings loop
                           if M = Long_Term then
                              M := Unused;
                           end if;
                        end loop;
                     end if;
                  end loop;
               when 5 =>
                  for Other of Codec.Pool loop
                     Other.Markings := [others => Unused];
                  end loop;
                  Codec.Max_Long_Index := -1;
                  Reset := True;
               when 6 =>
                  Free_Long_Index (C.Long_Idx, Except => Codec.Current);
                  Own := Long_Term;
                  Pic.Long_Index := C.Long_Idx;
               when 0 =>
                  null;
            end case;
         end loop;
      end if;
      --  The second field of a reference frame takes no further place.
      if not Is_Reference (Pic) then
         Slide_Window (Codec);
      end if;
      Mark (Self, Own);
      if Twin.Index /= No_Picture then
         if not Is_Reference (Codec.Pool (Twin.Index)) then
            Slide_Window (Codec, Marked => True);
         end if;
         Codec.Pool (Twin.Index).Long_Index := Pic.Long_Index;
         Mark (Twin, Own);
      end if;
   end Mark_References;

   ---------------------------------------------------------------------------------------------------------------
   --  Reference lists (8.2.4).

   procedure Build_Lists
     (Codec : AVC_Decoder; Header : Slice_Header; Lists : out Reference_Lists; Result : out Outcome)
   is
      --  One entry more than the longest list (8-37), and room for both fields of every picture.
      subtype Work_Index is Natural range 0 .. 2 * Max_Pictures;
      type Work_List is array (Work_Index) of Reference_Picture;
      Sees : constant Sight := Sight_Of (Header);

      type Order_Kind is (By_Number, By_Past, By_Future, By_Long_Index);

      Own_POC : constant Integer :=
        (if Header.Field then Codec.Pool (Codec.Current).Orders (if Header.Bottom then 1 else 0)
         else Frame_Order (Codec.Pool (Codec.Current)));

      --  The frames a list is made from, in their order. For a field, the frames with one reference field or
      --  more count, among them the one whose second field is being decoded.
      type Frame_List is array (Positive range 1 .. Max_Pictures) of Picture_Index;

      procedure Append (Frames : in out Frame_List; Count : in out Natural; Order : Order_Kind) is
         Start : constant Natural := Count;
         Kind  : constant Reference_Marking := (if Order = By_Long_Index then Long_Term else Short_Term);

         function Belongs (Pic : Picture) return Boolean is
           ((if Header.Field then Has_Field (Pic, Kind) else Is_Frame (Pic, Kind))
            and then
              (case Order is
                  when By_Number | By_Long_Index => True,
                  when others                    =>
                    not (Pic.Non_Existing and then Codec.Active.POC_Type = 0)
                    and then (if Header.Field then Frame_Order (Pic) <= Own_POC else Frame_Order (Pic) < Own_POC)
                               = (Order = By_Past)));

         function Rank (Pic : Picture) return Integer is
           (case Order is
               when By_Number     => -Pic.Frame_Num_Wrap,
               when By_Past       => -Frame_Order (Pic),
               when By_Future     => Frame_Order (Pic),
               when By_Long_Index => Pic.Long_Index);

         Place : Natural;
      begin
         for I in Picture_Index loop
            if Seen (Codec, I, Sees) and then Belongs (Codec.Pool (I)) then
               Place := Count + 1;
               while Place > Start + 1 and then Rank (Codec.Pool (Frames (Place - 1))) > Rank (Codec.Pool (I)) loop
                  Frames (Place) := Frames (Place - 1);
                  Place := Place - 1;
               end loop;
               Frames (Place) := I;
               Count := Count + 1;
            end if;
         end loop;
      end Append;

      List  : array (List_Id) of Work_List;
      Count : array (List_Id) of Natural := [0, 0];

      --  Append to a list the frames, or their fields of the marking given with alternating parity (8.2.4.2.5).
      procedure Enter (L : List_Id; Frames : Frame_List; Length : Natural; Kind : Reference_Marking) is
         Next : array (Parity) of Positive := [1, 1];
         Turn : Parity := (if Header.Bottom then 1 else 0);

         procedure Find (F : Parity) is
         begin
            while Next (F) <= Length and then Codec.Pool (Frames (Next (F))).Markings (F) /= Kind loop
               Next (F) := Next (F) + 1;
            end loop;
         end Find;
      begin
         if not Header.Field then
            for I in 1 .. Length loop
               List (L) (Count (L)) := (Frames (I), Whole);
               Count (L) := Count (L) + 1;
            end loop;
            return;
         end if;
         loop
            Find (0);
            Find (1);
            exit when Next (0) > Length and then Next (1) > Length;
            if Next (Turn) > Length then
               Turn := 1 - Turn;
            end if;
            List (L) (Count (L)) := (Frames (Next (Turn)), Part_Of (Turn));
            Count (L) := Count (L) + 1;
            Next (Turn) := Next (Turn) + 1;
            Turn := 1 - Turn;
         end loop;
      end Enter;

      procedure Fill (L : List_Id; First, Second : Order_Kind) is
         Frames : Frame_List := [others => 1];
         Length : Natural := 0;
      begin
         Append (Frames, Length, First);
         if Second /= First then
            Append (Frames, Length, Second);
         end if;
         Enter (L, Frames, Length, Short_Term);
         Length := 0;
         Append (Frames, Length, By_Long_Index);
         Enter (L, Frames, Length, Long_Term);
      end Fill;

      --  The views that a picture of this kind may refer to, by reference view index.
      function Earlier (L : List_Id) return View_References is
        (if Codec.Order = 0 then (others => <>)
         else
           (declare
               Own : View_Description renames
                 Codec.Views.Extensions (Codec.Active.Id).Views (Codec.Order);
            begin
              (if Codec.Extension.Anchor then Own.Anchor (L) else Own.Non_Anchor (L))));

      --  The picture of a view in the same packet: a field of the same parity where fields are decoded.
      function Of_View (Id : View_Identifier) return Reference_Picture is
         Extension : View_Extension renames Codec.Views.Extensions (Codec.Active.Id);
      begin
         for V in 0 .. Codec.Order - 1 loop
            if Extension.Views (V).Id = Id then
               return
                 (if Codec.Pool (Slot_Of (V)).Non_Existing or else Codec.Pool (Slot_Of (V)).Unit /= Codec.Views.Unit
                  then (others => <>)
                  else (Slot_Of (V), Structure_Of (Header)));
            end if;
         end loop;
         return (others => <>);
      end Of_View;

      --  Append the views to an initial list (G.8.2.1).
      procedure Append_Views (L : List_Id) is
         Views : constant View_References := Earlier (L);
      begin
         for I in 1 .. Views.Count loop
            exit when Count (L) >= Header.Active (L);
            List (L) (Count (L)) := Of_View (Views.Ids (I));
            Count (L) := Count (L) + 1;
         end loop;
      end Append_Views;

      --  MaxPicNum and CurrPicNum.
      Max_Num : constant Integer := 2 ** Codec.Active.Frame_Num_Bits * (if Header.Field then 2 else 1);
      Own_Num : constant Integer := (if Header.Field then 2 * Header.Frame_Num + 1 else Header.Frame_Num);
   begin
      Result := (others => <>);
      Lists := [others => [others => <>]];
      if Header.Kind = I_Slice then
         return;
      elsif Header.Kind = P_Slice then
         Fill (0, By_Number, By_Number);
      else
         Fill (0, By_Past, By_Future);
         Fill (1, By_Future, By_Past);
         if Count (1) > 1 and then List (0) = List (1) then
            List (1) (0) := List (0) (1);
            List (1) (1) := List (0) (0);
         end if;
      end if;

      for L in 0 .. (if Header.Kind = B_Slice then 1 else 0) loop
         if Codec.Order > 0 then
            Append_Views (L);
         end if;
         for I in Header.Active (L) .. Work_Index'Last loop
            List (L) (I) := (others => <>);
         end loop;
         declare
            Changes : List_Changes renames Header.Changes (L);
            Number  : Integer := Own_Num;
            Place   : Natural := 0;
            Which   : Reference_Picture;
            Next    : Natural;
            Views   : constant View_References := Earlier (L);
            View    : Integer := -1;
         begin
            for C of Changes.Commands (1 .. Changes.Count) loop
               if Place >= Header.Active (L) then
                  Result := Failure (Malformed, "more reference list changes than entries");
                  return;
               end if;
               if C.Operation >= 4 then
                  --  G.8.2.2.3
                  if C.Value >= Views.Count then
                     Result := Failure (Malformed, "view index difference out of range");
                     return;
                  end if;
                  View := (View + (if C.Operation = 4 then -(C.Value + 1) else C.Value + 1)) mod Views.Count;
                  Which := Of_View (Views.Ids (View + 1));
               elsif C.Operation = 2 then
                  Which := Located (Codec, Header, Long_Term, C.Value, Sees);
               else
                  if C.Value >= Max_Num then
                     Result := Failure (Malformed, "picture number difference out of range");
                     return;
                  end if;
                  Number := (Number + (if C.Operation = 0 then -(C.Value + 1) else C.Value + 1)) mod Max_Num;
                  Which :=
                    Located
                      (Codec, Header, Short_Term, (if Number > Own_Num then Number - Max_Num else Number), Sees);
               end if;
               if Which.Index = No_Picture then
                  Result := Failure (Missing_Reference, "reference list names a picture that is not there");
                  return;
               end if;
               for I in reverse Place + 1 .. Header.Active (L) loop
                  List (L) (I) := List (L) (I - 1);
               end loop;
               List (L) (Place) := Which;
               Place := Place + 1;
               Next := Place;
               for I in Place .. Header.Active (L) loop
                  if List (L) (I) /= Which then
                     List (L) (Next) := List (L) (I);
                     Next := Next + 1;
                  end if;
               end loop;
            end loop;
         end;
         for I in 0 .. Header.Active (L) - 1 loop
            Lists (L, I) := List (L) (I);
         end loop;
      end loop;
   end Build_Lists;

   ---------------------------------------------------------------------------------------------------------------
   --  Pictures.

   --  Take an unused picture for the reference base picture of the current one, which it becomes the likeness of.
   procedure Take_Twin (Codec : in out AVC_Decoder; Env : in out Environment; Status : out Status_Code) is
      Own : Picture renames Codec.Pool (Codec.Current);
   begin
      Status := Ok;
      --  That of the first field is there already.
      Codec.Twin := Base_Of (Codec, Codec.Current);
      if Codec.Twin = No_Picture then
         for I in Picture_Index loop
            if I /= Codec.Current and then not Is_Reference (Codec.Pool (I)) and then not Codec.Pool (I).Waiting then
               Codec.Twin := I;
               exit;
            end if;
         end loop;
         if Codec.Twin = No_Picture then
            Fail (Env, Status, Codec_Bad_Bitstream, "no free frame buffer");
            return;
         end if;
         Prepare_Picture (Codec, Codec.Twin, Status);
         if Status /= Ok then
            Codec.Twin := No_Picture;
            return;
         end if;
      end if;
      declare
         Pic : Picture renames Codec.Pool (Codec.Twin);
      begin
         Pic.Basic := True;
         Pic.Identity := Own.Identity;
         Pic.Present := Own.Present;
         Pic.Non_Existing := False;
         Pic.Waiting := False;
         Pic.Orders := Own.Orders;
         Pic.Fields := Own.Fields;
         Pic.Interlaced := Own.Interlaced;
         Pic.Frame_Num := Own.Frame_Num;
         Pic.Frame_Num_Wrap := Own.Frame_Num_Wrap;
         Pic.Long_Index := Own.Long_Index;
         Pic.Key := False;
         Pic.Placement := Own.Placement;
         Pic.Unit := Own.Unit;
      end;
   end Take_Twin;

   --  Take an unused picture for the current one. The last place is only for scalable video.
   procedure Take_Picture (Codec : in out AVC_Decoder) is
   begin
      Codec.Current := No_Picture;
      for I in 1 .. (if Codec.Layer = null then Max_Pictures - 1 else Max_Pictures) loop
         if not Is_Reference (Codec.Pool (I)) and then not Codec.Pool (I).Waiting then
            Codec.Current := I;
            Codec.Next_Identity := (if Codec.Next_Identity = 2 ** 28 then 0 else Codec.Next_Identity + 1);
            Codec.Pool (I).Identity := Codec.Next_Identity;
            Codec.Pool (I).Non_Existing := False;
            Codec.Pool (I).Basic := False;
            Codec.Pool (I).Key := False;
            Codec.Pool (I).Present := [others => False];
            Codec.Pool (I).Fields := False;
            Codec.Pool (I).Interlaced := False;
            Codec.Pool (I).Long_Index := 0;
            Codec.Pool (I).Unit := (if Codec.Views = null then 0 else Codec.Views.Unit);
            return;
         end if;
      end loop;
   end Take_Picture;

   --  Give all storage of pictures back, after the pictures that wait were output.
   procedure Renew_Storage
     (Codec : in out AVC_Decoder; Env : in out Environment; Sink : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Output_All (Codec, Env, Sink, Status);
      if Status = Ok then
         for I in Picture_Index loop
            Free_Picture (Codec, I);
         end loop;
         Release_Grids (Codec);
         Leave_Card (Codec, Env);
      end if;
   end Renew_Storage;

   --  Take the video to the graphics card where that is asked for and possible: Codec.Card is null otherwise.
   procedure Try_Card
     (Codec : in out AVC_Decoder; Env : in out Environment; Next : Sequence_Parameters; Status : out Status_Code)
   is
      Reason : Ada.Strings.Unbounded.Unbounded_String;
      Room   : Boolean;
   begin
      Status := Ok;
      Card.Open (Codec, Next, Room, Reason);
      if Codec.Card /= null then
         Env.On_Card := True;
      elsif Env.Card = Videolib.Cards.Require then
         Fail (Env, Status, Codec_Card_Not_Used, Ada.Strings.Unbounded.To_String (Reason),
               (if Room then Unsupported_Feature else Over_Limit));
      else
         Add (Env.Diagnostics, Codec_Card_Not_Used, Videolib.Diagnostics.Information,
              Detail => Ada.Strings.Unbounded.To_String (Reason));
      end if;
   end Try_Card;

   --  Start decoding with the sequence of an IDR picture or a starting point (7.4.1.2.1).
   procedure Activate
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Next   : Sequence_Parameters;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      MBs : constant Positive := Next.Width_MBs * Next.Height_MBs;
   begin
      Status := Ok;
      if Next.Verdict.Kind /= Fine then
         Fail (Env, Status, Next.Verdict);
         return;
      elsif Next.Width_MBs * 16 > Env.Bounds.Max_Side or else Next.Height_MBs * 16 > Env.Bounds.Max_Side
        or else Positive_64 (MBs) * 256 > Env.Bounds.Max_Frame_Pixels
      then
         Fail (Env, Status, Codec_Dimension_Change,
               "picture of" & Natural'Image (Next.Width_MBs * 16) & " x" & Natural'Image (Next.Height_MBs * 16)
               & " exceeds the limits", Over_Limit);
         return;
      elsif Next.Max_References > Env.Bounds.Max_Reference_Frames then
         Fail (Env, Status, Codec_Bad_Bitstream, "more reference frames than the limit allows", Over_Limit);
         return;
      end if;
      if Env.Card /= Videolib.Cards.Off and then not Codec.Card_Given_Up
        and then (Next /= Codec.Active
                  or else (if Codec.Card = null then Codec.Grids (0).Macroblocks = null else Card.Is_Lost (Codec)))
      then
         --  A sequence that is not the one before: ask the card again.
         Renew_Storage (Codec, Env, Sink, Status);
         if Status = Ok then
            Try_Card (Codec, Env, Next, Status);
         end if;
         if Status /= Ok then
            return;
         end if;
      end if;
      if Codec.Card /= null then
         Codec.Active := Next;
         return;
      end if;
      if Codec.Grids (0).Macroblocks = null or else Next.Width_MBs /= Codec.Active.Width_MBs
        or else Next.Height_MBs /= Codec.Active.Height_MBs or else Next.Bit_Depth /= Codec.Active.Bit_Depth
        or else Next.Chroma_Format /= Codec.Active.Chroma_Format
        or else Next.Chroma_Depth /= Codec.Active.Chroma_Depth
        or else Next.Separate_Planes /= Codec.Active.Separate_Planes
      then
         Renew_Storage (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Bytes : constant Byte_Count :=
              Byte_Count (MBs)
              * Byte_Count ((Macroblock'Max_Size_In_Storage_Elements + Coding_Context'Max_Size_In_Storage_Elements)
                            * (Last_Apart (Next) + 1)
                            + Slice_Group'Max_Size_In_Storage_Elements);
         begin
            Memory_Budget.Reserve (Codec.Account, Bytes, Status);
            if Status /= Ok then
               return;
            end if;
            Codec.Grid_Bytes := Bytes;
            for P in 0 .. Last_Apart (Next) loop
               Codec.Grids (P).Macroblocks := new Macroblock_Array (0 .. MBs - 1);
               Codec.Grids (P).Contexts := new Context_Array (0 .. MBs - 1);
            end loop;
            Codec.Groups := new Group_Map (0 .. MBs - 1);
         exception
            when Storage_Error =>
               Release_Grids (Codec);
               Status := Out_Of_Memory;
               return;
         end;
      end if;
      Codec.Active := Next;
   end Activate;

   --  Insert the frames that a gap in frame_num leaves out (8.2.5.2), as far as they can still matter.
   procedure Fill_Gap
     (Codec : in out AVC_Decoder; Env : in out Environment; Frame_Num : Natural; Sink : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Max_Num : constant Positive := 2 ** Codec.Active.Frame_Num_Bits;
      Missing : constant Natural := (Frame_Num - Codec.Previous_Reference_Num - 1) mod Max_Num;
      Limit   : constant Positive := Integer'Max (1, Codec.Active.Max_References);
      Number  : Natural := Codec.Previous_Reference_Num;
      Header  : Slice_Header;
      Top, Bottom : Integer;
      Good    : Boolean;
   begin
      Status := Ok;
      if Missing > Limit then
         Number := Number + (Missing - Limit);
         if Number >= Max_Num then
            Number := Number - Max_Num;
            if Codec.Previous_Offset < 2 ** 28 then
               Codec.Previous_Offset := Codec.Previous_Offset + Max_Num;
            end if;
         end if;
         Codec.Previous_Num := Number;
      end if;
      Header.Reference_Idc := 1;
      for I in 1 .. Natural'Min (Missing, Limit) loop
         Number := (Number + 1) mod Max_Num;
         Take_Picture (Codec);
         if Codec.Current = No_Picture then
            exit;
         end if;
         Header.Frame_Num := Number;
         declare
            Pic : Picture renames Codec.Pool (Codec.Current);
         begin
            Pic.Non_Existing := True;
            Pic.Frame_Num := Number;
            Pic.Present := [others => True];
            Pic.Orders := [others => 0];
            if Codec.Active.POC_Type /= 0 then
               Count_Order (Codec, Header, Top, Bottom, Good);
               Pic.Orders := [Top, Bottom];
               Codec.Previous_Offset := Codec.Frame_Num_Offset;
            end if;
            Number_Frames (Codec, Number);
            Slide_Window (Codec);
            Pic.Markings := [others => Short_Term];
            Pic.Frame_Num_Wrap := Number;
         end;
         Codec.Current := No_Picture;
         Codec.Previous_Num := Number;
         Codec.Previous_Reference_Num := Number;
         Make_Room (Codec, Env, Sink, Status);
         exit when Status /= Ok;
      end loop;
      Codec.Current := No_Picture;
   end Fill_Gap;

   --  Let the frame go whose second field has not come: it is complete as it is.
   procedure Release_Pending
     (Codec : in out AVC_Decoder; Env : in out Environment; Sink : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      if Codec.Pending /= No_Picture then
         Codec.Pool (Codec.Pending).Waiting := not Codec.Dropping;
         Codec.Pending := No_Picture;
         Make_Room (Codec, Env, Sink, Status);
      end if;
   end Release_Pending;

   --  Whether the field that Header starts is the second one of the frame that Codec.Pending names: of the
   --  other parity, with the same frame_num, and a reference exactly when the first one is (7.4.1.2.4).
   function Completes_Frame (Codec : AVC_Decoder; Header : Slice_Header) return Boolean is
     (Codec.Pending /= No_Picture
      and then Header.Field
      and then not Header.IDR
      and then Header.Bottom /= Codec.Header.Bottom
      and then Header.Frame_Num = Codec.Pool (Codec.Pending).Frame_Num
      and then (Header.Reference_Idc = 0) = (Codec.Header.Reference_Idc = 0));

   procedure Start_Picture
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Header : Slice_Header;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Sequence : Sequence_Parameters renames
        Codec.Sequences (Codec.Picture_Sets (Header.Picture_Set).Sequence);
      Top, Bottom : Integer;
      Good     : Boolean;
      Fresh    : constant Boolean := not Codec.Started;
      Second   : constant Boolean := Completes_Frame (Codec, Header);
      Own      : constant Parity := (if Header.Bottom then 1 else 0);
   begin
      if not Second then
         Release_Pending (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Status := Ok;
      if Header.IDR or else Fresh then
         if Codec.Recovering and then not Header.IDR
           and then not (Header.Kind = I_Slice and then Info.Keyframe)
         then
            --  Nothing to go on with yet.
            return;
         elsif Codec.Order > 0 and then not Header.IDR and then not Codec.Extension.Anchor then
            --  Another view, which begins with the next picture that refers to nothing before it.
            return;
         elsif Codec.Order = 0 and then not Header.IDR and then Header.Kind /= I_Slice then
            Fail (Env, Status, Codec_Missing_Reference, "the stream has to start with an intra picture");
            return;
         end if;
         Codec.Started := False;
         if Header.No_Output_Of_Prior and then Header.IDR then
            for Pic of Codec.Pool loop
               Pic.Waiting := False;
            end loop;
         end if;
         Output_All (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         Clear_State (Codec);
         Activate (Codec, Env, Sequence, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         Codec.Recovering := False;
         Codec.Open_Start := not Header.IDR;
         if not Header.IDR then
            Codec.Previous_Reference_Num := Header.Frame_Num;
            Codec.Previous_Num := Header.Frame_Num;
         end if;
      elsif Sequence /= Codec.Active then
         Fail (Env, Status, Codec_Bad_Bitstream, "sequence parameters changed without an IDR picture");
         return;
      elsif Header.Frame_Num /= Codec.Previous_Reference_Num
        and then Header.Frame_Num /= (Codec.Previous_Reference_Num + 1) mod 2 ** Codec.Active.Frame_Num_Bits
      then
         --  Where the sequence does not allow gaps, frames were lost: references to them will fail.
         Fill_Gap (Codec, Env, Header.Frame_Num, Sink, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Work_Budget.Charge
        (Env.Work,
         Natural_64 (Codec.Active.Width_MBs) * Natural_64 (Codec.Active.Height_MBs)
         * (if Header.Field then 384 else 768) * (if Is_Full (Codec.Active) then 2 else 1),
         Status);
      if Status /= Ok then
         return;
      end if;

      Count_Order (Codec, Header, Top, Bottom, Good);
      if not Good then
         Fail (Env, Status, Codec_Bad_Bitstream, "picture order count out of range");
         return;
      end if;
      if Second then
         Codec.Current := Codec.Pending;
         Codec.Pending := No_Picture;
      else
         Take_Picture (Codec);
      end if;
      if Codec.Current = No_Picture then
         Fail (Env, Status, Codec_Bad_Bitstream, "no free frame buffer");
         return;
      end if;
      Prepare_Picture (Codec, Codec.Current, Status);
      if Status /= Ok then
         Codec.Current := No_Picture;
         return;
      end if;
      declare
         Pic : Picture renames Codec.Pool (Codec.Current);
      begin
         if not Header.Field then
            Pic.Orders := [Top, Bottom];
            Pic.Present := [others => True];
         else
            Pic.Orders (Own) := (if Header.Bottom then Bottom else Top);
            Pic.Present (Own) := True;
            Pic.Fields := True;
            Pic.Interlaced := True;
         end if;
         if not Second then
            Pic.Frame_Num := Header.Frame_Num;
            Pic.Frame_Num_Wrap := Header.Frame_Num;
            if Header.IDR then
               --  What was said about the sequence before ends with it.
               Codec.Messages := Codec.Coming;
            else
               Codec.Messages.Light := Videolib.Colour.Merge (Codec.Coming.Light, Codec.Messages.Light);
               if Codec.Coming.Transfer /= 2 then
                  Codec.Messages.Transfer := Codec.Coming.Transfer;
               end if;
            end if;
            Codec.Coming := (others => <>);
            Pic.Messages := Codec.Messages;
            Pic.Key := Header.IDR or else Fresh;
            Pic.Info := Info;
         end if;
      end;
      if Fresh and then not Header.IDR then
         Codec.Start_POC := Frame_Order (Codec.Pool (Codec.Current));
      end if;
      if not Second then
         Codec.Dropping := Codec.Open_Start and then Frame_Order (Codec.Pool (Codec.Current)) < Codec.Start_POC;
      end if;
      Number_Frames (Codec, Header.Frame_Num);
      Codec.Header := Header;
      Codec.Slices := 0;
      Codec.Decoded_MBs := 0;
      --  The rows of a field alternate with those of the other one in every array of macroblocks.
      Codec.Started := True;
      if Codec.Card /= null then
         Codec.Grids (0).Next_MB := 0;
         Card.Begin_Picture (Codec);
         return;
      end if;
      for P in 0 .. Last_Apart (Codec.Active) loop
         Codec.Grids (P).Next_MB := 0;
         for Row in 0 .. Codec.Active.Height_MBs - 1 loop
            if not Header.Field or else Row mod 2 = Own then
               for Column in 0 .. Codec.Active.Width_MBs - 1 loop
                  Codec.Grids (P).Macroblocks (Row * Codec.Active.Width_MBs + Column).Slice := 0;
               end loop;
            end if;
         end loop;
      end loop;
   end Start_Picture;

   --  Give up the picture in progress.
   procedure Abandon_Picture (Codec : in out AVC_Decoder) is
   begin
      if Codec.Current /= No_Picture then
         Codec.Pool (Codec.Current).Markings := [others => Unused];
         Codec.Pool (Codec.Current).Waiting := False;
         Codec.Current := No_Picture;
         Codec.Twin := No_Picture;
         Codec.Done := No_Picture;
      end if;
   end Abandon_Picture;

   --  Filter, mark, store and output the picture whose slices are decoded.
   procedure Finish_Picture
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Pic   : Picture renames Codec.Pool (Codec.Current);
      H     : Slice_Header renames Codec.Header;
      Own   : constant Parity := (if H.Bottom then 1 else 0);
      Reset : Boolean := False;
   begin
      Status := Ok;
      if Codec.Dropping then
         Pic.Non_Existing := True;
      elsif Codec.Layer /= null then
         --  Built already, or not needed.
         Pic.Interlaced := Pic.Interlaced or else H.Adaptive;
      elsif Codec.Card /= null then
         Card.Finish_Picture (Codec);
         --  Whether any macroblock pair is one of fields only the card knows.
         Pic.Interlaced := Pic.Interlaced or else H.Adaptive;
      else
         if Codec.Decoded_MBs
           /= Codec.Active.Width_MBs * Codec.Active.Height_MBs / (if H.Field then 2 else 1)
              * (Last_Apart (Codec.Active) + 1)
         then
            Abandon_Picture (Codec);
            Fail (Env, Status, Codec_Bad_Bitstream, "picture without all of its macroblocks");
            return;
         end if;
         for P in 0 .. Last_Apart (Codec.Active) loop
            Deblock_Picture (Codec, P);
         end loop;
         if H.Adaptive and then (for some Item of Codec.Grids (0).Macroblocks.all => Item.Field) then
            Pic.Interlaced := True;
         end if;
      end if;

      if H.Reference_Idc /= 0 then
         Mark_References (Codec, Reset);
      end if;
      if Reset and then Codec.Twin /= No_Picture then
         Codec.Pool (Codec.Twin).Frame_Num := 0;
         Codec.Pool (Codec.Twin).Frame_Num_Wrap := 0;
      end if;
      Codec.Twin := No_Picture;
      Codec.Previous_Num := H.Frame_Num;
      Codec.Previous_Offset := Codec.Frame_Num_Offset;
      if H.Reference_Idc /= 0 then
         Codec.Previous_Reference_Num := H.Frame_Num;
         Codec.Previous_MSB := Codec.POC_MSB;
         Codec.Previous_LSB := H.POC_LSB;
      end if;
      if Reset then
         --  8.2.1: the picture counts as frame 0 with order counts relative to itself.
         Output_All (Codec, Env, Sink, Status);
         if H.Field then
            Pic.Orders (Own) := 0;
         else
            declare
               First : constant Integer := Frame_Order (Pic);
            begin
               for O of Pic.Orders loop
                  O := O - First;
               end loop;
            end;
         end if;
         Pic.Frame_Num := 0;
         Pic.Frame_Num_Wrap := 0;
         Codec.Previous_Num := 0;
         Codec.Previous_Offset := 0;
         Codec.Previous_Reference_Num := 0;
         Codec.Previous_MSB := 0;
         Codec.Previous_LSB := (if H.Bottom then 0 else Pic.Orders (0));
         Codec.Open_Start := False;
      end if;
      Codec.Done := Codec.Current;
      Codec.Done_Unit := (if Codec.Views = null then 0 else Codec.Views.Unit);
      Detach_Views (Codec);
      if H.Field and then not (Pic.Present (0) and then Pic.Present (1)) then
         Codec.Pending := Codec.Current;
         Codec.Current := No_Picture;
         return;
      end if;
      Pic.Waiting := not Codec.Dropping and then not Codec.Silent;
      Codec.Current := No_Picture;
      if Status = Ok then
         Make_Room (Codec, Env, Sink, Status);
      end if;
   end Finish_Picture;

   --  Derive Codec.Groups for a slice whose parameter set has slice groups (8.2.2.8).
   procedure Prepare_Groups (Codec : in out AVC_Decoder; Header : Slice_Header; Result : out Outcome) is
      Layout : Slice_Group_Layout renames Codec.Picture_Sets (Header.Picture_Set).Groups;
      Width  : constant Positive := Codec.Active.Width_MBs;
      Halved : constant Boolean := not Codec.Active.Frames_Only;
      Units  : constant Positive := Width * Codec.Active.Height_MBs / (if Halved then 2 else 1);
      Empty  : constant Group_Map (0 .. -1) := [others => 0];
      Map    : Group_Map renames Codec.Groups.all;
   begin
      Result := (others => <>);
      if Layout.Count = 1 then
         return;
      end if;
      if Layout.Kind = 6 and then Codec.Explicit_Maps (Header.Picture_Set) /= null then
         Build_Group_Map (Layout, 0, Codec.Explicit_Maps (Header.Picture_Set).all, Width, Map (0 .. Units - 1), Result);
      else
         Build_Group_Map (Layout, Header.Change_Cycle, Empty, Width, Map (0 .. Units - 1), Result);
      end if;
      if Result.Kind = Fine and then Halved and then not Header.Field then
         --  From units of two macroblocks to macroblocks: backwards, as every one comes from a lower or the same place.
         for I in reverse 0 .. 2 * Units - 1 loop
            Map (I) := Map (if Header.Adaptive then I / 2 else (I / (2 * Width)) * Width + I mod Width);
         end loop;
      end if;
   end Prepare_Groups;

   --  Let a picture that starts refer to those of the views before it in the same packet.
   procedure Attach_Views (Codec : in out AVC_Decoder; Env : in out Environment; Status : out Status_Code) is
      Base : AVC_Decoder renames Codec.Views.Base.all;

      procedure Attach (View : Earlier_View; Other : AVC_Decoder) is
      begin
         if Other.Done = No_Picture or else Other.Pool (Other.Done).Non_Existing
           or else Other.Done_Unit /= Codec.Views.Unit or else not Other.Extension.Inter_View
         then
            return;
         end if;
         declare
            Place : Picture renames Codec.Pool (Slot_Of (View));
         begin
            Place := Other.Pool (Other.Done);
            Place.Bytes := 0;
            Place.Identity := Identity_Of_View (View);
            Place.Markings := [others => Unused];
            Place.Waiting := False;
            Place.Unit := Codec.Views.Unit;
         end;
      end Attach;
   begin
      Detach_Views (Codec);
      Status := Ok;
      if Codec.Active.Width_MBs /= Base.Active.Width_MBs or else Codec.Active.Height_MBs /= Base.Active.Height_MBs
        or else Codec.Active.Bit_Depth /= Base.Active.Bit_Depth
        or else Codec.Active.Chroma_Depth /= Base.Active.Chroma_Depth
        or else Codec.Active.Chroma_Format /= Base.Active.Chroma_Format
        or else Codec.Active.Frames_Only /= Base.Active.Frames_Only
      then
         Fail (Env, Status, Codec_Bad_Bitstream, "a view has pictures of another kind than the base view");
         return;
      end if;
      Attach (0, Base);
      for V in 1 .. Codec.Order - 1 loop
         if Codec.Views.Decoders (V) /= null then
            Attach (V, Codec.Views.Decoders (V).all);
         end if;
      end loop;
   end Attach_Views;

   --  Pictures of a view that is not the base view were lost, and the one in progress refers to them, as Detail tells.
   --  The view goes on with its next picture that needs none before it; the other views do not suffer.
   procedure Lose_View
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Detail : String;
      Status : out Status_Code) is
   begin
      Add (Env.Diagnostics, Codec_Missing_Reference, Videolib.Diagnostics.Warning,
           "AVC: view" & Codec.Order'Image & " starts anew: " & Detail);
      if Codec.Pending /= Codec.Current then
         Release_Pending (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Output_All (Codec, Env, Sink, Status);
      Clear_State (Codec);
   end Lose_View;

   procedure Decode_Slice_Unit
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Source : in out Bit_Source;
      Kind   : Natural;
      Idc    : Natural;
      Unit   : Byte_Array;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Header : Slice_Header;
      Result : Outcome;
      Lists  : Reference_Lists;

      --  Read slice_id after the header, and find out which of the partitions held belong to it (7.3.2.9).
      procedure Match_Partitions is
         PPS   : Picture_Parameters renames Codec.Picture_Sets (Header.Picture_Set);
         Slice : constant Natural := Read_UE (Source);
      begin
         if Source.Failed or else PPS.Arithmetic or else Codec.Sequences (PPS.Sequence).Profile /= 88 then
            Result := Failure (Malformed, "invalid data partition");
            return;
         end if;
         for P of Codec.Partitions loop
            if P.Present then
               P.Present := Read_UE (P.Source) = Slice;
               if PPS.Redundant_Present and then Read_UE (P.Source, 127) > 0 then
                  P.Present := False;
               end if;
               P.Present := P.Present and then not P.Source.Failed;
            end if;
         end loop;
      end Match_Partitions;
   begin
      Parse_Slice_Header
        (Source, Kind = 5, Idc, Codec.Sequences.all, Codec.Picture_Sets.all, Header, Result,
         Dependent => Codec.Order > 0);
      if Result.Kind = Fine and then Kind = 2 and then not Header.Redundant then
         Header.Partitioned := True;
         Match_Partitions;
      end if;
      if Result.Kind /= Fine then
         Fail (Env, Status, Result);
         return;
      end if;
      if Header.Redundant then
         --  7.4.3: these repeat what the primary slices, which must all be there, have.
         Status := Ok;
         return;
      end if;
      if Codec.Current /= No_Picture and then Starts_Picture (Codec.Header, Header, Codec.Active.POC_Type) then
         Finish_Picture (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Codec.Current = No_Picture then
         Start_Picture (Codec, Env, Header, Info, Sink, Status);
         if Status /= Ok or else Codec.Current = No_Picture then
            return;
         end if;
         if Codec.Order > 0 and then not Codec.Dropping then
            Attach_Views (Codec, Env, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
      end if;
      Status := Ok;
      if Codec.Dropping then
         return;
      elsif Codec.Card /= null then
         --  The card decodes what comes, so what can be checked is checked first.
         if (Codec.Slices = 0) /= (Header.First_MB = 0)
           or else (Codec.Slices > 0 and then Header.First_MB <= Codec.Grids (0).Next_MB)
           or else Header.First_MB * (if Header.Adaptive then 2 else 1)
                   >= Codec.Active.Width_MBs * Codec.Active.Height_MBs / (if Header.Field then 2 else 1)
         then
            Fail (Env, Status, Codec_Bad_Bitstream, "a slice is missing or out of order");
            return;
         end if;
         Codec.Grids (0).Next_MB := Header.First_MB;
         Codec.Slices := Codec.Slices + 1;
         Work_Budget.Check (Env.Work, Status);
         if Status = Ok then
            Build_Lists (Codec, Header, Lists, Result);
            Fail (Env, Status, Result);
         end if;
         if Status = Ok then
            Card.Add_Slice (Codec, Header, Unit);
         end if;
         return;
      elsif Codec.Active.Profile not in 66 | 88 | 44 | 244
        and then Header.First_MB * (if Header.Adaptive then 2 else 1)
          /= Codec.Grids (Header.Colour_Plane).Next_MB
      then
         Fail (Env, Status, Codec_Bad_Bitstream, "a slice is missing or out of order");
         return;
      end if;
      Work_Budget.Check (Env.Work, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Slices := Codec.Slices + 1;
      Build_Lists (Codec, Header, Lists, Result);
      if Result.Kind = Fine then
         Prepare_Groups (Codec, Header, Result);
      end if;
      if Result.Kind = Fine then
         if Is_Deep (Codec.Active) then
            Decode_Deep_Slice (Codec, Source, Header, Lists, Codec.Partitions, Result);
         else
            Decode_Pixel_Slice (Codec, Source, Header, Lists, Codec.Partitions, Result);
         end if;
      end if;
      if Result.Kind = Missing_Reference and then Codec.Order > 0 then
         Lose_View (Codec, Env, Sink, Text (Result), Status);
      else
         Fail (Env, Status, Result);
      end if;
   end Decode_Slice_Unit;

   ---------------------------------------------------------------------------------------------------------------
   --  NAL units.

   --  Copy the NAL unit payload Data without emulation prevention bytes (7.3.1) to the payload buffer Id.
   procedure Extract_RBSP
     (Codec       : in out AVC_Decoder;
      Data        : Byte_Array;
      Id          : Payload_Id;
      Source      : out Bit_Source;
      Status      : out Status_Code)
   is
      Needed : constant Byte_Count := Byte_Count (Data'Length) + AVC_Syntax.Padding;
      Zeros  : Natural := 0;
      Size   : Byte_Offset := 0;
   begin
      Status := Ok;
      if Codec.RBSP (Id) = null or else Codec.RBSP (Id)'Length < Byte_Offset (Needed) then
         Free (Codec.RBSP (Id));
         if Codec.RBSP_Bytes (Id) > 0 then
            Memory_Budget.Release (Codec.Account, Codec.RBSP_Bytes (Id));
         end if;
         Codec.RBSP_Bytes (Id) := 0;
         Memory_Budget.Reserve (Codec.Account, Needed * 5 / 4, Status);
         if Status /= Ok then
            return;
         end if;
         Codec.RBSP_Bytes (Id) := Needed * 5 / 4;
         Codec.RBSP (Id) := new Byte_Array (1 .. Byte_Offset (Codec.RBSP_Bytes (Id)));
      end if;
      declare
         Target : Byte_Array renames Codec.RBSP (Id).all;
      begin
         for B of Data loop
            if Zeros >= 2 and then B = 3 then
               Zeros := 0;
            else
               Size := Size + 1;
               Target (Size) := B;
               Zeros := (if B = 0 then Zeros + 1 else 0);
            end if;
         end loop;
         Target (Size + 1 .. Size + AVC_Syntax.Padding) := [others => 0];
      end;
      Source := AVC_Syntax.Open (Codec.RBSP (Id), 1, Byte_Count (Size));
   exception
      when Storage_Error =>
         Memory_Budget.Release (Codec.Account, Codec.RBSP_Bytes (Id));
         Codec.RBSP_Bytes (Id) := 0;
         Status := Out_Of_Memory;
   end Extract_RBSP;

   --  Keep the explicit slice group map of the picture parameter set Item, which was read from Source.
   procedure Keep_Explicit_Map
     (Codec : in out AVC_Decoder; Source : Bit_Source; Item : Picture_Parameters; Status : out Status_Code)
   is
      Kept   : Group_Map_Access renames Codec.Explicit_Maps (Item.Id);
      Bytes  : constant Byte_Count := Byte_Count (Item.Groups.Explicit_Size);
      Reader : Bit_Source := Source;
   begin
      Status := Ok;
      if Kept /= null then
         Memory_Budget.Release (Codec.Account, Kept'Length);
         Codec.Map_Bytes := Codec.Map_Bytes - Kept'Length;
         Free (Kept);
      end if;
      if Bytes = 0 then
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Map_Bytes := Codec.Map_Bytes + Bytes;
      Kept := new Group_Map (0 .. Item.Groups.Explicit_Size - 1);
      Reader.Position := Item.Groups.Ids;
      for G of Kept.all loop
         G := Read (Reader, Item.Groups.Id_Bits);
      end loop;
   exception
      when Storage_Error =>
         Codec.Map_Bytes := Codec.Map_Bytes - Bytes;
         Memory_Budget.Release (Codec.Account, Bytes);
         Status := Out_Of_Memory;
   end Keep_Explicit_Map;

   --  Decode the slices of the packet Data that were collected, layer by layer.
   procedure Decode_Layers
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Data   : Byte_Array;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code);

   procedure Decode_Layers
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Data   : Byte_Array;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is separate;

   --  Handle a subset sequence parameter set of scalable video.
   procedure Keep_Layer_Set
     (Codec     : in out AVC_Decoder;
      Env       : in out Environment;
      Item      : Sequence_Parameters;
      Extension : Layer_Extension;
      Status    : out Status_Code)
   is
      Wanted : Videolib.Layers.Layer_Choice renames Env.Layers;
   begin
      Status := Ok;
      if Codec.Layering = null then
         if Env.Card = Videolib.Cards.Require or else Codec.Card /= null
           or else (Wanted.Max_Dependency = 0 and then Wanted.Max_Quality = 0 and then Wanted.Max_Temporal = 7)
         then
            --  The base layer decodes as other video does.
            return;
         end if;
         Memory_Budget.Reserve (Codec.Account, Layering_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         Codec.Layering := new Layer_Group;
         Codec.Layering.Sets := new SPS_Table;
      end if;
      Codec.Layering.Sets (Item.Id) := Item;
      Codec.Layering.Extensions (Item.Id) := Extension;
   exception
      when Storage_Error =>
         if Codec.Layering /= null then
            Free (Codec.Layering);
         end if;
         Memory_Budget.Release (Codec.Account, Layering_Bytes);
         Status := Out_Of_Memory;
   end Keep_Layer_Set;

   --  Decode the slice whose partition A waits: its other partitions have arrived or are not there.
   procedure Decode_Held
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Source : Bit_Source := Codec.Held_Source;
   begin
      Status := Ok;
      if Codec.Held then
         Codec.Held := False;
         Decode_Slice_Unit (Codec, Env, Source, 2, Codec.Held_Idc, No_Bytes, Codec.Held_Info, Sink, Status);
      end if;
   end Decode_Held;

   --  Handle one NAL unit with its header byte.
   --  Read the supplemental messages about light and transfer (7.3.2.3, D.1.29, D.1.31, D.1.32). They come before
   --  the first slice of an IDR picture and hold until the next one; anything malformed is ignored, since they
   --  never affect decoding.
   procedure Read_Messages (Codec : in out AVC_Decoder; Source : in out Bit_Source) is
      Mastering_Message : constant := 137;
      Content_Message   : constant := 144;
      Transfer_Message  : constant := 147;

      --  A type or size: bytes of 255 add up with the byte that ends them.
      function Coded return Natural is
         Sum  : Natural := 0;
         Part : Natural;
      begin
         loop
            Part := Read (Source, 8);
            Sum := Sum + Part;
            exit when Part /= 255 or else Source.Failed or else Sum > 1_000_000;
         end loop;
         return Sum;
      end Coded;

      function Point return Videolib.Colour.Chromaticity is
         X : constant Natural := Read (Source, 16);
         Y : constant Natural := Read (Source, 16);
      begin
         return (X, Y);
      end Point;

      function Long return Natural_64 is
         High : constant Natural_64 := Natural_64 (Read (Source, 16));
      begin
         return High * 65_536 + Natural_64 (Read (Source, 16));
      end Long;
   begin
      while More_Data (Source) and then not Source.Failed loop
         declare
            Kind  : constant Natural := Coded;
            Size  : constant Natural := Coded;
            After : constant Natural_64 := Source.Position + Natural_64 (Size) * 8;
         begin
            exit when Source.Failed or else Size > 1_000_000 or else After > Source.Stop;
            if Kind = Mastering_Message and then Size >= 24 then
               declare
                  Item : Videolib.Colour.Mastering_Display;
               begin
                  Item.Known := True;
                  Item.Green := Point;
                  Item.Blue := Point;
                  Item.Red := Point;
                  Item.White := Point;
                  Item.Maximum := Long;
                  Item.Minimum := Long;
                  Codec.Coming.Light.Mastering := Item;
               end;
            elsif Kind = Content_Message and then Size >= 4 then
               declare
                  Highest : constant Natural := Read (Source, 16);
                  Average : constant Natural := Read (Source, 16);
               begin
                  Codec.Coming.Light.Content := (True, Highest, Average);
               end;
            elsif Kind = Transfer_Message and then Size >= 1 then
               Codec.Coming.Transfer := Read (Source, 8);
            end if;
            Source.Position := After;
         end;
      end loop;
   end Read_Messages;

   --  Views.

   --  Finish the pictures in progress of the base view and of all others but Except.
   procedure Finish_Views
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code;
      Except : View_Order := 0) is
   begin
      Status := Ok;
      if Codec.Current /= No_Picture then
         Finish_Picture (Codec, Env, Sink, Status);
      end if;
      for V in Codec.Views.Decoders'Range loop
         exit when Status /= Ok;
         if V /= Except and then Codec.Views.Decoders (V) /= null
           and then Codec.Views.Decoders (V).Current /= No_Picture
         then
            Finish_Picture (Codec.Views.Decoders (V).all, Env, Sink, Status);
         end if;
      end loop;
   end Finish_Views;

   --  Decode a slice of a view that is not the base view (NAL unit type 20). Source is at the slice header.
   procedure Decode_View_Slice
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Source : in out Bit_Source;
      Head   : View_Header;
      Idc    : Natural;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Group   : View_Group renames Codec.Views.all;
      Ahead   : Bit_Source := Source;
      First   : constant Natural := Read_UE (Ahead);
      Kind    : constant Natural := Read_UE (Ahead);
      Set     : constant PPS_Id := Read_UE (Ahead, PPS_Id'Last);
      Subset  : constant SPS_Id := Codec.Picture_Sets (Set).Sequence;
      Order   : View_Order := 0;
      Decoder : View_Access;
   begin
      Status := Ok;
      if Ahead.Failed or else First > 2 ** 20 or else Kind > 9 then
         Fail (Env, Status, Codec_Bad_Bitstream, "invalid or truncated slice header");
         return;
      elsif not Codec.Picture_Sets (Set).Valid or else not Group.Sets (Subset).Valid then
         --  The other views do without it.
         Add (Env.Diagnostics, Codec_Missing_Reference, Videolib.Diagnostics.Warning,
              "AVC: slice of a view needs parameter sets that have not arrived");
         return;
      elsif Group.Extensions (Subset).Too_Many then
         Fail (Env, Status, Codec_Unsupported_Tool, "more than" & Natural'Image (Max_Views) & " views",
               Unsupported_Feature);
         return;
      end if;
      for V in 1 .. Group.Extensions (Subset).Count - 1 loop
         if Group.Extensions (Subset).Views (V).Id = Head.Id then
            Order := V;
         end if;
      end loop;
      if Codec.Views.Sets (Subset).Profile = 134 then
         Fail (Env, Status, Codec_Unsupported_Tool, "views of the MFC High profile", Unsupported_Feature);
         return;
      elsif Order = 0 then
         Fail (Env, Status, Codec_Bad_Bitstream, "slice of a view that its parameter set does not describe");
         return;
      end if;
      Finish_Views (Codec, Env, Sink, Status, Except => Order);
      if Status /= Ok then
         return;
      end if;
      if Group.Decoders (Order) = null then
         Memory_Budget.Reserve (Codec.Account, View_Bytes, Status);
         if Status /= Ok then
            return;
         end if;
         begin
            Decoder := new AVC_Decoder;
         exception
            when Storage_Error =>
               Memory_Budget.Release (Codec.Account, View_Bytes);
               Status := Out_Of_Memory;
               return;
         end;
         Decoder.Order := Order;
         Decoder.Views := Codec.Views;
         Decoder.Track := Codec.Track;
         Decoder.Account := Codec.Account;
         Decoder.Workers := Codec.Workers;
         Decoder.Sequences := Group.Sets;
         Decoder.Picture_Sets := Codec.Picture_Sets;
         Group.Decoders (Order) := Decoder;
      end if;
      Group.Decoders (Order).Extension := Head;
      Decode_Slice_Unit
        (Group.Decoders (Order).all, Env, Source, (if Head.Non_IDR then 1 else 5), Idc, No_Bytes, Info, Sink, Status);
   end Decode_View_Slice;

   --  Give out the frames whose counterparts in all other views are there or will not come, the base view first.
   --  Final tells that no more pictures are decoded.
   procedure Deliver (Codec : in out AVC_Decoder; Sink : in out Frame_Sink'Class; Final : Boolean) is
      Group : View_Group renames Codec.Views.all;

      --  Whether a view still holds its picture of a packet back.
      function Holds (Decoder : AVC_Decoder; Unit : Natural_64) return Boolean is
        (for some I in Picture_Index =>
           Decoder.Pool (I).Unit = Unit and then (Decoder.Pool (I).Waiting or else I = Decoder.Pending));

      Unit  : Natural_64;
      Count : Positive;
   begin
      while not Group.Queues (0).Is_Empty loop
         Unit := Group.Queues (0).First_Element.Unit;
         Count := 1;
         for V in Group.Decoders'Range loop
            if Group.Decoders (V) /= null then
               while not Group.Queues (V).Is_Empty and then Group.Queues (V).First_Element.Unit /= Unit
                 and then not (for some K of Group.Queues (0) => K.Unit = Group.Queues (V).First_Element.Unit)
                 and then not Holds (Codec, Group.Queues (V).First_Element.Unit)
               loop
                  --  The base view has no such picture.
                  Group.Queues (V).Delete_First;
               end loop;
               if (for some K of Group.Queues (V) => K.Unit = Unit) then
                  Count := Count + 1;
               elsif not Final and then Holds (Group.Decoders (V).all, Unit) then
                  return;
               end if;
            end if;
         end loop;
         declare
            Base : constant Videolib.Frames.Frame := Group.Queues (0).First_Element.Item;
            Like : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Base);

            procedure Send (Item : Videolib.Frames.Frame) is
               Sent : Videolib.Frames.Frame := Item;
               Info : Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item);
            begin
               Info.View_Count := Count;
               Info.PTS := Like.PTS;
               Info.Duration := Like.Duration;
               Info.Time_Base := Like.Time_Base;
               Info.Keyframe := Like.Keyframe;
               Frame_Bridge.Update (Sent, Info);
               Sink.Emit (Sent);
            end Send;
         begin
            Send (Base);
            Group.Queues (0).Delete_First;
            for V in Group.Decoders'Range loop
               declare
                  Place : Frame_Queues.Cursor := Group.Queues (V).First;
               begin
                  while Frame_Queues.Has_Element (Place) and then Frame_Queues.Element (Place).Unit /= Unit loop
                     Frame_Queues.Next (Place);
                  end loop;
                  if Frame_Queues.Has_Element (Place) then
                     Send (Frame_Queues.Element (Place).Item);
                     Group.Queues (V).Delete (Place);
                  end if;
               end;
            end loop;
         end;
      end loop;
   end Deliver;

   --  Handle a NAL unit of the extensions: a prefix (14), a subset sequence parameter set (15) or a slice (20).
   procedure Decode_View_Unit
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Data   : Byte_Array;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Kind      : constant Natural := Natural (Data (Data'First)) mod 32;
      Idc       : constant Natural := (Natural (Data (Data'First)) / 32) mod 4;
      Extension : Unsigned_32 := 0;
      Source    : Bit_Source;
      Result    : Outcome;
   begin
      Status := Ok;
      if Kind = 15 then
         if Codec.Views /= null and then Data'Length > 1 and then Data (Data'First + 1) in 138 | 139 then
            Codec.Views.With_Depth := True;
         end if;
         Extract_RBSP (Codec, Data (Data'First + 1 .. Data'Last), 0, Source, Status);
         if Status /= Ok then
            return;
         end if;
         declare
            Item  : Sequence_Parameters;
            Views : View_Extension;
            Layers : Layer_Extension;
         begin
            Parse_Subset_SPS (Source, Item, Views, Layers, Result);
            if Result.Kind = Fine and then Layers.Present then
               Keep_Layer_Set (Codec, Env, Item, Layers, Status);
               return;
            elsif Result.Kind = Fine and then Codec.Views /= null then
               Codec.Views.Sets (Item.Id) := Item;
               Codec.Views.Extensions (Item.Id) := Views;
            end if;
         end;
         Fail (Env, Status, Result);
         return;
      elsif Data'Length < 5 then
         if Kind = 20 or else Data'Length < 4 then
            Fail (Env, Status, Codec_Bad_Bitstream, "NAL unit header extension cut short");
            return;
         end if;
      end if;
      for I in Data'First + 1 .. Data'First + 3 loop
         Extension := Extension * 256 + Unsigned_32 (Data (I));
      end loop;
      if (Extension and 16#80_0000#) /= 0 then
         --  Of scalable video.
         if Codec.Layering = null then
            null;
         elsif Kind = 14 then
            Codec.Layering.Prefixed := True;
            Codec.Layering.Prefix := Layer_Header_Of (Extension);
            Extract_RBSP (Codec, Data (Data'First + 4 .. Data'Last), 0, Source, Status);
            if Status = Ok then
               Parse_Prefix (Source, Codec.Layering.Prefix, Idc, Codec.Layering.Marking);
            end if;
         else
            Codec.Layering.Units.Append
              (Layer_Unit'(First    => Data'First,
                           Last     => Data'Last,
                           Extended => True,
                           IDR      => Layer_Header_Of (Extension).IDR,
                           Idc      => Idc,
                           Head     => Layer_Header_Of (Extension),
                           Marking  => <>));
         end if;
         return;
      elsif Codec.Views = null then
         return;
      elsif Kind = 14 then
         Codec.Views.Prefixed := True;
         Codec.Views.Prefix := View_Header_Of (Extension);
         return;
      end if;
      Extract_RBSP (Codec, Data (Data'First + 4 .. Data'Last), 0, Source, Status);
      if Status = Ok then
         Decode_View_Slice (Codec, Env, Source, View_Header_Of (Extension), Idc, Info, Sink, Status);
      end if;
   end Decode_View_Unit;

   procedure Decode_Unit
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Data   : Byte_Array;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Head   : constant Natural := Natural (Data (Data'First));
      Kind   : constant Natural := Head mod 32;
      Idc    : constant Natural := (Head / 32) mod 4;
      Source : Bit_Source;
      Result : Outcome;
   begin
      Status := Ok;
      if Head >= 128 then
         Fail (Env, Status, Codec_Bad_Bitstream, "NAL unit with its forbidden bit set");
         return;
      elsif Kind in 3 .. 4 then
         --  Partitions of a slice whose partition A is missing are of no use.
         if Codec.Held and then not Codec.Partitions (Kind - 2).Present then
            Extract_RBSP
              (Codec, Data (Data'First + 1 .. Data'Last), Kind - 2, Codec.Partitions (Kind - 2).Source, Status);
            Codec.Partitions (Kind - 2).Present := Status = Ok;
         end if;
         return;
      end if;
      Decode_Held (Codec, Env, Sink, Status);
      if Status /= Ok then
         return;
      elsif Kind = 15 or else ((Codec.Views /= null or else Codec.Layering /= null) and then Kind in 14 | 20) then
         Decode_View_Unit (Codec, Env, Data, Info, Sink, Status);
         return;
      elsif Kind not in 1 | 2 | 5 | 6 | 7 | 8 then
         return;
      elsif Codec.Layering /= null and then Kind in 1 | 5 then
         Codec.Layering.Units.Append
           (Layer_Unit'(First    => Data'First,
                        Last     => Data'Last,
                        Extended => False,
                        IDR      => Kind = 5,
                        Idc      => Idc,
                        Head     => (if Codec.Layering.Prefixed then Codec.Layering.Prefix else (others => <>)),
                        Marking  => (if Codec.Layering.Prefixed then Codec.Layering.Marking else (others => <>))));
         Codec.Layering.Prefixed := False;
         return;
      end if;
      if Codec.Views /= null and then Kind in 1 | 2 | 5 then
         Codec.Extension := (if Codec.Views.Prefixed then Codec.Views.Prefix else (others => <>));
         Codec.Views.Prefixed := False;
      end if;
      Extract_RBSP (Codec, Data (Data'First + 1 .. Data'Last), 0, Source, Status);
      if Status /= Ok then
         return;
      end if;
      case Kind is
         when 2 =>
            Codec.Held := True;
            Codec.Held_Idc := Idc;
            Codec.Held_Info := Info;
            Codec.Held_Source := Source;
            Codec.Partitions := [others => (others => <>)];
         when 6 =>
            Read_Messages (Codec, Source);
         when 7 =>
            declare
               Item : Sequence_Parameters;
            begin
               Parse_SPS (Source, Item, Result);
               if Result.Kind = Fine then
                  if Codec.Sequences (Item.Id) /= Item then
                     Card.Forget_Parameters (Codec);
                  end if;
                  Codec.Sequences (Item.Id) := Item;
               end if;
            end;
            Fail (Env, Status, Result);
         when 8 =>
            declare
               Item : Picture_Parameters;
            begin
               Parse_PPS (Source, Codec.Sequences.all, Item, Result);
               if Result.Kind = Fine then
                  Keep_Explicit_Map (Codec, Source, Item, Status);
                  if Status /= Ok then
                     return;
                  end if;
                  if Codec.Picture_Sets (Item.Id) /= Item then
                     Card.Forget_Parameters (Codec);
                  end if;
                  Codec.Picture_Sets (Item.Id) := Item;
               end if;
            end;
            Fail (Env, Status, Result);
         when others =>
            Decode_Slice_Unit (Codec, Env, Source, Kind, Idc, Data, Info, Sink, Status);
      end case;
   end Decode_Unit;

   --  Handle the NAL units of Data, which start codes separate (Annex B).
   procedure Decode_Byte_Stream
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Data   : Byte_Array;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      --  The first byte of the next start code prefix 00 00 01 at or after From, or Data'Last + 1.
      function Next_Code (From : Byte_Offset) return Byte_Offset is
         P : Byte_Offset := From;
      begin
         while P + 2 <= Data'Last loop
            if Data (P + 2) > 1 then
               P := P + 3;
            elsif Data (P) = 0 and then Data (P + 1) = 0 and then Data (P + 2) = 1 then
               return P;
            else
               P := P + 1;
            end if;
         end loop;
         return Data'Last + 1;
      end Next_Code;

      First : Byte_Offset := Next_Code (Data'First);
      Stop  : Byte_Offset;
      Last  : Byte_Offset;
   begin
      Status := Ok;
      if First > Data'Last then
         Fail (Env, Status, Codec_Bad_Bitstream, "no NAL unit in the packet");
         return;
      end if;
      while Status = Ok and then First <= Data'Last loop
         First := First + 3;
         Stop := Next_Code (First);
         Last := Stop - 1;
         while Last >= First and then Data (Last) = 0 loop
            Last := Last - 1;
         end loop;
         if Last >= First then
            Decode_Unit (Codec, Env, Data (First .. Last), Info, Sink, Status);
         end if;
         First := Stop;
      end loop;
   end Decode_Byte_Stream;

   procedure Decode_Prefixed
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Data   : Byte_Array;
      Prefix : Positive;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      First : Byte_Offset := Data'First;
      Size  : Natural_64;
   begin
      Status := Ok;
      while Status = Ok and then First <= Data'Last loop
         Size := 0;
         if Data'Last - First + 1 < Byte_Offset (Prefix) then
            Fail (Env, Status, Codec_Bad_Bitstream, "NAL unit length cut short");
            return;
         end if;
         for I in 1 .. Prefix loop
            Size := Size * 256 + Natural_64 (Data (First));
            First := First + 1;
         end loop;
         if Size > Natural_64 (Data'Last - First + 1) then
            Fail (Env, Status, Codec_Bad_Bitstream, "NAL unit longer than its packet");
            return;
         end if;
         if Size > 0 then
            Decode_Unit (Codec, Env, Data (First .. First + Byte_Offset (Size) - 1), Info, Sink, Status);
         end if;
         First := First + Byte_Offset (Size);
      end loop;
   end Decode_Prefixed;

   ---------------------------------------------------------------------------------------------------------------
   --  The decoder.

   type Null_Sink is new Frame_Sink with null record;
   overriding procedure Emit (Sink : in out Null_Sink; Item : Videolib.Frames.Frame) is null;

   --  Read the AVCDecoderConfigurationRecord (ISO/IEC 14496-15) of the track.
   procedure Read_Configuration (Codec : in out AVC_Decoder; Env : in out Environment; Status : out Status_Code) is
      Size  : constant Natural := Natural (Codec.Track.Codec_Private.Length);
      Data  : Byte_Array (1 .. Byte_Offset (Size));
      Place : Byte_Offset := 7;
      Sink  : Null_Sink;

      procedure Read_Sets (Count : Natural; Kind : Natural) is
         Length : Byte_Offset;
      begin
         for I in 1 .. Count loop
            if Place + 1 > Data'Last then
               Fail (Env, Status, Codec_Bad_Configuration, "configuration record cut short");
               return;
            end if;
            Length := Byte_Offset (Data (Place)) * 256 + Byte_Offset (Data (Place + 1));
            Place := Place + 2;
            if Length = 0 or else Length > Data'Last - Place + 1
              or else (Natural (Data (Place)) mod 32 /= Kind
                       and then not (Kind = 15 and then Natural (Data (Place)) mod 32 = 7))
            then
               Fail (Env, Status, Codec_Bad_Configuration, "invalid parameter set in the configuration record");
               return;
            end if;
            Decode_Unit (Codec, Env, Data (Place .. Place + Length - 1), (others => <>), Sink, Status);
            if Status /= Ok then
               return;
            end if;
            Place := Place + Length;
         end loop;
      end Read_Sets;
   begin
      Status := Ok;
      for I in Data'Range loop
         Data (I) := Codec.Track.Codec_Private (Natural (I) - 1);
      end loop;
      if Size >= 4 and then Data (1) = 0 and then Data (2) = 0 then
         --  Parameter sets with start codes, as some AVI files carry them.
         Decode_Byte_Stream (Codec, Env, Data, (others => <>), Sink, Status);
         return;
      elsif Size < 7 or else Data (1) /= 1 then
         Fail (Env, Status, Codec_Bad_Configuration, "invalid configuration record");
         return;
      end if;
      Codec.Length_Size := Natural (Data (5)) mod 4 + 1;
      if Codec.Length_Size = 3 then
         Fail (Env, Status, Codec_Bad_Configuration, "invalid NAL unit length size");
         return;
      end if;
      Read_Sets (Natural (Data (6)) mod 32, 7);
      if Status = Ok then
         if Place > Data'Last then
            Fail (Env, Status, Codec_Bad_Configuration, "configuration record cut short");
            return;
         end if;
         Place := Place + 1;
         Read_Sets (Natural (Data (Place - 1)), 8);
      end if;
      if Status = Ok then
         --  The MVCDecoderConfigurationRecord behind it, as the box mvcC, tells of the other views, and the
         --  SVCDecoderConfigurationRecord in the box svcC, which has the same layout, of the higher layers.
         for At_Name in Place + 4 .. Data'Last - 10 loop
            if Ada.Streams."="
                 (Data (At_Name .. At_Name + 3),
                  [(if Codec.Views = null then 16#73# else Data (At_Name)), 16#76#, 16#63#, 16#43#])
              and then Data (At_Name) in 16#6D# | 16#73# and then Data (At_Name + 4) = 1
            then
               Place := At_Name + 10;
               Read_Sets (Natural (Data (Place - 1)) mod 128, 15);
               if Status = Ok and then Place <= Data'Last then
                  Place := Place + 1;
                  Read_Sets (Natural (Data (Place - 1)), 8);
               end if;
               exit;
            end if;
         end loop;
      end if;
   end Read_Configuration;

   overriding procedure Configure
     (Codec  : in out AVC_Decoder;
      Track  : Videolib.Tracks.Track_Info;
      Env    : in out Environment;
      Status : out Status_Code)
   is
      Bytes : constant Byte_Count :=
        Byte_Count (SPS_Table'Max_Size_In_Storage_Elements) + Byte_Count (PPS_Table'Max_Size_In_Storage_Elements);
   begin
      if Track.Codec /= Videolib.AVC then
         Status := Invalid_Argument;
         return;
      end if;
      Release_Storage (Codec);
      Codec.Track := Track;
      Codec.Account := Env.Account;
      Codec.Workers := Env.Pool;
      Codec.Length_Size := 0;
      if Byte_Count (Track.Codec_Private.Length) > Env.Bounds.Max_Metadata_Field then
         Fail (Env, Status, Codec_Bad_Configuration, "configuration record exceeds the limit", Over_Limit);
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Table_Bytes := Bytes;
      Codec.Sequences := new SPS_Table;
      Codec.Picture_Sets := new PPS_Table;
      if Env.Layers.Views = Videolib.Layers.All_Views then
         if Env.Card = Videolib.Cards.Require then
            Fail (Env, Status, Codec_Card_Not_Used, "the graphics card decodes only the base view",
                  Unsupported_Feature);
            Release_Storage (Codec);
            return;
         elsif Env.Card = Videolib.Cards.Prefer then
            Env.Card := Videolib.Cards.Off;
            Add (Env.Diagnostics, Codec_Card_Not_Used, Videolib.Diagnostics.Information,
                 Detail => "AVC: the graphics card decodes only the base view");
         end if;
         Memory_Budget.Reserve (Codec.Account, Group_Bytes, Status);
         if Status /= Ok then
            Release_Storage (Codec);
            return;
         end if;
         Codec.Views := new View_Group;
         Codec.Views.Sets := new SPS_Table;
         Codec.Views.Base := Codec'Unchecked_Access;
      end if;
      if not Track.Codec_Private.Is_Empty then
         Read_Configuration (Codec, Env, Status);
      end if;
      --  Refuse at once what the first set of the configuration asks for in vain.
      if Status = Ok then
         for S of Codec.Sequences.all loop
            if S.Valid then
               Fail (Env, Status, S.Verdict);
               exit;
            end if;
         end loop;
      end if;
      if Status = Ok then
         for P of Codec.Picture_Sets.all loop
            if P.Valid then
               Fail (Env, Status, P.Verdict);
               exit;
            end if;
         end loop;
      end if;
      if Status = Ok and then Env.Card = Videolib.Cards.Require then
         --  Refuse at once what the card does not decode, as far as the configuration tells.
         for S of Codec.Sequences.all loop
            if S.Valid then
               Try_Card (Codec, Env, S, Status);
               if Status = Ok then
                  Codec.Active := S;
               end if;
               exit;
            end if;
         end loop;
      end if;
      if Status /= Ok then
         Release_Storage (Codec);
      end if;
   exception
      when Storage_Error =>
         Release_Storage (Codec);
         Status := Out_Of_Memory;
   end Configure;

   --  The card failed: go on without it at the next picture that decoding can start with.
   procedure Give_Up_Card (Codec : in out AVC_Decoder; Env : in out Environment; Status : in out Status_Code) is
      Required : constant Boolean := Env.Card = Videolib.Cards.Require;
   begin
      Clear_State (Codec);
      Leave_Card (Codec, Env);
      Codec.Card_Broken := False;
      Codec.Card_Given_Up := True;
      Codec.Recovering := True;
      if Required then
         Fail (Env, Status, Codec_Card_Lost, "the graphics card stopped working", Io_Error);
      else
         Add (Env.Diagnostics, Codec_Card_Lost, Videolib.Diagnostics.Warning,
              Detail => "decoding goes on without the graphics card");
      end if;
   end Give_Up_Card;

   overriding procedure Decode
     (Codec  : in out AVC_Decoder;
      Item   : Videolib.Packets.Packet;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Info        : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item);
      Payload     : Buffers.Shared_Buffer;
      First, Last : Byte_Offset;
      Prefix      : Natural;
   begin
      Packet_Bridge.Storage_Of (Item, Payload, First, Last);
      if Buffers.Is_Null (Payload) or else Last < First then
         Fail (Env, Status, Codec_Bad_Bitstream, "empty packet");
         return;
      end if;
      if Videolib.Packets.Has_Side_Data (Item)
        and then Videolib.Packets.Side_Data_Id (Item) = Videolib.Packets.New_Headers
      then
         --  Another configuration from here on (Flash video): its parameter sets join those there are, and hold from
         --  the key picture that follows.
         Codec.Track.Codec_Private.Clear;
         for B of Videolib.Packets.Side_Data (Item) loop
            Codec.Track.Codec_Private.Append (B);
         end loop;
         Read_Configuration (Codec, Env, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      if Codec.Views /= null then
         Codec.Views.Unit := Codec.Views.Unit + 1;
         Codec.Views.Prefixed := False;
      end if;
      Prefix :=
        (case Info.Framing is
            when Videolib.Packets.Unframed          => Codec.Length_Size,
            when Videolib.Packets.Annex_B           => 0,
            when Videolib.Packets.Length_Prefixed_1 => 1,
            when Videolib.Packets.Length_Prefixed_2 => 2,
            when Videolib.Packets.Length_Prefixed_4 => 4);
      if Prefix = 0 then
         Decode_Byte_Stream (Codec, Env, Payload.Data (First .. Last), Info, Sink, Status);
      else
         Decode_Prefixed (Codec, Env, Payload.Data (First .. Last), Prefix, Info, Sink, Status);
      end if;
      if Status = Ok then
         Decode_Held (Codec, Env, Sink, Status);
      end if;
      Codec.Held := False;
      if Codec.Layering /= null then
         if Status = Ok and then not Codec.Layering.Units.Is_Empty then
            Decode_Layers (Codec, Env, Payload.Data (First .. Last), Info, Sink, Status);
         end if;
         Codec.Layering.Units.Clear;
         Codec.Layering.Prefixed := False;
      end if;
      if Status = Ok and then Codec.Current /= No_Picture then
         Finish_Picture (Codec, Env, Sink, Status);
      end if;
      if Codec.Card_Broken then
         Give_Up_Card (Codec, Env, Status);
      end if;
      if Status = Ok and then Codec.Views /= null then
         Finish_Views (Codec, Env, Sink, Status);
         if Status = Ok then
            Deliver (Codec, Sink, Final => False);
         end if;
      end if;
      if Status /= Ok then
         Abandon_Picture (Codec);
         if Codec.Views /= null then
            for D of Codec.Views.Decoders loop
               if D /= null then
                  Abandon_Picture (D.all);
               end if;
            end loop;
         end if;
         if Codec.Layering /= null then
            for D of Codec.Layering.Decoders loop
               if D /= null then
                  Abandon_Picture (D.all);
               end if;
            end loop;
         end if;
      end if;
   end Decode;

   overriding procedure Flush
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Release_Pending (Codec, Env, Sink, Status);
      if Status = Ok then
         Output_All (Codec, Env, Sink, Status);
      end if;
      if Codec.Layering /= null and then Codec.Layering.Target >= 0 and then Status = Ok then
         Release_Pending (Codec.Layering.Decoders (Codec.Layering.Target).all, Env, Sink, Status);
         if Status = Ok then
            Output_All (Codec.Layering.Decoders (Codec.Layering.Target).all, Env, Sink, Status);
         end if;
      end if;
      if Codec.Views /= null then
         for D of Codec.Views.Decoders loop
            if D /= null and then Status = Ok then
               Release_Pending (D.all, Env, Sink, Status);
               if Status = Ok then
                  Output_All (D.all, Env, Sink, Status);
               end if;
            end if;
         end loop;
         if Status = Ok then
            Deliver (Codec, Sink, Final => True);
         end if;
      end if;
   end Flush;

   overriding procedure Reset (Codec : in out AVC_Decoder; Env : in out Environment) is
   begin
      Clear_Views (Codec);
   end Reset;

   overriding procedure Close (Codec : in out AVC_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.AVC;

with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Diagnostics;
with Videolib.Frames;
with Videolib.Pixel_Formats;
with Videolib.Internal.Codecs.AVC_Entropy;
with Videolib.Internal.Codecs.AVC_Tables;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Row_Copies;

package body Videolib.Internal.Codecs.AVC is

   procedure Copy_Row is new Videolib.Internal.Row_Copies (Natural, Unsigned_8, Pixel_Array);

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;
   use type Videolib.Packets.Payload_Framing;
   use Videolib.Diagnostics;

   procedure Free is new Ada.Unchecked_Deallocation (Pixel_Array, Pixel_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Motion_Array, Motion_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Macroblock_Array, Macroblock_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Context_Array, Context_Access);
   procedure Free is new Ada.Unchecked_Deallocation (SPS_Table, SPS_Table_Access);
   procedure Free is new Ada.Unchecked_Deallocation (PPS_Table, PPS_Table_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Buffers.Byte_Array_Access);

   Output_Alignment : constant := 16;

   --  QPc as a function of qPI (Table 8-15).
   type Quantiser_Map is array (Natural range 0 .. 51) of Natural range 0 .. 39;
   Chroma_Quantiser : constant Quantiser_Map :=
     [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29,
      29, 30, 31, 32, 32, 33, 34, 34, 35, 35, 36, 36, 37, 37, 37, 38, 38, 38, 39, 39, 39, 39];

   type Reference_Lists is array (List_Id, Reference_Index) of Picture_Count;

   --  Decode the macroblocks of one slice into the current picture; Codec.Next_MB is where it ends.
   procedure Decode_Slice
     (Codec  : in out AVC_Decoder;
      Source : in out Bit_Source;
      Header : Slice_Header;
      Lists  : Reference_Lists;
      Result : out Outcome) is separate;

   --  Filter the edges of macroblocks First .. Last of a row of the current picture (8.7). Those before First
   --  must be done, and in the row above those up to Last + 1.
   procedure Deblock_Row (Codec : AVC_Decoder; Row, First, Last : Natural) is separate;

   --  Filter the whole picture, on the worker tasks when there are any. The rows follow each other at a
   --  distance of one macroblock, which gives the order that clause 8.7 asks for.
   procedure Deblock_Picture (Codec : AVC_Decoder) is
      use type Worker_Pools.Pool_Access;
      Width : constant Positive := Codec.Active.Width_MBs;
      Rows  : constant Positive := Codec.Active.Height_MBs;
      Step  : constant := 8;
   begin
      if (for all MB of Codec.Macroblocks.all => MB.Filter = 1) then
         return;
      elsif Codec.Workers = null or else Worker_Pools.Helpers (Codec.Workers.all) = 0 then
         for Row in 0 .. Rows - 1 loop
            Deblock_Row (Codec, Row, 0, Width - 1);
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
               Deblock_Row (Codec, Part, First, Last);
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

   procedure Free_Picture (Codec : in out AVC_Decoder; Index : Picture_Index) is
      Pic : Picture renames Codec.Pool (Index);
   begin
      for P of Pic.Planes loop
         Free (P.Data);
      end loop;
      Free (Pic.Motions);
      if Pic.Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Pic.Bytes);
      end if;
      Pic := (others => <>);
   end Free_Picture;

   procedure Release_Grids (Codec : in out AVC_Decoder) is
   begin
      Free (Codec.Macroblocks);
      Free (Codec.Contexts);
      if Codec.Grid_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Grid_Bytes);
      end if;
      Codec.Grid_Bytes := 0;
   end Release_Grids;

   --  Forget all pictures and the position in the stream, but not the parameter sets.
   procedure Clear_State (Codec : in out AVC_Decoder) is
   begin
      for Pic of Codec.Pool loop
         Pic.Marking := Unused;
         Pic.Waiting := False;
      end loop;
      Codec.Current := No_Picture;
      Codec.Slices := 0;
      Codec.Next_MB := 0;
      Codec.Started := False;
      Codec.Open_Start := False;
      Codec.Dropping := False;
      Codec.Previous_Reference_Num := 0;
      Codec.Previous_Num := 0;
      Codec.Previous_Offset := 0;
      Codec.Previous_MSB := 0;
      Codec.Previous_LSB := 0;
      Codec.Max_Long_Index := -1;
   end Clear_State;

   procedure Release_Storage (Codec : in out AVC_Decoder) is
   begin
      Clear_State (Codec);
      for Index in Picture_Index loop
         Free_Picture (Codec, Index);
      end loop;
      Release_Grids (Codec);
      Free (Codec.Sequences);
      Free (Codec.Picture_Sets);
      if Codec.Table_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.Table_Bytes);
      end if;
      Codec.Table_Bytes := 0;
      Free (Codec.RBSP);
      if Codec.RBSP_Bytes > 0 then
         Memory_Budget.Release (Codec.Account, Codec.RBSP_Bytes);
      end if;
      Codec.RBSP_Bytes := 0;
      Codec.Active := (others => <>);
   end Release_Storage;

   --  Make sure that a picture has storage for the active sequence.
   procedure Prepare_Picture (Codec : in out AVC_Decoder; Index : Picture_Index; Status : out Status_Code) is
      Pic    : Picture renames Codec.Pool (Index);
      MBs    : constant Positive := Codec.Active.Width_MBs * Codec.Active.Height_MBs;
      Stride : constant Positive := Codec.Active.Width_MBs * 16;
      Bytes  : constant Byte_Count :=
        Byte_Count (MBs) * (384 + Byte_Count (Motion'Max_Size_In_Storage_Elements));
   begin
      Status := Ok;
      if Pic.Motions /= null then
         return;
      end if;
      Memory_Budget.Reserve (Codec.Account, Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      Pic.Bytes := Bytes;
      Pic.Planes (0) := (Data => new Pixel_Array'(0 .. MBs * 256 - 1 => 0), Stride => Stride);
      for P in Plane_Index range 1 .. 2 loop
         Pic.Planes (P) := (Data => new Pixel_Array'(0 .. MBs * 64 - 1 => 0), Stride => Stride / 2);
      end loop;
      Pic.Motions := new Motion_Array (0 .. MBs - 1);
   exception
      when Storage_Error =>
         Free_Picture (Codec, Index);
         Status := Out_Of_Memory;
   end Prepare_Picture;

   ---------------------------------------------------------------------------------------------------------------
   --  Output (clause C.4).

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
   begin
      Compute_Layout (YUV420_8, Visible_Width, Visible_Height, 8, Output_Alignment, Output, Status);
      if Status /= Ok then
         return;
      end if;
      Buffers.Allocate (Storage, Env.Account, Output.Total_Bytes, Status);
      if Status /= Ok then
         return;
      end if;
      declare
         Target : Byte_Array renames Storage.Data.all;
      begin
         for P in Plane_Index loop
            declare
               Source : Plane renames Pic.Planes (P);
               O      : constant Plane_Layout := Output.Planes (Plane_Number (P + 1));
               Scale  : constant Positive := (if P = 0 then 1 else 2);
            begin
               for Row in 0 .. O.Height - 1 loop
                  declare
                     To   : constant Byte_Offset := 1 + Byte_Offset (O.Offset + Byte_Count (Row) * O.Stride);
                     From : constant Natural :=
                       (Row + SPS.Crop_Top / Scale) * Source.Stride + SPS.Crop_Left / Scale;
                  begin
                     Copy_Row (Source.Data (From .. From + O.Width - 1),
                               Target (To .. To + Byte_Offset (O.Width) - 1));
                  end;
               end loop;
            end;
         end loop;
      end;
      --  Without presentation times (AVI) the decoding times of the waiting pictures are given out in order.
      if not Pic.Info.PTS.Known and then Pic.Info.DTS.Known then
         declare
            First : Picture_Index := Index;
            Own   : constant Videolib.Packets.Packet_Info := Pic.Info;
            Taken : Videolib.Packets.Packet_Info;
         begin
            for I in Picture_Index loop
               if Codec.Pool (I).Waiting and then not Codec.Pool (I).Info.PTS.Known
                 and then Codec.Pool (I).Info.DTS.Known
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
         Info.PTS := (if Pic.Info.PTS.Known then Pic.Info.PTS else Pic.Info.DTS);
         Info.Duration := Pic.Info.Duration;
         Info.Time_Base := Pic.Info.Time_Base;
         Info.Keyframe := Pic.Key;
         Sink.Emit (Frame_Bridge.Make (Info, Storage));
      end;
      Status := Ok;
   end Emit_Picture;

   function Waiting_Count (Codec : AVC_Decoder) return Natural is
     ([for Pic of Codec.Pool => (if Pic.Waiting then 1 else 0)]'Reduce ("+", 0));

   function Stored_Count (Codec : AVC_Decoder) return Natural is
     ([for Pic of Codec.Pool => (if Pic.Waiting or else Pic.Marking /= Unused then 1 else 0)]'Reduce ("+", 0));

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
           and then (First = No_Picture or else Codec.Pool (I).POC < Codec.Pool (First).POC)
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

   --  Set Codec.POC_MSB, Frame_Num_Offset, and the order counts of the frame with this header.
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
         if Pic.Marking = Short_Term then
            Pic.Frame_Num_Wrap :=
              (if Pic.Frame_Num > Frame_Num then Pic.Frame_Num - 2 ** Codec.Active.Frame_Num_Bits
               else Pic.Frame_Num);
         end if;
      end loop;
   end Number_Frames;

   --  The sliding window (8.2.5.3), which also bounds the references of a stream that marks too many.
   procedure Slide_Window (Codec : in out AVC_Decoder) is
      Limit : constant Positive := Integer'Max (1, Codec.Active.Max_References);
      Count : Natural;
      First : Picture_Count;
   begin
      loop
         Count := 0;
         First := No_Picture;
         for I in Picture_Index loop
            if I /= Codec.Current and then Codec.Pool (I).Marking /= Unused then
               Count := Count + 1;
               if Codec.Pool (I).Marking = Short_Term
                 and then (First = No_Picture
                           or else Codec.Pool (I).Frame_Num_Wrap < Codec.Pool (First).Frame_Num_Wrap)
               then
                  First := I;
               end if;
            end if;
         end loop;
         exit when Count < Limit;
         if First = No_Picture then
            --  Only long-term pictures are left: the highest index goes.
            for I in Picture_Index loop
               if I /= Codec.Current and then Codec.Pool (I).Marking = Long_Term
                 and then (First = No_Picture or else Codec.Pool (I).Long_Index > Codec.Pool (First).Long_Index)
               then
                  First := I;
               end if;
            end loop;
         end if;
         Codec.Pool (First).Marking := Unused;
      end loop;
   end Slide_Window;

   --  Mark the current picture, a reference, and the others as its header says. Reset is set by
   --  memory_management_control_operation 5.
   procedure Mark_References (Codec : in out AVC_Decoder; Reset : out Boolean) is
      H   : Slice_Header renames Codec.Header;
      Pic : Picture renames Codec.Pool (Codec.Current);

      procedure Free_Long_Index (Index : Natural) is
      begin
         for I in Picture_Index loop
            if I /= Codec.Current and then Codec.Pool (I).Marking = Long_Term
              and then Codec.Pool (I).Long_Index = Index
            then
               Codec.Pool (I).Marking := Unused;
            end if;
         end loop;
      end Free_Long_Index;

      function Located (Kind : Reference_Marking; Number : Integer) return Picture_Count is
      begin
         for I in Picture_Index loop
            if I /= Codec.Current and then Codec.Pool (I).Marking = Kind
              and then (if Kind = Short_Term then Codec.Pool (I).Frame_Num_Wrap else Codec.Pool (I).Long_Index)
                         = Number
            then
               return I;
            end if;
         end loop;
         return No_Picture;
      end Located;

      Which : Picture_Count;
      Own   : Reference_Marking := Short_Term;
   begin
      Reset := False;
      if H.IDR then
         if H.Long_Term then
            Pic.Marking := Long_Term;
            Pic.Long_Index := 0;
            Codec.Max_Long_Index := 0;
         else
            Pic.Marking := Short_Term;
            Codec.Max_Long_Index := -1;
         end if;
         return;
      end if;
      if H.Adaptive_Marking then
         for C of H.Marking (1 .. H.Marking_Count) loop
            case C.Operation is
               when 1 | 3 =>
                  Which := (if C.Value < 2 ** 17 then Located (Short_Term, H.Frame_Num - C.Value - 1)
                            else No_Picture);
                  if C.Operation = 3 then
                     --  The index may be that of the same picture only if it is long-term already.
                     Free_Long_Index (C.Long_Idx);
                  end if;
                  if Which /= No_Picture then
                     if C.Operation = 1 then
                        Codec.Pool (Which).Marking := Unused;
                     else
                        Codec.Pool (Which).Marking := Long_Term;
                        Codec.Pool (Which).Long_Index := C.Long_Idx;
                     end if;
                  end if;
               when 2 =>
                  Free_Long_Index (C.Value);
               when 4 =>
                  Codec.Max_Long_Index := C.Value - 1;
                  for I in Picture_Index loop
                     if I /= Codec.Current and then Codec.Pool (I).Marking = Long_Term
                       and then Codec.Pool (I).Long_Index > Codec.Max_Long_Index
                     then
                        Codec.Pool (I).Marking := Unused;
                     end if;
                  end loop;
               when 5 =>
                  for I in Picture_Index loop
                     if I /= Codec.Current then
                        Codec.Pool (I).Marking := Unused;
                     end if;
                  end loop;
                  Codec.Max_Long_Index := -1;
                  Reset := True;
               when 6 =>
                  Free_Long_Index (C.Long_Idx);
                  Own := Long_Term;
                  Pic.Long_Index := C.Long_Idx;
               when 0 =>
                  null;
            end case;
         end loop;
      end if;
      Slide_Window (Codec);
      Pic.Marking := Own;
   end Mark_References;

   ---------------------------------------------------------------------------------------------------------------
   --  Reference lists (8.2.4).

   procedure Build_Lists
     (Codec : AVC_Decoder; Header : Slice_Header; Lists : out Reference_Lists; Result : out Outcome)
   is
      --  One entry more than the longest list (8-37).
      subtype Work_Index is Natural range 0 .. 32;
      type Work_List is array (Work_Index) of Picture_Count;
      type Order_Kind is (By_Number, By_Past, By_Future, By_Long_Index);

      Current_POC : constant Integer := Codec.Pool (Codec.Current).POC;

      --  Append the pictures that the order concerns, first the one that comes first.
      procedure Append (List : in out Work_List; Count : in out Natural; Order : Order_Kind) is
         Start : constant Natural := Count;

         function Belongs (Pic : Picture) return Boolean is
           (case Order is
               when By_Number     => Pic.Marking = Short_Term,
               when By_Long_Index => Pic.Marking = Long_Term,
               when others        =>
                 Pic.Marking = Short_Term
                 and then not (Pic.Non_Existing and then Codec.Active.POC_Type = 0)
                 and then (Pic.POC < Current_POC) = (Order = By_Past));

         function Rank (Pic : Picture) return Integer is
           (case Order is
               when By_Number     => -Pic.Frame_Num_Wrap,
               when By_Past       => -Pic.POC,
               when By_Future     => Pic.POC,
               when By_Long_Index => Pic.Long_Index);

         Place : Natural;
      begin
         for I in Picture_Index loop
            if I /= Codec.Current and then Belongs (Codec.Pool (I)) then
               Place := Count;
               while Place > Start and then Rank (Codec.Pool (List (Place - 1))) > Rank (Codec.Pool (I)) loop
                  List (Place) := List (Place - 1);
                  Place := Place - 1;
               end loop;
               List (Place) := I;
               Count := Count + 1;
            end if;
         end loop;
      end Append;

      List  : array (List_Id) of Work_List := [others => [others => No_Picture]];
      Count : array (List_Id) of Natural := [0, 0];
      Max_Num : constant Integer := 2 ** Codec.Active.Frame_Num_Bits;
   begin
      Result := (others => <>);
      Lists := [others => [others => No_Picture]];
      if Header.Kind = I_Slice then
         return;
      elsif Header.Kind = P_Slice then
         Append (List (0), Count (0), By_Number);
         Append (List (0), Count (0), By_Long_Index);
      else
         Append (List (0), Count (0), By_Past);
         Append (List (0), Count (0), By_Future);
         Append (List (0), Count (0), By_Long_Index);
         Append (List (1), Count (1), By_Future);
         Append (List (1), Count (1), By_Past);
         Append (List (1), Count (1), By_Long_Index);
         if Count (1) > 1 and then List (0) = List (1) then
            List (1) (0) := List (0) (1);
            List (1) (1) := List (0) (0);
         end if;
      end if;

      for L in 0 .. (if Header.Kind = B_Slice then 1 else 0) loop
         for I in Header.Active (L) .. 32 loop
            List (L) (I) := No_Picture;
         end loop;
         declare
            Changes : List_Changes renames Header.Changes (L);
            Number  : Integer := Header.Frame_Num;
            Place   : Natural := 0;
            Which   : Picture_Count;
            Next    : Natural;
            Wanted  : Integer;
         begin
            for C of Changes.Commands (1 .. Changes.Count) loop
               if Place >= Header.Active (L) then
                  Result := Failure (Malformed, "more reference list changes than entries");
                  return;
               end if;
               Which := No_Picture;
               if C.Operation = 2 then
                  for I in Picture_Index loop
                     if I /= Codec.Current and then Codec.Pool (I).Marking = Long_Term
                       and then Codec.Pool (I).Long_Index = C.Value
                     then
                        Which := I;
                     end if;
                  end loop;
               else
                  if C.Value >= Max_Num then
                     Result := Failure (Malformed, "picture number difference out of range");
                     return;
                  end if;
                  Number := (Number + (if C.Operation = 0 then -(C.Value + 1) else C.Value + 1)) mod Max_Num;
                  Wanted := (if Number > Header.Frame_Num then Number - Max_Num else Number);
                  for I in Picture_Index loop
                     if I /= Codec.Current and then Codec.Pool (I).Marking = Short_Term
                       and then Codec.Pool (I).Frame_Num_Wrap = Wanted
                     then
                        Which := I;
                     end if;
                  end loop;
               end if;
               if Which = No_Picture then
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

   --  Take an unused picture for the current one.
   procedure Take_Picture (Codec : in out AVC_Decoder) is
   begin
      Codec.Current := No_Picture;
      for I in Picture_Index loop
         if Codec.Pool (I).Marking = Unused and then not Codec.Pool (I).Waiting then
            Codec.Current := I;
            Codec.Next_Identity := (if Codec.Next_Identity = Integer_32'Last then 0 else Codec.Next_Identity + 1);
            Codec.Pool (I).Identity := Codec.Next_Identity;
            Codec.Pool (I).Non_Existing := False;
            Codec.Pool (I).Key := False;
            return;
         end if;
      end loop;
   end Take_Picture;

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
      if Codec.Macroblocks = null or else Next.Width_MBs /= Codec.Active.Width_MBs
        or else Next.Height_MBs /= Codec.Active.Height_MBs
      then
         Output_All (Codec, Env, Sink, Status);
         if Status /= Ok then
            return;
         end if;
         for I in Picture_Index loop
            Free_Picture (Codec, I);
         end loop;
         Release_Grids (Codec);
         declare
            Bytes : constant Byte_Count :=
              Byte_Count (MBs) * Byte_Count (Macroblock'Max_Size_In_Storage_Elements
                                             + Coding_Context'Max_Size_In_Storage_Elements);
         begin
            Memory_Budget.Reserve (Codec.Account, Bytes, Status);
            if Status /= Ok then
               return;
            end if;
            Codec.Grid_Bytes := Bytes;
            Codec.Macroblocks := new Macroblock_Array (0 .. MBs - 1);
            Codec.Contexts := new Context_Array (0 .. MBs - 1);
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
            Pic.POC := 0;
            if Codec.Active.POC_Type /= 0 then
               Count_Order (Codec, Header, Top, Bottom, Good);
               Pic.POC := Integer'Min (Top, Bottom);
               Codec.Previous_Offset := Codec.Frame_Num_Offset;
            end if;
            Number_Frames (Codec, Number);
            Slide_Window (Codec);
            Pic.Marking := Short_Term;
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
   begin
      Status := Ok;
      if Header.IDR or else Fresh then
         if not Header.IDR and then Header.Kind /= I_Slice then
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
        (Env.Work, Natural_64 (Codec.Active.Width_MBs) * Natural_64 (Codec.Active.Height_MBs) * 768, Status);
      if Status /= Ok then
         return;
      end if;

      Count_Order (Codec, Header, Top, Bottom, Good);
      if not Good then
         Fail (Env, Status, Codec_Bad_Bitstream, "picture order count out of range");
         return;
      end if;
      Take_Picture (Codec);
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
         Pic.POC := Integer'Min (Top, Bottom);
         Pic.Frame_Num := Header.Frame_Num;
         Pic.Frame_Num_Wrap := Header.Frame_Num;
         Pic.Key := Header.IDR or else Fresh;
         Pic.Info := Info;
      end;
      Codec.Bottom_Delta := Bottom - Top;
      if Fresh and then not Header.IDR then
         Codec.Start_POC := Codec.Pool (Codec.Current).POC;
      end if;
      Codec.Dropping := Codec.Open_Start and then Codec.Pool (Codec.Current).POC < Codec.Start_POC;
      Number_Frames (Codec, Header.Frame_Num);
      Codec.Header := Header;
      Codec.Slices := 0;
      Codec.Next_MB := 0;
      for MB of Codec.Macroblocks.all loop
         MB.Slice := 0;
      end loop;
      Codec.Started := True;
   end Start_Picture;

   --  Filter, mark, store and output the picture whose slices are decoded.
   procedure Finish_Picture
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Pic   : Picture renames Codec.Pool (Codec.Current);
      H     : Slice_Header renames Codec.Header;
      Reset : Boolean := False;
      Top   : Integer;
   begin
      Status := Ok;
      if Codec.Dropping then
         Pic.Non_Existing := True;
      else
         if Codec.Next_MB /= Codec.Active.Width_MBs * Codec.Active.Height_MBs then
            Codec.Current := No_Picture;
            Fail (Env, Status, Codec_Bad_Bitstream, "picture without all of its macroblocks");
            return;
         end if;
         Deblock_Picture (Codec);
      end if;

      if H.Reference_Idc /= 0 then
         Mark_References (Codec, Reset);
      end if;
      Top := Pic.POC + (if Codec.Bottom_Delta < 0 then -Codec.Bottom_Delta else 0);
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
         Top := Top - Pic.POC;
         Pic.POC := 0;
         Pic.Frame_Num := 0;
         Pic.Frame_Num_Wrap := 0;
         Codec.Previous_Num := 0;
         Codec.Previous_Offset := 0;
         Codec.Previous_Reference_Num := 0;
         Codec.Previous_MSB := 0;
         Codec.Previous_LSB := Top;
         Codec.Open_Start := False;
      end if;
      Pic.Waiting := not Codec.Dropping;
      Codec.Current := No_Picture;
      if Status = Ok then
         Make_Room (Codec, Env, Sink, Status);
      end if;
   end Finish_Picture;

   --  Give up the picture in progress.
   procedure Abandon_Picture (Codec : in out AVC_Decoder) is
   begin
      if Codec.Current /= No_Picture then
         Codec.Pool (Codec.Current).Marking := Unused;
         Codec.Pool (Codec.Current).Waiting := False;
         Codec.Current := No_Picture;
      end if;
   end Abandon_Picture;

   procedure Decode_Slice_Unit
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Source : in out Bit_Source;
      Kind   : Natural;
      Idc    : Natural;
      Info   : Videolib.Packets.Packet_Info;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code)
   is
      Header : Slice_Header;
      Result : Outcome;
      Lists  : Reference_Lists;
   begin
      Parse_Slice_Header
        (Source, Kind = 5, Idc, Codec.Sequences.all, Codec.Picture_Sets.all, Header, Result);
      if Result.Kind /= Fine then
         Fail (Env, Status, Result);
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
         if Status /= Ok then
            return;
         end if;
      end if;
      Status := Ok;
      if Codec.Dropping then
         return;
      elsif Header.First_MB /= Codec.Next_MB then
         if Codec.Active.Profile = 66 then
            Fail (Env, Status, Codec_Unsupported_Tool, "slices in arbitrary order", Unsupported_Feature);
         else
            Fail (Env, Status, Codec_Bad_Bitstream, "a slice is missing or out of order");
         end if;
         return;
      end if;
      Work_Budget.Check (Env.Work, Status);
      if Status /= Ok then
         return;
      end if;
      Codec.Slices := Codec.Slices + 1;
      Build_Lists (Codec, Header, Lists, Result);
      if Result.Kind = Fine then
         Decode_Slice (Codec, Source, Header, Lists, Result);
      end if;
      Fail (Env, Status, Result);
   end Decode_Slice_Unit;

   ---------------------------------------------------------------------------------------------------------------
   --  NAL units.

   --  Copy the NAL unit payload Data (First .. Last) without emulation prevention bytes (7.3.1).
   procedure Extract_RBSP
     (Codec       : in out AVC_Decoder;
      Data        : Byte_Array;
      Source      : out Bit_Source;
      Status      : out Status_Code)
   is
      Needed : constant Byte_Count := Byte_Count (Data'Length) + AVC_Syntax.Padding;
      Zeros  : Natural := 0;
      Size   : Byte_Offset := 0;
   begin
      Status := Ok;
      if Codec.RBSP = null or else Codec.RBSP'Length < Byte_Offset (Needed) then
         Free (Codec.RBSP);
         if Codec.RBSP_Bytes > 0 then
            Memory_Budget.Release (Codec.Account, Codec.RBSP_Bytes);
         end if;
         Codec.RBSP_Bytes := 0;
         Memory_Budget.Reserve (Codec.Account, Needed * 5 / 4, Status);
         if Status /= Ok then
            return;
         end if;
         Codec.RBSP_Bytes := Needed * 5 / 4;
         Codec.RBSP := new Byte_Array (1 .. Byte_Offset (Codec.RBSP_Bytes));
      end if;
      declare
         Target : Byte_Array renames Codec.RBSP.all;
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
      Source := AVC_Syntax.Open (Codec.RBSP, 1, Byte_Count (Size));
   exception
      when Storage_Error =>
         Memory_Budget.Release (Codec.Account, Codec.RBSP_Bytes);
         Codec.RBSP_Bytes := 0;
         Status := Out_Of_Memory;
   end Extract_RBSP;

   --  Handle one NAL unit with its header byte.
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
      elsif Kind in 2 .. 4 then
         Fail (Env, Status, Codec_Unsupported_Tool, "data partitioning", Unsupported_Feature);
         return;
      elsif Kind not in 1 | 5 | 7 | 8 then
         return;
      end if;
      Extract_RBSP (Codec, Data (Data'First + 1 .. Data'Last), Source, Status);
      if Status /= Ok then
         return;
      end if;
      case Kind is
         when 7 =>
            declare
               Item : Sequence_Parameters;
            begin
               Parse_SPS (Source, Item, Result);
               if Result.Kind = Fine then
                  Codec.Sequences (Item.Id) := Item;
               end if;
            end;
            Fail (Env, Status, Result);
         when 8 =>
            declare
               Item : Picture_Parameters;
            begin
               Parse_PPS (Source, Item, Result);
               if Result.Kind = Fine then
                  Codec.Picture_Sets (Item.Id) := Item;
               end if;
            end;
            Fail (Env, Status, Result);
         when others =>
            Decode_Slice_Unit (Codec, Env, Source, Kind, Idc, Info, Sink, Status);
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
              or else Natural (Data (Place)) mod 32 /= Kind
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
      if Status /= Ok then
         Release_Storage (Codec);
      end if;
   exception
      when Storage_Error =>
         Release_Storage (Codec);
         Status := Out_Of_Memory;
   end Configure;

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
      if Status = Ok and then Codec.Current /= No_Picture then
         Finish_Picture (Codec, Env, Sink, Status);
      end if;
      if Status /= Ok then
         Abandon_Picture (Codec);
      end if;
   end Decode;

   overriding procedure Flush
     (Codec  : in out AVC_Decoder;
      Env    : in out Environment;
      Sink   : in out Frame_Sink'Class;
      Status : out Status_Code) is
   begin
      Output_All (Codec, Env, Sink, Status);
   end Flush;

   overriding procedure Reset (Codec : in out AVC_Decoder; Env : in out Environment) is
   begin
      Clear_State (Codec);
   end Reset;

   overriding procedure Close (Codec : in out AVC_Decoder) is
   begin
      Release_Storage (Codec);
   end Close;

end Videolib.Internal.Codecs.AVC;

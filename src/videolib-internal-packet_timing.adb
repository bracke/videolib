with Ada.Unchecked_Deallocation;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Memory_Budget;

package body Videolib.Internal.Packet_Timing is

   use type Byte;

   package TS renames Videolib.Timestamps;

   procedure Free is new Ada.Unchecked_Deallocation (AVC_Pictures.Set_Store, Set_Access);

   --  A picture of MPEG-4 that is not coded, which stands for one that came early, has no more bytes.
   Placeholder_Bytes : constant := 19;

   --  How a picture lies among the others.
   --  @enum Reference Shown after the pictures that follow it and are not references.
   --  @enum Between Shown at once.
   --  @enum Ordered Its order count tells.
   --  @enum Unclear Nothing tells.
   type Position is (Reference, Between, Ordered, Unclear);

   overriding procedure Finalize (Item : in out Sequencer) is
   begin
      Free (Item.Sets);
   end Finalize;

   --  The first bytes of Data as the readers of headers want them.
   function Bits_Of
     (Item : in out Sequencer; Data : Byte_Array; Escaped : Boolean) return Codecs.MPEG4_Bits.Bit_Source
   is
      To      : Byte_Offset := 0;
      Zeros   : Natural := 0;
      Ignored : Status_Code;
   begin
      if Item.Plain.Is_Null then
         Buffers.Allocate (Item.Plain, Memory_Budget.Create (2 * Header_Bytes), Header_Bytes, Ignored);
      end if;
      for B of Data loop
         exit when To = Header_Bytes;
         if Escaped and then Zeros >= 2 and then B = 3 then
            Zeros := 0;
         else
            To := To + 1;
            Item.Plain.Data (To) := B;
            Zeros := (if B = 0 then Zeros + 1 else 0);
         end if;
      end loop;
      return (Data => Item.Plain.Data, First => 1, Last => To, others => <>);
   end Bits_Of;

   --  Read the headers of VC-1 in Data, up to that of its first frame, whose reading makes Good.
   procedure Read_VC1
     (Item : in out Sequencer; Data : Byte_Array; Frame : out Codecs.VC1_Headers.Frame_Header; Good : out Boolean)
   is
      use Codecs.VC1_Headers;
      use Codecs.MPEG4_Bits;
      From        : Byte_Offset := Data'First;
      First, Last : Byte_Offset;
      Found       : Boolean;
      Report      : Fault_Report;
   begin
      Frame := (others => <>);
      Good := False;
      Stream_Forms.Next_Unit (Data, From, First, Last, Found);
      if not Found or else First /= Data'First + 3 then
         --  The simple profiles have no start codes, and advanced pictures may do without the first one.
         if Item.Windows.Known then
            declare
               S : Bit_Source := Bits_Of (Item, Data, Escaped => Item.Windows.Profile = Advanced);
            begin
               Read_Start (S, Item.Windows, Frame, Good);
            end;
         end if;
         return;
      end if;
      while Found loop
         declare
            S : Bit_Source := Bits_Of (Item, Data (First + 1 .. Last), Escaped => True);
         begin
            if Data (First) = 16#0D# then
               if Item.Windows.Known then
                  Read_Start (S, Item.Windows, Frame, Good);
               end if;
               exit;
            elsif Data (First) = 16#0F# then
               Read_Sequence (S, Item.Windows, Report);
            elsif Data (First) = 16#0E# and then Item.Windows.Known then
               Read_Entry (S, Item.Windows, Report);
            end if;
         end;
         Stream_Forms.Next_Unit (Data, From, First, Last, Found);
      end loop;
   end Read_VC1;

   procedure Start (Item : in out Sequencer; Form : Stream_Forms.Form; Max_Packet : Byte_Count) is
      Setup : constant Byte_Array := Form.Setup.Data;
   begin
      Item.Codec := Form.Codec;
      Item.Unit_Length := Form.Unit_Length;
      Item.Max_Packet := Max_Packet;
      Item.Reorders := Form.Codec in AVC | HEVC | MPEG1_Video | MPEG2_Video | MPEG4_Part2 | VC1;
      Item.Finished := False;
      Item.Any := False;
      Item.Derive := False;
      Item.Rank := False;
      Item.Waiting.Clear;
      Item.Slots.Clear;
      Item.Period := 0;
      Item.Highest := 0;
      Item.Above := 0;
      Item.Low := 0;
      Item.Spare := Videolib.Packets.Null_Packet;
      Item.Has_Spare := False;
      Item.Held.Clear;
      Item.Held_Bytes := 0;
      Item.Sorted.Clear;
      Item.Settled := False;
      Item.Depth := 0;
      Item.Sent := 0;
      Item.Last := TS.Unknown;
      Item.Windows := (others => <>);
      Free (Item.Sets);
      if Item.Codec = AVC then
         Item.Sets := new AVC_Pictures.Set_Store;
         declare
            procedure Learn (Unit : Byte_Array) is
               Ignored_Id   : Natural;
               Ignored_Good : Boolean;
            begin
               if Unit (Unit'First) mod 32 in 7 | 15 then
                  AVC_Pictures.Read_Sequence_Set (Item.Sets.all, Unit, Ignored_Id, Ignored_Good);
               elsif Unit (Unit'First) mod 32 = 8 then
                  AVC_Pictures.Read_Picture_Set (Item.Sets.all, Unit, Ignored_Good);
               end if;
            end Learn;

            Ignored : Boolean;
         begin
            Stream_Forms.For_Sets (Setup, Learn'Access, Ignored);
         end;
      elsif Item.Codec = VC1 and then Setup'Length >= 4 then
         declare
            Ignored_Frame : Codecs.VC1_Headers.Frame_Header;
            Ignored_Good  : Boolean;
            Report        : Codecs.VC1_Headers.Fault_Report;
         begin
            if Setup'Length = 4 then
               declare
                  S : Codecs.MPEG4_Bits.Bit_Source := Bits_Of (Item, Setup, Escaped => False);
               begin
                  Codecs.VC1_Headers.Read_Structure (S, Item.Windows, Report);
               end;
            else
               Read_VC1 (Item, Setup, Ignored_Frame, Ignored_Good);
            end if;
         end;
      end if;
   end Start;

   --  The order count of clause 8.2.1.2, for pic_order_cnt_type 1. Where stays Unclear with offsets that no stream
   --  needs.
   procedure Count_By_Frames
     (Item  : in out Sequencer;
      Set   : AVC_Pictures.Sequence_Set;
      Slice : AVC_Pictures.Slice_Start;
      Order : in out Tick;
      Where : in out Position)
   is
      Most  : constant := 2 ** 20;
      Frame : constant Tick := Tick (Slice.Frame);
      Place : Tick := 0;
      Cycle : Tick := 0;
      Count : Tick := 0;

      function Fits (Value : Integer) return Boolean is (Value in -Most .. Most);
   begin
      if not Fits (Set.Order_Between) or else not Fits (Set.Order_Below) or else not Fits (Slice.Order_0)
        or else not Fits (Slice.Order_1)
        or else (for some I in 1 .. Set.Order_Count => not Fits (Set.Order_Offsets (I)))
      then
         return;
      end if;
      --  Above is FrameNumOffset here, and Low the frame_num of the picture before.
      if Frame < Item.Low then
         Item.Above := Item.Above + 2 ** Set.Frame_Bits;
      end if;
      Item.Low := Frame;
      if Set.Order_Count > 0 then
         Place := Tick'Max (0, Item.Above + Frame - Boolean'Pos (Slice.Reference = 0));
      end if;
      if Place > 0 then
         for I in 1 .. Set.Order_Count loop
            Cycle := Cycle + Tick (Set.Order_Offsets (I));
         end loop;
         Count := (Place - 1) / Tick (Set.Order_Count) * Cycle;
         for I in 1 .. 1 + Natural ((Place - 1) mod Tick (Set.Order_Count)) loop
            Count := Count + Tick (Set.Order_Offsets (I));
         end loop;
      end if;
      if Slice.Reference = 0 then
         Count := Count + Tick (Set.Order_Between);
      end if;
      Count := Count + Tick (Slice.Order_0);
      if Slice.Bottom then
         Count := Count + Tick (Set.Order_Below);
      elsif not Slice.Field then
         Count := Count + Tick (Integer'Min (0, Set.Order_Below + Slice.Order_1));
      end if;
      Order := Item.Period + 2 ** 20 + Count;
      Item.Highest := Tick'Max (Item.Highest, Order);
      Where := Ordered;
   end Count_By_Frames;

   --  Where an H.264 picture lies: its order counted from the last one that everything starts anew at.
   procedure Order_AVC (Item : in out Sequencer; Data : Byte_Array; Order : out Tick; Where : out Position) is
      Slice    : AVC_Pictures.Slice_Start;
      Rank     : Natural := 0;       --  the layer that Slice is of
      Restarts : Boolean := False;   --  memory_management_control_operation 5: pictures after it count from 0 again

      procedure Look (Unit : Byte_Array) is
         Kind         : constant Byte := Unit (Unit'First) mod 32;
         Ignored_Id   : Natural;
         Ignored_Good : Boolean;
      begin
         --  The layers of scalable video count on their own, and only the highest one has all pictures.
         if AVC_Pictures.Is_Layer_Slice (Unit) then
            if AVC_Pictures.Layer_Of (Unit) mod 16 = 0 and then AVC_Pictures.Layer_Of (Unit) > Rank then
               declare
                  Upper : constant AVC_Pictures.Slice_Start := AVC_Pictures.Read_Layer_Slice (Item.Sets.all, Unit);
               begin
                  if Upper.Known and then Item.Sets.Subsets (Item.Sets.Pictures (Upper.Set).Sequence).Order_Type /= 1
                  then
                     Slice := Upper;
                     Rank := AVC_Pictures.Layer_Of (Unit);
                     Restarts := AVC_Pictures.Restarts_Order (Item.Sets.all, Unit);
                  end if;
               end;
            end if;
            return;
         elsif Slice.Known then
            return;
         end if;
         case Kind is
            when 7 | 15 =>
               AVC_Pictures.Read_Sequence_Set (Item.Sets.all, Unit, Ignored_Id, Ignored_Good);
            when 8 =>
               AVC_Pictures.Read_Picture_Set (Item.Sets.all, Unit, Ignored_Good);
            when 1 | 2 | 5 =>
               Slice := AVC_Pictures.Read_Slice (Item.Sets.all, Unit);
               Restarts := AVC_Pictures.Restarts_Order (Item.Sets.all, Unit);
            when others =>
               null;
         end case;
      end Look;

      Ignored : Boolean;
      Upper   : Tick;
      Low     : Tick;
      Span    : Tick;
   begin
      Order := 0;
      Where := Unclear;
      Stream_Forms.For_Units (Data, Item.Unit_Length, Look'Access, Ignored);
      if not Slice.Known then
         return;
      end if;
      if Slice.IDR then
         Item.Period := Item.Highest + 1;
         Item.Above := 0;
         Item.Low := 0;
      elsif Restarts then
         --  Every picture before it is shown first.
         Item.Period := Item.Highest + 1;
      end if;
      declare
         Set  : constant Natural := Item.Sets.Pictures (Slice.Set).Sequence;
         Kind : constant Natural :=
           (if Rank > 0 then Item.Sets.Subsets (Set).Order_Type else Item.Sets.Sequences (Set).Order_Type);
      begin
         if Kind = 2 then
            Order := Item.Highest + 1;
            Item.Highest := Order;
            Where := Ordered;
            return;
         elsif Kind = 1 then
            Count_By_Frames (Item, Item.Sets.Sequences (Item.Sets.Pictures (Slice.Set).Sequence), Slice, Order, Where);
            if Restarts then
               Order := Item.Period + 2 ** 20;
               Item.Highest := Order;
               Item.Above := 0;
               Item.Low := 0;
            end if;
            return;
         end if;
      end;
      --  Clause 8.2.1.1.
      Low := Tick (Slice.Order);
      Span := Tick (Slice.Order_Range);
      Upper := (if Low < Item.Low and then Item.Low - Low >= Span / 2 then Item.Above + Span
                elsif Low > Item.Low and then Low - Item.Low > Span / 2 then Item.Above - Span
                else Item.Above);
      if Restarts then
         --  What is left of its count (8.2.1).
         Upper := 0;
         Low := Tick (Integer'Max (-Slice.Order_Bottom, 0));
         Item.Above := 0;
         Item.Low := (if Slice.Bottom then 0 else Low);
      elsif Slice.Reference > 0 then
         Item.Above := Upper;
         Item.Low := Low;
      end if;
      --  Counts before the first of a period are possible, but none that reaches into the one before.
      Order := Item.Period + 2 ** 20 + Upper + Low + Tick (Integer'Min (Slice.Order_Bottom, 0));
      Item.Highest := Tick'Max (Item.Highest, Order);
      Where := Ordered;
   end Order_AVC;

   --  Where a picture lies.
   procedure Classify (Item : in out Sequencer; Data : Byte_Array; Order : out Tick; Where : out Position) is
      From        : Byte_Offset := Data'First;
      First, Last : Byte_Offset;
      Found       : Boolean;
   begin
      Order := 0;
      Where := Unclear;
      case Item.Codec is
         when AVC =>
            Order_AVC (Item, Data, Order, Where);
         when MPEG1_Video | MPEG2_Video | MPEG4_Part2 =>
            loop
               Stream_Forms.Next_Unit (Data, From, First, Last, Found);
               exit when not Found;
               if Item.Codec = MPEG4_Part2 and then Data (First) = 16#B6# and then First < Data'Last then
                  Where := (if Data (First + 1) / 64 = 2 then Between else Reference);
                  exit;
               elsif Item.Codec /= MPEG4_Part2 and then Data (First) = 0 and then First + 2 <= Data'Last then
                  Where := (if Data (First + 2) / 8 mod 8 = 3 then Between else Reference);
                  exit;
               end if;
            end loop;
         when VC1 =>
            declare
               use Codecs.VC1_Headers;
               Frame : Frame_Header;
               Good  : Boolean;
            begin
               Read_VC1 (Item, Data, Frame, Good);
               if Good then
                  Where := (if Frame.Kind in Bidirectional | Intra_Bidirectional then Between else Reference);
               end if;
            end;
         when others =>
            Where := Between;
      end case;
   end Classify;

   --  Hand packets whose time of presentation is known to the second stage, in the order of decoding.
   procedure Advance (Item : in out Sequencer) is
      Next : Waiting_Packet;
   begin
      while not Item.Waiting.Is_Empty and then Item.Waiting.First_Element.Time.Known loop
         Next := Item.Waiting.First_Element;
         Item.Waiting.Delete_First;
         Item.Held.Append (Next);
         Item.Held_Bytes := Item.Held_Bytes + Videolib.Packets.Size (Next.Packet);
         if Item.Derive then
            Item.Sorted.Insert (Next.Time.Value);
         end if;
      end loop;
   end Advance;

   --  Show the picture at Index next: it gets the earliest time that is left.
   procedure Show (Item : in out Sequencer; Index : Positive) is
   begin
      Item.Waiting (Index).Time := TS.At_Tick (Item.Slots.First_Element);
      Item.Slots.Delete_First;
   end Show;

   --  Show the H.264 picture with the lowest order count; Any is False when all are shown.
   procedure Show_Lowest (Item : in out Sequencer; Any : out Boolean) is
      Best : Natural := 0;
   begin
      for K in 1 .. Item.Waiting.Last_Index loop
         if not Item.Waiting (K).Time.Known
           and then (Best = 0 or else Item.Waiting.Element (K).Order < Item.Waiting.Element (Best).Order)
         then
            Best := K;
         end if;
      end loop;
      Any := Best > 0;
      if Any then
         Show (Item, Best);
      end if;
   end Show_Lowest;

   --  Take a packet that is one picture.
   procedure Enter
     (Item : in out Sequencer; Packet : Videolib.Packets.Packet; Data : Byte_Array; Status : out Status_Code)
   is
      Info    : constant Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);
      Entered : Waiting_Packet := (Packet => Packet, others => <>);
      Where   : Position;
      Back    : Natural := 0;
      Any     : Boolean;
   begin
      Status := Ok;
      if not Info.PTS.Known and then not Info.DTS.Known then
         Status := Invalid_Argument;
         return;
      end if;
      if not Item.Any then
         Item.Any := True;
         Item.Rank := Item.Reorders and then not Info.PTS.Known;
         Item.Derive := Item.Reorders and then (Item.Rank or else not Info.DTS.Known);
      end if;
      if not Item.Rank then
         Entered.Time := (if Info.PTS.Known then Info.PTS else Info.DTS);
         Item.Waiting.Append (Entered);
         Advance (Item);
         return;
      end if;
      Classify (Item, Data, Entered.Order, Where);
      if Where = Unclear then
         Status := Unsupported_Feature;
         return;
      end if;
      Item.Slots.Append (if Info.DTS.Known then Info.DTS.Value else Info.PTS.Value);
      case Where is
         when Reference =>
            --  The one before it is shown now.
            Show_Lowest (Item, Any);
            Item.Waiting.Append (Entered);
         when Between =>
            Item.Waiting.Append (Entered);
            Show (Item, Item.Waiting.Last_Index);
         when others =>
            Item.Waiting.Append (Entered);
            for W of Item.Waiting loop
               Back := Back + (if W.Time.Known then 0 else 1);
            end loop;
            if Back > Most_Back then
               Show_Lowest (Item, Any);
            end if;
      end case;
      Advance (Item);
   end Enter;

   --  A packet with the bytes of one and the times of another.
   procedure Cut
     (Item   : Sequencer;
      Info   : Videolib.Packets.Packet_Info;
      Data   : Byte_Array;
      Result : out Videolib.Packets.Packet;
      Status : out Status_Code) is
   begin
      Videolib.Packets.Create (Result, Info, Data, Item.Max_Packet, Status);
   end Cut;

   procedure Put (Item : in out Sequencer; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
      Info : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Packet);

      procedure Process (Data : Byte_Array) is
         From        : Byte_Offset := Data'First;
         First, Last : Byte_Offset;
         Found       : Boolean;
         Pictures    : Natural := 0;
         Second      : Byte_Offset := Data'Last + 1;
         Part        : Videolib.Packets.Packet;
         Spare       : Videolib.Packets.Packet;
      begin
         if Item.Codec /= MPEG4_Part2 or else Info.PTS.Known then
            Enter (Item, Packet, Data, Status);
            return;
         end if;
         loop
            Stream_Forms.Next_Unit (Data, From, First, Last, Found);
            exit when not Found;
            if Data (First) = 16#B6# then
               Pictures := Pictures + 1;
               if Pictures = 2 then
                  Second := First - 3;
                  exit;
               end if;
            end if;
         end loop;
         if Item.Has_Spare then
            --  The picture that came early takes the time of this packet.
            Spare := Item.Spare;
            Item.Spare := Videolib.Packets.Null_Packet;
            Item.Has_Spare := False;
            declare
               Its : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Spare);
            begin
               Its.DTS := Info.DTS;
               Videolib.Packets.Set_Info (Spare, Its);
               Enter (Item, Spare, Videolib.Packets.Payload (Spare), Status);
            end;
            if Status /= Ok or else (Pictures <= 1 and then Data'Length <= Placeholder_Bytes) then
               return;
            end if;
         end if;
         if Pictures = 0 then
            return;
         elsif Pictures = 1 then
            Enter (Item, Packet, Data, Status);
            return;
         end if;
         Cut (Item, Info, Data (Data'First .. Second - 1), Part, Status);
         if Status = Ok then
            Enter (Item, Part, Data (Data'First .. Second - 1), Status);
         end if;
         if Status = Ok then
            Info.Keyframe := False;
            Info.Random_Access := False;
            Cut (Item, Info, Data (Second .. Data'Last), Item.Spare, Status);
            Item.Has_Spare := Status = Ok;
         end if;
      end Process;
   begin
      Status := Ok;
      if Videolib.Packets.Size (Packet) > 0 then
         Videolib.Packets.Read_Payload (Packet, Process'Access);
      end if;
   exception
      when Storage_Error =>
         Status := Out_Of_Memory;
   end Put;

   procedure Finish (Item : in out Sequencer) is
      Any     : Boolean := Item.Rank;
      Ignored : Status_Code;
   begin
      if Item.Has_Spare then
         --  No packet came to give it a time: it is one picture later than the last.
         declare
            Its : Videolib.Packets.Packet_Info := Videolib.Packets.Info (Item.Spare);
         begin
            Its.DTS.Value := Its.DTS.Value + (if Its.Duration.Known then Its.Duration.Value else 1);
            Videolib.Packets.Set_Info (Item.Spare, Its);
            Enter (Item, Item.Spare, Videolib.Packets.Payload (Item.Spare), Ignored);
         end;
         Item.Spare := Videolib.Packets.Null_Packet;
         Item.Has_Spare := False;
      end if;
      while Any loop
         Show_Lowest (Item, Any);
      end loop;
      Advance (Item);
      Item.Finished := True;
   end Finish;

   --  Find out how many pictures are decoded before the first can be shown.
   procedure Settle (Item : in out Sequencer) is
      Before : Natural;
   begin
      Item.Depth := 0;
      for K in 1 .. Item.Held.Last_Index loop
         Before := 0;
         for J in 1 .. Item.Held.Last_Index loop
            if Item.Held (J).Time.Value < Item.Held (K).Time.Value
              or else (J < K and then Item.Held (J).Time.Value = Item.Held (K).Time.Value)
            then
               Before := Before + 1;
            end if;
         end loop;
         Item.Depth := Natural'Max (Item.Depth, Integer'Max (0, K - 1 - Before));
      end loop;
      Item.First_Time := Item.Sorted.First_Element;
      Item.Step := 1;
      for Time of Item.Sorted loop
         if Time > Item.First_Time then
            Item.Step := Time - Item.First_Time;
            exit;
         end if;
      end loop;
      Item.Settled := True;
   end Settle;

   procedure Take (Item : in out Sequencer; Packet : out Videolib.Packets.Packet; Found : out Boolean) is
      Info : Videolib.Packets.Packet_Info;
      Time : Tick;
   begin
      Packet := Videolib.Packets.Null_Packet;
      Found := not Item.Held.Is_Empty
        and then (not Item.Derive or else Item.Settled or else Item.Finished
                  or else Natural (Item.Held.Length) >= Look_Ahead or else Item.Held_Bytes >= Ahead_Bytes);
      if not Found then
         return;
      end if;
      Packet := Item.Held.First_Element.Packet;
      Info := Videolib.Packets.Info (Packet);
      Info.PTS := Item.Held.First_Element.Time;
      if Item.Derive then
         if not Item.Settled then
            Settle (Item);
         end if;
         if Item.Sent < Natural_64 (Item.Depth) then
            Time := Item.First_Time - Item.Step * Tick (Natural_64 (Item.Depth) - Item.Sent);
         else
            Time := Item.Sorted.First_Element;
            Item.Sorted.Delete_First;
         end if;
         --  The stream reorders deeper than it did at its start.
         Time := Tick'Min (Time, Info.PTS.Value);
      elsif Info.DTS.Known and then Item.Reorders then
         Time := Info.DTS.Value;
      else
         Time := Info.PTS.Value;
      end if;
      if Item.Last.Known and then Item.Reorders and then Time <= Item.Last.Value then
         Time := Item.Last.Value + 1;
      end if;
      Info.DTS := TS.At_Tick (Time);
      Item.Last := Info.DTS;
      Item.Sent := Item.Sent + 1;
      Item.Held_Bytes := Item.Held_Bytes - Videolib.Packets.Size (Packet);
      Item.Held.Delete_First;
      Videolib.Packets.Set_Info (Packet, Info);
   end Take;

end Videolib.Internal.Packet_Timing;

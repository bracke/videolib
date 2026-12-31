with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Videolib.Internal.Codecs.MPEG4_Bits;
with Videolib.Internal.Codecs.MPEG4_Headers;
with Videolib.Internal.Sound_Streams;
with Videolib.Internal.MPEG_Audio_Frames;

package body Videolib.Internal.MPEG_Units is

   use Ada.Strings.Unbounded;
   use Videolib.Timestamps;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Buffers.Byte_Array_Access;

   package Frames renames Videolib.Internal.MPEG_Audio_Frames;

   procedure Free is new Ada.Unchecked_Deallocation (AVC_Pictures.Set_Store, Set_Access);

   Milli : constant := 1_000;
   Clock_Rate : constant := 90_000;

   --  How long a VC-1 picture lasts until the times of the stream tell it: 25 a second.
   Unknown_Lasts : constant Tick := Milli * Clock_Rate / 25;

   --  More than any header of VC-1 that is read here has, but for the buffer sizes at their end.
   Longest_Header : constant := 1_024;

   --  Units held back for the time of a reference picture at most.
   Most_Held : constant := 64;

   Least_Store : constant := 65_536;

   --  The bytes of the store, by place.
   function At_Place (Item : Cutter; P : Place) return Natural is
     (Natural (Item.Store.Data (1 + Byte_Offset (P - Item.Base))));

   function Index_Of (Item : Cutter; P : Place) return Byte_Offset is (1 + Byte_Offset (P - Item.Base));

   function Form (Item : Cutter) return Stream_Form is (Item.Form);
   function Shape (Item : Cutter) return Stream_Shape is (Item.Shape);

   procedure Clear (Item : in out Cutter) is
   begin
      Item.Store := Buffers.Null_Buffer;
      Item.Marks.Clear;
      Item.Ready.Clear;
      if Item.Sets /= null then
         Memory_Budget.Release (Item.Account, Byte_Count (AVC_Pictures.Set_Store'Max_Size_In_Storage_Elements));
         Free (Item.Sets);
      end if;
   end Clear;

   procedure Start
     (Item     : in out Cutter;
      Form     : Stream_Form;
      Account  : Memory_Budget.Account;
      Max_Unit : Byte_Count;
      Counted  : Boolean := False;
      Quiet    : Boolean := False) is
   begin
      Clear (Item);
      Item.Form := Form;
      Item.Account := Account;
      Item.Max_Unit := Max_Unit;
      Item.Counted := Counted;
      Item.Quiet := Quiet;
      Item.Shape := (others => <>);
      Item.Base := 0;
      Item.Head := 0;
      Item.Fill := 0;
      Item.Ends := 0;
      Item.Broken := False;
      Item.Wait_Key := Form in Video_Form and then not Quiet;
      Item.Damaged := False;
      Item.Has_Code := False;
      Item.Search := 0;
      Item.Picture := (others => <>);
      Item.Pending := False;
      Item.Before := (others => <>);
      Item.Paired := False;
      Item.Has_Views := False;
      Item.Sequence := (others => <>);
      Item.Windows := (others => <>);
      Item.In_Setup := False;
      Item.Clock_Known := Counted;
      Item.Clock := 0;
      Item.Anchor := False;
      Item.Anchor_Held := False;
      Item.Frame_Lasts := 0;
      Item.Timed := Unknown;
      Item.Since_Timed := 0;
      Item.Count := 0;
      Item.Count_From := 0;
      Item.Locked := False;
      Item.Streams := 0;
      Item.Time_Known := False;
      Item.Samples := 0;
      Item.Keep_Header := False;
      Item.Mux := (others => <>);
   end Start;

   ---------------------------------------------------------------------------------------------------------------
   --  Bytes.

   procedure Feed (Item : in out Cutter; Data : Byte_Array; Status : out Status_Code) is
      Used : constant Byte_Count := Byte_Count (Item.Fill - Item.Head);
      Need : constant Byte_Count := Used + Data'Length;
   begin
      Status := Ok;
      if Data'Length = 0 then
         return;
      end if;
      if Item.Store.Is_Null
        or else Byte_Count (Item.Fill - Item.Base) + Data'Length > Item.Store.Length
      then
         if Item.Store.Is_Null or else Need > Item.Store.Length / 2 then
            declare
               Larger : Buffers.Shared_Buffer;
            begin
               if Need > Item.Max_Unit + Least_Store then
                  Status := Over_Limit;
                  return;
               end if;
               Buffers.Allocate
                 (Larger, Item.Account, Byte_Count'Max (Least_Store, 2 * Need), Status);
               if Status /= Ok then
                  return;
               end if;
               if Used > 0 then
                  Larger.Data (1 .. Byte_Offset (Used)) :=
                    Item.Store.Data (Index_Of (Item, Item.Head) .. Index_Of (Item, Item.Fill) - 1);
               end if;
               Item.Store := Larger;
            end;
         elsif Used > 0 then
            Item.Store.Data (1 .. Byte_Offset (Used)) :=
              Item.Store.Data (Index_Of (Item, Item.Head) .. Index_Of (Item, Item.Fill) - 1);
         end if;
         Item.Base := Item.Head;
      end if;
      Item.Store.Data (Index_Of (Item, Item.Fill) .. Index_Of (Item, Item.Fill) + Data'Length - 1) := Data;
      Item.Fill := Item.Fill + Data'Length;
   end Feed;

   procedure Mark
     (Item   : in out Cutter;
      PTS    : Videolib.Timestamps.Timestamp;
      DTS    : Videolib.Timestamps.Timestamp;
      Offset : Byte_Count;
      Ahead  : Natural := 0) is
   begin
      Item.Ends := Item.Fill;
      Item.Marks.Append
        (Marker'(At_Place => Item.Fill + Place (Ahead), PTS => PTS, DTS => DTS, Offset => Offset, Used => False));
      if Item.Counted and then PTS.Known then
         --  Pictures shown before this one get their times from it.
         Item.Clock_Known := False;
         Item.Timed := Unknown;
         if DTS.Known and then Item.Form /= AVC_Video then
            Item.Clock_Known := True;
            Item.Clock := Milli * DTS.Value;
         end if;
      end if;
      if Item.Counted and then DTS.Known then
         Item.Count_From := DTS.Value;
         Item.Count := 0;
      end if;
   end Mark;

   procedure End_Packet (Item : in out Cutter) is
   begin
      Item.Ends := Item.Fill;
   end End_Packet;

   procedure Set_PCM (Item : in out Cutter; Layout : PCM_Shape) is
   begin
      Item.PCM := Layout;
      if not Item.Shape.Known and then Layout.Rate > 0 and then Layout.Channels > 0 then
         Item.Shape.Known := True;
         Item.Shape.Codec := PCM_Audio;
         Item.Shape.Tag := To_Unbounded_String ("A_PCM/INT/BIG");
         Item.Shape.Sample_Rate := Layout.Rate;
         Item.Shape.Channels := Layout.Channels;
         Item.Shape.Bits := (if Layout.Bits = 16 then 16 else 24);
      end if;
   end Set_PCM;

   procedure Set_Rate (Item : in out Cutter; Above, Below : Positive_64) is
   begin
      --  Rates outside these are none.
      if Above / Below <= 1_000 and then Below / Above <= 1_000 then
         Item.Frame_Lasts :=
           Tick (Long_Float'Rounding
                   (Long_Float (Milli * Clock_Rate) * Long_Float (Below) / Long_Float (Above)));
      end if;
   end Set_Rate;

   procedure Interrupt (Item : in out Cutter) is
   begin
      if Item.Anchor and then Item.Anchor_Held and then Item.Clock_Known then
         --  A whole picture waits for its time, which those before it tell as well.
         Item.Ready (Item.Held_At).PTS := At_Tick (Item.Clock / Milli);
      end if;
      Item.Head := Item.Fill;
      Item.Ends := Item.Fill;
      Item.Marks.Clear;
      Item.Has_Code := False;
      Item.Search := Item.Fill;
      Item.Picture := (others => <>);
      Item.Pending := False;
      Item.Before := (others => <>);
      Item.In_Setup := False;
      Item.Clock_Known := False;
      Item.Timed := Unknown;
      Item.Order_Known := False;
      Item.Shown_Known := False;
      Item.Anchor := False;
      Item.Anchor_Held := False;
      Item.Locked := False;
      Item.Streams := 0;
      Item.Time_Known := False;
      Item.Broken := True;
      Item.Wait_Key := Item.Form in Video_Form and then not Item.Quiet;
   end Interrupt;

   procedure Take_Damage (Item : in out Cutter; Dropped : out Boolean) is
   begin
      Dropped := Item.Damaged;
      Item.Damaged := False;
   end Take_Damage;

   ---------------------------------------------------------------------------------------------------------------
   --  Units.

   --  The marker for a unit that starts at First and whose time counts from Commence: the last one up to there that
   --  no unit used. Offset is where the packet of the first byte starts.
   procedure Find_Mark
     (Item : in out Cutter; First, Commence : Place; PTS, DTS : out Timestamp; Offset : out Byte_Count)
   is
      Best : Natural := 0;
      Home : Natural := 0;
   begin
      PTS := Unknown;
      DTS := Unknown;
      Offset := 0;
      for I in 1 .. Natural (Item.Marks.Length) loop
         exit when Item.Marks (I).At_Place > Place'Max (First, Commence);
         if Item.Marks (I).At_Place <= Commence then
            Best := I;
         end if;
         if Item.Marks (I).At_Place <= First then
            Home := I;
         end if;
      end loop;
      if Home > 0 then
         Offset := Item.Marks (Home).Offset;
         if Item.Counted then
            Offset := Offset + Byte_Count (First - Item.Marks (Home).At_Place);
         end if;
      elsif not Item.Marks.Is_Empty then
         Offset := Item.Marks.First_Element.Offset;
      end if;
      if Best > 0 and then not Item.Marks (Best).Used then
         PTS := Item.Marks (Best).PTS;
         DTS := Item.Marks (Best).DTS;
         Item.Marks (Best).Used := True;
      end if;
      --  The last one before the next unit may still tell where that one lies.
      while Best > 1 loop
         Item.Marks.Delete_First;
         Best := Best - 1;
      end loop;
   end Find_Mark;

   --  Copy the bytes from First up to Stop, as decoders want them.
   procedure Fill_Storage (Item : Cutter; First, Stop : Place; Result : in out Unit; Status : out Status_Code) is
   begin
      Result.Size := Byte_Count (Stop - First);
      Status := Ok;
      if Item.Quiet then
         return;
      end if;
      Buffers.Allocate (Result.Storage, Item.Account, Result.Size, Status);
      if Status = Ok and then Stop > First then
         Result.Storage.Data.all := Item.Store.Data (Index_Of (Item, First) .. Index_Of (Item, Stop) - 1);
      end if;
   end Fill_Storage;

   --  Milli-ticks to ticks.
   function Ticks (Value : Tick) return Tick is (Value / Milli);

   --  Give an MPEG-1 or MPEG-2 picture its time and put it in line. Pictures are shown in the order of their coding,
   --  but for a reference picture, which comes after the B pictures that follow it.
   procedure Post_Picture (Item : in out Cutter; Result : in out Unit; Kind : Picture_Kind; Reference : Natural) is
      Lasts : constant Tick := Tick (Result.Duration);

      procedure Show_Anchor is
      begin
         if not Item.Anchor then
            return;
         end if;
         if Item.Anchor_Held then
            if Item.Clock_Known then
               Item.Anchor_PTS := At_Tick (Ticks (Item.Clock));
               declare
                  Place : Unit renames Item.Ready (Item.Held_At);
               begin
                  Place.PTS := Item.Anchor_PTS;
               end;
            end if;
            Item.Anchor_Held := False;
            if Item.Clock_Known then
               Item.Clock := Item.Clock + Item.Anchor_Lasts;
            end if;
         elsif Item.Anchor_PTS.Known then
            Item.Clock_Known := True;
            Item.Clock := Milli * Item.Anchor_PTS.Value + Item.Anchor_Lasts;
         end if;
         Item.Anchor := False;
      end Show_Anchor;
   begin
      Result.Duration := Natural_64 (Ticks (Lasts));
      if Kind = B_Picture then
         if not Result.PTS.Known then
            if Item.Clock_Known then
               Result.PTS := At_Tick (Ticks (Item.Clock));
               Item.Clock := Item.Clock + Lasts;
            elsif Item.Anchor and then Item.Anchor_PTS.Known and then Item.Anchor_Reference > Reference then
               Result.PTS := At_Tick
                 (Item.Anchor_PTS.Value - Ticks (Tick (Item.Anchor_Reference - Reference) * Lasts));
            end if;
         else
            Item.Clock_Known := True;
            Item.Clock := Milli * Result.PTS.Value + Lasts;
         end if;
         Item.Ready.Append (Result);
      else
         if Item.Anchor and then Item.Anchor_Held and then not Item.Clock_Known and then Result.PTS.Known
           and then Reference > Item.Anchor_Reference
         then
            --  temporal_reference tells how many pictures lie between them.
            Item.Clock_Known := True;
            Item.Clock := Milli * Result.PTS.Value - Tick (Reference - Item.Anchor_Reference) * Item.Anchor_Lasts;
         end if;
         Show_Anchor;
         if Item.Counted then
            Result.DTS := Unknown;
            Result.Leads := (if Item.Clock_Known then At_Tick (Ticks (Item.Clock)) else Unknown);
         end if;
         Item.Ready.Append (Result);
         Item.Anchor := True;
         Item.Anchor_PTS := Result.PTS;
         Item.Anchor_Lasts := Lasts;
         Item.Anchor_Reference := Reference;
         Item.Anchor_Held := not Result.PTS.Known;
         Item.Held_At := Natural (Item.Ready.Length);
      end if;
      if Item.Anchor_Held and then Natural (Item.Ready.Length) - Item.Held_At >= Most_Held then
         Show_Anchor;
      end if;
   end Post_Picture;

   --  Give an H.264 picture that no packet header times its place in the picture order (clause 8.2.1).
   procedure Time_By_Order (Item : in out Cutter; Slice : AVC_Pictures.Slice_Start; Result : in out Unit) is
      Lasts : constant Tick := Item.Frame_Lasts;
      Apart : Tick := 0;
   begin
      if Slice.Order_Range > 0 and then Item.Order_Known then
         Apart := Tick (Slice.Order - Item.Order_Last) mod Tick (Slice.Order_Range);
         if Apart >= Tick (Slice.Order_Range / 2) then
            Apart := Apart - Tick (Slice.Order_Range);
         end if;
      end if;
      if Item.Order_Step = 0 then
         Item.Order_Step := Lasts / 2;
      end if;
      if Result.PTS.Known then
         if Item.Order_Known and then not Slice.IDR and then Apart /= 0
           and then (Milli * Result.PTS.Value - Item.Order_Time) / Apart in Lasts / 4 .. 2 * Lasts
         then
            Item.Order_Step := (Milli * Result.PTS.Value - Item.Order_Time) / Apart;
         end if;
         Item.Order_Time := Milli * Result.PTS.Value;
      elsif Lasts = 0 or else not Item.Shown_Known then
         return;
      else
         if Slice.Order_Range > 0 and then not Slice.IDR then
            Item.Order_Time := Item.Order_Time + Apart * Item.Order_Step;
         elsif Slice.IDR or else Item.Sets.Sequences (Item.Sets.Pictures (Slice.Set).Sequence).Order_Type = 2 then
            Item.Order_Time := Item.Shown_End;
         else
            return;
         end if;
         Result.PTS := At_Tick ((Item.Order_Time + Milli / 2) / Milli);
      end if;
      Item.Order_Known := True;
      Item.Order_Last := Slice.Order;
      Item.Shown_End :=
        (if Item.Shown_Known then Tick'Max (Item.Shown_End, Item.Order_Time + Lasts) else Item.Order_Time + Lasts);
      Item.Shown_Known := True;
   end Time_By_Order;

   --  Learn how long the pictures of a VC-1 stream last that does not tell: they are decoded at even distances.
   procedure Learn_Step (Item : in out Cutter; Result : Unit) is
      Time : constant Timestamp := (if Result.DTS.Known then Result.DTS else Result.PTS);
      Step : Tick;
   begin
      Item.Since_Timed := Item.Since_Timed + 1;
      if Time.Known then
         if Item.Timed.Known and then Time.Value > Item.Timed.Value then
            Step := Milli * (Time.Value - Item.Timed.Value) / Item.Since_Timed;
            if Step in Milli * Clock_Rate / 250 .. Milli * Clock_Rate then
               Item.Frame_Lasts := Step;
            end if;
         end if;
         Item.Timed := Time;
         Item.Since_Timed := 0;
      end if;
   end Learn_Step;

   --  The unit of the picture under way ends at Stop, where the next one starts.
   procedure Cut_Picture (Item : in out Cutter; Stop : Place; Status : out Status_Code) is
      Pic    : Picture_State renames Item.Picture;
      Result : Unit;
      Index  : Tick;
      Known  : Status_Code;
      Drop   : constant Boolean := not Pic.Data_Seen or else (Item.Wait_Key and then not Pic.Key);
   begin
      Status := Ok;
      if Pic.Started then
         if Byte_Count (Stop - Pic.First) > Item.Max_Unit then
            Status := Over_Limit;
            return;
         end if;
         Find_Mark (Item, Pic.First, Pic.Commence, Result.PTS, Result.DTS, Result.Offset);
         if Item.Form = AVC_Video and then Item.Counted then
            Result.PTS := Unknown;
            Result.DTS := Unknown;
            if Pic.Data_Seen and then not Pic.Second then
               Frame_Time (Item.Count, Positive_64 (Item.Shape.Rate_Above), Positive_64 (Item.Shape.Rate_Below),
                           MPEG_Clock, Index, Known);
               if Known = Ok then
                  Result.DTS := At_Tick (Item.Count_From + Index);
               end if;
               Item.Count := Item.Count + 1;
            end if;
         end if;
         if Item.Form = AVC_Video and then not Item.Counted and then Pic.Data_Seen and then not Pic.Second then
            Time_By_Order (Item, Pic.Opening, Result);
         end if;
         if Item.Form = VC1_Video and then Pic.Data_Seen and then Item.Shape.Rate_Above = 0 then
            Learn_Step (Item, Result);
         end if;
         if Pic.Data_Seen then
            Result.Key := Pic.Key;
            case Item.Form is
               when MPEG_Video | VC1_Video =>
                  Result.Duration := Natural_64 (Item.Frame_Lasts / 2 * Tick (Pic.Fields));
               when MPEG4_Video =>
                  Result.Duration := Natural_64 (if Item.Counted then Item.Frame_Lasts else Item.Frame_Lasts / Milli);
               when others =>
                  Result.Duration := (if Pic.Second then 0 else Natural_64 (Item.Frame_Lasts / Milli));
            end case;
         end if;
         if not Drop then
            Fill_Storage (Item, Pic.First, Stop, Result, Status);
            if Status /= Ok then
               return;
            end if;
            Result.Broken := Item.Broken;
            Item.Broken := False;
            Item.Wait_Key := False;
            if Item.Form in MPEG_Video | VC1_Video or else (Item.Form = MPEG4_Video and then Item.Counted) then
               Post_Picture (Item, Result, Pic.Kind, Pic.Reference);
            else
               Item.Ready.Append (Result);
            end if;
         end if;
      end if;
      Item.Head := Stop;
      Pic := (Sets => Pic.Next_Sets, others => <>);
   end Cut_Picture;

   procedure Begin_Unit (Item : in out Cutter; First : Place) is
   begin
      if not Item.Picture.Started then
         Item.Picture.Started := True;
         Item.Picture.First := First;
         Item.Picture.Commence := First;
         Item.Head := First;
      end if;
   end Begin_Unit;

   procedure Set_Setup (Item : in out Cutter; First, Stop : Place) is
   begin
      Item.Shape.Setup.Clear;
      for P in First .. Stop - 1 loop
         Item.Shape.Setup.Append (Byte (At_Place (Item, P)));
      end loop;
   end Set_Setup;

   ---------------------------------------------------------------------------------------------------------------
   --  MPEG-1 and MPEG-2 pictures (ISO/IEC 11172-2, Rec. ITU-T H.262).

   procedure Read_MPEG (Item : in out Cutter; First, Stop : Place; Status : out Status_Code) is
      use Codecs.MPEG2_Headers;
      Code : constant Natural := At_Place (Item, First + 3);
      Pic  : Picture_State renames Item.Picture;

      Long : constant Boolean := Stop - First >= 9;

      --  picture_coding_extension.
      Is_Coding : constant Boolean := Code = 16#B5# and then Long and then At_Place (Item, First + 4) / 16 = 8;

      function Bits return Codecs.MPEG4_Bits.Bit_Source is
        (Data => Item.Store.Data, First => Index_Of (Item, First + 4), Last => Index_Of (Item, Stop) - 1, others => <>);

      procedure Begin_Picture (At_Header : Place) is
      begin
         Begin_Unit (Item, At_Header);
         Pic.Header_Seen := True;
         Pic.Commence := At_Header;
         Pic.Reference := 4 * At_Place (Item, At_Header + 4) + At_Place (Item, At_Header + 5) / 64;
         Pic.Kind := (case At_Place (Item, At_Header + 5) / 8 mod 8 is
                         when 1 | 4 => I_Picture, when 3 => B_Picture, when others => P_Picture);
         Pic.Key := Pic.Kind = I_Picture;
      end Begin_Picture;

      procedure Describe is
         S : Stream_Shape renames Item.Shape;
         Q : Sequence renames Item.Sequence;
      begin
         S.Known := True;
         S.Codec := (if Q.Extended then MPEG2_Video else MPEG1_Video);
         S.Width := Q.Width;
         S.Height := Q.Height;
         Sample_Aspect (Q, S.Aspect_Width, S.Aspect_Height);
         S.Rate_Above := Natural_64 (Q.Rate_Numerator);
         S.Rate_Below := Natural_64 (Q.Rate_Denominator);
         S.Scan := (if Q.Progressive then Videolib.Tracks.Progressive else Videolib.Tracks.Interlaced);
         S.Colour := Q.Colour;
      end Describe;
   begin
      Status := Ok;
      if Item.In_Setup and then Code not in 16#B2# | 16#B5# then
         Item.In_Setup := False;
         if Item.Sequence.Known then
            if not Item.Shape.Known then
               Set_Setup (Item, Item.Setup_At, First);
               Describe;
            end if;
            Item.Frame_Lasts :=
              (if Item.Sequence.Rate_Numerator = 0 then 0
               else Milli * Clock_Rate * Tick (Item.Sequence.Rate_Denominator)
                    / Tick (Item.Sequence.Rate_Numerator));
         end if;
      end if;
      if Item.Pending then
         --  A picture header came after a field: is it the other one of its frame?
         Item.Pending := False;
         if Is_Coding and then At_Place (Item, First + 6) mod 4 = 3 - Pic.Field then
            Pic.Field := 3;
         else
            Cut_Picture (Item, Item.Pend_At, Status);
            if Status /= Ok then
               return;
            end if;
            Begin_Picture (Item.Pend_At);
         end if;
      end if;
      case Code is
         when 16#B3# =>
            if Pic.Data_Seen then
               Cut_Picture (Item, First, Status);
            end if;
            Begin_Unit (Item, First);
            declare
               S      : Codecs.MPEG4_Bits.Bit_Source := Bits;
               Next   : Sequence;
               Report : Fault_Report;
            begin
               Read_Sequence (S, Next, Report);
               if Next.Known then
                  Item.Sequence := Next;
                  Item.In_Setup := True;
                  Item.Setup_At := First;
               end if;
            end;
         when 16#B8# =>
            if Pic.Data_Seen then
               Cut_Picture (Item, First, Status);
            end if;
            Begin_Unit (Item, First);
         when 0 =>
            if Stop - First < 8 then
               Item.Damaged := True;
            elsif Pic.Data_Seen and then Pic.Field /= 3 then
               Item.Pending := True;
               Item.Pend_At := First;
            else
               if Pic.Data_Seen then
                  Cut_Picture (Item, First, Status);
               end if;
               Begin_Picture (First);
            end if;
         when 1 .. 16#AF# =>
            if Pic.Header_Seen then
               Pic.Data_Seen := True;
            end if;
         when 16#B5# =>
            if Is_Coding and then Pic.Header_Seen and then not Pic.Data_Seen then
               declare
                  Structure : constant Natural := At_Place (Item, First + 6) mod 4;
                  Flags     : constant Natural := At_Place (Item, First + 7);
                  Header    : constant Picture_Header :=
                    (Extended     => True,
                     Repeat_First => Flags / 2 mod 2 = 1,
                     Top_First    => Flags >= 128,
                     Progressive  => At_Place (Item, First + 8) >= 128,
                     others       => <>);
               begin
                  Pic.Field := (if Structure = 0 then 3 else Structure);
                  Pic.Fields := (if Pic.Field = 3 then Shown_Fields (Item.Sequence, Header) else 2);
               end;
            elsif Item.In_Setup then
               declare
                  S       : Codecs.MPEG4_Bits.Bit_Source := Bits;
                  Ignored : Picture_Header;
                  Report  : Fault_Report;
               begin
                  Read_Extension (S, Item.Sequence, Ignored, False, Report);
               end;
            end if;
         when 16#B7# =>
            if Pic.Data_Seen then
               Cut_Picture (Item, First + 4, Status);
            end if;
         when others =>
            null;
      end case;
   end Read_MPEG;

   ---------------------------------------------------------------------------------------------------------------
   --  MPEG-4 Part 2 pictures (ISO/IEC 14496-2).

   procedure Read_MPEG4 (Item : in out Cutter; First, Stop : Place; Status : out Status_Code) is
      Code : constant Natural := At_Place (Item, First + 3);
      Pic  : Picture_State renames Item.Picture;
   begin
      Status := Ok;
      if Code in 0 .. 16#2F# | 16#B0# | 16#B3# | 16#B5# | 16#B6# then
         if Pic.Data_Seen then
            Cut_Picture (Item, First, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Begin_Unit (Item, First);
         if Code in 16#20# .. 16#2F# then
            --  The layer that pictures need.
            Pic.Sets := True;
            if Item.Shape.Width = 0 and then Stop > First + 4 then
               declare
                  Layer  : Codecs.MPEG4_Headers.Layer;
                  Report : Codecs.MPEG4_Headers.Fault_Report;
                  Bits   : Codecs.MPEG4_Bits.Bit_Source :=
                    (Data => Item.Store.Data, First => Index_Of (Item, First + 4), Last => Index_Of (Item, Stop) - 1,
                     others => <>);
               begin
                  Codecs.MPEG4_Headers.Read_Layer (Bits, Layer, Report);
                  if Layer.Known then
                     Item.Shape.Width := Layer.Width;
                     Item.Shape.Height := Layer.Height;
                     if Layer.Aspect_Known then
                        Item.Shape.Aspect_Width := Layer.Aspect_Width;
                        Item.Shape.Aspect_Height := Layer.Aspect_Height;
                     end if;
                     Item.Shape.Scan :=
                       (if Layer.Interlaced then Videolib.Tracks.Interlaced else Videolib.Tracks.Progressive);
                  end if;
               end;
            end if;
         elsif Code = 16#B6# and then Stop - First > 4 then
            if Pic.Sets and then not Item.Shape.Known then
               Set_Setup (Item, Pic.First, First);
               Item.Shape.Known := True;
               Item.Shape.Codec := MPEG4_Part2;
            end if;
            Pic.Data_Seen := True;
            Pic.Commence := First;
            Pic.Key := At_Place (Item, First + 4) < 64;
            Pic.Kind :=
              (case At_Place (Item, First + 4) / 64 is
                  when 0 => I_Picture, when 2 => B_Picture, when others => P_Picture);
         end if;
      end if;
   end Read_MPEG4;

   ---------------------------------------------------------------------------------------------------------------
   --  VC-1 pictures (SMPTE ST 421 Annexes E and G, SMPTE RP 227).

   --  Learn from a header, whose start code has the number Code and whose bytes follow in Data. Frame is set for a
   --  frame header, if Good.
   procedure Learn
     (Item   : in out Cutter;
      Code   : Natural;
      Data   : Byte_Array;
      Frame  : out Codecs.VC1_Headers.Frame_Header;
      Good   : out Boolean;
      Status : out Status_Code)
   is
      use Codecs.VC1_Headers;
      use type Codecs.MPEG4_Headers.Header_Fault;
      To     : Byte_Offset := 0;
      Zeros  : Natural := 0;
      Next   : Sequence;
      Report : Fault_Report;

      function Bits return Codecs.MPEG4_Bits.Bit_Source is
        (Data => Item.Plain.Data, First => 1, Last => To, others => <>);
   begin
      Frame := (others => <>);
      Good := False;
      Status := Ok;
      if Item.Plain.Is_Null then
         Buffers.Allocate (Item.Plain, Item.Account, Longest_Header, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      for B of Data loop
         exit when To = Longest_Header;
         if Zeros >= 2 and then B = 3 then
            Zeros := 0;
         else
            To := To + 1;
            Item.Plain.Data (To) := B;
            Zeros := (if B = 0 then Zeros + 1 else 0);
         end if;
      end loop;
      declare
         S : Codecs.MPEG4_Bits.Bit_Source := Bits;
      begin
         case Code is
            when 16#0F# =>
               Read_Sequence (S, Next, Report);
               Good := Next.Known;
               if Good then
                  Item.Windows := Next;
               end if;
            when 16#0E# =>
               if Item.Windows.Known then
                  Read_Entry (S, Item.Windows, Report);
                  Good := Report.Fault = Codecs.MPEG4_Headers.None;
               end if;
            when others =>
               if Item.Windows.Known then
                  Read_Start (S, Item.Windows, Frame, Good);
               end if;
         end case;
      end;
      if Code = 16#0F# and then Good then
         declare
            Shape : Stream_Shape renames Item.Shape;
         begin
            Shape.Width := Next.Max_Width;
            Shape.Height := Next.Max_Height;
            Shape.Aspect_Width := Next.Aspect_Width;
            Shape.Aspect_Height := Next.Aspect_Height;
            Shape.Scan := (if Next.Interlaced and then not Next.Segmented then Videolib.Tracks.Interlaced
                           else Videolib.Tracks.Progressive);
            if Next.Rate_Numerator > 0 then
               Shape.Rate_Above := Natural_64 (Next.Rate_Numerator);
               Shape.Rate_Below := Natural_64 (Next.Rate_Denominator);
            elsif Item.Counted then
               --  Nothing tells the rate.
               Shape.Rate_Above := 25;
               Shape.Rate_Below := 1;
            end if;
            Item.Frame_Lasts :=
              (if Shape.Rate_Above = 0 then (if Item.Frame_Lasts = 0 then Unknown_Lasts else Item.Frame_Lasts)
               else Milli * Clock_Rate * Tick (Shape.Rate_Below) / Tick (Shape.Rate_Above));
         end;
      end if;
   end Learn;

   procedure Read_VC1 (Item : in out Cutter; First, Stop : Place; Status : out Status_Code) is
      use Codecs.VC1_Headers;
      Code  : constant Natural := At_Place (Item, First + 3);
      Pic   : Picture_State renames Item.Picture;
      Frame : Frame_Header;
      Good  : Boolean;

      function Bytes return Byte_Array is
        (Item.Store.Data (Index_Of (Item, First + 4)
                          .. Index_Of (Item, Place'Min (Stop, First + 4 + 2 * Longest_Header)) - 1));
   begin
      Status := Ok;
      if Code = 16#0A# then
         if Pic.Data_Seen then
            Cut_Picture (Item, First + 4, Status);
         end if;
      elsif Code in 16#0D# .. 16#0F# then
         if Pic.Data_Seen then
            Cut_Picture (Item, First, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Begin_Unit (Item, First);
         if Stop - First > 4 then
            Learn (Item, Code, Bytes, Frame, Good, Status);
         else
            Good := False;
         end if;
         if Status /= Ok then
            return;
         elsif not Good then
            Item.Damaged := Item.Damaged or else not Item.Wait_Key;
         elsif Code = 16#0D# then
            if Pic.Described and then not Item.Shape.Known then
               Set_Setup (Item, Pic.First, First);
               Item.Shape.Known := True;
               Item.Shape.Codec := VC1;
            end if;
            Pic.Data_Seen := True;
            Pic.Commence := First;
            Pic.Kind := (case Frame.Kind is
                            when Intra => I_Picture,
                            when Predicted | Skipped => P_Picture,
                            when Bidirectional | Intra_Bidirectional => B_Picture);
            Pic.Key := Frame.Kind = Intra and then (Pic.Sets or else Item.Windows.Profile /= Advanced);
            Pic.Fields :=
              (if Item.Windows.Interlaced and then not Item.Windows.Segmented
               then 2 + Boolean'Pos (Frame.Repeat_First) else 2 * (1 + Frame.Repeats));
         else
            Pic.Sets := True;
            Pic.Described := Pic.Described or else Code = 16#0F#;
         end if;
      end if;
   end Read_VC1;

   ---------------------------------------------------------------------------------------------------------------
   --  H.264 pictures (Rec. ITU-T H.264 section 7.4.1.2.3).

   --  What a sequence parameter set tells of the pictures.
   procedure Describe (Item : in out Cutter; Set : AVC_Pictures.Sequence_Set) is
      S : Stream_Shape renames Item.Shape;
   begin
      if Set.Units > 0 and then Set.Scale > 0 then
         S.Rate_Above := Set.Scale;
         S.Rate_Below := 2 * Set.Units;
         Item.Frame_Lasts :=
           (if S.Rate_Below / S.Rate_Above >= 1_000 then 0
            else Tick (S.Rate_Below) * (Milli * Clock_Rate) / Tick (S.Rate_Above));
      elsif Item.Counted then
         --  Nothing tells the rate.
         S.Rate_Above := 25;
         S.Rate_Below := 1;
         Item.Frame_Lasts := Milli * Clock_Rate / 25;
      end if;
      S.Width := Set.Width;
      S.Height := Set.Height;
      S.Aspect_Width := Set.Aspect_Width;
      S.Aspect_Height := Set.Aspect_Height;
      S.Scan := (if Set.Frames_Only then Videolib.Tracks.Progressive else Videolib.Tracks.Unknown_Scan);
   end Describe;

   procedure Read_AVC (Item : in out Cutter; First, Stop : Place; Status : out Status_Code) is
      use AVC_Pictures;
      Pic  : Picture_State renames Item.Picture;
      Kind : constant Natural := At_Place (Item, First + 3) mod 32;

      --  A zero byte before the start code belongs to it (B.1.1).
      From : constant Place :=
        (if First > Item.Head and then At_Place (Item, First - 1) = 0 then First - 1 else First);

      function Bytes return Byte_Array is
        (Item.Store.Data (Index_Of (Item, First + 3) .. Index_Of (Item, Stop) - 1));

      Next  : Slice_Start;
      Good  : Boolean;
      Id    : Natural;
      Start : Place;   --  where a unit begins that this belongs to: at what stood before it, if that is of no other

      --  Take the slice Next, which may begin a picture. Without Base it is of a higher layer of scalable video whose
      --  lower layers have no picture there.
      procedure Take_Slice (Base : Boolean) is
         Other : constant Boolean :=
           Pic.Data_Seen and then (not Base or else not Pic.Based or else Starts_Picture (Pic.Slice, Next));
      begin
         Start := (if Pic.Prefix > 0 then Pic.Prefix - 1 else From);
         if Other and then not Item.Paired and then Completes_Frame (Item.Before, Next) then
            --  The other field of the frame; what times it says nothing of the next frame.
            Pic.Joined := True;
            Pic.Next_Sets := False;
            Item.Paired := True;
            Item.Before := Next;
            for M of Item.Marks loop
               M.Used := M.Used or else M.At_Place in Pic.Commence + 1 .. First;
            end loop;
         elsif Other then
            Cut_Picture (Item, Start, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
         Begin_Unit (Item, Start);
         if not Pic.Data_Seen then
            Pic.Data_Seen := True;
            Pic.Key := Base and then (Next.IDR or else (Next.Intra and then Pic.Sets));
            Pic.Second := Item.Before.Known and then not Item.Paired and then Completes_Frame (Item.Before, Next);
            Item.Paired := Pic.Second;
            Item.Before := Next;
            Pic.Opening := Next;
            if Base and then not Item.Shape.Known and then Pic.Described then
               Set_Setup (Item, Pic.First, From);
               Item.Shape.Known := True;
               Item.Shape.Codec := AVC;
            end if;
         elsif not Next.Intra and then not Pic.Joined then
            Pic.Key := False;
         end if;
         Pic.Based := Base;
         Pic.Rank := 0;
         Pic.Slice := Next;
      end Take_Slice;
   begin
      Status := Ok;
      case Kind is
         when 6 .. 9 | 15 .. 18 =>
            if Pic.Data_Seen
              and then ((Kind = 6 and then Item.Has_Views)
                        or else (Kind in 6 | 8 | 9 and then Pic.Slice.Field and then not Item.Paired))
            then
               --  Some streams of several views have messages between the views of a picture, and what stands here
               --  after a field may belong to the other field of its frame: whether the unit ends here shows with the
               --  next slice.
               if Pic.Prefix = 0 then
                  Pic.Prefix := From + 1;
               end if;
               if Kind = 6 then
                  Pic.Next_Sets := Pic.Next_Sets or else Has_Recovery_Point (Bytes);
               elsif Kind = 8 then
                  Read_Picture_Set (Item.Sets.all, Bytes, Good);
               end if;
               return;
            end if;
            Start := (if Pic.Prefix > 0 then Pic.Prefix - 1 else From);
            if Pic.Data_Seen then
               Cut_Picture (Item, Start, Status);
               if Status /= Ok then
                  return;
               end if;
            end if;
            Begin_Unit (Item, Start);
            Item.Has_Views := Item.Has_Views or else Kind = 15;
            if Kind = 15 then
               Read_Sequence_Set (Item.Sets.all, Bytes, Id, Good);
            elsif Kind = 7 then
               Read_Sequence_Set (Item.Sets.all, Bytes, Id, Good);
               if Good then
                  Describe (Item, Item.Sets.Sequences (Id));
                  Pic.Sets := True;
                  Pic.Described := True;
               end if;
            elsif Kind = 8 then
               Read_Picture_Set (Item.Sets.all, Bytes, Good);
            elsif Kind = 6 and then Has_Recovery_Point (Bytes) then
               Pic.Sets := True;
            end if;
         when 14 =>
            --  A prefix belongs to the slice after it.
            if not Pic.Data_Seen then
               Begin_Unit (Item, From);
            elsif Pic.Prefix = 0 then
               Pic.Prefix := From + 1;
            end if;
         when 20 | 21 =>
            --  Another view or layer of the picture.
            Item.Has_Views := True;
            if Is_Layer_Slice (Bytes) then
               Next := Read_Layer_Slice (Item.Sets.all, Bytes);
               if Next.Known then
                  --  F.7.4.1.2.4: the layers of a picture rise.
                  if not Pic.Data_Seen or else Layer_Of (Bytes) < Pic.Rank
                    or else (Layer_Of (Bytes) = Pic.Rank and then Starts_Picture (Pic.Upper, Next))
                  then
                     Take_Slice (Base => False);
                     if Status /= Ok then
                        return;
                     end if;
                  end if;
                  Pic.Rank := Layer_Of (Bytes);
                  Pic.Upper := Next;
               end if;
            end if;
            Pic.Prefix := 0;
            Pic.Next_Sets := False;
         when 1 | 2 | 5 =>
            Next := Read_Slice (Item.Sets.all, Bytes);
            if not Next.Known then
               --  Without its parameter sets, or damaged: nothing can be made of it.
               Item.Damaged := not Item.Wait_Key or else Item.Damaged;
            elsif not Next.Redundant then
               Take_Slice (Base => True);
            end if;
            Pic.Prefix := 0;
         when others =>
            null;
      end case;
   end Read_AVC;

   --  The units of other views or layers: those of a picture go together.
   procedure Read_Views (Item : in out Cutter; First, Stop : Place; Status : out Status_Code) is
      use type Interfaces.Unsigned_32;
      Pic  : Picture_State renames Item.Picture;
      Kind : constant Natural := At_Place (Item, First + 3) mod 32;
      From : constant Place :=
        (if First > Item.Head and then At_Place (Item, First - 1) = 0 then First - 1 else First);
      Layer : Interfaces.Unsigned_32 := 0;
      Again : Boolean := False;
   begin
      Status := Ok;
      if Kind = 20 and then First + 7 < Stop then
         --  view_id, or dependency_id and quality_id; then first_mb_in_slice, whose first bit is 1 for 0.
         for I in 4 .. 6 loop
            Layer := Layer * 256 + Interfaces.Unsigned_32 (At_Place (Item, First + Place (I)));
         end loop;
         Layer := (if Layer >= 16#80_0000# then Layer and 16#00_7F00# else Layer and 16#00_FFC0#);
         Again := Pic.Data_Seen and then Layer = Pic.Layer and then At_Place (Item, First + 7) >= 128;
      end if;
      if Pic.Data_Seen and then (Again or else Kind in 7 .. 9 | 15 | 24) then
         Cut_Picture (Item, From, Status);
         if Status /= Ok then
            return;
         end if;
      end if;
      Begin_Unit (Item, From);
      if Kind = 20 and then not Pic.Data_Seen then
         Pic.Data_Seen := True;
         Pic.Key := True;
         Pic.Layer := Layer;
      end if;
   end Read_Views;

   ---------------------------------------------------------------------------------------------------------------

   --  Read start codes until a unit is ready or bytes are missing.
   procedure Scan_Codes (Item : in out Cutter; Final : Boolean; Status : out Status_Code) is
      --  The next start code whose value is there, from Search on; Search moves to it, or to where to go on.
      function Next_Code return Boolean is
         P    : Place := Item.Search;
         Data : constant Buffers.Byte_Array_Access := Item.Store.Data;
         I    : Byte_Offset;
      begin
         while P + 3 < Item.Fill loop
            I := Index_Of (Item, P);
            if Data (I + 2) > 1 then
               P := P + 3;
            elsif Data (I) = 0 and then Data (I + 1) = 0 and then Data (I + 2) = 1 then
               Item.Search := P;
               return True;
            else
               P := P + 1;
            end if;
         end loop;
         Item.Search := Place'Max (Item.Search, P);
         return False;
      end Next_Code;

      First : Place;
      Found : Boolean;
   begin
      Status := Ok;
      if Item.Store.Is_Null then
         return;
      end if;
      Item.Search := Place'Max (Item.Search, Item.Head);
      while Item.Ready.Is_Empty or else Item.Anchor_Held loop
         Found := Next_Code;
         exit when not Found and then not Final;
         if Item.Has_Code then
            First := Item.Code_At;
            Item.Has_Code := False;
            declare
               Stop : constant Place := (if Found then Item.Search else Item.Fill);
            begin
               case Item.Form is
                  when MPEG_Video  => Read_MPEG (Item, First, Stop, Status);
                  when MPEG4_Video => Read_MPEG4 (Item, First, Stop, Status);
                  when VC1_Video   => Read_VC1 (Item, First, Stop, Status);
                  when AVC_Views   => Read_Views (Item, First, Stop, Status);
                  when others      => Read_AVC (Item, First, Stop, Status);
               end case;
            end;
            if Status /= Ok then
               return;
            end if;
         end if;
         if Found then
            Item.Has_Code := True;
            Item.Code_At := Item.Search;
            Item.Search := Item.Search + 3;
            if not Item.Picture.Started then
               --  Nothing before it is needed.
               Item.Head := (if Item.Form in AVC_Video | AVC_Views and then Item.Code_At > Item.Head
                             then Item.Code_At - 1
                             else Item.Code_At);
            end if;
         else
            if Item.Pending then
               Item.Pending := False;
               Cut_Picture (Item, Item.Pend_At, Status);
            elsif Item.Picture.Started then
               Cut_Picture (Item, Item.Fill, Status);
            end if;
            if Item.Anchor_Held then
               --  Its time: after all others.
               declare
                  Held : Unit renames Item.Ready (Item.Held_At);
               begin
                  if Item.Clock_Known then
                     Held.PTS := At_Tick (Ticks (Item.Clock));
                     Item.Clock := Item.Clock + Item.Anchor_Lasts;
                  end if;
               end;
               Item.Anchor_Held := False;
               Item.Anchor := False;
            end if;
            Item.Head := Item.Fill;
            return;
         end if;
         exit when Status /= Ok;
      end loop;
      if not Item.Picture.Started and then not Item.Has_Code and then Item.Search > Item.Head then
         Item.Head := Item.Search;
      end if;
   end Scan_Codes;

   ---------------------------------------------------------------------------------------------------------------
   --  Sound.

   --  Time a sound unit that starts at First and add its samples.
   procedure Post_Sound
     (Item : in out Cutter; Result : in out Unit; Samples : Natural; PTS : Timestamp; Rate : Positive)
   is
      function Time_Of (Count : Natural_64) return Tick is
        (Item.Time_From + Tick (Count * Clock_Rate / Natural_64 (Rate)));
   begin
      if PTS.Known then
         Item.Time_Known := True;
         Item.Time_From := PTS.Value;
         Item.Samples := 0;
      end if;
      if Samples = 0 then
         --  Its length is unknown.
         Item.Time_Known := False;
         Result.PTS := PTS;
         Result.DTS := PTS;
      elsif Item.Time_Known then
         Result.PTS := At_Tick (Time_Of (Item.Samples));
         Result.DTS := Result.PTS;
      end if;
      Result.Duration := Natural_64 (Time_Of (Item.Samples + Natural_64 (Samples)) - Time_Of (Item.Samples));
      Item.Samples := Item.Samples + Natural_64 (Samples);
      Result.Key := True;
      Result.Broken := Item.Broken;
      Item.Broken := False;
      Item.Ready.Append (Result);
   end Post_Sound;

   --  Up to Count bytes from P on.
   function Bytes_At (Item : Cutter; P : Place; Count : Positive) return Byte_Array is
     (if P >= Item.Fill then Byte_Array'(1 .. 0 => 0)
      else Item.Store.Data
        (Index_Of (Item, P) .. Index_Of (Item, Place'Min (P + Place (Count), Item.Fill)) - 1));

   procedure Cut_Frames (Item : in out Cutter; Final : Boolean; Status : out Status_Code) is
      Format : constant Frames.Frame_Format :=
        (case Item.Form is
            when MPEG_Sound => Frames.MPEG_Audio, when ADTS_Sound => Frames.ADTS, when AC3_Sound => Frames.AC3,
            when MLP_Sound  => Frames.MLP_Units,
            when others     => Frames.DTS);
      --  Units of MLP can be shorter than what tells them from chance; at the end the rest has to do.
      Least  : constant Positive :=
        (if Item.Form = MLP_Sound and then not Final then Frames.Header_Bytes else Frames.Least_Bytes (Format));

      function Shape_At (P : Place) return Frames.Frame_Shape is
        (Frames.Read_Frame (Format, Bytes_At (Item, P, Frames.Header_Bytes), Item.Streams));

      --  Whether a second header is of the same stream.
      function Same (Left, Right : Frames.Frame_Shape) return Boolean is
        (if Item.Form = MLP_Sound then Right.Valid
         else Right.Valid and then Left.Codec = Right.Codec and then Left.Lone = Right.Lone
         and then (Left.Rate = Right.Rate or else (Left.Lone and then (Left.Rate <= 1 or else Right.Rate = 0))));

      procedure Describe (Frame : Frames.Frame_Shape; First, Stop : Place) is
         S : Stream_Shape renames Item.Shape;

         procedure Append_Little (Value : Natural; Bytes : Positive) is
            Rest : Natural := Value;
         begin
            for I in 1 .. Bytes loop
               S.Setup.Append (Byte (Rest mod 256));
               Rest := Rest / 256;
            end loop;
         end Append_Little;
      begin
         S.Known := True;
         S.Codec := Frame.Codec;
         S.Sample_Rate := Frame.Rate;
         S.Channels := Frame.Channels;
         case Frame.Codec is
            when MP1  => S.Tag := To_Unbounded_String ("A_MPEG/L1");
            when MP2  => S.Tag := To_Unbounded_String ("A_MPEG/L2");
            when MP3  => S.Tag := To_Unbounded_String ("A_MPEG/L3");
            when AC3  => S.Tag := To_Unbounded_String ("A_AC3");
            when EAC3 => S.Tag := To_Unbounded_String ("A_EAC3");
            when DTS | TrueHD | MLP =>
               S.Tag := To_Unbounded_String
                 (case Frame.Codec is when DTS => "A_DTS", when MLP => "A_MLP", when others => "A_TRUEHD");
               declare
                  Data           : constant Byte_Array := Bytes_At (Item, First, Positive (Stop - First));
                  Rate, Channels : Natural;
               begin
                  Videolib.Internal.Sound_Streams.Learn (Frame.Codec, Data, Rate, Channels);
                  if Rate > 0 then
                     S.Sample_Rate := Rate;
                     S.Channels := Channels;
                     for B of Data loop
                        S.Setup.Append (B);
                     end loop;
                  end if;
               end;
            when others =>
               if Frame.Blocks = 1 then
                  S.Tag := To_Unbounded_String ("A_AAC");
                  for B of Frame.Setup loop
                     S.Setup.Append (B);
                  end loop;
               else
                  --  Only the header tells where the blocks end: a stream of ADTS frames, as WAVEFORMATEX names it.
                  Item.Keep_Header := True;
                  S.Tag := To_Unbounded_String ("wFormatTag 0x1600");
                  Append_Little (16#1600#, 2);
                  Append_Little (Frame.Channels, 2);
                  Append_Little (Frame.Rate, 4);
                  Append_Little (Frame.Bytes * Frame.Rate / Frame.Samples, 4);
                  Append_Little (1, 2);
                  Append_Little (0, 4);
               end if;
         end case;
      end Describe;

      First : Place;
      Stop  : Place;
      Frame : Frames.Frame_Shape;
      Count : Natural;
   begin
      Status := Ok;
      while Item.Ready.Is_Empty loop
         First := Item.Head;
         exit when Item.Fill - First < Place (Least);
         Frame := Shape_At (First);
         if not Frame.Valid then
            Item.Damaged := Item.Damaged or else Item.Locked;
            Item.Locked := False;
            Item.Streams := 0;
            Item.Head := First + 1;
            goto Continue;
         end if;
         if Frame.Streams > 0 then
            Item.Streams := Frame.Streams;
         end if;
         if Frame.Lone or else Item.Form = MLP_Sound then
            if Frame.Rate > 0 then
               Item.Lone_Rate := Frame.Rate;
               Item.Lone_Length := Frame.Samples;
            else
               --  When no header tells the length, times come from the packets alone.
               Frame.Rate := Integer'Max (Item.Lone_Rate, 1);
               Frame.Samples := Item.Lone_Length;
            end if;
         end if;
         Stop := First + Place (Frame.Bytes);
         if Byte_Count (Frame.Bytes) > Item.Max_Unit then
            Status := Over_Limit;
            return;
         end if;
         --  What belongs to it, and whether another follows: enough of the next header is needed for both.
         if Stop + Place (Least) > Item.Fill and then not Final then
            return;
         elsif Stop > Item.Fill then
            Item.Head := Item.Fill;
            return;
         end if;
         Count := Frame.Samples;
         if Item.Form = AC3_Sound then
            loop
               exit when Stop + Place (Least) > Item.Fill;
               declare
                  Next : constant Frames.Frame_Shape := Shape_At (Stop);
               begin
                  exit when not Next.Valid or else not Next.Dependent;
                  Stop := Stop + Place (Next.Bytes);
               end;
               if Stop + Place (Least) > Item.Fill and then not Final then
                  return;
               end if;
            end loop;
            if Frame.Dependent then
               --  Its first substream is missing.
               Item.Head := Place'Min (Stop, Item.Fill);
               goto Continue;
            end if;
         elsif Item.Form = DTS_Sound then
            declare
               --  The number of the last substream of this frame; a frame has none twice.
               Last : Integer := (if Frame.Lone then Frames.Extension_Index (Bytes_At (Item, First, 10)) else -1);
            begin
               loop
                  if Stop + 11 > Item.Fill and then not Final then
                     return;
                  end if;
                  if Stop < Item.Fill and then Item.Store.Data (Index_Of (Item, Stop)) = 0
                    and then Frames.Extension_Bytes (Bytes_At (Item, Stop + 1, 10)) > 0
                  then
                     --  A byte that fills up.
                     Stop := Stop + 1;
                  end if;
                  Count := Frames.Extension_Bytes (Bytes_At (Item, Stop, 10));
                  exit when Count = 0 or else Frames.Extension_Index (Bytes_At (Item, Stop, 10)) <= Last;
                  Last := Frames.Extension_Index (Bytes_At (Item, Stop, 10));
                  Stop := Stop + Place (Count);
               end loop;
            end;
            Count := Frame.Samples;
         end if;
         if Stop > Item.Fill then
            if not Final then
               return;
            end if;
            Stop := Item.Fill;
         end if;
         if not Item.Locked and then Stop + Place (Least) <= Item.Fill and then not Same (Frame, Shape_At (Stop)) then
            --  A chance likeness.
            Item.Streams := 0;
            Item.Head := First + 1;
            goto Continue;
         end if;
         Item.Locked := True;
         if not Item.Shape.Known then
            Describe (Frame, First, Stop);
         end if;
         declare
            Result    : Unit;
            PTS, DTS  : Timestamp;
            Changed   : constant Boolean :=
              Item.Form = ADTS_Sound and then not Item.Keep_Header
              and then (Frame.Blocks > 1 or else Frame.Setup (1) /= Item.Shape.Setup.Element (0)
                        or else Frame.Setup (2) /= Item.Shape.Setup.Element (1));
            Data_At   : constant Place := (if Item.Keep_Header then First else First + Place (Frame.Header));
         begin
            Find_Mark (Item, First, First, PTS, DTS, Result.Offset);
            if Changed then
               --  The decoder was set up for another form: its place stays silent.
               Item.Damaged := True;
               if PTS.Known then
                  Item.Time_Known := True;
                  Item.Time_From := PTS.Value;
                  Item.Samples := 0;
               end if;
               Item.Samples := Item.Samples + Natural_64 (Count);
            else
               Fill_Storage (Item, Data_At, Stop, Result, Status);
               if Status /= Ok then
                  return;
               end if;
               Post_Sound (Item, Result, Count, PTS, Frame.Rate);
            end if;
         end;
         Item.Head := Stop;
         <<Continue>>
      end loop;
   end Cut_Frames;

   procedure Cut_Elements (Item : in out Cutter; Final : Boolean; Status : out Status_Code) is
      First, Stop : Place;
      Length      : Natural;
   begin
      Status := Ok;
      while Item.Ready.Is_Empty loop
         First := Item.Head;
         exit when Item.Fill - First < LATM.Header_Bytes;
         Length := LATM.Element_Bytes (Bytes_At (Item, First, LATM.Header_Bytes));
         if Length = 0 then
            Item.Damaged := Item.Damaged or else Item.Locked;
            Item.Locked := False;
            Item.Head := First + 1;
            goto Continue;
         end if;
         Stop := First + LATM.Header_Bytes + Place (Length);
         if Stop > Item.Fill or else (Stop + LATM.Header_Bytes > Item.Fill and then not Final) then
            if Final then
               Item.Head := Item.Fill;
            end if;
            return;
         end if;
         if not Item.Locked and then Stop + LATM.Header_Bytes <= Item.Fill
           and then LATM.Element_Bytes (Bytes_At (Item, Stop, LATM.Header_Bytes)) = 0
         then
            Item.Head := First + 1;
            goto Continue;
         end if;
         Item.Locked := True;
         declare
            Data     : aliased constant Byte_Array := Bytes_At (Item, First + LATM.Header_Bytes, Length);
            List     : LATM.Payload_List;
            Count    : Natural;
            Outcome  : LATM.Outcome;
            Result   : Unit;
            PTS, DTS : Timestamp;
            use type LATM.Outcome;
         begin
            Find_Mark (Item, First, First, PTS, DTS, Result.Offset);
            LATM.Read_Element (Data, Item.Mux, List, Count, Outcome);
            if Outcome in LATM.Damaged | LATM.Unsupported then
               Item.Damaged := True;
            elsif Outcome = LATM.Good then
               if not Item.Shape.Known then
                  Item.Shape.Known := True;
                  Item.Shape.Codec := AAC;
                  Item.Shape.Tag := To_Unbounded_String ("A_AAC");
                  Item.Shape.Sample_Rate := Item.Mux.Rate;
                  Item.Shape.Channels := Item.Mux.Channels;
                  for I in 1 .. (Item.Mux.Setup_Bits + 7) / 8 loop
                     Item.Shape.Setup.Append (Item.Mux.Setup (Byte_Offset (I)));
                  end loop;
               end if;
               for I in 1 .. Count loop
                  Result.Size := Byte_Count (List (I).Bytes);
                  Result.Storage := Buffers.Null_Buffer;
                  if not Item.Quiet then
                     Buffers.Allocate (Result.Storage, Item.Account, Result.Size, Status);
                     if Status /= Ok then
                        return;
                     end if;
                     LATM.Copy (Data, List (I), Result.Storage.Data.all);
                  end if;
                  Post_Sound (Item, Result, Item.Mux.Samples, PTS, Item.Mux.Rate);
                  PTS := Unknown;
               end loop;
            end if;
         end;
         Item.Head := Stop;
         <<Continue>>
      end loop;
   end Cut_Elements;

   procedure Cut_Samples (Item : in out Cutter; Final : Boolean; Status : out Status_Code) is
      Layout   : PCM_Shape renames Item.PCM;
      Disc     : constant Boolean := Item.Form = Disc_PCM;
      --  Blu-ray discs store an even number of channels.
      Stored   : constant Natural := (if Disc then Layout.Channels else Layout.Channels + Layout.Channels mod 2);
      Wide     : constant Boolean := Layout.Bits > 16;
      --  Samples of each channel in a group, and its bytes.
      Together : constant Positive := (if Disc and then Wide then 2 else 1);
      Group    : constant Natural := Together * Stored * (if Disc then Layout.Bits else (if Wide then 24 else 16)) / 8;
      Out_Bytes : constant Positive := (if Wide then 3 else 2);

      Most     : constant := 8_192;

      --  Where channel C (from 0) of a Blu-ray group lies: the low-frequency channel comes last there, and the
      --  surround channels of 7.1 in another order.
      function Source_Of (C : Natural) return Natural is
        (if Disc then C
         else (case Layout.Layout is
                  when 9      => (case C is when 3 => 5, when 4 | 5 => C - 1, when others => C),
                  when 11     => (case C is when 3 => 7, when 4 => 4, when 5 => 5, when 6 => 3, when 7 => 6,
                                     when others => C),
                  when others => C));

      Limit    : Place;
      Groups   : Natural;
      Result   : Unit;
      PTS, DTS : Timestamp;
   begin
      Status := Ok;
      if Group = 0 or else Layout.Rate = 0 then
         Item.Head := Item.Ends;
         return;
      end if;
      while Item.Ready.Is_Empty loop
         --  Up to the next time that is told, or the end of the packet.
         Limit := (if Final then Item.Fill else Item.Ends);
         for M of Item.Marks loop
            if M.At_Place > Item.Head and then not M.Used then
               Limit := Place'Min (Limit, M.At_Place);
               exit;
            end if;
         end loop;
         exit when Limit <= Item.Head;
         Groups := Natural (Place'Min (Limit - Item.Head, Most)) / Group;
         if Groups = 0 then
            --  The rest of a group that lacks its other part.
            Item.Head := Limit;
         else
            Find_Mark (Item, Item.Head, Item.Head, PTS, DTS, Result.Offset);
            Result.Size := Byte_Count (Groups * Together * Layout.Channels * Out_Bytes);
            Result.Storage := Buffers.Null_Buffer;
            if not Item.Quiet then
               Buffers.Allocate (Result.Storage, Item.Account, Result.Size, Status);
               if Status /= Ok then
                  return;
               end if;
               declare
                  Data : constant Buffers.Byte_Array_Access := Result.Storage.Data;
                  Into : Byte_Offset := 1;

                  function Source (Offset : Natural) return Byte is
                    (Byte (At_Place (Item, Item.Head + Place (Offset))));

                  --  The low bits of sample S of a disc group with 20 or 24 bits.
                  function Low_Part (Base : Natural; S : Natural) return Byte is
                    (if Layout.Bits = 24 then Source (Base + 4 * Layout.Channels + S)
                     elsif S mod 2 = 0
                     then Byte (Natural (Source (Base + 4 * Layout.Channels + S / 2)) / 16 * 16)
                     else Byte (Natural (Source (Base + 4 * Layout.Channels + S / 2)) mod 16 * 16));
               begin
                  for G in 0 .. Groups - 1 loop
                     for S in 0 .. Together * Layout.Channels - 1 loop
                        declare
                           From : constant Natural :=
                             G * Group + (if Disc then 2 * S else Out_Bytes * Source_Of (S));
                        begin
                           Data (Into) := Source (From);
                           Data (Into + 1) := Source (From + 1);
                           if Wide then
                              Data (Into + 2) := (if Disc then Low_Part (G * Group, S) else Source (From + 2));
                           end if;
                           Into := Into + Byte_Offset (Out_Bytes);
                        end;
                     end loop;
                  end loop;
               end;
            end if;
            Item.Head := Item.Head + Place (Groups * Group);
            Post_Sound (Item, Result, Groups * Together, PTS, Layout.Rate);
         end if;
      end loop;
   end Cut_Samples;

   procedure Cut_Packets (Item : in out Cutter; Final : Boolean; Status : out Status_Code) is
      Result : Unit;
      Stop   : Place := (if Final then Item.Fill else Item.Ends);
   begin
      Status := Ok;
      for M of Item.Marks loop
         if M.At_Place > Item.Head then
            Stop := Place'Min (Stop, M.At_Place);
            exit;
         end if;
      end loop;
      if Stop <= Item.Head then
         return;
      end if;
      Find_Mark (Item, Item.Head, Item.Head, Result.PTS, Result.DTS, Result.Offset);
      Fill_Storage (Item, Item.Head, Stop, Result, Status);
      if Status = Ok then
         Result.Key := True;
         Result.Broken := Item.Broken;
         Item.Broken := False;
         Item.Ready.Append (Result);
         Item.Head := Stop;
      end if;
   end Cut_Packets;

   ---------------------------------------------------------------------------------------------------------------

   procedure Reserve_Sets (Item : in out Cutter; Status : out Status_Code) is
   begin
      Status := Ok;
      if Item.Form = AVC_Video and then Item.Sets = null then
         Memory_Budget.Reserve
           (Item.Account, Byte_Count (AVC_Pictures.Set_Store'Max_Size_In_Storage_Elements), Status);
         if Status = Ok then
            Item.Sets := new AVC_Pictures.Set_Store;
         end if;
      end if;
   end Reserve_Sets;

   function Reduced (Above, Below : Positive_64) return Ratio is
      A    : Long_Long_Integer := Long_Long_Integer (Above);
      B    : Long_Long_Integer := Long_Long_Integer (Below);
      Rest : Long_Long_Integer;
   begin
      while B > 0 loop
         Rest := A mod B;
         A := B;
         B := Rest;
      end loop;
      return (Above / Positive_64 (A), Below / Positive_64 (A));
   end Reduced;

   procedure Fill (Track : in out Videolib.Tracks.Track_Info; Shape : Stream_Shape) is
      use Videolib.Tracks;
   begin
      case Track.Kind is
         when Video_Track =>
            if Shape.Width > 0 and then Shape.Height > 0 then
               Track.Video.Size_Known := True;
               Track.Video.Coded_Width := Shape.Width;
               Track.Video.Coded_Height := Shape.Height;
            end if;
            if Shape.Aspect_Width > 0 and then Shape.Aspect_Height > 0 then
               Track.Video.Aspect_Known := True;
               Track.Video.Sample_Aspect := (Positive_64 (Shape.Aspect_Width), Positive_64 (Shape.Aspect_Height));
            end if;
            if Shape.Rate_Above > 0 then
               Track.Video.Rate_Known := True;
               Track.Video.Frame_Rate := Reduced (Positive_64 (Shape.Rate_Above), Positive_64 (Shape.Rate_Below));
            end if;
            Track.Video.Scan := Shape.Scan;
            Track.Video.Colour := Shape.Colour;
         when Audio_Track =>
            Track.Audio.Rate_Known := Shape.Sample_Rate > 0;
            Track.Audio.Sample_Rate := Natural_64 (Shape.Sample_Rate);
            Track.Audio.Channels_Known := Shape.Channels > 0;
            Track.Audio.Channels := Shape.Channels;
            Track.Audio.Bits_Known := Shape.Bits > 0;
            Track.Audio.Bits_Per_Sample := Shape.Bits;
         when Subtitle_Track | Other_Track =>
            null;
      end case;
   end Fill;

   procedure Prepare (Item : in out Cutter; Setup : Videolib.Tracks.Byte_Vectors.Vector; Status : out Status_Code) is
      Last  : constant Integer := Setup.Last_Index;
      From  : Natural := 0;
      Place : Natural := Setup.First_Index;
      Id    : Natural;
      Good  : Boolean;

      procedure Read_Unit (First, Stop : Natural) is
         Data : Byte_Array (1 .. Byte_Offset (Stop - First));
      begin
         for I in Data'Range loop
            Data (I) := Setup (First + Natural (I) - 1);
         end loop;
         if Item.Form = VC1_Video then
            if Data (1) in 16#0E# | 16#0F# then
               declare
                  Ignored : Codecs.VC1_Headers.Frame_Header;
               begin
                  Learn (Item, Natural (Data (1)), Data (2 .. Data'Last), Ignored, Good, Status);
               end;
            end if;
            return;
         end if;
         case Data (1) mod 32 is
            when 7 =>
               AVC_Pictures.Read_Sequence_Set (Item.Sets.all, Data, Id, Good);
               if Good then
                  Describe (Item, Item.Sets.Sequences (Id));
               end if;
            when 8 =>
               AVC_Pictures.Read_Picture_Set (Item.Sets.all, Data, Good);
            when others =>
               null;
         end case;
      end Read_Unit;
   begin
      if Item.Form = LATM_Sound then
         --  An element that brings the configuration, and payloads of no bytes: useSameStreamMux is its first bit.
         declare
            Data    : aliased Byte_Array := [1 .. Byte_Offset (Setup.Length) + 70 => 0];
            List    : LATM.Payload_List;
            Count   : Natural;
            Outcome : LATM.Outcome;
         begin
            for I in 1 .. Byte_Offset (Setup.Length) loop
               declare
                  Value : constant Natural := Natural (Setup.Element (Natural (I) - 1));
               begin
                  Data (I) := Data (I) + Byte (Value / 2);
                  Data (I + 1) := Byte ((Value rem 2) * 128);
               end;
            end loop;
            LATM.Read_Element (Data, Item.Mux, List, Count, Outcome);
            Status := Ok;
         end;
         return;
      end if;
      Reserve_Sets (Item, Status);
      if Status /= Ok or else (Item.Sets = null and then Item.Form /= VC1_Video) then
         return;
      end if;
      while Place + 2 <= Last loop
         if Setup (Place) = 0 and then Setup (Place + 1) = 0 and then Setup (Place + 2) = 1 then
            if From > 0 and then Place > From then
               Read_Unit (From, Place);
            end if;
            From := Place + 3;
            Place := From;
         else
            Place := Place + 1;
         end if;
      end loop;
      if From in 1 .. Last then
         Read_Unit (From, Last + 1);
      end if;
   end Prepare;

   procedure Take
     (Item : in out Cutter; Final : Boolean; Result : out Unit; Found : out Boolean; Status : out Status_Code) is
   begin
      Result := (others => <>);
      Found := False;
      Status := Ok;
      Reserve_Sets (Item, Status);
      if Status /= Ok then
         return;
      end if;
      if Item.Ready.Is_Empty or else (Item.Anchor_Held and then Item.Held_At = 1) then
         case Item.Form is
            when Whole_Packets => Cut_Packets (Item, Final, Status);
            when Video_Form    => Scan_Codes (Item, Final, Status);
            when LATM_Sound    => Cut_Elements (Item, Final, Status);
            when Disc_PCM | Blu_Ray_PCM => Cut_Samples (Item, Final, Status);
            when others        => Cut_Frames (Item, Final, Status);
         end case;
         if Status /= Ok then
            return;
         end if;
      end if;
      if not Item.Ready.Is_Empty and then not (Item.Anchor_Held and then Item.Held_At = 1) then
         Result := Item.Ready.First_Element;
         Item.Ready.Delete_First;
         if Item.Anchor_Held then
            Item.Held_At := Item.Held_At - 1;
         end if;
         Found := True;
      end if;
   end Take;

end Videolib.Internal.MPEG_Units;

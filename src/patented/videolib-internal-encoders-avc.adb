with Ada.Numerics.Long_Elementary_Functions;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Diagnostics;
with Videolib.Internal.Encoders.AVC_Headers;
with Videolib.Internal.Encoders.AVC_Search;
with Videolib.Internal.Work_Budget;

package body Videolib.Internal.Encoders.AVC is

   use Interfaces;
   use Videolib.Internal.Encoders.AVC_Headers;
   use Videolib.Internal.Encoders.AVC_Slices;
   use Videolib.Internal.Encoders.AVC_Writing;

   procedure Release is new Ada.Unchecked_Deallocation (Input, Input_Access);
   procedure Release is new Ada.Unchecked_Deallocation (Picture, Picture_Access);
   procedure Release is new Ada.Unchecked_Deallocation (Level_Store, Levels_Holder);

   ---------------------------------------------------------------------------------------------------------------

   function Room_For (Coder : AVC_Encoder) return Byte_Count is
     (Byte_Count (Coder.Most_Group + 1)
        * (Stills.Size_Of (16 * Coder.Width_MBs, 16 * Coder.Height_MBs, 16)
           + Lookahead.Size_Of (16 * Coder.Width_MBs, 16 * Coder.Height_MBs))
      + Byte_Count (Coder.Most_References + 1) * Size_Of (Coder.Width_MBs, Coder.Height_MBs)
      + Byte_Count (Coder.Width_MBs * Coder.Height_MBs) * (816 + 1_024));

   overriding procedure Configure
     (Coder  : in out AVC_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Frame_Shape : constant Shape := Shape_Of (Want, Like);
      Level       : Natural;
      Sequence, Pictures : Set_List (1 .. 1);
   begin
      Close (Coder);
      Coder.Want := Want;
      Check (Want, Like, Env, Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Width_MBs := Frame_Shape.Width_MBs;
      Coder.Height_MBs := Frame_Shape.Height_MBs;
      Coder.Most_Group := (if Frame_Shape.Between then 4 else 1);
      Coder.Most_References := Frame_Shape.Most_References;
      Level := Level_For (Want, Frame_Shape);
      if Level = 0 then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported,
            Detail => "no level of H.264 allows this size, frame rate and bit rate");
         Status := Unsupported_Feature;
         return;
      end if;
      Memory_Budget.Reserve (Env.Account, Room_For (Coder), Status);
      if Status /= Ok then
         return;
      end if;
      Coder.Account := Env.Account;
      Coder.Reserved := Room_For (Coder);
      begin
         for K in 1 .. Coder.Most_Group + 1 loop
            Coder.Inputs (K) := new Input;
            Stills.Allocate (Coder.Inputs (K).Picture, Like.Visible_Width, Like.Visible_Height, 16);
            Lookahead.Allocate (Coder.Inputs (K).Small, 16 * Coder.Width_MBs, 16 * Coder.Height_MBs);
         end loop;
         for K in 1 .. Coder.Most_References + 1 loop
            Coder.Pool (K) := new Picture;
            Allocate (Coder.Pool (K).all, Coder.Width_MBs, Coder.Height_MBs);
         end loop;
         Coder.Levels := new Level_Store (0 .. Coder.Width_MBs * Coder.Height_MBs - 1);
      exception
         when Storage_Error =>
            Close (Coder);
            Status := Out_Of_Memory;
            return;
      end;
      if Want.Bit_Rate > 0 then
         Coder.Control := Rate_Control.Start (Want.Bit_Rate, Want.Rate);
      end if;

      Write_Sets (Coder.Writer, Want, Like, Frame_Shape, Level, Sequence (1), Pictures (1));
      Describe (Track, Want, Like, Level, Sequence, Pictures);
   end Configure;

   overriding procedure Close (Coder : in out AVC_Encoder) is
   begin
      for I of Coder.Inputs loop
         if I /= null then
            Stills.Free (I.Picture);
            Lookahead.Free (I.Small);
            Release (I);
         end if;
      end loop;
      for P of Coder.Pool loop
         if P /= null then
            Free (P.all);
            Release (P);
         end if;
      end loop;
      Release (Coder.Levels);
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
      Coder.Waiting := [others => null];
      Coder.Waiting_Count := 0;
      Coder.Last := null;
      Coder.Taken := 0;
      Coder.References := [others => null];
      Coder.Reference_Count := 0;
      Coder.Any_Key := False;
      Coder.Last_Key := 0;
      Coder.Key_Number := 0;
      Coder.Number := 0;
      Coder.Serial := 0;
      Coder.Seen := [others => False];
   end Close;

   ---------------------------------------------------------------------------------------------------------------
   --  A picture.

   --  @enum Key One that decoding can start at. @enum Alone Predicted from nothing. @enum Forward From earlier ones.
   --  @enum Middle From both sides, for others to be predicted from. @enum Between From both sides.
   type Role is (Key, Alone, Forward, Middle, Between);

   procedure Write_Header (Coder : in out AVC_Encoder; S : Slice; Part : Role) is
      W : Bit_Writer renames Coder.Writer;

      --  Put the references into the order of List, where it is not theirs already.
      procedure Put_Order is
         Modified : Boolean := False;
         Guess    : Integer := S.Current.Number;
         Now      : Integer;
         Move     : Integer;
      begin
         for K in 0 .. S.Count - 1 loop
            Modified := Modified or else S.Lists (K) /= Coder.References (K + 1);
         end loop;
         Put_Flag (W, Modified);
         if Modified then
            for K in 0 .. S.Count - 1 loop
               Now := S.Lists (K).Number;
               if Now > S.Current.Number then
                  Now := Now - 2 ** Number_Bits;
               end if;
               Move := Now - Guess;
               Put_UE (W, (if Move > 0 then 1 else 0));
               Put_UE (W, abs Move - 1);
               Guess := Now;
            end loop;
            Put_UE (W, 3);
         end if;
      end Put_Order;
   begin
      Clear (W);
      Reserve (W, 256);
      Put_UE (W, 0);
      Put_UE (W, (case S.Kind is when P_Slice => 5, when B_Slice => 6, when I_Slice => 7));
      Put_UE (W, Boolean'Pos (Coder.Want.Second_Sets));
      Put (W, S.Current.Number, Number_Bits);
      if Part = Key then
         Put_UE (W, Coder.Key_Number);
      end if;
      Put (W, S.Current.Order mod 2 ** Order_Bits, Order_Bits);
      if S.Kind = B_Slice then
         Put_Flag (W, True);                     --  direct_spatial_mv_pred_flag
      end if;
      if S.Kind /= I_Slice then
         Put_Flag (W, True);
         Put_UE (W, S.Count - 1);
         if S.Kind = B_Slice then
            Put_UE (W, S.Later_Count - 1);
            Put_Flag (W, False);
            Put_Flag (W, False);
         else
            Put_Order;
         end if;
      end if;
      if Part = Key then
         Put_Flag (W, False);
         Put_Flag (W, False);
      elsif Part /= Between then
         Put_Flag (W, False);
      end if;
      if S.Arithmetic and then S.Kind /= I_Slice then
         Put_UE (W, 0);
      end if;
      Put_SE (W, S.QP - 26);
      Put_UE (W, 0);
      Put_SE (W, 0);
      Put_SE (W, 0);
      if S.Arithmetic then
         Align_With_Ones (W);
      end if;
   end Write_Header;

   --  The references for a picture: those before it, the nearest first, and those after it.
   procedure Fill_Lists (Coder : AVC_Encoder; S : in out Slice) is
      Most : constant Positive := (case Coder.Want.Effort_Level is when Fast => 1, when Normal => 2, when Best => 4);

      --  Add the nearest that is not in List yet, before or after.
      procedure Fill (List : in out Reference_List; Count : out Natural; After : Boolean) is
         Next : Picture_Access;
         Bound : Integer := S.Current.Order;
      begin
         Count := 0;
         loop
            Next := null;
            for P of Coder.References (1 .. Coder.Reference_Count) loop
               if (if After then P.Order > Bound else P.Order < Bound)
                 and then (Next = null or else (if After then P.Order < Next.Order else P.Order > Next.Order))
               then
                  Next := P;
               end if;
            end loop;
            exit when Next = null or else Count = Most;
            List (Count) := Next;
            Count := Count + 1;
            Bound := Next.Order;
         end loop;
      end Fill;

      --  Clause 8.4.2.3.1.
      function Weight (A, B : Picture) return Integer is
         TB : constant Integer := Integer'Max (-128, Integer'Min (127, S.Current.Order - A.Order));
         TD : constant Integer := Integer'Max (-128, Integer'Min (127, B.Order - A.Order));
         TX, Factor : Integer;
      begin
         if TD = 0 then
            return 32;
         end if;
         TX := (16_384 + abs (TD / 2)) / TD;
         Factor := TB * TX + 32;
         Factor := (Factor - Factor mod 64) / 64;
         Factor := Integer'Max (-1_024, Integer'Min (1_023, Factor));
         Factor := (Factor - Factor mod 4) / 4;
         return (if Factor in -64 .. 128 then Factor else 32);
      end Weight;
   begin
      Fill (S.Lists, S.Count, After => False);
      if S.Kind = B_Slice then
         Fill (S.Later, S.Later_Count, After => True);
         for A in 0 .. S.Count - 1 loop
            for B in 0 .. S.Later_Count - 1 loop
               S.Weights (A, B) := Weight (S.Lists (A).all, S.Later (B).all);
            end loop;
         end loop;
      end if;
   end Fill_Lists;

   function Step_To_QP (Step : Long_Float) return Integer is
     (Integer (4.0 + 6.0 * Ada.Numerics.Long_Elementary_Functions.Log (Long_Float'Max (Step, 0.01), 2.0)));

   --  How far the quantiser of a picture is from that of one predicted from earlier ones.
   function Offset (Part : Role) return Integer is
     (case Part is when Key | Alone => -5, when Forward => 0, when Middle => 2, when Between => 3);

   procedure Code_Picture
     (Coder  : in out AVC_Encoder;
      Item   : in out Input;
      Part   : Role;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : in out Status_Code)
   is
      use Ada.Numerics.Long_Elementary_Functions;
      S      : aliased Slice;
      Unit   : Byte_Lists.Byte_List;
      Base   : Integer;
      Step   : Long_Float := 1.0;
      Factor : constant Long_Float := 2.0 ** (Long_Float (Offset (Part)) / 6.0);
      Over   : Long_Float;
   begin
      Work_Budget.Charge
        (Env.Work, Natural_64 (Coder.Width_MBs) * Natural_64 (Coder.Height_MBs) * 256
         * (case Coder.Want.Effort_Level is when Fast => 1, when Normal => 2, when Best => 4), Status);
      if Status /= Ok then
         return;
      end if;
      if Part = Key then
         Coder.Reference_Count := 0;
         Coder.Number := 0;
         Coder.Key_Number := (if Coder.Any_Key then (Coder.Key_Number + 1) mod 256 else 0);
         Coder.Last_Key := Item.Number;
         Coder.Any_Key := True;
      end if;
      for P of Coder.Pool loop
         if P /= null and then not (for some R of Coder.References (1 .. Coder.Reference_Count) => R = P) then
            S.Current := P;
            exit;
         end if;
      end loop;
      S.Current.Order := 2 * Integer (Item.Number - Coder.Last_Key);
      S.Current.Number := Coder.Number;
      Coder.Serial := Coder.Serial + 1;
      S.Current.Serial := Integer_64 (Coder.Serial);
      S.Kind := (case Part is when Key | Alone => I_Slice, when Forward => P_Slice, when Middle | Between => B_Slice);
      S.Arithmetic := Coder.Want.Profile /= Baseline;
      S.Large := Coder.Want.Profile = High;
      if S.Kind /= I_Slice then
         Fill_Lists (Coder, S);
      end if;

      if Coder.Want.Bit_Rate > 0 then
         Rate_Control.Plan_Step
           (Coder.Control,
            Long_Float (if S.Kind = I_Slice then Item.Costs.Alone else Item.Costs.Moved), Step);
         Base := Step_To_QP (Step) + Offset (Part);
      else
         Base := Quantiser_For (Coder.Want.Quality) + Offset (Part);
      end if;
      for Turn in 1 .. 3 loop
         S.QP := Integer'Max (10, Integer'Min (51, Base));
         if not Coder.Seen (S.Kind) then
            Set_Contexts (Coder.Engine, (if S.Kind = I_Slice then 0 else 1), S.QP);
            Coder.States (S.Kind) := States (Coder.Engine);
         end if;
         declare
            Costs : aliased constant Bin_Costs := Costs_Of (Coder.States (S.Kind));
         begin
            AVC_Search.Analyse (S, Item.Picture, Coder.Want.Effort_Level, Costs, Coder.Levels.all, Env.Pool);
         end;
         Write_Header (Coder, S, Part);
         Set_Contexts (Coder.Engine, (if S.Kind = I_Slice then 0 else 1), S.QP);
         Write (S, Coder.Levels.all, Coder.Engine, Coder.Writer);
         exit when Coder.Want.Bit_Rate = 0 or else S.QP = 51 or else Turn = 3;
         Over := Rate_Control.Excess (Coder.Control, Natural_64 (Length_In_Bits (Coder.Writer)));
         exit when Over <= 1.0;
         Work_Budget.Charge
           (Env.Work, Natural_64 (Coder.Width_MBs) * Natural_64 (Coder.Height_MBs) * 256, Status);
         if Status /= Ok then
            return;
         end if;
         Base := S.QP + 1 + Integer (Long_Float'Ceiling (6.0 * Log (Over, 2.0)));
      end loop;
      Coder.States (S.Kind) := States (Coder.Engine);
      Coder.Seen (S.Kind) := True;
      if Coder.Want.Bit_Rate > 0 then
         Rate_Control.Note
           (Coder.Control, Natural_64 (Length_In_Bits (Coder.Writer)),
            2.0 ** ((Long_Float (S.QP) - 4.0) / 6.0), Factor);
      end if;
      Complete (S.Current.all, S.Lists, S.Later, S.QP, Part /= Between, Env.Pool);
      Add_Unit (Coder.Writer,
                (case Part is when Key => IDR_Unit, when Between => Other_Unit, when others => Kept_Unit), True, Unit);
      if Coder.Want.Rebuild then
         Sink.Rebuilt (Item.Number, 0, S.Current.Luma (0).all, S.Current.Origin, S.Current.Stride);
         Sink.Rebuilt (Item.Number, 1, S.Current.Chroma (1).all, 0, 8 * Coder.Width_MBs);
         Sink.Rebuilt (Item.Number, 2, S.Current.Chroma (2).all, 0, 8 * Coder.Width_MBs);
      end if;
      Sink.Emit (Unit, Item.Number, Part = Key);
      if Part /= Between then
         for K in reverse 2 .. Coder.Most_References loop
            Coder.References (K) := Coder.References (K - 1);
         end loop;
         Coder.References (1) := S.Current;
         Coder.Reference_Count := Natural'Min (Coder.Reference_Count + 1, Coder.Most_References);
         Coder.Number := (Coder.Number + 1) mod 2 ** Number_Bits;
      end if;
   end Code_Picture;

   ---------------------------------------------------------------------------------------------------------------
   --  Groups.

   --  How many of the first Most waiting pictures to code as a group: many where little changes.
   function Group_Size (Coder : AVC_Encoder; Most : Positive) return Positive is
      Alone, Moved : Natural_64 := 0;
   begin
      for I of Coder.Waiting (1 .. Most) loop
         Alone := Alone + I.Costs.Alone;
         Moved := Moved + I.Costs.Moved;
      end loop;
      return (if Moved * 10 <= Alone * 7 then Most
              elsif Moved * 10 <= Alone * 9 then Positive'Min (Most, 2)
              else 1);
   end Group_Size;

   --  Code waiting pictures; all of them if there are no more to come.
   procedure Code_Groups
     (Coder  : in out AVC_Encoder;
      Final  : Boolean;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : in out Status_Code)
   is
      Interval : constant Natural_64 := Natural_64 (Coder.Want.Key_Interval);
      Size     : Positive;
      Since    : Natural_64;
      Middle_One : Natural;

      procedure Code (Index : Positive; Part : Role) is
      begin
         if Status = Ok then
            Code_Picture (Coder, Coder.Waiting (Index).all, Part, Env, Sink, Status);
         end if;
      end Code;
   begin
      while Status = Ok and then Coder.Waiting_Count > 0
        and then (Final or else Coder.Waiting_Count >= Coder.Most_Group)
      loop
         Size := 1;
         Since := Coder.Waiting (1).Number - Coder.Last_Key;
         if not Coder.Any_Key or else Since >= Interval
           or else (Coder.Waiting (1).Cut and then Since >= Natural_64'Min (Interval / 10, 12))
         then
            Code (1, Key);
         elsif Coder.Waiting (1).Cut then
            Code (1, Alone);
         else
            Size := Positive'Min (Coder.Waiting_Count, Coder.Most_Group);
            Size := Positive (Natural_64'Min (Natural_64 (Size), Interval - Since));
            for K in 2 .. Size loop
               if Coder.Waiting (K).Cut then
                  Size := K - 1;
                  exit;
               end if;
            end loop;
            if Size > 1 then
               Size := Group_Size (Coder, Size);
            end if;
            Code (Size, Forward);
            if Size = 2 then
               Code (1, Between);
            elsif Size > 2 then
               Middle_One := Size / 2 + Size mod 2;
               Code (Middle_One, Middle);
               for K in 1 .. Size - 1 loop
                  if K /= Middle_One then
                     Code (K, Between);
                  end if;
               end loop;
            end if;
         end if;
         for K in Size + 1 .. Coder.Waiting_Count loop
            Coder.Waiting (K - Size) := Coder.Waiting (K);
         end loop;
         Coder.Waiting_Count := Coder.Waiting_Count - Size;
      end loop;
   end Code_Groups;

   overriding procedure Encode
     (Coder  : in out AVC_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Next : Input_Access;
   begin
      Status := Ok;
      Work_Budget.Charge
        (Env.Work, Natural_64 (Coder.Width_MBs) * Natural_64 (Coder.Height_MBs) * 256, Status);
      if Status /= Ok then
         return;
      end if;
      for I of Coder.Inputs loop
         if I /= null and then I /= Coder.Last
           and then not (for some W of Coder.Waiting (1 .. Coder.Waiting_Count) => W = I)
         then
            Next := I;
            exit;
         end if;
      end loop;
      Stills.Take (Next.Picture, Frame);
      Lookahead.Draw (Next.Small, Next.Picture);
      Next.Costs :=
        (if Coder.Last = null then Lookahead.Compare (Next.Small, Next.Small, Env.Pool)
         else Lookahead.Compare (Next.Small, Coder.Last.Small, Env.Pool));
      Next.Cut := Coder.Last /= null and then Next.Costs.Fresh > 600
        and then Next.Costs.Moved * 10 > Next.Costs.Alone * 7;
      Next.Number := Coder.Taken;
      Coder.Taken := Coder.Taken + 1;
      Coder.Last := Next;
      Coder.Waiting_Count := Coder.Waiting_Count + 1;
      Coder.Waiting (Coder.Waiting_Count) := Next;
      Code_Groups (Coder, False, Env, Sink, Status);
   end Encode;

   overriding procedure Flush
     (Coder  : in out AVC_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code) is
   begin
      Status := Ok;
      Code_Groups (Coder, True, Env, Sink, Status);
   end Flush;

end Videolib.Internal.Encoders.AVC;

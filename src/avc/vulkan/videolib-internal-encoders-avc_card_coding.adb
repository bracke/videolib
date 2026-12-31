with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;
with Videolib.Cards;
with Videolib.Diagnostics;
with Videolib.Internal.Encoders.AVC;
with Videolib.Internal.Encoders.AVC_Headers;
with Videolib.Internal.Encoders.AVC_Writing;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Work_Budget;

package body Videolib.Internal.Encoders.AVC_Card_Coding is

   package Sessions renames AVC_Card_Sessions;
   use Videolib.Internal.Vulkan.Devices;
   use type Sessions.Role;
   use type Videolib.Cards.Card_Use;

   procedure Free is new Ada.Unchecked_Deallocation (Video_Encoder'Class, Encoder_Access);

   --  What Software gives, with the numbers the pictures have here.
   type Moved_Sink (Inner : not null access Packet_Sink'Class) is limited new Packet_Sink with record
      Base : Natural_64 := 0;
   end record;

   overriding procedure Emit
     (Sink : in out Moved_Sink; Data : Byte_Lists.Byte_List; Picture : Natural_64; Key : Boolean; Length : Tick := -1)
   is
   begin
      Sink.Inner.Emit (Data, Picture + Sink.Base, Key, Length);
   end Emit;

   function Place (Coder : Card_Encoder; Index : Natural) return Natural is ((Coder.First + Index) mod Most_Held);

   procedure Leave_Card (Coder : in out Card_Encoder) is
   begin
      Sessions.Close (Coder.Session);
      Coder.Active := False;
      Stills.Free (Coder.Picture);
      if Coder.Reserved > 0 then
         Memory_Budget.Release (Coder.Account, Coder.Reserved);
         Coder.Reserved := 0;
      end if;
   end Leave_Card;

   overriding procedure Close (Coder : in out Card_Encoder) is
   begin
      Leave_Card (Coder);
      if Coder.Software /= null then
         Coder.Software.Close;
         Free (Coder.Software);
      end if;
      for H of Coder.Held loop
         H.Frame := Videolib.Frames.Null_Frame;
         H.Data.Clear;
      end loop;
      Coder.First := 0;
      Coder.Sent := 0;
      Coder.Count := 0;
      Coder.Taken := 0;
      Coder.Base := 0;
      Coder.Spare := False;
      Coder.Delay_By := 0;
   end Close;

   --  Open the session and describe the stream; without success the card is left and Reason tells why.
   procedure Try_Card
     (Coder  : in out Card_Encoder;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Result : out Verdict;
      Reason : out Ada.Strings.Unbounded.Unbounded_String)
   is
      Room     : constant Byte_Count := Stills.Size_Of (Coder.Like.Visible_Width, Coder.Like.Visible_Height, 16);
      Status   : Status_Code;
      Sequence, Pictures : AVC_Headers.Set_List (1 .. 2);
      Second   : Plan := Coder.Want;
      Level    : Natural := 0;
   begin
      Sessions.Open (Coder.Session, Coder.Want, Coder.Like, Env.Account, Result, Reason);
      if Result /= Fine then
         return;
      end if;
      Coder.Active := True;
      Memory_Budget.Reserve (Env.Account, Room, Status);
      if Status /= Ok then
         Reason := Ada.Strings.Unbounded.To_Unbounded_String ("too little memory for encoding on the graphics card");
         Result := No_Room;
         Leave_Card (Coder);
         return;
      end if;
      Coder.Account := Env.Account;
      Coder.Reserved := Room;
      Stills.Allocate (Coder.Picture, Coder.Like.Visible_Width, Coder.Like.Visible_Height, 16);
      Sessions.Read_Sets (Coder.Session, Sequence (1), Pictures (1), Result);
      if Result /= Fine then
         Reason := Ada.Strings.Unbounded.To_Unbounded_String ("the graphics card could not be prepared");
         Leave_Card (Coder);
         return;
      end if;
      Coder.Delay_By := Sessions.Shape_Of (Coder.Session).Reordering;

      --  Those of the encoder that goes on when the card stops working.
      Second.Second_Sets := True;
      if Env.Card /= Videolib.Cards.Require then
         Level := AVC_Headers.Level_For (Second, AVC_Headers.Shape_Of (Second, Coder.Like));
      end if;
      Coder.Spare := Level > 0;
      if Coder.Spare then
         declare
            Shape  : constant AVC_Headers.Shape := AVC_Headers.Shape_Of (Second, Coder.Like);
            Writer : AVC_Writing.Bit_Writer;
         begin
            AVC_Headers.Write_Sets (Writer, Second, Coder.Like, Shape, Level, Sequence (2), Pictures (2));
            Coder.Delay_By := Natural'Max (Coder.Delay_By, Shape.Reordering);
         end;
      end if;
      AVC_Headers.Describe
        (Track, Coder.Want, Coder.Like, Natural'Max (Level, Sessions.Level_Of (Coder.Session)),
         Sequence (1 .. (if Coder.Spare then 2 else 1)), Pictures (1 .. (if Coder.Spare then 2 else 1)));
   end Try_Card;

   overriding procedure Configure
     (Coder  : in out Card_Encoder;
      Like   : Videolib.Frames.Frame_Info;
      Want   : Plan;
      Env    : in out Codecs.Environment;
      Track  : in out Videolib.Tracks.Track_Info;
      Status : out Status_Code)
   is
      Reason : Ada.Strings.Unbounded.Unbounded_String;
      Result : Verdict;
   begin
      Close (Coder);
      Coder.Want := Want;
      Coder.Like := Like;
      Coder.Track := Track;
      AVC_Headers.Check (Want, Like, Env, Status);
      if Status /= Ok then
         return;
      end if;
      Try_Card (Coder, Env, Track, Result, Reason);
      if Result = Fine then
         return;
      end if;
      Videolib.Diagnostics.Add
        (Env.Diagnostics, Videolib.Diagnostics.Codec_Card_Not_Used,
         (if Env.Card = Videolib.Cards.Require then Videolib.Diagnostics.Error else Videolib.Diagnostics.Information),
         Ada.Strings.Unbounded.To_String (Reason));
      if Env.Card = Videolib.Cards.Require then
         Status := (if Result = No_Room then Over_Limit else Unsupported_Feature);
         return;
      end if;
      Coder.Software := new AVC.AVC_Encoder;
      Coder.Software.Configure (Like, Want, Env, Track, Status);
   end Configure;

   --  The card has stopped working: let the processor go on with every picture whose packet is missing.
   procedure Fall_Back
     (Coder : in out Card_Encoder; Env : in out Codecs.Environment; Sink : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Track : Videolib.Tracks.Track_Info := Coder.Track;
      Moved : Moved_Sink (Sink'Access);
      Wanted : Plan := Coder.Want;
      Left  : Natural := Coder.Count;
   begin
      Leave_Card (Coder);
      if not Coder.Spare then
         Videolib.Diagnostics.Add
           (Env.Diagnostics, Videolib.Diagnostics.Codec_Card_Lost, Detail => "the graphics card stopped working");
         Status := Io_Error;
         return;
      end if;
      Videolib.Diagnostics.Add
        (Env.Diagnostics, Videolib.Diagnostics.Codec_Card_Lost, Videolib.Diagnostics.Warning,
         "encoding goes on without the graphics card");
      Wanted.Second_Sets := True;
      Coder.Software := new AVC.AVC_Encoder;
      Coder.Software.Configure (Coder.Like, Wanted, Env, Track, Status);
      Coder.Base := Coder.Taken - Natural_64 (Coder.Count);
      Moved.Base := Coder.Base;
      --  In the order they are shown in.
      for Number in Coder.Base .. Coder.Taken - 1 loop
         exit when Status /= Ok;
         for H of Coder.Held loop
            if not H.Frame.Is_Null and then H.Number = Number then
               Coder.Software.Encode (H.Frame, Env, Moved, Status);
               H.Frame := Videolib.Frames.Null_Frame;
               H.Data.Clear;
               Left := Left - 1;
               exit;
            end if;
         end loop;
      end loop;
      pragma Assert (Status /= Ok or else Left = 0);
      Coder.Count := 0;
      Coder.Sent := 0;
   end Fall_Back;

   --  Have the oldest picture under way, and give on what is complete.
   procedure Collect (Coder : in out Card_Encoder; Sink : in out Packet_Sink'Class; Result : out Verdict) is
      Index : constant Natural := Coder.Sent - Sessions.Under_Way (Coder.Session);
   begin
      declare
         H : Held_Picture renames Coder.Held (Place (Coder, Index));
      begin
         H.Data.Clear;
         Sessions.Collect (Coder.Session, H.Data, Result);
         if Result /= Fine then
            return;
         end if;
         H.Done := True;
         if not H.Ends then
            return;
         end if;
      end;
      for K in 0 .. Index loop
         declare
            H : Held_Picture renames Coder.Held (Coder.First);
         begin
            Sink.Emit (H.Data, H.Number, H.Part = Sessions.Key);
            H.Frame := Videolib.Frames.Null_Frame;
            H.Data.Clear;
            H.Done := False;
         end;
         Coder.First := (Coder.First + 1) mod Most_Held;
         Coder.Count := Coder.Count - 1;
         Coder.Sent := Coder.Sent - 1;
      end loop;
   end Collect;

   --  Give the next one that waits to the card.
   procedure Send (Coder : in out Card_Encoder; Sink : in out Packet_Sink'Class; Result : out Verdict) is
   begin
      Result := Fine;
      if Sessions.Under_Way (Coder.Session) = Sessions.Most_Under_Way then
         Collect (Coder, Sink, Result);
         if Result /= Fine then
            return;
         end if;
      end if;
      declare
         H : Held_Picture renames Coder.Held (Place (Coder, Coder.Sent));
      begin
         if not Sessions.Is_Here (Coder.Session, H.Frame) then
            Stills.Take (Coder.Picture, H.Frame);
         end if;
         Sessions.Encode
           (Coder.Session, H.Part, H.Order,
            AVC_Headers.Quantiser_For (Coder.Want.Quality)
            + (case H.Part is when Sessions.Key => -5, when Sessions.Forward => 0, when Sessions.Between => 3),
            H.Frame, Coder.Picture, Result);
      end;
      if Result = Fine then
         Coder.Sent := Coder.Sent + 1;
      end if;
   end Send;

   --  Code the pictures that wait as one group: the last one first, those before it between.
   procedure Send_Group (Coder : in out Card_Encoder; Sink : in out Packet_Sink'Class; Result : out Verdict) is
      Waiting : constant Natural := Coder.Count - Coder.Sent;

      procedure Swap (Left, Right : Natural) is
         A : Held_Picture renames Coder.Held (Place (Coder, Left));
         B : Held_Picture renames Coder.Held (Place (Coder, Right));
         Frame  : constant Videolib.Frames.Frame := A.Frame;
         Number : constant Natural_64 := A.Number;
         Order  : constant Natural := A.Order;
      begin
         A.Frame := B.Frame;
         A.Number := B.Number;
         A.Order := B.Order;
         B.Frame := Frame;
         B.Number := Number;
         B.Order := Order;
      end Swap;
   begin
      Result := Fine;
      for K in reverse Coder.Sent + 1 .. Coder.Count - 1 loop
         Swap (K - 1, K);
      end loop;
      for K in 0 .. Waiting - 1 loop
         declare
            H : Held_Picture renames Coder.Held (Place (Coder, Coder.Sent + K));
         begin
            H.Part :=
              (if K > 0 then Sessions.Between elsif H.Order = 0 then Sessions.Key else Sessions.Forward);
            H.Ends := K = Waiting - 1;
            H.Done := False;
         end;
      end loop;
      for K in 1 .. Waiting loop
         Send (Coder, Sink, Result);
         exit when Result /= Fine;
      end loop;
   end Send_Group;

   overriding procedure Encode
     (Coder  : in out Card_Encoder;
      Frame  : Videolib.Frames.Frame;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Result : Verdict := Fine;
      Order  : Natural;
   begin
      if Coder.Software /= null then
         declare
            Moved : Moved_Sink (Sink'Access);
         begin
            Moved.Base := Coder.Base;
            Coder.Software.Encode (Frame, Env, Moved, Status);
         end;
         return;
      end if;
      Status := Ok;
      Work_Budget.Charge
        (Env.Work, (Natural_64 (Coder.Like.Visible_Width) + 15) * (Natural_64 (Coder.Like.Visible_Height) + 15),
         Status);
      if Status /= Ok then
         return;
      end if;
      Order := Natural (Coder.Taken mod Natural_64 (Coder.Want.Key_Interval));
      declare
         H : Held_Picture renames Coder.Held (Place (Coder, Coder.Count));
      begin
         H.Frame := Frame;
         H.Number := Coder.Taken;
         H.Order := Order;
      end;
      Coder.Count := Coder.Count + 1;
      Coder.Taken := Coder.Taken + 1;
      if Order = 0 or else Order = Coder.Want.Key_Interval - 1 or else Coder.Count - Coder.Sent = Group_Size
        or else not Sessions.Abilities (Coder.Session).Between
      then
         Send_Group (Coder, Sink, Result);
      end if;
      if Result /= Fine then
         Fall_Back (Coder, Env, Sink, Status);
      end if;
   end Encode;

   overriding procedure Flush
     (Coder  : in out Card_Encoder;
      Env    : in out Codecs.Environment;
      Sink   : in out Packet_Sink'Class;
      Status : out Status_Code)
   is
      Result : Verdict := Fine;
   begin
      Status := Ok;
      if Coder.Software = null then
         if Coder.Count > Coder.Sent then
            Send_Group (Coder, Sink, Result);
         end if;
         while Result = Fine and then Sessions.Under_Way (Coder.Session) > 0 loop
            Collect (Coder, Sink, Result);
         end loop;
         if Result /= Fine then
            Fall_Back (Coder, Env, Sink, Status);
         end if;
      end if;
      if Status = Ok and then Coder.Software /= null then
         declare
            Moved : Moved_Sink (Sink'Access);
         begin
            Moved.Base := Coder.Base;
            Coder.Software.Flush (Env, Moved, Status);
         end;
      end if;
   end Flush;

end Videolib.Internal.Encoders.AVC_Card_Coding;

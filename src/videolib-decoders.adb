with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Pixel_Formats;
with Videolib.Internal.Codecs.Factory;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Work_Budget;

package body Videolib.Decoders is

   use Videolib.Internal;
   use type Videolib.Pixel_Formats.Frame_Layout;
   use type Videolib.Internal.Codecs.Codec_Access;
   use type Videolib.Internal.Worker_Pools.Pool_Access;

   procedure Free is new Ada.Unchecked_Deallocation (Worker_Pools.Pool, Worker_Pools.Pool_Access);

   --  Appends emitted frames to the decoder's queue, stamping generation and sequence.
   type Queue_Sink (Owner : not null access Decoder) is limited new Codecs.Frame_Sink with null record;

   overriding procedure Emit (Sink : in out Queue_Sink; Item : Videolib.Frames.Frame) is
      Stamped : Videolib.Frames.Frame := Item;
      Info    : Videolib.Frames.Frame_Info := Videolib.Frames.Info (Item);
   begin
      Info.Generation := Sink.Owner.Gen;
      Info.Sequence := Sink.Owner.Sequence;
      Info.Track := Sink.Owner.Config.Id;
      Info.Light := Videolib.Colour.Merge (Info.Light, Sink.Owner.Config.Video.Light);
      declare
         V : Videolib.Tracks.Video_Description renames Sink.Owner.Config.Video;
      begin
         if V.Shown_Width > 0 and then V.Shown_Height > 0
           and then V.Shown_Left + V.Shown_Width <= Info.Visible_Width
           and then V.Shown_Top + V.Shown_Height <= Info.Visible_Height
           and then (V.Shown_Width < Info.Visible_Width or else V.Shown_Height < Info.Visible_Height)
         then
            Info.Crop_Left := Info.Crop_Left + V.Shown_Left;
            Info.Crop_Top := Info.Crop_Top + V.Shown_Top;
            Info.Visible_Width := V.Shown_Width;
            Info.Visible_Height := V.Shown_Height;
            if V.Aspect_Known then
               Info.Aspect_Known := True;
               Info.Sample_Aspect := V.Sample_Aspect;
            end if;
         end if;
      end;
      Sink.Owner.Sequence := Sink.Owner.Sequence + 1;
      Frame_Bridge.Update (Stamped, Info);
      Sink.Owner.Queue.Append (Stamped);
   end Emit;

   procedure Fail (Item : in out Decoder; Status : Status_Code) is
   begin
      Item.Current := Failed;
      Item.Failed_With := Status;
   end Fail;

   --  The codec failed. Go on at the next access point when the damage is in the data, else fail.
   procedure Recover_Or_Fail (Item : in out Decoder; Status : in out Status_Code) is
   begin
      if Item.Tolerant and then Item.Current = Decoding and then Status in Malformed | Truncated then
         Item.Codec.Reset (Item.Env);
         Item.Skipping := True;
         Item.Damaged := Item.Damaged + 1;
         if Item.Damaged = 1 then
            Videolib.Diagnostics.Add
              (Item.Env.Diagnostics, Videolib.Diagnostics.Codec_Bad_Bitstream, Videolib.Diagnostics.Warning,
               "damaged picture dropped; decoding goes on at the next access point", Track => Item.Config.Id);
         end if;
         Status := Ok;
      else
         Fail (Item, Status);
      end if;
   end Recover_Or_Fail;

   procedure Configure
     (Item      : in out Decoder;
      Track     : Videolib.Tracks.Track_Info;
      Container : Container_Kind;
      Bounds    : Videolib.Limits.Limit_Set;
      Status    : out Status_Code;
      Token     : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Workers   : Positive := 4;
      Card      : Videolib.Cards.Card_Use := Videolib.Cards.Off;
      Layers    : Videolib.Layers.Layer_Choice := (others => <>))
   is
      use type Videolib.Cards.Card_Use;
      use type Videolib.Tracks.Track_Kind;
   begin
      if Item.Current /= Unconfigured then
         Status := Invalid_State;
         return;
      elsif not Videolib.Limits.Is_Valid (Bounds) then
         Status := Invalid_Argument;
         return;
      elsif Workers - 1 > Bounds.Max_Workers then
         Status := Over_Limit;
         return;
      elsif Track.Kind /= Videolib.Tracks.Video_Track then
         Status := Unsupported_Codec;
         return;
      elsif Track.Encrypted then
         Status := Protected_Content;
         return;
      end if;
      Item.Codec := Codecs.Factory.Create (Track.Codec, Container);
      if Item.Codec = null then
         Status := Unsupported_Codec;
         return;
      end if;
      Item.Env := (Account     => Memory_Budget.Create (Bounds.Max_Session_Memory),
                   Bounds      => Bounds,
                   Work        => Work_Budget.Start (Bounds.Max_Work_Units, Token),
                   Diagnostics => Videolib.Diagnostics.Empty,
                   Container   => Container,
                   Pool        => null,
                   Card        => Card,
                   On_Card     => False,
                   Layers      => Layers);
      if Card /= Videolib.Cards.Off and then not Item.Codec.Uses_Card then
         Videolib.Diagnostics.Add
           (Item.Env.Diagnostics, Videolib.Diagnostics.Codec_Card_Not_Used,
            (if Card = Videolib.Cards.Require then Videolib.Diagnostics.Error else Videolib.Diagnostics.Information),
            "videolib does not decode this codec on graphics cards", Track => Track.Id);
         if Card = Videolib.Cards.Require then
            Codecs.Free (Item.Codec);
            Status := Unsupported_Feature;
            return;
         end if;
      end if;
      Item.Config := Track;
      Item.Tolerant := Container in MPEG_TS | MPEG_PS;
      Item.Skipping := False;
      Item.Damaged := 0;
      if Workers > 1 and then Item.Codec.Uses_Workers then
         Item.Pool := new Worker_Pools.Pool;
         Worker_Pools.Start (Item.Pool.all, Workers - 1);
         Item.Env.Pool := Item.Pool;
      end if;
      begin
         Item.Codec.Configure (Track, Item.Env, Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      if Status /= Ok then
         Codecs.Free (Item.Codec);
         if Item.Pool /= null then
            Worker_Pools.Stop (Item.Pool.all);
            Free (Item.Pool);
         end if;
         Item.Env.Pool := null;
         return;
      end if;
      Item.Queue.Clear;
      Item.Sequence := 0;
      Item.Failed_With := Ok;
      Item.Have_Last := False;
      Item.Current := Ready;
   end Configure;

   function On_Card (Item : Decoder) return Boolean is (Item.Current /= Unconfigured and then Item.Env.On_Card);

   procedure Submit (Item : in out Decoder; Packet : Videolib.Packets.Packet; Status : out Status_Code) is
      Sink : Queue_Sink (Item'Unchecked_Access);
   begin
      case Item.Current is
         when Unconfigured | Draining | Ended | Failed =>
            Status := Invalid_State;
            return;
         when Ready | Decoding =>
            null;
      end case;
      if Videolib.Packets.Is_Null (Packet) or else Videolib.Packets.Info (Packet).Track /= Item.Config.Id then
         Status := Invalid_Argument;
         return;
      elsif Natural (Item.Queue.Length) >= Item.Env.Bounds.Max_Output_Queue_Frames then
         Status := Need_Output;
         return;
      end if;
      if Item.Skipping then
         if not Videolib.Packets.Info (Packet).Random_Access then
            Status := Ok;
            return;
         end if;
         Item.Skipping := False;
      end if;
      Work_Budget.Restart (Item.Env.Work);
      begin
         if Videolib.Packets.Info (Packet).Discontinuity and then Item.Current = Decoding then
            --  What came before is shown; nothing of it may be referred to.
            Item.Codec.Flush (Item.Env, Sink, Status);
            if Status /= Ok then
               Recover_Or_Fail (Item, Status);
               if Status /= Ok then
                  return;
               end if;
               Item.Skipping := False;
            end if;
            Item.Codec.Reset (Item.Env);
         end if;
         Item.Codec.Decode (Packet, Item.Env, Sink, Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      if Status = Ok then
         Item.Current := Decoding;
      else
         Recover_Or_Fail (Item, Status);
      end if;
   end Submit;

   procedure Receive
     (Item           : in out Decoder;
      Frame          : out Videolib.Frames.Frame;
      Status         : out Status_Code;
      Format_Changed : out Boolean) is
   begin
      Frame := Videolib.Frames.Null_Frame;
      Format_Changed := False;
      if not Item.Queue.Is_Empty then
         Frame := Item.Queue.First_Element;
         Item.Queue.Delete_First;
         declare
            Info : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
         begin
            Format_Changed := not Item.Have_Last or else Info.Layout /= Item.Last_Layout.Layout
              or else Info.Visible_Width /= Item.Last_Layout.Visible_Width
              or else Info.Visible_Height /= Item.Last_Layout.Visible_Height;
            Item.Last_Layout := Info;
            Item.Have_Last := True;
         end;
         Status := Ok;
         return;
      end if;
      case Item.Current is
         when Unconfigured =>
            Status := Invalid_State;
         when Ready | Decoding =>
            Status := Need_Input;
         when Draining | Ended =>
            Item.Current := Ended;
            Status := End_Of_Stream;
         when Failed =>
            Status := Item.Failed_With;
      end case;
   end Receive;

   procedure Receive (Item : in out Decoder; Frame : out Videolib.Frames.Frame; Status : out Status_Code) is
      Ignored : Boolean;
   begin
      Receive (Item, Frame, Status, Ignored);
   end Receive;

   procedure Catch_Up (Item : in out Decoder; Status : out Status_Code) is
      Sink : Queue_Sink (Item'Unchecked_Access);
   begin
      if Item.Current not in Ready | Decoding then
         Status := Invalid_State;
         return;
      end if;
      Work_Budget.Restart (Item.Env.Work);
      begin
         Item.Codec.Catch_Up (Item.Env, Sink, Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      if Status /= Ok then
         Recover_Or_Fail (Item, Status);
      end if;
   end Catch_Up;

   procedure Drain (Item : in out Decoder; Status : out Status_Code) is
      Sink : Queue_Sink (Item'Unchecked_Access);
   begin
      case Item.Current is
         when Unconfigured | Failed =>
            Status := Invalid_State;
         when Draining | Ended =>
            Status := Ok;
         when Ready | Decoding =>
            Work_Budget.Restart (Item.Env.Work);
            begin
               Item.Codec.Flush (Item.Env, Sink, Status);
            exception
               when Storage_Error =>
                  Status := Out_Of_Memory;
            end;
            if Status /= Ok then
               Recover_Or_Fail (Item, Status);
            end if;
            if Status = Ok then
               Item.Current := Draining;
            end if;
      end case;
   end Drain;

   procedure Reset (Item : in out Decoder; Status : out Status_Code) is
   begin
      if Item.Current = Unconfigured then
         Status := Invalid_State;
         return;
      end if;
      Item.Queue.Clear;
      Item.Codec.Reset (Item.Env);
      Item.Env.Diagnostics := Videolib.Diagnostics.Empty;
      Item.Gen := Item.Gen + 1;
      Item.Sequence := 0;
      Item.Failed_With := Ok;
      Item.Skipping := False;
      Item.Damaged := 0;
      Item.Current := Ready;
      Status := Ok;
   end Reset;

   procedure Close (Item : in out Decoder) is
   begin
      Item.Queue.Clear;
      Codecs.Free (Item.Codec);
      if Item.Pool /= null then
         Worker_Pools.Stop (Item.Pool.all);
         Free (Item.Pool);
      end if;
      Item.Env.Pool := null;
      Item.Current := Unconfigured;
      Item.Failed_With := Ok;
      Item.Have_Last := False;
   end Close;

   function State (Item : Decoder) return Decoder_State is (Item.Current);

   function Generation (Item : Decoder) return Generation_Number is (Item.Gen);

   function Queued (Item : Decoder) return Natural is (Natural (Item.Queue.Length));

   function Failure (Item : Decoder) return Status_Code is (Item.Failed_With);

   function Damaged_Pictures (Item : Decoder) return Natural_64 is (Item.Damaged);

   function Diagnostics (Item : Decoder) return Videolib.Diagnostics.Diagnostic_List is (Item.Env.Diagnostics);

   procedure Accounting (Item : Decoder; Live : out Byte_Count; Peak : out Byte_Count) is
   begin
      Live := Memory_Budget.Live (Item.Env.Account);
      Peak := Memory_Budget.Peak (Item.Env.Account);
   end Accounting;

   function Helper_Tasks (Item : Decoder) return Natural is
     (if Item.Pool = null then 0 else Worker_Pools.Helpers (Item.Pool.all));

   function Peak_Parallel_Parts (Item : Decoder) return Natural is
     (if Item.Pool = null then 0 else Worker_Pools.Peak_Concurrency (Item.Pool.all));

   function Track (Item : Decoder) return Track_Id is
     (if Item.Current = Unconfigured then No_Track else Item.Config.Id);

   overriding procedure Finalize (Item : in out Decoder) is
   begin
      Close (Item);
   end Finalize;

end Videolib.Decoders;

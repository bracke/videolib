with Ada.Unchecked_Deallocation;
with Videolib.Colour;
with Videolib.Internal.Buffers;
with Videolib.Internal.Byte_Lists;
with Videolib.Internal.Codecs.VP9.Encoding;
with Videolib.Internal.Encoders.AVC_Option;
with Videolib.Internal.Encoders.FFV1;
with Videolib.Internal.Encoders.GIF;
with Videolib.Internal.Encoders.MJPEG;
with Videolib.Internal.Encoders.Raw;
with Videolib.Internal.Encoders.VP8;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Muxing;
with Videolib.Internal.Packet_Bridge;
with Videolib.Internal.Picture_Samples;
with Videolib.Internal.Work_Budget;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;

package body Videolib.Encoders is

   use type Videolib.Cards.Card_Use;
   use Videolib.Internal;
   use type Videolib.Colour.Colour_Range;
   use type Videolib.Colour.Matrix_Coefficients;
   use type Videolib.Internal.Encoders.Encoder_Access;
   use type Videolib.Internal.Worker_Pools.Pool_Access;
   use type Videolib.Pixel_Formats.Pixel_Format;
   use type Videolib.Timestamps.Time_Base;

   package Coders renames Videolib.Internal.Encoders;

   procedure Free is new Ada.Unchecked_Deallocation (Coders.Video_Encoder'Class, Coders.Encoder_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Worker_Pools.Pool, Worker_Pools.Pool_Access);

   ---------------------------------------------------------------------------------------------------------------
   --  Packets

   --  When the next packet is to be decoded: as many pictures earlier as the order changes by, so that no picture is
   --  late. The first packets go before the first picture by the distance of the first two.
   function Decoding_Time (Owner : in out Encoder) return Tick is
      First  : constant Moment := Owner.Waiting.First_Element;
      Early  : constant Natural_64 := Natural_64 (Owner.Reordering);
      Step   : Tick := (if First.Has_End then Tick'Max (First.Length, 1) else 1);
   begin
      if Owner.Given < Early then
         if Natural (Owner.Waiting.Length) > 1 then
            Step := Moment_Lists.Element (Moment_Lists.Next (Owner.Waiting.First)).Time - First.Time;
         end if;
         return First.Time - Tick (Early - Owner.Given) * Step;
      end if;
      Owner.Waiting.Delete_First;
      return First.Time;
   end Decoding_Time;

   type Queue_Sink (Owner : not null access Encoder) is limited new Coders.Packet_Sink with record
      Status : Status_Code := Ok;
   end record;

   overriding procedure Emit
     (Sink    : in out Queue_Sink;
      Data    : Byte_Lists.Byte_List;
      Picture : Natural_64;
      Key     : Boolean;
      Length  : Tick := -1);

   overriding procedure Emit
     (Sink    : in out Queue_Sink;
      Data    : Byte_Lists.Byte_List;
      Picture : Natural_64;
      Key     : Boolean;
      Length  : Tick := -1)
   is
      Owner   : Encoder renames Sink.Owner.all;
      Info    : Videolib.Packets.Packet_Info;
      Storage : Buffers.Shared_Buffer;
      When_It : Moment;

      procedure Store (Bytes : Byte_Array) is
      begin
         Buffers.Allocate_Copy (Storage, Owner.Env.Account, Bytes, Sink.Status);
      end Store;
   begin
      if Sink.Status /= Ok then
         return;
      elsif Byte_Count (Data.Length) > Owner.Env.Bounds.Max_Packet_Bytes then
         Videolib.Diagnostics.Add
           (Owner.Env.Diagnostics, Videolib.Diagnostics.Packet_Limit, Detail => "a coded picture is too large");
         Sink.Status := Over_Limit;
         return;
      end if;
      if Owner.Reordering = 0 then
         --  Pictures before it were left out.
         loop
            When_It := Owner.Moments.First_Element;
            Owner.Moments.Delete_First;
            exit when When_It.Picture = Picture;
         end loop;
      else
         declare
            Place : Moment_Lists.Cursor := Owner.Moments.First;
         begin
            while Moment_Lists.Element (Place).Picture /= Picture loop
               Moment_Lists.Next (Place);
            end loop;
            When_It := Moment_Lists.Element (Place);
            Owner.Moments.Delete (Place);
         end;
      end if;
      Data.Read (Store'Access);
      if Sink.Status /= Ok then
         return;
      end if;
      Info.Track := Owner.Description.Id;
      Info.PTS := Videolib.Timestamps.At_Tick (When_It.Time);
      Info.DTS := (if Owner.Reordering = 0 then Info.PTS else Videolib.Timestamps.At_Tick (Decoding_Time (Owner)));
      if Length >= 0 then
         Info.Duration := Videolib.Timestamps.At_Tick (Length);
      elsif When_It.Has_End then
         Info.Duration := Videolib.Timestamps.At_Tick (When_It.Length);
      end if;
      Info.Time_Base := Owner.Description.Time_Base;
      Info.Keyframe := Key;
      Info.Random_Access := Key;
      Info.Index_Known := True;
      Info.Sample_Index := Owner.Given;
      Owner.Given := Owner.Given + 1;
      Owner.Queue.Append (Packet_Bridge.Make (Info, Storage, 1, Data.Length));
   end Emit;

   ---------------------------------------------------------------------------------------------------------------

   --  What the codecs do not decide.
   function Describe
     (Like : Videolib.Frames.Frame_Info; Settings : Encoder_Settings) return Videolib.Tracks.Track_Info
   is
      Result : Videolib.Tracks.Track_Info;
      V      : Videolib.Tracks.Video_Description renames Result.Video;
   begin
      Result.Id := 1;
      Result.Kind := Videolib.Tracks.Video_Track;
      Result.Default := True;
      Result.Support := Ok;
      Result.Time_Base := Like.Time_Base;
      V.Size_Known := True;
      V.Coded_Width := Like.Visible_Width;
      V.Coded_Height := Like.Visible_Height;
      V.Aspect_Known := Like.Aspect_Known;
      V.Sample_Aspect := Like.Sample_Aspect;
      V.Rate_Known := Settings.Rate_Known;
      V.Frame_Rate := Settings.Frame_Rate;
      V.Colour := Like.Colour;
      V.Light := Like.Light;
      V.Display := Like.Display;
      V.Scan := (if Like.Interlaced then Videolib.Tracks.Interlaced else Videolib.Tracks.Progressive);
      V.Top_First := Like.Top_First;
      return Result;
   end Describe;

   procedure Drop_Coder (Item : in out Encoder) is
   begin
      if Item.Coder /= null then
         Item.Coder.Close;
         Free (Item.Coder);
      end if;
      if Item.Pool /= null then
         Worker_Pools.Stop (Item.Pool.all);
         Free (Item.Pool);
      end if;
      Item.Env.Pool := null;
   end Drop_Coder;

   function Can_Encode (Codec : Codec_Id) return Boolean is
     (Codec in Raw_Video | FFV1 | MJPEG | GIF_Animation | VP8 | VP9
      or else (Codec = AVC and then Coders.AVC_Option.Enabled));

   function Usable (Info : Videolib.Frames.Frame_Info) return Boolean is
     (Info.Visible_Width > 0 and then Info.Visible_Height > 0
      and then Info.Crop_Left + Info.Visible_Width <= Info.Layout.Width
      and then Info.Crop_Top + Info.Visible_Height <= Info.Layout.Height
      and then Picture_Samples.Aligned (Info, Picture_Samples.Shape_Of (Info.Layout.Format)));

   procedure Configure
     (Item     : in out Encoder;
      Like     : Videolib.Frames.Frame_Info;
      Settings : Encoder_Settings;
      Bounds   : Videolib.Limits.Limit_Set;
      Status   : out Status_Code;
      Token    : Videolib.Limits.Cancellation_Token := Videolib.Limits.No_Token;
      Workers  : Positive := 4;
      Card     : Videolib.Cards.Card_Use := Videolib.Cards.Off) is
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
      elsif not Can_Encode (Settings.Codec) then
         Status := Unsupported_Codec;
         return;
      end if;
      Item.Env := (Account     => Memory_Budget.Create (Bounds.Max_Session_Memory),
                   Bounds      => Bounds,
                   Work        => Work_Budget.Start (Bounds.Max_Work_Units, Token),
                   Diagnostics => Videolib.Diagnostics.Empty,
                   Card        => Card,
                   others      => <>);
      if not Usable (Like) then
         Videolib.Diagnostics.Add
           (Item.Env.Diagnostics, Videolib.Diagnostics.Encode_Unsupported,
            Detail => "the visible part is empty, outside the picture or begins between two chroma samples");
         Status := Unsupported_Feature;
         return;
      elsif Like.Visible_Width > Bounds.Max_Side or else Like.Visible_Height > Bounds.Max_Side
        or else Positive_64 (Like.Visible_Width) * Positive_64 (Like.Visible_Height) > Bounds.Max_Frame_Pixels
      then
         Status := Over_Limit;
         return;
      end if;
      Item.Coder := null;
      if Card /= Videolib.Cards.Off then
         if Settings.Codec = AVC then
            Item.Coder := Coders.AVC_Option.Create (On_Card => True);
         end if;
         if Item.Coder = null then
            Videolib.Diagnostics.Add
              (Item.Env.Diagnostics, Videolib.Diagnostics.Codec_Card_Not_Used,
               (if Card = Videolib.Cards.Require then Videolib.Diagnostics.Error else Videolib.Diagnostics.Information),
               (if Settings.Codec = AVC then "this build does not use graphics cards"
                else "videolib does not encode this codec on graphics cards"));
            if Card = Videolib.Cards.Require then
               Status := Unsupported_Feature;
               return;
            end if;
         end if;
      end if;
      if Item.Coder = null then
         Item.Coder :=
           (case Settings.Codec is
               when Raw_Video => new Coders.Raw.Raw_Encoder,
               when FFV1      => new Coders.FFV1.FFV1_Encoder,
               when AVC       => Coders.AVC_Option.Create,
               when MJPEG     => new Coders.MJPEG.MJPEG_Encoder,
               when VP8       => new Coders.VP8.VP8_Encoder,
               when VP9       => new Videolib.Internal.Codecs.VP9.Encoding.VP9_Encoder,
               when others    => new Coders.GIF.GIF_Encoder);
      end if;
      if Workers > 1 and then Item.Coder.Uses_Workers then
         Item.Pool := new Worker_Pools.Pool;
         Worker_Pools.Start (Item.Pool.all, Workers - 1);
         Item.Env.Pool := Item.Pool;
      end if;
      Item.Like := Like;
      Item.Settings := Settings;
      Item.Description := Describe (Like, Settings);
      begin
         Item.Coder.Configure
           (Like,
            (Quality      => Settings.Quality,
             Effort_Level => Coders.Effort'Val (Effort_Level'Pos (Settings.Effort)),
             Key_Interval =>
               (if Settings.Key_Interval > 0 then Settings.Key_Interval
                elsif Settings.Codec in AVC | VP8 | VP9 then 250
                else 1),
             Slices       => Settings.Slices,
             Loops        => Settings.Loops,
             Dither       => Settings.Dither,
             Drop_Alpha   => Settings.Drop_Alpha,
             Bit_Rate     => Settings.Bit_Rate,
             Rate_Known   => Settings.Rate_Known,
             Rate         => Settings.Frame_Rate,
             Between      => (if Settings.Between then 1 else 0),
             Profile      => Coders.AVC_Profile'Val (H264_Profile'Pos (Settings.Profile)),
             Second_Sets  => False,
             Rebuild      => False),
            Item.Env, Item.Description, Status);
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      if Status /= Ok then
         Drop_Coder (Item);
         return;
      end if;
      Item.Queue.Clear;
      Item.Moments.Clear;
      Item.Waiting.Clear;
      Item.Reordering := Item.Coder.Reordering;
      Item.Taken := 0;
      Item.Given := 0;
      Item.Failed_With := Ok;
      Item.Current := Ready;
   end Configure;

   function Track (Item : Encoder) return Videolib.Tracks.Track_Info is (Item.Description);

   procedure Fail (Item : in out Encoder; Status : Status_Code) is
   begin
      Item.Failed_With := Status;
      Item.Current := Failed;
      Drop_Coder (Item);
   end Fail;

   --  The time of a picture that has none.
   function Time_By_Rate (Item : Encoder) return Tick is
     (Muxing.Convert
        (Tick (Item.Taken), (Item.Settings.Frame_Rate.Denominator, Item.Settings.Frame_Rate.Numerator),
         Item.Like.Time_Base));

   procedure Submit (Item : in out Encoder; Frame : Videolib.Frames.Frame; Status : out Status_Code) is
      Sink  : Queue_Sink (Item'Unchecked_Access);
      Given : Videolib.Frames.Frame := Frame;
      Info  : Videolib.Frames.Frame_Info;

      procedure Refuse (Code : Videolib.Diagnostics.Diagnostic_Code; Detail : String; Answer : Status_Code) is
      begin
         Videolib.Diagnostics.Add (Item.Env.Diagnostics, Code, Detail => Detail);
         Status := Answer;
      end Refuse;
   begin
      if Item.Current not in Ready | Encoding then
         Status := Invalid_State;
         return;
      elsif Frame.Is_Null then
         Status := Invalid_Argument;
         return;
      elsif Natural (Item.Queue.Length) >= Item.Env.Bounds.Max_Output_Queue_Frames then
         Status := Need_Output;
         return;
      end if;
      Info := Frame.Info;
      if Info.Layout.Format /= Item.Like.Layout.Format or else Info.Layout.Bit_Depth /= Item.Like.Layout.Bit_Depth
        or else Info.Visible_Width /= Item.Like.Visible_Width or else Info.Visible_Height /= Item.Like.Visible_Height
        or else Info.Time_Base /= Item.Like.Time_Base
        or else Info.Colour.Sample_Range /= Item.Like.Colour.Sample_Range
        or else Info.Colour.Matrix /= Item.Like.Colour.Matrix
        or else not Usable (Info)
      then
         Refuse (Videolib.Diagnostics.Encode_Not_Like,
                 "the picture differs in size, format, colours or time base", Unsupported_Feature);
         return;
      end if;
      if not Info.PTS.Known then
         if not Item.Settings.Rate_Known then
            Refuse (Videolib.Diagnostics.Encode_Time, "a picture has no time", Timestamp_Unavailable);
            return;
         end if;
         Info.PTS := Videolib.Timestamps.At_Tick (Time_By_Rate (Item));
         Frame_Bridge.Update (Given, Info);
      end if;
      if Item.Taken > 0 and then Info.PTS.Value <= Item.Last_Time then
         Refuse (Videolib.Diagnostics.Encode_Time, "a picture does not come after the one before", Invalid_Argument);
         return;
      end if;
      Item.Moments.Append
        (Moment'(Picture => Item.Taken,
                 Time    => Info.PTS.Value,
                 Length  => (if Info.Duration.Known then Info.Duration.Value else 0),
                 Has_End => Info.Duration.Known));
      if Item.Reordering > 0 then
         Item.Waiting.Append (Item.Moments.Last_Element);
      end if;
      Item.Last_Time := Info.PTS.Value;
      Item.Taken := Item.Taken + 1;
      Work_Budget.Restart (Item.Env.Work);
      begin
         Item.Coder.Encode (Given, Item.Env, Sink, Status);
         if Status = Ok then
            Status := Sink.Status;
         end if;
      exception
         when Storage_Error =>
            Status := Out_Of_Memory;
      end;
      if Status = Ok then
         Item.Current := Encoding;
      else
         Fail (Item, Status);
      end if;
   end Submit;

   procedure Receive (Item : in out Encoder; Packet : out Videolib.Packets.Packet; Status : out Status_Code) is
   begin
      Packet := Videolib.Packets.Null_Packet;
      if not Item.Queue.Is_Empty then
         Packet := Item.Queue.First_Element;
         Item.Queue.Delete_First;
         Status := Ok;
         return;
      end if;
      case Item.Current is
         when Unconfigured     => Status := Invalid_State;
         when Ready | Encoding => Status := Need_Input;
         when Draining | Ended =>
            Item.Current := Ended;
            Status := End_Of_Stream;
         when Failed           => Status := Item.Failed_With;
      end case;
   end Receive;

   procedure Drain (Item : in out Encoder; Status : out Status_Code) is
      Sink : Queue_Sink (Item'Unchecked_Access);
   begin
      case Item.Current is
         when Unconfigured | Failed =>
            Status := Invalid_State;
         when Draining | Ended =>
            Status := Ok;
         when Ready | Encoding =>
            Work_Budget.Restart (Item.Env.Work);
            begin
               Item.Coder.Flush (Item.Env, Sink, Status);
               if Status = Ok then
                  Status := Sink.Status;
               end if;
            exception
               when Storage_Error =>
                  Status := Out_Of_Memory;
            end;
            if Status = Ok then
               Item.Current := Draining;
               Drop_Coder (Item);
            else
               Fail (Item, Status);
            end if;
      end case;
   end Drain;

   procedure Close (Item : in out Encoder) is
   begin
      Drop_Coder (Item);
      Item.Queue.Clear;
      Item.Moments.Clear;
      Item.Waiting.Clear;
      Item.Current := Unconfigured;
      Item.Failed_With := Ok;
   end Close;

   function State (Item : Encoder) return Encoder_State is (Item.Current);

   function Diagnostics (Item : Encoder) return Videolib.Diagnostics.Diagnostic_List is (Item.Env.Diagnostics);

   function On_Card (Item : Encoder) return Boolean is (Item.Coder /= null and then Item.Coder.On_Card);

   function Helper_Tasks (Item : Encoder) return Natural is
     (if Item.Pool = null then 0 else Worker_Pools.Helpers (Item.Pool.all));

   procedure Accounting (Item : Encoder; Live : out Byte_Count; Peak : out Byte_Count) is
   begin
      Live := Memory_Budget.Live (Item.Env.Account);
      Peak := Memory_Budget.Peak (Item.Env.Account);
   end Accounting;

   overriding procedure Finalize (Item : in out Encoder) is
   begin
      Close (Item);
   end Finalize;

end Videolib.Encoders;

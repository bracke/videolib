with System;
with Videolib.Diagnostics;
with Videolib.Internal.Render_Plans;

package body Videolib.Card_Rendering is

   use Ada.Strings.Unbounded;
   use type Byte_Offset;
   use type Videolib.Cards.Card_Use;

   package Painters renames Videolib.Internal.Card_Painters;
   package Plans renames Videolib.Internal.Render_Plans;

   procedure Close (Item : in out Renderer) is
   begin
      Painters.Close (Item.Painter);
      Item.Card := Videolib.Cards.Off;
      Item.Used := False;
      Item.Reason := Null_Unbounded_String;
   end Close;

   overriding procedure Finalize (Item : in out Renderer) is
   begin
      Painters.Close (Item.Painter);
   end Finalize;

   procedure Open
     (Item   : in out Renderer;
      Status : out Status_Code;
      Card   : Videolib.Cards.Card_Use := Videolib.Cards.Prefer;
      Bounds : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits) is
   begin
      Close (Item);
      Status := Ok;
      if Card = Videolib.Cards.Off then
         return;
      end if;
      Item.Account := Videolib.Internal.Memory_Budget.Create (Bounds.Max_Session_Memory);
      Painters.Open (Item.Painter, Item.Account, Status, Item.Reason);
      Item.Card := Card;
      Item.Used := Status = Ok;
      if Card = Videolib.Cards.Prefer then
         Status := Ok;
      end if;
   end Open;

   function On_Card (Item : Renderer) return Boolean is (Item.Used);
   function Card_Name (Item : Renderer) return String is (Painters.Card_Name (Item.Painter));
   function Reason (Item : Renderer) return String is (To_String (Item.Reason));

   --  Done has a Status; the card Declined for a Reason; Invalid is a request that the renderer on the
   --  processor refuses
   --  too, which is left to it.
   type Outcome is (Done, Declined, Invalid);

   --  Render on the card, to Image or else to Target.
   procedure Render_On_Card
     (Item          : in out Renderer;
      Frame         : Videolib.Frames.Frame;
      For_Image     : Boolean;
      Image         : in out Painters.Picture;
      Target        : in out Byte_Array;
      Target_Stride : Byte_Count;
      Report        : in out Videolib.Rendering.Render_Report;
      Status        : out Status_Code;
      Options       : Videolib.Rendering.Render_Options;
      Bounds        : Videolib.Limits.Limit_Set;
      Result        : out Outcome)
   is
      Info   : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
      Plan   : Plans.Plan;
      Pixels : System.Address;
      W, H   : Natural;

      function Within (Across, Down : Positive) return Boolean is
        (Across <= Bounds.Max_Side and then Down <= Bounds.Max_Side
         and then Positive_64 (Across) * Positive_64 (Down) <= Bounds.Max_Frame_Pixels);
   begin
      Result := Declined;
      Status := Unsupported_Feature;
      if not Painters.Is_Open (Item.Painter) then
         return;
      elsif not Painters.Paints (Info.Layout.Format) then
         Item.Reason := To_Unbounded_String ("the graphics card does not convert " & Info.Layout.Format'Image);
         return;
      end if;
      Videolib.Rendering.Output_Size (Info, Options, W, H, Status);
      if Status /= Ok or else not Within (W, H) or else not Within (Info.Visible_Width, Info.Visible_Height)
        or else (not For_Image
                 and then (Target_Stride < Byte_Count (W) * 4
                           or else Byte_Count (Target'Length)
                                   < Byte_Count (H - 1) * Target_Stride + Byte_Count (W) * 4))
        or else Videolib.Limits.Is_Cancelled (Options.Token)
      then
         Result := Invalid;
         return;
      end if;
      Plans.Prepare (Info, Options, False, Plan, Report, Status);
      if Status /= Ok then
         Result := Done;
         return;
      end if;
      if For_Image then
         Painters.Paint_Image (Item.Painter, Frame, Plan, Options.Chroma, Options.Orient, W, H, Image, Status);
      else
         Painters.Paint (Item.Painter, Frame, Plan, Options.Chroma, Options.Orient, W, H, Pixels, Status);
      end if;
      if Status /= Ok then
         Item.Reason := To_Unbounded_String
           (case Status is
               when Over_Limit  => "the memory on the graphics card is beyond the limits",
               when Io_Error    => "the graphics card was lost",
               when Would_Block => "all images are still in use",
               when others      =>
                 (if For_Image then "the graphics card does not share such an image"
                  else "the picture is too large for the graphics card"));
         if Status = Io_Error then
            Painters.Close (Item.Painter);
         end if;
         return;
      end if;
      if not For_Image then
         declare
            Row_Bytes : constant Byte_Offset := 4 * Byte_Offset (W);
            Source    : Byte_Array (0 .. Row_Bytes * Byte_Offset (H) - 1) with Import, Address => Pixels;
         begin
            for Row in 0 .. Byte_Offset (H) - 1 loop
               declare
                  To : constant Byte_Offset := Target'First + Row * Byte_Offset (Target_Stride);
               begin
                  Target (To .. To + Row_Bytes - 1) := Source (Row * Row_Bytes .. (Row + 1) * Row_Bytes - 1);
               end;
            end loop;
         end;
      end if;
      Report.Width := W;
      Report.Height := H;
      Result := Done;
   end Render_On_Card;

   procedure Render_To
     (Item          : in out Renderer;
      Frame         : Videolib.Frames.Frame;
      Target        : in out Byte_Array;
      Target_Stride : Byte_Count;
      Report        : out Videolib.Rendering.Render_Report;
      Status        : out Status_Code;
      Options       : Videolib.Rendering.Render_Options := Videolib.Rendering.Default_Options;
      Bounds        : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Result : Outcome := Invalid;
      Unused : Painters.Picture;
   begin
      Report := (others => <>);
      Item.Used := False;
      if Item.Card /= Videolib.Cards.Off then
         Render_On_Card (Item, Frame, False, Unused, Target, Target_Stride, Report, Status, Options, Bounds, Result);
         Item.Used := Result = Done and then Status = Ok;
      end if;
      if Result /= Done then
         if Item.Card = Videolib.Cards.Require and then Result = Declined then
            Plans.Fail (Report, Videolib.Diagnostics.Codec_Card_Not_Used, To_String (Item.Reason));
         else
            Report := (others => <>);
            Videolib.Rendering.Render_To (Frame, Target, Target_Stride, Report, Status, Options, Bounds);
         end if;
      end if;
   end Render_To;

   procedure Render_Image
     (Item    : in out Renderer;
      Frame   : Videolib.Frames.Frame;
      Image   : out Card_Image;
      Report  : out Videolib.Rendering.Render_Report;
      Status  : out Status_Code;
      Options : Videolib.Rendering.Render_Options := Videolib.Rendering.Default_Options;
      Bounds  : Videolib.Limits.Limit_Set := Videolib.Limits.Default_Limits)
   is
      Result  : Outcome := Declined;
      Nothing : Byte_Array (1 .. 0);
   begin
      Image := (Inner => <>);
      Report := (others => <>);
      Item.Used := False;
      Status := Unsupported_Feature;
      if Item.Card /= Videolib.Cards.Off then
         Render_On_Card (Item, Frame, True, Image.Inner, Nothing, 0, Report, Status, Options, Bounds, Result);
         Item.Used := Result = Done and then Status = Ok;
      end if;
      case Result is
         when Done     => null;
         when Declined =>
            Plans.Fail (Report, Videolib.Diagnostics.Codec_Card_Not_Used, To_String (Item.Reason));
         when Invalid  =>
            --  The renderer on the processor says what is wrong: for want of a target it renders nothing.
            Videolib.Rendering.Render_To (Frame, Nothing, 0, Report, Status, Options, Bounds);
      end case;
   end Render_Image;

   function Is_Null (Item : Card_Image) return Boolean is (Painters.Is_Null (Item.Inner));

   function Facts (Item : Card_Image) return Image_Facts is
      From : constant Painters.Facts := Painters.Facts_Of (Item.Inner);
   begin
      return
        (Width        => From.Width,
         Height       => From.Height,
         Identity     => From.Identity,
         Memory_Bytes => From.Memory_Bytes,
         Ready        => From.Ready,
         Card         => Card_Mark (From.Card),
         Driver       => Card_Mark (From.Driver),
         Has_Handles  => From.Has_Handles);
   end Facts;

   procedure Export_Memory (Item : Card_Image; Handle : out Interfaces.Integer_64; Status : out Status_Code) is
      Good : Boolean;
   begin
      Painters.Export (Item.Inner, Painters.Memory, Handle, Good);
      Status := (if Good then Ok else Io_Error);
   end Export_Memory;

   procedure Export_Semaphore (Item : Card_Image; Handle : out Interfaces.Integer_64; Status : out Status_Code) is
      Good : Boolean;
   begin
      Painters.Export (Item.Inner, Painters.Semaphore, Handle, Good);
      Status := (if Good then Ok else Io_Error);
   end Export_Semaphore;

   procedure Drawn_Until (Item : Card_Image; Value : Interfaces.Unsigned_64; Status : out Status_Code) is
      Taken : Boolean;
   begin
      Painters.Promise (Item.Inner, Value, Taken);
      Status := (if Taken then Ok else Invalid_Argument);
   end Drawn_Until;

   procedure Release (Item : in out Card_Image) is
   begin
      Item := (Inner => <>);
   end Release;

end Videolib.Card_Rendering;

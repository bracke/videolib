with Interfaces.C;
with Videolib.Colour;
with Videolib.Internal.Buffers;
with Videolib.Internal.Frame_Bridge;
with Videolib.Internal.Tone_Curves;
with Videolib.Internal.Vulkan.Calls;
with Videolib.Internal.Vulkan.Kept_Pictures;
with Videolib.Internal.Vulkan.Shaders;

package body Videolib.Internal.Vulkan.Painters is

   use Ada.Strings.Unbounded;
   use Videolib.Internal.Vulkan.API;
   use Videolib.Pixel_Formats;
   use type Interfaces.C.size_t;
   use type System.Address;
   use type Videolib.Frames.Orientation;
   use type Buffers.Late_Access;
   use type Shown_Images.Image_Access;

   Null_Place : System.Address renames System.Null_Address;

   Buffers_Used : constant := 4;
   Ignored_Family : constant Unsigned_32 := Unsigned_32'Last;
   --  VK_QUEUE_FAMILY_EXTERNAL: another device of the same driver.
   Outside_Family : constant Unsigned_32 := Unsigned_32'Last - 1;
   Patience     : constant := 10_000_000_000;

   function Is_Open (Item : Painter) return Boolean is (Item.Device /= null);
   function Card_Name (Item : Painter) return String is
     (if Item.Device = null then "" else To_String (Item.Device.Name) & ", " & To_String (Item.Device.Driver));

   function Worse (Item : Painter) return Verdict is (if Item.Device.Lost then Lost else Refused);

   function Good (Item : Painter; Code : Result_Code) return Boolean is
      Works : Boolean;
   begin
      Judge (Item.Device.all, Code, Works);
      return Works;
   end Good;

   procedure Close (Item : in out Painter) is
   begin
      if Item.Device = null then
         return;
      end if;
      declare
         D : Calls.Device_Calls renames Item.Device.D;
         L : constant System.Address := Item.Device.Logical;
      begin
         --  Every Paint waits for its work, but for one that gave up.
         if Item.Device.Lost then
            Item.Device.Queues.Take;
            declare
               Ignored : constant Result_Code := D.Device_Wait_Idle (L);
            begin
               Item.Device.Queues.Give;
            end;
         end if;
         Stores.Free (Item.Device.all, Item.Account, Item.Settings);
         Stores.Free (Item.Device.all, Item.Account, Item.Samples);
         Stores.Free (Item.Device.all, Item.Account, Item.Tables);
         Stores.Free (Item.Device.all, Item.Account, Item.Turned);
         Stores.Free (Item.Device.all, Item.Account, Item.Sums);
         Stores.Free (Item.Device.all, Item.Account, Item.Shown);
         Stores.Free (Item.Device.all, Item.Account, Item.Drawn);
         for Image of Item.Images loop
            Shown_Images.Release (Image);
         end loop;
         for Program of Item.Programs when Program /= 0 loop
            D.Destroy_Pipeline (L, Program, Null_Place);
         end loop;
         if Item.Layout /= 0 then
            D.Destroy_Pipeline_Layout (L, Item.Layout, Null_Place);
         end if;
         if Item.Sets_Pool /= 0 then
            D.Destroy_Descriptor_Pool (L, Item.Sets_Pool, Null_Place);
         end if;
         if Item.Set_Kind /= 0 then
            D.Destroy_Descriptor_Set_Layout (L, Item.Set_Kind, Null_Place);
         end if;
         if Item.Pool /= 0 then
            D.Destroy_Command_Pool (L, Item.Pool, Null_Place);
         end if;
         if Item.Order /= 0 then
            D.Destroy_Semaphore (L, Item.Order, Null_Place);
         end if;
      end;
      Item.Set_Kind := 0;
      Item.Layout := 0;
      Item.Programs := [others => 0];
      Item.Sets_Pool := 0;
      Item.Pool := 0;
      Item.Order := 0;
      Item.Submitted := 0;
      Release (Item.Device);
   end Close;

   --  Make what all pictures use. Works is False when something failed.
   procedure Make_Tools (Item : in out Painter; Works : out Boolean) is
      D    : Calls.Device_Calls renames Item.Device.D;
      L    : constant System.Address := Item.Device.Logical;
      Made : aliased Handle := 0;

      procedure Make_Program (Kind : Program_Kind; Words : Shaders.Word_Array) is
         Module_Info : aliased constant Shader_Module_Create_Info :=
           (Code_Size => Words'Length * 4, Code => Words'Address, others => <>);
         Module : aliased Handle := 0;
         Name   : aliased constant String := "main" & Character'Val (0);
         Result : aliased Handle := 0;
      begin
         if not Works then
            return;
         end if;
         Works := Good (Item, D.Create_Shader_Module (L, Module_Info'Address, Null_Place, Module'Address));
         if Works then
            declare
               Info : aliased constant Compute_Pipeline_Create_Info :=
                 (Stage  => (Stage => Shader_Stage_Compute, Module => Module, Name => Name'Address, others => <>),
                  Layout => Item.Layout, others => <>);
            begin
               Works := Good (Item, D.Create_Compute_Pipelines (L, 0, 1, Info'Address, Null_Place, Result'Address));
               Item.Programs (Kind) := Result;
            end;
            D.Destroy_Shader_Module (L, Module, Null_Place);
         end if;
      end Make_Program;
   begin
      declare
         Bindings : aliased constant array (0 .. Buffers_Used - 1) of aliased Descriptor_Set_Layout_Binding :=
           [for K in 0 .. Buffers_Used - 1 =>
              (Binding => Unsigned_32 (K), Descriptor_Type => Descriptor_Type_Storage_Buffer, Descriptor_Count => 1,
               Stage_Flags => Shader_Stage_Compute, others => <>)];
         Info     : aliased constant Descriptor_Set_Layout_Create_Info :=
           (Binding_Count => Buffers_Used, Bindings => Bindings'Address, others => <>);
      begin
         Works := Good (Item, D.Create_Descriptor_Set_Layout (L, Info'Address, Null_Place, Made'Address));
         Item.Set_Kind := Made;
      end;
      if Works then
         declare
            Kind : aliased constant Handle := Item.Set_Kind;
            Info : aliased constant Pipeline_Layout_Create_Info :=
              (Set_Layout_Count => 1, Set_Layouts => Kind'Address, others => <>);
         begin
            Made := 0;
            Works := Good (Item, D.Create_Pipeline_Layout (L, Info'Address, Null_Place, Made'Address));
            Item.Layout := Made;
         end;
      end if;
      Make_Program (Converting, Shaders.Convert);
      Make_Program (Going_Across, Shaders.Across);
      Make_Program (Going_Down, Shaders.Down);
      if Works then
         declare
            Size : aliased constant Descriptor_Pool_Size := (Descriptor_Type_Storage_Buffer, 3 * Buffers_Used);
            Info : aliased constant Descriptor_Pool_Create_Info :=
              (Max_Sets => 3, Pool_Size_Count => 1, Pool_Sizes => Size'Address, others => <>);
         begin
            Made := 0;
            Works := Good (Item, D.Create_Descriptor_Pool (L, Info'Address, Null_Place, Made'Address));
            Item.Sets_Pool := Made;
         end;
      end if;
      if Works then
         declare
            Kinds : aliased constant Handles := [others => Item.Set_Kind];
            Named : aliased Handles := [others => 0];
            Info  : aliased constant Descriptor_Set_Allocate_Info :=
              (Descriptor_Pool => Item.Sets_Pool, Descriptor_Set_Count => 3, Set_Layouts => Kinds'Address,
               others => <>);
         begin
            Works := Good (Item, D.Allocate_Descriptor_Sets (L, Info'Address, Named'Address));
            Item.Sets := Named;
         end;
      end if;
      if Works then
         declare
            Info : aliased constant Command_Pool_Create_Info :=
              (Flags => Command_Pool_Create_Reset_Command_Buffer, Queue_Family_Index => Item.Device.Compute_Family,
               others => <>);
         begin
            Made := 0;
            Works := Good (Item, D.Create_Command_Pool (L, Info'Address, Null_Place, Made'Address));
            Item.Pool := Made;
         end;
      end if;
      if Works then
         declare
            Named : aliased System.Address := Null_Place;
            Info  : aliased constant Command_Buffer_Allocate_Info :=
              (Command_Pool => Item.Pool, Level => Command_Buffer_Level_Primary, Command_Buffer_Count => 1,
               others => <>);
         begin
            Works := Good (Item, D.Allocate_Command_Buffers (L, Info'Address, Named'Address));
            Item.Commands := Named;
         end;
      end if;
      if Works then
         declare
            Line : aliased constant Semaphore_Type_Create_Info :=
              (Semaphore_Type => Semaphore_Type_Timeline, others => <>);
            Info : aliased constant Semaphore_Create_Info := (Next => Line'Address, others => <>);
         begin
            Made := 0;
            Works := Good (Item, D.Create_Semaphore (L, Info'Address, Null_Place, Made'Address));
            Item.Order := Made;
         end;
      end if;
   end Make_Tools;

   procedure Open
     (Item    : in out Painter;
      Account : Memory_Budget.Account;
      Result  : out Verdict;
      Reason  : out Unbounded_String)
   is
      Works : Boolean;
   begin
      Close (Item);
      Acquire (Item.Device, Reason, For_Video => False);
      if Item.Device = null then
         Result := Refused;
         return;
      end if;
      Item.Account := Account;
      Make_Tools (Item, Works);
      Result := (if Works then Fine else Worse (Item));
      if not Works then
         Reason := To_Unbounded_String ("the graphics card does not take the programs that convert pictures");
         Close (Item);
      end if;
   end Open;

   ---------------------------------------------------------------------------------------------------------------
   --  Painting.

   type Setting_Words is array (Shaders.Setting) of Integer_32 with Convention => C;

   --  The weights of the neighbours that make a sample, in 2 ** 14ths.
   One_Weight : constant := 2 ** 14;

   --  How many words Put_Spans may write for Target samples made of Source ones.
   function Span_Room (Source, Target : Positive) return Unsigned_64 is
     (Unsigned_64 (Target) * 5 + Unsigned_64 (Source) + Unsigned_64 (Target));

   type Word_Vector is array (Natural range <>) of Unsigned_32 with Convention => C;

   --  Write for each of Target samples the first neighbour, their number and where their weights are, and the weights
   --  after all of these. A smaller picture takes the average of what a sample covers, a larger one the two nearest.
   --  Next is the first word after them.
   procedure Put_Spans (Words : in out Word_Vector; First : Natural; Source, Target : Positive; Next : out Natural) is
      Ratio : constant Long_Float := Long_Float (Source) / Long_Float (Target);
   begin
      Next := First + 3 * Target;
      for K in 0 .. Target - 1 loop
         declare
            Low, High : Long_Float;
            From, To  : Natural;
            Total     : Integer := 0;
            Most      : Natural := Next;
            Largest   : Integer := -1;
            Weight    : Integer;
         begin
            if Target <= Source then
               Low := Long_Float (K) * Ratio;
               High := Long_Float'Min (Long_Float (Source), Low + Ratio);
               From := Natural'Min (Source - 1, Natural (Long_Float'Floor (Low)));
               To := Natural'Max (From, Natural'Min (Source - 1, Natural (Long_Float'Ceiling (High)) - 1));
            else
               Low := Long_Float'Max (0.0, Long_Float'Min (Long_Float (Source - 1),
                                                           (Long_Float (K) + 0.5) * Ratio - 0.5));
               High := Low;
               From := Natural (Long_Float'Floor (Low));
               To := Natural'Min (Source - 1, From + 1);
            end if;
            Words (First + 3 * K) := Unsigned_32 (From);
            Words (First + 3 * K + 1) := Unsigned_32 (To - From + 1);
            Words (First + 3 * K + 2) := Unsigned_32 (Next);
            for N in From .. To loop
               Weight := Integer
                 (Long_Float (One_Weight)
                  * (if Target <= Source
                     then (Long_Float'Min (High, Long_Float (N + 1)) - Long_Float'Max (Low, Long_Float (N))) / Ratio
                     elsif N = From then 1.0 - (Low - Long_Float (From)) else Low - Long_Float (From)));
               Weight := Integer'Max (0, Weight);
               if Weight > Largest then
                  Largest := Weight;
                  Most := Next;
               end if;
               Words (Next) := Unsigned_32 (Weight);
               Total := Total + Weight;
               Next := Next + 1;
            end loop;
            --  What rounding lost or added goes to the heaviest.
            Words (Most) := Unsigned_32 (Largest + One_Weight - Total);
         end;
      end loop;
   end Put_Spans;

   procedure Wait (Item : in out Painter; Result : out Verdict) is
      Order : aliased constant Handle := Item.Order;
      Value : aliased constant Unsigned_64 := Item.Submitted;
      Info  : aliased constant Semaphore_Wait_Info :=
        (Semaphore_Count => 1, Semaphores => Order'Address, Values => Value'Address, others => <>);
      Code  : constant Result_Code := Item.Device.D.Wait_Semaphores (Item.Device.Logical, Info'Address, Patience);
   begin
      if Code = Timeout then
         Item.Device.Lost := True;
      end if;
      Result := (if Good (Item, Code) then Fine else Worse (Item));
   end Wait;

   --  An image of the size that nobody uses.
   procedure Find_Image
     (Item          : in out Painter;
      Width, Height : Positive;
      Image         : out Shown_Images.Image_Access;
      Result        : out Verdict)
   is
      Place : Natural := 0;
   begin
      Image := null;
      Result := Fine;
      for K in Item.Images'Range loop
         if Item.Images (K) = null then
            Place := K;
         elsif Item.Images (K).Width = Width and then Item.Images (K).Height = Height
           and then Shown_Images.Is_Idle (Item.Images (K))
         then
            Image := Item.Images (K);
            return;
         end if;
      end loop;
      --  One of another size makes room.
      for K in Item.Images'Range loop
         if Place = 0 and then Shown_Images.Is_Idle (Item.Images (K)) then
            Shown_Images.Release (Item.Images (K));
            Place := K;
         end if;
      end loop;
      if Place = 0 then
         Result := In_Use;
         return;
      end if;
      Shown_Images.Make (Item.Images (Place), Item.Device, Item.Account, Width, Height, Result);
      Image := Item.Images (Place);
   end Find_Image;

   --  The picture on this painter's card that a frame has its samples from, or null.
   function Kept_Of
     (Item : Painter; Storage : Buffers.Shared_Buffer; Layout : Frame_Layout) return Buffers.Late_Access
   is
      Source : constant Buffers.Late_Access := Storage.Source_Of;
   begin
      if Source /= null and then Source.all in Kept_Pictures.Kept_Picture
        and then Kept_Pictures.Device_Of (Kept_Pictures.Kept_Picture (Source.all)) = Item.Device
        and then Kept_Pictures.Shape_Of (Kept_Pictures.Kept_Picture (Source.all)).Layout = Layout
      then
         return Source;
      else
         return null;
      end if;
   end Kept_Of;

   procedure Paint
     (Item    : in out Painter;
      Frame   : Videolib.Frames.Frame;
      Plan    : Render_Plans.Plan;
      Chroma  : Videolib.Rendering.Chroma_Filter;
      Orient  : Boolean;
      Width   : Positive;
      Height  : Positive;
      For_Image : Boolean;
      Pixels  : out System.Address;
      Image   : out Shown_Images.Image_Access;
      Result  : out Verdict)
   is
      D      : Calls.Device_Calls renames Item.Device.D;
      Info   : constant Videolib.Frames.Frame_Info := Videolib.Frames.Info (Frame);
      Layout : Frame_Layout renames Info.Layout;
      Planes : constant Plane_Number := Plane_Count (Layout.Format);
      VW     : constant Positive := Info.Visible_Width;
      VH     : constant Positive := Info.Visible_Height;
      Turn   : constant Videolib.Frames.Orientation := (if Orient then Info.Display else Videolib.Frames.Upright);
      Swap   : constant Boolean := Videolib.Frames.Swaps_Axes (Turn);
      TW     : constant Positive := (if Swap then VH else VW);
      TH     : constant Positive := (if Swap then VW else VH);
      Scaled : constant Boolean := TW /= Width or else TH /= Height;
      --  The planes one after another, each from a multiple of four bytes on.
      Starts : array (Plane_Number range 1 .. 3) of Unsigned_64 := [others => 0];
      Total  : Unsigned_64 := 0;
      Spans  : constant Unsigned_64 := (if Scaled then Span_Room (TW, Width) + Span_Room (TH, Height) else 0);
      Curve_Words : constant Unsigned_64 := (if Plan.Mapped then Tone_Curves.Table_Words else 0);
      S      : Setting_Words := [others => 0];
      --  The frame stays as it is while Storage is there, and with it the picture on the card.
      Storage : constant Buffers.Shared_Buffer := Frame_Bridge.Storage (Frame);
      Kept    : constant Buffers.Late_Access := Kept_Of (Item, Storage, Info.Layout);
      Target  : Stores.Buffer;

      procedure Make
        (Area : in out Stores.Buffer; Size : Unsigned_64; Where : Stores.Home; Usage : Unsigned_32 := 0) is
      begin
         if Result = Fine then
            if Size > Unsigned_64 (Item.Device.Limits.Max_Storage_Buffer_Range) then
               Result := Refused;
            else
               Stores.Provide
                 (Item.Device.all, Item.Account, Size, Buffer_Usage_Storage_Buffer or Usage, Where, Area, Result);
            end if;
         end if;
      end Make;

      procedure Fill_Settings is
         Factors : constant Videolib.Colour.Factors := Videolib.Colour.Factors_Of (Plan.Conv);
         Deep    : constant Boolean := Layout.Planes (1).Element_Bytes = 2;
         C       : constant Plane_Number := (if Planes = 1 then 1 else 2);
         Across, Down : Render_Plans.Siting;

         --  The taps of even and odd positions, taken from far inside the picture.
         procedure Put_Taps
           (Shift : Natural; Where : Render_Plans.Siting; Size : Positive;
            Shift_At, Even_Step, Odd_Step, Last, Even_Weight, Odd_Weight : Shaders.Setting)
         is
            Even : constant Render_Plans.Tap := Render_Plans.Tap_For (8, Shift, Where, 100, Chroma);
            Odd  : constant Render_Plans.Tap := Render_Plans.Tap_For (9, Shift, Where, 100, Chroma);
         begin
            S (Shift_At) := Integer_32 (Shift);
            S (Last) := Integer_32 (Size - 1);
            if Shift > 0 then
               S (Even_Step) := Integer_32 (Even.I0 - 4);
               S (Odd_Step) := Integer_32 (Odd.I0 - 4);
               S (Even_Weight) := Integer_32 (Even.W1);
               S (Odd_Weight) := Integer_32 (Odd.W1);
            end if;
         end Put_Taps;

         use Shaders;
      begin
         Render_Plans.Sitings (Plan.Desc.Location, Across, Down);
         S (Shaders.Width) := Integer_32 (VW);
         S (Shaders.Height) := Integer_32 (VH);
         S (Left) := Integer_32 (Info.Crop_Left);
         S (Top) := Integer_32 (Info.Crop_Top);
         Put_Taps (Chroma_Shift_X (Layout.Format), Across, Layout.Planes (C).Width,
                   Across_Shift, Across_Even_Step, Across_Odd_Step, Across_Last, Across_Even_Weight,
                   Across_Odd_Weight);
         Put_Taps (Chroma_Shift_Y (Layout.Format), Down, Layout.Planes (C).Height,
                   Down_Shift, Down_Even_Step, Down_Odd_Step, Down_Last, Down_Even_Weight, Down_Odd_Weight);
         S (Luma_Zero) := Integer_32 (Factors.Luma_Zero);
         S (Chroma_Zero) := Integer_32 (Factors.Chroma_Zero);
         S (Luma_Step) := (if Deep then 2 else 1);
         S (Chroma_Step) := S (Luma_Step);
         S (Sample_Mask) := (if Deep then 65_535 else 255);
         S (Luma_Stride) := Integer_32 (Layout.Planes (1).Stride);
         S (Chroma_Stride) := Integer_32 (Layout.Planes (C).Stride);
         S (Luma_Offset) := Integer_32 (Starts (1));
         S (Cb_Offset) := Integer_32 (Starts (if Planes = 1 then 1 else 2));
         S (Cr_Offset) := Integer_32 (Starts (if Planes = 1 then 1 else 3));
         if Kept /= null then
            declare
               Shape : constant Kept_Pictures.Geometry :=
                 Kept_Pictures.Shape_Of (Kept_Pictures.Kept_Picture (Kept.all));
            begin
               S (Chroma_Step) := 2 * S (Luma_Step);
               S (Luma_Stride) := Integer_32 (Shape.Stride);
               S (Chroma_Stride) := Integer_32 (Shape.Stride);
               S (Luma_Offset) := Integer_32 (Shape.Luma);
               S (Cb_Offset) := Integer_32 (Shape.Chroma);
               S (Cr_Offset) := S (Cb_Offset) + S (Luma_Step);
               S (Sample_Shift) := Integer_32 (Shape.Shift);
            end;
         end if;
         S (Peak) := Integer_32 (Factors.Highest);
         S (Red_1) := Factors.By (1, 1);
         S (Green_1) := Factors.By (2, 1);
         S (Blue_1) := Factors.By (3, 1);
         --  Gray has no colour differences.
         if Planes > 1 then
            S (Red_2) := Factors.By (1, 2);
            S (Red_3) := Factors.By (1, 3);
            S (Green_2) := Factors.By (2, 2);
            S (Green_3) := Factors.By (2, 3);
            S (Blue_2) := Factors.By (3, 2);
            S (Blue_3) := Factors.By (3, 3);
         end if;
         if Plan.Mapped then
            declare
               To_709 : constant Tone_Curves.Factor_Matrix := Tone_Curves.To_BT709 (Plan.Curve);
               Scene  : constant Tone_Curves.Factor_Row := Tone_Curves.Scene_Weights;
            begin
               S (Tone_Curve) := (if Tone_Curves.Is_Scene_Light (Plan.Curve) then 2 else 1);
               S (Light_Table) := 0;
               S (Scene_Gains) := Tone_Curves.Light_Words;
               S (Picture_Gains) := Tone_Curves.Light_Words + Tone_Curves.Gain_Words;
               S (Output_Table) := Tone_Curves.Light_Words + 2 * Tone_Curves.Gain_Words;
               S (Scene_1) := Scene (1);
               S (Scene_2) := Scene (2);
               S (Scene_3) := Scene (3);
               S (To_Red_1) := To_709 (1, 1);
               S (To_Red_2) := To_709 (1, 2);
               S (To_Red_3) := To_709 (1, 3);
               S (To_Green_1) := To_709 (2, 1);
               S (To_Green_2) := To_709 (2, 2);
               S (To_Green_3) := To_709 (2, 3);
               S (To_Blue_1) := To_709 (3, 1);
               S (To_Blue_2) := To_709 (3, 2);
               S (To_Blue_3) := To_709 (3, 3);
            end;
         end if;
         --  Where the pixel of column X and row Y goes: First + X * Across + Y * Down.
         declare
            W : constant Integer_32 := Integer_32 (TW);
            R : constant Integer_32 := Integer_32 (VW - 1);
            B : constant Integer_32 := Integer_32 (VH - 1);

            procedure Put (First, Column, Row : Integer_32) is
            begin
               S (Target_First) := First;
               S (Target_Across) := Column;
               S (Target_Down) := Row;
            end Put;
         begin
            case Turn is
               when Videolib.Frames.Upright           => Put (0, 1, W);
               when Videolib.Frames.Rotate_90         => Put (B, W, -1);
               when Videolib.Frames.Rotate_180        => Put (R + B * W, -1, -W);
               when Videolib.Frames.Rotate_270        => Put (R * W, -W, 1);
               when Videolib.Frames.Mirror            => Put (R, -1, W);
               when Videolib.Frames.Mirror_Rotate_90  => Put (B + R * W, -W, -1);
               when Videolib.Frames.Mirror_Rotate_180 => Put (B * W, 1, -W);
               when Videolib.Frames.Mirror_Rotate_270 => Put (0, W, 1);
            end case;
         end;
         S (Turned_Width) := Integer_32 (TW);
         S (Turned_Height) := Integer_32 (TH);
         S (Scaled_Width) := Integer_32 (Painters.Paint.Width);
         S (Scaled_Height) := Integer_32 (Painters.Paint.Height);
      end Fill_Settings;

      procedure Fill_Samples is
      begin
         for P in 1 .. Planes loop
            declare
               procedure Copy (Data : Byte_Array; Unused : Plane_Layout);
               procedure Copy (Data : Byte_Array; Unused : Plane_Layout) is
                  use type Byte_Offset;
                  All_Bytes : Byte_Array (0 .. Byte_Offset (Total) - 1) with Import, Address => Item.Samples.Place;
                  To        : constant Byte_Offset := Byte_Offset (Starts (P));
               begin
                  All_Bytes (To .. To + Data'Length - 1) := Data;
               end Copy;
            begin
               Videolib.Frames.Read_Plane (Frame, P, Copy'Access);
            end;
         end loop;
      end Fill_Samples;

      procedure Fill_Tables is
         Count : constant Natural := Natural (Curve_Words + Spans);
         Words : Word_Vector (0 .. Natural'Max (Count, 1) - 1) with Import, Address => Item.Tables.Place;
         Next, Last : Natural;
      begin
         if Plan.Mapped then
            declare
               Curve : Tone_Curves.Word_Array (0 .. Tone_Curves.Table_Words - 1)
                 with Import, Address => Item.Tables.Place;
            begin
               Tone_Curves.Export (Plan.Curve, Curve);
            end;
         end if;
         if Scaled then
            S (Shaders.Column_Spans) := Integer_32 (Curve_Words);
            Put_Spans (Words, Natural (Curve_Words), TW, Width, Next);
            S (Shaders.Row_Spans) := Integer_32 (Next);
            Put_Spans (Words, Next, TH, Height, Last);
            pragma Assert (Last <= Count);
         end if;
      end Fill_Tables;

      --  Run a program for a picture of Columns x Rows, after what ran before.
      procedure Run (Kind : Program_Kind; Columns, Rows : Positive) is
         Set  : aliased constant Handle := Item.Sets (Kind);
         Wall : aliased constant Memory_Barrier2 :=
           (Src_Stage_Mask  => Pipeline_Stage_2_Compute_Shader,
            Src_Access_Mask => Access_2_Shader_Storage_Write,
            Dst_Stage_Mask  => Pipeline_Stage_2_Compute_Shader or Pipeline_Stage_2_Host,
            Dst_Access_Mask => Access_2_Shader_Storage_Read or Access_2_Host_Read,
            others          => <>);
         Info : aliased constant Dependency_Info :=
           (Memory_Barrier_Count => 1, Memory_Barriers => Wall'Address, others => <>);
      begin
         D.Cmd_Bind_Pipeline (Item.Commands, Pipeline_Bind_Point_Compute, Item.Programs (Kind));
         D.Cmd_Bind_Descriptor_Sets
           (Item.Commands, Pipeline_Bind_Point_Compute, Item.Layout, 0, 1, Set'Address, 0, Null_Place);
         D.Cmd_Dispatch (Item.Commands, Unsigned_32 ((Columns + 7) / 8), Unsigned_32 ((Rows + 7) / 8), 1);
         D.Cmd_Pipeline_Barrier2 (Item.Commands, Info'Address);
      end Run;

      procedure Name_Buffers is
         type Buffer_Row is array (0 .. Buffers_Used - 1) of aliased Descriptor_Buffer_Info;
         type Buffer_Table is array (Program_Kind) of Buffer_Row;

         function Whole (Area : Stores.Buffer) return Descriptor_Buffer_Info is ((Area.Object, 0, Area.Size));

         First_Target : constant Descriptor_Buffer_Info := Whole (if Scaled then Item.Turned else Target);
         Table  : aliased constant Buffer_Table :=
           [Converting   => [Whole (Item.Settings),
                             Whole (if Kept = null then Item.Samples
                                    else Kept_Pictures.Area_Of (Kept_Pictures.Kept_Picture (Kept.all))),
                             Whole (Item.Tables), First_Target],
            Going_Across => [Whole (Item.Settings), First_Target, Whole (Item.Tables),
                             Whole (if Scaled then Item.Sums else Target)],
            Going_Down   => [Whole (Item.Settings), Whole (if Scaled then Item.Sums else Target),
                             Whole (Item.Tables), Whole (Target)]];
         Writes : aliased array (Program_Kind) of aliased Write_Descriptor_Set;
      begin
         for Kind in Program_Kind loop
            Writes (Kind) :=
              (Dst_Set => Item.Sets (Kind), Descriptor_Count => Buffers_Used,
               Descriptor_Type => Descriptor_Type_Storage_Buffer, Buffer_Info => Table (Kind)'Address, others => <>);
         end loop;
         D.Update_Descriptor_Sets (Item.Device.Logical, 3, Writes'Address, 0, Null_Place);
      end Name_Buffers;

      --  Copy the pixels to the image and leave it to who draws it.
      procedure Copy_To_Image is
         Whole : constant Image_Subresource_Range := (Image_Aspect_Color, 0, 1, 0, 1);
         Part  : aliased constant Buffer_Image_Copy :=
           (Image_Subresource => (Image_Aspect_Color, 0, 0, 1),
            Image_Extent      => (Unsigned_32 (Width), Unsigned_32 (Height), 1), others => <>);

         procedure Turn_Around (Change : Image_Memory_Barrier2; With_Pixels : Boolean) is
            One  : aliased constant Image_Memory_Barrier2 := Change;
            Wall : aliased constant Memory_Barrier2 :=
              (Src_Stage_Mask  => Pipeline_Stage_2_Compute_Shader,
               Src_Access_Mask => Access_2_Shader_Storage_Write,
               Dst_Stage_Mask  => Pipeline_Stage_2_All_Transfer,
               Dst_Access_Mask => Access_2_Transfer_Read, others => <>);
            Info : aliased constant Dependency_Info :=
              (Memory_Barrier_Count => (if With_Pixels then 1 else 0), Memory_Barriers => Wall'Address,
               Image_Memory_Barrier_Count => 1, Image_Memory_Barriers => One'Address, others => <>);
         begin
            D.Cmd_Pipeline_Barrier2 (Item.Commands, Info'Address);
         end Turn_Around;
      begin
         --  What the image had, and who had it, does not matter any more.
         Turn_Around
           ((Dst_Stage_Mask => Pipeline_Stage_2_All_Transfer, Dst_Access_Mask => Access_2_Transfer_Write,
             Old_Layout => Image_Layout_Undefined, New_Layout => Image_Layout_Transfer_Dst_Optimal,
             Src_Queue_Family_Index => Ignored_Family, Dst_Queue_Family_Index => Ignored_Family,
             Image => Image.Object, Subresource_Range => Whole, others => <>), True);
         D.Cmd_Copy_Buffer_To_Image
           (Item.Commands, Target.Object, Image.Object, Image_Layout_Transfer_Dst_Optimal, 1, Part'Address);
         Turn_Around
           ((Src_Stage_Mask => Pipeline_Stage_2_All_Transfer, Src_Access_Mask => Access_2_Transfer_Write,
             Old_Layout => Image_Layout_Transfer_Dst_Optimal, New_Layout => Image_Layout_General,
             Src_Queue_Family_Index => Item.Device.Compute_Family, Dst_Queue_Family_Index => Outside_Family,
             Image => Image.Object, Subresource_Range => Whole, others => <>), False);
      end Copy_To_Image;

      Begun : aliased constant Command_Buffer_Begin_Info :=
        (Flags => Command_Buffer_Usage_One_Time_Submit, others => <>);
      Works : Boolean;
   begin
      Pixels := Null_Place;
      Image := null;
      Result := Fine;
      if Item.Device.Lost then
         Result := Lost;
         return;
      end if;
      for P in 1 .. Planes loop
         declare
            Plane : Plane_Layout renames Layout.Planes (P);
         begin
            Starts (P) := Total;
            Total := Total + Unsigned_64 (Byte_Count (Plane.Height - 1) * Plane.Stride + Plane.Row_Bytes);
            Total := (Total + 3) / 4 * 4;
         end;
      end loop;
      if Unsigned_32 (Positive'Max (TW, Width) - 1) / 8 >= Item.Device.Limits.Max_Compute_Work_Group_Count (0)
        or else Unsigned_32 (Positive'Max (TH, Height) - 1) / 8 >= Item.Device.Limits.Max_Compute_Work_Group_Count (1)
      then
         Result := Refused;
         return;
      end if;
      Make (Item.Settings, Setting_Words'Length * 4, Stores.To_Card);
      if Kept = null then
         Make (Item.Samples, Total, Stores.To_Card);
      end if;
      Make (Item.Tables, Unsigned_64'Max (4, 4 * (Curve_Words + Spans)), Stores.To_Card);
      if Scaled then
         Make (Item.Turned, 4 * Unsigned_64 (TW) * Unsigned_64 (TH), Stores.On_Card);
         Make (Item.Sums, 12 * Unsigned_64 (Width) * Unsigned_64 (TH), Stores.On_Card);
      end if;
      if For_Image then
         Make (Item.Drawn, 4 * Unsigned_64 (Width) * Unsigned_64 (Height), Stores.On_Card, Buffer_Usage_Transfer_Src);
         Target := Item.Drawn;
         if Result = Fine then
            Find_Image (Item, Width, Height, Image, Result);
         end if;
      else
         Make (Item.Shown, 4 * Unsigned_64 (Width) * Unsigned_64 (Height), Stores.From_Card);
         Target := Item.Shown;
      end if;
      if Result /= Fine then
         return;
      end if;
      Fill_Settings;
      if Kept = null then
         Fill_Samples;
      end if;
      Fill_Tables;
      declare
         On_Card : Setting_Words with Import, Address => Item.Settings.Place;
      begin
         On_Card := S;
      end;
      Name_Buffers;
      Works := Good (Item, D.Begin_Command_Buffer (Item.Commands, Begun'Address));
      if Works then
         Run (Converting, VW, VH);
         if Scaled then
            Run (Going_Across, Width, TH);
            Run (Going_Down, Width, Height);
         end if;
         if For_Image then
            Copy_To_Image;
         end if;
         Works := Good (Item, D.End_Command_Buffer (Item.Commands));
      end if;
      if Works then
         if For_Image then
            --  After all that was promised of its timeline.
            Image.Ready := Unsigned_64'Max (Image.Ready, Image.Until_Value) + 1;
            Submit (Item.Device.all, Item.Device.Compute_Queue, Item.Commands, Item.Order, Item.Submitted,
                    Item.Submitted + 1, Works, Image.Order, Image.Ready);
         else
            Submit (Item.Device.all, Item.Device.Compute_Queue, Item.Commands, Item.Order, Item.Submitted,
                    Item.Submitted + 1, Works);
         end if;
      end if;
      if not Works then
         Result := Worse (Item);
         Image := null;
         return;
      end if;
      Item.Submitted := Item.Submitted + 1;
      Wait (Item, Result);
      if Result /= Fine then
         Image := null;
      elsif For_Image then
         Shown_Images.Share (Image);
      else
         Pixels := Item.Shown.Place;
      end if;
   end Paint;

end Videolib.Internal.Vulkan.Painters;

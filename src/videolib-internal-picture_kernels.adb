with Ada.Finalization;
with Ada.Numerics.Long_Elementary_Functions;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Picture_Filters;
with Videolib.Internal.Work_Budget;
with Videolib.Internal.Worker_Pools;
with Videolib.Limits;
with Videolib.Pixel_Formats;
with Videolib.Timestamps;

package body Videolib.Internal.Picture_Kernels is

   use Ada.Numerics.Long_Elementary_Functions;
   use Filter_Rows;
   use Videolib.Pixel_Formats;
   use type Interfaces.Integer_32;
   use type Interfaces.Integer_64;
   use type Videolib.Filters.Scale_Kernel;
   use type Worker_Pools.Pool_Access;

   subtype Wide_Sample is Interfaces.Integer_64;

   One : constant := 16_384;

   type Row_Access is access Sample_Row;
   procedure Free is new Ada.Unchecked_Deallocation (Sample_Row, Row_Access);

   --  Heap storage charged to an account.
   type Store is new Ada.Finalization.Limited_Controlled with record
      Values  : Row_Access;
      Charged : Byte_Count := 0;
      Account : Memory_Budget.Account;
   end record;
   overriding procedure Finalize (Item : in out Store);
   overriding procedure Finalize (Item : in out Store) is
   begin
      if Item.Values /= null then
         Free (Item.Values);
         Item.Account.Release (Item.Charged);
         Item.Charged := 0;
      end if;
   end Finalize;

   procedure Allocate (Item : in out Store; Count : Natural_64; Space : Workspace; Status : out Status_Code) is
   begin
      Finalize (Item);
      if Count not in 1 .. 2 ** 28 then
         Status := Over_Limit;
         return;
      end if;
      Item.Account := Space.Account;
      Item.Account.Reserve (Byte_Count (Count) * 4, Status);
      if Status /= Ok then
         return;
      end if;
      begin
         Item.Values := new Sample_Row'(0 .. Natural (Count) - 1 => 0);
         Item.Charged := Byte_Count (Count) * 4;
      exception
         when Storage_Error =>
            Item.Account.Release (Byte_Count (Count) * 4);
            Status := Out_Of_Memory;
      end;
   end Allocate;

   --  The weights of an axis: sample I of the result takes Taps samples of the source from First (I) on, whose
   --  weights are at I * Taps and after.
   type Axis is limited record
      Taps    : Positive := 1;
      Count   : Positive := 1;
      Firsts  : Store;
      Weights : Store;
   end record;

   type Shape is (Triangle, Cubic, Lobes, Gauss);

   function Curve (Kind : Shape; X : Long_Float) return Long_Float is
      D  : constant Long_Float := abs X;
      Pi : constant := Ada.Numerics.Pi;
   begin
      case Kind is
         when Triangle =>
            return Long_Float'Max (0.0, 1.0 - D);
         when Cubic =>
            return (if D < 1.0 then (1.5 * D - 2.5) * D * D + 1.0
                    elsif D < 2.0 then ((-0.5 * D + 2.5) * D - 4.0) * D + 2.0 else 0.0);
         when Lobes =>
            return (if D < 1.0E-9 then 1.0 elsif D >= 3.0 then 0.0
                    else 3.0 * Sin (Pi * D) * Sin (Pi * D / 3.0) / (Pi * Pi * D * D));
         when Gauss =>
            return Exp (-0.5 * D * D);
      end case;
   end Curve;

   function Support (Kind : Shape) return Long_Float is
     (case Kind is when Triangle => 1.0, when Cubic => 2.0, when Lobes | Gauss => 3.0);

   --  Weights for samples at Origin + I * Step of the source, the curve widened Spread times.
   procedure Prepare
     (Item         : in out Axis;
      Kind         : Shape;
      Count        : Positive;
      Origin, Step : Long_Float;
      Spread       : Long_Float;
      Space        : in out Workspace;
      Status       : out Status_Code)
   is
      Reach : constant Long_Float := Support (Kind) * Spread;
   begin
      Status := Ok;
      Item.Count := Count;
      Item.Taps := 2 * Natural (Long_Float'Ceiling (Reach)) + 1;
      Work_Budget.Charge (Space.Work, Natural_64 (Count) * Natural_64 (Item.Taps), Status);
      if Status = Ok then
         Allocate (Item.Firsts, Natural_64 (Count), Space, Status);
      end if;
      if Status = Ok then
         Allocate (Item.Weights, Natural_64 (Count) * Natural_64 (Item.Taps), Space, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      for I in 0 .. Count - 1 loop
         declare
            Centre : constant Long_Float := Origin + Long_Float (I) * Step;
            First  : constant Integer := Integer (Long_Float'Rounding (Centre)) - (Item.Taps - 1) / 2;
            Exact  : array (0 .. Item.Taps - 1) of Long_Float;
            Sum    : Long_Float := 0.0;
            Total  : Sample := 0;
            Best   : Natural := 0;
         begin
            for T in Exact'Range loop
               Exact (T) := Curve (Kind, (Long_Float (First + T) - Centre) / Spread);
               Sum := Sum + Exact (T);
               if Exact (T) > Exact (Best) then
                  Best := T;
               end if;
            end loop;
            Item.Firsts.Values (I) := Sample (First);
            for T in Exact'Range loop
               Item.Weights.Values (I * Item.Taps + T) :=
                 Sample (Long_Float'Rounding (Exact (T) / Sum * Long_Float (One)));
               Total := Total + Item.Weights.Values (I * Item.Taps + T);
            end loop;
            --  What rounding lost or added goes to the largest weight.
            Item.Weights.Values (I * Item.Taps + Best) := Item.Weights.Values (I * Item.Taps + Best) + One - Total;
         end;
      end loop;
   end Prepare;

   --  The rows of a plane, each weighed along Across, with six fractional bits.
   type Plane_Pass is limited record
      Values : Store;
      Size   : Positive := 1;   --  values in a row
      Rows   : Positive := 1;
   end record;
   type Pass_List is array (Plane_Number) of Plane_Pass;
   type Axis_List is array (1 .. 2) of Axis;   --  of luma, or all planes, and of chroma

   procedure Weigh_Rows
     (Source : View;
      Plane  : Plane_Number;
      Across : Axis;
      Pass   : in out Plane_Pass;
      Space  : in out Workspace;
      Status : out Status_Code)
   is
      Step  : constant Positive := Channels (Format (Source));
      Wide  : constant Positive := Width (Source, Plane);
      Token : constant Videolib.Limits.Cancellation_Token := Space.Work.Token;
      Band  : constant := 16;

      type Bands is limited new Worker_Pools.Job with null record;
      overriding procedure Run (Item : in out Bands; Part : Natural);
      overriding procedure Run (Item : in out Bands; Part : Natural) is
         Line : Sample_Row (0 .. Wide * Step - 1);
      begin
         if Videolib.Limits.Is_Cancelled (Token) then
            return;
         end if;
         for Row in Part * Band .. Natural'Min (Pass.Rows, (Part + 1) * Band) - 1 loop
            Load (Source, Plane, Row, Line);
            for I in 0 .. Across.Count - 1 loop
               declare
                  First : constant Integer := Integer (Across.Firsts.Values (I));
                  Base  : constant Natural := I * Across.Taps;
               begin
                  for C in 0 .. Step - 1 loop
                     declare
                        Sum : Sample := 128;
                     begin
                        if First >= 0 and then First + Across.Taps <= Wide then
                           for T in 0 .. Across.Taps - 1 loop
                              Sum := Sum + Across.Weights.Values (Base + T) * Line ((First + T) * Step + C);
                           end loop;
                        else
                           for T in 0 .. Across.Taps - 1 loop
                              Sum := Sum + Across.Weights.Values (Base + T)
                                * Line (Integer'Max (0, Integer'Min (First + T, Wide - 1)) * Step + C);
                           end loop;
                        end if;
                        Pass.Values.Values (Row * Pass.Size + I * Step + C) := Sum / 256;
                     end;
                  end loop;
               end;
            end loop;
         end loop;
      end Run;

      Work  : aliased Bands;
      Parts : Positive;
   begin
      Status := Ok;
      Pass.Size := Across.Count * Step;
      Pass.Rows := Height (Source, Plane);
      Work_Budget.Charge
        (Space.Work, Natural_64 (Pass.Rows) * Natural_64 (Pass.Size) * Natural_64 (1 + Across.Taps / 32), Status);
      if Status = Ok then
         Allocate (Pass.Values, Natural_64 (Pass.Rows) * Natural_64 (Pass.Size), Space, Status);
      end if;
      if Status /= Ok then
         return;
      end if;
      Parts := (Pass.Rows + Band - 1) / Band;
      if Space.Pool = null then
         for Part in 0 .. Parts - 1 loop
            Work.Run (Part);
         end loop;
      else
         Worker_Pools.Execute (Space.Pool.all, Work, Parts);
      end if;
      if Videolib.Limits.Is_Cancelled (Token) then
         Status := Cancelled;
      end if;
   end Weigh_Rows;

   type Column_Maker
     (Passes : not null access constant Pass_List; Down : not null access constant Axis_List)
   is limited new Row_Maker with record
      Source : View;
      Depth  : Positive := 8;
      --  Of sharpening: how much of the difference is added; no plane but those told is changed.
      Sharp  : Boolean := False;
      Amount : Sample := 0;
   end record;
   overriding procedure Make (Item : Column_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row);

   function Is_Chroma (Kind : Pixel_Format; Plane : Plane_Number) return Boolean is
     (Plane > 1 and then Is_YCbCr (Kind));

   overriding procedure Make (Item : Column_Maker; Plane : Plane_Number; Row : Natural; Target : out Sample_Row) is
      subtype Line is Sample_Row (0 .. Target'Length - 1);
      Kind : constant Pixel_Format := Format (Item.Source);
   begin
      if Item.Sharp and then Is_Chroma (Kind, Plane) then
         Load (Item.Source, Plane, Row, Target);
         return;
      end if;
      declare
         Down  : Axis renames Item.Down (if Is_Chroma (Kind, Plane) then 2 else 1);
         Pass  : Plane_Pass renames Item.Passes (Plane);
         First : constant Integer := Integer (Down.Firsts.Values (Row));

         function From (T : Natural) return Natural is
           (Integer'Max (0, Integer'Min (First + T, Pass.Rows - 1)) * Pass.Size);
      begin
         if Item.Depth <= 10 then
            declare
               Sum : Line := [others => 2 ** 19];
            begin
               for T in 0 .. Down.Taps - 1 loop
                  declare
                     Weight : constant Sample := Down.Weights.Values (Row * Down.Taps + T);
                     Start  : constant Natural := From (T);
                  begin
                     if Weight /= 0 then
                        for X in Line'Range loop
                           Sum (X) := Sum (X) + Weight * Pass.Values.Values (Start + X);
                        end loop;
                     end if;
                  end;
               end loop;
               for X in Line'Range loop
                  Target (Target'First + X) := Sum (X) / 2 ** 20;
               end loop;
            end;
         else
            declare
               Sum : array (Line'Range) of Wide_Sample := [others => 2 ** 19];
            begin
               for T in 0 .. Down.Taps - 1 loop
                  declare
                     Weight : constant Wide_Sample := Wide_Sample (Down.Weights.Values (Row * Down.Taps + T));
                     Start  : constant Natural := From (T);
                  begin
                     if Weight /= 0 then
                        for X in Line'Range loop
                           Sum (X) := Sum (X) + Weight * Wide_Sample (Pass.Values.Values (Start + X));
                        end loop;
                     end if;
                  end;
               end loop;
               for X in Line'Range loop
                  Target (Target'First + X) := Sample (Sum (X) / 2 ** 20);
               end loop;
            end;
         end if;
      end;
      if Item.Sharp then
         declare
            Own  : Line;
            Step : constant Positive := Channels (Kind);
         begin
            Load (Item.Source, Plane, Row, Own);
            for X in Line'Range loop
               if Has_Alpha (Kind) and then X mod Step = 3 then
                  Target (Target'First + X) := Own (X);
               else
                  declare
                     More : constant Sample := (Own (X) - Target (Target'First + X)) * Item.Amount;
                  begin
                     Target (Target'First + X) :=
                       Own (X) + (if More >= 0 then (More + 128) / 256 else -((-More + 127) / 256));
                  end;
               end if;
            end loop;
         end;
      end if;
   end Make;

   --  Weigh the planes that need it, then make the frame.
   procedure Apply
     (Item         : Videolib.Frames.Frame;
      Info         : Videolib.Frames.Frame_Info;
      Across, Down : aliased Axis_List;
      Sharp        : Boolean;
      Amount       : Natural;
      Space        : in out Workspace;
      Result       : out Videolib.Frames.Frame;
      Status       : out Status_Code)
   is
      Source : constant View := Open (Item);
      Kind   : constant Pixel_Format := Format (Source);
      Passes : aliased Pass_List;
   begin
      Result := Videolib.Frames.Null_Frame;
      for P in 1 .. Plane_Count (Kind) loop
         if not (Sharp and then Is_Chroma (Kind, P)) then
            Weigh_Rows (Source, P, Across (if Is_Chroma (Kind, P) then 2 else 1), Passes (P), Space, Status);
            if Status /= Ok then
               return;
            end if;
         end if;
      end loop;
      declare
         Maker : constant Column_Maker :=
           (Passes => Passes'Access, Down => Down'Access, Source => Source, Depth => Info.Layout.Bit_Depth,
            Sharp  => Sharp, Amount => Sample (Amount));
      begin
         Make_Frame (Maker, Info, 1 + Down (1).Taps / 32, Space, Result, Status);
      end;
   end Apply;

   procedure Scale
     (Item          : Videolib.Frames.Frame;
      Width, Height : Positive;
      Kernel        : Videolib.Filters.Scale_Kernel;
      Space         : in out Workspace;
      Result        : out Videolib.Frames.Frame;
      Status        : out Status_Code)
   is
      Info         : Videolib.Frames.Frame_Info := Picture_Filters.Info_Of (Item);
      Kind         : constant Pixel_Format := Info.Layout.Format;
      Old_Width    : constant Positive := Info.Layout.Width;
      Old_Height   : constant Positive := Info.Layout.Height;
      Across, Down : aliased Axis_List;
      Side, Rise   : Picture_Filters.Siting;
      Curve_Kind   : constant Shape :=
        (case Kernel is
            when Videolib.Filters.Bilinear => Triangle,
            when Videolib.Filters.Bicubic => Cubic,
            when Videolib.Filters.Lanczos => Lobes);

      --  A sample of the result lies at (Every * I + Place) luma samples, its centre half a sample further.
      procedure Prepare_Axis
        (Target : in out Axis; Old_Size, New_Size : Positive; Shift : Natural; Place : Picture_Filters.Siting)
      is
         Every : constant Long_Float := Long_Float (2 ** Shift);
         Ratio : constant Long_Float := Long_Float (Old_Size) / Long_Float (New_Size);
         Off   : constant Long_Float := (if Shift = 0 then 0.0 else Long_Float (Place) / 2.0);
      begin
         Prepare (Target, Curve_Kind, (New_Size - 1) / 2 ** Shift + 1,
                  ((Off + 0.5) * Ratio - 0.5 - Off) / Every, Ratio, Long_Float'Max (1.0, Ratio), Space, Status);
      end Prepare_Axis;
   begin
      Result := Videolib.Frames.Null_Frame;
      Picture_Filters.Sitings (Info.Colour.Location, Side, Rise);
      Prepare_Axis (Across (1), Old_Width, Width, 0, 0);
      if Status = Ok then
         Prepare_Axis (Down (1), Old_Height, Height, 0, 0);
      end if;
      if Status = Ok and then Is_YCbCr (Kind) and then not Is_Gray (Kind) then
         Prepare_Axis (Across (2), Old_Width, Width, Chroma_Shift_X (Kind), Side);
         if Status = Ok then
            Prepare_Axis (Down (2), Old_Height, Height, Chroma_Shift_Y (Kind), Rise);
         end if;
      end if;
      if Status /= Ok then
         return;
      end if;
      Info.Layout.Width := Width;
      Info.Layout.Height := Height;
      if Height /= Old_Height then
         Info.Interlaced := False;
         Info.Top_First := True;
      end if;
      if Info.Aspect_Known and then Info.Sample_Aspect.Numerator < 2 ** 30
        and then Info.Sample_Aspect.Denominator < 2 ** 30
      then
         declare
            N : constant Positive_64 :=
              Info.Sample_Aspect.Numerator * Positive_64 (Old_Width) * Positive_64 (Height);
            D : constant Positive_64 :=
              Info.Sample_Aspect.Denominator * Positive_64 (Old_Height) * Positive_64 (Width);
            G : constant Positive_64 := Videolib.Timestamps.GCD (N, D);
         begin
            Info.Sample_Aspect := (N / G, D / G);
         end;
      end if;
      Apply (Item, Info, Across, Down, False, 0, Space, Result, Status);
   end Scale;

   procedure Soften
     (Item   : Videolib.Frames.Frame;
      Radius : Positive;
      Sharp  : Boolean;
      Amount : Natural;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code)
   is
      Info         : constant Videolib.Frames.Frame_Info := Picture_Filters.Info_Of (Item);
      Kind         : constant Pixel_Format := Info.Layout.Format;
      Across, Down : aliased Axis_List;

      procedure Prepare_Axis (Target : in out Axis; Size : Positive; Shift : Natural) is
      begin
         Prepare (Target, Gauss, (Size - 1) / 2 ** Shift + 1, 0.0, 1.0,
                  Long_Float (Radius) / 16.0 / Long_Float (2 ** Shift), Space, Status);
      end Prepare_Axis;
   begin
      Result := Videolib.Frames.Null_Frame;
      Prepare_Axis (Across (1), Info.Layout.Width, 0);
      if Status = Ok then
         Prepare_Axis (Down (1), Info.Layout.Height, 0);
      end if;
      if Status = Ok and then not Sharp and then Is_YCbCr (Kind) and then not Is_Gray (Kind) then
         Prepare_Axis (Across (2), Info.Layout.Width, Chroma_Shift_X (Kind));
         if Status = Ok then
            Prepare_Axis (Down (2), Info.Layout.Height, Chroma_Shift_Y (Kind));
         end if;
      end if;
      if Status = Ok then
         Apply (Item, Info, Across, Down, Sharp, Amount, Space, Result, Status);
      end if;
   end Soften;

   procedure Blur
     (Item   : Videolib.Frames.Frame;
      Radius : Positive;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code) is
   begin
      Soften (Item, Radius, False, 0, Space, Result, Status);
   end Blur;

   procedure Sharpen
     (Item   : Videolib.Frames.Frame;
      Radius : Positive;
      Amount : Videolib.Filters.Factor;
      Space  : in out Workspace;
      Result : out Videolib.Frames.Frame;
      Status : out Status_Code) is
   begin
      Soften (Item, Radius, True, Amount, Space, Result, Status);
   end Sharpen;

end Videolib.Internal.Picture_Kernels;

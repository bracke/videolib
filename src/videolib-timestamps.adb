with Interfaces;
with Videolib.Internal.Checked;

package body Videolib.Timestamps is

   use Videolib.Internal.Checked;
   use type Interfaces.Unsigned_128;
   use type Interfaces.Integer_128;

   function GCD (Left, Right : Positive_64) return Positive_64 is
      A : Natural_64 := Natural_64 (Left);
      B : Natural_64 := Natural_64 (Right);
      T : Natural_64;
   begin
      while B /= 0 loop
         T := A mod B;
         A := B;
         B := T;
      end loop;
      return Positive_64 (A);
   end GCD;

   function Make (Numerator, Denominator : Positive_64) return Time_Base is
      G : constant Positive_64 := GCD (Numerator, Denominator);
   begin
      return (Numerator => Numerator / G, Denominator => Denominator / G);
   end Make;

   function Is_Reduced (Base : Time_Base) return Boolean is (GCD (Base.Numerator, Base.Denominator) = 1);

   --  Floor, ceiling or nearest of the signed exact value Value * A / B, for A, B positive below 2**127.
   procedure Scale
     (Value    : Tick;
      A, B     : Unsigned_Wide;
      Result   : out Tick;
      Status   : out Status_Code;
      Rounding : Rounding_Mode)
   is
      Negative  : constant Boolean := Value < 0;
      Magnitude : constant Unsigned_Wide := Unsigned_Wide (abs Wide (Value));
      Q, R      : Unsigned_Wide;
      Fits_Ok   : Boolean := True;
      Signed    : Wide;
   begin
      Multiply_Divide (Magnitude, A, B, Q, R, Fits_Ok);
      if not Fits_Ok or else Q >= 2 ** 64 then
         Result := 0;
         Status := Over_Limit;
         return;
      end if;
      --  Q is floor (|exact|); R its remainder over B. Round the signed value.
      Signed := (if Negative then -Wide (Q) else Wide (Q));
      if R /= 0 then
         case Rounding is
            when Toward_Negative =>
               if Negative then
                  Signed := Signed - 1;
               end if;
            when Toward_Positive =>
               if not Negative then
                  Signed := Signed + 1;
               end if;
            when Nearest_Half_Down =>
               --  Compare 2R with B: above half moves away from the floor of the magnitude.
               if Negative then
                  if 2 * R >= B then
                     Signed := Signed - 1;
                  end if;
               elsif 2 * R > B then
                  Signed := Signed + 1;
               end if;
         end case;
      end if;
      if Signed > Wide (Tick'Last) or else Signed < Wide (Tick'First) then
         Result := 0;
         Status := Over_Limit;
      else
         Result := Tick (Signed);
         Status := Ok;
      end if;
   end Scale;

   procedure Rescale
     (Value    : Tick;
      From     : Time_Base;
      To       : Time_Base;
      Result   : out Tick;
      Status   : out Status_Code;
      Rounding : Rounding_Mode := Toward_Negative)
   is
      G1 : constant Positive_64 := GCD (From.Numerator, To.Numerator);
      G2 : constant Positive_64 := GCD (From.Denominator, To.Denominator);
      --  Value * From.N / From.D seconds = X * To.N / To.D, so X = Value * (From.N * To.D) / (From.D * To.N).
      A : constant Unsigned_Wide :=
        Unsigned_Wide (From.Numerator / G1) * Unsigned_Wide (To.Denominator / G2);
      B : constant Unsigned_Wide :=
        Unsigned_Wide (From.Denominator / G2) * Unsigned_Wide (To.Numerator / G1);
   begin
      if From = To then
         Result := Value;
         Status := Ok;
      else
         Scale (Value, A, B, Result, Status, Rounding);
      end if;
   end Rescale;

   procedure Rescale
     (Value    : Timestamp;
      From     : Time_Base;
      To       : Time_Base;
      Result   : out Timestamp;
      Status   : out Status_Code;
      Rounding : Rounding_Mode := Toward_Negative)
   is
      Ticks : Tick;
   begin
      if not Value.Known then
         Result := Unknown;
         Status := Ok;
         return;
      end if;
      Rescale (Value.Value, From, To, Ticks, Status, Rounding);
      Result := (if Status = Ok then At_Tick (Ticks) else Unknown);
   end Rescale;

   procedure To_Nanoseconds (Value : Tick; Base : Time_Base; Result : out Tick; Status : out Status_Code) is
   begin
      Rescale (Value, Base, Nanoseconds, Result, Status, Toward_Negative);
   end To_Nanoseconds;

   function Compare
     (Left : Tick; Left_Base : Time_Base; Right : Tick; Right_Base : Time_Base) return Integer
   is
      --  Left * LN / LD versus Right * RN / RD: compare Left * LN * RD with Right * RN * LD. Each side is
      --  a product of three factors below 2**63; compare the exact quotients by the 256-bit path.
      Left_Factor  : constant Unsigned_Wide :=
        Unsigned_Wide (Left_Base.Numerator) * Unsigned_Wide (Right_Base.Denominator);
      Right_Factor : constant Unsigned_Wide :=
        Unsigned_Wide (Right_Base.Numerator) * Unsigned_Wide (Left_Base.Denominator);
      Common       : constant Unsigned_Wide :=
        Unsigned_Wide (Left_Base.Denominator) * Unsigned_Wide (Right_Base.Denominator);
      Lq, Lr, Rq, Rr : Unsigned_Wide;
      Fits_Ok      : Boolean := True;
      Left_Negative  : constant Boolean := Left < 0;
      Right_Negative : constant Boolean := Right < 0;
      Magnitude_Order : Integer;
   begin
      if Left_Negative /= Right_Negative then
         return (if Left_Negative then -1 else 1);
      elsif Left = 0 and then Right = 0 then
         return 0;
      end if;
      --  Divide both sides by the common positive denominator product to compare floor and remainder.
      Multiply_Divide (Unsigned_Wide (abs Wide (Left)), Left_Factor, Common, Lq, Lr, Fits_Ok);
      Multiply_Divide (Unsigned_Wide (abs Wide (Right)), Right_Factor, Common, Rq, Rr, Fits_Ok);
      if Lq /= Rq then
         Magnitude_Order := (if Lq < Rq then -1 else 1);
      elsif Lr /= Rr then
         Magnitude_Order := (if Lr < Rr then -1 else 1);
      else
         Magnitude_Order := 0;
      end if;
      return (if Left_Negative then -Magnitude_Order else Magnitude_Order);
   end Compare;

   procedure Frame_Time
     (Index            : Natural_64;
      Rate_Numerator   : Positive_64;
      Rate_Denominator : Positive_64;
      Base             : Time_Base;
      Result           : out Tick;
      Status           : out Status_Code)
   is
      --  Frame Index starts at Index * Rate_D / Rate_N seconds; that many seconds is
      --  Index * Rate_D * Base.D / (Rate_N * Base.N) ticks.
      Frame_Period : constant Time_Base := Make (Rate_Denominator, Rate_Numerator);
   begin
      Rescale (Tick (Index), Frame_Period, Base, Result, Status, Toward_Negative);
   end Frame_Time;

   procedure Add (Left, Right : Tick; Result : out Tick; Status : out Status_Code) is
      Sum : constant Wide := Wide (Left) + Wide (Right);
   begin
      if Sum > Wide (Tick'Last) or else Sum < Wide (Tick'First) then
         Result := 0;
         Status := Over_Limit;
      else
         Result := Tick (Sum);
         Status := Ok;
      end if;
   end Add;

   procedure Subtract (Left, Right : Tick; Result : out Tick; Status : out Status_Code) is
      Difference : constant Wide := Wide (Left) - Wide (Right);
   begin
      if Difference > Wide (Tick'Last) or else Difference < Wide (Tick'First) then
         Result := 0;
         Status := Over_Limit;
      else
         Result := Tick (Difference);
         Status := Ok;
      end if;
   end Subtract;

end Videolib.Timestamps;

package Videolib.Timestamps
  with Preelaborate
is

   --  @summary
   --  Rational time bases, timestamps with an explicit Known flag, and exact checked rescaling.
   --  @description
   --  A time base says how many seconds one tick lasts, as a reduced positive fraction Numerator /
   --  Denominator: 1/90000 for MPEG ticks, 1001/30000 for an NTSC frame. A Timestamp is a signed tick count
   --  that may be unknown; unknown is never represented by zero.
   --
   --  Rescaling multiplies and divides exactly with 128-bit intermediates; it never accumulates rounding
   --  because every conversion starts from the original tick count. A result that does not fit 64 bits is
   --  reported, not wrapped. No floating point is used anywhere in time arithmetic.

   --  Seconds per tick: Numerator / Denominator, both positive and coprime.
   --  @field Numerator The fraction's numerator.
   --  @field Denominator The fraction's denominator.
   type Time_Base is record
      Numerator   : Positive_64 := 1;
      Denominator : Positive_64 := 1;
   end record;

   --  One tick per second.
   Seconds : constant Time_Base := (1, 1);

   --  One tick per millisecond (Matroska's default timestamp scale).
   Milliseconds : constant Time_Base := (1, 1_000);

   --  One tick per microsecond.
   Microseconds : constant Time_Base := (1, 1_000_000);

   --  One tick per nanosecond: the normalised media timeline of videolib.
   Nanoseconds : constant Time_Base := (1, 1_000_000_000);

   --  The 90 kHz clock of MPEG systems.
   MPEG_Clock : constant Time_Base := (1, 90_000);

   --  The 1/100 s unit of GIF delays.
   Centiseconds : constant Time_Base := (1, 100);

   --  A time base from any positive fraction, reduced by the greatest common divisor.
   --  @param Numerator Seconds numerator, positive.
   --  @param Denominator Seconds denominator, positive.
   --  @return The reduced time base.
   function Make (Numerator, Denominator : Positive_64) return Time_Base;

   --  Whether a time base is reduced.
   --  @param Base The time base.
   --  @return True when its terms are coprime.
   function Is_Reduced (Base : Time_Base) return Boolean;

   --  A point in time: a tick count in some time base, possibly unknown.
   --  @field Known False when the value is unknown; Value is then meaningless (zero).
   --  @field Value The tick count when Known.
   type Timestamp is record
      Known : Boolean := False;
      Value : Tick := 0;
   end record;

   --  The unknown timestamp.
   Unknown : constant Timestamp := (Known => False, Value => 0);

   --  A known timestamp.
   --  @param Value The tick count.
   --  @return (True, Value).
   function At_Tick (Value : Tick) return Timestamp is ((Known => True, Value => Value));

   --  How a rescale that is not exact is rounded.
   --  @enum Toward_Negative Floor: the greatest representable tick not after the exact value.
   --  @enum Toward_Positive Ceiling: the least representable tick not before the exact value.
   --  @enum Nearest_Half_Down Nearest, ties toward negative (earlier).
   type Rounding_Mode is (Toward_Negative, Toward_Positive, Nearest_Half_Down);

   --  Convert a tick count between time bases exactly.
   --  @param Value The tick count in From.
   --  @param From Its time base.
   --  @param To The wanted time base.
   --  @param Result The converted count when Status is Ok.
   --  @param Status Ok, or Over_Limit when the result does not fit Tick.
   --  @param Rounding How an inexact result is rounded.
   procedure Rescale
     (Value    : Tick;
      From     : Time_Base;
      To       : Time_Base;
      Result   : out Tick;
      Status   : out Status_Code;
      Rounding : Rounding_Mode := Toward_Negative);

   --  Convert a timestamp between time bases; unknown stays unknown.
   --  @param Value The timestamp in From.
   --  @param From Its time base.
   --  @param To The wanted time base.
   --  @param Result The converted timestamp when Status is Ok.
   --  @param Status Ok, or Over_Limit when a known result does not fit Tick.
   --  @param Rounding How an inexact result is rounded.
   procedure Rescale
     (Value    : Timestamp;
      From     : Time_Base;
      To       : Time_Base;
      Result   : out Timestamp;
      Status   : out Status_Code;
      Rounding : Rounding_Mode := Toward_Negative);

   --  Convert ticks to nanoseconds of the normalised media timeline.
   --  @param Value The tick count in Base.
   --  @param Base Its time base.
   --  @param Result Nanoseconds, floored, when Status is Ok.
   --  @param Status Ok or Over_Limit.
   procedure To_Nanoseconds (Value : Tick; Base : Time_Base; Result : out Tick; Status : out Status_Code);

   --  Compare two tick counts in different time bases exactly.
   --  @param Left The first count.
   --  @param Left_Base Its time base.
   --  @param Right The second count.
   --  @param Right_Base Its time base.
   --  @return -1 when Left is earlier, 0 when equal, 1 when later.
   function Compare
     (Left : Tick; Left_Base : Time_Base; Right : Tick; Right_Base : Time_Base) return Integer;

   --  The tick count of frame number Index at a fixed rate of Rate_Numerator / Rate_Denominator frames per
   --  second, in Base, computed from the index directly (no accumulation).
   --  @param Index The frame number, from 0.
   --  @param Rate_Numerator Frames per second numerator.
   --  @param Rate_Denominator Frames per second denominator.
   --  @param Base The wanted time base.
   --  @param Result The tick count, floored, when Status is Ok.
   --  @param Status Ok or Over_Limit.
   procedure Frame_Time
     (Index            : Natural_64;
      Rate_Numerator   : Positive_64;
      Rate_Denominator : Positive_64;
      Base             : Time_Base;
      Result           : out Tick;
      Status           : out Status_Code);

   --  Add two tick counts with overflow detection.
   --  @param Left The first addend.
   --  @param Right The second addend.
   --  @param Result The sum when Status is Ok.
   --  @param Status Ok or Over_Limit.
   procedure Add (Left, Right : Tick; Result : out Tick; Status : out Status_Code);

   --  Subtract with overflow detection.
   --  @param Left The minuend.
   --  @param Right The subtrahend.
   --  @param Result The difference when Status is Ok.
   --  @param Status Ok or Over_Limit.
   procedure Subtract (Left, Right : Tick; Result : out Tick; Status : out Status_Code);

   --  The greatest common divisor of two positive numbers.
   --  @param Left The first number.
   --  @param Right The second number.
   --  @return Their greatest common divisor.
   function GCD (Left, Right : Positive_64) return Positive_64;

end Videolib.Timestamps;

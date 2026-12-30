
package Videolib.Internal.Network.Values is

   --  @summary
   --  Numbers, times and dates as playlists and manifests write them.


   Second : constant := 1_000_000_000;

   --  Longer times than a year have no use here, and could overflow sums.
   Longest : constant Videolib.Tick := 366 * 86_400 * Second;

   --  Decimal digits only.
   procedure Get_Integer (Text : String; Value : out Videolib.Natural_64; Good : out Boolean);

   --  A decimal number of seconds, with or without a fraction, in nanoseconds.
   procedure Get_Seconds (Text : String; Value : out Videolib.Tick; Good : out Boolean);

   --  "length@offset" or "length".
   procedure Get_Range (Text : String; Count, First : out Videolib.Byte_Count; Has_First, Good : out Boolean);

   --  YYYY-MM-DDThh:mm:ss[.fraction][Z|+hh:mm|+hhmm|+hh] as nanoseconds since 1970; without a zone as UTC.
   procedure Get_Date (Text : String; Value : out Videolib.Tick; Good : out Boolean);

   --  A duration as XML Schema writes it, such as PT1H2M3.5S; years and months, whose length varies, must be zero.
   procedure Get_Duration (Text : String; Value : out Videolib.Tick; Good : out Boolean);

end Videolib.Internal.Network.Values;

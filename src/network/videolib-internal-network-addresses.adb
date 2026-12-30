with Ada.Characters.Handling;
with Ada.Strings.Fixed;

package body Videolib.Internal.Network.Addresses is

   use Ada.Characters.Handling;
   use Ada.Strings.Fixed;

   --  The length of the scheme, 0 without one.
   function Scheme_Length (Address : String) return Natural is
   begin
      for K in Address'Range loop
         if Address (K) = ':' then
            return K - Address'First;
         elsif not (Is_Letter (Address (K))
                    or else (K > Address'First
                             and then (Is_Digit (Address (K)) or else Address (K) in '+' | '-' | '.')))
         then
            return 0;
         end if;
      end loop;
      return 0;
   end Scheme_Length;

   function Scheme (Address : String) return String is
     (To_Lower (Address (Address'First .. Address'First + Scheme_Length (Address) - 1)));

   --  The authority, after "//"; empty without one. First and Last are where it stands, First > Last without one.
   procedure Find_Authority (Address : String; First, Last : out Natural) is
      Start : constant Natural :=
        Address'First + (if Scheme_Length (Address) > 0 then Scheme_Length (Address) + 1 else 0);
   begin
      First := Start;
      Last := Start - 1;
      if Start + 1 > Address'Last or else Address (Start .. Start + 1) /= "//" then
         return;
      end if;
      First := Start + 2;
      Last := Address'Last;
      for K in First .. Address'Last loop
         if Address (K) in '/' | '?' | '#' then
            Last := K - 1;
            return;
         end if;
      end loop;
   end Find_Authority;

   function Host (Address : String) return String is
      First, Last, At_Sign : Natural;
   begin
      Find_Authority (Address, First, Last);
      if First > Last then
         return "";
      end if;
      At_Sign := Index (Address (First .. Last), "@", Ada.Strings.Backward);
      if At_Sign > 0 then
         First := At_Sign + 1;
      end if;
      if First <= Last and then Address (First) = '[' then
         declare
            Close : constant Natural := Index (Address (First .. Last), "]");
         begin
            return (if Close = 0 then "" else To_Lower (Address (First + 1 .. Close - 1)));
         end;
      end if;
      declare
         Colon : constant Natural := Index (Address (First .. Last), ":");
      begin
         return To_Lower (Address (First .. (if Colon = 0 then Last else Colon - 1)));
      end;
   end Host;

   function Port (Address : String; Default : Positive) return Natural is
      First, Last : Natural;
      Colon       : Natural;
   begin
      Find_Authority (Address, First, Last);
      Colon := Index (Address (First .. Last), ":", Ada.Strings.Backward);
      if Colon = 0 or else Index (Address (Colon .. Last), "]") > 0 or else Colon = Last then
         return Default;
      elsif Last - Colon > 5 or else (for some C of Address (Colon + 1 .. Last) => C not in '0' .. '9')
        or else Natural'Value (Address (Colon + 1 .. Last)) > 65_535
      then
         return 0;
      end if;
      return Natural'Value (Address (Colon + 1 .. Last));
   end Port;

   function Has_User (Address : String) return Boolean is
      First, Last : Natural;
   begin
      Find_Authority (Address, First, Last);
      return Index (Address (First .. Last), "@") > 0;
   end Has_User;

   --  A path without its "." and ".." parts (RFC 3986, 5.2.4).
   function Without_Dots (Path : String) return String is
      Result : String (1 .. Path'Length) := [others => ' '];
      Length : Natural := 0;
      Next   : Natural := Path'First;
      Stop   : Natural;
   begin
      while Next <= Path'Last loop
         --  One part with the slash before it.
         Stop := Next;
         while Stop < Path'Last and then Path (Stop + 1) /= '/' loop
            Stop := Stop + 1;
         end loop;
         declare
            Part : constant String := Path (Next .. Stop);
         begin
            if Part = "/." or else Part = "/.." then
               if Part = "/.." then
                  while Length > 0 and then Result (Length) /= '/' loop
                     Length := Length - 1;
                  end loop;
                  Length := Natural'Max (Length, 1) - 1;
               end if;
               if Stop = Path'Last then
                  Length := Length + 1;
                  Result (Length) := '/';
               end if;
            else
               Result (Length + 1 .. Length + Part'Length) := Part;
               Length := Length + Part'Length;
            end if;
         end;
         Next := Stop + 1;
      end loop;
      return Result (1 .. Length);
   end Without_Dots;

   function Resolve (Base : String; Reference : String) return String is
      Hash  : constant Natural := Index (Reference, "#");
      Given : constant String := (if Hash = 0 then Reference else Reference (Reference'First .. Hash - 1));

      First, Last : Natural;

      --  An address whose path begins at Start, with the dots removed from the path.
      function Tidy (Address : String; Start : Positive) return String is
         Query : constant Natural :=
           (if Start > Address'Last then 0 else Index (Address (Start .. Address'Last), "?"));
         Stop  : constant Natural := (if Query = 0 then Address'Last else Query - 1);
      begin
         return Address (Address'First .. Start - 1) & Without_Dots (Address (Start .. Stop))
           & Address (Stop + 1 .. Address'Last);
      end Tidy;

      function Tidy (Address : String) return String is
         First, Last : Natural;
      begin
         Find_Authority (Address, First, Last);
         return (if First > Last then Address else Tidy (Address, Last + 1));
      end Tidy;
   begin
      if Scheme_Length (Given) > 0 then
         return Tidy (Given);
      end if;
      Find_Authority (Base, First, Last);
      if First > Last then
         --  Not an address that anything can be relative to.
         return Given;
      elsif Given'Length >= 2 and then Given (Given'First .. Given'First + 1) = "//" then
         return Tidy (Scheme (Base) & ":" & Given);
      elsif Given'Length > 0 and then Given (Given'First) = '/' then
         return Tidy (Base (Base'First .. Last) & Given);
      end if;
      declare
         Mark  : constant Natural := Index (Base (Last + 1 .. Base'Last), "#");
         Whole : constant String := Base (Base'First .. (if Mark = 0 then Base'Last else Mark - 1));
         Query : constant Natural := Index (Whole (Last + 1 .. Whole'Last), "?");
         Path  : constant Natural := (if Query = 0 then Whole'Last else Query - 1);
         Slash : constant Natural := Index (Whole (Last + 1 .. Path), "/", Ada.Strings.Backward);
      begin
         if Given'Length = 0 then
            return Whole;
         elsif Given (Given'First) = '?' then
            return Whole (Whole'First .. Path) & Given;
         elsif Slash = 0 then
            return Tidy (Whole (Whole'First .. Last) & "/" & Given);
         else
            return Tidy (Whole (Whole'First .. Slash) & Given);
         end if;
      end;
   end Resolve;

end Videolib.Internal.Network.Addresses;

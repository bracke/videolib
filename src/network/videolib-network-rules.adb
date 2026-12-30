with Ada.Characters.Handling;
with Videolib.Internal.Network.Addresses;

package body Videolib.Network.Rules is

   package Addresses renames Videolib.Internal.Network.Addresses;

   --  Whether Host is the one that Pattern names, or below it.
   function Matches (Host, Pattern : String) return Boolean is
      Wanted : constant String := Ada.Characters.Handling.To_Lower (Pattern);
   begin
      if Wanted'Length > 2 and then Wanted (Wanted'First .. Wanted'First + 1) = "*." then
         declare
            Tail : constant String := Wanted (Wanted'First + 1 .. Wanted'Last);
         begin
            return Host'Length > Tail'Length and then Host (Host'Last - Tail'Length + 1 .. Host'Last) = Tail;
         end;
      end if;
      return Host = Wanted;
   end Matches;

   function Allowed (Set : Rule_Set; Address, Origin : String; From : String := "") return Boolean is
      Scheme : constant String := Addresses.Scheme (Address);
      Host   : constant String := Addresses.Host (Address);
      Listed : constant Boolean := (for some H of Set.Hosts => Matches (Host, H));
   begin
      if Host = "" or else Addresses.Has_User (Address) then
         return False;
      elsif not (Scheme = "https" or else Scheme = "rtsp" or else (Scheme = "http" and then Set.Allow_HTTP)) then
         return False;
      elsif Scheme /= "https" and then Addresses.Scheme (From) = "https" and then not Set.Allow_Downgrade then
         return False;
      elsif not Set.Hosts.Is_Empty then
         return Listed;
      else
         return Set.Allow_Other_Hosts or else Host = Addresses.Host (Origin);
      end if;
   end Allowed;

end Videolib.Network.Rules;

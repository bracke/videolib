package Videolib.Internal.Network.Addresses is

   --  @summary
   --  References in playlists and manifests, resolved to addresses.
   --  @description
   --  The rules of RFC 3986 section 5, as text; whether an address is well formed is checked where it is used.


   --  The scheme of an address, such as "https".
   --  @param Address The address.
   --  @return The scheme in lower case; empty for a relative reference.
   function Scheme (Address : String) return String;

   --  The host of an address.
   --  @param Address The address.
   --  @return The host in lower case, without user, port or the brackets of an IPv6 address; empty when it has none.
   function Host (Address : String) return String;

   --  The port of an address.
   --  @param Address The address.
   --  @param Default The port of its scheme.
   --  @return The port that it names, or Default; 0 when what it names is none.
   function Port (Address : String; Default : Positive) return Natural;

   --  Whether an address contains a user name or password.
   --  @param Address The address.
   --  @return True when its authority has a user part.
   function Has_User (Address : String) return Boolean;

   --  The address that a reference means.
   --  @param Base The absolute address of the document with the reference.
   --  @param Reference The reference, absolute or relative.
   --  @return The address, without a fragment.
   function Resolve (Base : String; Reference : String) return String;

end Videolib.Internal.Network.Addresses;

with Interfaces.C;

package body Videolib.Internal.Vulkan.Host is

   use type System.Address;

   function LoadLibraryExA
     (Name : System.Address; File : System.Address; Flags : Interfaces.C.unsigned) return System.Address
     with Import, Convention => Stdcall, External_Name => "LoadLibraryExA";
   function GetProcAddress (Handle : System.Address; Name : System.Address) return System.Address
     with Import, Convention => Stdcall, External_Name => "GetProcAddress";

   --  LOAD_LIBRARY_SEARCH_SYSTEM32: never a file of this name beside the program or in the current folder.
   System_Folder : constant := 16#800#;

   protected Library is
      procedure Get (Place : out System.Address);
   private
      Tried : Boolean := False;
      Found : System.Address := System.Null_Address;
   end Library;

   protected body Library is
      procedure Get (Place : out System.Address) is
         Text   : aliased constant String := "vulkan-1.dll" & Character'Val (0);
         Symbol : aliased constant String := "vkGetInstanceProcAddr" & Character'Val (0);
         Handle : System.Address;
      begin
         if not Tried then
            Tried := True;
            Handle := LoadLibraryExA (Text'Address, System.Null_Address, System_Folder);
            if Handle /= System.Null_Address then
               Found := GetProcAddress (Handle, Symbol'Address);
            end if;
         end if;
         Place := Found;
      end Get;
   end Library;

   function Entry_Point return System.Address is
      Place : System.Address;
   begin
      Library.Get (Place);
      return Place;
   end Entry_Point;

   function Has_Handles return Boolean is (True);

end Videolib.Internal.Vulkan.Host;

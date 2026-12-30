with Interfaces.C;

--  For Linux, macOS and the BSDs.
package body Videolib.Internal.Vulkan.Host is

   use type System.Address;

   function dlopen (Name : System.Address; Flags : Interfaces.C.int) return System.Address
     with Import, Convention => C, External_Name => "dlopen";
   function dlsym (Handle : System.Address; Name : System.Address) return System.Address
     with Import, Convention => C, External_Name => "dlsym";

   --  RTLD_NOW, which has this value on all of these systems.
   Now : constant := 2;

   protected Library is
      procedure Get (Place : out System.Address);
   private
      Tried : Boolean := False;
      Found : System.Address := System.Null_Address;
   end Library;

   protected body Library is
      procedure Get (Place : out System.Address) is
         procedure Try (Name : String) is
            Text   : aliased constant String := Name & Character'Val (0);
            Symbol : aliased constant String := "vkGetInstanceProcAddr" & Character'Val (0);
            Handle : System.Address;
         begin
            if Found = System.Null_Address then
               Handle := dlopen (Text'Address, Now);
               if Handle /= System.Null_Address then
                  Found := dlsym (Handle, Symbol'Address);
               end if;
            end if;
         end Try;
      begin
         if not Tried then
            Tried := True;
            Try ("libvulkan.so.1");
            Try ("libvulkan.so");
            Try ("libvulkan.1.dylib");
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

   function Has_Handles return Boolean is (False);

end Videolib.Internal.Vulkan.Host;

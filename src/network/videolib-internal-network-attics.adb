with Ada.Containers.Doubly_Linked_Lists;

package body Videolib.Internal.Network.Attics is

   package Engine_Lists is new Ada.Containers.Doubly_Linked_Lists (Engine_Access);

   protected Attic is
      procedure Add (Item : Engine_Access);
      --  One that has ended; null when there is none.
      procedure Take_Ended (Item : out Engine_Access);
   private
      Left : Engine_Lists.List;
   end Attic;

   protected body Attic is

      procedure Add (Item : Engine_Access) is
      begin
         Left.Append (Item);
      end Add;

      procedure Take_Ended (Item : out Engine_Access) is
         Place : Engine_Lists.Cursor := Left.First;
      begin
         Item := null;
         while Engine_Lists.Has_Element (Place) loop
            if Has_Ended (Engine_Lists.Element (Place)) then
               Item := Engine_Lists.Element (Place);
               Left.Delete (Place);
               return;
            end if;
            Engine_Lists.Next (Place);
         end loop;
      end Take_Ended;

   end Attic;

   procedure Put (Item : Engine_Access) is
   begin
      Attic.Add (Item);
   end Put;

   procedure Clear is
      Old : Engine_Access;
   begin
      loop
         Attic.Take_Ended (Old);
         exit when Old = null;
         Free (Old);
      end loop;
   end Clear;

end Videolib.Internal.Network.Attics;

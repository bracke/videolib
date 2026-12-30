--  @summary
--  Where engines wait whose task can't be interrupted yet.
--  @description
--  A task that waits for a silent server ends only when a limit is over. Whoever closes a stream need not wait for
--  that: the engine is put here, and freed after its task has ended.
generic
   type Engine (<>) is limited private;
   type Engine_Access is access Engine;
   with function Has_Ended (Item : Engine_Access) return Boolean;
   with procedure Free (Item : in out Engine_Access);
package Videolib.Internal.Network.Attics is

   procedure Put (Item : Engine_Access);

   --  Free those that have ended.
   procedure Clear;

end Videolib.Internal.Network.Attics;

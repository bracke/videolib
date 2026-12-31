--  How much of the machine other programs use, for measurements that must not be disturbed. Linux only: elsewhere
--  nothing is known.
package Videolib_Machine_Load is

   --  What the processors have done up to a moment.
   type Snapshot is private;

   --  Whether a snapshot could be taken.
   function Is_Known (Item : Snapshot) return Boolean;

   --  Read a snapshot from the first line of /proc/stat and the line of /proc/self/stat; not known when either is not
   --  what it should be.
   function Parse (Machine, Program : String) return Snapshot;

   --  The snapshot of this moment.
   function Now return Snapshot;

   --  The processors that other programs kept busy between two snapshots, on average: 1.5 for one and a half. 0.0 when
   --  a snapshot is not known or no time has passed.
   function Used_By_Others (From, To : Snapshot; Processors : Positive) return Long_Float;

private

   --  In ticks of the kernel, over all processors: busy ones, all, and those that this program used.
   type Snapshot is record
      Known : Boolean := False;
      Busy  : Long_Long_Integer := 0;
      Total : Long_Long_Integer := 0;
      Own   : Long_Long_Integer := 0;
   end record;

   function Is_Known (Item : Snapshot) return Boolean is (Item.Known);

end Videolib_Machine_Load;

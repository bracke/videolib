with Ada.Containers.Vectors;
with Videolib.Internal.Memory_Budget;

--  @summary
--  A bounded index of sync points: presentation times and container positions, charged per entry.
--  @description
--  Containers record the random-access points they have validated (a key frame whose position was checked
--  against the file) in an index of this kind and look targets up in it. Append is refused beyond
--  Max_Entries (Over_Limit) or when the memory account refuses the entry's charge; nothing is recorded then.
--  Entries are kept in insertion order; while their times never decrease the index is Ordered and Locate
--  uses binary search, otherwise it scans. Ties keep the first entry for At_Or_After and the last for
--  At_Or_Before, so equal times resolve to a stable, deterministic entry.
generic
   --  What locates a sync point in the container (an offset, a cursor, a frame number).
   type Position is private;
package Videolib.Internal.Indexes is

   --  One sync point.
   --  @field Time Its presentation time in the index's time base.
   --  @field Where Where it is.
   type Sync_Point is record
      Time  : Tick := 0;
      Where : Position;
   end record;

   package Point_Vectors is new Ada.Containers.Vectors (Positive, Sync_Point);

   --  Which side of a target to look up.
   --  @enum At_Or_Before The last sync point at or before the target.
   --  @enum At_Or_After The first sync point at or after the target.
   type Side is (At_Or_Before, At_Or_After);

   --  An index.
   --  @field Points The sync points in insertion order.
   --  @field Ordered Whether their times never decrease.
   --  @field Charged The bytes charged to Account.
   --  @field Account The account charged.
   --  @field Entry_Cost The bytes charged per entry.
   --  @field Max_Entries The most entries recorded.
   type Index is record
      Points      : Point_Vectors.Vector;
      Ordered     : Boolean := True;
      Charged     : Byte_Count := 0;
      Account     : Memory_Budget.Account;
      Entry_Cost  : Byte_Count := 48;
      Max_Entries : Natural_64 := 0;
   end record;

   --  Prepare an empty index.
   --  @param Item The index; any previous charge is released.
   --  @param Account The account to charge.
   --  @param Max_Entries The most entries (Max_Index_Entries).
   --  @param Entry_Cost Bytes charged per entry.
   procedure Start
     (Item        : in out Index;
      Account     : Memory_Budget.Account;
      Max_Entries : Natural_64;
      Entry_Cost  : Byte_Count := 48);

   --  Record a sync point.
   --  @param Item The index.
   --  @param Time Its time.
   --  @param Where Its position.
   --  @param Status Ok; Over_Limit when Max_Entries is reached or the account refuses (nothing recorded).
   procedure Append (Item : in out Index; Time : Tick; Where : Position; Status : out Status_Code);

   --  The number of entries.
   --  @param Item The index.
   --  @return The count.
   function Length (Item : Index) return Natural is (Natural (Item.Points.Length));

   --  Whether the index holds nothing.
   --  @param Item The index.
   --  @return True when empty.
   function Is_Empty (Item : Index) return Boolean is (Item.Points.Is_Empty);

   --  The latest time recorded.
   --  @param Item The index; not empty.
   --  @return The last entry's time.
   function Last_Time (Item : Index) return Tick is (Item.Points.Last_Element.Time)
     with Pre => not Is_Empty (Item);

   --  Look a target up.
   --  @param Item The index.
   --  @param Target The time.
   --  @param Choice The side.
   --  @return The entry's number, or 0 when there is none on that side.
   function Locate (Item : Index; Target : Tick; Choice : Side) return Natural;

   --  An entry.
   --  @param Item The index.
   --  @param Number The entry's number, from 1.
   --  @return The entry.
   function Point (Item : Index; Number : Positive) return Sync_Point is (Item.Points (Number))
     with Pre => Number <= Length (Item);

   --  Release the charge and forget every entry.
   --  @param Item The index.
   procedure Clear (Item : in out Index);

end Videolib.Internal.Indexes;

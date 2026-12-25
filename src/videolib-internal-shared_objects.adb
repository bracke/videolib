with Ada.Unchecked_Deallocation;
with System.Atomic_Operations.Integer_Arithmetic;

package body Videolib.Internal.Shared_Objects is

   package Atomics is new System.Atomic_Operations.Integer_Arithmetic (Counter);

   procedure Free is new Ada.Unchecked_Deallocation (Holder, Holder_Access);

   function Create return Handle is
   begin
      return (Ada.Finalization.Controlled with Ref => new Holder);
   end Create;

   function Is_Null (Item : Handle) return Boolean is (Item.Ref = null);

   function Get (Item : Handle) return not null access Element is (Item.Ref.Value'Access);

   function Use_Count (Item : Handle) return Natural is
     (if Item.Ref = null then 0 else Natural (Item.Ref.References));

   function Same (Left, Right : Handle) return Boolean is (Left.Ref = Right.Ref);

   procedure Clear (Item : in out Handle) is
      Ref : Holder_Access := Item.Ref;
   begin
      Item.Ref := null;
      if Ref /= null and then Atomics.Atomic_Fetch_And_Subtract (Ref.References, 1) = 1 then
         Free (Ref);
      end if;
   end Clear;

   overriding procedure Adjust (Item : in out Handle) is
   begin
      if Item.Ref /= null then
         Atomics.Atomic_Add (Item.Ref.References, 1);
      end if;
   end Adjust;

   overriding procedure Finalize (Item : in out Handle) is
   begin
      Clear (Item);
   end Finalize;

end Videolib.Internal.Shared_Objects;

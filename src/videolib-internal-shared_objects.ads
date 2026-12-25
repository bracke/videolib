private with Ada.Finalization;

--  @summary
--  Thread-safe reference-counted ownership of one heap object.
--  @description
--  A Handle shares one Element. Copying a handle retains the element, finalising (or clearing) a handle
--  releases it, and the last release finalises and frees the element. The count is updated with Ada 2022
--  atomic operations, so handles to the same element may be copied and released on different tasks; the
--  element itself is not protected and is shared read-only once published.
generic
   type Element is limited private;
package Videolib.Internal.Shared_Objects is

   --  A shared reference to an Element, or null.
   type Handle is tagged private;

   --  A new element with its default value, held by one handle.
   --  @return The handle.
   function Create return Handle;

   --  Whether the handle holds nothing.
   --  @param Item The handle.
   --  @return True when null.
   function Is_Null (Item : Handle) return Boolean;

   --  The shared element.
   --  @param Item The handle; not null.
   --  @return Access to the element.
   function Get (Item : Handle) return not null access Element
     with Pre => not Is_Null (Item);

   --  The number of handles sharing the element.
   --  @param Item The handle.
   --  @return 0 for null.
   function Use_Count (Item : Handle) return Natural;

   --  Release the element and make the handle null.
   --  @param Item The handle.
   procedure Clear (Item : in out Handle);

   --  Whether two handles share one element (or are both null).
   --  @param Left The first handle.
   --  @param Right The second handle.
   --  @return True when they designate the same element.
   function Same (Left, Right : Handle) return Boolean;

private
   type Counter is range 0 .. 2 ** 31 - 1 with Atomic;

   type Holder is limited record
      References : aliased Counter := 1;
      Value      : aliased Element;
   end record;

   type Holder_Access is access Holder;

   type Handle is new Ada.Finalization.Controlled with record
      Ref : Holder_Access := null;
   end record;

   overriding procedure Adjust (Item : in out Handle);
   overriding procedure Finalize (Item : in out Handle);
end Videolib.Internal.Shared_Objects;

package body Videolib.Internal.Card_Painters is

   use type Interfaces.Integer_64;

   type State is null record;

   procedure Open
     (Item    : in out Painter;
      Account : Memory_Budget.Account;
      Status  : out Status_Code;
      Reason  : out Ada.Strings.Unbounded.Unbounded_String)
   is
      pragma Unreferenced (Account);
   begin
      Item.Inner := null;
      Status := Unsupported_Feature;
      Reason := Ada.Strings.Unbounded.To_Unbounded_String ("videolib was built without support for graphics cards");
   end Open;

   procedure Close (Item : in out Painter) is null;

   function Is_Open (Item : Painter) return Boolean is (Item.Inner /= null);

   function Card_Name (Item : Painter) return String is ("");

   function Paints (Format : Videolib.Pixel_Formats.Pixel_Format) return Boolean is (False);

   procedure Paint
     (Item   : in out Painter;
      Frame  : Videolib.Frames.Frame;
      Plan   : Render_Plans.Plan;
      Chroma : Videolib.Rendering.Chroma_Filter;
      Orient : Boolean;
      Width  : Positive;
      Height : Positive;
      Pixels : out System.Address;
      Status : out Status_Code) is
      pragma Unreferenced (Plan, Chroma, Orient, Width, Height);
   begin
      Pixels := System.Null_Address;
      Status := Unsupported_Feature;
   end Paint;

   type Picture_State is null record;

   overriding procedure Adjust (Item : in out Picture) is null;
   overriding procedure Finalize (Item : in out Picture) is null;

   function Is_Null (Item : Picture) return Boolean is (Item.Inner = null);
   function Facts_Of (Item : Picture) return Facts is (others => <>);

   procedure Promise (Item : Picture; Value : Interfaces.Unsigned_64; Taken : out Boolean) is
   begin
      Taken := False;
   end Promise;

   procedure Export
     (Item : Picture; Part : Shared_Part; Handle : out Interfaces.Integer_64; Good : out Boolean) is
   begin
      Handle := -1;
      Good := False;
   end Export;

   procedure Paint_Image
     (Item   : in out Painter;
      Frame  : Videolib.Frames.Frame;
      Plan   : Render_Plans.Plan;
      Chroma : Videolib.Rendering.Chroma_Filter;
      Orient : Boolean;
      Width  : Positive;
      Height : Positive;
      Image  : out Picture;
      Status : out Status_Code) is
   begin
      Image := (Ada.Finalization.Controlled with Inner => null);
      Status := Unsupported_Feature;
   end Paint_Image;

end Videolib.Internal.Card_Painters;

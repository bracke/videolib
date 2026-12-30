with Ada.Strings.Unbounded;
with Interfaces;
with System;
with Videolib.Internal.Buffers;
with Videolib.Internal.Memory_Budget;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Devices;
with Videolib.Internal.Vulkan.Kept_Pictures;
with Videolib.Internal.Vulkan.Stores;

--  A video decoded on the graphics card, whatever its codec: the pictures and the bitstream on the card, the order of
--  the work, and the way of the pictures back to memory. What a codec says about a video, its parameters and its
--  pictures it hands over as the structures of the interface, by address.
package Videolib.Internal.Vulkan.Sessions is

   use Interfaces;
   use Ada.Strings.Unbounded;

   --  The pictures a session has; the decoder says which of them each picture goes to.
   Max_Pictures : constant := 17;
   subtype Picture_Id is Natural range 0 .. Max_Pictures - 1;

   type Session is limited private;

   subtype Verdict is Devices.Verdict;
   function Fine return Verdict renames Devices.Fine;
   function Refused return Verdict renames Devices.Refused;
   function No_Room return Verdict renames Devices.No_Room;
   function Damaged return Verdict renames Devices.Damaged;

   --  What a video asks for. Depth is 8, 10 or 12, of luma and chroma alike, and chroma is halved in both directions.
   type Request is record
      Codec      : Devices.Card_Codec := Devices.H264;
      Depth      : Positive := 8;
      Width      : Positive := 16;       --  coded, in samples
      Height     : Positive := 16;
      Pictures   : Positive := 1;        --  how many of the Picture_Id are used
      References : Natural := 0;         --  the most that are kept for later pictures
      At_Once    : Natural := 0;         --  the most a picture refers to; 0 is all of them
      Fewer      : Boolean := False;     --  whether a card with fewer slots than that will do
      Fields     : Boolean := False;     --  whether each may count as two, one for each field
      --  Addresses of the codec's profile structure, which has to stay as long as the session is open, and of its
      --  capability structure, which is filled in.
      Profile      : System.Address := System.Null_Address;
      Capabilities : System.Address := System.Null_Address;
   end record;

   --  Open a session. Reason tells why it did not work.
   procedure Open
     (Item    : in out Session;
      Asked   : Request;
      Account : Memory_Budget.Account;
      Result  : out Verdict;
      Reason  : out Unbounded_String);

   procedure Close (Item : in out Session);
   function Is_Open (Item : Session) return Boolean;

   --  How many slots the decoder of the card has for this video.
   function Slot_Count (Item : Session) return Natural;

   --  The names of the card and its driver.
   function Card_Name (Item : Session) return String;

   --  Whether the device was lost, by this or another session.
   function Is_Lost (Item : Session) return Boolean;

   --  Make the parameter sets known that the structure at Detail holds, in place of those before.
   procedure Set_Parameters (Item : in out Session; Detail : System.Address; Result : out Verdict);

   --  Begin the bitstream of a picture, and add a part of it, with a start code before it where the codec has them.
   --  Place is where the start code or else the part went.
   procedure Begin_Data (Item : in out Session; Result : out Verdict);
   procedure Add_Data
     (Item       : in out Session;
      Data       : Byte_Array;
      Place      : out Unsigned_32;
      Result     : out Verdict;
      Start_Code : Boolean := True);

   --  A picture that a slot of the decoder holds, and the codec's structure about it. Width and Height are its own
   --  size, no more than that of the session, which 0 stands for.
   type Reference is record
      Picture : Picture_Id := 0;
      Slot    : Natural := 0;
      Detail  : System.Address := System.Null_Address;
      Width   : Natural := 0;
      Height  : Natural := 0;
   end record;
   type Reference_List is array (Positive range <>) of Reference;

   --  Decode the data added into Target, which becomes what its slot holds. Again is set for the second field of a
   --  frame. Detail is the codec's structure about the picture.
   procedure Decode
     (Item       : in out Session;
      Target     : Reference;
      Again      : Boolean;
      References : Reference_List;
      Detail     : System.Address;
      Result     : out Verdict);

   --  Start the way back of a complete picture to memory.
   procedure Send_Back (Item : in out Session; Picture : Picture_Id; Result : out Verdict);

   --  Wait for a picture and give the address of its samples: all of luma, then Cb and Cr side by side, without gaps
   --  between rows. Samples deeper than 8 bits take the upper bits of 16. The samples stay until the next Decode into
   --  the picture.
   procedure Fetch (Item : in out Session; Picture : Picture_Id; Samples : out System.Address; Result : out Verdict);

   --  Let the fetched samples of a picture stay on the card as the source of a frame, which lives on when the session
   --  is closed; the next picture decoded there goes elsewhere. Kept is null when there is no memory for that, and
   --  the samples have to be copied.
   procedure Keep
     (Item    : in out Session;
      Picture : Picture_Id;
      Shape   : Kept_Pictures.Geometry;
      Kept    : out Buffers.Late_Access);

private

   --  Steps of work that may be under way at the same time.
   Ring_Size : constant := 8;
   subtype Ring_Index is Natural range 0 .. Ring_Size - 1;

   type Image is record
      Object : API.Handle := 0;
      Memory : API.Handle := 0;
      View   : API.Handle := 0;
      Bytes  : Byte_Count := 0;
   end record;

   type Step is record
      Commands : System.Address := System.Null_Address;   --  for the decode queue
      Copies   : System.Address := System.Null_Address;   --  for the compute queue
      Data     : Stores.Buffer;
      --  The value of the timeline after which the commands and the data are free again.
      Decoded  : Unsigned_64 := 0;
      Copied   : Unsigned_64 := 0;
   end record;
   type Step_Ring is array (Ring_Index) of Step;

   type Picture_State is record
      Kept    : Image;             --  as references need it
      Shown   : Image;             --  apart from it where the card wants that
      Back    : Stores.Buffer;
      Sent    : Boolean := False;
      Ready   : Unsigned_64 := 0;  --  the value of the timeline at which Back is filled
      Fields  : Natural range 0 .. 2 := 0;
   end record;
   type Picture_States is array (Picture_Id) of Picture_State;

   type Handle_List is array (Natural range 0 .. 31) of API.Handle;

   type Session is limited record
      Device     : Devices.Device_Access := null;
      Account    : Memory_Budget.Account;
      Asked      : Request;
      Slots      : Natural := 0;
      Format     : Unsigned_32 := 0;
      --  One image is both a reference and the output; references may be images of their own.
      Together   : Boolean := False;
      Apart      : Boolean := False;
      --  The image of all references where they may not be apart.
      Layers     : Image;
      Alignment  : Unsigned_64 := 1;
      Video      : API.Handle := 0;
      Memories   : Handle_List := [others => 0];
      Memory_Count : Natural range 0 .. 32 := 0;
      Memory_Bytes : Byte_Count := 0;
      Parameters : API.Handle := 0;
      Order      : API.Handle := 0;
      Submitted  : Unsigned_64 := 0;
      Decode_Pool  : API.Handle := 0;
      Compute_Pool : API.Handle := 0;
      Questions  : API.Handle := 0;
      Fresh      : Boolean := True;    --  the session still has to be reset
      Ring       : Step_Ring;
      Current    : Ring_Index := 0;
      Used       : Unsigned_64 := 0;   --  bytes of data in the current step
      Pictures   : Picture_States;
      Spares     : Kept_Pictures.Pool_Access := null;
      Side_Profile : aliased API.Video_Decode_Usage_Info;
      Profile    : aliased API.Video_Profile_Info;
      Profiles   : aliased API.Video_Profile_List_Info;
      Families   : aliased API.Unsigned_32_2 := [others => 0];
   end record;

end Videolib.Internal.Vulkan.Sessions;

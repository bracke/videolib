with Ada.Strings.Unbounded;
with Interfaces;
with System;
with Videolib.Internal.Vulkan.API;
with Videolib.Internal.Vulkan.Calls;

--  The graphics card that decodes: found, opened and shared by all decoders of the program.
package Videolib.Internal.Vulkan.Devices is

   use Interfaces;

   --  Codecs a card may decode.
   type Card_Codec is (H264, VP9);
   type Codec_Flags is array (Card_Codec) of Boolean;

   --  Hands out the right to use the queues of a device, which one task at a time may do.
   protected type Turn is
      entry Take;
      procedure Give;
   private
      Taken : Boolean := False;
   end Turn;

   type Device is limited record
      Instance   : System.Address := System.Null_Address;
      Physical   : System.Address := System.Null_Address;
      Logical    : System.Address := System.Null_Address;
      Messenger  : API.Handle := 0;
      I          : Calls.Instance_Calls;
      D          : Calls.Device_Calls;
      --  The queue that decodes and the one that copies and computes.
      Decode_Family  : Unsigned_32 := 0;
      Compute_Family : Unsigned_32 := 0;
      Decode_Queue   : System.Address := System.Null_Address;
      Compute_Queue  : System.Address := System.Null_Address;
      Queues         : Turn;
      Memory     : API.Physical_Device_Memory_Properties;
      Limits     : API.Physical_Device_Limits;
      Codecs     : Codec_Flags := [others => False];
      --  Whether the decode queue answers whether a picture was decoded.
      Answers    : Boolean := False;
      --  Whether it runs the programs of Shaders, which need whole numbers of 64 bits.
      Paints     : Boolean := False;
      --  Whether images and semaphores can be handed to other devices, and how: a bit of the interface.
      Shares     : Boolean := False;
      Handles    : Unsigned_32 := 0;
      --  What tells the card and its driver from others.
      Device_UUID : API.Unsigned_8_16 := [others => 0];
      Driver_UUID : API.Unsigned_8_16 := [others => 0];
      Name       : Ada.Strings.Unbounded.Unbounded_String;
      Driver     : Ada.Strings.Unbounded.Unbounded_String;
      --  Set when a call said that the device is lost: no new decoder gets it.
      Lost       : Boolean := False with Atomic;
      Users      : Natural := 0;
   end record;
   type Device_Access is access all Device;

   --  Why something did not work: Refused by the card or the driver, or by the session's limit on memory, or since the
   --  device is Lost. A Damaged picture is one that the card says it could not decode, and In_Use says that every image
   --  is still being drawn.
   type Verdict is (Fine, Refused, No_Room, Damaged, In_Use, Lost);

   --  The device all decoders share, opened when there is none or when the one before was lost; null, with the
   --  Reason, when this computer has no driver or no card that decodes video or, where For_Video is False, none that
   --  paints. Of several cards the best one that decodes video is taken, whatever For_Video says.
   procedure Acquire
     (Item : out Device_Access; Reason : out Ada.Strings.Unbounded.Unbounded_String; For_Video : Boolean := True);

   --  Have a device that somebody else has too.
   procedure Share (Item : not null Device_Access);

   --  For tests: a device of its own of the same card, as another part of the program would open it. Release closes it.
   procedure Acquire_Apart (Item : out Device_Access; Reason : out Ada.Strings.Unbounded.Unbounded_String);

   --  Give the device back; the last user closes it. Item becomes null.
   procedure Release (Item : in out Device_Access);

   --  Whether Code means success. A lost device is noted.
   procedure Judge (Item : in out Device; Code : API.Result_Code; Good : out Boolean);

   --  The memory type among those Allowed (a bit for each) that has all Wanted properties and, where there is a
   --  choice, the Liked ones.
   procedure Find_Memory
     (Item : Device; Allowed, Wanted, Liked : Unsigned_32; Index : out Unsigned_32; Found : out Boolean);

   --  Submit a command buffer to a queue of the device: it runs when the timeline semaphore Order has reached After,
   --  and then sets it to Reaches, and another timeline, Also, to Also_Reaches.
   procedure Submit
     (Item    : in out Device;
      Queue   : System.Address;
      Buffer  : System.Address;
      Order   : API.Handle;
      After   : Unsigned_64;
      Reaches : Unsigned_64;
      Good    : out Boolean;
      Also    : API.Handle := 0;
      Also_Reaches : Unsigned_64 := 0);

   --  For tests: ask for the validation layer when the next device is opened, and what it has said since. Layered is
   --  False when the layer is not installed.
   Validate : Boolean := False;
   function Layered return Boolean;
   function Complaints return Natural;
   function First_Complaint return String;

   --  For tests: behave as a computer without a Vulkan library.
   No_Library : Boolean := False;

   --  For tests: take only drivers that compute on the processor, which are never taken otherwise.
   Processor_Only : Boolean := False;

end Videolib.Internal.Vulkan.Devices;

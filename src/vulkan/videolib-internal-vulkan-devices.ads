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

   --  What a card is wanted for.
   type Purpose is (Decoding, Painting, Encoding);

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
      --  The queue that decodes, the one that encodes and the one that copies and computes.
      Decode_Family  : Unsigned_32 := 0;
      Encode_Family  : Unsigned_32 := 0;
      Compute_Family : Unsigned_32 := 0;
      Decode_Queue   : System.Address := System.Null_Address;
      Encode_Queue   : System.Address := System.Null_Address;
      Compute_Queue  : System.Address := System.Null_Address;
      Queues         : Turn;
      Memory     : API.Physical_Device_Memory_Properties;
      Limits     : API.Physical_Device_Limits;
      Codecs     : Codec_Flags := [others => False];
      --  Whether it encodes H.264.
      Encodes    : Boolean := False;
      --  Whether the queues that decode and encode answer whether a picture was.
      Answers        : Boolean := False;
      Encode_Answers : Boolean := False;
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
   --  Reason, when this computer has no driver or no card for the purpose. Of several cards the best one that decodes
   --  video is taken, whatever the purpose.
   procedure Acquire
     (Item : out Device_Access; Reason : out Ada.Strings.Unbounded.Unbounded_String; Wanted : Purpose := Decoding);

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

   --  Wait until a timeline semaphore has reached Value, for a user that wants to free what the card may still work on.
   --  A lost device is waited for too, but not for long: it may be another user who found that it hangs.
   procedure Settle (Item : in out Device; Line : API.Handle; Value : Unsigned_64);

   --  Submit a command buffer to a queue of the device: it runs when the timeline semaphore Order has reached After,
   --  and another one, Besides, Besides_After, and then sets Order to Reaches, and another timeline, Also, to
   --  Also_Reaches. A lost device gets no more work.
   procedure Submit
     (Item    : in out Device;
      Queue   : System.Address;
      Buffer  : System.Address;
      Order   : API.Handle;
      After   : Unsigned_64;
      Reaches : Unsigned_64;
      Good    : out Boolean;
      Also    : API.Handle := 0;
      Also_Reaches  : Unsigned_64 := 0;
      Besides       : API.Handle := 0;
      Besides_After : Unsigned_64 := 0);

   --  A level of H.264, ten times its number and 9 for 1b, as the interface numbers it.
   function Level_Code (Level : Natural) return Unsigned_32 is
     (case Level is
         when 9 | 10 => 0, when 11 => 1, when 12 => 2, when 13 => 3,
         when 20 => 4, when 21 => 5, when 22 => 6,
         when 30 => 7, when 31 => 8, when 32 => 9,
         when 40 => 10, when 41 => 11, when 42 => 12,
         when 50 => 13, when 51 => 14, when 52 => 15,
         when 60 => 16, when 61 => 17, when 62 => 18,
         when others => 19);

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

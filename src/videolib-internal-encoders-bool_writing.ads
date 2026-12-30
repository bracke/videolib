private with Ada.Finalization;
with Interfaces;
with Videolib.Internal.Byte_Lists;

--  @summary
--  The boolean entropy coder of VP8 and VP9 (RFC 6386 section 7), and what a bit costs.
package Videolib.Internal.Encoders.Bool_Writing is

   --  The probability of a zero in 256ths.
   subtype Probability is Natural range 1 .. 255;
   subtype Bin is Natural range 0 .. 1;

   type Bool_Encoder is limited private;

   --  Begin, forgetting what was written before.
   procedure Start (E : in out Bool_Encoder);

   procedure Put (E : in out Bool_Encoder; Value : Bin; Zero : Probability);
   procedure Put_Flag (E : in out Bool_Encoder; Value : Boolean);
   procedure Put_Literal (E : in out Bool_Encoder; Value : Natural; Bits : Natural);

   --  A flag, and if it is set the magnitude and the sign.
   procedure Put_Signed (E : in out Bool_Encoder; Value : Integer; Bits : Natural);

   --  Complete the last bytes. Nothing but a zero bit may follow in the decoder's view.
   procedure Finish (E : in out Bool_Encoder);

   --  The bytes so far, all of them after Finish.
   function Length (E : Bool_Encoder) return Natural;
   procedure Append (E : Bool_Encoder; To : in out Byte_Lists.Byte_List);

   ---------------------------------------------------------------------------------------------------------------
   --  Costs in 256ths of a bit.

   One_Bit : constant := 256;

   type Cost_Table is array (Probability) of Natural range 0 .. 2_048;
   Zero_Costs : constant Cost_Table;

   function Cost (Value : Bin; Zero : Probability) return Natural
     with Inline;

   --  How often a branch went either way.
   type Branch is array (Bin) of Natural;

   --  The probability that suits the counts.
   function Best_Probability (B : Branch) return Probability;

   --  What the bits counted cost with a probability.
   function Cost_Of (B : Branch; Zero : Probability) return Interfaces.Integer_64;

private

   use Interfaces;

   type Bytes_Access is access Byte_Array;

   --  Low holds the bits of the code that are not in Held yet: 8 before and Extra behind the point.
   type Bool_Encoder is new Ada.Finalization.Limited_Controlled with record
      Held  : Bytes_Access;
      Fill  : Byte_Offset := 0;
      Low   : Unsigned_64 := 0;
      Extra : Natural range 0 .. 63 := 0;
      Span  : Natural range 1 .. 255 := 255;
   end record;

   overriding procedure Finalize (Item : in out Bool_Encoder);

   --  -256 times the logarithm to base 2 of P / 256.
   Zero_Costs : constant Cost_Table :=
     [2048, 1792, 1642, 1536, 1454, 1386, 1329, 1280, 1236, 1198, 1162, 1130, 1101, 1073, 1048, 1024, 1002,
      980, 961, 942, 924, 906, 890, 874, 859, 845, 831, 817, 804, 792, 780, 768, 757, 746,
      735, 724, 714, 705, 695, 686, 676, 668, 659, 650, 642, 634, 626, 618, 611, 603, 596,
      589, 582, 575, 568, 561, 555, 548, 542, 536, 530, 524, 518, 512, 506, 501, 495, 490,
      484, 479, 474, 468, 463, 458, 453, 449, 444, 439, 434, 430, 425, 420, 416, 412, 407,
      403, 399, 394, 390, 386, 382, 378, 374, 370, 366, 362, 358, 355, 351, 347, 343, 340,
      336, 333, 329, 326, 322, 319, 315, 312, 309, 305, 302, 299, 296, 292, 289, 286, 283,
      280, 277, 274, 271, 268, 265, 262, 259, 256, 253, 250, 247, 245, 242, 239, 236, 234,
      231, 228, 226, 223, 220, 218, 215, 212, 210, 207, 205, 202, 200, 197, 195, 193, 190,
      188, 185, 183, 181, 178, 176, 174, 171, 169, 167, 164, 162, 160, 158, 156, 153, 151,
      149, 147, 145, 143, 140, 138, 136, 134, 132, 130, 128, 126, 124, 122, 120, 118, 116,
      114, 112, 110, 108, 106, 104, 102, 101, 99, 97, 95, 93, 91, 89, 87, 86, 84,
      82, 80, 78, 77, 75, 73, 71, 70, 68, 66, 64, 63, 61, 59, 58, 56, 54,
      53, 51, 49, 48, 46, 44, 43, 41, 40, 38, 36, 35, 33, 32, 30, 28, 27,
      25, 24, 22, 21, 19, 18, 16, 15, 13, 12, 10, 9, 7, 6, 4, 3, 1];

   function Cost (Value : Bin; Zero : Probability) return Natural is
     (if Value = 0 then Zero_Costs (Zero) else Zero_Costs (256 - Zero));

end Videolib.Internal.Encoders.Bool_Writing;

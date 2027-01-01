with Interfaces;

--  @summary
--  The tables of VC-3 (SMPTE ST 2019-1, Annexes C to E).
--  @description
--  The codes of every table are complete and in order, so how many there are of each length and what they mean, from
--  the shortest and lowest code on, says everything.
package Videolib.Internal.Codecs.VC3_Tables is

   use Interfaces;

   --  The six sets of codes, in the order of Annex E.
   type Code_Set is (Set_1235, Set_1237, Set_1238, Set_1250, Set_1251, Set_1252);

   --  A code of up to 16 bits: how many bits it has and what it means. No bits if there is no such code.
   type Code_Entry is record
      Length : Unsigned_8 := 0;
      Symbol : Unsigned_16 := 0;
   end record;

   --  Codes by their first ten bits; those that are longer have no bits here.
   type Short_Codes is array (Unsigned_64 range 0 .. 1_023) of Code_Entry;

   --  The longer codes by their first 16 bits: they come last in every table.
   type Long_Codes is array (Unsigned_64 range 64_384 .. 65_535) of Code_Entry;

   --  Table E.1 and its like. The meaning is 0 for the end of the block, else the amplitude from 1 to 64, plus 64
   --  if a run of zeros follows, plus 128 if a part of the amplitude follows.
   type Amplitude_Codes is record
      Short : Short_Codes;
      Long  : Long_Codes;
   end record;

   --  How the codes of a set begin with the number of bits of a DC difference, and with a run of zeros.
   type Set_Tables is record
      Amplitude : Amplitude_Codes;
      Run       : Short_Codes;
      DC        : Short_Codes;
   end record;

   type All_Tables is array (Code_Set) of Set_Tables;

   --  @return The tables of all sets.
   function Make_Tables return All_Tables;

   type Weight_Table is array (Natural range 0 .. 63) of Integer_32;

   --  What a compression ID stands for.
   type Compression is record
      Known     : Boolean := False;
      Codes     : Code_Set := Set_1235;
      Luma      : access constant Weight_Table := null;
      Chroma    : access constant Weight_Table := null;
      --  The p of section 8.2.7.
      Divisor   : Integer_32 := 32;
      --  The size of a coding unit of a field; 0 if no fields are coded.
      Unit_Size : Byte_Offset := 0;
      --  Whether pixels are wider than high, by a third.
      Thin      : Boolean := False;
   end record;

   --  @param Id The compression ID.
   --  @return What it stands for; Known is False if the standard doesn't have it.
   function Compression_Of (Id : Natural) return Compression;

   --  Table D.11, which is also for transparency.
   Weights_RGB : aliased constant Weight_Table;

private

   Luma_1235 : aliased constant Weight_Table :=
     [0, 32, 32, 32, 33, 35, 38, 39, 32, 33, 32, 33, 36, 36, 39, 42, 32, 32, 33, 36, 35, 37, 41, 43, 31, 33, 34, 36,
      36, 40, 42, 48, 32, 34, 36, 37, 39, 42, 46, 51, 36, 37, 37, 39, 41, 46, 51, 55, 37, 39, 41, 41, 47, 50, 55,
      56, 41, 42, 41, 44, 50, 53, 60, 60];

   Chroma_1235 : aliased constant Weight_Table :=
     [0, 32, 33, 34, 39, 41, 54, 59, 33, 34, 35, 38, 43, 49, 58, 84, 34, 37, 39, 44, 46, 55, 74, 87, 40, 42, 47, 48,
      58, 70, 87, 86, 43, 50, 56, 63, 72, 94, 91, 82, 55, 63, 65, 75, 93, 89, 85, 73, 61, 67, 82, 81, 83, 90, 79,
      73, 74, 84, 75, 78, 90, 85, 73, 73];

   Luma_1237 : aliased constant Weight_Table :=
     [0, 32, 36, 37, 41, 44, 54, 60, 33, 34, 36, 39, 43, 51, 62, 78, 34, 36, 38, 41, 49, 59, 73, 79, 37, 38, 40, 47,
      55, 66, 80, 95, 38, 41, 46, 54, 63, 79, 93, 96, 46, 47, 56, 64, 78, 90, 97, 98, 49, 58, 66, 78, 89, 97, 102,
      98, 61, 65, 82, 87, 100, 104, 99, 99];

   Chroma_1237 : aliased constant Weight_Table :=
     [0, 32, 38, 39, 47, 51, 77, 83, 36, 39, 41, 48, 55, 74, 85, 95, 39, 45, 53, 58, 72, 83, 105, 89, 51, 58, 66,
      73, 82, 109, 92, 95, 57, 75, 78, 89, 105, 95, 93, 96, 81, 82, 99, 99, 94, 90, 97, 98, 83, 96, 97, 93, 89, 97,
      102, 98, 90, 94, 92, 88, 100, 104, 99, 99];

   Luma_1238 : aliased constant Weight_Table :=
     [0, 32, 33, 33, 37, 37, 41, 42, 32, 34, 33, 35, 36, 38, 41, 43, 33, 33, 33, 36, 37, 39, 41, 44, 33, 33, 35, 36,
      38, 40, 44, 50, 33, 36, 35, 38, 39, 44, 49, 51, 38, 36, 38, 39, 44, 47, 51, 58, 38, 39, 41, 44, 47, 51, 57,
      59, 41, 42, 45, 47, 53, 55, 57, 57];

   Chroma_1238 : aliased constant Weight_Table :=
     [0, 32, 34, 34, 40, 41, 55, 61, 35, 35, 35, 39, 42, 52, 62, 75, 35, 39, 41, 44, 52, 58, 68, 77, 43, 45, 48, 53,
      58, 65, 74, 80, 45, 55, 59, 63, 66, 74, 76, 89, 59, 65, 66, 70, 77, 73, 90, 84, 63, 66, 74, 76, 73, 82, 86,
      82, 65, 70, 73, 73, 77, 80, 82, 82];

   Luma_1241 : aliased constant Weight_Table :=
     [0, 32, 35, 36, 39, 40, 45, 45, 33, 34, 37, 39, 40, 43, 46, 46, 34, 36, 38, 38, 42, 47, 46, 46, 37, 38, 38, 41,
      46, 45, 47, 49, 38, 39, 41, 45, 45, 47, 48, 50, 38, 39, 43, 44, 46, 47, 49, 48, 37, 39, 40, 44, 45, 48, 48,
      49, 37, 37, 42, 43, 46, 47, 49, 49];

   Chroma_1241 : aliased constant Weight_Table :=
     [0, 32, 37, 40, 41, 41, 45, 45, 36, 37, 41, 41, 42, 45, 46, 48, 38, 40, 41, 43, 45, 47, 48, 46, 40, 42, 44, 44,
      46, 48, 47, 49, 42, 44, 45, 45, 47, 47, 48, 50, 45, 46, 44, 45, 46, 47, 49, 48, 46, 42, 45, 47, 45, 48, 49,
      49, 41, 43, 46, 45, 46, 48, 49, 49];

   Luma_1242 : aliased constant Weight_Table :=
     [0, 32, 35, 36, 38, 37, 40, 42, 33, 34, 35, 37, 37, 37, 45, 49, 33, 33, 37, 37, 36, 46, 48, 50, 33, 36, 36, 37,
      44, 46, 52, 51, 35, 37, 39, 41, 48, 52, 51, 50, 37, 38, 42, 50, 50, 50, 49, 49, 37, 44, 49, 49, 50, 49, 51,
      47, 45, 47, 47, 48, 51, 52, 47, 47];

   Chroma_1242 : aliased constant Weight_Table :=
     [0, 32, 45, 45, 51, 47, 45, 47, 37, 45, 44, 49, 41, 47, 50, 51, 42, 38, 44, 40, 47, 51, 49, 51, 37, 42, 43, 51,
      49, 48, 52, 54, 40, 44, 54, 46, 51, 52, 54, 53, 46, 51, 47, 55, 54, 53, 53, 60, 48, 49, 55, 54, 52, 55, 62,
      60, 47, 50, 49, 49, 59, 63, 60, 60];

   Luma_1243 : aliased constant Weight_Table :=
     [0, 32, 35, 35, 38, 40, 44, 45, 32, 33, 35, 35, 39, 42, 44, 45, 33, 35, 34, 37, 41, 42, 45, 45, 35, 35, 37, 40,
      41, 44, 45, 48, 35, 37, 38, 40, 43, 45, 47, 48, 36, 36, 38, 40, 45, 47, 48, 47, 35, 36, 38, 41, 45, 46, 47,
      48, 36, 37, 39, 41, 44, 45, 47, 47];

   Chroma_1243 : aliased constant Weight_Table :=
     [0, 32, 37, 39, 41, 42, 45, 45, 36, 36, 39, 41, 43, 45, 46, 45, 37, 41, 41, 43, 45, 44, 45, 46, 43, 42, 43, 46,
      44, 45, 46, 48, 43, 44, 47, 45, 44, 46, 47, 49, 44, 46, 44, 45, 45, 47, 48, 47, 44, 42, 46, 44, 45, 46, 47,
      48, 41, 43, 45, 44, 45, 46, 47, 47];

   Luma_1244 : aliased constant Weight_Table :=
     [0, 32, 37, 37, 40, 41, 52, 53, 33, 36, 36, 38, 40, 48, 49, 52, 34, 34, 37, 39, 44, 47, 49, 54, 33, 35, 38, 40,
      45, 46, 54, 51, 34, 37, 37, 42, 44, 49, 52, 48, 34, 34, 38, 43, 44, 51, 50, 50, 33, 36, 41, 44, 51, 52, 50,
      54, 36, 38, 44, 47, 53, 53, 54, 54];

   Chroma_1244 : aliased constant Weight_Table :=
     [0, 32, 40, 38, 42, 40, 45, 45, 34, 42, 36, 43, 38, 46, 46, 49, 38, 35, 43, 39, 44, 47, 47, 49, 35, 42, 43, 42,
      46, 47, 49, 52, 38, 43, 43, 44, 50, 49, 56, 50, 42, 43, 44, 50, 51, 57, 52, 53, 41, 45, 46, 53, 53, 56, 53,
      54, 46, 46, 51, 49, 56, 53, 58, 58];

   Luma_1250 : aliased constant Weight_Table :=
     [0, 32, 35, 35, 36, 36, 41, 43, 32, 34, 35, 36, 37, 39, 43, 47, 33, 34, 36, 38, 38, 42, 42, 50, 34, 36, 38, 38,
      41, 40, 47, 54, 35, 38, 39, 40, 39, 45, 49, 58, 38, 39, 40, 39, 46, 47, 54, 60, 38, 39, 41, 46, 46, 48, 57,
      62, 40, 41, 44, 45, 49, 54, 63, 63];

   Chroma_1250 : aliased constant Weight_Table :=
     [0, 32, 35, 36, 40, 42, 51, 51, 35, 36, 39, 39, 43, 51, 52, 55, 36, 41, 41, 43, 51, 53, 54, 56, 43, 44, 45, 50,
      54, 54, 55, 57, 45, 48, 50, 51, 55, 58, 59, 58, 49, 52, 49, 57, 58, 62, 58, 60, 51, 51, 56, 58, 62, 61, 59,
      62, 52, 52, 60, 61, 59, 59, 63, 63];

   Luma_1251 : aliased constant Weight_Table :=
     [0, 32, 34, 34, 35, 36, 41, 44, 32, 34, 35, 36, 38, 39, 43, 46, 34, 35, 36, 38, 38, 41, 43, 46, 35, 37, 38, 38,
      40, 40, 44, 55, 36, 38, 38, 40, 39, 44, 50, 58, 38, 38, 40, 40, 44, 48, 53, 61, 38, 40, 41, 42, 46, 48, 58,
      62, 39, 40, 41, 43, 50, 55, 62, 62];

   Chroma_1251 : aliased constant Weight_Table :=
     [0, 32, 35, 36, 40, 42, 51, 51, 35, 36, 39, 39, 43, 51, 52, 55, 36, 41, 41, 43, 51, 53, 54, 56, 43, 44, 45, 50,
      54, 54, 55, 57, 45, 48, 50, 51, 55, 58, 59, 58, 48, 50, 49, 57, 58, 62, 58, 61, 48, 51, 56, 58, 62, 61, 59,
      62, 52, 52, 60, 61, 59, 59, 62, 62];

   Luma_1252 : aliased constant Weight_Table :=
     [0, 32, 36, 36, 40, 40, 55, 60, 34, 36, 37, 40, 41, 48, 57, 82, 35, 36, 41, 41, 46, 52, 73, 82, 37, 40, 42, 45,
      50, 65, 80, 87, 39, 41, 44, 49, 62, 78, 88, 90, 41, 44, 49, 58, 73, 90, 95, 95, 43, 52, 55, 68, 90, 100, 97,
      93, 52, 53, 71, 82, 107, 103, 99, 99];

   Chroma_1252 : aliased constant Weight_Table :=
     [0, 32, 37, 38, 49, 53, 65, 66, 35, 37, 40, 49, 56, 64, 65, 82, 36, 42, 50, 56, 64, 67, 73, 85, 46, 50, 57, 63,
      71, 72, 89, 87, 49, 58, 65, 72, 78, 88, 88, 90, 60, 64, 74, 81, 84, 90, 95, 134, 62, 74, 77, 80, 90, 114, 129,
      125, 74, 74, 90, 100, 128, 125, 116, 116];

   Weights_RGB : aliased constant Weight_Table :=
     [0, 32, 32, 32, 33, 35, 38, 39, 32, 33, 32, 33, 36, 36, 39, 42, 32, 32, 33, 36, 35, 37, 41, 43, 31, 33, 34, 36,
      36, 40, 42, 48, 32, 34, 36, 37, 39, 42, 46, 51, 36, 37, 37, 39, 41, 46, 51, 55, 37, 39, 41, 41, 47, 50, 55,
      56, 41, 42, 41, 44, 50, 53, 60, 60];

end Videolib.Internal.Codecs.VC3_Tables;

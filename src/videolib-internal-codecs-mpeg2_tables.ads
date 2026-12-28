with Interfaces;

--  @summary
--  Code words, scans and matrices of MPEG-1 and MPEG-2 video (Rec. ITU-T H.262, clause 7 and Annex B).
--  @description
--  The lists hold the codes as published. The lookup tables are filled from them when the package is elaborated:
--  indexed by the next bits of the stream, they give the symbol and the length of its code, 0 for an illegal one.
package Videolib.Internal.Codecs.MPEG2_Tables is

   pragma Elaborate_Body;

   use Interfaces;

   subtype Code_Length is Natural range 0 .. 16;

   --  A code word; its symbol is its index in the list.
   type Code_Word is record
      Code   : Unsigned_16;
      Length : Code_Length;
   end record;
   type Word_List is array (Natural range <>) of Code_Word;

   --  The code of a coefficient after Run zeros, of magnitude Level. The sign follows the code.
   type Event_Code is record
      Code   : Unsigned_16;
      Length : Code_Length;
      Run    : Natural range 0 .. 31;
      Level  : Positive range 1 .. 40;
   end record;
   type Event_List is array (Natural range <>) of Event_Code;

   subtype Block_Position is Natural range 0 .. 63;
   type Scan_Table is array (Block_Position) of Block_Position;
   subtype Weight is Natural range 0 .. 255;
   type Weight_Matrix is array (Block_Position) of Weight;

   --  quantiser_scale_code to quantiser_scale, for either q_scale_type (Table 7-6).
   type Scale_Table is array (Positive range 1 .. 31) of Positive range 1 .. 112;
   type Scale_Set is array (Boolean) of Scale_Table;

   --  Table B.1, macroblock_address_increment; 34 is the escape and 35 the stuffing of MPEG-1.
   Address_Escape   : constant := 34;
   Address_Stuffing : constant := 35;
   Address_Words : constant Word_List :=
     [(0, 0), (1, 1), (3, 3), (2, 3), (3, 4), (2, 4), (3, 5), (2, 5), (7, 7), (6, 7), (11, 8), (10, 8), (9, 8),
      (8, 8), (7, 8), (6, 8), (23, 10), (22, 10), (21, 10), (20, 10), (19, 10), (18, 10), (35, 11), (34, 11),
      (33, 11), (32, 11), (31, 11), (30, 11), (29, 11), (28, 11), (27, 11), (26, 11), (25, 11), (24, 11), (8, 11),
      (15, 11)];

   --  Table B.9, coded_block_pattern.
   Pattern_Words : constant Word_List :=
     [(1, 9), (11, 5), (9, 5), (13, 6), (13, 4), (23, 7), (19, 7), (31, 8), (12, 4), (22, 7), (18, 7), (30, 8),
      (19, 5), (27, 8), (23, 8), (19, 8), (11, 4), (21, 7), (17, 7), (29, 8), (17, 5), (25, 8), (21, 8), (17, 8),
      (15, 6), (15, 8), (13, 8), (3, 9), (15, 5), (11, 8), (7, 8), (7, 9), (10, 4), (20, 7), (16, 7), (28, 8),
      (14, 6), (14, 8), (12, 8), (2, 9), (16, 5), (24, 8), (20, 8), (16, 8), (14, 5), (10, 8), (6, 8), (6, 9),
      (18, 5), (26, 8), (22, 8), (18, 8), (13, 5), (9, 8), (5, 8), (5, 9), (12, 5), (8, 8), (4, 8), (4, 9), (7, 3),
      (10, 5), (8, 5), (12, 6)];

   --  Table B.10, the magnitude of motion_code; the sign follows.
   Motion_Words : constant Word_List :=
     [(1, 1), (1, 2), (1, 3), (1, 4), (3, 6), (5, 7), (4, 7), (3, 7), (11, 9), (10, 9), (9, 9), (17, 10), (16, 10),
      (15, 10), (14, 10), (13, 10), (12, 10)];

   --  Table B.12, dct_dc_size_luminance.
   Luma_Size_Words : constant Word_List :=
     [(4, 3), (0, 2), (1, 2), (5, 3), (6, 3), (14, 4), (30, 5), (62, 6), (126, 7), (254, 8), (510, 9), (511, 9)];

   --  Table B.13, dct_dc_size_chrominance.
   Chroma_Size_Words : constant Word_List :=
     [(0, 2), (1, 2), (2, 2), (6, 3), (14, 4), (30, 5), (62, 6), (126, 7), (254, 8), (510, 9), (1022, 10),
      (1023, 10)];

   --  Table B.14, coefficients, without the short code of a block's first one.
   Zero_Events : constant Event_List :=
     [(3, 2, 0, 1), (3, 3, 1, 1), (4, 4, 0, 2), (5, 4, 2, 1), (5, 5, 0, 3), (7, 5, 3, 1), (6, 5, 4, 1), (6, 6, 1, 2),
      (7, 6, 5, 1), (5, 6, 6, 1), (4, 6, 7, 1), (6, 7, 0, 4), (4, 7, 2, 2), (7, 7, 8, 1), (5, 7, 9, 1),
      (38, 8, 0, 5), (33, 8, 0, 6), (37, 8, 1, 3), (36, 8, 3, 2), (39, 8, 10, 1), (35, 8, 11, 1), (34, 8, 12, 1),
      (32, 8, 13, 1), (10, 10, 0, 7), (12, 10, 1, 4), (11, 10, 2, 3), (15, 10, 4, 2), (9, 10, 5, 2), (14, 10, 14, 1),
      (13, 10, 15, 1), (8, 10, 16, 1), (29, 12, 0, 8), (24, 12, 0, 9), (19, 12, 0, 10), (16, 12, 0, 11),
      (27, 12, 1, 5), (20, 12, 2, 4), (28, 12, 3, 3), (18, 12, 4, 3), (30, 12, 6, 2), (21, 12, 7, 2), (17, 12, 8, 2),
      (31, 12, 17, 1), (26, 12, 18, 1), (25, 12, 19, 1), (23, 12, 20, 1), (22, 12, 21, 1), (26, 13, 0, 12),
      (25, 13, 0, 13), (24, 13, 0, 14), (23, 13, 0, 15), (22, 13, 1, 6), (21, 13, 1, 7), (20, 13, 2, 5),
      (19, 13, 3, 4), (18, 13, 5, 3), (17, 13, 9, 2), (16, 13, 10, 2), (31, 13, 22, 1), (30, 13, 23, 1),
      (29, 13, 24, 1), (28, 13, 25, 1), (27, 13, 26, 1), (31, 14, 0, 16), (30, 14, 0, 17), (29, 14, 0, 18),
      (28, 14, 0, 19), (27, 14, 0, 20), (26, 14, 0, 21), (25, 14, 0, 22), (24, 14, 0, 23), (23, 14, 0, 24),
      (22, 14, 0, 25), (21, 14, 0, 26), (20, 14, 0, 27), (19, 14, 0, 28), (18, 14, 0, 29), (17, 14, 0, 30),
      (16, 14, 0, 31), (24, 15, 0, 32), (23, 15, 0, 33), (22, 15, 0, 34), (21, 15, 0, 35), (20, 15, 0, 36),
      (19, 15, 0, 37), (18, 15, 0, 38), (17, 15, 0, 39), (16, 15, 0, 40), (31, 15, 1, 8), (30, 15, 1, 9),
      (29, 15, 1, 10), (28, 15, 1, 11), (27, 15, 1, 12), (26, 15, 1, 13), (25, 15, 1, 14), (19, 16, 1, 15),
      (18, 16, 1, 16), (17, 16, 1, 17), (16, 16, 1, 18), (20, 16, 6, 3), (26, 16, 11, 2), (25, 16, 12, 2),
      (24, 16, 13, 2), (23, 16, 14, 2), (22, 16, 15, 2), (21, 16, 16, 2), (31, 16, 27, 1), (30, 16, 28, 1),
      (29, 16, 29, 1), (28, 16, 30, 1), (27, 16, 31, 1)];

   --  Table B.15, coefficients of intra blocks where intra_vlc_format is set.
   One_Events : constant Event_List :=
     [(2, 2, 0, 1), (2, 3, 1, 1), (6, 3, 0, 2), (5, 5, 2, 1), (7, 4, 0, 3), (7, 5, 3, 1), (6, 6, 4, 1), (6, 5, 1, 2),
      (7, 6, 5, 1), (6, 7, 6, 1), (4, 7, 7, 1), (28, 5, 0, 4), (7, 7, 2, 2), (5, 7, 8, 1), (120, 7, 9, 1),
      (29, 5, 0, 5), (5, 6, 0, 6), (121, 7, 1, 3), (38, 8, 3, 2), (122, 7, 10, 1), (33, 8, 11, 1), (37, 8, 12, 1),
      (36, 8, 13, 1), (4, 6, 0, 7), (39, 8, 1, 4), (252, 8, 2, 3), (253, 8, 4, 2), (4, 9, 5, 2), (5, 9, 14, 1),
      (7, 9, 15, 1), (13, 10, 16, 1), (123, 7, 0, 8), (124, 7, 0, 9), (35, 8, 0, 10), (34, 8, 0, 11), (32, 8, 1, 5),
      (12, 10, 2, 4), (28, 12, 3, 3), (18, 12, 4, 3), (30, 12, 6, 2), (21, 12, 7, 2), (17, 12, 8, 2),
      (31, 12, 17, 1), (26, 12, 18, 1), (25, 12, 19, 1), (23, 12, 20, 1), (22, 12, 21, 1), (250, 8, 0, 12),
      (251, 8, 0, 13), (254, 8, 0, 14), (255, 8, 0, 15), (22, 13, 1, 6), (21, 13, 1, 7), (20, 13, 2, 5),
      (19, 13, 3, 4), (18, 13, 5, 3), (17, 13, 9, 2), (16, 13, 10, 2), (31, 13, 22, 1), (30, 13, 23, 1),
      (29, 13, 24, 1), (28, 13, 25, 1), (27, 13, 26, 1), (31, 14, 0, 16), (30, 14, 0, 17), (29, 14, 0, 18),
      (28, 14, 0, 19), (27, 14, 0, 20), (26, 14, 0, 21), (25, 14, 0, 22), (24, 14, 0, 23), (23, 14, 0, 24),
      (22, 14, 0, 25), (21, 14, 0, 26), (20, 14, 0, 27), (19, 14, 0, 28), (18, 14, 0, 29), (17, 14, 0, 30),
      (16, 14, 0, 31), (24, 15, 0, 32), (23, 15, 0, 33), (22, 15, 0, 34), (21, 15, 0, 35), (20, 15, 0, 36),
      (19, 15, 0, 37), (18, 15, 0, 38), (17, 15, 0, 39), (16, 15, 0, 40), (31, 15, 1, 8), (30, 15, 1, 9),
      (29, 15, 1, 10), (28, 15, 1, 11), (27, 15, 1, 12), (26, 15, 1, 13), (25, 15, 1, 14), (19, 16, 1, 15),
      (18, 16, 1, 16), (17, 16, 1, 17), (16, 16, 1, 18), (20, 16, 6, 3), (26, 16, 11, 2), (25, 16, 12, 2),
      (24, 16, 13, 2), (23, 16, 14, 2), (22, 16, 15, 2), (21, 16, 16, 2), (31, 16, 27, 1), (30, 16, 28, 1),
      (29, 16, 29, 1), (28, 16, 30, 1), (27, 16, 31, 1)];

   --  The end of a block, and what introduces a run and a level of fixed length.
   Zero_End   : constant Code_Word := (2#10#, 2);
   One_End    : constant Code_Word := (2#0110#, 4);
   Escape     : constant Code_Word := (2#0000_01#, 6);

   --  Figure 7-2 and Figure 7-3: the place of each coefficient in raster order.
   Zigzag_Scan : constant Scan_Table :=
     [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14,
      21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60,
      61, 54, 47, 55, 62, 63];
   Alternate_Scan : constant Scan_Table :=
     [0, 8, 16, 24, 1, 9, 2, 10, 17, 25, 32, 40, 48, 56, 57, 49, 41, 33, 26, 18, 3, 11, 4, 12, 19, 27, 34, 42, 50,
      58, 35, 43, 51, 59, 20, 28, 5, 13, 6, 14, 21, 29, 36, 44, 52, 60, 37, 45, 53, 61, 22, 30, 7, 15, 23, 31, 38,
      46, 54, 62, 39, 47, 55, 63];

   Default_Intra : constant Weight_Matrix :=
     [8, 16, 19, 22, 26, 27, 29, 34, 16, 16, 22, 24, 27, 29, 34, 37, 19, 22, 26, 27, 29, 34, 34, 38, 22, 22, 26, 27,
      29, 34, 37, 40, 22, 26, 27, 29, 32, 35, 40, 48, 26, 27, 29, 32, 35, 40, 48, 58, 26, 27, 29, 34, 38, 46, 56, 69,
      27, 29, 35, 38, 46, 56, 69, 83];
   Default_Inter : constant Weight_Matrix := [others => 16];

   Scales : constant Scale_Set :=
     [False => [for Code in 1 .. 31 => 2 * Code],
      True  =>
        [1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 18, 20, 22, 24, 28, 32, 36, 40, 44, 48, 52, 56, 64, 72, 80, 88, 96,
         104, 112]];

   ---------------------------------------------------------------------------------------------------------------

   type Symbol is record
      Value  : Unsigned_8 := 0;
      Length : Unsigned_8 := 0;
   end record;
   type Symbol_Lookup is array (Unsigned_32 range <>) of Symbol;

   --  With level 0, Run is End_Run at the end of the block or Escape_Run for the escape code.
   End_Run    : constant := 0;
   Escape_Run : constant := 1;
   type Event is record
      Run    : Unsigned_8 := 0;
      Level  : Unsigned_8 := 0;
      Length : Unsigned_8 := 0;
   end record;
   type Event_Lookup is array (Unsigned_32 range <>) of Event;

   --  Codes that start with six zeros are looked up by the ten bits after those, all others, of up to nine bits, by
   --  the next nine.
   Short_Bits : constant := 9;
   Long_Bits  : constant := 10;
   type Event_Table is record
      Short : Event_Lookup (0 .. 2 ** Short_Bits - 1);
      Long  : Event_Lookup (0 .. 2 ** Long_Bits - 1);
   end record;

   Address_Bits     : constant := 11;
   Pattern_Bits     : constant := 9;
   Motion_Bits      : constant := 10;
   Luma_Size_Bits   : constant := 9;
   Chroma_Size_Bits : constant := 10;

   Address_Lookup     : Symbol_Lookup (0 .. 2 ** Address_Bits - 1);
   Pattern_Lookup     : Symbol_Lookup (0 .. 2 ** Pattern_Bits - 1);
   Motion_Lookup      : Symbol_Lookup (0 .. 2 ** Motion_Bits - 1);
   Luma_Size_Lookup   : Symbol_Lookup (0 .. 2 ** Luma_Size_Bits - 1);
   Chroma_Size_Lookup : Symbol_Lookup (0 .. 2 ** Chroma_Size_Bits - 1);
   Zero_Table         : Event_Table;
   One_Table          : Event_Table;

end Videolib.Internal.Codecs.MPEG2_Tables;

with Interfaces;

--  @summary
--  Code words, scans and matrices of MPEG-4 Part 2 video and Rec. ITU-T H.263.
--  @description
--  The lists hold the codes as published. The lookup tables are filled from them when the package is elaborated:
--  indexed by the next bits of the stream, they give the symbol and the length of its code, 0 for an illegal one.
package Videolib.Internal.Codecs.MPEG4_Tables is

   pragma Elaborate_Body;

   use Interfaces;

   subtype Code_Length is Natural range 0 .. 16;

   --  A code word; its symbol is its index in the list.
   type Code_Word is record
      Code   : Unsigned_16;
      Length : Code_Length;
   end record;
   type Word_List is array (Natural range <>) of Code_Word;

   --  The code of a coefficient: Run zeros, then one of magnitude Level, the block's last one or not. Level 0
   --  is the escape code. The sign follows the code.
   type Event_Code is record
      Code   : Unsigned_16;
      Length : Code_Length;
      Run    : Natural range 0 .. 63;
      Level  : Natural range 0 .. 63;
      Last   : Boolean;
   end record;
   type Event_List is array (Natural range <>) of Event_Code;

   subtype Block_Position is Natural range 0 .. 63;
   type Scan_Table is array (Block_Position) of Block_Position;
   type Weight_Matrix is array (Block_Position) of Natural range 0 .. 255;

   subtype Quantizer is Positive range 1 .. 31;
   type Quantizer_Table is array (0 .. 31) of Natural range 0 .. 62;

   --  mcbpc of I pictures: type (3, 4) times 4 plus the chroma pattern; the last one is stuffing.
   Intra_Types : constant Word_List :=
     [(1, 1), (1, 3), (2, 3), (3, 3), (1, 4), (1, 6), (2, 6), (3, 6), (1, 9)];

   --  mcbpc of P pictures: type times 4 plus the chroma pattern; 20 is stuffing.
   Inter_Types : constant Word_List :=
     [(1, 1), (3, 4), (2, 4), (5, 6), (3, 5), (4, 8), (3, 8), (3, 7), (3, 3), (7, 7), (6, 7), (5, 9), (4, 6), (4, 9),
     (3, 9), (2, 9), (2, 3), (5, 7), (4, 7), (5, 8), (1, 9), (0, 0), (0, 0), (0, 0), (2, 11), (12, 13), (14, 13),
     (15, 13)];

   --  cbpy, for intra macroblocks; the inverse holds for the others.
   Luma_Patterns : constant Word_List :=
     [(3, 4), (5, 5), (4, 5), (9, 4), (3, 5), (7, 4), (2, 6), (11, 4), (2, 5), (3, 6), (5, 4), (10, 4), (4, 4),
     (8, 4), (6, 4), (3, 2)];

   --  Magnitudes of motion vector differences.
   Vector_Magnitudes : constant Word_List :=
     [(1, 1), (1, 2), (1, 3), (1, 4), (3, 6), (5, 7), (4, 7), (3, 7), (11, 9), (10, 9), (9, 9), (17, 10), (16, 10),
     (15, 10), (14, 10), (13, 10), (12, 10), (11, 10), (10, 10), (9, 10), (8, 10), (7, 10), (6, 10), (5, 10),
     (4, 10), (7, 11), (6, 11), (5, 11), (4, 11), (3, 11), (2, 11), (3, 12), (2, 12)];

   --  dct_dc_size_luminance.
   Luma_DC_Sizes : constant Word_List :=
     [(3, 3), (3, 2), (2, 2), (2, 3), (1, 3), (1, 4), (1, 5), (1, 6), (1, 7), (1, 8), (1, 9), (1, 10), (1, 11)];

   --  dct_dc_size_chrominance.
   Chroma_DC_Sizes : constant Word_List :=
     [(3, 2), (2, 2), (1, 2), (1, 3), (1, 4), (1, 5), (1, 6), (1, 7), (1, 8), (1, 9), (1, 10), (1, 11), (1, 12)];

   --  TCOEF, Rec. ITU-T H.263 Table 16; also the inter blocks of MPEG-4.
   Inter_Events : constant Event_List :=
     [(2, 2, 0, 1, False), (15, 4, 0, 2, False), (21, 6, 0, 3, False), (23, 7, 0, 4, False), (31, 8, 0, 5, False),
     (37, 9, 0, 6, False), (36, 9, 0, 7, False), (33, 10, 0, 8, False), (32, 10, 0, 9, False),
     (7, 11, 0, 10, False), (6, 11, 0, 11, False), (32, 11, 0, 12, False), (6, 3, 1, 1, False),
     (20, 6, 1, 2, False), (30, 8, 1, 3, False), (15, 10, 1, 4, False), (33, 11, 1, 5, False),
     (80, 12, 1, 6, False), (14, 4, 2, 1, False), (29, 8, 2, 2, False), (14, 10, 2, 3, False),
     (81, 12, 2, 4, False), (13, 5, 3, 1, False), (35, 9, 3, 2, False), (13, 10, 3, 3, False), (12, 5, 4, 1, False),
     (34, 9, 4, 2, False), (82, 12, 4, 3, False), (11, 5, 5, 1, False), (12, 10, 5, 2, False),
     (83, 12, 5, 3, False), (19, 6, 6, 1, False), (11, 10, 6, 2, False), (84, 12, 6, 3, False),
     (18, 6, 7, 1, False), (10, 10, 7, 2, False), (17, 6, 8, 1, False), (9, 10, 8, 2, False), (16, 6, 9, 1, False),
     (8, 10, 9, 2, False), (22, 7, 10, 1, False), (85, 12, 10, 2, False), (21, 7, 11, 1, False),
     (20, 7, 12, 1, False), (28, 8, 13, 1, False), (27, 8, 14, 1, False), (33, 9, 15, 1, False),
     (32, 9, 16, 1, False), (31, 9, 17, 1, False), (30, 9, 18, 1, False), (29, 9, 19, 1, False),
     (28, 9, 20, 1, False), (27, 9, 21, 1, False), (26, 9, 22, 1, False), (34, 11, 23, 1, False),
     (35, 11, 24, 1, False), (86, 12, 25, 1, False), (87, 12, 26, 1, False), (7, 4, 0, 1, True),
     (25, 9, 0, 2, True), (5, 11, 0, 3, True), (15, 6, 1, 1, True), (4, 11, 1, 2, True), (14, 6, 2, 1, True),
     (13, 6, 3, 1, True), (12, 6, 4, 1, True), (19, 7, 5, 1, True), (18, 7, 6, 1, True), (17, 7, 7, 1, True),
     (16, 7, 8, 1, True), (26, 8, 9, 1, True), (25, 8, 10, 1, True), (24, 8, 11, 1, True), (23, 8, 12, 1, True),
     (22, 8, 13, 1, True), (21, 8, 14, 1, True), (20, 8, 15, 1, True), (19, 8, 16, 1, True), (24, 9, 17, 1, True),
     (23, 9, 18, 1, True), (22, 9, 19, 1, True), (21, 9, 20, 1, True), (20, 9, 21, 1, True), (19, 9, 22, 1, True),
     (18, 9, 23, 1, True), (17, 9, 24, 1, True), (7, 10, 25, 1, True), (6, 10, 26, 1, True), (5, 10, 27, 1, True),
     (4, 10, 28, 1, True), (36, 11, 29, 1, True), (37, 11, 30, 1, True), (38, 11, 31, 1, True),
     (39, 11, 32, 1, True), (88, 12, 33, 1, True), (89, 12, 34, 1, True), (90, 12, 35, 1, True),
     (91, 12, 36, 1, True), (92, 12, 37, 1, True), (93, 12, 38, 1, True), (94, 12, 39, 1, True),
     (95, 12, 40, 1, True), (3, 7, 0, 0, False)];

   --  The intra blocks of MPEG-4.
   Intra_Events : constant Event_List :=
     [(2, 2, 0, 1, False), (6, 3, 0, 2, False), (15, 4, 0, 3, False), (13, 5, 0, 4, False), (12, 5, 0, 5, False),
     (21, 6, 0, 6, False), (19, 6, 0, 7, False), (18, 6, 0, 8, False), (23, 7, 0, 9, False), (31, 8, 0, 10, False),
     (30, 8, 0, 11, False), (29, 8, 0, 12, False), (37, 9, 0, 13, False), (36, 9, 0, 14, False),
     (35, 9, 0, 15, False), (33, 9, 0, 16, False), (33, 10, 0, 17, False), (32, 10, 0, 18, False),
     (15, 10, 0, 19, False), (14, 10, 0, 20, False), (7, 11, 0, 21, False), (6, 11, 0, 22, False),
     (32, 11, 0, 23, False), (33, 11, 0, 24, False), (80, 12, 0, 25, False), (81, 12, 0, 26, False),
     (82, 12, 0, 27, False), (14, 4, 1, 1, False), (20, 6, 1, 2, False), (22, 7, 1, 3, False), (28, 8, 1, 4, False),
     (32, 9, 1, 5, False), (31, 9, 1, 6, False), (13, 10, 1, 7, False), (34, 11, 1, 8, False),
     (83, 12, 1, 9, False), (85, 12, 1, 10, False), (11, 5, 2, 1, False), (21, 7, 2, 2, False),
     (30, 9, 2, 3, False), (12, 10, 2, 4, False), (86, 12, 2, 5, False), (17, 6, 3, 1, False), (27, 8, 3, 2, False),
     (29, 9, 3, 3, False), (11, 10, 3, 4, False), (16, 6, 4, 1, False), (34, 9, 4, 2, False), (10, 10, 4, 3, False),
     (13, 6, 5, 1, False), (28, 9, 5, 2, False), (8, 10, 5, 3, False), (18, 7, 6, 1, False), (27, 9, 6, 2, False),
     (84, 12, 6, 3, False), (20, 7, 7, 1, False), (26, 9, 7, 2, False), (87, 12, 7, 3, False), (25, 8, 8, 1, False),
     (9, 10, 8, 2, False), (24, 8, 9, 1, False), (35, 11, 9, 2, False), (23, 8, 10, 1, False),
     (25, 9, 11, 1, False), (24, 9, 12, 1, False), (7, 10, 13, 1, False), (88, 12, 14, 1, False),
     (7, 4, 0, 1, True), (12, 6, 0, 2, True), (22, 8, 0, 3, True), (23, 9, 0, 4, True), (6, 10, 0, 5, True),
     (5, 11, 0, 6, True), (4, 11, 0, 7, True), (89, 12, 0, 8, True), (15, 6, 1, 1, True), (22, 9, 1, 2, True),
     (5, 10, 1, 3, True), (14, 6, 2, 1, True), (4, 10, 2, 2, True), (17, 7, 3, 1, True), (36, 11, 3, 2, True),
     (16, 7, 4, 1, True), (37, 11, 4, 2, True), (19, 7, 5, 1, True), (90, 12, 5, 2, True), (21, 8, 6, 1, True),
     (91, 12, 6, 2, True), (20, 8, 7, 1, True), (19, 8, 8, 1, True), (26, 8, 9, 1, True), (21, 9, 10, 1, True),
     (20, 9, 11, 1, True), (19, 9, 12, 1, True), (18, 9, 13, 1, True), (17, 9, 14, 1, True), (38, 11, 15, 1, True),
     (39, 11, 16, 1, True), (92, 12, 17, 1, True), (93, 12, 18, 1, True), (94, 12, 19, 1, True),
     (95, 12, 20, 1, True), (3, 7, 0, 0, False)];

   --  INTRA TCOEF of H.263 Annex I, Table I.2.
   Advanced_Events : constant Event_List :=
     [(2, 2, 0, 1, False), (6, 3, 0, 2, False), (14, 4, 0, 3, False), (12, 5, 0, 4, False), (13, 5, 0, 5, False),
     (16, 6, 0, 6, False), (17, 6, 0, 7, False), (18, 6, 0, 8, False), (22, 7, 0, 9, False), (27, 8, 0, 10, False),
     (32, 9, 0, 11, False), (33, 9, 0, 12, False), (26, 9, 0, 13, False), (27, 9, 0, 14, False),
     (28, 9, 0, 15, False), (29, 9, 0, 16, False), (30, 9, 0, 17, False), (31, 9, 0, 18, False),
     (35, 11, 0, 19, False), (34, 11, 0, 20, False), (87, 12, 0, 21, False), (86, 12, 0, 22, False),
     (85, 12, 0, 23, False), (84, 12, 0, 24, False), (83, 12, 0, 25, False), (15, 4, 1, 1, False),
     (20, 6, 1, 2, False), (20, 7, 1, 3, False), (30, 8, 1, 4, False), (15, 10, 1, 5, False), (33, 11, 1, 6, False),
     (80, 12, 1, 7, False), (11, 5, 2, 1, False), (21, 7, 2, 2, False), (14, 10, 2, 3, False), (9, 10, 2, 4, False),
     (21, 6, 3, 1, False), (29, 8, 3, 2, False), (13, 10, 3, 3, False), (81, 12, 3, 4, False), (19, 6, 4, 1, False),
     (35, 9, 4, 2, False), (7, 11, 4, 3, False), (23, 7, 5, 1, False), (34, 9, 5, 2, False), (82, 12, 5, 3, False),
     (28, 8, 6, 1, False), (12, 10, 6, 2, False), (31, 8, 7, 1, False), (11, 10, 7, 2, False), (37, 9, 8, 1, False),
     (10, 10, 8, 2, False), (36, 9, 9, 1, False), (6, 11, 9, 2, False), (33, 10, 10, 1, False),
     (32, 10, 11, 1, False), (8, 10, 12, 1, False), (32, 11, 13, 1, False), (7, 4, 0, 1, True), (12, 6, 0, 2, True),
     (16, 7, 0, 3, True), (19, 8, 0, 4, True), (17, 9, 0, 5, True), (18, 9, 0, 6, True), (4, 10, 0, 7, True),
     (39, 11, 0, 8, True), (38, 11, 0, 9, True), (95, 12, 0, 10, True), (15, 6, 1, 1, True), (19, 9, 1, 2, True),
     (5, 10, 1, 3, True), (37, 11, 1, 4, True), (14, 6, 2, 1, True), (20, 9, 2, 2, True), (36, 11, 2, 3, True),
     (13, 6, 3, 1, True), (6, 10, 3, 2, True), (94, 12, 3, 3, True), (17, 7, 4, 1, True), (7, 10, 4, 2, True),
     (19, 7, 5, 1, True), (93, 12, 5, 2, True), (18, 7, 6, 1, True), (92, 12, 6, 2, True), (20, 8, 7, 1, True),
     (91, 12, 7, 2, True), (21, 8, 8, 1, True), (26, 8, 9, 1, True), (25, 8, 10, 1, True), (24, 8, 11, 1, True),
     (23, 8, 12, 1, True), (22, 8, 13, 1, True), (25, 9, 14, 1, True), (21, 9, 15, 1, True), (22, 9, 16, 1, True),
     (24, 9, 17, 1, True), (23, 9, 18, 1, True), (4, 11, 19, 1, True), (5, 11, 20, 1, True), (88, 12, 21, 1, True),
     (89, 12, 22, 1, True), (90, 12, 23, 1, True), (3, 7, 0, 0, False)];

   --  The reversible codes for inter blocks.
   Reversible_Inter_Events : constant Event_List :=
     [(6, 3, 0, 1, False), (1, 4, 0, 2, False), (4, 5, 0, 3, False), (28, 7, 0, 4, False), (60, 8, 0, 5, False),
     (61, 8, 0, 6, False), (124, 9, 0, 7, False), (252, 10, 0, 8, False), (253, 10, 0, 9, False),
     (508, 11, 0, 10, False), (509, 11, 0, 11, False), (1020, 12, 0, 12, False), (2044, 13, 0, 13, False),
     (2045, 13, 0, 14, False), (3068, 13, 0, 15, False), (3069, 13, 0, 16, False), (4092, 14, 0, 17, False),
     (4093, 14, 0, 18, False), (8188, 15, 0, 19, False), (7, 3, 1, 1, False), (12, 6, 1, 2, False),
     (92, 8, 1, 3, False), (125, 9, 1, 4, False), (380, 10, 1, 5, False), (764, 11, 1, 6, False),
     (1021, 12, 1, 7, False), (3580, 13, 1, 8, False), (6140, 14, 1, 9, False), (6141, 14, 1, 10, False),
     (10, 4, 2, 1, False), (29, 7, 2, 2, False), (188, 9, 2, 3, False), (765, 11, 2, 4, False),
     (1532, 12, 2, 5, False), (7164, 14, 2, 6, False), (7165, 14, 2, 7, False), (5, 5, 3, 1, False),
     (93, 8, 3, 2, False), (381, 10, 3, 3, False), (1533, 12, 3, 4, False), (3581, 13, 3, 5, False),
     (7676, 14, 3, 6, False), (8189, 15, 3, 7, False), (8, 5, 4, 1, False), (108, 8, 4, 2, False),
     (892, 11, 4, 3, False), (3836, 13, 4, 4, False), (12284, 15, 4, 5, False), (9, 5, 5, 1, False),
     (189, 9, 5, 2, False), (893, 11, 5, 3, False), (3837, 13, 5, 4, False), (13, 6, 6, 1, False),
     (444, 10, 6, 2, False), (1788, 12, 6, 3, False), (7677, 14, 6, 4, False), (20, 6, 7, 1, False),
     (445, 10, 7, 2, False), (1789, 12, 7, 3, False), (12285, 15, 7, 4, False), (21, 6, 8, 1, False),
     (476, 10, 8, 2, False), (3964, 13, 8, 3, False), (44, 7, 9, 1, False), (477, 10, 9, 2, False),
     (7932, 14, 9, 3, False), (45, 7, 10, 1, False), (956, 11, 10, 2, False), (52, 7, 11, 1, False),
     (1916, 12, 11, 2, False), (109, 8, 12, 1, False), (3965, 13, 12, 2, False), (116, 8, 13, 1, False),
     (7933, 14, 13, 2, False), (117, 8, 14, 1, False), (8060, 14, 14, 2, False), (220, 9, 15, 1, False),
     (8061, 14, 15, 2, False), (221, 9, 16, 1, False), (8124, 14, 16, 2, False), (236, 9, 17, 1, False),
     (14332, 15, 17, 2, False), (492, 10, 18, 1, False), (493, 10, 19, 1, False), (500, 10, 20, 1, False),
     (957, 11, 21, 1, False), (988, 11, 22, 1, False), (989, 11, 23, 1, False), (1004, 11, 24, 1, False),
     (1005, 11, 25, 1, False), (1012, 11, 26, 1, False), (1917, 12, 27, 1, False), (1980, 12, 28, 1, False),
     (1981, 12, 29, 1, False), (4028, 13, 30, 1, False), (4029, 13, 31, 1, False), (4060, 13, 32, 1, False),
     (4061, 13, 33, 1, False), (8125, 14, 34, 1, False), (8156, 14, 35, 1, False), (8157, 14, 36, 1, False),
     (14333, 15, 37, 1, False), (15356, 15, 38, 1, False), (11, 4, 0, 1, True), (120, 8, 0, 2, True),
     (1013, 11, 0, 3, True), (4076, 13, 0, 4, True), (8172, 14, 0, 5, True), (18, 5, 1, 1, True),
     (237, 9, 1, 2, True), (2012, 12, 1, 3, True), (8173, 14, 1, 4, True), (15357, 15, 1, 5, True),
     (19, 5, 2, 1, True), (1016, 11, 2, 2, True), (15868, 15, 2, 3, True), (24, 6, 3, 1, True),
     (2013, 12, 3, 2, True), (25, 6, 4, 1, True), (2028, 12, 4, 2, True), (34, 6, 5, 1, True),
     (4077, 13, 5, 2, True), (35, 6, 6, 1, True), (4084, 13, 6, 2, True), (53, 7, 7, 1, True),
     (4085, 13, 7, 2, True), (56, 7, 8, 1, True), (4088, 13, 8, 2, True), (57, 7, 9, 1, True),
     (4089, 13, 9, 2, True), (66, 7, 10, 1, True), (8180, 14, 10, 2, True), (67, 7, 11, 1, True),
     (8181, 14, 11, 2, True), (121, 8, 12, 1, True), (8184, 14, 12, 2, True), (130, 8, 13, 1, True),
     (15869, 15, 13, 2, True), (131, 8, 14, 1, True), (244, 9, 15, 1, True), (245, 9, 16, 1, True),
     (248, 9, 17, 1, True), (249, 9, 18, 1, True), (258, 9, 19, 1, True), (259, 9, 20, 1, True),
     (501, 10, 21, 1, True), (504, 10, 22, 1, True), (505, 10, 23, 1, True), (514, 10, 24, 1, True),
     (515, 10, 25, 1, True), (1017, 11, 26, 1, True), (1026, 11, 27, 1, True), (1027, 11, 28, 1, True),
     (2029, 12, 29, 1, True), (2036, 12, 30, 1, True), (2037, 12, 31, 1, True), (2040, 12, 32, 1, True),
     (2041, 12, 33, 1, True), (2050, 12, 34, 1, True), (2051, 12, 35, 1, True), (4098, 13, 36, 1, True),
     (4099, 13, 37, 1, True), (8185, 14, 38, 1, True), (8194, 14, 39, 1, True), (8195, 14, 40, 1, True),
     (16124, 15, 41, 1, True), (16125, 15, 42, 1, True), (16252, 15, 43, 1, True), (16253, 15, 44, 1, True),
     (0, 4, 0, 0, False)];

   --  The reversible codes for intra blocks.
   Reversible_Intra_Events : constant Event_List :=
     [(6, 3, 0, 1, False), (7, 3, 0, 2, False), (10, 4, 0, 3, False), (9, 5, 0, 4, False), (20, 6, 0, 5, False),
     (21, 6, 0, 6, False), (52, 7, 0, 7, False), (116, 8, 0, 8, False), (117, 8, 0, 9, False),
     (221, 9, 0, 10, False), (236, 9, 0, 11, False), (492, 10, 0, 12, False), (493, 10, 0, 13, False),
     (500, 10, 0, 14, False), (1004, 11, 0, 15, False), (1005, 11, 0, 16, False), (1012, 11, 0, 17, False),
     (1917, 12, 0, 18, False), (1980, 12, 0, 19, False), (4029, 13, 0, 20, False), (4060, 13, 0, 21, False),
     (1981, 12, 0, 22, False), (4061, 13, 0, 23, False), (8125, 14, 0, 24, False), (8156, 14, 0, 25, False),
     (8157, 14, 0, 26, False), (8188, 15, 0, 27, False), (1, 4, 1, 1, False), (8, 5, 1, 2, False),
     (45, 7, 1, 3, False), (108, 8, 1, 4, False), (109, 8, 1, 5, False), (220, 9, 1, 6, False),
     (477, 10, 1, 7, False), (988, 11, 1, 8, False), (989, 11, 1, 9, False), (1916, 12, 1, 10, False),
     (4028, 13, 1, 11, False), (8061, 14, 1, 12, False), (8124, 14, 1, 13, False), (4, 5, 2, 1, False),
     (44, 7, 2, 2, False), (188, 9, 2, 3, False), (476, 10, 2, 4, False), (956, 11, 2, 5, False),
     (957, 11, 2, 6, False), (3837, 13, 2, 7, False), (3964, 13, 2, 8, False), (3965, 13, 2, 9, False),
     (7933, 14, 2, 10, False), (8060, 14, 2, 11, False), (5, 5, 3, 1, False), (92, 8, 3, 2, False),
     (189, 9, 3, 3, False), (893, 11, 3, 4, False), (1788, 12, 3, 5, False), (3836, 13, 3, 6, False),
     (7677, 14, 3, 7, False), (7932, 14, 3, 8, False), (8189, 15, 3, 9, False), (12, 6, 4, 1, False),
     (93, 8, 4, 2, False), (445, 10, 4, 3, False), (1021, 12, 4, 4, False), (1789, 12, 4, 5, False),
     (7165, 14, 4, 6, False), (13, 6, 5, 1, False), (125, 9, 5, 2, False), (764, 11, 5, 3, False),
     (1532, 12, 5, 4, False), (7164, 14, 5, 5, False), (7676, 14, 5, 6, False), (28, 7, 6, 1, False),
     (380, 10, 6, 2, False), (765, 11, 6, 3, False), (1533, 12, 6, 4, False), (12284, 15, 6, 5, False),
     (29, 7, 7, 1, False), (381, 10, 7, 2, False), (892, 11, 7, 3, False), (3581, 13, 7, 4, False),
     (12285, 15, 7, 5, False), (60, 8, 8, 1, False), (444, 10, 8, 2, False), (3069, 13, 8, 3, False),
     (6141, 14, 8, 4, False), (61, 8, 9, 1, False), (509, 11, 9, 2, False), (3580, 13, 9, 3, False),
     (14332, 15, 9, 4, False), (124, 9, 10, 1, False), (1020, 12, 10, 2, False), (252, 10, 11, 1, False),
     (3068, 13, 11, 2, False), (253, 10, 12, 1, False), (14333, 15, 12, 2, False), (508, 11, 13, 1, False),
     (2044, 13, 14, 1, False), (2045, 13, 15, 1, False), (4092, 14, 16, 1, False), (4093, 14, 17, 1, False),
     (6140, 14, 18, 1, False), (15356, 15, 19, 1, False), (11, 4, 0, 1, True), (120, 8, 0, 2, True),
     (1013, 11, 0, 3, True), (4076, 13, 0, 4, True), (8172, 14, 0, 5, True), (18, 5, 1, 1, True),
     (237, 9, 1, 2, True), (2012, 12, 1, 3, True), (8173, 14, 1, 4, True), (15357, 15, 1, 5, True),
     (19, 5, 2, 1, True), (1016, 11, 2, 2, True), (15868, 15, 2, 3, True), (24, 6, 3, 1, True),
     (2013, 12, 3, 2, True), (25, 6, 4, 1, True), (2028, 12, 4, 2, True), (34, 6, 5, 1, True),
     (4077, 13, 5, 2, True), (35, 6, 6, 1, True), (4084, 13, 6, 2, True), (53, 7, 7, 1, True),
     (4085, 13, 7, 2, True), (56, 7, 8, 1, True), (4088, 13, 8, 2, True), (57, 7, 9, 1, True),
     (4089, 13, 9, 2, True), (66, 7, 10, 1, True), (8180, 14, 10, 2, True), (67, 7, 11, 1, True),
     (8181, 14, 11, 2, True), (121, 8, 12, 1, True), (8184, 14, 12, 2, True), (130, 8, 13, 1, True),
     (15869, 15, 13, 2, True), (131, 8, 14, 1, True), (244, 9, 15, 1, True), (245, 9, 16, 1, True),
     (248, 9, 17, 1, True), (249, 9, 18, 1, True), (258, 9, 19, 1, True), (259, 9, 20, 1, True),
     (501, 10, 21, 1, True), (504, 10, 22, 1, True), (505, 10, 23, 1, True), (514, 10, 24, 1, True),
     (515, 10, 25, 1, True), (1017, 11, 26, 1, True), (1026, 11, 27, 1, True), (1027, 11, 28, 1, True),
     (2029, 12, 29, 1, True), (2036, 12, 30, 1, True), (2037, 12, 31, 1, True), (2040, 12, 32, 1, True),
     (2041, 12, 33, 1, True), (2050, 12, 34, 1, True), (2051, 12, 35, 1, True), (4098, 13, 36, 1, True),
     (4099, 13, 37, 1, True), (8185, 14, 38, 1, True), (8194, 14, 39, 1, True), (8195, 14, 40, 1, True),
     (16124, 15, 41, 1, True), (16125, 15, 42, 1, True), (16252, 15, 43, 1, True), (16253, 15, 44, 1, True),
     (0, 4, 0, 0, False)];

   --  The place in raster order of each coefficient.
   Zigzag_Scan : constant Scan_Table :=
     [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14,
     21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60,
     61, 54, 47, 55, 62, 63];

   --  Alternate horizontal scan.
   Horizontal_Scan : constant Scan_Table :=
     [0, 1, 2, 3, 8, 9, 16, 17, 10, 11, 4, 5, 6, 7, 15, 14, 13, 12, 19, 18, 24, 25, 32, 33, 26, 27, 20, 21, 22, 23,
     28, 29, 30, 31, 34, 35, 40, 41, 48, 49, 42, 43, 36, 37, 38, 39, 44, 45, 46, 47, 50, 51, 56, 57, 58, 59, 52, 53,
     54, 55, 60, 61, 62, 63];

   --  Alternate vertical scan.
   Vertical_Scan : constant Scan_Table :=
     [0, 8, 16, 24, 1, 9, 2, 10, 17, 25, 32, 40, 48, 56, 57, 49, 41, 33, 26, 18, 3, 11, 4, 12, 19, 27, 34, 42, 50,
     58, 35, 43, 51, 59, 20, 28, 5, 13, 6, 14, 21, 29, 36, 44, 52, 60, 37, 45, 53, 61, 22, 30, 7, 15, 23, 31, 38,
     46, 54, 62, 39, 47, 55, 63];

   --  The matrices of the MPEG quantization, in raster order.
   Default_Intra_Matrix : constant Weight_Matrix :=
     [8, 17, 18, 19, 21, 23, 25, 27, 17, 18, 19, 21, 23, 25, 27, 28, 20, 21, 22, 23, 24, 26, 28, 30, 21, 22, 23, 24,
     26, 28, 30, 32, 22, 23, 24, 26, 28, 30, 32, 35, 23, 24, 26, 28, 30, 32, 35, 38, 25, 26, 28, 30, 32, 35, 38, 41,
     27, 28, 30, 32, 35, 38, 41, 45];

   --  The same for inter blocks.
   Default_Inter_Matrix : constant Weight_Matrix :=
     [16, 17, 18, 19, 20, 21, 22, 23, 17, 18, 19, 20, 21, 22, 23, 24, 18, 19, 20, 21, 22, 23, 24, 25, 19, 20, 21, 22,
     23, 24, 26, 27, 20, 21, 22, 23, 25, 26, 27, 28, 21, 22, 23, 24, 26, 27, 28, 30, 22, 23, 24, 26, 27, 28, 30, 31,
     23, 24, 25, 27, 28, 30, 31, 33];

   --  dc_scaler for luma, by quantizer.
   Luma_DC_Scale : constant Quantizer_Table :=
     [0, 8, 8, 8, 8, 10, 12, 14, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 34, 36, 38, 40,
     42, 44, 46];

   --  dc_scaler for chroma.
   Chroma_DC_Scale : constant Quantizer_Table :=
     [0, 8, 8, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15, 16, 16, 17, 17, 18, 18, 19, 20, 21, 22,
     23, 24, 25];

   ---------------------------------------------------------------------------------------------------------------
   --  Lookup tables.

   type Symbol_Entry is record
      Symbol : Unsigned_8 := 0;
      Length : Unsigned_8 := 0;
   end record;
   type Symbol_Lookup is array (Unsigned_32 range <>) of Symbol_Entry;

   Intra_Type_Lookup   : Symbol_Lookup (0 .. 2 ** 9 - 1);
   Inter_Type_Lookup   : Symbol_Lookup (0 .. 2 ** 13 - 1);
   Pattern_Lookup      : Symbol_Lookup (0 .. 2 ** 6 - 1);
   Vector_Lookup       : Symbol_Lookup (0 .. 2 ** 12 - 1);
   Luma_Size_Lookup    : Symbol_Lookup (0 .. 2 ** 11 - 1);
   Chroma_Size_Lookup  : Symbol_Lookup (0 .. 2 ** 12 - 1);

   type Event_Entry is record
      Run    : Unsigned_8 := 0;
      Level  : Unsigned_8 := 0;
      Length : Unsigned_8 := 0;
      Last   : Boolean := False;
   end record;
   type Event_Lookup is array (Unsigned_32 range <>) of Event_Entry;

   --  The largest level that has a code, by last and run, and the longest run, by last and level; both serve the
   --  escape codes.
   type Limit_Table is array (Boolean, Block_Position) of Natural range 0 .. 63;

   type Event_Table (Top : Unsigned_32) is record
      Codes     : Event_Lookup (0 .. Top);
      Max_Level : Limit_Table := [others => [others => 0]];
      Max_Run   : Limit_Table := [others => [others => 0]];
   end record;

   Inter_Table            : Event_Table (2 ** 12 - 1);
   Intra_Table            : Event_Table (2 ** 12 - 1);
   Advanced_Table         : Event_Table (2 ** 12 - 1);
   Reversible_Inter_Table : Event_Table (2 ** 15 - 1);
   Reversible_Intra_Table : Event_Table (2 ** 15 - 1);

   --  Fill the entries of every bit pattern of Bits bits that starts with a code.
   procedure Fill (Target : in out Event_Table; Events : Event_List; Bits : Positive);

end Videolib.Internal.Codecs.MPEG4_Tables;

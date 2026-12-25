--  @summary
--  The external conformance corpora: where they come from and the digest of every file.
--  @description
--  The corpora are never committed (docs/TESTING.md). fetch_vectors clones each one at its pinned commit into
--  tests/fixtures/external and checks every file against the MD5 digests below; the conformance tests check
--  them again before trusting a file.
package Videolib_Fixtures.External is

   --  One file of a corpus.
   --  @field Name The file name.
   --  @field Digest The MD5 of the file, lower-case hexadecimal.
   type Name_Access is access constant String;

   type Corpus_File is record
      Name   : Name_Access;
      Digest : String (1 .. 32);
   end record;

   type Corpus_Files is array (Positive range <>) of Corpus_File;

   --  The WebM project's VP8 test vectors: per-frame MD5 digests of the decoder output for each stream.
   VP8_Repository : constant String := "https://chromium.googlesource.com/webm/vp8-test-vectors";
   VP8_Commit     : constant String := "8afcf0579a9d5221ff892dd197af21ac3d56962d";
   VP8_Directory  : constant String := "vp8-test-vectors";

   VP8_Files : constant Corpus_Files :=
     [(new String'("vp80-00-comprehensive-001.ivf"), "5db435f13b5c35004f51307aee1074eb"),
      (new String'("vp80-00-comprehensive-001.ivf.md5"), "9143ba34c26ffa4ce9868218e42b5e02"),
      (new String'("vp80-00-comprehensive-002.ivf"), "75a157f300b584473a882341ee01c49e"),
      (new String'("vp80-00-comprehensive-002.ivf.md5"), "94b9339667cdb691d211fe96f9d0a74c"),
      (new String'("vp80-00-comprehensive-003.ivf"), "d27546ff4e0ac0fabccd35ada8ae8097"),
      (new String'("vp80-00-comprehensive-003.ivf.md5"), "4f55104044f459ff7c0cd2d5085d33fe"),
      (new String'("vp80-00-comprehensive-004.ivf"), "e50def0f2a86f232fe04be70f5b8cd7f"),
      (new String'("vp80-00-comprehensive-004.ivf.md5"), "e5e8edbf620e38565b5591fa87d04588"),
      (new String'("vp80-00-comprehensive-005.ivf"), "763ac10a8f18859e3f3b1c59e039ddbc"),
      (new String'("vp80-00-comprehensive-005.ivf.md5"), "c0eb1dce094e0552fe150f384deaa66c"),
      (new String'("vp80-00-comprehensive-006.ivf"), "bc44062a750e4aef0a1d102c68310c7e"),
      (new String'("vp80-00-comprehensive-006.ivf.md5"), "de3bea4fb062615312a16b90f07c3d8c"),
      (new String'("vp80-00-comprehensive-007.ivf"), "53454591d2f0fd0b5c5752e0a2d8df05"),
      (new String'("vp80-00-comprehensive-007.ivf.md5"), "0981e715d991bb6b06ff0c3df445b365"),
      (new String'("vp80-00-comprehensive-008.ivf"), "c420cdaceabdca4eb84b8840fda011e0"),
      (new String'("vp80-00-comprehensive-008.ivf.md5"), "664b462b7fbd431a0d59f1a56946b384"),
      (new String'("vp80-00-comprehensive-009.ivf"), "63b3efb510a2eb77e2a1d032e3d5f923"),
      (new String'("vp80-00-comprehensive-009.ivf.md5"), "cd067419b93aa4504e68a662db7e1829"),
      (new String'("vp80-00-comprehensive-010.ivf"), "6891ba00dceca891de112007da10b11d"),
      (new String'("vp80-00-comprehensive-010.ivf.md5"), "dc40ebaba2afadfceea8c6b851f387ef"),
      (new String'("vp80-00-comprehensive-011.ivf"), "5a61cb69a0fe5177b499a6a651297e92"),
      (new String'("vp80-00-comprehensive-011.ivf.md5"), "7402787e743cca356df2996874f39dd7"),
      (new String'("vp80-00-comprehensive-012.ivf"), "a37ce859bd408e055e258b83af10bb08"),
      (new String'("vp80-00-comprehensive-012.ivf.md5"), "efc6a5133707e0da510027b62ada5fa8"),
      (new String'("vp80-00-comprehensive-013.ivf"), "4a6df6888e585997e0d90f0476f51d93"),
      (new String'("vp80-00-comprehensive-013.ivf.md5"), "9300d753190a1238367e4806bd6354eb"),
      (new String'("vp80-00-comprehensive-014.ivf"), "a759db5460ccb8bdb333d0a7d1faa485"),
      (new String'("vp80-00-comprehensive-014.ivf.md5"), "17569823bbb910a404f5b4dac78d6359"),
      (new String'("vp80-00-comprehensive-015.ivf"), "1a2c1d7e8dde1cc5ad4a3a4bda4d10d7"),
      (new String'("vp80-00-comprehensive-015.ivf.md5"), "e44a95ff76c8747c71242e695783e146"),
      (new String'("vp80-00-comprehensive-016.ivf"), "7928d7b875c09146c5bf411f8fd07883"),
      (new String'("vp80-00-comprehensive-016.ivf.md5"), "30b1e298443c10d0d5cbacf2cff1c169"),
      (new String'("vp80-00-comprehensive-017.ivf"), "43845635a9e16d9c8ff603b7bd01aa96"),
      (new String'("vp80-00-comprehensive-017.ivf.md5"), "a339b91478389ec36de09d4e5d694f62"),
      (new String'("vp80-00-comprehensive-018.ivf"), "e53d788311a24aab96ffa5c501120cf6"),
      (new String'("vp80-00-comprehensive-018.ivf.md5"), "04ce0ee983b7f9243a936beffc1eac90"),
      (new String'("vp80-01-intra-1400.ivf"), "7b46e6afe9dd35c39478958794e9f3e7"),
      (new String'("vp80-01-intra-1400.ivf.md5"), "20df8166d1acc11e719799eaec6c25c9"),
      (new String'("vp80-01-intra-1411.ivf"), "21117d25f5a0603a112ff7ad3811962d"),
      (new String'("vp80-01-intra-1411.ivf.md5"), "3225776eb2213222bf660390d969ca02"),
      (new String'("vp80-01-intra-1416.ivf"), "3e386993b4d6ad18e9e00ba50d4419ea"),
      (new String'("vp80-01-intra-1416.ivf.md5"), "dba0b63ab92d47f7c49b48fd06fc7b1e"),
      (new String'("vp80-01-intra-1417.ivf"), "babcde452fc9d4f3a23f41fd83f2ebdd"),
      (new String'("vp80-01-intra-1417.ivf.md5"), "286ff88b3f1b0c923642702bd676381e"),
      (new String'("vp80-02-inter-1402.ivf"), "53193b6135c96aeed8c28dc7948a20f1"),
      (new String'("vp80-02-inter-1402.ivf.md5"), "fea96e0dbd3ace241e9ba6d3f523cd19"),
      (new String'("vp80-02-inter-1412.ivf"), "7a4fc994d3597f5b959b1303cbe97dea"),
      (new String'("vp80-02-inter-1412.ivf.md5"), "db985b2719a8d3359619e23f0d9f0e48"),
      (new String'("vp80-02-inter-1418.ivf"), "4e088375a56171d20e1b190d00081ef4"),
      (new String'("vp80-02-inter-1418.ivf.md5"), "ab7cf62e1b34f65372bb751c14f43b1d"),
      (new String'("vp80-02-inter-1424.ivf"), "98dca7dec929dbb988a08a1b5d6f0448"),
      (new String'("vp80-02-inter-1424.ivf.md5"), "09b2fe87d309db0204cbea0b3d64b949"),
      (new String'("vp80-03-segmentation-01.ivf"), "8e56151345371043f8a2589209102ad2"),
      (new String'("vp80-03-segmentation-01.ivf.md5"), "19570d57f69960afa92d8ef38cf010c8"),
      (new String'("vp80-03-segmentation-02.ivf"), "f9d534180226c8ee224fb32f18800734"),
      (new String'("vp80-03-segmentation-02.ivf.md5"), "c4d7d5ee7909c545eda1952f997fefeb"),
      (new String'("vp80-03-segmentation-03.ivf"), "59b799baa6e3e91c7c79601b9598d8a5"),
      (new String'("vp80-03-segmentation-03.ivf.md5"), "92b4453d869480fb8a6588bd29fb66ee"),
      (new String'("vp80-03-segmentation-04.ivf"), "b7fab93dcfcc2fa74856b04fa1a563c8"),
      (new String'("vp80-03-segmentation-04.ivf.md5"), "a4d04ddecc16569cbf739a1efbc684a5"),
      (new String'("vp80-03-segmentation-1401.ivf"), "8b2a927d3a27c3b92b592c216766b6c8"),
      (new String'("vp80-03-segmentation-1401.ivf.md5"), "8e49a9bb240cc8832d0c96fab5abbc85"),
      (new String'("vp80-03-segmentation-1403.ivf"), "c9bbca64ae09624baa9bb6d34eeb9bef"),
      (new String'("vp80-03-segmentation-1403.ivf.md5"), "e561b39aaf18fbaba5aa7a46e4add9d0"),
      (new String'("vp80-03-segmentation-1407.ivf"), "99fc581ea8818d57e678df17d164bd3d"),
      (new String'("vp80-03-segmentation-1407.ivf.md5"), "6c8a1c44935f162e55fdbe6d3da7559c"),
      (new String'("vp80-03-segmentation-1408.ivf"), "96a83d30201582d5ea6b8894c50bd1a8"),
      (new String'("vp80-03-segmentation-1408.ivf.md5"), "741370deb6cb334592f190b98b7c720e"),
      (new String'("vp80-03-segmentation-1409.ivf"), "219ee70591ff0cfdfc6461f1ec533f05"),
      (new String'("vp80-03-segmentation-1409.ivf.md5"), "66ea2d0f5b24539c25dc57a33370f99c"),
      (new String'("vp80-03-segmentation-1410.ivf"), "e0d0ff4ab6327ca8e4b9b2a34d3a050e"),
      (new String'("vp80-03-segmentation-1410.ivf.md5"), "326bdbcaa410b6413815ad1c79697183"),
      (new String'("vp80-03-segmentation-1413.ivf"), "f30ee6207ccc47f7242c86746bb7f954"),
      (new String'("vp80-03-segmentation-1413.ivf.md5"), "1ea20f7f5d29a507be19830b85e0fc27"),
      (new String'("vp80-03-segmentation-1414.ivf"), "b1773331e882289631f75931bcacc644"),
      (new String'("vp80-03-segmentation-1414.ivf.md5"), "35da0925c088de46be614d73b65b36d0"),
      (new String'("vp80-03-segmentation-1415.ivf"), "6b6cb722e80e0ea87e89b80d9217e17d"),
      (new String'("vp80-03-segmentation-1415.ivf.md5"), "2643dc06b6fe6ae482a506e1ad70ae13"),
      (new String'("vp80-03-segmentation-1425.ivf"), "ba633f3350d266dd54d9f31e28a56637"),
      (new String'("vp80-03-segmentation-1425.ivf.md5"), "17f619233cd43a2e5e2c33b9a368f1cf"),
      (new String'("vp80-03-segmentation-1426.ivf"), "78412f91a3bba9f60d8b65af0f06358e"),
      (new String'("vp80-03-segmentation-1426.ivf.md5"), "34331d6b28a70309b6156f3ef496e887"),
      (new String'("vp80-03-segmentation-1427.ivf"), "84bccd906ffd94f810e99faa57f4cbdf"),
      (new String'("vp80-03-segmentation-1427.ivf.md5"), "ee14eae0fe65f7df99186c8363aebff9"),
      (new String'("vp80-03-segmentation-1432.ivf"), "22e91565f27f7ef2183ceb8432b99bbc"),
      (new String'("vp80-03-segmentation-1432.ivf.md5"), "bb5923b6d75b3fd35c9decac19c6ab25"),
      (new String'("vp80-03-segmentation-1435.ivf"), "a55fa0b322b4cc53fa2187e4416a9406"),
      (new String'("vp80-03-segmentation-1435.ivf.md5"), "e25f2402335a36b9c1ba61be4a96ed88"),
      (new String'("vp80-03-segmentation-1436.ivf"), "9061775e2d282e947c105575a8523a6e"),
      (new String'("vp80-03-segmentation-1436.ivf.md5"), "261ff803a72d25f942c6f819b9493358"),
      (new String'("vp80-03-segmentation-1437.ivf"), "3bd9faad1398ed6a135ae4d9792ad3f0"),
      (new String'("vp80-03-segmentation-1437.ivf.md5"), "11f53ced192d8248a9b356000e41445e"),
      (new String'("vp80-03-segmentation-1441.ivf"), "e36b42aed811748dba952c3bd5f52d38"),
      (new String'("vp80-03-segmentation-1441.ivf.md5"), "5b5c8b3b899d52a758268bbb6edabb81"),
      (new String'("vp80-03-segmentation-1442.ivf"), "425f9c67113d1290134c07e8f5d77e87"),
      (new String'("vp80-03-segmentation-1442.ivf.md5"), "f95e15f8c2b0c61bf694f2eb25679f6c"),
      (new String'("vp80-04-partitions-1404.ivf"), "c43e6cef11aca52580a27908028b3186"),
      (new String'("vp80-04-partitions-1404.ivf.md5"), "359510c14c7aa3e0e6c24912ab6f64f0"),
      (new String'("vp80-04-partitions-1405.ivf"), "646fdff5ba88ed22ffb735971105769b"),
      (new String'("vp80-04-partitions-1405.ivf.md5"), "05ad778b3f2897e01063063a1f3c1dd6"),
      (new String'("vp80-04-partitions-1406.ivf"), "0cf98a4716f3357e9297dea66014b6e2"),
      (new String'("vp80-04-partitions-1406.ivf.md5"), "e4e1b5c0e20c489368828ebe7d10001d"),
      (new String'("vp80-05-sharpness-1428.ivf"), "a31daf9ab103d25c73257646e2c08ce5"),
      (new String'("vp80-05-sharpness-1428.ivf.md5"), "b81f20b5d3c7fac33c5751127b82bdef"),
      (new String'("vp80-05-sharpness-1429.ivf"), "b8efcf9e7a79fe2a35eb626b3771e8c8"),
      (new String'("vp80-05-sharpness-1429.ivf.md5"), "37149abee2964e6941e30d486b2d727f"),
      (new String'("vp80-05-sharpness-1430.ivf"), "3de8f47c2a674849ad9cdc2ab1ca3d78"),
      (new String'("vp80-05-sharpness-1430.ivf.md5"), "731848f035045561cdd4e7f8c33bbd70"),
      (new String'("vp80-05-sharpness-1431.ivf"), "79836e920d59aad1eb0bce436c3b59f0"),
      (new String'("vp80-05-sharpness-1431.ivf.md5"), "cdc5290ad386c9e7a5750f3625c6a9d7"),
      (new String'("vp80-05-sharpness-1433.ivf"), "a38497d6f3ffd41e7721206606045a52"),
      (new String'("vp80-05-sharpness-1433.ivf.md5"), "634286684d60dff454eb9c0d530172a2"),
      (new String'("vp80-05-sharpness-1434.ivf"), "fc477d6568fe5e883770bdf4985ee6bb"),
      (new String'("vp80-05-sharpness-1434.ivf.md5"), "116551d1b2ef40a14ab5fdcda777a72b"),
      (new String'("vp80-05-sharpness-1438.ivf"), "b16e8be2a0737fc4909e6d33894c9ab3"),
      (new String'("vp80-05-sharpness-1438.ivf.md5"), "909170deaf86c8eda066a7942c42605a"),
      (new String'("vp80-05-sharpness-1439.ivf"), "7cd82c16a2067d2e5e237915279136a2"),
      (new String'("vp80-05-sharpness-1439.ivf.md5"), "42fa1c2c48df4081743af8efc9114357"),
      (new String'("vp80-05-sharpness-1440.ivf"), "ec279fb33c49e3f1fc15682bc0e856e4"),
      (new String'("vp80-05-sharpness-1440.ivf.md5"), "482a2d2f93f529fa81bb95c5f76bfa1e"),
      (new String'("vp80-05-sharpness-1443.ivf"), "0f487aa71d618885ffc9c939fee8a644"),
      (new String'("vp80-05-sharpness-1443.ivf.md5"), "0c19a8169b4d201db364710dc17ab3cf")];

   --  Check a corpus directory.
   --  @param Directory The directory holding the files.
   --  @param Files The expected files.
   --  @return "" when every file exists with its digest; otherwise the first few missing or differing names.
   function Mismatches (Directory : String; Files : Corpus_Files) return String;

end Videolib_Fixtures.External;

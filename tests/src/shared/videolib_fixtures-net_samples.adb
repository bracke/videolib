package body Videolib_Fixtures.Net_Samples is

   type Text is not null access constant String;

   --  Allocated once, for the table below.
   function S (Value : String) return Text is (new String'(Value));

   Table : constant Folder_List :=
     [(S ("files"), S ("47892a19142ef12811102bb138ca0d808704f9413de419a46e1cd64cd934c788")),
      (S ("hls_ts"), S ("0248bf8dedc494d01e558576f4e9918fb0ca8ce0ed531afa61f3bc508e23c1ea")),
      (S ("hls_split"), S ("706e4f4656599edca2ea3409e7d3ab6313cee16741c47072b8cf7a6d1ae0be4e")),
      (S ("dash_template"), S ("42dc8cfd7eb134bd3cfbbce4ebcedc2575b4e5376b55089ae62e25017828f99f")),
      (S ("dash_timeline"), S ("f3279344cc0d79bafff0fbfac784c23069b67894339ded3f40e2b0c3ad63806a")),
      (S ("dash_list"), S ("aceb45d7136a1249f8c3c22c3d7bde802ba2c9aa8ee45e2e02cc0b40dde8a450")),
      (S ("dash_webm"), S ("a9ff4949659df3302b52c397dca56d2fe78a873517606ec88bfc4d378924e1fc")),
      (S ("rtp"), S ("e86009c75a3e2b55619011237c096b33125a49f68c07bbda1851837574fb1a15"))];

   function Folders return Folder_List is (Table);

end Videolib_Fixtures.Net_Samples;

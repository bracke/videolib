--  @summary
--  The probabilities of VP9 from frame to frame: loading, resetting and adapting them to what was counted (sections
--  7.1.2 and 8.4).
private package Videolib.Internal.Codecs.VP9.Adaptation is

   --  The probabilities, filter deltas and segments that a decoder starts from.
   procedure Setup_Past_Independence (Codec : in out VP9_Decoder);

   --  load_probs: everything but the transform size and skip probabilities.
   procedure Load_Probs (Codec : in out VP9_Decoder; Index : Natural);

   --  load_probs2: the transform size and skip probabilities.
   procedure Load_Probs2 (Codec : in out VP9_Decoder; Index : Natural);

   --  Move Codec.Probs towards Codec.Counts: those of coefficients (section 8.4.3) and the others (section 8.4.4).
   procedure Adapt_Coef_Probs (Codec : in out VP9_Decoder);
   procedure Adapt_Noncoef_Probs (Codec : in out VP9_Decoder);

   --  Add the symbol counts of one tile context to the frame's (section 8.4.2: counts are sums over every
   --  tile, so the order of the parts does not matter).
   procedure Add_Counts (Into : in out Symbol_Counts; From : Symbol_Counts);

end Videolib.Internal.Codecs.VP9.Adaptation;

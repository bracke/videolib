# SPARK

## Proof scope

| Unit | Mode | What is proved |
|---|---|---|
| `Videolib.Internal.Checked` | SPARK, spec and body | absence of run-time errors (level 2) in checked addition and multiplication and in the 256-bit multiply-divide used by exact time rescaling |
| `Videolib.Internal.Ebml` | SPARK, spec and body except `Float_Value` | absence of run-time errors (level 2) in VINT length, ID and size decoding, including the bounds of every array access for arrays with any index range, and the postcondition `Vint_Length'Result <= 8` |

`Float_Value` reinterprets IEEE 754 bit patterns through `Unchecked_Conversion` and checks `'Valid`; it is
outside SPARK (`SPARK_Mode => Off`) and covered by tests instead.

The rest of the library is Ada with all run-time checks enabled in every build mode; tests and fuzzing cover
it. Units are added to the proof scope when they hold arithmetic that malformed input reaches directly
(candidates: the bit reader, plane geometry, and the lacing and box-size arithmetic of Matroska and MP4).

## Running

```
systemd-run --user --scope -q -p MemoryMax=18G -p MemorySwapMax=0 \
  alr exec -- gnatprove -P videolib.gpr -j4 --level=2 --checks-as-errors=on --warnings=error \
  -u videolib-internal-checked.adb -u videolib-internal-ebml.adb
```

Never use `-j0` on the development machine. `check_all` runs the same command (lane "M1-04 SPARK proof").

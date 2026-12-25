# Benchmarks

`tools/bin/benchmark_video [--repeat N]` decodes every catalogue fixture N times (open, read every packet,
decode, drain) and prints frames per second and input megabytes per second. It is for comparing changes on
one machine; milestone M18 sets the performance targets.

## Reference run

2026-12-25, AMD Ryzen 7 7840U, Linux, validation build (`-O1`, all checks on), `--repeat 20`:

| Fixture | Frames | Seconds | Frames/s | MB/s |
|---|---|---|---|---|
| y4m_bars_420_32x24.y4m | 200 | 0.000458939 | 435788 | 506 |
| y4m_gradient_444_16x16.y4m | 160 | 0.000337404 | 474209 | 369 |
| y4m_block_422_33x17.y4m | 240 | 0.000506897 | 473469 | 543 |
| y4m_mono_1x1.y4m | 60 | 0.000170696 | 351502 | 6 |
| y4m_ntsc_420_64x48.y4m | 600 | 0.001363572 | 440021 | 2031 |
| y4m_fullrange_420_8x6.y4m | 40 | 0.000147162 | 271809 | 30 |
| y4m_block_420_320x240.y4m | 400 | 0.006388784 | 62610 | 7213 |

Raw decode is a row copy into 16-byte aligned frames; at these sizes the cost is dominated by per-frame
allocation and bookkeeping, not by bytes.

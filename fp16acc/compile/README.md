# fp16acc/compile: program image, schedule, machine, bench vectors

The compile side of the binary16-activation accelerator.  The golden model (`fp16acc.net.Golden`, `fp16acc.arith`,
`fp16acc.conv`) is the reference; everything here imports it.  The RTL (sequencer, memories, core) is tested against
the schedule and the vectors produced here.

```
python3 -m fp16acc.compile.export   CKPT OUT [--images 60 0 61]   # bench vectors (VAL images), OUT outside the repo
python3 -m fp16acc.compile.selftest CKPT [--images ...] [--dir D] [-k NAME]
```
CPU only.  Images are always VALIDATION images (`qc18b.data.split`: the held-out 5 000 images of the CIFAR-100 train
file); the only image loader of the package is `verify.val_images`, which calls `split` and nothing else, so the
test file is never opened.

## Modules

| module | job |
|---|---|
| `layout.py` | bit formats of the host port, descriptor, weight / parameter / FC words, map words; field-width asserts |
| `program.py` | `Golden` -> 20 descriptors + host-write list (everything but the image); image -> 1 024 image writes |
| `schedule.py` | descriptors (read back from the LAYER writes) -> the command stream, one record per active cycle; cycles, timeout |
| `machine.py` | host writes + schedule records -> ordered core map writes + 100 logits |
| `verify.py` | machine vs golden on one image (streaming write check, completeness, tag.last, logits, class); VAL loader |
| `textio.py` | the text formats below (write and parse) |
| `stats.py` | workload statistics (`prog/stats.txt`) |
| `export.py` | the exporter command |
| `faults.py` | seeded-fault hooks used only by the selftest |
| `selftest.py` | the tests |

## Host port and memories (what program.py writes and machine.py loads)

Host write = `(sel, addr, data)`, data up to 128 b, two's complement for signed fields.

| sel | memory | addr | data |
|---|---|---|---|
| 0 | layer table | `[4:0]` pass | descriptor, 49 b |
| 1 | weights | `[14:0]` word; word of (pass, r, g) = wbase + r G + g | `[71:0]`: code of block j = 3 kh + kw at `[8j+7:8j]`; 1x1 conv: slot 4 only |
| 2 | parameters | `[11:0]` = {word[9:0], slice[1:0]}; word of (pass, r) = pbase + r | `[111:0]`: channel 2 slice at `[55:0]`, 2 slice + 1 at `[111:56]`; channel entry `{gm[17:0], gs[5:0], h[31:0]}` |
| 3 | FC weights | `[12:0]` = {g[5:0], k[6:0]} | `[63:0]`: W8[k][8g + i] at `[8i+7:8i]` |
| 4 | FC bias | `[6:0]` = k | `[47:0]` = B[k] |
| 5 | image -> map R | `[9:0]` = {y[4:0], x[4:0]} | pixel (y, x): channel c at `[16c+15:16c]`, c = 3..7 are +0; lands at word y, column x |

Descriptor: `[14:0]` wbase, `[24:15]` pbase, `[30:25]` G-1 (G = Cin_pad / 8), `[36:31]` R-1 (R = Cout / 8),
`[38:37]` HL (input H = W = 4 << HL), `[39]` stride2, `[41:40]` src, `[43:42]` dst, `[45:44]` res, `[46]` res_en,
`[47]` relu, `[48]` last.  Map ids 0 X, 1 A2, 2 R.  Without residual, res = 0 (don't care).
Counts (asserted): 20 descriptors, 21 768 weight words, 600 parameter words (2 400 slice writes), 6 400 FC words,
100 biases = 30 688 host writes in prog.txt; 1 024 image writes per image.  Also asserted: every field width, gs 0..40,
2^16 <= |gm| < 2^17, W8 in [-127, 127], every map fits 256 words, src != dst, a residual pass has res != src, is never
stride 2 and its residual map has the output size; the last pass writes X of 4 x 4 x 512 (the head's input).

Map store: 3 maps x 256 words x 32 pixel columns x 8 binary16; word address g H + y (H of the map in that pass);
channel 8g + i of a word at `[16i +: 16]`.

## Schedule (schedule.py)

Pass D: H = W = 4 << HL, s = stride2, NT = 2 if W = 32 else 1, NP = min(W, 16), Hout = H >> s.  Groups: for y in
0, 1 + s, .. < H, for t < NT, for r < R; each GL = max(G, 16) cycles c, then one flush group of 16 cycles.
* chunk part (c < G): pe_valid, pe_first = (c == 0), rd_en, rd_map = src, rd_word[k] = (c H + y - 1 + k) mod 256,
  rd_rmask[k] = (0 <= y - 1 + k < H), rd_tile = t, rd_hl = HL, w_addr = wbase + r G + c.
* drain part (c < 16, every group but the first of the pass, flush included) for the previous group (y', t', r'):
  pe_capture = (c == 0), pe_shift = (c >= 1); ln_vld = (c < NP and (s == 0 or c even)) with tag = {last, dst,
  r' Hout + (y' >> s), (16 t' + c) >> s}, ln_relu, p_addr = pbase + r', and if res_en the residual pixel read
  (res, r' H + y', 16 t' + c); tag_last only on the last laned cycle of the flush group.
* a BARRIER marker after each pass, a HEAD marker after the last.

Active cycles per image = sum over passes of (groups x GL + 16) = **168 256** (stem 8 208, stage 1 32 832, stage 2
28 752, stage 3 32 848, stage 4 65 616).  `prog/timeout.txt` = 2 x (active cycles + 20 barriers x 256 + head 16 384)
= 379 520 (allowances `BARRIER_ALLOW`, `HEAD_ALLOW` in schedule.py; nothing is typed in the file).

## Files (textio.py; one record per line, no header)

| file | line |
|---|---|
| `prog/prog.txt`, `img<I>/img.txt` | `<sel dec> <addr hex, 4 digits> <data, 32 hex digits>` |
| `img<I>/writes.txt` | `<map dec> <word dec> <col dec> <data, 32 hex digits>` (%032x: channel 7 in the top digits), 76 800 lines in hardware order (pass > y > t > r > pixel) |
| `img<I>/logits.txt` | 100 signed decimal integers, class 0 first |
| `prog/timeout.txt` | one decimal integer |
| `prog/stats.txt` | workload table (human readable) |
| `prog/sched.txt` | 29 decimal integers separated by one space (below) |

sched.txt fields, in order (a SystemVerilog `$fscanf(fd, "%d %d ... %d\n", ...)` with 29 `%d` reads every line):
```
kind pas c  pe_valid pe_first  rd_en rd_map rd_word0 rd_word1 rd_word2 rd_rmask0 rd_rmask1 rd_rmask2 rd_tile rd_hl w_addr
pe_capture pe_shift ln_vld tag_last tag_map tag_word tag_col ln_relu p_addr  rs_en rs_map rs_word rs_col
```
kind 0 = an active cycle (c = cycle in the group), 1 = barrier after pass `pas`, 2 = head.  A field whose enable
(rd_en, pe_valid for w_addr, ln_vld for tag / ln_relu / p_addr, rs_en) is 0 is written as 0, as is every field of a
marker but kind and pas.  168 256 cycle lines + 20 barriers + 1 head per image; image independent.

## What the machine guarantees

* Its memories are filled ONLY by the host-write list (so a format error in program.py or a misread in the machine
  breaks the comparison); the schedule is generated from the descriptors in its own layer table.
* Map reads and masks literally as the chip: word addresses mod 256, +0 where the window row is masked or the map
  column 16 t + w - 1 lies outside 0 .. W-1; no clamping, no layer shape beyond the record.  Unwritten map words hold a
  NaN pattern, so a read of one corrupts the result.
* The PE column: 16 accumulators of 8 lanes, per chunk cycle block j = 3 kh + kw of the weight word on window
  (row kh, column p + kw), term (k, t) adds t fx(a[(i + k) mod 8]) to lane i (the 1-bit flow's `decode`, checked
  against `fp16acc.oracle.pe_lane`); capture / shift / PE 0 drain; lanes by `fp16acc.arith.lane`; head by
  `fp16acc.arith.head` on map X with the FC memory.
* verify: every write equals the golden trace at (pass, group, row, column) as it happens; each destination word
  written exactly once per pass; tag.last exactly on the final write of each pass; logits and class equal; the
  exporter also requires 0 saturations (golden and machine) and pairwise-distinct images and logits.

## What it does not model

Latencies (FETCH_LAT, PE, lane, write), the barrier length, the head's timing (only its result), the host port
handshake (st_idle, h_go) and the err port beyond the saturation count.  The lanes of one drain are evaluated as one
batch and written, in drain order, before the next capture or marker: a write latency below one group; the
selftest separately checks that no residual pixel is read after a write of that pixel in the same pass and that no
pass reads (window) a map it writes.

## Workload (prog/stats.txt, per image, head excluded)

Ternary MACs (active terms x 8 lanes x output pixels) 123 504 000; on non-padding taps 106 815 936; without the
stem's terms on the image's zero channels 122 976 640 = the `qc18b.opcount` term count (imported, printed next to it;
`qc18bacc.workload` reports the same quantity as exec MAC but needs CUDA and the 1-bit calibration, so it is not
called); MAC slots clocked (16 PEs x 144 x 135 680 chunk cycles) 312 606 720.

## Tests (selftest.py)

pe_table, program counts, file round trip (prog.txt / img.txt / sched.txt parsed back = in-memory memories and
records), schedule cycles / window hazard / residual order, machine == golden on each image, and the seeded faults of
`faults.py` (weight address r / g swapped, tap order transposed, stride-2 odd rows, window column offset by one,
residual from the wrong map, parameter slices reversed, mask replaced by clamping, first-group drain not suppressed),
each of which must make the machine disagree with the golden.

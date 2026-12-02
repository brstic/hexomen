# Hexomen benchmark report

Reproduce: `scripts/build.sh Release && scripts/benchmark.sh`. The benchmark mode is built into the app
(`-benchmarkFile`, `-benchmarkScan`, `-benchmarkOut`; source: `Sources/Hexomen/App/Benchmark.swift`).

## Environment

| Item | Value |
|---|---|
| Machine | Mac17,2, Apple M5, 16 GiB RAM |
| OS | macOS 27.2.1 |
| Storage | internal SSD (Apple Fabric), APFS, 35 GiB free |
| Build | Release (`-O`), universal binary, ad-hoc signed, hardened runtime |
| Files | 8 GiB sparse file (one byte `5A` at `0x100000010`); 1 GiB populated file from `/dev/urandom` |
| Cache state | warm: files created just before the runs; no cache purge (`purge` needs root) |
| Samples | 3 launches for the UI metrics; frame samples per run listed below; scan run once (run 3) |

## Method

* **Open → click**: time from `openDocument` to the first synchronous `display()` of the grid, then
  a synthetic `NSEvent` mouse down/up on byte `0x35` is dispatched through `NSWindow.sendEvent` and
  the grid is redrawn. The time includes document read, window creation and layout.
* **Frame time**: each sample scrolls to a row and then forces a synchronous `display()` of the grid,
  inside its own autorelease pool. This is the CPU cost of laying out and drawing one frame. It does not
  include compositor latency.
* **Memory**: `task_vm_info.phys_footprint` before opening, after opening, and after all scroll samples.
* **Exactness**: rows near EOF of the 8 GiB file are stepped one by one; the top row must equal the
  requested row exactly (Int64 row arithmetic).
* **Scan**: core APIs on a `PieceTable` over `FileByteSource` (1 MiB pages), warm.

## Targets vs. observed

| Metric | Target | Run 1 | Run 2 | Run 3 | Result |
|---|---|---|---|---|---|
| Open → first display (8 GiB sparse) | — | 184 ms | 170 ms | 174 ms | |
| Open → click handled + redrawn | ≤ 1 s | 196 ms | 181 ms | 187 ms | ✅ |
| Sequential row scroll, p95 frame (n=1500) | < 16.7 ms | 5.91 ms | 5.81 ms | 5.50 ms | ✅ |
| Page scroll, p95 (n=500) | < 16.7 ms | 6.00 ms | 5.80 ms | 5.49 ms | ✅ |
| Random jumps across 8 GiB, p95 (n=500) | < 16.7 ms | 6.37 ms | 5.80 ms | 5.44 ms | ✅ |
| Neighbouring rows near EOF, p95 (n=500) | < 16.7 ms | 5.90 ms | 5.80 ms | 5.45 ms | ✅ |
| Max frame over all samples | — | 6.98 ms | 9.12 ms | 5.78 ms | |
| Row stepping exact near EOF | exact | yes | yes | yes | ✅ |
| Incremental footprint after open + 3000 frames | < 150 MiB | 40.3 MiB | 39.2 MiB | 39.2 MiB | ✅ |

Populated 1 GiB file (run 3, warm):

| Operation | Time | Throughput |
|---|---|---|
| Read pass | 0.16 s | 6576 MiB/s |
| CRC-32/ISO-HDLC (table-driven, byte at a time) | 1.86 s | 551 MiB/s |
| SHA-256 (CryptoKit) | 0.38 s | 2728 MiB/s |
| Find All, absent 4-byte needle (`memchr` accelerated) | 0.13 s | 7688 MiB/s |
| Find All, case-insensitive text | 0.64 s | 1600 MiB/s |
| Histogram | 0.36 s | 2854 MiB/s |
| Find All on a revision with 1000 edits (2000 pieces) | 0.13 s | 7753 MiB/s |

## Notes

* The sparse file alone does not show real scan speed, so scanning is measured on the populated file.
* An earlier harness version did not drain autorelease pools between frames and reported +1.3 GiB.
  That was an artifact of running 3000 frames in one run-loop turn. Real scrolling drains once per event,
  and the harness now does the same.
* CRC-32 is the slowest checksum. Slicing-by-8 or hardware CRC32 instructions would speed it up about
  4×; this is not done yet.
* Cold-cache numbers were not measured: purging the page cache needs root.

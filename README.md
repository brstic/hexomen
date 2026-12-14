<div align="center">

<img src="docs/assets/icon.png" width="160" alt="Hexomen icon">

# Hexomen

**A fast, native hex editor for macOS, built for people who live in binaries.**

Firmware dumps, flash images, disk images, executables, save files: open files of any size instantly, edit
safely, and read the bytes in a layout that will look familiar if you have used a classic Windows hex editor.

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#install)
[![Swift](https://img.shields.io/badge/Swift-AppKit-F05138?logo=swift&logoColor=white)](#architecture)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-native-6E6E73)](#performance)
[![Tests](https://img.shields.io/badge/tests-200%2B%20passing-2EA043)](#tests)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<br>

<img src="docs/screenshots/classic.png" width="900" alt="Hexomen, Classic theme">

</div>

---

## Highlights

|  |  |
|---|---|
| ⚡️ **Huge files, instantly** | An 8 GiB file opens and responds to a click in about 0.2 s. Bytes are read on demand, never loaded whole, and memory stays around 40 MiB above baseline while scrolling. |
| ✍️ **Safe editing** | Overwrite and insert modes, nibble-level typing, and separate **Paste Insert** (⌘V) and **Paste Write** (⌘B). Insert bytes in **B, KB, MB or GB** (e.g. +512 KB, "grow to 1 MB", "pad to the next 64 KB"), fill patterns, unlimited undo, and an optional **file-size lock** for firmware images. |
| 💾 **Saves you can trust** | Writes a temporary copy, verifies it, then swaps it into place atomically. Permissions, extended attributes, symlinks and sparse files are kept, and hard links ask before changing anything. |
| 🔍 **Real search** | Text in ASCII, Windows-1252, CP437, MacRoman, EBCDIC, UTF-8 and UTF-16; hex bytes; integers of any width and byte order; IEEE floats. Find All, Replace All as one undo step, and matches that span chunk boundaries are found. |
| 🧪 **Data Inspector** | 8/16/24/32/64-bit integers, LEB128, Float32/64, characters, UTF-8/16, DOS, Unix, FILETIME and OLE dates, GUIDs and an x86 instruction preview. Every value can be edited in place. |
| 🧮 **Analysis** | CRC-8/16/32/64 (catalogue presets plus custom), MD2/MD4/MD5, SHA-1/256/384/512, additive checksums, a byte histogram with entropy, and a **smart side-by-side compare** that re-aligns after inserted or deleted bytes. |
| 🔌 **Firmware formats** | Intel HEX and Motorola S-record import and export, with gaps folded and real addresses shown. Export to C, C#, Java, Pascal, VB.NET and PureBasic, or to text, HTML, RTF and TeX dumps. |
| 🛠 **Tools** | Split and join, disk images with sector navigation, read-only devices, Mach-O and ELF core snapshots, bookmarks ⇧⌘0–9 / ⌘0–9, and printing with preview. |
| 🎨 **Easy on the eyes** | **Classic** theme (white page, blue offsets, alternating column colours, Courier New), plus a **Dark** theme and a **Follow macOS** option. |

## Compare

<img src="docs/screenshots/compare.png" width="900" alt="Smart compare">

Open two files and choose **Analysis ▸ Compare** (⌥⌘K).

* **Smart mode** re-aligns after inserted or deleted bytes. An insertion is one green "inserted" range,
  not thousands of false differences.
* **Positional mode** compares byte *n* with byte *n*.
* **Both grids scroll in sync** and stay aligned across insertions.
* **Colours:** changed bytes are orange, bytes only in the right file green, bytes only in the left file red.
  A bar marks where bytes are missing on the other side.
* **Navigation:** the map on the right edge shows every difference and jumps on click. The list shows
  offsets, lengths and the bytes on both sides. Use ⌥⌘] / ⌥⌘[ for next and previous; the counter shows
  "3 / 17".
* **Copy Report** puts the full list on the clipboard. Unsaved edits are included, and **Recompare**
  refreshes after you edit.

## Screenshots

<table>
<tr>
<td width="50%"><img src="docs/screenshots/dark.png" alt="Dark theme"><br><sub><b>Dark theme:</b> same layout, high-contrast colours.</sub></td>
<td width="50%"><img src="docs/screenshots/search-results.png" alt="Find All results"><br><sub><b>Find All:</b> every match with context; Return jumps to it.</sub></td>
</tr>
<tr>
<td width="50%"><img src="docs/screenshots/intel-hex.png" alt="Intel HEX import"><br><sub><b>Intel HEX import:</b> real addresses, holes folded into one row.</sub></td>
<td width="50%"><img src="docs/screenshots/classic.png" alt="Classic theme"><br><sub><b>Classic theme</b> with the Data Inspector.</sub></td>
</tr>
</table>

## Install

**Build it yourself.** You need Xcode 15 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
git clone https://github.com/brstic/hexomen.git && cd hexomen
scripts/build.sh Release
cp -R build.noindex/dd/Build/Products/Release/Hexomen.app /Applications/
```

Then open Hexomen from Applications. Open files with ⌘O, by dragging them onto the window or the Dock
icon, or with `open -a Hexomen file.bin`.

> Builds are ad-hoc signed and not notarized. The first time, right-click the app and choose **Open**.

## Keyboard essentials

| Keys | Action |
|---|---|
| `0–9 A–F` | Type a byte in the hex pane (first digit previews, second commits) |
| `Tab` | Switch between the hex and text pane |
| `⌘V` / `⌘B` | Paste Insert / Paste Write |
| `⌘L` / `⌘E` | Go To offset / Select Block by offsets or by size (e.g. 0 + 128 KB) |
| `⌃⌘I` | Insert bytes (any size, with presets such as "double the file size") |
| `⇧⌘E` | Delete Block by offsets or by size (e.g. the first 128 KB) |
| `⌘F`, `⌘G`, `⇧⌘G`, `⌥⌘F` | Find, next, previous, replace |
| `⇧⌘0–9` / `⌘0–9` | Set / jump to a bookmark |
| `⇧⌘K` / `⇧⌘T` / `⌥⌘K` | Checksums / statistics / compare |
| `⇧⌘L` | Lock the file size |

The full list is in [docs/SHORTCUTS.md](docs/SHORTCUTS.md) and under Help ▸ Keyboard Shortcuts.

## Performance

Measured on an Apple M5 with a Release build. Method and raw numbers are in [docs/BENCHMARK.md](docs/BENCHMARK.md).

| | Target | Measured |
|---|---|---|
| 8 GiB file: open, display, click handled | ≤ 1 s | **~0.19 s** |
| Scroll frame time, p95 | < 16.7 ms | **~5.5 ms** |
| Extra memory after opening and scrolling 8 GiB | < 150 MiB | **~39 MiB** |
| Search a 1 GiB file | | **~7.7 GB/s** |
| SHA-256 of a 1 GiB file | | **~2.7 GB/s** |

## Architecture

```
Sources/HexomenCore/   UI-free engine, fully unit-tested
  Engine/              file-backed sources, persistent piece tree, transactions, undo, save engine
  Search/              streaming search and replace across chunk and piece boundaries
  Inspector/           data converters, code pages, plug-in interface, x86 preview
  Analysis/            CRC engine and catalogue, hashes, histogram, positional compare
  Formats/ Export/     Intel HEX, S-record, memory snapshots; source-code and dump exports
Sources/Hexomen/       AppKit app: documents, grid view, inspector, results, dialogs, menus
```

* **One authoritative byte model.** The original file is read with bounded `pread` pages. Your edits are
  added to an append-only store that moves to an unlinked temp file once it gets large, and fills cost
  O(1). Every edit creates a new root of a persistent AVL piece tree, so each revision is an immutable
  snapshot that background jobs can read without locks.
* **Undo** restores earlier roots, and the "edited" state means "the current root differs from the saved one".
* **The grid** draws only the visible rows. Its scroll position is an `Int64` row, so stepping stays exact
  at any offset.

## Tests

```bash
scripts/test.sh
```

This runs four suites. The UI tests run headless: windows stay off-screen and focus is never taken.

* **HexomenCore (104 tests):** unit and model tests, including a randomized comparison against an
  in-memory oracle, save failure paths, sparse files over 4 GiB, and golden vectors (CRC check values,
  RFC hashes, inspector values).
* **Acceptance (74 checks):** drives the real app with key, mouse, menu and sheet events and checks the
  bytes on disk with independent tools.
* **UI tests (13):** through the macOS Accessibility API (what VoiceOver uses) and real key events.
* **AX script (24 checks):** a standalone variant of the same Accessibility checks.

Requirement-by-requirement status is in [docs/PARITY_LEDGER.md](docs/PARITY_LEDGER.md), and known gaps
are in [docs/LIMITATIONS.md](docs/LIMITATIONS.md).

## Acknowledgements

Hexomen's workflow is inspired by classic Windows hex editors, especially HxD by Maël Hörz. Hexomen is an
independent project with original code, artwork and branding, and it is not affiliated with HxD or its
author. The engine design was compared with [Hex Fiend](https://github.com/HexFiend/HexFiend) (BSD) during
evaluation; no Hex Fiend code is included.

## License

[MIT](LICENSE)

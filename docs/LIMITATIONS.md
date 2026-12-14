# Hexomen: limitations, gaps and differences from the Windows reference

Status as of 2026-11-29. "Verified" means covered by an automated test (`HexomenCoreTests` or
`scripts/acceptance.sh`). Items below are either not implemented, not verifiable in this environment,
or deliberately different.

## Labelled as unverified (plan §7: signing identity / Windows reference unavailable)

| Item | Category allowed by the plan | Exact status | Last passing related command |
|---|---|---|---|
| Notarization | signing identity / distribution credentials not supplied | No Developer ID Application certificate; `notarytool` reports "Must provide credentials". Release is ad-hoc signed with the hardened runtime; `codesign --verify --deep --strict` passes. | `codesign --verify --deep --strict build.noindex/dd/Build/Products/Release/Hexomen.app` |
| Live comparison with HxD 2.5 on Windows | Windows reference unavailable | Not performed interactively. A reference screenshot of HxD 2.5 supplied by the user was compared value by value: every Data Inspector row for the bytes `30 00 00 00 04 FC 00 00 …` matches, including Float32 formatting and `xor [rax],al` disassembly. These values are golden tests in InspectorTests. The classic theme reproduces HxD's colours and font. | `scripts/acceptance.sh` (74/74) |

Everything else in the plan is implemented and covered by passing automated checks (see PARITY_LEDGER.md).

## Not verifiable here (environment)

| Item | Why | What is needed |
|---|---|---|
| Accessibility half of the UI suite under `xcodebuild test` | The XCTest runner launched by `xcodebuild` does not inherit Accessibility permission, so those 7 tests skip there; the 6 event-driven UI tests run normally | Run them with `xcrun xctest …/HexomenUITests.xctest` (as `scripts/test.sh` does): 7/7 pass. XCUIApplication-based tests were replaced because Automation Mode needs an admin password. |
| Notarization / Developer ID signing | No Developer ID Application certificate and no notary credentials. The Apple Development and Apple Distribution identities present cannot notarize a directly distributed app. | Install a Developer ID certificate, run `notarytool store-credentials`, then archive, export (developer-id), submit and staple. Local builds are ad-hoc signed with the hardened runtime; `codesign --verify --deep --strict` passes. |
| Side-by-side comparison with the Windows reference (HxD 2.5) | No Windows reference machine | Pixel/behaviour comparison of rare dialogs and default parameters. |
| Raw device reading | macOS denies `/dev/rdisk*` to non-root users (`EPERM`, tested) | Run with admin rights, or image the disk and open the image (fully editable). |
| Listening with VoiceOver | No audio session | What VoiceOver reads is checked through the Accessibility API by `scripts/ax-uitest.swift`: window, grid (AXTextArea, label, value with offset, byte, pane and selection), status bar, inspector, menus and sheets. |
| Cold-cache benchmarks | `purge` needs root | See BENCHMARK.md for warm numbers. |

## Not implemented / partial

| Area | Status |
|---|---|
| ETL Extended import | Not supported. No public spec or golden fixture is available (`ETLExtended.isSupported == false`); open compatibility item. |
| x86 instruction preview | Small built-in decoder for common opcodes only (NOP, RET, INT3, PUSH/POP, MOV r,imm, JMP/CALL/Jcc rel). Anything else shows "unsupported opcode". Recommended replacement: Zydis (MIT) behind the existing `InstructionDecoder` protocol. |
| Live disk writes, live process-memory editing, secure file shredder | Out of scope for this release (as specified). Offline Mach-O/ELF core snapshots open read-only with folded unmapped regions. |
| Windows plug-in DLLs | Not supported (out of scope). A native versioned `DataConverterPlugin` interface with an example converter is provided. |
| HxD checksum preset names | CRC presets use reveng catalogue names. Mapping HxD's generic names ("CRC-16", "CRC-16 CCITT", "Checksum-n") to exact parameters needs a golden result from HxD. |
| Compare alignment | Smart compare re-aligns within a 64 KiB window using 16-byte anchors. Changes that move data further than that, or files with no 16-byte overlap, are reported as changed blocks. Positional mode is also available. |
| Localization | UI strings are English. Menus and form sheets go through `NSLocalizedString` (`en.lproj/Localizable.strings`); a few panel and status strings are still literal. |
| Update checking | Not implemented (distribution channel undecided). |
| Sandbox | The shipped target is not sandboxed: raw devices and arbitrary save locations need it. Security-scoped access is still started and stopped across the document lifetime for sandboxed variants. |
| CRC-32 speed | 551 MiB/s, byte-at-a-time table. |

## Deliberate behaviour decisions

* **Find All** lists every match start, including overlapping ones (the same positions repeated
  ⌘G visits). **Replace All** uses non-overlapping matches of the scanned revision as one undo step and
  refuses to run if the document changed after the scan.
* **Case-insensitive search**: single-byte code pages fold letters whose counterpart exists in the
  code page. UTF-8/UTF-16 fold ASCII letters only. Integer and float search compare exact bits
  (+0 ≠ −0; a NaN matches only the same payload).
* **Imported Intel HEX / S-record documents** keep their segment map, so they are fixed-size. Saving
  goes through Export (Intel HEX, S-record, or Raw Binary with explicit base, end, fill byte and a
  confirmation of the predicted size).
* **Hard links**: saving asks whether to break the link (atomic replace) or write in place (keeps the
  inode, not atomic, clears undo history).
* **Sparse output**: all-zero 4 MiB chunks are written as holes.
* **Timestamps** in the inspector are UTC. DOS date/time and OLE dates are shown without a zone.
* **Unrepresentable characters** typed in the text pane are rejected with a status message naming the
  encoding. Nothing is written.

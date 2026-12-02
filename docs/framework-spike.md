# Spike: Hex Fiend framework as Hexomen byte engine/view

Date: 2026-11-29 · Time-box: ~30 min · Scope: read-only evaluation; nothing from Hex Fiend has been added to this repo.

## Pinned source

| Item | Value |
|---|---|
| Repo | https://github.com/HexFiend/HexFiend |
| Pinned commit | `32cb2ef78d2ff3bc6ecf326a6b19eeebb2945c13` (`master`, 2025-06-29, "Move Xcode project into app folder (#519)") |
| Latest release tag | `v2.18.1` (tag object `328451a9…`, commit `e2f91f1b7aff9a473c3b5aaf7c2e0cf3cb9e027e`); `version.h` at HEAD also says `2.18.1` |
| Language | Objective-C, about 130 files in `framework/sources`. No Swift, but it can be imported into Swift through the umbrella header `HexFiend.h` |
| Scratch clone | `<scratchpad>/hexfiend` (shallow) |

## License

- **Framework and app:** BSD 2-clause, "Copyright (c) 2005-2016, Peter Ammon" (`License.txt`). This is compatible with a closed-source or commercial app. Binary redistribution must reproduce the notice in the docs or the About box.
- **Bundled third-party code in the framework:** none found. Every header in `framework/sources` (including `BTree/HFBTree.*` and `HFFastMemchr`) says "Copyright ridiculous_fish" (Peter Ammon's handle). There is no separate license.
- **App-only dependencies (not needed by the framework):** Sparkle (MIT) and swift-argument-parser (Apache-2.0) via SwiftPM; Tcl 8.6.13 (Tcl/BSD-style license), downloaded by `app/tcl/build.sh` for binary templates. `templates/` holds Tcl template scripts under the repo license. None of these get linked if only `HexFiend_Framework` is embedded.

## Build

```sh
cd <scratchpad>/hexfiend/app
xcodebuild -project HexFiend_2.xcodeproj -scheme "Framework Only (Release)" \
  -configuration Release -derivedDataPath <scratchpad>/dd \
  -packageAuthorizationProvider netrc -skipPackagePluginValidation -skipMacroValidation \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  MACOSX_DEPLOYMENT_TARGET=14.0 build
```

**Result: `** BUILD SUCCEEDED **` (Xcode 27.2, arm64), with 45 warnings, mostly `-Wimplicit-int-float-conversion`.** Product: `dd/Build/Products/Release/HexFiend.framework`.

Problems hit on the way, worth knowing for CI:

1. **Package resolution hangs.** The project-level SwiftPM packages (Sparkle's binary XCFramework) are resolved even for the framework-only scheme. With the default keychain auth provider, `xcodebuild` blocked indefinitely inside `SecKeychainItemCopyContent` (shown by `sample`; it was probably a keychain prompt). Fix: pass `-packageAuthorizationProvider netrc`.
2. **Deployment target rejected.** The framework target pins `MACOSX_DEPLOYMENT_TARGET = 10.14.6`, and Xcode 27.2 refuses it with: `error: The macOS deployment target 'MACOSX_DEPLOYMENT_TARGET' is set to 10.14.6, but the range of supported deployment target versions is 12.0 to 27.2.x. (in target 'HexFiend_Framework')`. Overriding it to 14.0 fixed the build.

In practice we would vendor `framework/sources` into our own target, or wrap it in an SPM package, rather than use their project.

## Sparse > 4 GiB smoke check (done)

I created a 5 GiB sparse file (`mkfile -n 5g`) with `DE AD BE EF` written in the last 4 bytes. A small ObjC harness then opened it via `HFFileReference` → `HFFileByteSlice` → `HFBTreeByteArray` → `HFController`, with no views attached. Output:

```
length=5368709120 lines=335544321 open=0.006s
tail bytes deadbeef
overwrite ok=1 byte=ab len=5368709120 slices=3      # overwrite at offset 2^32+7
overwrite-past-end ok=0 len=5368709120              # overwrite mode refuses to grow
after undo byte=00                                   # NSUndoManager round-trip
displayedLineRange loc=335544319.0 ... sizeof(long double)=8
```

The file opened in 6 ms without being loaded into memory. 64-bit offsets work, overwrite mode never changed the length, and undo worked through an NSUndoManager the host supplied. The view and scroll path was not exercised with a real window.

## Invariant table

Paths are relative to `framework/sources/`. Line numbers are at the pinned commit.

| # | Requirement | Supported? | Evidence | Adaptation cost |
|---|---|---|---|---|
| 1a | File-backed source, no whole-file load | **Yes** | `HFFileByteSlice.m:35-39` reads on demand via `-[HFFileReference readBytes:length:from:]`, which uses `pread` (`HFFileReference.m:297`) with `F_NOCACHE` (`:104-110`, `:259`). Edits are piece-table slices in a B-tree (`HFBTreeByteArray.m`). The smoke test opened 5 GiB in 6 ms. | None |
| 1b | > 4 GiB, 64-bit offsets throughout | **Yes** | `HFRange` holds `unsigned long long` location and length (`HFTypes.h:3-7`). `readBytes … from:(unsigned long long)` (`HFFileReference.h:39`). `HFBTreeIndex` is `unsigned long long` (`BTree/HFBTree.h:11`). Verified at 2^32+7. | None |
| 1c | No 32-bit or Double row-arithmetic limits in scrolling | **Yes for realistic sizes, with a caveat** | `displayedLineRange` is an `HFFPRange` of `long double` (`HFTypes.h:9-15`, `HFController.h:268`). The comment there assumes an 80-bit x87 `long double`, but on Apple Silicon `sizeof(long double)==8` (measured). That leaves a 53-bit mantissa: whole lines are exact up to 2^53 lines, and `HFULToFP`/`HFFPToUL` assert that the round-trip is exact (`HFFunctions.h:370-383`). The scroller maps through `double` (`HFVerticalScrollerRepresenter.m:35-47`, `:83-104`), which is fine. A 5 GiB file is 3.4e8 lines. | None in practice. If our own engine needs fractional scroll positions, use integer line + fractional offset. |
| 2 | Nibble-level hex editing; what one undo unit is | **Partly** | `HFHexTextRepresenter.m:65-96`: the first hex digit is committed immediately as a whole byte `0x0N` (inserted, or overwritten in overwrite mode). The second digit replaces that byte (`replacingPreviousBytes:1`). So it is not a preview: a half-typed byte is visible to the model, to observers and to any snapshot. Undo uses `HFControllerCoalescedUndo`: consecutive typing, appends and deletes merge into one undo action (`HFController.m:1648-1690`, `HFControllerCoalescedUndo.m:40-50`). Coalescing ends on mode switch (`:1998-2006`), on undo (`:812-815`), or when `allowUndoCoalescing:NO`. One undo is therefore a whole typing run, not one byte or one keystroke. | Medium. To get "pending nibble, commit on the second digit or on blur", we would subclass or replace `HFHexTextRepresenter` and change its coalescing policy. |
| 3a | Paste Insert vs Paste Write independent of the global edit mode | **No** | Paste goes through `-[HFTextRepresenter pasteBytesFromPasteboard:]` (`HFTextRepresenter.m:501-522`) → `-[HFController insertByteArray:replacingPreviousBytes:allowUndoCoalescing:]`. That call branches only on the controller-wide `editMode` (`HFController.m:1918-1934`). There is no per-call mode parameter. | Medium. The host would temporarily flip `editMode` around each paste (which also ends coalescing), or bypass the controller and write undo records itself (see 6). |
| 3b | Fixed-size (overwrite-only, no length change) mode | **Mostly** | `HFOverwriteMode` (`HFController.h:83-87`): overwriting past EOF fails as a whole and returns `NO` (`HFController.m:1895-1906`; smoke test `ok=0`). `deleteSelection` and `deleteDirection:` are refused (`:1777`, `:1963`). Cut is disabled (`HFTextRepresenter.m:492`). `replaceByteArray:` refuses a length change (`:1786-1795`). However, a paste longer than the remaining bytes is rejected rather than truncated, and nothing stops the host switching back to insert mode, so a lock would be enforced by app policy, not by the model. | Low–medium. Add a "length lock" in our wrapper; decide truncate-vs-reject for paste. |
| 4a | Custom per-byte colours for changed bytes | **No built-in "modified" tracking; colouring is possible** | `HFController.colorRanges` (`HFController.h:245-246`, `HFColorRange.h`) are static ranges: they live on the controller, not on the byte array, so they do not shift when bytes are inserted. Byte-array attributes do shift through edits (`HFAttributedByteArray.m:49-82`), but `-styleForAttributes:range:` hard-codes the colour per attribute (`HFTextRepresenter.m:159-190`) and is not in a public header. `HFByteTheme` gives colour by byte value (`HFByteTheme.h:21-22`, `HFRepresenterTextView.m:1405-1406`). | Medium. We would compute dirty ranges ourselves (diff slices against the file slice), push them as `colorRanges` or a private attribute, and subclass the representer. |
| 4b | Selection colours for active vs inactive panes | **Yes (fixed policy)** | `HFRepresenterTextView.m:541-574`: active uses `selectedTextBackgroundColor`; inactive uses `unemphasizedSelectedTextBackgroundColor` in dark mode or a hard-coded grey in light mode. `inactiveSelectionColorMatchesActive` (`HFController.h:420`). | Low. Custom colours would need a subclass override. |
| 4c | Dark mode | **Yes** | `HFDarkModeEnabled()` plus semantic `NSColor`s (`labelColor`, etc.) and dark/light byte-theme tables. | None |
| 5 | Selection-change notifications or delegate | **Yes (after the fact only)** | `HFControllerDidChangePropertiesNotification` with `HFControllerSelectedRanges` and other bits (`HFController.h:23-46`, `:424-431`; posted at `HFController.m:161-164`). `HFTextViewDelegate -hexTextView:didChangeProperties:` (`HFTextView.h:71-74`). Representers get `controllerDidChange:`. There is no will-change or should-change veto hook. The only global veto is `-[HFByteArray incrementChangeLockCounter]` (`HFByteArray.h:103-109`). | Low for observing. Validation before a mutation needs controller subclassing. |
| 6a | Integrated with NSUndoManager | **Yes** | `undoManager` property (`HFController.h:285-287`). `registerUndoWithTarget:` for multi-range and typing undo (`HFController.m:803-810`, `:1621`, `:1641`). Bookmarks are undoable (`:549-565`). | None |
| 6b | Host-registered transactions in the same history (replace-all as one group, inspector writes) | **Partly** | The host can wrap several controller calls in `beginUndoGrouping`/`endUndoGrouping` (the smoke test does this). `replaceByteArray:` is the built-in "Replace All" path (`HFController.m:1786`). The low-level undo records (`HFControllerMultiRangeUndo`, `_registerUndoOperationForInsertingByteArrays:`, `HFController.m:62`) are private. If the host mutates `HFByteArray` directly, undo is not recorded and the controller cache is bypassed. The controller also calls `removeAllActionsWithTarget:self` whenever file-dependency fix-up fails on save (`:828-834`), which wipes its own entries from a shared manager. | Medium–high. Every model write would have to go through the controller's editing API, which assumes a current selection, so inspector writes become "set selection, then insert". |
| 6c | Single authoritative model plus background jobs on stable snapshots | **Weak** | `HFByteArray.h:31`: concurrent reads are safe; reading while another thread modifies is not. `-mutableCopy` deep-copies the B-tree nodes in O(#pieces) (`BTree/HFBTree.m:291-299`) and shares the immutable slices, so a main-thread copy is a usable snapshot. But `HFSharedMemoryByteSlice -byteSliceByAppendingSlice:` appends into a shared `NSMutableData` (`HFSharedMemoryByteSlice.m:153-180`; `appendBytes`/`setLength` at `:172`, `:178`). That can reallocate the buffer that a snapshot's older slice still points into, which is a data race during typing. There is no revision ID beyond `changeGenerationCount` and no change log for incremental consumers. | High. We would need our own immutable-slice guarantee, which means patching the framework, and a revision/change journal for search, checksum and compare. |
| 7 | Accessibility | **No** | `grep -ri accessib framework/sources` finds one hit, and it is in a doc comment (`HFRepresenter.h:17`). `HFRepresenterTextView` is a custom `NSView` with no `NSAccessibility` protocol implementation, so VoiceOver gets nothing. | High. A full custom AX implementation (rows/cells, text-range protocol) is required whichever engine we pick. |
| 8a | Bytes-per-row arbitrary values | **Partly** | `bytesPerLine` has no setter. It is derived from view width (`HFController.m:875-890`), as a multiple of `bytesPerColumn` (`HFLayoutRepresenter.h:72`). The app forces a value by resizing the window (`app/sources/BaseDataDocument.m:484-521`). | Medium. Needs a subclass or patch for a fixed width that is independent of the window. |
| 8b | Group sizes 1/2/4/8/16 | **Yes** | `setBytesPerColumn:` up to `maxBytesPerColumn` = 512 (`HFController.m:348-362`). | None |
| 8c | Decimal offset column | **Yes** | `HFLineNumberFormatDecimal` / `Hexadecimal` (`HFLineCountingRepresenter.h:15-18`). | None |
| 8d | Segmented addresses (Intel HEX, folded gaps) | **No** | Line numbers are `line * bytesPerLine` from a single linear 0-based space (`HFLineCountingView.m:44-50`, `:156-170`). There is no base offset, segment map or gap folding. | High. Needs a new line-counting representer plus an address-map layer the controller does not know about. |
| 8e | Text column code pages including EBCDIC | **Yes** | `HFEncodingManager.m:234-235` (`kCFStringEncodingEBCDIC_US`, `EBCDIC_CP037`, plus many CF encodings); `HFStringEncodingTextRepresenter`. | None |
| 8f | Bookmarks tracking through edits | **Yes, limited** | Bookmarks are attributes on `HFAttributedByteArray`, shifted by `byteRange:wasReplacedByBytesOfLength:` (`HFAttributedByteArray.m:49-82`). Identified by `NSInteger` index; `setRange:forBookmark:` is undoable (`HFController.m:549-565`). There is no name/colour metadata, and a bookmark is dropped if its range is deleted. | Low–medium |

## Recommendation: **build a custom engine; borrow specific parts of Hex Fiend's design (and code where useful)**

Do not reuse it as-is. Do not adopt `HFController` and `HFRepresenter` as our model/view layer. Reasons, tied to our stated requirements:

1. **A single authoritative model with background snapshots.** This is HF's weakest area. It has no revision journal, documents only "read while nobody writes" thread safety, and in-place `NSMutableData` appends make snapshot reads during typing unsafe (6c). Our search, checksum and compare jobs depend on exactly this.
2. **Paste Insert vs Paste Write as separate commands, and a fixed-size lock.** HF has one global `editMode` that every write path branches on (3a/3b). We would be fighting it with mode-flipping hacks.
3. **Custom transactions in the same undo history.** HF's undo records are private and tied to the selection, so inspector writes and replace-all would have to be phrased as fake selection edits (6b).
4. **Segmented Intel HEX addressing with folded gaps** (8d), **accessibility** (7) and **fixed bytes-per-row** (8a) all need new view code anyway. The view is where most of HF's value lies.
5. **Swift-first, model-based tests.** HF is about 130 ObjC files with an ObjC XCTest suite. Its project also needed two workarounds just to build on Xcode 27.2.

What to take from it (BSD-2, so code can be reused with attribution):

- **Piece table in a B-tree** (`HFBTree` / `HFBTreeByteArray`) with immutable file-backed slices (`HFFileByteSlice` + `pread` + `F_NOCACHE`). This proves the design for multi-GiB sparse files. Re-implement it in Swift as a persistent (copy-on-write) tree so a snapshot is O(1), and never mutate slice buffers in place.
- **Safe save** (`HFByteArray_FileWriting.m`, `rangesOfFileModifiedIfSavedToFile:`, `clearDependenciesOnRanges:`). The in-place-save dependency problem is real; reuse the algorithm.
- **Undo coalescing rules** (`HFControllerCoalescedUndo`) as a reference, adapted so the pending nibble is not committed to the model.
- **Find** (`HFByteArray_FindReplace.m`, Boyer-Moore over slices) and **diff** (`HFByteArrayEditScript`) as references for compare.
- **The encoding table** (`HFEncodingManager`), as a list of the CF encodings worth exposing.

If time-to-first-demo matters more than architecture, a fallback is to embed `HFTextView` read-only as a temporary viewer over our own model, via a custom `HFByteSlice` subclass that reads from our snapshot. I would not invest in it, because the view would be thrown away once accessibility and segmented addressing land.

## Reproduction artifacts (scratchpad, not committed)

- Clone: `<scratchpad>/hexfiend` @ `32cb2ef7`
- Build logs: `<scratchpad>/build3.log` (deployment-target error), `<scratchpad>/build4.log` (success)
- Harness: `<scratchpad>/harness/sparse.m`; run with `DYLD_FRAMEWORK_PATH=<scratchpad>/dd/Build/Products/Release <scratchpad>/harness/sparse <scratchpad>/sparse5g.bin`

`<scratchpad>` = a temporary working directory

# Hexomen implementation ledger

Legend for **Test**: `U:` unit/model test in `Tests/HexomenCoreTests/<File>`; `A:` check in
`scripts/acceptance.sh` (real app, synthesized events); `B:` `docs/BENCHMARK.md`; `S:` screenshot in
`docs/screenshots`. Last passing commands: `xcodebuild … -scheme HexomenCore test` (103/103) and
`scripts/acceptance.sh` (74/74) and `swift scripts/ax-uitest.swift` (24/24, system-level through the
Accessibility API). `X:` marks a check in ax-uitest.

**Fixed after user testing (2026-11-29):**
* The grid and inspector were blank on screen. The status bar filled its whole `dirtyRect`, and since macOS 14
  views no longer clip to their bounds by default. Fixed (fill bounds, `clipsToBounds`); regression check in
  acceptance via AppKit's own rendering path.
* "could not be opened" alerts for launch-option values. AppKit opened unknown arguments as documents.
  Fixed with `NSTreatUnknownArgumentsAsOpen = NO` (registration domain).
* Drag and drop of files onto the window opens them (`FileDropView`); covered in acceptance.
* UI tests run headless (`-uiTestHeadless`): windows off-screen and the app never activated, so tests no
  longer disturb the user's screen. All UI suites pass in this mode: Accessibility 7/7, event 6/6,
  ax-uitest 24/24, acceptance 74/74.

## Milestones

| # | Deliverable | Evidence | State |
|---|---|---|---|
| 0 | Repo inspection, framework spike, skeleton | `docs/framework-spike.md` (Hex Fiend @32cb2ef: decided on a custom engine); `scripts/build.sh`; sparse 5 GiB smoke in spike + U:EngineTests.testSparseFileBeyond4GiB | done |
| 1 | Vertical slice | Finder/`open` → overwrite → undo/redo → save copy → `xxd` check (A: "Save" block) | done |
| 2 | Grid, modes, selection, pasteboard, tabs, persistence | A: Keyboard/Mouse/Clipboard/Fixed size; U: save failure paths | done |
| 3 | Search, replace, inspector, bookmarks | U: SearchTests, InspectorTests, EngineTests.testBookmarksTrackEdits; A: Search/Inspector | done |
| 4 | Compare, checksums, histogram, progress | U: AnalysisTests; A: Analysis (calibration BINs, unsaved edits) | done |
| 5 | Addressed formats, exports, split/join, print | U: FormatsTests, ExportTests; A: Intel HEX import, print PDF pagination | done |
| 6 | Devices, snapshots, accessibility, packaging | U: raw device EPERM; A: snapshot; S: light/dark/results; Release `open` launch | done (notarization: no credentials) |

## Requirements

| Requirement | Decision / source | Implemented behaviour | Test | Gap |
|---|---|---|---|---|
| Native app, macOS 14+, Swift/AppKit, NSDocument | project.yml | `HexDocument` (explicit Save, no autosave), window tabs via NSWindow tabbing | A: Save | — |
| Framework evaluation | framework-spike.md | Custom engine. Hex Fiend lacks safe snapshots for background jobs, separate paste insert/write, and accessibility | — | — |
| Int64 offsets, half-open ranges, checked arithmetic | Engine | `Range<Int64>.length`, overflow-checked node lengths and Go To math | U: Engine | — |
| File-backed original, bounded cache | `FileByteSource` | 64 KiB pages, LRU of 192 pages (12 MiB) | B: memory | — |
| Append storage with spill | `AddStore` | 1 MiB chunks up to 64 MiB, then an unlinked temp file | U: testAddStoreSpillsToDisk | — |
| Balanced piece tree, coalescing | `PieceTable` (persistent AVL) | split/join, merge of contiguous pieces, O(log n) edits | U: testPieceTreeBalancedAndCoalesced, oracle | — |
| Large fill/insert without RAM | `PatternBytes` pieces | Fill of any size costs O(1) | U: testFillTruncatesPattern | — |
| One transaction API, one undo history | `ByteDocumentModel.perform` | Multi-step transactions = one NSUndoManager group; selection restored on undo | U: oracle; A: undo | — |
| Stable revisions for jobs | immutable roots | search, checksum, compare, export and save read a captured `PieceTable` | U: testSnapshotsAreStableAcrossEdits | — |
| Stale results never applied | revision check | Replace All refuses a changed revision; stale search rows are re-validated or rejected | U: testStaleRevisionRejected | — |
| Cancellation and progress | `CancellationToken`, `JobRunner` | status-bar progress + Cancel; canceled Replace All / Save / Split leave data intact | U: cancel tests | — |
| Safe save | `SaveEngine` | temp sibling, per-chunk verify, permissions + xattrs, `RENAME_SWAP`, failure keeps dirty state + undo | U: save tests; A: ⌘S + xxd | — |
| Symlinks / hard links | explicit policy | link target replaced; hard links → user choice | U: testSaveThroughSymlinkKeepsLink, testHardLinkRequiresDecision | — |
| External change / truncation | `checkExternalChange`, short reads | Reload/Keep prompt; unreadable bytes drawn as `??`, never crash | U: testExternalTruncationDoesNotCrash | manual UI path only |
| Save As / Save copy / Save Selection | NSDocument operations | a copy keeps the URL and dirty state; selection export leaves the document unchanged | A: save a copy | — |
| Backups never overwrite the only copy | `makeBackup` | copy to a temp file, then rename to `.bak` | — (setting) | no automated test |
| Window layout (menus, toolbar, tabs, grid, inspector ~275 pt, results, status) | spec §2 | as specified; toolbar has priorities for narrow widths | S: editor-*.png | — |
| Headers, 8+ address digits, radix, groups 1–16, display modes | `HexEditorView` | header highlights caret column; offset row bold | S; A | — |
| Light/dark, changed-byte colour, inactive-pane highlight | system colours | changed bytes red in both panes | S: light/dark | — |
| Int64 scrolling, no float row stepping | `topRow: Int64` + pixel offset | exact stepping at 8 GiB | B: exactness | — |
| Overwrite default, empty doc insert | `EditorController.init` | new/empty → insert | A: empty doc | — |
| Nibble preview/commit/Esc/cancel on navigation or focus loss | `PendingNibble` | first digit previews, second commits (one undo unit) | A: keyboard block | — |
| Arrows, ⌥ nibble, ⇧ extend, Home/End, Page, Tab pane switch | key bindings | as specified | A | — |
| Drag selection across rows, backwards, autoscroll, no phantom cells | mouse handling | timer autoscroll at the edges | A: drag tests; U: layout | autoscroll not automated |
| Code pages ASCII/1252/437/MacRoman/EBCDIC 037 | `SingleByteCodePage` | unprintables shown as `.`, raw copy keeps values, unrepresentable input rejected with a message | U: InspectorTests; A: text pane | — |
| Paste Insert ⌘V / Paste Write ⌘B rules, extend prompt, fixed size | `EditOperations` | exactly as §4 and the §8 fixtures | U + A | — |
| Private pasteboard type, Copy As, hex parser | `ClipboardService`, `CopyFormats` | `app.hexomen.raw-bytes`, hex/text/offset/code/dump, capped text size | U: ExportTests; A: ⌘C/⌘V | — |
| Go To (hex/dec/oct, ± delta, from EOF) and Select Block (inclusive end / length) | `GoToParser`, sheets | ⌘L / ⌘E | A: dialogs | — |
| Bookmarks ⇧⌘0…9 / ⌘0…9 tracked through edits | `adjust(bookmarks)` | insert moves, delete removes, undo restores | U: testBookmarksTrackEdits | — |
| Fixed-size lock (prominent, .bin default option) | status bar flag + Settings | rejects any length change | U + A | — |
| Find: Text/Hex/Integer/Float, directions, scope, Find All, Replace | `NeedleBuilder`, `ByteSearcher`, FindSheet | streaming with owned-start chunks (no duplicate boundary hits) | U: SearchTests; A: Search | — |
| Compare: positional and smart (alignment-aware), coalesced, tails, side by side, prev/next, unsaved edits | `PositionalCompare`, `SmartCompare`, CompareWindow | changed/inserted/deleted colours, aligned synchronized scrolling, difference map, list with byte previews, counter, Copy Report, Recompare | U: SmartCompareTests (9); A: calibration BINs, insertion + deletion fixture | bounded re-align window (64 KiB) |
| Inspector types, LE/BE, hex ints, UTC times, GUID mixed endian, editing via transactions | `Inspector/*` | invalid/insufficient states; edits are one undo unit; stops at segment end | U: InspectorTests; A: Inspector | x86 decoder limited |
| Converter extension interface | `DataConverterPlugin` v1 | example bit-count converter loaded at launch | U | — |
| Checksums: additive, CRC catalogue + custom, MD2/MD4/MD5/SHA-1/256/384/512 | `Analysis/*` | one pass for all selected algorithms | U: check values; A: CBF43926 / E3069283 / 29B1 | HxD name mapping |
| Histogram | `ByteHistogram` | 256 counts, %, entropy, top values; sum = scope length | U; A | — |
| Intel HEX / S-record import/export, segments, gaps, conflicts | `Formats/*` | folded gap rows, conflicts → Keep First / Keep Last | U: FormatsTests; A: import | — |
| Raw export over gaps | `FlattenPlan` | base / end / fill / predicted size + confirmation | U: testFlattenPlan | — |
| ETL Extended | — | unsupported stub with note | U | open compatibility item |
| Source code / formatted exports | `CodeExport`, `FormattedExport` | C, C#, Java (signed casts), Pascal, VB.NET, PureBasic; text/HTML/RTF/TeX | U: goldens | — |
| Printing (range, repeated headings, pagination, preview) | `HexPrintView` + accessory | print panel with preview; selection or whole file | A: PDF page count | — |
| Split / Join | `SplitJoin` | ordered names, collision/space/output-is-input checks, temp files, identical round trip | U: ExportTests | — |
| Disk images, sector size, LBA jump | View ▸ Sector Size, Go To Sector | status shows the sector | — | not automated |
| Read-only devices | DeviceBrowser | `diskutil` list, capability check before opening | U: EPERM test | needs root to read |
| Memory snapshots | `MemorySnapshot` | Mach-O / ELF core → read-only segmented view | U + A | — |
| Accessibility | grid AX value + announcements | address, byte, pane, selection, mode | X: AX tree, typed keys, menus, sheets, save | no audio session (AX output verified) |
| Automated UI tests of the normal entry points | external AX + CGEvent driver; in-process event replay; XCUITest suite | click/typing/arrows/Tab, Undo, Go To, Find All, Save through the menus | UI suite (Tests/HexomenUITests) 7/7; X: 24/24; A: 72/72 | — |
| Packaging, About, versioning, localizable strings | static core, `MARKETING_VERSION` | self-contained .app, ad-hoc signed | Release `open` launch | not notarized |
| Benchmarks | Benchmark.swift | all targets met | B | warm cache only |

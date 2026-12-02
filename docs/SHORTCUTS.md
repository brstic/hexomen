# Hexomen keyboard shortcuts

Also available in the app under Help ▸ Keyboard Shortcuts (⇧⌘?).

```
Hexomen keyboard shortcuts
===========================

Files
  ⌘N  New            ⌘O  Open           ⌘S  Save
  ⇧⌘S Save As        ⌥⌘S Save All       ⌘W  Close
  ⌘P  Print          ⇧⌘P Page Setup

Editing
  0–9 A–F          Type a nibble in the hex pane (first digit previews, second commits)
  Esc              Abandon a pending nibble / return focus to the grid
  Tab / ⇧Tab       Switch between hex and text pane at the same offset
  ⇧⌘I              Toggle insert / overwrite mode (also the Insert/Help key)
  ⌫ / ⌦            Delete selection; in insert mode delete the byte before / at the caret
  ⌘Z / ⇧⌘Z         Undo / Redo
  ⌘X ⌘C            Cut, Copy (raw bytes + hex or text)
  ⌘V               Paste Insert (splice at caret or replace selection)
  ⌘B               Paste Write (overwrite from caret / lowest selected offset)
  ⌥⌘C              Copy offset
  ⇧⌘F              Fill selection with a pattern
  ⌃⌘I              Insert bytes
  ⇧⌘L              Lock file size (fixed-size mode)
  ⇧⌘R              Read-only

Navigation & selection
  ← → ↑ ↓          Move by byte / row (⇧ extends the selection)
  ⌥← ⌥→            Move by nibble in the hex pane
  Home / End       Start / end of row (⌘← ⌘→ too)
  ⌘Home ⌘End       Start / end of document (⌘↑ ⌘↓ too)
  Page Up / Down   Move one screen, keeping the column
  ⌘L               Go To offset (hex, decimal, octal; +/− relative; “end-…” from EOF)
  ⌘E               Select Block (start + inclusive end, or start + length)
  ⌘A               Select all
  ⇧⌘0…9            Set / clear bookmark 0…9 at the caret
  ⌘0…9             Go to bookmark 0…9

Search
  ⌘F               Find (Text, Hex, Integer, Floating point)
  ⌘G / ⇧⌘G         Find next / previous
  ⌥⌘F              Replace

View
  ⌥⌘I              Show / hide Data Inspector
  ⌥⌘R              Show / hide results
  ⌘+ / ⌘−          Bigger / smaller text
  ⇧⌘[ / ⇧⌘]        Previous / next tab

Analysis
  ⇧⌘K              Checksums and hashes
  ⇧⌘T              Statistics (byte distribution)
  ⌥⌘K              Compare documents
  ⌥⌘] / ⌥⌘[        Next / previous difference
```

Collision check: ⌘0…9 are bookmarks, so tabs use ⇧⌘[ / ⇧⌘] and zoom uses ⌘+ / ⌘− (Default Size has no shortcut). Full screen keeps ⌃⌘F; Fill Selection is ⇧⌘F.

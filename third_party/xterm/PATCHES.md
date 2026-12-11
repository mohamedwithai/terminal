# Local patches to xterm 4.0.0

This is xterm.dart 4.0.0 (MIT, see LICENSE) as published on pub.dev, with
changes for ssh_app. Each change is marked `ssh_app patch` in the source.

1. Zero-width combining marks (`Buffer.writeChar`, `BufferLine`, `CellContent`,
   `CellCombining`): a mark with wcwidth 0 (Tamil ் U+0BCD and ீ U+0BC0,
   Devanagari ् and nukta, Latin accents) is stored in bits 24-31 of the
   cell it follows instead of taking a cell of its own. 4.0.0 advanced the
   cursor for it, so every column after it was one off from what the shell
   on the server counted. `getText` includes the mark.
2. Shaped runs (`TerminalPainter.paintLine`): cells in U+0900-U+0DFF (Indic
   scripts) or carrying a mark are drawn as one paragraph across their cells,
   so vowel signs join their consonants. A run wider than its cells is
   squeezed to fit, so later columns stay put. Runs are drawn with the font
   variations `wdth` = `TerminalPainter.shapedRunWidth` (62.5) and `wght`,
   so a variable font in the fallbacks (the app's Noto Sans Tamil) is
   condensed rather than squeezed.
3. Width reads use `CellContent.widthOf` (masking the mark bits).

`dev_dependencies` were dropped from pubspec.yaml; nothing else changed.

# Configurable Boundary Symbol Normalization

This custom Mozc modification improves conversion and prediction history learning so that surrounding or trailing symbols (such as brackets and punctuation) do not break recently confirmed conversion preferences — for example, confirming `そうさ` → `操作` and then converting `「そうさ」` or `そうさ。` still produces `操作`.

The implementation lives entirely in Mozc's cross-platform C++ engine (`src/config/`, `src/rewriter/`, `src/prediction/`), so it works identically on **macOS**, **Linux**, and **Windows**.

## What Changed

1. **Configurable boundary symbol set (`src/config/boundary_symbol_config.{h,cc}`)**
   - Loads user-defined boundary symbols from `user://ignore_boundary_symbols.txt`.
   - Automatically reloads when the file is created, modified, or deleted (no rebuild or IME restart required).
   - Falls back to a built-in default set when the file does not exist.
   - An existing empty or comment-only file disables boundary symbol normalization.

2. **Segment conversion history (`src/rewriter/user_segment_history_rewriter.{h,cc}`)**
   - Treats configured boundary-symbol-only segments as neutral when computing single-segment features (`S`) and neighbor context features (`L`, `R`, `LR`, `LL`, `RR`, `LN`, `RN`).
   - Prevents stale symbol-context entries (e.g. an older `「捜査」`) from overpowering a more recent single-word commit (`そうさ` → `操作`).
   - Records single-effective-segment commits even when the candidate was already rank 0 so symbol-wrapped conversions remain consistent.
   - Also matches/learns boundary-stripped keys when symbols are attached within a single segment.

3. **Prediction / suggestion history (`src/prediction/user_history_predictor.{h,cc}`)**
   - Strips leading/trailing configured boundary symbols when matching history entries (e.g. predicting `「そうさ`, `「そうさ」`, `そうさ」` suggests `「操作`, `「操作」`, `操作」`).
   - Skips boundary-symbol-only preceding history segments for non-empty queries so old bracket bigrams do not distort ranking.

## Customizing the Symbol Scope (No Rebuild Required)

Create or edit `ignore_boundary_symbols.txt` in your Mozc user profile directory:

- **macOS**: `~/Library/Application Support/Mozc/ignore_boundary_symbols.txt`
- **Linux**: `~/.config/mozc/ignore_boundary_symbols.txt`
- **Windows**: `%USERPROFILE%\AppData\LocalLow\Mozc\ignore_boundary_symbols.txt`

### File Format

```text
# Lines starting with '#' (after optional spaces/tabs) are comments.
# Blank lines are ignored.
# ASCII spaces and tabs are treated as separators between symbols.
# Escape sequences:
#   \#  -> literal '#'
#   \\  -> literal '\'
#   \s  -> ASCII space ' '
「」『』（）()［］[]｛｝{}【】〈〉《》〔〕〝〟
"'“”‘’
、。，．,.！？!?：；:;・／/…‥
```

- **Add/remove symbols**: Edit the file and save. Changes apply on the next conversion/prediction.
- **Disable completely**: Leave the file empty (or comments only).
- **Reset to built-in defaults**: Delete `ignore_boundary_symbols.txt`.

To change the compiled-in defaults, edit `kDefaultBoundarySymbols` in `src/config/boundary_symbol_config.cc`.

## Building Installers

- **macOS (`Mozc.pkg`)**: Run `./scripts/mac/mozc_install.sh install` for a local build, trigger `CI for macOS` manually (`gh workflow run macos.yaml --ref <branch>`) and install with `./scripts/mac/mozc_install.sh install --from-ci`, or follow `docs/build_mozc_in_osx.md`.
- **Linux (`fcitx5-mozc.so` / `mozc.zip`)**: Run `./scripts/linux/mozc_install.sh install` for a local build, trigger `CI for Linux` manually (`gh workflow run linux.yaml --ref <branch>`) and install with `./scripts/linux/mozc_install.sh install --from-ci`, or follow `docs/build_mozc_for_linux.md` / `scripts/linux/README.md`.
- **Windows (`Mozc64.msi`)**: Run `.\scripts\win\mozc_install.ps1 install` for a local build, trigger `CI for Windows` manually (`gh workflow run windows.yaml --ref <branch>`) and install with `.\scripts\win\mozc_install.ps1 install -FromCi`, or follow `docs/build_mozc_in_windows.md` / `scripts/win/README.md`.

# ZIPQL — ZIP QuickLook Preview Extension

A macOS QuickLook extension that previews ZIP archives (`.zip`) directly in Finder by pressing the space bar.

Displays the archive's entry list in a table: file name, uncompressed size, compressed size, compression method, and modification date.

![QuickLook Preview](screenshots/app.png)

## Features

- Entry list preview for ZIP archives
- Summary header: file count, folder count, total/compressed sizes, ZIP64 detection, archive comment
- UTF-8 filename support (general-purpose bit 11)
- ZIP64 central directory support
- Encrypted entry indicator
- No external dependencies — pure Swift central-directory reader

## Installation

1. Download `ZIPQLApp.zip` from [Releases](../../releases)
2. Extract the ZIP and copy `ZIPQLApp.app` to `/Applications`
3. Remove the quarantine attribute (required because the app is unsigned):
   ```bash
   xattr -cr /Applications/ZIPQLApp.app
   ```
4. Launch `ZIPQLApp.app` once (this registers the extension with macOS)
5. Select a `.zip` file in Finder and press Space to preview

## Uninstallation

1. Move `/Applications/ZIPQLApp.app` to Trash
2. Run `qlmanage -r` in Terminal to reset the QuickLook cache

## Building from Source

### Run

1. Open `ZIPQLApp.xcodeproj` in Xcode
2. Select the `ZIPQLApp` scheme
3. Product → Run (⌘R)

### Export for Distribution

1. Product → Archive
2. Distribute App → Custom → Copy App
3. Distribute the exported `ZIPQLApp.app`

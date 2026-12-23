# Omnibar

Windows-style taskbar for macOS. One bar per display, window switching, hover thumbnails, pinning, Spaces support, and a Start Menu.

![Omnibar taskbar with Start button and running app tiles](assets/media/omnibar.png)

It runs as a menu-bar accessory (`LSUIElement`): there is no Dock icon except during first-run onboarding. Open **Settings…** from the menu extra, or click the app again after it is already running.

Minimum macOS: 14. Built with Swift 6 and AppKit.

## Demo

Hover a tile for window thumbnails (live captures need Screen Recording). Click a card to switch.

![Hover thumbnails for two Chrome windows](assets/media/screens.png)

Start Menu — search, A–Z apps, pinned grid, and recents:

![Opening the Start Menu from the taskbar](assets/media/menu_open.gif)

Switch windows from the thumbnail popover:

![Switching Chrome windows from hover thumbnails](assets/media/screen_switch.gif)

## Install

```bash
brew install --cask specktronica/omnibar/omnibar
```

After install, grant **Accessibility** in System Settings (on macOS 27.3+, **Privacy & Security → System & App Protection Override** with **Control Your Entire Mac and All Apps** enabled). **Screen Recording** is optional (live hover thumbnails).

## Uninstall

Quit Omnibar first so it can restore the Dock. Then:

```bash
brew uninstall --cask --zap specktronica/omnibar/omnibar
```

`--zap` removes the app, login item, prefs, and caches. It does not reset TCC, untap `specktronica/omnibar`, or delete Xcode DerivedData copies. If Omnibar is already quit, zap can delete the Dock backup without restoring it (Dock left hidden on the right edge, or, from an older build, stuck at the top with a long autohide delay).

From a clone, `make remove` is the full cleanup: it restores the Dock from `omnibar.dock.backup.v1` or the older fully-hidden signature even when the app is not running, deletes `/Applications/Omnibar.app`, `~/Applications/Omnibar.app`, and Xcode DerivedData `Omnibar.app` products, uninstalls the Homebrew cask, untaps `specktronica/omnibar`, unregisters leftover Launch Services copies, removes preferences and caches, resets Accessibility and Screen Recording grants, and deletes the login item. Repo build products (`build/Omnibar.app`, `build/DerivedData`) are left in place. `make clean` deletes those.

## Build

```bash
./scripts/bootstrap.sh
./scripts/build.sh
open build/Omnibar.app
```

`bootstrap.sh` generates `Omnibar.xcodeproj` with XcodeGen. `build.sh` produces `build/Omnibar.app`. It signs with `CODESIGN_IDENTITY` if set, otherwise Developer ID Application, then Apple Development, then ad-hoc. Default configuration is Release.

```bash
make build    # same as ./scripts/build.sh
make test     # regenerate project and run OmnibarTests
make run      # build, kill a running Omnibar, open build/Omnibar.app
make release  # Developer ID sign, notarize, staple, zip to build/Omnibar-<version>.zip
make publish      # GitHub Release + Homebrew tap (needs the zip from make release)
make brew-install # install or upgrade the Homebrew cask
make remove       # uninstall Applications copies, Xcode DerivedData products, Homebrew cask/tap, prefs, TCC, login item
make clean        # delete build/ (app, DerivedData, release zips); leaves an installed copy
```

Or open the generated project:

```bash
./scripts/bootstrap.sh
open Omnibar.xcodeproj
```

The Xcode project is gitignored; `project.yml` is the source of truth.

## Permissions

- **Accessibility** (required): list windows, raise / minimize / close / fullscreen, move and resize for tiling, and read Dock badges. On macOS 27.3+, this permission lives under **Privacy & Security → System & App Protection Override** and requires **Control Your Entire Mac and All Apps** (per-app grants only let Omnibar see the chosen apps). macOS 27.3 also shows a menu bar indicator while Omnibar accesses other apps; its optional Live Activity can be toggled off for Omnibar in that pane.
- **Screen Recording** (optional): live hover thumbnails. Without it, the preview shows the app icon.

macOS records permission grants against the app's code-signing requirement, on the copy Launch Services resolves for the bundle ID. "Quit & Reopen" after a Screen Recording grant relaunches that copy. `make run` signs with Developer ID Application when that identity is in the keychain so local builds match the Homebrew cask.

With an ad-hoc signature the requirement is a per-build `cdhash`, so every rebuild needs a fresh grant: System Settings still shows Omnibar as enabled, but the new binary is not trusted. If that happens, remove the stale entry and grant again:

```bash
tccutil reset Accessibility io.specktronica.omnibar
tccutil reset ScreenCapture io.specktronica.omnibar
```

Run only one copy of Omnibar at a time. Two builds with different signatures share the same bundle ID, and only one can match the recorded grant. If onboarding names another copy, move that copy to the Trash or quit and use it instead.

Launch at login is on by default (`SMAppService`) and can be toggled in Settings → General.

Signing, TCC, and tests are covered in [docs/development.md](docs/development.md).

## Features

- Taskbar at the bottom of each screen, matching the system light/dark appearance (or forced dark)
- Start button: Start Menu, Launchpad, or Spotlight (right-click to choose)
- Show desktop: thin slice on the right of the bar; click to minimize all windows, click again to restore
- Start button logo: color presets, or pick each lobe
- Start Menu with search, A–Z app list, pinned grid, and recent apps
- Tiles with icon, title, and Dock badges (grouped by app by default, or one tile per window); click to raise, click the active tile to minimize (or hide)
- Middle-click a tile for New Window
- Hover thumbnails with configurable delay and size
- Keep in Taskbar, blacklist, New Window, Hide, Quit, Fullscreen, Minimize, Close
- Spaces: show windows on the current Space (minimized windows stay on their last screen); hide the bar in fullscreen Spaces
- Drag to reorder, group by application, icons-only mode
- Multi-monitor: one bar per screen, main-display-only, hide per display
- Window tiling: ⌃⌥← / ⌃⌥→ for halves and quarters, ⌃⌥↑ / ⌃⌥↓ for halves then maximize, with arrow keys sliding a quarter tile to the neighbor in the same row or column; tiles stay above the bar
- Auto-resize overlapping windows, move the Dock to the right edge as a hidden vertical Dock (reverted on quit), auto-hide the bar

See [docs/usage.md](docs/usage.md) for clicks, menus, and every Settings pane.

## Support

Tips are optional and do not unlock features. [Ko-fi](https://ko-fi.com/specktronica), or Settings → About in the app.

Bitcoin:

```
bc1qzd7yvqyyxnz0yd5rrkr3sfathr4ne4zff2a0w8
```

Ethereum (mainnet):

```
0xA949241b60e2E7fC0b82b9cd7fB74b2aF78592F7
```

## Known limitations

- Space membership and fullscreen detection use private SkyLight / CGS symbols (`CGSCopyManagedDisplaySpaces`, `CGSCopySpacesForWindows`, and related). Those can change with macOS releases.
- Moving the Dock to the right and hiding it writes the `com.apple.dock` orientation and autohide preferences, then restarts the Dock. The hidden Dock slides in from the right edge and can cover the end of the taskbar. Quit restores the previous edge and autohide setting. A force-quit can leave the Dock hidden on the right until the setting is turned off or `make remove` runs.
- Launchpad was replaced by **Apps** (`/System/Applications/Apps.app`) on macOS 26+. When the Start button is set to Launchpad and Launchpad is absent, Omnibar opens **Apps** instead, falling back to Spotlight if neither can be opened.
- Ad-hoc signed local builds are not notarized and are not sandboxed. Accessibility and screen capture need the unsandboxed app.
- Window IDs are not stable across logout. Pin order is persisted; in-session window order is not.

## Tests

```bash
make test
```

## Documentation

- [Usage](docs/usage.md) — taskbar, Start Menu, settings, and defaults
- [Architecture](docs/architecture.md) — process layout, scan pipeline, persistence
- [Development](docs/development.md) — generate, build, sign, permissions, tests

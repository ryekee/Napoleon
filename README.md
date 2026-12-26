<p align="center">
  <img src="site/assets/app-icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Napoleon</h1>

<p align="center">
  Switch between individual windows on macOS with <kbd>⌘</kbd> <kbd>Tab</kbd>.<br>
  Type to find a window or <a href="#tile-two-windows-side-by-side">place two windows side by side</a>.
</p>

<p align="center">
  <strong><a href="https://github.com/ryekee/Napoleon/releases/latest">Download for macOS</a></strong> ·
  <a href="https://ryekee.com/work/napoleon/">Try the interactive demo</a> ·
  <a href="https://ryekee.com/work/napoleon/faqs/">FAQ</a> ·
  <a href="https://ryekee.com/work/napoleon/changelog/">Changelog</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/switcher-dark.png">
    <img src="assets/readme/switcher-light.png" width="680" alt="Napoleon shows two Preview windows and a TextEdit document. Sonoma.heic is selected.">
  </picture>
</p>

Two images are open in Preview. To go straight to **Sonoma.heic**, hold <kbd>⌘</kbd>,
press <kbd>Tab</kbd>, type `son`, then release <kbd>⌘</kbd>. The gold highlight
shows which window you’ll switch to. You can search by title, app name, or Pinyin.
Try `gouwu` to find **购物清单**.

## Get started

**macOS 14 Sonoma or later** · Apple silicon and Intel · Free and open source

1. [Download the DMG](https://github.com/ryekee/Napoleon/releases/latest), open it, and drag **Napoleon** into **Applications**. The DMG is signed with Developer ID and notarized by Apple.
2. Launch Napoleon and try the sample windows in **Quick Start**.
3. In **System Settings → Privacy & Security**, enable **Accessibility** so Napoleon can handle shortcuts and focus windows.
4. Enable **Screen Recording** for previews and better window detection across desktops, or skip it to switch using app icons.

Click Napoleon in the menu bar to reopen **Quick Start** or check access in **Settings → Permissions**.

## Switch windows

Tap <kbd>⌘</kbd> <kbd>Tab</kbd> quickly to return to the previous window without showing the switcher.
Keep <kbd>⌘</kbd> held to browse.

| Action | Default controls |
| --- | --- |
| Browse all windows | <kbd>⌘</kbd> <kbd>Tab</kbd> |
| Browse the current app’s windows | <kbd>⌘</kbd> <kbd>&#96;</kbd> (backtick) |
| Move forward or backward | <kbd>Tab</kbd> or <kbd>⇧</kbd> <kbd>Tab</kbd> |
| Move around the grid | Arrow keys |
| Choose a window | Release <kbd>⌘</kbd> or click the center of a card |
| Cancel | <kbd>Esc</kbd> |

**Group by app.** Click the button beside the search field. Each app gets one card,
with its previews fanned out behind the front window. Select a stack, keep holding
<kbd>⌘</kbd>, and press <kbd>&#96;</kbd> to cycle through its windows.

**Close a window.** Hover over a card and click **×** to close just the window shown.
Right-click a stack to see how many windows would close together.
**Close all windows** includes windows hidden by your search.

## Tile two windows side by side

To put a photo next to your notes, open **Settings → Appearance** and turn on
**Click card edges to tile windows**. It’s off by default.

1. Hold <kbd>⌘</kbd> and press <kbd>Tab</kbd>.
2. Hover over either edge of **Sonoma.heic** and click the gold half-screen icon.
3. Open the switcher again and click the opposite edge of **Color Notes.rtf**.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/tiling-dark.png">
    <img src="assets/readme/tiling-light.png" width="580" alt="A gold half-screen icon on the edge of the Sonoma.heic card shows where the window will go.">
  </picture>
</p>

Click anywhere in the left or right quarter of a card to fill that half of the
window’s current display. Click the middle half or release <kbd>⌘</kbd> to switch
without moving the window. In a stack, only the front window moves.

**Screen margin** leaves 8 px around the outside by default. You can set it to
1–20 px. The two windows meet in the middle.

## Customize the switcher

In **Settings → General**, change either shortcut or choose which windows appear.
By default, Napoleon shows windows on the current desktop and full-screen apps.
You can include other desktops, minimized windows, and windows of hidden apps.
When you’re in a full-screen app, desktop windows appear so you can switch back.

In **Settings → Appearance**, preview different card sizes, group windows, hide titles,
or match the system appearance. **Display delay** controls how long you can hold the
shortcut before the switcher appears. The default is 100 ms.

**Hold <kbd>⌘</kbd> in Settings** to reveal shortcuts. Press <kbd>⌘</kbd> <kbd>2</kbd>
to open **Appearance**, then <kbd>⌘</kbd> <kbd>E</kbd> to toggle tiling.
With tiling on, use <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>←</kbd> or
<kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>→</kbd> to adjust the margin one pixel at a time.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/appearance-dark.png">
    <img src="assets/readme/appearance-light.png" width="480" alt="Appearance settings with tiling enabled and shortcut hints beside the tabs, switches, sliders, and thumbnail cache menu.">
  </picture>
</p>

In a settings menu, press the number beside an option to select it. You can also
use <kbd>↑</kbd> and <kbd>↓</kbd> to browse, <kbd>Return</kbd> to confirm,
or <kbd>Esc</kbd> to leave the setting unchanged.

Choose English, 简体中文, 繁體中文, or 日本語 in **Settings → General**.
You can also read the website in
[简体中文](https://ryekee.com/work/napoleon/zh-hans/),
[繁體中文](https://ryekee.com/work/napoleon/zh-hant/),
[日本語](https://ryekee.com/work/napoleon/ja/), and
[Français](https://ryekee.com/work/napoleon/fr/).

## Updates

Napoleon checks GitHub daily by default. A dot on the menu bar icon means an update
is ready to review. Choose **View Update** to read the changes, install now, postpone,
or skip that version.

In **Settings → About → Automatic updates**, choose **Notify Only** (default),
**Install on Quit** to download automatically and install when you quit, or **Off**.
You can still choose **Check for Updates** from the menu bar in any mode.

## Privacy and support

Napoleon processes searches and previews on your Mac. It doesn’t upload diagnostic
reports automatically. Depending on the issue you select, an exported report can
include search text and window titles or cached previews. Review the ZIP before sharing it.

<details>
<summary>Known limitations with Spaces, displays, and some apps</summary>

- If Accessibility can’t reach a window on another Space, Napoleon may bring the app forward without focusing that specific window.
- Full-screen windows and fixed-size windows can’t be tiled. Some apps also set a minimum width larger than half the display.
- With a second display in full screen, the desktop window list can go stale until you visit a desktop again.
- Some Java and SDL apps expose incomplete window information to Accessibility.
- Some window and Space operations use private macOS APIs. Their behavior can change with macOS updates.

</details>

[Report a problem](https://github.com/ryekee/Napoleon/issues/new) with your macOS version,
Napoleon version, the affected app, and steps to reproduce it.

## Development

<details>
<summary>Build, sign, and run Napoleon</summary>

The maintainer workflow requires Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen),
and the project’s Developer ID certificate and private key. Use a full clone because
the build number comes from the Git commit count.

```sh
git clone https://github.com/ryekee/Napoleon.git
cd Napoleon
brew install xcodegen
./script/build_and_run.sh --verify
```

The helper regenerates the Xcode project from [project.yml](project.yml) and builds
into `build/`. Debug and Release share the same signing identity and bundle ID.

```text
Developer ID Application: Shenzhen Hiko Technology Co., Ltd. (JQTFJ8P2T7)
Bundle ID: com.napoleon.Napoleon
```

Before replacing the running instance, the helper verifies the signature and checks
the designated requirement of `/Applications/Napoleon.app` if installed. A build or
signature failure leaves the current instance running. The installed app stays intact.

For a separate fork, configure your own signing identity. Keep the maintainer workflow
on Developer ID and don’t reset privacy permissions to work around signature failures.
Verify Accessibility and Screen Recording separately in the running app.

See [RELEASING.md](RELEASING.md) for signed distribution builds and notarization.
Packaging alone does not publish a GitHub Release.

</details>

<details>
<summary>Run tests and check window switching</summary>

```sh
xcodegen generate
xcodebuild -project Napoleon.xcodeproj -scheme NapoleonCore -destination 'platform=macOS' test
xcodebuild -project Napoleon.xcodeproj -scheme Napoleon -destination 'platform=macOS' test
```

`NapoleonCore` covers window filtering, ordering, selection, and registry logic.
The app tests cover parts of the macOS integration. In the running app, verify that
the shortcut opens the switcher, Esc cancels, and releasing the modifier focuses
the selected window. Check previews with and without capture access, then repeat
on another Space and from a full-screen app.

</details>

## License

[GNU AGPL v3.0](LICENSE) · Copyright © 2026 Ryekee.

*Every window has its Waterloo.*

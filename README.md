<p align="center">
  <img src="docs/icon.png" width="96" alt="CapyBar icon">
</p>

<h1 align="center">CapyBar</h1>

<p align="center">
  Hide the menu bar icons you don't need.<br>
  Easy, free and open source. Made for <b>macOS 27</b>.
</p>

<p align="center">
  <a href="https://github.com/stepn1k/CapyBar/releases/latest/download/CapyBar.zip">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/download-dark.svg">
      <img src="docs/download-light.svg" height="56" alt="Download CapyBar for macOS">
    </picture>
  </a>
  <br>
  <sub>0.6 MB. Smaller than the GIF below.</sub>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-native-F05138?logo=swift&logoColor=white" alt="Native Swift app">
  <img src="https://img.shields.io/badge/dependencies-none-brightgreen" alt="No dependencies">
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/notarized-by%20Apple-8250DF?logo=apple" alt="Signed and notarized by Apple"></a>
  <a href="https://github.com/stepn1k/CapyBar/releases/latest"><img src="https://img.shields.io/github/v/release/stepn1k/CapyBar?label=release&color=blue" alt="Latest release"></a>
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="#whats-next">What's next</a>
</p>

<p align="center">
  <img src="docs/demo.gif" width="480" alt="Switching on apps in CapyBar's settings removes their icons from the menu bar. Clicking the capybara shows them in a panel.">
</p>

Turn on Hide for an app and its icon leaves the menu bar. Click the capybara to see the hidden icons and use them like before. With fewer icons, the ones stuck behind the notch fit again.

## Features

<table>
  <tr>
    <td width="55%" align="center"><br><img src="docs/system.png" width="100%" alt="The menu bar still shows the music that is playing. Under the capybara, the panel holds the hidden apps."><br><br></td>
    <td width="45%" valign="middle">
      <h3>macOS's own icons keep working</h3>
      <p>Only the apps you pick are hidden. Focus, Live Activities, Control Center and the mic and camera indicator stay.</p>
    </td>
  </tr>
  <tr>
    <td width="55%" align="center"><br><img src="docs/keyboard.gif" width="100%" alt="The shortcut opens the panel with the search field ready. Typing “sl” shows the rest of “Slack” in grey, Tab fills it in, and Slack is the only icon left."><br><br></td>
    <td width="45%" valign="middle">
      <h3>Search from the keyboard</h3>
      <p>Set a shortcut, type a name, <kbd>Tab</kbd> fills in the rest, <kbd>Return</kbd> opens its menu.</p>
    </td>
  </tr>
  <tr>
    <td width="55%" align="center"><br><img src="docs/vpn.png" width="100%" alt="The capybara wears a shield. The panel shows the connected VPN under the hidden icons."><br><br></td>
    <td width="45%" valign="middle">
      <h3>See your VPNs</h3>
      <p>The capybara wears a shield while any VPN is on. The panel lists each VPN and its status, connected ones first, even when their icons are hidden.</p>
    </td>
  </tr>
  <tr>
    <td width="55%" align="center"><br><img src="docs/access-indicator.gif" width="100%" alt="Turning on Hide for Access indicator in CapyBar's settings removes the blue indicator from the menu bar."><br><br></td>
    <td width="45%" valign="middle">
      <h3>Hide the macOS 27.3 access indicator</h3>
      <p>From macOS 27.3, a blue pill or a white icon shows when an app controls your Mac: System &amp; App Protection Override. One switch hides both. Off by default.</p>
    </td>
  </tr>
  <tr>
    <td width="55%" align="center"><br><img src="docs/menu-bar-icon.png" width="100%" alt="The menu of the CapyBar icon setting: Capybara, Chevron, Dot, Ellipsis and Grid."><br><br></td>
    <td width="45%" valign="middle">
      <h3>Pick its icon</h3>
      <p>Keep the capybara, or switch to a plain chevron, dot, ellipsis or grid.</p>
    </td>
  </tr>
  <tr>
    <td width="55%" align="center"><br><img src="docs/keyboard-settings.gif" width="100%" alt="In the settings, the arrow keys go down the list. Space shows Slack's icon and hides it again, Option-Up and Option-Down move it, Tab goes to the options and Space turns Hide new apps off and on."><br><br></td>
    <td width="45%" valign="middle">
      <h3>Set it up without the mouse</h3>
      <p>The arrow keys go down into the settings, <kbd>Space</kbd> switches a row, <kbd>Tab</kbd> jumps to the next part. <kbd>⌥</kbd><kbd>↑</kbd> <kbd>⌥</kbd><kbd>↓</kbd> reorder apps.</p>
    </td>
  </tr>
</table>

## Good to know

- **Light.** Native Swift, no third-party libraries.
- **0% CPU when idle.** No background timers.
- **Built on macOS's own setting.** System icons work as usual.
- **Minimal permissions.** No screen or keyboard recording, no Full Disk Access.
- **Private.** No analytics, no accounts. Online only to check for updates, if you allow it.
- **Safe to quit.** Quit CapyBar and every icon comes back.
- **Stays put.** Hidden icons stay hidden after sleep, restarts and app updates.

## Install

With [Homebrew](https://brew.sh):

```bash
brew install --cask capybar
```

Or [download CapyBar](https://github.com/stepn1k/CapyBar/releases/latest/download/CapyBar.zip) and unzip it. Needs macOS 27 or later.

Then open CapyBar and follow the steps it shows.

To update, run `brew upgrade --cask capybar` or open a newer download.

---

Like CapyBar? Give it a ⭐ so others can find it, or support it on [Ko-fi](https://ko-fi.com/Q1Z22BJXA9) ☕

## FAQ

<details>
<summary><b>My menu bar icons are hidden behind the notch. How do I get to them?</b></summary>

Hide the icons you don't need every day, and the rest fit next to the notch again.
</details>

<details>
<summary><b>Is CapyBar an alternative to Bartender, Ice or Hidden Bar?</b></summary>

Yes, for the main job: choosing which icons are shown. CapyBar is free, native and lightweight. It hides whole apps rather than single icons.
</details>

<details>
<summary><b>Why does CapyBar ask me to choose a file?</b></summary>

It's macOS's menu bar list, the protected file that holds the Allow in the Menu Bar switches from System Settings › Menu Bar. CapyBar changes only those switches. To hide the access indicator, it also asks for the file where macOS keeps that setting.
</details>

<details>
<summary><b>How do I remove the System &amp; App Protection Override icon?</b></summary>

In CapyBar's settings, turn on Hide for Access indicator. It hides the blue indicator and the white icon that macOS 27.3 leaves in its place. You then no longer see when an app controls your Mac. [Step by step, and what macOS can do itself](https://stepn1k.github.io/CapyBar/hide-protection-override-indicator/).
</details>

<details>
<summary><b>Why does an icon I hid still show?</b></summary>

macOS lists an app only after its icon first appears, so a new app's icon shows for a moment before CapyBar can hide it. If an icon stays, the panel says why.
</details>

<details>
<summary><b>What happens if CapyBar crashes?</b></summary>

Hidden icons stay hidden. Open CapyBar again to reach them from the panel. To bring them all back, open CapyBar while holding Option, or switch the apps on in System Settings › Menu Bar.
</details>

<details>
<summary><b>Can a macOS update break CapyBar?</b></summary>

It can. Apple doesn't document how macOS stores the Allow in the Menu Bar switches. If an update changes that, CapyBar stops hiding and brings back the icons it can. For the rest, the panel says what to switch on in System Settings › Menu Bar.
</details>

<details>
<summary><b>Why are the macOS warnings so scary?</b></summary>

From macOS 27.3, every app that controls other apps gets these warnings. They list everything the permission could allow, not what CapyBar does. CapyBar only finds menu bar icons and opens their menus. Apart from the macOS settings files you choose, it doesn't read your files, messages or what you type. [See everything CapyBar can access](SECURITY.md#what-capybar-can-access).
</details>

<details>
<summary><b>How do I uninstall it?</b></summary>

Right-click the capybara and choose **Uninstall CapyBar**. It shows your icons again, removes its settings and permissions, then moves itself to the Trash.

Installed with Homebrew:

```bash
brew uninstall --cask --zap capybar
```

Deleted the app by hand? In System Settings › Menu Bar, switch back on the apps CapyBar hid. Then remove CapyBar's settings:

```bash
defaults delete app.capybar.CapyBar
```
</details>

## What's next

You decide. Vote ⬆️ for the [ideas](https://github.com/stepn1k/CapyBar/discussions/categories/ideas?discussions_q=category%3AIdeas+sort%3Atop) you want, or post your own. The ideas with the most votes get built first.

## More

[How it works](docs/HOW_IT_WORKS.md) · [Reliability](docs/RELIABILITY.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [Questions](https://github.com/stepn1k/CapyBar/discussions) · [Report a bug](https://github.com/stepn1k/CapyBar/issues/new/choose)

CapyBar is [MIT](LICENSE) licensed and free.

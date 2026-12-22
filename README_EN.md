# StageDeck — Visual Multi-Monitor Window Deck for macOS

> **Built for creators & multi-screen power users.**  
> A lightweight (~1.1 MB), 100% native Swift/SwiftUI visual window deck that turns your secondary display (or laptop screen beneath stacked monitors) into a live-thumbnail window switcher, quick translator, to-do list, and scratchpad — with optional Notion sync.

[中文文档 →](./README.md)

---

## 🖼️ Real Desk Setup (Stacked 3-Screen Command Center)

> A mechanical keyboard rests directly over the lower half of the bottom monitor, turning the exposed upper strip into a dedicated **StageDeck** control dock for live window switching, instant translation, to-dos, and scratchpad notes. *(Private screen content blurred)*

<table>
  <tr>
    <td width="44%" align="center">
      <img src="./assets/desk_hero.jpg" alt="3-screen stacked desk setup" /><br/>
      <sub><b>Stacked 3-Display Desk Setup</b></sub>
    </td>
    <td width="56%" align="center">
      <img src="./assets/desk_keyboard_deck.jpg" alt="Mechanical keyboard resting on bottom StageDeck screen" /><br/>
      <sub><b>Mechanical keyboard on the bottom display</b> with StageDeck running above it</sub>
    </td>
  </tr>
</table>

### 🎛️ Live UI Close-Ups

<p align="center">
  <img src="./assets/stagedeck_cards.jpg" alt="StageDeck live window cards" width="100%" /><br/>
  <sub>Split by monitor (Top vs. Middle display) with live thumbnails, macOS Space badges, and custom window labels</sub>
</p>

<table>
  <tr>
    <td width="33%" align="center">
      <img src="./assets/panel_translate.jpg" alt="Translator panel" /><br/>
      <sub><b>Translator + Audio + Vocab</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="./assets/panel_todo.jpg" alt="To-Do panel" /><br/>
      <sub><b>To-Do List (Optional Notion Sync)</b></sub>
    </td>
    <td width="33%" align="center">
      <img src="./assets/panel_notes.jpg" alt="Notes panel" /><br/>
      <sub><b>Quick Notes & Clipboard Capture</b></sub>
    </td>
  </tr>
</table>

---

## ✨ Highlights

- **Live-Thumbnail Multi-Screen Switcher**: Automatically detects 2-screen or 3-screen layouts (customizable control display), grouping windows cleanly by monitor with real-time previews.
- **Two Focus Modes**:
  - **Mode A (Stage Exclusive)**: Click a window card to bring it back on its home screen while neatly hiding distracting windows on that same monitor—without touching your other screens.
  - **Mode B (Raise & Focus)**: Click to jump straight to any window across monitors and macOS Spaces.
- **Custom Window Renaming**: Label messy browser/document windows in bold gold text so you instantly recognize each workspace.
- **Built-in Productivity Dock (Collapsible)**:
  - Instant multi-engine translator + phonetics & audio pronunciation (with optional Notion vocabulary logging).
  - Local-first To-Do list & quick Notes scratchpad (works 100% offline, or optionally syncs two-way with your own Notion databases).
- **Zero Bloat, Zero Telemetry**: Pure native Swift/SwiftUI Universal Binary (`arm64` + `x86_64`), ~1.1 MB total, 100% local.

---

## 📦 Quick Install (macOS 13.0+)

### Option 1: Download Prebuilt Universal Binary
1. Download `StageDeck-v2.5.0-macOS-Universal.zip` from **[Releases](../../releases)** and unzip it.
2. Run the included installer script:
   ```zsh
   chmod +x install.sh && ./install.sh
   ```
   *(Because this free open-source release is ad-hoc signed rather than Apple-notarized, `install.sh` clears the macOS quarantine flag with `xattr -cr`. You can also inspect all source code and compile it yourself below.)*

### Option 2: Build from Source
Requires Xcode Command Line Tools (`xcode-select --install`):
```zsh
git clone https://github.com/selftalkboss/StageDeck.git
cd StageDeck
chmod +x build.sh && ./build.sh
./dist/install.sh
```

---

## 🔐 Permissions Required

Grant `StageDeck` two standard macOS permissions in **System Settings → Privacy & Security**:
1. **Accessibility** — to raise/focus windows and switch macOS Spaces.
2. **Screen Recording** — strictly to capture local window thumbnails on-device (nothing ever leaves your Mac).

---

## 🗒️ Optional Notion Sync

StageDeck works out of the box locally with zero configuration. To enable two-way Notion sync, copy [`config/notion.example.json`](./config/notion.example.json) to `~/.config/stagedeck/notion.json` and fill in your own Notion integration token and database IDs.

---

## 📄 License

[MIT License](./LICENSE) — free to use, modify, and share.

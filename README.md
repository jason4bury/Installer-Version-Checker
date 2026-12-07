<p align="center">
  <img src="assets/Installer-Version-Checker.png" alt="Installer Version Checker icon" width="128">
</p>

# Installer Version Checker

Check your saved installers against the newest versions on winget, and download the new ones.

![Version](https://img.shields.io/badge/version-v1.03-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Installer-Version-Checker)

## ✨ Features

Installer Version Checker is a PowerShell/WPF tool for the installers you keep for setting up a PC again. It works out each one's program and version, looks it up on [winget](https://learn.microsoft.com/windows/package-manager/) (Windows' own list of programs and their newest versions), and tells you which are out of date.

- **Folders of installers**: add and remove folders; `.exe`, `.msi` and `.msix` files in them (and the folders inside) are listed.
- **Program and version** from the file name (`Notepad++ 8.5.0 Installer.exe`, `Git-2.40.0-64-bit.exe`) or the file's own details.
- **Check now** looks every program up on winget, four at a time, with a progress bar and Stop. Answers are remembered, so the list shows at once next time.
- **Out of date** (amber), **up to date** (green) or **not found**; show just one kind, or find by name.
- **Change match...** searches winget yourself and picks the right program (remembered), or marks it *Not on winget*.
- **Download newest** saves the newest installer from winget into the same folder, named like your old one with the new version in it (`Notepad++ 8.5.0 Installer x64.exe` becomes `Notepad++ 8.9.9.1 Installer x64.exe`; each follows its own old name), with the name shown to check or change first, then offers to send the old one to the Recycle Bin. Files kept beside it with the same program and version in their names (a licence code in `Beyond Compare 5.2.4.32425 Code (Official).zip`, say) get the new version too, and so does the file inside such a zip; only their names change. Files that may belong but are named differently are listed unticked; tick them, change any new name, or **Add a file...** it missed. **Homepage** opens the program's website.
- Light and dark looks, Help and an About box.

## 🖼️ Screenshots

![Installer Version Checker](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11 with **winget** (App Installer, from the Microsoft Store; it comes with Windows 11).
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- An internet connection for checking and downloading.

## 📦 Installation

1. Download `Installer-Version-Checker-v1.03.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Installer Version Checker.cmd** in the unzipped folder. It makes an **Installer Version Checker** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Installer Version Checker.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Installer Version Checker v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Installer Version Checker.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Installer Version Checker (the shortcut, the Start menu, or **Installer Version Checker.cmd**).
2. **Add folder...** and pick the folder where you keep installers. It checks them straight away.
3. Pick an out-of-date one and press **Download newest**. If a match looks wrong, **Change match...** fixes it.

An installer without a version in its name or details shows *No version in its name*: rename it to include the version (`7-Zip 23.01.exe`) and press **Check now**.

## ⚙️ Configuration

**Where settings live:** everything Installer Version Checker stores is in `%APPDATA%\Installer Version Checker\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

- `settings.json`: the folders, the window's size and the look.
- `matches.json`: which winget program each installer is, and the newest version found last time.
- `Installer Version Checker.log`: checks and downloads, and anything that went wrong.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
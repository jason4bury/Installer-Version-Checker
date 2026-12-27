# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.07] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Checking, Downloading and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.06] - 2026-12-26

### Changed
- Tidy-up behind the scenes: the places where the app quietly carries on after a harmless hiccup (for example a picture that isn't really a picture) are now explained in the code. Nothing changes in how the app works.
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

## [1.05] - 2026-12-25

### Changed
- **Help** now names every button: Use this one in Change match.

## [1.04] - 2026-12-13

### Changed
- Choosing a folder now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.03] - 2026-12-07

### Fixed
- The taskbar and title bar icon is sharp and full size: Windows now gets every size of the icon, not just the small one.

## [1.02] - 2026-12-04

### Changed
- Help names Look again, Check this one and Show in folder.

## [1.01] - 2026-12-01
### Changed
- After a download, As winget named it can be undone: the button becomes Back to my naming and puts your name back.

## [1.00] - 2026-12-01
First release.

### Added
- Folders of installers (.exe, .msi, .msix), added and removed; program and version from the file name or details.
- Check now: each program looked up on winget, four at a time, with progress and Stop; answers remembered.
- Out of date, up to date and not found marked; show one kind; find.
- Change match (search winget yourself) or mark Not on winget; remembered per program.
- Download newest into the same folder, named like the old installer with the new version (files kept with it, such as a licence-code zip and the text file inside, renamed to match), then optionally recycle the old one; Homepage.
- Remembers the window's size and place; light and dark looks, Help and an About box.

# Aevum

[简体中文](README.md) · [Releases](https://github.com/JX1118/Aevum/releases/latest) · [Issues](https://github.com/JX1118/Aevum/issues)

A native iPhone timetable for students. See the next room and start time on your Lock Screen, follow classes and tasks in one daily timeline, or switch to a week grid to find a free afternoon.

<img src="Docs/Images/preview.png" width="480" alt="Daily agenda and week grid in Aevum 4.10">

## Getting started

Aevum requires iOS 26 or later. The app interface is in Chinese. The IPA is unsigned. Sign both the app and the widget extension with compatible provisioning profiles and a shared App Group. Export a local backup before changing bundle IDs or uninstalling.

Set the first Monday, term length and class periods before adding classes. PDF import is designed for text-based timetables from Shandong University of Traditional Chinese Medicine. Check the preview before importing.

## Development

Open Aevum.xcodeproj on macOS with Xcode and the iOS SDK. Run `bash Scripts/test.sh` for local fixtures and `bash Scripts/build.sh` for a verified unsigned IPA in `dist/`. See [build notes](Docs/Build.md).

Schedules work offline without an account. Online features include the school portal, GitHub Releases and an optional DeepSeek assistant using your own key. Never post a real timetable or credentials in public issues.

Copyright © 2026 吉祥. Code is licensed under [GPL-3.0-only](LICENSE). See [brand guidelines](Docs/Brand.md).

# Third-party notices

## remote-bridge-hub

- Project: `xxb26553663-star/remote-bridge-hub`
- Source: <https://github.com/xxb26553663-star/remote-bridge-hub>
- Reference revision: `8a93f321ac71a602300c6cd77f7256fa4b63068e`
- License: GNU General Public License v3.0 only (`GPL-3.0-only`)

The Xiaomi RC003 ATVV UUIDs, microphone command behavior, IMA/DVI ADPCM decoding order, capability parsing, and HID usage mapping in the first Open Voice Bridge adapter were adapted from this project. The macOS implementation uses Apple public frameworks and does not include the upstream Windows injection, VB-CABLE packaging, commercial branding, or customer systems. Other future device profiles do not inherit this attribution unless they actually use the upstream work.

## BlackHole

BlackHole is not bundled, downloaded, or installed by this project. The application can send decoded PCM to any user-selected CoreAudio output device; BlackHole is only a documented optional loopback-device choice.

## RC003 product photo

The RC003 product photo bundled as `RC003-remote-photo.png` was supplied by the user on 2026-07-17 for the physical-button mapping interface. It is preserved at its original 508 x 1030 aspect ratio. Copyright and trademark rights in the photo and depicted products remain with their respective owners; the GPL-3.0-only license for the program does not grant additional rights to this image or the Xiaomi marks.

## Sparkle 2

- Project: Sparkle
- Source: <https://github.com/sparkle-project/Sparkle>
- Bundled version: `2.9.2` (`6276ba2b404829d139c45ff98427cf90e2efc59b`)
- Upstream package SHA-256: `b83e37436774556ed055e0244b297ef2c790e0737393bf65bf495fcbba6eed65`
- License: permissive Sparkle license; the complete text is bundled as `Resources/Sparkle-LICENSE.txt`

Vibe Remote embeds the official universal Sparkle framework so releases can check the project's own appcast, attached to each GitHub Release, and offer user-confirmed upgrades. The build re-signs Sparkle's nested helpers with the same certificate as the host application. Automatic installation is disabled, system profiling is disabled, and the Sparkle private EdDSA key stays in the maintainer's login Keychain (account `vibe-remote`); only the public verification key is committed.

## OsmoDive

- Project: OsmoDive
- Source: <https://github.com/shreyvaughn/osmodive>
- Reference revision: `f54e3f57487f4d355d0c869ed2dde302868e1267`
- License: MIT License (`MIT`), Copyright (c) 2026 Shrey Vaughn

The voice-operation bar (`Sources/XiaomiRemoteBridgeMac/Pilot`) adapts OsmoDive's long-lived Claude Code process, its one-step-per-line action language, its plan-act-look loop and its window capture. Element numbering, risk checks, memory and the remote's controls are this project's own.

```text
MIT License

Copyright (c) 2026 Shrey Vaughn

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## A2UI

- Project: A2UI
- Source: <https://github.com/a2ui-project/a2ui>
- Bundled version: `0.13.0+swift` (`f30d0c1bf36cdb69e6ed3ed412c17737b7b8575f`), pinned exactly in `Package.swift`
- License: Apache License 2.0 (`Apache-2.0`), Copyright 2024 Google LLC; the complete text is bundled as `Resources/A2UI-LICENSE.txt`

Vibe Remote links only A2UI's Swift core (`A2UISwiftCore`) and its core `BasicCatalog`, unmodified, to parse and validate the small A2UI 1.0 panel a shortcut-writing model sends with `ask_user`. The panel is drawn by the app's own SwiftUI views; A2UI's SwiftUI renderer is not used. Apache-2.0 is compatible with this project's GPL-3.0-only license.

## swift-collections

- Project: Swift Collections
- Source: <https://github.com/apple/swift-collections>
- Bundled version: `1.7.7` (`1fafba0208bc3daf47ecd707fc41d2f40c4337e7`), resolved in `Package.resolved` as a dependency of A2UI and swift-json-schema
- License: Apache License 2.0 with Runtime Library Exception (`Apache-2.0 WITH Swift-exception`), Copyright Apple Inc. and the Swift project authors

## swift-json-schema

- Project: swift-json-schema
- Source: <https://github.com/ajevans99/swift-json-schema>
- Bundled version: `0.13.2` (`c0a9375ea9cd3fd47d875c98ed7f027ea61c03cb`), resolved in `Package.resolved`
- License: MIT License (`MIT`), Copyright (c) 2024 Austin Evans; the complete text is bundled as `Resources/swift-json-schema-LICENSE.txt`

Used by A2UI for JSON Schema validation, and by Vibe Remote to declare the panel's one custom component.

## swift-syntax (build time only)

`swift-syntax` `604.0.0` (Apache-2.0 with Runtime Library Exception) is resolved because A2UI and swift-json-schema use Swift macros. It runs only in the compiler while macros expand and is not linked into or shipped with the application.

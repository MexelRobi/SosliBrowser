# SosliBrowser

[![Platform](https://img.shields.io/badge/app-iOS%2018%2B-000000?logo=apple&logoColor=white)](#requirements)
[![Vectors](https://img.shields.io/badge/vectors-iOS%2015%20%E2%80%9327-2ea44f)](#supported-primitives)
[![Language](https://img.shields.io/badge/Swift%205-F05138?logo=swift&logoColor=white)](#project-layout)
[![UI](https://img.shields.io/badge/UI-SwiftUI-1E90FF)](#highlights)
[![Licence](https://img.shields.io/badge/licence-GPL--3.0%20portions-lightgrey)](#credits--licenses)

**A file browser for iOS that reaches directories a normal app sandbox is not allowed to see.**

SosliBrowser is a research tool. It implements several public sandbox-escape primitives as **modular vector nodes**, resolves the container hierarchy through them, and then lets you browse, inspect, edit, download and clean the resulting file system — all from a native SwiftUI app with a terminal-style monospaced UI.

Built for security research: finding bugs, documenting them, and reporting them to Apple.

> **Use it on devices you own.** Everything in this repository is for research and defensive testing. Do not use it to access data that is not yours.

---

## Contents

- [Highlights](#highlights)
- [Supported primitives](#supported-primitives)
- [Project layout](#project-layout)
- [Requirements](#requirements)
- [Build](#build)
- [Using it](#using-it)
- [Troubleshooting](#troubleshooting)
- [Responsible disclosure](#responsible-disclosure)
- [Credits & licenses](#credits--licenses)
- [Disclaimer](#disclaimer)

---

## Highlights

- **Modular exploit registry** — every primitive is a self-contained module that declares its own version range, target vectors and supported listing engines.
- **Six listing backends** — `bad_query`, `pathleak`, `hotd0g`, `inode`, `fts`, `ftw`, selectable per browser session, with automatic fallback.
- **Full file browser** — nested navigation, quick roots, bookmarks, permission + size + date metadata, swipe actions.
- **Forensic-grade listing** — every row carries POSIX type (file/directory/symlink/FIFO/socket/device), exact byte size, modification timestamp and a `[LOCKED]` marker when the sandbox refuses an entry. Sorting by date, size or name; direct path entry; one-tap quick bookmarks for `Library/SMS`, shared `AppGroup` containers and `Library/Caches`.
- **Recursive scan (`find` equivalent)** — depth-limited or unlimited walk from any path, with substring / exact / glob / UUID name matching, exact or ranged byte-size filters and a "modified within X minutes" window. Locked subtrees are counted and skipped, symlink cycles are detected, and the walk is capped (400k entries / 45 s) so a careless scan cannot wedge the device. Falls back to the exploit-backed lister when `opendir` is refused.
- **Magic-byte inspection** — extensionless caches are identified from their first bytes (`bplist`, SQLite, JPEG, PNG, HEIC/HEIF, ZIP, gzip, Mach-O, XML plist, text). Binary plists open deserialised as XML *and* JSON; unknown payloads get a hex/ASCII dump of the first 4 KB.
- **Honest permissions** — access is probed with `access(2)`, not read off the owner bits of `st_mode`. Inside an escaped container the files belong to `mobile`, `_securitynd` or `root`, so `S_IWUSR` reported "R" for entries that are perfectly writable. Rows now show effective access (`RW`/`RO`/`—`) together with the real octal mode, and the Info sheet shows both the symbolic mode and what this process may actually do.
- **Editing, not just viewing** — text and plist files edit in place (binary plists are re-encoded to binary on save, Preferences writes trigger a `cfprefsd` sync, and the first save of any file leaves a `.bak` in `Documents`). SQLite databases edit per row by `rowid` behind an explicit unlock, with a bound-statement `UPDATE` so data cannot break out of the query, plus a read-only-by-default SQL console. A hex mode patches individual bytes at an offset. Write failures are reported on screen instead of dismissing silently.
- **Forensic export** — SQLite databases are exported together with their `-wal`/`-shm` sidecars in a single archive (the newest rows usually live in the journal), and any folder can be packed into a `.zip` — locked entries skipped, symlinks preserved as links, bytes stored uncompressed so the archive is byte-exact.
- **Built-in editors and viewers** — text/plist editor with direct cfprefsd sync, hex viewer, SQLite viewer, media player, PNG editor with CoreImage filters, and a real `.cpbitmap` codec for lock-screen and wallpaper images.
- **Cache cleaner** — scans `Library/Caches` and `tmp` across every discovered container and empties them on demand without touching `Documents` or `Library`.
- **System interaction** — `NOTIFY ALL` to reload SpringBoard settings, and a respring trigger, both wired into the same escape context.
- **Logstream** — every primitive reports what it opened, what it was refused, and why.

---

## How it works

```
ExploitRegistry.all()          one list, every module
        │
        ├── isCompatible()     version gate against UIDevice.systemVersion
        │
        ▼
   run(log:)                   each compatible node consumes its
        │                      sandbox extensions independently
        ▼
 [path: file descriptor]       handles handed back to SosliEngine
        │
        ▼
   claims(path:)               which module owns this path?
        │                      (bidirectional vector matching)
        ▼
 listDirectory(at:engine:)     native or alternative enumeration backend
        │
        ▼
      SwiftUI browser          browse, inspect, edit, clean, export
```

Escape and enumeration are deliberately separate problems. A module can open a
directory it cannot list efficiently, and the engine can enumerate a directory
with any supported backend without re-running the escape.

---

## Supported primitives

| Primitive | Type | Affected iOS | Chain |
|---|---|---|---|
| `bad_query` | MCM path traversal | 26.0 – 26.6, 27.0 | `libsystem_containermanager.dylib` query on container metadata, bypassing the path check |
| `worse_query` | App Group symlink | 26.0 – 26.7.2, 27.2 | App Group container symlink → `containermanagerd` query (class 7) → `container_copy_sandbox_token` → `sandbox_extension_consume` |
| `hotd0g` | XPC bookmark escape | 15.0 – 27.3 (RC) | `siriactionsd` `resolveBookmarkData:` (missing `allowFileBookmarksAccess` check) → forged bookmark → PhotosFileProvider traversal / LocalStorage `fid=<inode>` |

Each module owns its own vector list, so routing stays clean: `bad_query` and `worse_query` operate on `/var/...`, `hotd0g` on `/private/var/...`. A path is handed to exactly one module.

`worse_query` requires the App Group entitlement `group.com.mexelrobi.SosliBrowser`, which is set up in `SosliBrowser.entitlements`.

### Listing engines

Enumerating a directory after the escape is a separate problem from opening it. The registry therefore keeps the escape and the listing independent:

| Engine | How it works | Notes |
|---|---|---|
| `auto` | Picks the primitive's native engine | Default |
| `bad_query` | Native inode brute-force enumerator | Slower, very reliable |
| `pathleak` | `fsgetpath` rewrite of the same algorithm | Considerably faster, same paths |
| `hotd0g` | Native `hd_list` | Used by the `hotd0g` module |
| `inode` / `fts` / `ftw` | Generic POSIX-ish walkers | Manual-only, exposed as overlay buttons in the browser |

If the selected engine is not supported by the active primitive, the app falls back to the native listing and tells you so in the config screen.

---

## Project layout

```
SosliBrowser/
├── SosliBrowser/                       # Xcode project folder
│   ├── SosliBrowser.xcodeproj
│   ├── SosliBrowser.entitlements       # App Group used by worse_query
│   ├── ipabuild.sh                     # unsigned .ipa builder
│   ├── build/                          # build output (git-ignored)
│   └── SosliBrowser/                   # app sources
│       ├── Managers/
│       │   └── SosliEngine.swift       # routing, JIT token handshake, file ops, log
│       ├── Models/
│       │   └── ExploitPrimitive.swift  # protocol, VectorPath, ListEngine
│       ├── Exploits/
│       │   ├── ExploitRegistry.swift   # module registration
│       │   ├── bad_query/              # bad_query.c/.h + BadQueryPrimitive.swift
│       │   ├── worse_query/            # worse_query.m, pathleak.m + WorseQueryPrimitive.swift
│       │   ├── hotd0g/                 # hotd0g shim + Hotd0gPrimitive.swift
│       │   ├── listengines/            # inode_list, fts_list, ftw_list
│       │   └── respring/               # SpringBoard settings reload + respring
│       ├── Views/
│       │   ├── ContentView.swift       # app root
│       │   ├── SosliBrowserContainerView.swift  # in-view tab bar (browser/bookmarks/clean)
│       │   ├── SosliBrowserView.swift  # root map, branch browser, config + logstream
│       │   ├── SosliFileInfoView.swift # metadata, permissions, share/export
│       │   ├── FileViewers.swift       # extension router: hex, SQLite, media, text
│       │   ├── PngEditorView.swift     # raster image editor
│       │   ├── CpbitmapEditorView.swift# .cpbitmap codec + editor
│       │   ├── CacheCleanerView.swift  # per-container cache/tmp cleanup
│       │   └── BookmarksTabView.swift
│       ├── SosliBrowserApp.swift       # @main entry point
│       ├── bridge.h                    # C/ObjC surface exposed to Swift
│       └── Info.plist
├── kill-cfprefsd.sh                    # kill both cfprefsd instances via pymobiledevice3
├── kill-process.sh                     # kill a process by name
├── signal2process.sh                   # send arbitrary signals to a process
└── .shortcuts.toml                     # editor shortcuts for the helper scripts
```

Adding a primitive means adding one folder and one `ExploitPrimitive` conformance, then one line in `ExploitRegistry.all()` — routing, the config screen and the logstream pick it up automatically:

1. `Exploits/<name>/` with `<name>.c/.h` (or `.m`) and `<Name>Primitive.swift`
2. implement `ExploitPrimitive`; its `vectors` decide which paths the module owns
3. add an `#import` to `bridge.h` if you brought C/ObjC code
4. register it: `<Name>Primitive(),` in `ExploitRegistry.all()`

---

## Requirements

- macOS with Xcode (project targets **iOS 18.0** and builds against the iOS 27 SDK)
- An iOS device with a matching version — the primitives are version gated, and the config screen shows which vectors are live
- For sideloading: an unsigned `.ipa` and your preferred signing tool, or a direct Xcode run
- Optional: `pymobiledevice3` for the host-side helper scripts

---

## Build

```sh
git clone https://github.com/MexelRobi/SosliBrowser.git
cd SosliBrowser
```

### With Xcode

1. Open `SosliBrowser/SosliBrowser.xcodeproj`.
2. Set your own bundle identifier and development team; replace the App Group in `SosliBrowser.entitlements` and in `WorseQueryPrimitive.appGroup` if you change it.
3. Build and run on a physical device.

### Signing the `hotd0g` vector (required)

The `hotd0g` module connects to `com.apple.siri.VoiceShortcuts.xpc`. Without the
`com.apple.developer.siri` entitlement the kernel sandbox interrupts that XPC
connection and the module logs `connect failed` / `xpc conn interrupted` in
`LOGSTREAM` — even though the code itself is fine.

- `SosliBrowser.entitlements` declares `com.apple.developer.siri`.
- The App ID in the developer portal must have the **SiriKit** capability enabled,
  and the provisioning profile must be regenerated afterwards; otherwise signing
  fails or the profile silently drops the entitlement.
- A free personal team certificate cannot carry this entitlement. Use a paid
  developer account, or a signing service whose `.mobileprovision` contains
  `com.apple.developer.siri`.
- Verify a profile before sideloading:

  ```sh
  security cms -D -i certificate.mobileprovision | grep -A2 "com.apple.developer.siri"
  ```

### Unsigned `.ipa`

```sh
./SosliBrowser/ipabuild.sh
```

The script builds the `Debug` configuration for `generic/platform=iOS` with code signing disabled, strips the signature and provisioning profile, and packages `build/SosliBrowser.ipa`, ready for re-signing.

---

## Using it

1. **Launch** the app. `ContentView` opens the container with the in-view tab bar (`BROWSER`, `BOOKMARKS`, `CLEAN`), and the engine builds a compatibility list from the registry for the running iOS version.
2. **Open the config screen** (`VECTOR SYSTEM CONFIG`):
   - `PRIMITIVE VECTOR` — the picker selects which module's configuration is displayed and which `VECTOR NODE` is shown; every compatible module still runs on execute, so the picker is a view, not a filter,
   - `LISTING ENGINE (ALL PATHS)` — pick a backend; the screen warns if the current module does not support it and will fall back to native listing,
   - `TARGET VECTORS (MAPPED)` — green link means the vector exists on your iOS version, red means it does not, with the minimum version shown inline.
3. **Execute.** Each compatible node consumes its sandbox extensions and the reachable roots appear under `File System Roots`; progress and refusals land in `LOGSTREAM`.
4. **Browse.** Navigate the tree, use `Quick Roots` for common targets, bookmark folders, or run a global search.
5. **Inspect or edit.** Files route to the right viewer by extension:

   | Extension | Viewer |
   |---|---|
   | `png jpg jpeg gif heic webp bmp tiff ico` | PNG/image editor (filters, rotate, flip, save in place or export) |
   | `mp4 mov m4v avi mkv mp3 m4a wav aac flac ogg` | Media player |
   | `sqlite db sqlite3` | SQLite viewer |
   | `hex bin dylib a o so dat` | Hex viewer |
   | `cpbitmap cpb` | Lock-screen/wallpaper image editor (round-trips without destroying extra layers) |
   | everything else | Text / plist editor (binary plists are converted for editing) |

6. **Clean.** The `CLEAN` tab reports cache and `tmp` usage per container and empties it on request.
7. **Finish the job.** `NOTIFY ALL (RELOAD SETTINGS)` pushes preference changes to SpringBoard; `RESTART SPRINGBOARD (RESPRING)` restarts it.

### Preference editing workflow

If you edit a plist through the browser, the order matters — `cfprefsd` owns the cache:

```
1. Edit the plist in SosliBrowser  ->  SAVE      (value is written to disk)
2. ./kill-cfprefsd.sh                            (daemon respawns, reads your value)
3. NOTIFY ALL in SosliBrowser                    (reload settings)
4. Reboot                                        (flush keeps your value)
```

Helper scripts (`kill-process.sh`, `signal2process.sh`, `kill-cfprefsd.sh`) all talk to the device through `pymobiledevice3` and ask for confirmation before acting.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `VECTOR SYSTEM CONFIG` shows every vector red | The running iOS version is outside every module's range, or the module is not in `ExploitRegistry.all()`. The inline minimum version tells you which side of the gate you are on. |
| An execute run finishes but no roots appear | The handshake worked but the sandbox extensions were refused. Check `LOGSTREAM` — each module logs the exact call and error, e.g. `connect failed: …`. |
| Listing hangs or returns partial results | Switch `LISTING ENGINE` (`pathleak` is typically the fastest, `bad_query` the most reliable). Unsupported engines fall back to native and say so. |
| `worse_query` always fails | The App Group `group.com.mexelrobi.SosliBrowser` is missing from your signature. Re-sign with the entitlement, or change the string in `WorseQueryPrimitive.appGroup` and `SosliBrowser.entitlements`. |
| Edited plist value reverts after a while | `cfprefsd` served its stale cache. Follow the [preference editing workflow](#preference-editing-workflow): save, `./kill-cfprefsd.sh`, `NOTIFY ALL`, then reboot. |
| Helper scripts cannot see the device | `pymobiledevice3` is not installed or the device is not paired/unlocked; run `pymobiledevice3 usbmux list` on the host. |

---

## Responsible disclosure

Every primitive here is based on publicly documented research. The goal is not to weaponise it, but to keep it reproducible while the underlying bugs are reported and fixed. If you find a new issue with this tool, report it to Apple via [Security Research](https://security.apple.com) or `product-security@apple.com` before publishing anything.

Credit belongs to the original researchers — see below.

---

## Credits & licenses

- `hotd0g` — ported from the public PoC by **Simon Münch (lostfnm)**, GPL-3.0.
- `worse_query` / `pathleak` — based on the public PoC by **Taj C (forcequitOS)**, GPL-3.0.
- `bad_query` — MCM path traversal research on `libsystem_containermanager`.
- `.cpbitmap` codec — format documented by [cpbitmap.github.io](https://github.com/cpbitmap/cpbitmap.github.io) (GPL-3.0), Simon Whitehead's 2011 reverse engineering, and dr15's Stack Overflow implementation.

Portions of the exploit code are therefore GPL-3.0. Keep that in mind if you redistribute.

---

## Disclaimer

Provided as-is, for research and educational use on hardware you control. The author is not responsible for misuse, data loss, or damage resulting from running this software.


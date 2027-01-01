# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

solstone-macos is the repository for the solstone app on macOS. The solstone app takes in what you share with it, and all of it goes into your journal. It takes in connected displays at 1 FPS and system/microphone audio in five-minute segments (per-source M4A files remixed at segment boundaries), supports pause, and sends each finished segment to the owner's journal automatically.

## Build Commands

```bash
# Build the package (debug)
make build

# Build the signed .app bundle (Developer ID + hardened runtime + native journal runtime)
make bundle-dist

# Launch solstone.app from the source tree and stream logs (requires bundle-dist first)
make run

# Run tests
make test

# Full CI gate (Swift tests + Python tests)
make ci

# Install local development/build dependencies
make install
make setup

# Clean all build artifacts
make clean

# Reset TCC permissions and defaults for testing
make reset

# Build signed + notarized + stapled DMG (release pipeline)
make release-dmg
```

Signing uses the sol pbc Developer ID identities in the sol-signing keychain. There is no self-signed dev cert.

## Repository Structure

This is a single-package Swift repository using Swift Package Manager with Swift 6.1 and requiring macOS 15.0+.

- **Sources/solstone/** - The solstone app (app layer + recording engine)
- **Sources/ObjCHelpers/** - Objective-C exception catcher target
- **Sources/SolstoneCore/**, **Sources/JournalMarkKit/**, **Sources/JournalLocalAccess/**, **Sources/UpdateKit/**, **Sources/WatchdogKit/** - Libraries shared with the journal app and exported as package products; `Sources/solstone-watchdog/` is the app's one-line watchdog executable
- **Tests/solstoneTests/** - App tests; **Tests/JournalMarkKitTests/**, **Tests/UpdateKitTests/** - shared library tests; **Tests/MacTestSupport/** - test helpers both apps use

The journal app for mac is not in this repository. It is built from `solstone-journal` (`platforms/macos`), which depends on the shared libraries here at an exact commit. When you change a shared library, keep its public API source-compatible or land the journal-side change with the pin bump, and run the journal package's `make ci` against the new commit.

## Architecture

### Sources/solstone/
- **SolstoneCaptureApp.swift** - SwiftUI entry point with MenuBarExtra
- **AppState.swift** - Observable application state, coordinates all managers
- **JournalWindow.swift** - Native journal window (WebKit) with base resolved at open time
- **CaptureManager.swift** - Orchestrates continuous recording with segment rotation
- **SegmentWriter.swift** - Manages individual 5-minute recording segments
- **PerSourceAudioManager.swift** - Manages per-source audio writers, handles dynamic mic join/leave
- **UploadClient.swift**, **SyncService.swift**, **UploadCoordinator.swift** - Handle segment upload, reconciliation, and retry coordination
- **PauseManager.swift** - Tracks pause state with timed auto-resume
- **StorageManager.swift** - File organization and segment directory creation
- **AudioDeviceMonitor.swift** - Monitors audio device additions/removals
- **VideoWriter** - H.264 hardware encoding to .mp4
- **SingleTrackAudioWriter** - Single-source M4A recording with timing metadata
- **AudioRemixer** - Combines readable M4A sources into multi-track output; the finalizer disposes fully copied sources after saving their outcomes
- **SystemAudioCaptureManager** & **CoreAudioProcessTapTransport** - Persistent Core Audio Process Tap (`AudioHardwareCreateProcessTap` + `CATapDescription`) routing computer sound system-wide to `SingleTrackAudioWriter` with self-exclusion only (decoupled from Screen Recording and screen app exclusions)
- **SystemAudioPermission** - Non-prompting `kTCCServiceAudioCapture` preflight and one-shot authorization bridge (`NSAudioCaptureUsageDescription`)
- **ExternalMicCapture** - AUHAL native capture for all microphones
- **MicrophoneMonitor** - CoreAudio device enumeration
- **WindowExclusionManager** - Keeps excluded apps, title-pattern windows and private browser windows out of capture from the first frame of every segment (`ExclusionPlanner` in `WindowExclusionPlan.swift` decides; `AccessibilityTitleReader` serves the opt-in Safari, Chrome, Edge and Brave check)

## Key Design Patterns

- **5-Minute Segments**: Recording splits at clock boundaries (:00, :05, :10, etc.)
- **Multi-Display**: Observes all connected displays simultaneously
- **Per-Source Audio Files**: Each audio source (system + mics) records to individual M4A during segment
- **Dynamic Mic Join/Leave**: Mics can connect/disconnect mid-segment without rotation
- **Audio Remix on Segment End**: Individual M4A files combined into single multi-track output
- **Timing Offset Tracking**: Each source tracks start/end time for proper remix alignment
- **Window Exclusion**: Filters out password managers and private browser windows

## File Paths

Segments: `~/Library/Application Support/Solstone/captures/YYYY-MM-DD/HHMMSS_DDD/`
Config: UserDefaults (standard macOS preferences storage)
Server Key: UserDefaults

## Technical Notes

- Uses @Observable (macOS 14+ Observation framework)
- MainActor isolation for UI-related state
- SCDisplay is not Sendable; DisplayInfo struct used for cross-actor communication
- Segment rotation triggers on display changes and sleep/wake events (NOT mic changes)
- Audio sources write to individual M4A files during segment, remixed at end
- Interleaved track reading during remix ensures AVAssetWriter receives data from all tracks together
- `SingleTrackAudioWriter` uses an RMS threshold only to batch silent buffers while writing

## String catalog

- Author native interface copy in i18n/catalog/source/en-US.ftl with a translator sidecar in i18n/catalog/meta. This includes menu items, settings, alerts, notifications, accessibility text, terminal messages and localized app metadata.
- Regenerate with the compiler pinned in i18n/compiler.json, following i18n/README.md. Use the generated MacStrings calls; never add English defaults beside them or edit generated resources alone.
- Use complete messages with named values and native cardinals. Keep technical identifiers, protocol records, logs and external application-title matchers separate from translated presentation.
- Each shared library owns its resource bundle. Keep public APIs source-compatible; a consumer receives the committed native resources when it updates its dependency.
- Only approved languages belong in production resources. Pseudo resources are local verification artifacts.

## Logging

Uses macOS unified logging (`os.Logger`) with subsystem `app.solstone.observer`. Categories: `general`, `capture`, `audio`, `upload`, `setup`, `storage`. See the `live-logging` skill for full details.

```bash
# Stream logs in real-time (use full path — fish has a `log` builtin)
/usr/bin/log stream --predicate 'subsystem == "app.solstone.observer"' --level debug

# Filter by category
/usr/bin/log stream --predicate 'subsystem == "app.solstone.observer" AND category == "audio"' --level debug
```

## Skills

Specialized knowledge packs in `skills/`, symlinked from `.claude/skills/` and `.agents/skills/`. Each contains a `SKILL.md` with codebase-grounded patterns and optional `reference/` files for supplementary material.

| Skill | When to use |
|-------|------------|
| `swift-concurrency` | Writing or reviewing concurrent code, resolving strict concurrency compiler errors, making isolation decisions (@MainActor vs actor vs @unchecked Sendable) |
| `screencapturekit` | Working with SCStream, SCContentFilter, display capture, window exclusion, or frame status optimization |
| `coreaudio-hal` | Working with AudioObjectPropertyAddress, device enumeration, property listeners, device pinning, or transport types |
| `av-media-pipeline` | Working with H.264 encoding, AVAssetWriter, AVAudioEngine, audio format conversion, the remix pipeline, or SoundAnalysis |
| `macos-app-lifecycle` | Working with MenuBarExtra, TCC permissions, login items, graceful shutdown, configuration, or DMG packaging |
| `live-logging` | Debugging the running app with log stream, adding log statements, Logger categories, privacy annotations, or troubleshooting logging issues |

## Brand

- Sync vendored brand SVGs with `make brand-sync` (writes into `assets/`).
- The brand source directory is kept outside this repo; set `BRAND_DIR=/path/to/brand make brand-sync` to point at it.
- `Sources/solstone/Resources/Assets.xcassets/AccentColor.colorset/` carries canonical `solOrange` (`#E8913A`) for the mark accent. `#B06A1A` is orange ink for text, links, and focus rings only; do not use it for the mark.
- Render PNGs from the SVG sources via `make icons` — never downsample a larger PNG.
- `assets/AppIcon.icon` is the layered app icon for macOS 26 and later. `make app-icon` compiles it when a bundle is assembled. `AppIcon.icns`, from `assets/icon-app.svg`, is the fallback and the About window's artwork.
- Data covenants: no analytics, no tracking, no telemetry, no phone-home — see sol pbc charter.


## Engineering Principles

sol pbc's coding standards, distilled — inlined because a coding agent working
in this repo can't read the private org standards.

- **Honest state, always earned.** Never render an "observing" / "uploaded" / "ok" state unless the durable fact is true; derive presentation from the authoritative lifecycle and fail closed on unknown. Green is the hardest state to display.
- **Fail clearly, never silently.** Surface capture / upload / permission failures via `os.Logger` at the right category; never swallow an error into a success-looking path. A liveness-dependent wait (notarization, archive, codesign) needs a timeout — a hung process fires no completion signal.
- **Shared protocols are code, not prose.** When a token / identifier vocabulary is consumed by 2+ systems (e.g. the AX / automation token set this app emits to a test harness), it must be a generated, committed, drift-gated artifact from one Swift source of truth — not a hand-maintained prose table that can drift out of sync with what the app emits.
- **KISS / YAGNI.** Add background modes, fallbacks, and lifecycle scaffolding only when a concrete scenario requires it. No speculative machinery; no backwards-compatibility shims — update call sites directly.
- **Verify before you claim.** ScreenCaptureKit / CoreAudio / AVFoundation behavior is verified against the live API and real hardware, not recalled, before it lands in code or a commit.

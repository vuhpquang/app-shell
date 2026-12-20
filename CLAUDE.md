# app-shell — notes for Claude

The shared "shell" of the owner's own macOS apps: self-update from GitHub Releases, About + What's New,
the Settings window shell. Repo `vuhpquang/app-shell` (public), branch `main` (push freely).
Swift package `AppShell`, macOS 13+ (Padlet's floor), Swift 6 language mode, `swift-tools-version:6.0`
(consumers with older manifests can still depend on it).

Used by LaunchApp, Padlet, ZenTask (macOS) as a git submodule at `Vendor/app-shell` + `.package(path:)`
(xcodegen: `packages: AppShell: path:`). Not used by Wisp / Quickcast (forks: upstream merges stay clean)
nor DevKit / Portfolio / Android (other stacks) — they follow the conventions in the hub rule
`.claude/rules/app-shell.md` instead. Spec + plan: `docs/superpowers/`.
Design system: `DESIGN.md` (look, tokens, components, render recipe, known gaps). Read it before UI work.

## Commands

```bash
swift build && swift test
swift run AppShellPreview /tmp/appshell-shots     # About, What's New, Settings panes → PNG, light + dark
APPSHELL_LIVE=vuhpquang/launch-app:dmg:com.vuhpquang.launchapp swift test --filter LiveTests
APPSHELL_LIVE=vuhpquang/zentask:zip:ZenTask-:com.vuhpquang.zentask swift test --filter LiveTests
#   real GitHub release → download → stage + verify (no swap)
```

In an app's DEBUG build, `APPSHELL_PRETEND_VERSION=0.0.1` makes the updater see an update.
TelemetryKit in DEBUG sends nothing (and queues nothing) unless `APPSHELL_TELEMETRY_SEND=1`;
`APPSHELL_TELEMETRY_LOG=1` prints each event and payload instead of sending.

## Adopting TelemetryKit in an app

1. Add the product: `.product(name: "TelemetryKit", package: "AppShell")` (xcodegen: `- package: AppShell
   product: TelemetryKit`).
2. In the app's `App/AppShell+<App>.swift` (where `AppIdentity.<app>` lives), at launch:
   `Telemetry.configure(source: "<app-depot slug>", identity: .<app>)` — the slug from the hub's
   `docs/app-depot-apps.json` (`launch-app`, `padlet`, `zentask-macos`, `calslide`, …), which Pulse allow-lists.
3. At feature entry points: `Telemetry.shared?.track("feature_opened", ["feature": "folders"])`.
   Names `^[a-z][a-z0-9_]{1,47}$`, prop keys `^[a-zA-Z][a-zA-Z0-9_]{0,31}$`, ≤ 16 props, no personal
   data (no names, paths, file or task content).
4. Settings → Updates gets the "Privacy" switch by itself; apps with their own Updates UI place
   `ShareUsageDataRow(settings: Telemetry.shared!.settings)`.
5. Release notes mention it ("Shares anonymous usage data; turn it off in Settings → Updates").

## Layout

- `AppShellCore` — `Author` (the ONLY place the author's name, links, copyright format and logo live;
  `Author.logoPNG` is base64 in `AuthorLogo.swift`, regenerate it from the portfolio's `public/brand/`),
  `AppIdentity` (per-app values: name, tagline, repo, first year, accent, credits, What's New mode),
  `Version`, `LaunchAtLogin`, `ShellTokens` (spacing/sizes; views use these, never literals).
- `UpdaterKit` — `Release` + `AssetMatcher` (pure), `Updater` (`ObservableObject`, `@MainActor` state
  machine), `Installer` (stage DMG/zip, verify bundle id + `codesign --strict` + own designated
  requirement, detached swap script), `UpdateTransport` (URLSession; fakes in tests),
  `UpdateSettingsStore` (apps adapt their own storage so keys never change; `UserDefaultsUpdateSettings`
  for new apps: `appShell.updates.autoCheck/autoInstall`).
- `UpdaterKit` also has `CatalogTransport(catalogURL:slug:)` (update source = the vuhpquang.com catalog
  instead of GitHub) and `ExternalInstaller` (install/replace OTHER apps: `stage`, static
  `satisfies(_:requirement:)` / `designatedRequirement(of:)`, `@MainActor replace(target:with:relaunchArguments:quitTimeout:)`;
  it quits only a running app whose bundle is the target (`isSameBundle`: symlinks resolved, standardised),
  via the injectable `AppProcessControlling` (`ExternalInstaller(process:)`), so tests never touch real apps;
  a failed swap after a quit reopens the old copy). `Updater.unreachableMessage` names the update source;
  `AppIdentity.tagPrefix` ("v" default) for repos whose tags aren't `vX.Y.Z`; `WhatsNewWindow.show(transport:)`.
- `AboutKit` — `AboutView`, `AuthorFooter` (with `AuthorLogo`), `AboutWindow`, `UpdateStatusLabel`/`UpdateActionButton`,
  `WhatsNewTracker` (`appShell.lastSeenVersion`; silent first run), `WhatsNewView`/`WhatsNewWindow`,
  `ReleaseNotes` (Markdown → blocks).
- `SettingsKit` — `SettingsShell` (app panes, then Updates + About), `SettingsShellStyle` (optional
  general styling for themed apps), `UpdatesPane`, `AboutPane`, `LaunchAtLoginRow`, `ShareUsageDataRow`.
- `TelemetryKit` — `Telemetry` (`@MainActor`; `configure(source:identity:endpoint:settings:transport:)` sets
  `Telemetry.shared` and records `app_launched` / `app_updated`; `track(_:_:)`, `trackUpdate(from:to:)`,
  `flush()`), `TelemetryValue` (string/int/double/bool literals), `TelemetrySettings` +
  `UserDefaultsTelemetrySettings` (`appShell.telemetry.enabled`, default on), `TelemetryTransport`
  (URLSession; fakes in tests), `TelemetryClock`. Keys: `appShell.telemetry.installId` (random UUID),
  `.lastVersion`, `.day`/`.dayCount` (500/day cap). Queue: `Application Support/<bundle id>/telemetry-queue.json`.
  Wire format = the Pulse spec (`projects/pulse/docs/superpowers/specs/2026-12-20-pulse-design.md`); the
  user agent must not be a bare `Name/1.0` (Pulse's bot filter drops those).
  SettingsKit's `ShareUsageDataRow` is its switch; `UpdatesPane` adds a "Privacy" section when `Telemetry.shared != nil`.
- `AppShellPreview` — dev-only renderer, not a product.

## Rules

- Per-app differences come in as values (`AppIdentity`, `AssetMatcher`, `UpdateSettingsStore`,
  `SettingsShellStyle`). Never branch on which app is running.
- `ObservableObject`, not `@Observable` (macOS 13). macOS 14+/26 APIs only behind `if #available`.
- **No resources in the package** (no `resources:`, no `Bundle.module`). LaunchApp and Padlet copy only the
  executable into their `.app`, so a SwiftPM resource bundle would be missing at runtime (`Bundle.module`
  then crashes once `.build` is gone), and Xcode apps fail to sign the bundles with a named identity.
  Strings are plain English literals; images come from SF Symbols or the app's own bundle.
- Never weaken update verification. Changing `Installer` means re-running the live tests for a DMG app and
  the zip app.
- A change here ships nowhere until an app bumps its submodule: commit + push here (tag `vX.Y.Z` for
  notable changes, note it in `CHANGELOG.md`), then in each app `git -C Vendor/app-shell pull`,
  build + test, commit `chore: bump app-shell`, release.

GitNexus can't parse Swift; don't run `npx gitnexus analyze` in this repo.
In the hub, bump the pointer with `git add projects/app-shell` and commit `chore: bump app-shell submodule`.

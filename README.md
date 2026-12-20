# app-shell

The shared "shell" of [vuhpquang](https://github.com/vuhpquang)'s macOS apps (LaunchApp, Padlet, ZenTask):
one self-updater from GitHub Releases, one About window and What's New, one Settings window shell.

| Product | What it gives an app |
|---|---|
| `AppShellCore` | `Author`, `AppIdentity`, version compare, `LaunchAtLogin` |
| `UpdaterKit` | `Updater`: check GitHub Releases, download DMG/zip, verify, swap, relaunch |
| `AboutKit` | `AboutView`, `AboutWindow`, `WhatsNewTracker`, `WhatsNewWindow` |
| `SettingsKit` | `SettingsShell` (sidebar + grouped forms, Updates + About panes), `LaunchAtLoginRow`, `ShareUsageDataRow` |
| `TelemetryKit` | `Telemetry`: anonymous usage events (launches, updates, features) to Pulse, queued on disk, sent in batches; on by default with a switch in Settings → Updates |

Apps include it as a git submodule at `Vendor/app-shell` and depend on it by path:

```swift
.package(path: "Vendor/app-shell")
```

Usage data (TelemetryKit), once at launch and at feature entry points:

```swift
Telemetry.configure(source: "launch-app", identity: .launchApp)   // records app_launched / app_updated
Telemetry.shared?.track("feature_opened", ["feature": "folders"])
```

It sends a random install id, app version, macOS version, Mac model, locale, time zone and screen size
with each batch; never names, files or content. DEBUG builds send nothing unless
`APPSHELL_TELEMETRY_SEND=1` (`APPSHELL_TELEMETRY_LOG=1` prints the payloads).

macOS 13+. Swift 6 language mode. `swift test` runs the tests.

## License

MIT. See [LICENSE](LICENSE).

© 2026 Ha Phung Quang Vu · [vuhpquang.com](https://vuhpquang.com)

---
name: app-shell
platform: macos
appearance: light+dark
tokens: Sources/AppShellCore/ShellTokens.swift
dials:
  variance: 1              # deliberately stock: these surfaces must feel like macOS, the same in every app
  motion: 1                # none beyond system controls and progress
  density: 4               # About is airy and centred; Settings follows the system grouped form
fonts: system
accent: "system"           # each app tints its own shell (SettingsShellStyle / the app's .tint)
---

# app-shell design

## 1. The look

app-shell is the part of every macOS app that **isn't the product**: the About window/pane, What's
New, the Settings window shell (sidebar → grouped-form panes, the app's pages first, then Updates and
About) and the update status. It should look like **stock macOS**, identical in LaunchApp, Padlet,
ZenTask and App Depot, so the apps read as one family. About is a centred column: 112 pt icon, name,
the app's own tagline, `Version X (build)`, update status with Check for Updates / Install Update,
What's New and Report Issue buttons, a divider, the author's round `{VU} HA` logo, "Made by Ha Phung
Quang Vu", links `vuhpquang.com · GitHub · LinkedIn · Source code`, credits ("Built on …") and the
copyright. Hub rule and the order of everything: `.claude/rules/app-shell.md`.

Load-bearing ideas:

1. **Stock first.** System window chrome, `NavigationSplitView` sidebar, `Form { }.formStyle(.grouped)`,
   standard buttons and switches. No custom-drawn controls.
2. **One identity, everywhere**: `AppShellCore/Author.swift` is the source of the author name, links and
   copyright; apps copy it verbatim when they can't import it.
3. **Apps style the shell only through `SettingsShellStyle`** (sidebar icon tint, backgrounds, fixed
   size, row selection); controls inside the forms are never restyled.
4. **Natural size**: About is laid out at its fitting size; check it that way.

## 2. Identity and references

- macOS System Settings and stock About panels: the layout vocabulary.
- The author identity and the round logo (`AuthorLogo`, `https://vuhpquang.com/brand/vuha-logo-circle-*`)
  are the owner's; nothing else is branded here — each app brings its icon, name, tagline and tint.

## 3. Tokens

`Sources/AppShellCore/ShellTokens.swift` — views in AboutKit / SettingsKit use these, never literals.

| Role | Value |
|---|---|
| Spacing | xxs 2 · xs 4 · s 8 · m 12 · l 16 · xl 24 · xxl 32 |
| Sizes | About icon 112, pane icon 72, author logo 32, About width 420, What's New 480 × 420, notes max height 160, Settings 720 × 500, sidebar 200 |
| Radius | card 10 |
| Colour | system semantic colours and the app's tint only |

## 4. Typography

System text styles: app name `.title` bold, tagline and version `.callout`/`.subheadline` secondary,
links in the link colour, release notes as headed bullet lists (`ReleaseNotes`), copyright `.caption`.

## 5. Components

- `AboutKit`: `AboutView` (window and pane variants), `UpdateStatusView`, `ReleaseNotes` (renders the
  GitHub release body: `## What's new` / `## Fixes` / bullets), `WhatsNewTracker` (once per version;
  `.automatic` for window apps, `.menuItem` for background apps), `Windows` (About / What's New
  windows).
- `SettingsKit`: `SettingsShell` (sidebar of app panes, then Updates and About), `SettingsShellStyle`,
  `Panes` (Updates pane: status + button, "Last checked …", notes of an available update, "Check for
  updates automatically", "Install updates automatically" disabled while auto-check is off; then a
  "Privacy" section with `ShareUsageDataRow` when the app configured TelemetryKit — a stock switch whose
  label carries the footnote as its second line).
- `AppShellCore`: `AppIdentity`, `Author`, `AuthorLogo`, `LaunchAtLogin` (`LaunchAtLoginRow` for
  background apps), `Version`.
- `UpdaterKit`: no UI of its own beyond the states the views show.

## 6. Layout and density

About: one centred column, 420 pt wide, fitting height. Settings: 720 × 500 minimum (an app may fix the
size via `SettingsShellStyle.windowSize`), 200 pt sidebar, grouped form detail with footers for
explanations ("Updates come from the app's GitHub releases.").

## 7. Depth, materials, glass

The window's own materials (sidebar, titlebar). Nothing custom.

## 8. Motion

None of its own. Progress indicators while checking/downloading are system controls.

## 9. States

Update status: up to date · checking · available (with notes, Install Update) · downloading ·
installing · failed (says what happened, Try Again). A background check never replaces an
"available" or "failed" state the user hasn't acted on and never shows an error. First run with no
version recorded: What's New stays silent.

## 10. Do's and don'ts

- Do keep the About order exactly as in `.claude/rules/app-shell.md`; author identity only from
  `Author.swift`.
- Do look at `about-natural-{light,dark}.png` (fitting size) before rolling a layout change to an app
  (a fixed-frame snapshot once hid an About window collapsed to 170 pt).
- Do keep the package free of resources (`Bundle.module`): SwiftPM-built apps don't ship them.
- Don't branch on which app is running; apps pass values (`AppIdentity`, `SettingsShellStyle`).
- Don't restyle native controls inside the forms.

## 11. Render recipe

```bash
swift build && swift test
swift run AppShellPreview <dir>
```

Writes `about`, `about-natural` (fitting size — the one to check), `whatsnew`, `settings-updates`,
`settings-about`, `settings-themed` (a `SettingsShellStyle` example), each `-light/-dark.png`.
`settings-updates` includes the Privacy section (the preview configures a `Telemetry` that sends nothing). The
preview uses a stand-in app (LaunchApp's name and a folder icon) and pretends version 1.5.0 is
available.

## 12. Known gaps

- In the dark Settings renders the sidebar icons are nearly invisible (very dim on the dark sidebar);
  likely the offscreen inactive-window state, but verify on a live app before relying on it.
- The preview shows "Version 0.0.0 (0)" for the stand-in app; fine for layout, not for copy review.

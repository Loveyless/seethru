# Architecture

```
Sources/
  PrivateAPI/    every private symbol, resolved with dlsym, behind protocols
  SeethruCore/   engine: window listing, backends, rules, hotkeys, AppModel (no SwiftUI)
  Seethru/       menu bar app: MenuBarExtra, settings, onboarding
Tests/SeethruCoreTests/
tools/           test_window.swift: a throwaway window for stress-testing
```

## Flow

`AppModel` (main actor, `@Observable`) ticks once a second and on app launch/quit/activate notifications:

1. `CGWindowService.snapshot()` lists windows; `WindowFilter` keeps layer-0, on-screen, non-tiny, non-own windows.
2. Managed windows that vanished from the on-screen list are checked with `windowExists` (a mirrored original is parked
   off-screen and may drop out of the list) and kept in the UI from a cache.
3. `RuleApplier.plan` decides which per-app rules apply to windows not handled yet. A window the user resets by hand
   is marked handled and not re-dimmed.
4. Changes go to the `OpacityBackend`.

## Backends (`OpacityBackend`)

| | In-place (default) | Parked (click-through / always-on-top) |
|---|---|---|
| How | original stays put; above it two click-through panels: a backdrop (display capture without the window) and a live copy at alpha < 1 | copy in an overlay, original moved off-screen with Accessibility, the strip macOS leaves visible covered by a backdrop panel |
| Result | alpha x window + (1 - alpha) x backdrop | same look |
| Input | real: clicks, scroll and typing reach the real window | forwarded with `CGEvent.postToPid` (unreliable: Chrome ignores it), so only useful with click-through |
| Permissions | both are required at first launch; the app is gated until granted | same |
| If Seethru dies | nothing to restore | `hidden-windows.json` journal moves windows back on next launch |


In-place details (`Mirror/InPlaceSession.swift`, `Mirror/BackdropCover.swift`, `Mirror/BackdropHub.swift`):

- **Stacking.** Both panels use the floating window level, so they stay above the original whatever the app does with its own
  stacking (a click raises the window; at normal level that made the transparency vanish for a moment). Windows that really are
  above the original (another app's window, a popup) are cut out of the panels with a rounded-rect mask (`HoleMask`), computed
  from one window-list snapshot per tick. Tiny windows of the app itself (e.g. the traffic lights) are not cut out.
- **One timer for everything.** `StackCoordinator` runs one timer and takes one `CGWindowList` snapshot per tick for all
  sessions; it also reacts immediately to mouse clicks. (An earlier version had one timer and two list queries per session and
  re-ordered the panels 60 times a second per window, which was the main cost: WindowServer +25-30 points of one core with three
  windows, +9 now.) The snapshot is the expensive part (~1.5 ms with 30 windows), so the timer only runs at 60 Hz while something
  moves — a session reporting a moved or resized window, or a mouse button or drag — and at 10 Hz otherwise: 9% of a core
  becomes 1.5%. A window that moves itself is noticed within 100 ms and followed at 60 Hz from then on.
- **Frame rate follows the window.** ScreenCaptureKit keeps sending frames for a window that has not changed, and every frame
  costs a layer assignment and a composite, so a still window is captured at 10 fps and a drawing one at 60. "Still" is decided
  on the capture queue by comparing 256 samples with the previous frame: a blinking caret or a clock changes a sample or two and
  does not count, real motion does. Any click, drag or scroll puts every session back to 60 fps *before* the frames arrive, so
  nothing the user does starts at 10 fps. The shared display capture behind the panels uses the same sampler and rate controller,
  dropping to 10 fps while the background is still and waking to 60 fps on motion, input, or cover movement.
- **Shared backdrop.** One display capture per display serves all backdrop panels on it: it covers the union of their
  rectangles, excludes all Seethru windows and all managed originals, and each panel shows its own crop via `contentsRect`.
  Known limit: two overlapping transparent windows see through each other's original.
- **Recovery.** If a capture stops on its own (display change, sleep) it is restarted; a session gives up only after repeated
  failures within a minute. A hidden or minimized window is looked up in the full window list (it is missing from the on-screen
  list but still exists); its captures are stopped until it is back.
- **Captures that stop carrying the window.** ScreenCaptureKit can keep a stream alive while what it sends no longer contains
  the window, so the overlay sits on a blank or white window until the capture is rebuilt — the manual workaround is "Reset all"
  plus setting the opacity again. `FrameSampler` judges frames on the capture queue four times a second, never locking a surface
  on the main thread, and tells one flat colour from a fully transparent frame (no window content at all: the panels step aside
  instead of drawing a hole) and from content. `CaptureWatchdog` asks for a rebuild once frames have been flat for a second: the
  panels hide, which unoccludes the window and is also what makes an app that stopped drawing repaint; the stream is recreated
  from fresh shareable content; the panels come back as soon as frames show anything at all, flat or not. A rebuild that
  produces no window content whatsoever leaves the panels off, so the real window shows instead of a hole, and counts against
  the budget. A window that really is one colour is accepted after that first rebuild, so a blank page cannot make it blink, and
  `recoveryBudget` stops a capture that keeps going flat. `FrameSink` only accepts frames from the stream it was told to expect,
  so frames still in flight from a replaced capture cannot paint the blank picture back over the new one. In-place mode only:
  a parked copy has no watchdog.
- **Never lose the transparency quietly.** Every path that hides the panels is either temporary by design (a rebuild, a window
  that is not on screen) or logged: a session that has no reason to be hidden puts its panels back, a rebuild that cannot start
  a capture is retried instead of ending the session (four failures in a row is what ends it), and a capture that keeps coming
  back empty is rebuilt again every 8 seconds rather than being accepted. All of it goes to `log show --predicate 'subsystem ==
  "io.github.seethru"'`, so a report of "the transparency stopped working" can be traced instead of guessed at.
- The panels never hide when Seethru is not the active app (`hidesOnDeactivate = false`, `canHide = false`).

## Safety

- `shutdown()` runs on quit, SIGTERM, SIGINT, SIGHUP and restores every window.
- In-place mode never moves anything. Before parked mode moves a window, its home position goes into `hidden-windows.json`. If Seethru dies
  (crash, SIGKILL) the next launch moves those windows back (`MirrorBackend.recoverHiddenWindows`).
- After sleep/wake every managed window is restored and re-applied.
- Backends verify instead of trusting return codes; failures show as a message in the menu.

## Persistence

`~/Library/Application Support/Seethru/rules.json` (versioned, atomic writes, migrated by `RulesMigrator`; an unreadable or
newer file is moved to `rules.json.bak`, never overwritten), `hotkeys.json` (custom global shortcuts), and `hidden-windows.json`. The backend choice is in `UserDefaults`.

# Conga

A macOS menu bar app for switching AeroSpace windows and workspaces with a four-finger
trackpad swipe. Swiping four fingers sideways fades in large previews of the focused
workspace's windows along the bottom of the screen, the focused window outlined; moving the
fingers sideways moves the outline along them, and lifting focuses the outlined window. A
sideways swipe released before the previews are fully shown, or swiped back, cancels.
Swiping on up opens a glass row of squares above the previews, one per numbered AeroSpace
workspace, each showing previews of its windows with the workspace number over them. The
outline moves up to the focused workspace, moving sideways moves it along the row while the
previews below show the outlined workspace's windows, and lifting switches to it;
swiping back down drops the outline into those windows. Swiping four fingers up opens
straight onto the row, the outline on the focused workspace, with the previews below fading
in at the same time. Swiping while a click is held on a
window carries that window instead: the row opens at once, and releasing the click moves the
window to the outlined workspace.

## Commands

```sh
swift build            # debug build
scripts/test.sh        # unit tests (extra args are passed to `swift test`)
pre-commit install     # once: format and check on every commit
pre-commit run --all-files   # swift-format, whitespace, newlines, conflict markers, large files, YAML
scripts/bundle.sh      # release build wrapped in build/Conga.app, signed (see Signing below)
open build/Conga.app
build/Conga.app/Contents/MacOS/Conga --preview-overlay 1     # hold the overlay fully shown, on the windows
build/Conga.app/Contents/MacOS/Conga --preview-overlay 1 --preview-raise 1   # with the workspace row open
build/Conga.app/Contents/MacOS/Conga --log-touches > build/touches.log   # record raw touches and clicks (quit the running app first)
build/Conga.app/Contents/MacOS/Conga --haptic-test 1 6   # play trackpad actuations, to compare by touch (a finger on the trackpad)
```

Use `scripts/test.sh` rather than bare `swift test`: the machine this was built on has only
the Command Line Tools (no Xcode), where SwiftPM does not find the Swift Testing macro plugin
by itself. For the same reason there is no Xcode project and no XCTest; tests use Swift Testing.

CI (`.github/workflows/test.yml`) runs `scripts/test.sh` on a `macos-26` runner for pushes to
`main` and for pull requests. A second job there runs `pre-commit run --all-files` and
fails if it changes anything. Formatting is swift-format pinned to a release by
`scripts/swift-format.sh`, which builds it into `build/tools/` on first use (a few minutes),
not the toolchain's `swift format`, because the runner's Xcode can ship an older Swift than
the machine committing; configured by `.swift-format` (4-space indent, 120 columns). The
script builds only the executable: pre-commit's own Swift support builds every target, and
swift-format's test support needs XCTest, which the Command Line Tools lack.
`.github/workflows/build.yml` runs `scripts/bundle.sh` on pushes
to `main` and uploads `Conga-<commit>.zip` as a workflow artifact, not wrapped in a second zip. It signs with the `Conga Development`
certificate if the `CONGA_SIGN_CERT_P12` (base64 of a .p12 exported from Keychain Access) and
`CONGA_SIGN_CERT_PASSWORD` secrets are set, and ad hoc otherwise. Either way the app is not
notarized, so a downloaded copy is quarantined: run `xattr -dr com.apple.quarantine Conga.app`
or open it with Control-click → Open.

Pushing a `v*` tag runs the same build with the app's version set from the tag
(`CONGA_VERSION`, which `scripts/bundle.sh` writes into `Info.plist`) and publishes
`Conga-<tag>.zip` as a GitHub release, printing its sha256 in the job summary. The Homebrew
cask, `Casks/conga.rb` in `revan/homebrew-tap`, installs that zip and removes the quarantine
attribute; after a release, bump its `version` and `sha256`. Install with
`brew tap revan/tap`, `brew trust revan/tap` (Homebrew loads nothing from a third-party tap
until it is trusted) and `brew install --cask revan/tap/conga`.

## Layout

- `Sources/CongaCore` — all logic, no AppKit. Everything here is unit tested.
  - `GestureRecognizer` — touch frames → `.peek` (with how far it is raised) / `.peekReleased` / `.cancelled`.
  - `GestureDispatcher` — one recognizer per trackpad; moves the outline between the windows
    and the workspace row, focuses windows, switches workspaces, carries windows, emits
    overlay updates and haptic taps.
  - `Settings`, `SettingsStore` — values, clamping, `UserDefaults` persistence.
  - `ShellCommandRunner` — `/bin/sh -c`, fire and forget, `output(of:)` to read stdout, or
    `lines(of:)` to follow it line by line.
  - `ScrollFilter` — which scroll and gesture events to drop while the workspace overlay is open.
  - `ClickFilter` — which drags to drop, and when to move the mouse-up, for a carried window's click.
  - `WorkspaceOverview` — `aerospace` JSON → workspaces and their windows (plus untracked
    ones), the overlay's geometry including the window previews, and `RowSeeker`, which turns
    sideways travel into a selected item; `WorkspaceSeeker` applies it to workspaces.
- `Sources/Conga` — the AppKit/SwiftUI shell: status item, settings window, the HUD panel
  (`WorkspaceOverlayWindow`, styled by `HUDStyle`), `WindowPreviews`, `UntrackedWindows`,
  `InputTap`, `MultitouchMonitor`, and `CongaIcon`. Keep it thin; it has no tests.
- `Sources/CMultitouch` — C declarations for the private framework. No code.
- `Tests/CongaCoreTests` — tests for `CongaCore`.

New behaviour goes in `CongaCore` with tests; the app target should only wire things together.

## Things that are not obvious

- **Private API.** Touches come from `MultitouchSupport.framework`, because public APIs do not
  deliver four-finger touches to a background app. It needs no permissions, but the app cannot
  be sandboxed, and the `MTTouch` struct layout in `CMultitouch.h` is reverse-engineered and
  could change with a macOS release. If gestures stop working after an OS update, look there
  first. Trackpads connected after launch are not picked up until the app restarts or the Mac wakes.
  The haptic actuator functions (`MTActuator*`) come from the same framework (see **Haptics**),
  as does `MTDeviceGetSensorSurfaceDimensions`, the trackpad's size (see **Tilted axes**).
- **Coordinates are normalised.** Touch positions are 0...1 across the trackpad, so the
  thresholds in `Settings` are fractions of trackpad width (or height, for a swipe up), and
  the settings UI shows percent. Angles need distances, so `MultitouchMonitor` sends each
  trackpad's width over its height as `TouchFrame.aspect` (1.5 if it does not report its size).
- **Sideways swipes.** The overlay, on the windows, fades in between the indicator start distance
  (`Settings.indicatorStartFraction`) and half the trigger distance (`triggerFraction` ×
  `Settings.sidewaysTriggerScale`, never below the start), so seeking keeps most of the
  trackpad's width; the full trigger distance applies to a swipe up. Releasing before the trigger, or
  swiping back until it has faded out, cancels. Once past the trigger the overlay stays fully
  shown, all sideways movement from the trigger point seeks (swiping back moves the outline
  back rather than fading), and lifting acts on the outline. After a gesture ends the recognizer ignores
  input until every finger has lifted.
- **Natural scroll.** `Settings.naturalScroll` (off by default) reverses seeking: fingers
  moving left move the outline right. The recognizer always reports where the fingers went;
  `GestureDispatcher` flips it, for swipes up and sideways alike.
- **One direction per touch.** The direction is fixed once the swipe passes the indicator
  start distance. Swiping back past the starting point before the overlay is fully shown only
  undoes the swipe; it never starts one in the opposite direction until the fingers lift and
  touch again. The starting point follows the fingers while they are behind it, so swiping in
  the original direction again starts from where they turned around.
- **Palms.** MultitouchSupport labels each contact (`MTTouch.fingerID`, carried as `Touch.part`):
  1 thumb, 2–5 fingers, 6–7 palm. The recognizer drops palm-labelled touches before anything
  else, so a palm resting on the trackpad neither counts as a finger nor blocks a swipe.
  Measured with `--log-touches`, the label is set from a palm's first frame, while it is still
  fingertip-sized; size alone cannot separate a palm from the thumb. As a backstop for
  contacts the label misses, the recognizer also follows the four touches that started a
  gesture, by identifier, and positions come from those alone. Once the direction is fixed, any other touch (a palm
  brushing the trackpad) is ignored instead of shifting the centroid or cancelling; lifting
  one of the four ends the gesture. While seeking (a swipe up, or sideways past the trigger)
  it stays held while three of the four are down, because seeking slides fingers off the
  trackpad's edge; the frame a finger lifts counts
  as no movement, so the centroid jumping to the other three neither seeks nor fades. Before the direction is fixed a fifth touch still cancels,
  so five fingers put down together never swipe.
- **Up is a direction, down is not.** A swipe up locks the same way, when it has moved further
  up than sideways on the trackpad (by distance, using `aspect`, so the split is at 45°), and is reported as `.peek`,
  fading in between the same start and trigger distances, as fractions of trackpad height,
  with `raise` 1 while it does: it opens onto the workspace row (see **Two levels**).
  Fingers moving up are a swipe up whatever `naturalScroll` says. A swipe down cancels the
  gesture; once a sideways swipe is recognised, vertical movement is ignored until it passes
  its trigger, after which it only raises the overlay towards the workspace row.
- **Tilted axes.** A hand often comes at the trackpad from an angle, so once the overlay can
  seek, every frame is read along axes turned to the angle of the swipe that got it there
  (`GestureAxes`): "sideways" and "up" below, from here on, mean those axes. A swipe up
  20° counter-clockwise of the trackpad's up seeks along a sideways turned 20°
  counter-clockwise; a sideways swipe raises along its own up. A swipe up takes its angle from its start
  to where it locked, refined by the frames that move it mostly up until it is fully shown
  (frames that seek do not turn it); a sideways swipe takes its angle from its start to its
  trigger, so vertical drift before the trigger, ignored otherwise, sets its slant. The tilt
  is capped at `GestureAxes.maximumTilt` (35°) either way. Four fingers that seek at once
  while a window is carried reuse the last gesture's axes on that trackpad.
- **A swipe up has no trigger distance.** Lifting anywhere past the indicator start distance,
  that is, while the overlay is at all visible, acts on the outline (see **Two levels**).
  Swiping back down until it has faded out cancels. Once the swipe up is
  recognised, a frame in which the fingers move more sideways than up or down does not change
  how far up the swipe is, so seeking with a hand that is not level does not fade the overlay;
  moving mostly down still does.
- **Fading out is not seeking.** Once a swipe up has shown the overlay fully, swiping back
  down, past the windows level (see **Two levels**), fades it out, and while it is fading sideways movement does not move the outline, so
  the selection never changes out of sight. Moving `GestureRecognizer.restoreDistance` (2% of
  trackpad width) sideways in frames that move more sideways than vertically shows it fully
  again, as if the fingers were at the trigger: seeking carries on, counting that movement so
  the first step takes no longer than usual, and swiping down fades it out anew. Sideways movement while a swipe up is still fading in seeks as usual.
- **Seeking.** Once a swipe up is recognised, or a sideways swipe passes its trigger, every
  tenth of the trackpad's width the fingers move sideways moves the outline one window, or one
  workspace once the row is open, in the direction of the fingers (reversed by
  `naturalScroll`). Neither wraps; pushing past an end drags the starting point along, like a
  swipe. If the focused workspace is not in the row (it has a name, not a number), its windows
  are not shown, and nothing is outlined in the row until the fingers move.
- **Seeking accelerates.** Like the pointer, each frame's sideways movement is multiplied by
  `1 + Settings.workspaceAcceleration × speed`, the speed in trackpad widths per second above
  0.2, smoothed over about 40 ms and capped at 8×, so a slow movement still steps one workspace
  per tenth and a quick one jumps several. The speed comes from `TouchFrame.timestamp`; frames
  with equal timestamps, as in most tests, are never accelerated. 0 in the settings turns it off.
- **Haptics.** `GestureDispatcher.onHaptic` asks for a tap on the trackpad the gesture is
  on: once per gesture when the overlay is first fully shown (a sideways swipe's trigger,
  from which lifting acts rather than cancels), when the fingers move the outline to another
  window or workspace, and when the outline moves between the windows and the workspace row,
  including a carry opening the row. A swipe up, which is on the row from its first frame,
  taps once, when fully shown, not also for the row. A step counts only when the seeker's step count changes
  (`RowSeeker.steps`), so a refresh moving the outline does not tap, nor do fingers pushing
  past the end of a row. Taps on one trackpad are at least
  `GestureDispatcher.minimumTapInterval` (30 ms, by frame timestamps) apart, so an
  accelerated swipe does not buzz; in tests, frames with equal timestamps tap only once.
  Nothing taps on lift: a trackpad is felt only while touched. `Settings.hapticFeedback`
  (on by default) turns it off. `NSHapticFeedbackManager` cannot be used: measured, it does
  nothing while another app is frontmost, which during a gesture is always. So
  `MultitouchMonitor` opens each trackpad's actuator (`MTDeviceGetDeviceID`,
  `MTActuatorCreateFromDeviceID`, `MTActuatorOpen`) alongside its touch callback and plays
  actuation 1, the lightest of those `--haptic-test` plays (1–6, 15, 16 by default; the
  others felt longer).
- **Workspace overlay data.** Each gesture that shows it runs `aerospace list-windows --all --json` once,
  shows the result with the previews from last time, then captures new previews and updates in
  place: the focused workspace's windows first, then all the others
  (`WorkspaceOverview.captureOrder`), each batch's windows captured at once and shown as soon
  as the batch is in. A newer gesture's refresh stops an older one's captures between
  batches. Only workspaces whose name is a number are shown: by default all of them, empty or
  not. With `Settings.hideDuplicateEmptyWorkspaces` (off by default) the empty ones are cut to
  the focused one and the lowest-numbered empty one on each monitor, so there is still always
  somewhere new to switch to. While a window is carried they are all shown, so it can go to
  any empty workspace; the cached list gains them as the carry starts and loses them as the
  overlay closes, without waiting for a refresh. They are grouped by monitor (`aerospace list-workspaces --all` gives each
  workspace's monitor ID), monitors in ID order and numbers in order within each, and the
  row leaves an extra half square between one monitor's group and the next; seeking crosses
  the gap like any other step. If `aerospace list-windows` fails the overlay does not appear,
  and the cached list is emptied, so a release does nothing rather than acting on the last answer. `GestureDispatcher.workspaces`
  holds the same list for seeking, so until a gesture's refresh arrives, a few tens of
  milliseconds in, it selects from the previous swipe's list.
- **Focus is followed between swipes.** So that the overlay never opens on a workspace that was
  focused before something else switched, the app keeps `aerospace subscribe
  focused-workspace-changed` running and moves the focus in the cached list as events arrive.
  `subscribe` needs AeroSpace 0.21; when it fails or exits, the app retries with a growing
  delay, and meanwhile opening the overlay empties the cached list, so no outline appears until the
  refresh says which workspace is focused, and then it fades in.
- **Preview size.** Previews are captured at up to 800 pixels on the longer side, for the
  large previews along the bottom; the squares scale them down. They are laid out by each
  window's own size (`CGWindowListCopyWindowInfo`, read with each refresh before the first
  update; AeroSpace keeps a hidden window's size when it parks it), not the image's, so a
  capture arriving late, or a window resized since the last one, does not move the row;
  `WorkspaceOverviewLayout.previewSize` falls back to the image, then 16 by 10.
- **Previews need Screen Recording permission.** They come from ScreenCaptureKit
  (`CGWindowListCreateImage` is obsolete in the macOS 15 SDK). Without the permission, or for
  any window that has no capture yet, the tile shows the window's title instead. A captured preview
  shows the same title on one line over its bottom edge, in a band of blur (an
  `NSVisualEffectView` blending within the panel, at 55% opacity, the text shadowed), left out
  where it would cover over half the preview. Previews sit on an opaque dark tile, so a partly
  transparent window does not show the row through it. Some apps (Ghostty, measured) stop drawing
  a window while its workspace is hidden, and it captures as a mostly transparent image;
  `PreviewCheck` counts a capture with under half its pixels drawn, sampled at 32×32, as no
  preview. A window that fails to capture, or captures blank, keeps the preview it had
  (`WorkspaceOverview.mergedPreviews`, which also drops windows no longer listed), so it gets
  the title tile only if it has never captured. The app asks at
  launch, and macOS asks again now and then about bypassing its window picker. Whether a
  grant survives a rebuild depends on the signature (see **Signing**).
- **The overlay swallows scrolling.** MultitouchSupport only observes, so the fingers that
  seek along the overlay also scroll the window under the pointer. While the overlay is up,
  `InputTap` drops scroll and trackpad gesture events with a `CGEventTap`, and after it
  closes keeps dropping that scroll's remaining phases and momentum until a new scroll starts,
  the momentum ends, or `ScrollFilter.maximumDrain` (3 s) has passed since the first event
  after closing. The time limit matters: trackpads send gesture events with every touch, so a
  drain waiting only for a new scroll once kept the tap enabled indefinitely.
  The tap is enabled only while there is something to drop, and runs on its own thread: while
  it is enabled the window server holds every scroll event until it answers, and waiting on
  the main thread, busy drawing the overlay, froze the overlay and the gestures. Switching a
  tap off can itself deliver a "tap disabled" event to it; `TapSwitch` switches a tap only when
  its state changes and re-enables a disabled tap only if it is wanted, because answering that
  event by switching the tap off again once looped forever at ~40% CPU. A tap that drops events needs
  Accessibility permission, asked for at launch; without it scrolling passes through (the
  log says so), the taps are created as soon as it is granted (checked every 2 s, and on the
  system's `com.apple.accessibility.api` notification) or the overlay opens, so granting needs no restart, and
  like Screen Recording it survives a rebuild only with a stable signature. Scrolling
  before the overlay starts to show (under the indicator start distance) still gets through.
- **Signing.** macOS keys Accessibility and Screen Recording grants on the app's designated
  requirement. An ad-hoc signature's is the binary's hash, so every build is a new app and has
  to be granted again. `scripts/bundle.sh` signs with the keychain certificate named
  `Conga Development` (or `$CONGA_SIGN_IDENTITY`) when there is one, and ad-hoc otherwise. A
  self-signed one is enough: Keychain Access → Certificate Assistant → Create a Certificate,
  Self-Signed Root, type Code Signing. `security find-identity -v` hides it because it is not
  trusted, but `codesign` uses it. After switching, clear the old grants once with
  `tccutil reset Accessibility io.revan.conga` and `tccutil reset ScreenCapture io.revan.conga`.
- **Revoking Accessibility while running.** The window server keeps sending events to an
  existing filtering tap, whose callback still runs quickly, but stops accepting the events
  it hands back, so every event the tap covers is lost and input behind it stalls until the
  tap is switched off or the app quits (measured: no "tap disabled" event arrives). Killing
  the app always frees input, since its taps die with it. So filtering taps are enabled as
  little as possible, and `InputTap` removes every tap as soon as the permission is found
  missing: on the notification above, on each mouse-down, every 0.25 s while a filtering tap
  sees events, when a tap is disabled, and before neutralising a click. It then waits for the
  permission again. A click still down then is reported as released, since its mouse-up will
  never be seen, so a carried window is dropped where it is and the overlay closes. Taps are also removed when the app quits.
- **Carrying a window.** `InputTap` watches the left button with a listen-only tap, always
  enabled, which the window server never waits for; a third tap, which can drop and
  move events, is enabled only while a click is neutralised. While a click is held, `GestureDispatcher.clickBegan` takes the touches down at
  that moment as the clicking finger and leaves them out of every frame until they lift, so
  four more fingers make an ordinary swipe. When those four come down the app picks the
  frontmost layer-0 window under the click (`CGWindowListCopyWindowInfo`; nothing if a menu or
  panel is on top) and neutralises the click, unless the pointer has already moved more than
  `ClickFilter.dragSlop` with the button down, in which case the click is the app's drag and
  the swipe switches workspaces as usual. A neutralised click's drags are dropped, and its
  mouse-up is delivered outside the window (its screen's top-left corner, or far off-screen)
  so buttons and links cancel; the pointer is warped back if it followed. What an app does on
  mouse-down still happens. A carry skips the windows level: the row is shown at once and
  vertical travel is ignored. While carried, the window's preview floats above the outlined
  square, following it, and is left out of its own square and of the previews below. Lifting the four fingers keeps the overlay open; four put down
  again seek at once (`GestureRecognizer.startsSeeking`) from the outline
  (`WorkspaceSeeker.resume`). Releasing the click after they lift runs
  `aerospace move-node-to-workspace --window-id <id> --focus-follows-window <name>`, unless
  the outline is on the window's own workspace; releasing it with the fingers down, or a
  sideways swipe cancelled before the trigger, leaves the window where it is.
- **Two levels.** A sideways swipe starts on the windows level: previews of the focused workspace's
  windows in one row along the bottom, centred on the screen and shrunk to fit it, with the
  focused window (`Workspace.focusedWindow`, from `aerospace list-windows --focused`), or else
  the first, outlined. A window with no preview gets a glass card behind its name, as it has
  inside a square; an empty workspace shows nothing there. Until the outline moves, a
  refresh that names another focused window moves it there; once it has moved, it stays on the
  same window by ID as the list changes. While the overlay can seek, vertical travel keeps
  counting (only frames that move more up or down than sideways, as for a swipe up) and is
  reported as `raise`, 0 to 1 over `Settings.workspaceRowFraction` of trackpad height (stored
  under its old key, `windowSwitcherFraction`), from the indicator start distance of upward
  travel after its trigger, so overshooting the previews does not start it. Swiping down
  lowers it, and below zero the overlay stays open. While it rises sideways movement still
  seeks windows, leaving the raise where it is. A swipe up skips the windows level: its
  `raise` is 1 from its first frame, so the row is fully opaque and the outline on the
  focused workspace's square as the whole overlay, row and previews together, fades in;
  lifting on the focused workspace changes nothing. Once it is fully shown its travel is put
  at the trigger plus the indicator start distance plus `workspaceRowFraction`, and capped
  there, so swiping down lowers the raise at once, by the same scale as a sideways swipe
  raises it: below `rowExitRaise` the outline drops into the outlined workspace's windows,
  on its focused window, where lifting on the focused workspace again changes nothing.
  Swiping on down past the indicator start distance below that reaches the trigger, and only
  then does the overlay fade out (see **Fading out is not seeking**; showing it again by
  moving sideways lands on the windows). The row of squares, above the previews, fades in over the raise's last
  stretch, as long as the overlay fades in over on a swipe up (trigger minus indicator start,
  capped at the raise; `Settings.rowOpacity`), sliding up 16 points as it does. At 1 the row opens: the outline slides up to the square of the
  workspace whose windows were shown, and sideways movement seeks workspaces with a
  `WorkspaceSeeker` started there at the current offset; the previews crossfade to
  each outlined workspace's windows. It closes again only below
  `GestureDispatcher.rowExitRaise` (0.9), so jitter at the top does not flip it, and the
  outline drops into the outlined workspace's windows, on its focused window or else the
  first, seeking from there. Lifting on the row runs `aerospace workspace <name>` (not
  configurable), unless the outline is on the focused workspace. Lifting on the windows level
  runs `aerospace focus --window-id <id>`, which also switches workspace, unless the outline
  is on the window it started on in the focused workspace, so a stray swipe changes
  nothing; on an empty workspace it switches to the workspace, if not focused.
- **Untracked windows.** Some popups and dialogs are not managed by AeroSpace, so its CLI
  neither lists nor focuses them, and they can end up hidden behind windows it does manage.
  AeroSpace never parks them, so each refresh takes the on-screen layer-0 windows of other
  apps (`CGWindowListCopyWindowInfo`, 40 points or more on each side) that it does not
  list and adds them, last, to the workspace shown on their screen
  (`aerospace list-workspaces --monitor all --visible` with `list-monitors`'
  `monitor-appkit-nsscreen-screens-id`). A window on a screen showing a workspace not in the
  row is left out. With Accessibility permission only windows the app lists in `AXWindows`,
  and not with subrole `AXUnknown`, are taken, which drops pieces of a window drawn as windows of
  their own, such as Chrome's find bar. Those queries run off the main actor, 0.25 s at most
  per app, so a busy app does not stall the gesture. They are focused through Accessibility
  (with the same timeout, on the main actor): matched by the private
  `_AXUIElementGetWindow`, made main, raised, and their app activated.
- **Previews are tiled, not positioned.** AeroSpace parks the windows of hidden workspaces
  off-screen, so their real positions say nothing; each square lays its windows out in a grid.
- **Workspace names are shell-quoted.** Commands run through `/bin/sh -c`, and the two that
  take a workspace name (`switchCommand`, `moveWindowCommand`) wrap it with
  `WorkspaceOverview.shellQuoted`. Names come from the user's AeroSpace config, and only
  numeric ones reach a command today, since `row` drops the rest; quoting means that filter
  is not all that stands between a name and the shell, so showing named workspaces later
  cannot turn one into a command. Anything else interpolated into a command must be an `Int`
  or quoted the same way.
- **PATH.** Apps launched from Finder lack Homebrew on `PATH`. At startup the app asks the
  login shell for its `PATH` once (`printenv PATH`, which also works in fish) and runs every
  `aerospace` command through `/bin/sh -c` with it. The shell gets 3 s
  (`ShellCommandRunner.loginShellTimeout`); a slower one is killed and a fallback `PATH`
  (Homebrew's directories before the inherited one) is used, so a stuck startup file cannot
  hang launch.
- **Stdin is a pseudo-terminal.** Commands get a pty as stdin because some tools, AeroSpace
  0.20+ included, refuse to run with a non-TTY stdin. Stdout and stderr are discarded; a
  non-zero exit is logged with `NSLog`.
- **`Settings` name clash.** SwiftUI also exports `Settings`; the app target has a typealias
  in `SettingsWindow.swift` to pick ours.
- **System gesture conflict.** macOS's own four-finger swipes (System Settings → Trackpad →
  More Gestures → "Swipe between full-screen applications" and "Mission Control") must be off
  or set to three fingers, or both will react.
- **The icon is drawn in code.** `CongaIcon` draws four figures in a line receding to the
  right, each cut out around the one in front and at 100/90/80/70% opacity. The status item
  uses it as a template image, so the opacities become the menu bar's second tone, and
  `scripts/bundle.sh` runs `Conga --write-iconset` and `iconutil` to make
  `Contents/Resources/Conga.icns` (white figures on a coral tile, on Apple's 824-in-1024
  grid). The figure is our own drawing, after SF Symbols' standing figure: Apple's licence
  does not allow SF Symbols in app icons. Without Xcode there is no Icon Composer, so the
  icon has no Liquid Glass layers or dark and tinted variants.
- The overlay uses `NSGlassEffectView` on macOS 26+ and falls back to `NSVisualEffectView`.

The README is only a title, the logo and one sentence, by request; keep the details here.
`docs/logo.png` is the app icon at 1024 pixels, taken from the bundle's `Conga.icns`; after
changing `CongaIcon`, run `scripts/bundle.sh`, then
`iconutil -c iconset -o build/logo.iconset build/Conga.app/Contents/Resources/Conga.icns`
and copy `build/logo.iconset/icon_512x512@2x.png` over it.

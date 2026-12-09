# Vendored skip-ui

This directory is skip-ui **1.67.1** (https://github.com/skiptools/skip-ui, revision
`fec149c5f163c1d19bbaa6d9f54384840ba9bed6`) without its `.git`, with three patches. The root `Package.swift` depends on it
by path; a root path dependency with the identity `skip-ui` stands in for the remote one skip-fuse-ui asks for, so
`Package.resolved` has no skip-ui pin. All three patches are Android-only (Compose code under `#if SKIP`); the iOS build uses
SwiftUI itself and is unchanged.

## Why (decided 10-14)

1. Measured defect: on Android, two grouped-list sections with no header between them stood 33.5dp apart (88px at
   420dpi, ark37 emulator, 10-14), against 16dp (42px) between the groups of Android's own Settings app on the same
   emulator - twice as loose.
2. skip-ui offers no setting for it: `listSectionSpacing` is still `@available(*, unavailable)` in 1.67.1
   (`Containers/List.swift:1863-1871`, a no-op; `skip-fuse-ui` 1.20.1 stubs it too), and the gap is List's own chrome - the
   previous section's 8dp empty footer (`RenderSectionFooter`, `heightIn(min: verticalItemInset)`), a 16dp gap item
   (`RenderFooter`, `verticalInset = 16`), and the next section's 8dp empty header (`RenderSectionHeader`,
   `heightIn(min: verticalItemInset)`) = 32dp total. No header or footer view in the App can shrink them.
3. SwiftPM cannot override part of a package, and a remote fork needs an account action outside this repo, so a local
   vendored copy is the self-contained way.
4. Cost: the `List.swift` patch has to be redone on each Skip upgrade (below); no runtime cost.
5. The earlier hold (iOS first, 10-07) is over: the iOS replay passes 142 of 142.

## The patch (`Sources/SkipUI/SkipUI/Containers/List.swift`, every changed line marked `ark-remote patch`)

- `sectionCount` / `sectionHeader:` - `bareHeader` = a section with no header that is not the first; its gap item uses
  `bareSectionGap` (4dp) instead of `verticalInset` (16dp), and its header is rendered `bare`.
- `RenderSectionHeader(bare:)` - in 1.67+, grouped rows clip their own corners (`RenderRoundedCorners` was removed
  upstream), so a bare header is a 0dp box (no corner-mask hack needed).
- `RenderFooter(inset:)` - the gap height as a parameter, default `verticalInset`.
- Constant `bareSectionGap = 4.0` (8dp empty section footer + 4dp gap + 0dp bare header = 12dp).

Effect: on Android every headerless section after the first sits 12dp below the one above (measured 12dp in
`ListSectionGapTest` Robolectric test; previously 33px = 12.6dp at 420dpi on ark37 emulator on 1.61.0), the size of
iOS 27's `.compact` section spacing (36px at 3x). Sections with a header, and the first section, are as upstream. The
replay step `layout.gap.status` (`scripts/replay/steps.py`) measures it and fails outside 11-13dp.

## Patch 2: one state saver under `.id` (`Sources/SkipUI/SkipUI/View/AdditionalViewModifiers.swift`, decided 10-14)

`TagModifier.IdStateSaver` returns the parent's `ComposeStateSaver` on every pass (the line is marked `ark-remote
patch`). Upstream (still unchanged in 1.67.1 `AdditionalViewModifiers.swift:1775-1787`)
returns a fresh `ComposeStateSaver()` for the one pass in which the `.id` value changed and the parent's on every later
pass.

1. Measured defect: the 0.5.1 Android full replay aborted once (SIGABRT) at `farm.done` with `Could not cast value of
   type 'Swift.Optional<Any>' to 'SkipBridge.SwiftEquatable'` in `skip.ui.View.onChange`. skip-fuse-ui's `onChange`
   wraps the value in a `SwiftEquatable` that is never null, so the null came from skip-ui's `onChange`
   (`AdditionalViewModifiers.swift:906-930`): its `rememberSaveable` restored null.
2. Cause: `ComposeStateSaver` keeps non-primitive values (a `SwiftEquatable`) in a map of its own instance and saves
   only a `Key`; restoring that `Key` through another instance gives null. With the fresh saver, a lazy row composed
   in the pass that changed the id, and dropped in the next frame before it recomposed, was saved into the fresh saver
   and restored through the parent's. StatusPage's List has `.id(reselect)`; the replay's `farm.show` taps 状态 while
   it is selected (a reselect) and then sends the state that drops the 开始刷 row, whose `StatusAsking` has an
   `onChange`; `farm.done` brings the row back. On the emulator (2-3 frames a second) the state can land in the frame
   after the tap, so the crash came once and did not come on re-runs.
3. Test: `Android/app/src/test/kotlin/ark/remote/IdStateSaverTest.kt` (`gradle :app:testDebugUnitTest`, Robolectric).
   On the upstream code `onChange` ran with `(null, [v])` and the subtree saw two savers; with the patch, no call and
   one saver. Every `rememberSaveable` with a non-primitive value under such a row lost it the same way (a probe there
   restored null), so the fix is the saver, not a null check in `onChange`.
4. Why one saver is enough: the `key(value)` that `TagModifier.Evaluate` / `Render` put around the subtree still gives
   every `rememberSaveable` in it a new key when the id changes, so nothing of the old id is restored; `Key` numbers
   come from one counter for the whole process, so the parent's map never mixes two values. Saved values of an old id
   stay in the parent's map until the process ends (they did in the fresh one too while anything held it). The patch
   also drops upstream's `rememberedId` write during composition, which cost one extra pass per id change.
5. Process death is no second path to a null restore here: `Main.kt` calls `saveableStateHolder.removeState(true)`, so
   the activity saves no Compose state to restore.

## Patch 3: a sheet shows the smallest of its detents (`Sources/SkipUI/SkipUI/Layout/Presentation.swift`, 0.5.2 r5)

`presentationDetents(_:)` keeps every detent in `PresentationDetentPreferences` (compared as a set) and
`SheetPresentation` shows the smallest one, through `PresentationDetent.sheetInset(of:screenHeight:largeInset:bottomBarHeight:)` (the
largest top inset, preserving 1.67.1's `max(largeInset, screenHeight - h.dp - bottomBarHeight)` fixed-height clamping).
Upstream (still unchanged in 1.67.1) kept `detents.first`.

1. Measured defect: on Android the review sheet (`SaveBar.swift`, `.presentationDetents([.medium, .large])`) opened at
   half or full height at random and jumped between them while open: 7 of 12 openings moved within 12 s on ark37
   (`BOARD/app-work/0.5.2/r5/sheet-watch.txt`); a tap aimed at its ✕ (and the replay's presses on 寄出) then landed on
   something else (1 of 80 ✕ taps by `input tap`, 2 of 120 by raw 80 ms touches, `r5/close-test-*.txt`).
2. Cause: skip-fuse-ui's `presentationDetents(_:)` (`SkipSwiftUI/Layout/Presentation.swift`) bridges the `Set` in the
   order Swift iterates it, and a Swift `Set`'s order differs from one instance to the next (per-instance hash seed), so
   every evaluation of the sheet's view could hand skip-ui another `first`.
3. Why the smallest: UIKit opens a sheet with no selected detent at its smallest
   (`UISheetPresentationController.selectedDetentIdentifier`: "the default value is nil, which means the sheet
   displays at the smallest detent you specify in detents"), which is also the App's intent (SaveBar.swift: half
   height first). skip-ui shows one detent only (its `TODO: Add support for multiple detents`), so it shows that one.
4. Tests: `Android/app/src/test/kotlin/ark/remote/SheetDetentTest.kt` (the choice in either order) and the replay step
   `status.skip.steady` (the open sheet stays at half height for 8 s; after the patch 12 of 12 openings stayed,
   `r5/sheet-watch-fixed.txt`).

## Upgrading Skip

Copy the new skip-ui release over this directory (keep this file), re-apply the lines marked `ark-remote patch`, update
the revision above, then build Android, run `gradle :app:testDebugUnitTest` (IdStateSaverTest, SheetDetentTest) and the replay's `layout`
page (`--only setup,layout`). If skip-ui gains a
working `listSectionSpacing`, drop this directory and the path dependency instead and use the modifier on both
platforms.

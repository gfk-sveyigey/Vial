# Apple Music player reference

Target: iPhone, iOS 27.0.1 (24A446). Addresses refer to the firmware's
`Music.app/Music` executable. Scope: mini player and full-screen Now Playing.
Tab navigation and music services are out of scope.

## Mini player

- `Music.TabBarController.BottomAccessoryContainerView` forwards
  `sizeThatFits:` to its content view at `0x1005ed838`. Without content it
  returns the proposed size unchanged.
- `layoutSubviews` enters `0x10004aee0`. If content exists and layout is not
  frozen, it attaches the content when necessary, assigns the container bounds
  as its frame, and calls `layoutIfNeeded` (`0x10004af38` through
  `0x10004af9c`).
- These rules establish the host/content boundary, not the height of the music
  controls. The Vial mini bar's 44 pt minimum and artwork settings are not
  confirmed Apple Music metrics. CarPlay's separate mini player is not evidence
  for this surface.

### Upward expansion

- The iPhone `Music.TabBarController` owns a lazy
  `bottomPlayerPaletteInteraction` of type
  `Music.PalettePresentationInteraction`. The interaction has separate tap
  and pan recognizers and implements UIKit's transitioning delegate.
- `gestureRecognizerShouldBegin:` (`0x1009a44d4`) delegates to
  `0x1009a43b8`. The pan direction branch reads `translationInView:` at
  `0x1009a446c`, not velocity. It rejects negligible vertical movement and
  requires `abs(dy) > 0.5 * abs(dx)` and negative `dy` (upward, ignoring
  floating-point epsilon). This is a begin gate, not a completion threshold.
- `panGestureRecognized:` (`0x1009a3bbc`) checks for `.began` and an
  empty interaction slot, then calls the presentation setup at
  `0x1009a3c38`. That routine checks the cross-fade accessibility preference
  and configures the transitioning delegate on the custom path. The handler
  does not wait for finger-up. It does not by itself establish which object
  drives progress, which distances finish or cancel, or how long press and
  horizontal track swipes arbitrate with the pan.

### Horizontal track swipe

- The iPhone `Music.BottomPlayerViewController` class metadata at
  `0x1013f71e8` places `glissandoDataSource` at offset `0xc0`, a lazy
  `MusicCore.Gliss.Coordinator<GlissandoDataSource>` at `0xc8`, and the
  lazy `TrackTitleStackView` at `0xe0`. Its artwork is a separate field.
- The executable has Gliss interfaces for gesture configuration, coordinated
  views, a direction-dependent transition context, and transition begin/end.
  This locates the machinery to trace; it does not yet prove which views the
  mini player registers or which transforms run on them. Do not infer that
  artwork participates, that an adjacent title starts one width away, or
  that Vial's push transition matches the original.
- The same bottom-player class implements context-menu configuration
  (`0x1002a5a60`) and preview commit (`0x1002a5910`). These are separate
  leads for long-press behavior, not proof of the horizontal animation.
- The lazy coordinator getter at `0x10003926c` passes the controller's root
  view (obtained at `0x100039308`) into gesture configuration. Its hit-rect
  provider at `0x1002a3c04` uses the title stack's horizontal extent in the
  host coordinate system, and forces the rect to start at y=0 and span the
  host's height. The fallback at `0x1002a3cdc` returns host bounds.
- The constructor at `0x100039458` receives the title stack as a
  coordinated view. The artwork replacement path removes the old artwork
  at `0x1002a3438` and registers the new artwork at `0x1002a3510` with
  the same coordinator. The title stack is the one initial view in the
  coordinator's initial `coordinatedViews` array; artwork is appended later
  when it is installed. Registration does not imply identical motion.
- The Gliss gesture begin gate compares absolute x/y velocity
  (`0x100b888e8–0x100b88900`) before testing the touch location. During
  changes it computes absolute x translation divided by view bounds width
  (`0x100b861ac–0x100b861c0`). One release path proceeds if speed exceeds
  half the sampled bounds width or progress is at least one half
  (`0x100b870a0`, `0x100b871fc–0x100b87240`); opposite direction can
  still cancel. Keep this separate from the upward presentation pan.
- Title begin/end witnesses resolve to `0x100dae66c` and
  `0x100dae8e0`; the begin callback retains a transition, changes
  clipping, and invalidates layout. The context contains outgoing and
  optional incoming content. Artwork instead has an empty per-transition
  context, a begin witness at `0x100774e8c` that can prepare an artwork
  catalog, a no-op end witness, and an adoption path through
  `0x100770e64`. These are different mechanisms, not evidence that two
  artwork tiles should slide with the labels.
- Release and cancel branches converge on `0x100b81c5c`, which calls
  animator factory `0x100b8a778`. Its branches include a cubic curve,
  explicit springs, and an automatic path with a Reduce Motion check.
  The automatic spring derives initial horizontal velocity from remaining
  distance and passes zero animator duration to UIKit to use the timing
  parameters' duration. The exact selected configuration, title endpoints,
  and on-device visual timing still need verification.
- The title renderer at `0x100dad18c` writes alpha and 3D transforms for
  outgoing and incoming label views. In the directional cases, the offsets
  are signed title layout width times progress and the opposite-signed
  title layout width times (1 - progress), respectively
  (`0x100dad818–0x100dad838`, `0x100dadcfc–0x100dadd6c`).
  The directionless case uses zero offset and complementary alpha. An
  optional transform branch scales the outgoing layer by `1 + 0.1 * progress`
  and the incoming layer by `1 + 0.1 * (progress - 1)`. Do not apply that
  branch unconditionally without tracing its flag.
- A new Gliss transition initializes the animation field to tag `0xc0`
  (`0x100b8aebc–0x100b8aecc`), which the factory decodes as automatic.
  The settling helper reads the current field (`0x100b82228–0x100b82294`).
  Automatic settling uses a spring with damping ratio 0.5 or 0.8, a
  remaining-distance-relative horizontal initial velocity, and UIKit's
  inferred duration. Reduce Motion goes through a 0.25 s ease-in/ease-out
  fallback. The per-branch damping selection and possible overrides of
  the initializer's animation value in the mini-player path remain open.
  At `0x100b8abd4–0x100b8ac84`, the 0.5 branch requires both generic
  payload checks to return 1; the mixed cases share the other constant.
  This does not establish a commit-versus-cancel damping rule.
- The gesture commit path invokes the async Gliss data-source requirement
  (discriminator `0xc8a7`, `0x100b87e38–0x100b87f18`). Its continuation
  updates the coordinator item at `0x100b880d4`, then invokes each
  coordinated view's adoption witness at `0x100b8819c`, before the
  call to `0x100b82e04` at `0x100b881c4`. For the artwork view that
  witness resolves to `0x100775514 → 0x100770e64`. Thus the gesture commit
  path carries adopted data into the artwork view after rejoining the
  async data-source operation. This identifies the catalog update boundary,
  not the frame when asynchronous image content first becomes visible.
- The mini-player context-menu delegate is a separate path. Its callback
  (`0x1002a5a60`) builds a `UIContextMenuConfiguration` with both preview and
  action providers (`0x1002a7964–0x1002a7a80`). The preview provider constructs
  a `MusicUI.ContextMenuPreview` from a `ContextMenuPreview.ViewModel`, backed
  by the current generic music item (`0x1002a59a4`, `0x10022f594`); it hosts
  the SwiftUI preview in a view controller. This confirms a real long-press
  artwork/item preview rather than merely a context-menu configuration.
- Upward expansion is not Gliss. `Music.TabBarController` owns a distinct
  `PalettePresentationInteraction`; its pan uses translation direction to
  begin presentation immediately (`0x1009a3bbc–0x1009a3c38`). Its dedicated
  animation controller subclasses `_UISheetAnimationController`
  (`Music.PalettePresentationAnimationController`, class metadata at
  `0x1005d1a58`) and is installed as the transition delegate unless the
  cross-fade accessibility preference selects the alternate path. This
  means matching the title swipe's Gliss animation alone cannot reproduce the
  mini-bar-to-player transition.
- Gliss state is explicit: \`idle\`, \`queued\`, \`active\`, \`ending\`,
  \`cancelling\`, and \`ended\`. During an over-swipe, progression is
  rubber-banded rather than clamped. Commit uses either 50% progression or
  horizontal velocity at least half the sampled host width. Vial has not yet
  been changed to these rules.

## Full-screen Now Playing

- The controller inserts a dedicated background container at index zero in
  `0x1006a8178` through `0x1006a818c`. The no-current-item branch reaches a
  system background color assignment at `0x1006a9068`. This does not describe
  the final pixels when other layers cover it.
- The square artwork is a separate view. With no image or catalog, its
  placeholder uses the `music` symbol, weight parameter 3 and a point size of
  46% of the short side. The initial/default and translucent configurations
  differ. The final configuration after first presentation or after clearing a
  previous track is not confirmed.
- One actual title stack uses dynamic Headline/label and
  Subheadline/secondaryLabel (`0x1001b33e8` through `0x1001b35dc`). The
  progress track initializes at 7 pt with a 3.5 pt radius. Volume endpoint
  symbols are `speaker.fill` and `speaker.3.fill` at 14 pt. These findings
  do not establish the relative layout of the control groups.

## Verification

Use Vial's local preview only as test input. Compare the original and Vial on
the same device with matching content and traits. Keep no item, paused with an
item, playing, and cleared after playback separate. Compare expansion, the first
movement during a drag, top corner radius, release/rebound and dismissal. Record
observed rendering separately from class resolution or successful CAAR loading.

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

# Round 5: glide typing (live words, alternatives, trail)

Branch `gboard/r5-glide`, from `gboard/r4-merge`. Everything here is pure Kotlin with JVM tests;
nothing was run on a device (the lead owns adb and the emulator).

## R5-17: sensible live words and alternatives

Round 4 showed whatever word half the path happened to fit while gliding ("hajj", "wiki", "weepy",
"whorl", "wort", "he'll"), and after the lift it offered words of any rarity.

- **Live word** (`GlideRules.liveGuess`). Only common words are shown, meaning prior >= `COMMON_PRIOR`
  (-7.5, about rank 1800). Among the common words within `LIVE_MARGIN` (6) of the best score whose path
  fit is no worse than -`LIVE_MIN_FIT` (8), it picks the one with the best score + 0.5 x prior, and an
  apostrophe form gives way to its plain twin. A rare best word is shown only when it fits the path
  closely (fit >= -1.5) and beats every common candidate by `LIVE_RARE_MARGIN` (8).
  `GestureDecoder.Candidate` now carries its `fit` (the score without prior and context) so the rule
  can tell a close fit from a common word.
- **Live decode** (`GlideEngine.decodeLive`). Decodes 12 candidates with margin 8 on the worker. The
  update cadence is unchanged (50 ms). At 100 ms the last live word before the lift on `world` was
  "working".
- **Alternatives after the lift** (`GestureDecoder.decodeWithAlternatives`). The strip offers:
  - the narrow decode's runners-up;
  - the inflections of the typed word (`GlideRules.inflections`), when their ends fit the trace;
  - the plain twins of apostrophe forms;
  - only when that leaves too few, a wider decode and a same-ends fill.

  A word qualifies when its fit is within 10 of the typed word's and it is common, inflected, or fits
  almost as well (within 2). Words are ranked by fit + 1.5 x prior, plus the context bonus, plus 1.5
  for an inflection. Inflection lookups and near-bucket fills are skipped when the ends' cost alone
  rules a word out, which keeps the lift decode at about 2.3x the plain decode (the gate is 2.5x).
- **Results**:
  - rec_glide `world` after the lift offers {works, worlds} (Gboard offers the same two).
  - `hello` offers help and hero, or help and hell; all are common.
  - The live words are common, and the last one before the lift is the typed word:
    - hello: he, hey, hell, hello;
    - world: wet, why, who, weekly, wrote, worry, work, working, world.
  - The eval decodes clean 30/30 and hard 30/30. Holdout is 58/60; the two misses (there#5003 and
    happy#5027) don't come from this round, since decode scoring is unchanged.
- **Tests**:
  - `GlideLiveTest.recGlideShowsCommonWordsEndingOnTheWord` (events 17, 34, 45 and 60 ms apart, and
    every prefix);
  - `GlideDeviceStrokeTest.recGlideOffersCommonAlternatives`;
  - `GlideSessionTest`.

## R5-18: the trail as Gboard draws it

### How it was fitted

trail.py counts ink in the key area (y 1650 to 2150, every second pixel each way). A pixel counts when
its blue minus red rose by more than 25. For the fit I built a pixel model of the trail:
`TrailPoints` smoothing, round-capped strokes, SRC replacing what is under them, coverage
anti-aliasing, and the trail.py count. I ran it over the recorded keyboard frames.

On Frog's own recording (Frog at its recorded pace) the model reproduced the ribbon:
- the blue-minus-red shift across the ribbon matches within about 2 per pixel;
- RGB matches within about 3.

`GlideTrailInkTest` ports the same model to the JVM, over a synthetic keyboard: blue minus red is 0 on
the light keys, 3 between them, and 6 in dark. That gives the same numbers as the recorded frames to
within 0.1%.

**The recordings' peak-ink gap is mostly event pace, not the ribbon.** Both keyboards got capture.py's
`input motionevent` stroke, but the events arrived at different rates:
- Gboard: one every ~33 ms;
- Frog: one every ~47 ms in light, ~55 to 60 ms in dark.

The likeliest reason is that the shell waits for the app to finish each event, and buffered dispatch
held each move until the next frame. As a result Frog's words took 1.1 to 1.3 s instead of 0.8 s, so
more of the ribbon had faded by the peak. At the same 33 ms pace, Frog's round-4 ribbon measured like
Gboard's:
- at the same points of `world`, opacity and width matched within about 0.05 and 2 to 4 px;
- peak ink was 46.8k against Gboard's 46.2k (with round 4's detached head dot).

The peak depends strongly on pace. With the constants below:

| Pace | Light | Dark |
|---|---|---|
| 33 ms | +3% | -1% |
| 40 ms | -10% | -15% |
| 47 ms | -22% | -27% |

**A re-recording only compares like with like if Frog's events come at Gboard's pace.** The touch
change (`requestUnbufferedDispatch`) should give that. If it doesn't, compare at matched pace. Making
the ribbon wider to make up for a slow recording would make it wider than Gboard's.

### Changes

- **(a) Head.** The newest touch sample is joined to the smoothed ribbon by a straight piece
  (`TrailPoints.forEachPiece`). The ribbon now reaches the fingertip, with no dot one sample ahead of
  it. A trail of a single point is still a dot. Gboard's own recording does show a detached dot, but
  only for the one frame after each injected sample; its ribbon reaches the dot by the next frame.
- **(b) Width.** `WIDTH_TAPER_MS` goes from 1050 to 925. `HEAD_WIDTH_DP` (13) and `MIN_WIDTH`
  (0.44) are unchanged, so the whole word path still stays visible, 17 px wide.
  - Joining the head added about 6% ink: at 1050, peak `world` ink at Gboard's pace was +7.6% in
    light.
  - At 925 the peak is 47,712 in light (+3.3% on 46,208) and 47,612 in dark (-1.2% on 48,178).
  - Gboard's ribbon measured across agrees with the narrower taper: about 25 px at 300 ms and 22 px at
    420 ms.
  - Round 3's width table still holds within 3 px.
- **(c) Dark colour.** `GlideTrail.HEAD_ALPHA_DARK` = 1.0, against 0.97 in light, chosen through
  `theme.dark`. The palette and the colour role (`theme.enterKey`) are untouched.
  - Over the dark keys, Frog's core (164,184,235) is 0.915 of the colour and Gboard's (167,189,243) is
    0.945.
  - 3% more opacity predicts about (168,189,243). This is proportional reasoning, not measured on a
    device.
  - Light is unchanged.
- **(d) Lift fade.** The lift fade is now subtractive, `TrailPoints.liftedAlpha`: every part of the
  frozen ribbon loses the same opacity as the head. Before, it lost the same share. No
  same-share fade fits both words: Gboard keeps 65% of `world`'s ink at +100 ms but only 40% of
  `hello`'s, whose path is mostly old by the lift. The best same-share fit was off by 0.12.
  - New constants: `LIFT_WIDTH_TAU_MS` 300 (was 320), `LIFT_ALPHA_MS` 800 (was 950), `LIFT_FADE_MS`
    700 (was 850).
  - The ink is gone by about +530 ms. The last faint 4 px of the head goes at 700 ms, as Gboard's
    faint line does (about 700 ms).
  - Lift-relative ink, every 100 ms (trail.py on rec_glide, against the frame before the fade):

    | Case | Gboard | Frog |
    |---|---|---|
    | light world | .62 .43 .27 .13 .02 0 | .65 .41 .23 .11 .02 0 |
    | light hello | .39 .23 .18 .13 .05 0 | .48 .18 .11 .07 .01 0 |
    | dark world | .69 .41 .28 .17 .03 0 | .65 .41 .23 .10 .01 0 |
    | dark hello | .50 .23 .18 .13 .05 0 | .48 .17 .11 .07 .01 0 |

    The worst gap is 0.09, on hello's first sample. That sample moves by about 0.05 with where the lift
    falls between two frames, and Gboard's own light and dark differ there by 0.11.
- **(e) Batched input.** `GlideInput.move` already feeds a MotionEvent's historical samples, oldest
  first, then its own sample, through `sample()`.
  `GlideInputTest.batchedAndUnbatchedMovesMakeTheSameStroke` glides five words with 1, 2, 3 and 5
  samples per event. Each gives the identical stroke and the same typed word.

### Tests that pin it

- `TrailPointsTest.theTrailIsDrawnWithTheFittedConstants` pins every trail constant.
- `GlideTrailInkTest` pins:
  - peak ink within 5% of Gboard's;
  - lift-relative ink within 0.10 at each 100 ms;
  - no ink by +600 ms, and nothing drawn at `LIFT_FADE_MS`.
- `TrailPointsTest` also covers the joined head and the subtractive fade.
- `GlideTimingReference` is untouched. It is the decode speed gate's fixed arithmetic, which must
  never change, and it has no trail constants.

## Merge hotspots

- `GlideTrail.kt`: the draw loop now goes through `TrailPoints.forEachPiece`, `pieceWidth` and
  `pieceAlpha`, and `xAt`/`yAt`/`timeAt` are gone. It reads `theme.dark`.
- `TrailPoints.kt` has a new public API: `drawnSize`, `pointX`/`pointY`/`pointTime`, `forEachPiece`,
  `pieceWidth`, `pieceAlpha` and `liftedAlpha`.
- `TrailPointsTest.afterTheLiftTheInkFadesGentlyAsGboards` (the old grey-level model) is replaced by
  `GlideTrailInkTest`.
- `GlideRules` (GlideSession.kt): `RARE_NAME_PRIOR` and `LIVE_NAME_MARGIN` are removed, and
  `COMMON_PRIOR`, `LIVE_*` and `inflections` are added.
- `GestureDecoder.Candidate` gained `fit`.
- `GlideIndex` gained `keysOf` and `find(word, scratch, n)`.
- `GlideEngine.decodeLive` now passes a margin.
- `FrogKeyboardService` is not touched.

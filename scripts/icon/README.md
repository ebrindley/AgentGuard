# App icon sources

`app/Resources/AppIcon.icon` is an Icon Composer document that
`scripts/compile-icon.zsh` compiles with `xcrun actool` (Xcode 26) into
`Assets.car`. macOS 26 and later draw it as a full-bleed icon. Without it,
macOS 26 puts the legacy icns, which has a transparent margin, on a gray
squircle. macOS 15 keeps using `profiles/opencode/assets/AgentGuard.icns`
through `CFBundleIconFile`; that file is not changed.

## Files

- `icon.json`: background fill, one group, one layer, no glass effects.
- `Assets/shield.png`: the green shield and its `>_` glyph on a transparent
  1024 x 1024 canvas.
- `make-layers.py` (this folder): regenerates `shield.png` from the icns and
  prints the two fill stops that `icon.json` uses. Requirements are in its
  header.

## How the art maps to the document

- The fill is the tile's vertical gradient, sampled from the icns 8 px inside
  its top and bottom edge and extended linearly to the canvas edges.
- The shield layer is the icns shield cut out with antialiased edges and scaled
  by 1024 / 824 about the centre, because the icns tile is 824 px wide on a
  1024 px canvas. The shield keeps its size relative to the tile.
- The group has shadow off, specular off, translucency off, and the layer has
  glass off. macOS still adds its own edge highlight to icons on macOS 26; the
  document cannot turn that off.

## Format notes

Apple does not publish the `icon.json` schema. The keys used here come from
these third-party sources, which describe files written by Icon Composer:

- <https://github.com/peterpoliwoda/icon-composer-template> (README): top-level
  keys `fill`, `groups`, `supported-platforms`; group keys `layers`, `shadow`,
  `specular`, `translucency`; layer keys `image-name`, `glass`; fill forms
  `solid`, `automatic-gradient` and `linear-gradient` with an `orientation`
  of `start` and `stop` points.
- <https://github.com/francoisgn/soho-monitor/pull/55>: `xcrun actool` flags
  for a `.icon` input (`--compile`, `--platform macosx`,
  `--minimum-deployment-target`, `--app-icon AppIcon`,
  `--output-partial-info-plist`), the `Assets.car` and `AppIcon.icns` outputs,
  and the observation that actool exits 0 even when it compiles nothing.

The `.icon` folder is a package: `icon.json` plus an `Assets` folder holding
the files named by `image-name`.

`compile-icon.zsh` keeps only `Assets.car` and `CFBundleIconName`. It drops the
`AppIcon.icns` and the `CFBundleIconFile` entry actool also produces, so the
existing icns stays the macOS 15 icon.

## Unverified

The document has not been compiled or opened in Icon Composer, because this
repository's development Macs have only the Command Line Tools. The first run
on a Mac with Xcode 26 should confirm that actool accepts the document and that
the Dock shows the shield without a light border.

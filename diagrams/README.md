# Diagrams

Rendered with [DiagramForge](https://github.com/) using the `msft-azure` house-style
theme. Sources are plain text and live in `src/`; regenerate any time.

| File | Shows |
|---|---|
| `svg/architecture.svg` | What is actually deployed and how traffic is routed |
| `svg/auth-flow.svg` | How a developer connects, and where identity is enforced |
| `png/*.png` | Same diagrams, for README and chat rendering |

The rendered SVG and PNG files are committed, so **you do not need DiagramForge
to use this repository** — only to change the diagrams.

SVG is the source of truth — embed those in slides and PDFs. The PNGs exist only
because SVG rendering is inconsistent across Git hosts and preview panes.

## Regenerating

```bash
FORGE=~/MSFT-LEGACY/DiagramForge

for f in src/*.mmd; do
  name=$(basename "$f" .mmd)
  dotnet run --project $FORGE/src/DiagramForge.Cli -c Release -- \
    "$(pwd)/$f" -o "$(pwd)/svg/${name}.svg" \
    --theme-file "$(pwd)/themes/msft-azure.json"
done
```

The SVGs are self-contained with native `<text>` elements, so they drop into
PowerPoint, Keynote, or a PDF pipeline without a browser or font embedding step.

Then regenerate the PNGs with headless Chrome (ImageMagick fails on the Segoe UI
font references). Sizing the window from the SVG viewport avoids clipping:

```bash
CHROME='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'

for n in architecture auth-flow; do
  W=$(grep -o 'width="[0-9.]*"' "svg/$n.svg" | head -1 | grep -o '[0-9.]*')
  H=$(grep -o 'height="[0-9.]*"' "svg/$n.svg" | head -1 | grep -o '[0-9.]*')
  "$CHROME" --headless --disable-gpu --hide-scrollbars \
    --default-background-color=FFFFFF \
    --screenshot="$(pwd)/png/$n.png" --window-size=${W%.*}x${H%.*} \
    "file://$(pwd)/svg/$n.svg"
done
```

## Notes on the renderer

Two things cost time and are worth knowing before editing:

- **`<br/>` is not supported.** It renders as literal text. Keep node labels to a
  single line and let the layout engine wrap them.
- **Subgraphs are fragile.** With more than two or three, boxes overlap and nodes
  declared outside a subgraph get visually absorbed into one. The flat
  left-to-right flow used here renders reliably; prefer it over nested grouping.
- **Do not label a fan-out.** Where one node has three or more outgoing edges,
  edge labels collide with each other and with the curves. Put the distinguishing
  detail in the destination node's label instead — that is why `architecture.mmd`
  names the boxes rather than the arrows.

Keep edge labels to one or two words — longer ones collide with adjacent nodes.

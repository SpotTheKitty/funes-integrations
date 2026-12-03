"""Draws the integrations badge, in a light and a dark version: one row per integration in the
catalog, with its label and its id.

    python3 .github/bucket/badge.py catalog.json . out

writes `out/badge-light.svg` and `out/badge-dark.svg`. Labels come from `<root>/<id>/manifest.json`.
The SVG keeps to presentation attributes, since the bucket serves files under a CSP that refuses
style sheets. Its font is monospace, so a column is as wide as its longest text, and `textLength`
holds each text to that width in any font.
"""

import json
import sys
from html import escape
from pathlib import Path

TITLE = "funes integrations"
FONT = "ui-monospace,SFMono-Regular,SF Mono,Menlo,Consolas,Liberation Mono,monospace"
SIZE = 11
CHAR = 0.6 * SIZE
ROW = 20
PAD = 8
# GitHub's colours for each theme: ground, border and title, then label and id.
THEMES = {
    "light": ("#f6f8fa", "#d0d7de", "#59636e", "#1f2328", "#0969da"),
    "dark": ("#161b22", "#30363d", "#8b949e", "#e6edf3", "#79c0ff"),
}


def num(x):
    return f"{round(x, 1):g}"


def text(x, y, s, fill):
    return (
        f'<text x="{num(x)}" y="{num(y)}" fill="{fill}" textLength="{num(len(s) * CHAR)}">'
        f"{escape(s)}</text>"
    )


def draw(rows, theme):
    ground, border, title, *columns = theme
    widths = [max(len(s) for s in column) * CHAR + 2 * PAD for column in zip(*rows)]
    width = max(sum(widths), len(TITLE) * CHAR + 2 * PAD)
    height = ROW * (len(rows) + 1) + PAD
    # Half the padding goes above the title. 14 sets an 11px font's baseline mid-row.
    lines = [text(PAD, PAD / 2 + 14, TITLE, title)]
    for i, row in enumerate(rows, start=1):
        x = 0
        for s, w, fill in zip(row, widths, columns):
            lines.append(text(x + PAD, PAD / 2 + i * ROW + 14, s, fill))
            x += w
    listed = ", ".join(f"{label} ({id})" for label, id in rows)
    summary = escape(f"{TITLE}: {listed}")
    svg = (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{num(width)}" height="{height}" '
        f'role="img" aria-label="{summary}">'
    )
    card = (
        f'<rect x=".5" y=".5" width="{num(width - 1)}" height="{height - 1}" rx="6" '
        f'fill="{ground}" stroke="{border}"/>'
    )
    font = f'<g font-family="{FONT}" font-size="{SIZE}">'
    return "\n".join([svg, f"<title>{summary}</title>", card, font, *lines, "</g>", "</svg>", ""])


def main(catalog_path, root, out):
    integrations = json.loads(Path(catalog_path).read_text())["integrations"]
    rows = []
    for id in sorted(integrations):
        manifest = json.loads(Path(root, id, "manifest.json").read_text())
        rows.append((manifest["label"], id))
    for name, theme in THEMES.items():
        Path(out, f"badge-{name}.svg").write_text(draw(rows, theme))


if __name__ == "__main__":
    main(*sys.argv[1:])

# Architecture presentation

A 20-minute technical overview of the comolechuga architecture, written with
[Marp](https://marp.app). The diagrams are [Mermaid](https://mermaid.js.org)
files rendered to SVG. Speaker notes are HTML comments in `slides.md`.

`.github/workflows/presentation.yml` builds it on every change and publishes
it to GitHub Pages, with a PDF next to the HTML.

```sh
npm ci
npm run build    # diagrams/*.svg, dist/index.html, dist/comolechuga-architecture.pdf
npm run serve    # live preview while editing
```

Rendering needs Chrome or Chromium. Point to it with `CHROME_PATH` (Marp) and
`PUPPETEER_EXECUTABLE_PATH` (Mermaid), for example `/usr/bin/chromium`.

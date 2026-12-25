# apple/tools

## gen-theme.ts

Generates `Packages/IrisUI/Sources/IrisUI/Theme/BasaltTokens.generated.swift` from the pinned
`basalt-ui` release (exact version in `package.json`, locked in `bun.lock`).

```bash
cd apple/tools && bun install --frozen-lockfile && bun gen-theme.ts          # regenerate
cd apple/tools && bun install --frozen-lockfile && bun gen-theme.ts --check  # CI gate: exit 1 on drift
```

- **Install approach:** `bunfig.toml` sets `[install] peer = false`, so basalt-ui's peer dependencies (React, Mantine
  and more) stay out of `node_modules`. Its regular dependencies (shiki, react-markdown, @base-ui/react and more) still
  install. The script imports only `basalt-ui/tokens`.
- **Source of values:** the script reads `buildPaletteCss()` (public API) with a `data-theme` scheme selector and
  parses the light and dark `--basalt-*` blocks, so the Swift tokens match what the web renders. Hex and `rgb()` values
  are converted to sRGB components; any other color format fails the run instead of being guessed.
- **Bumping basalt-ui:** change the version in `package.json`, `bun install`, `bun gen-theme.ts`, commit the lockfile.
  The Swift file changes only when a token value does: its header and enum carry no version, so a bump that moves no token leaves it alone.

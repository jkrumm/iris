import type { Theme } from "./payload";

/** Sets color-scheme, data-scheme, data-theme and (when sent) the --iris-* variables on <html>. */
export function applyTheme(theme: Theme, root: HTMLElement = document.documentElement): void {
  root.style.colorScheme = theme.scheme;
  root.dataset.scheme = theme.scheme;
  // basalt-ui's tokens choose their scheme by this attribute.
  root.dataset.theme = theme.scheme;
  for (const [name, value] of Object.entries(theme.vars ?? {})) {
    if (name.startsWith("--")) root.style.setProperty(name, value);
  }
}

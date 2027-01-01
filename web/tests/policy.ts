/**
 * Mirrors `ArtifactSchemeHandler.bundledPolicy`
 * (apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactSchemeHandler.swift). The host's scheme source
 * `iris-artifact:` cannot match an http origin, so it becomes `'self'` here; every other directive is the same
 * (tests/csp.spec.ts compares the two strings).
 */
export const HOST_POLICY =
  "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; " +
  "font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

/**
 * Mirrors `ArtifactSchemeHandler.documentPolicy`: a generated HTML document gets inline styles and data images, no script, no
 * network (tests/csp.spec.ts compares the two strings).
 */
export const DOCUMENT_POLICY =
  "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'; " +
  "frame-ancestors 'none'";

/** Mirrors `ArtifactSchemeHandler.chartDocumentPolicy`, with `'self'` for the iris-artifact: scheme in `style-src`. */
export const chartDocumentPolicy = (nonce: string): string =>
  `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'unsafe-inline' 'self'; img-src data:; font-src data:; ` +
  "base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

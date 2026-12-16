/**
 * Mirrors `ArtifactDocumentStyle.inject` (apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactDocumentStyle.swift):
 * the style element goes right after the document's opening <head> tag, so the document's own head content comes after it; a
 * document without a head gets it after <html>, one without either after its doctype, or at the very start.
 */
export function injectDocumentStyle(html: string, css: string): string {
  const style = `<style id="iris-doc">\n${css}</style>`;
  for (const opening of [/<head(?:\s[^>]*)?>/i, /<html(?:\s[^>]*)?>/i, /<!doctype[^>]*>/i]) {
    const match = opening.exec(html);
    if (match) {
      const end = match.index + match[0].length;
      return html.slice(0, end) + style + html.slice(end);
    }
  }
  return style + html;
}

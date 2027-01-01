/**
 * Mirrors `ArtifactDocumentStyle.injectCharts`: the chart script and stylesheet go in front of everything but the doctype. The
 * test server's flat paths stand for `iris-artifact://app/`.
 */
export function injectCharts(html: string, nonce: string): string {
  const element =
    `<script nonce="${nonce}" src="/artifact.js" data-locale="en" defer></script>` +
    `<style>@import url("/chart.css") layer(page);</style>`;
  const doctype = /^(?:\s|<!--(?:(?!-->)[\s\S])*-->)*<!doctype[^>]*>/i.exec(html);
  const end = doctype?.[0].length ?? 0;
  return html.slice(0, end) + element + html.slice(end);
}

/**
 * Mirrors `ArtifactDocumentStyle.inject` (apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactDocumentStyle.swift):
 * the style element goes right after the document's opening <head> tag, so the document's own head content comes after it; a
 * document without a head gets it after <html>, one without either after its doctype, or at the very start. Like
 * `ArtifactDocumentStyle.served`, a document that names no viewport gets one in front of the style.
 */
export function injectDocumentStyle(html: string, css: string): string {
  const viewport = /<meta[^>]+name\s*=\s*["']?viewport/i.test(html)
    ? ""
    : '<meta name="viewport" content="width=device-width, initial-scale=1">';
  const style = `${viewport}<style id="iris-doc">\n${css}</style>`;
  for (const opening of [/<head(?:\s[^>]*)?>/i, /<html(?:\s[^>]*)?>/i, /<!doctype[^>]*>/i]) {
    const match = opening.exec(html);
    if (match) {
      const end = match.index + match[0].length;
      return html.slice(0, end) + style + html.slice(end);
    }
  }
  return style + html;
}

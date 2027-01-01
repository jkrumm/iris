# Writing documents for Iris

A document is an `iris-doc` fence in a reply, a Pin's content or an Ask's attachment, in Markdown or HTML. Both formats read the same: Iris brings the style, so a document is content only. Write plain semantic HTML or plain Markdown, no CSS and no `<style>`.

## The reading style

- 17 px text, line height 1.5, lines of at most 68 characters, clear heading steps.
- Light and dark follow the reader's device; never set colours.
- Tables turn into stacked records on a phone: the first cell is the record's title and every other cell shows its column name beside the value. In HTML give each body cell a `data-label` with its column name (a table without labels stays a table); in Markdown the label is the column header.
- Quotes, code blocks, lists, links and pictures are styled; code wraps instead of scrolling.
- Printing uses a plain black on white page.
- The viewer offers the text size small, default and large, opens a tapped picture full screen with zoom, and shares an HTML document with its stylesheet so it looks the same in a browser.

A document that brings its own `<style>` keeps working: the Iris style costs nothing in specificity, so the document's own rules always win. It sets its own colours for everything it colours: a document that sets only a background keeps the reader's text colour on it.

## Pictures

Upload a picture once (`POST /uploads`, see `docs/http-api.md`, **Images in documents**) and name it with the `iris-image:<id>` reference the upload returned: Markdown `![alt](iris-image:<id>)`, HTML `<img src="iris-image:<id>" alt="…">`. No remote URLs, no video.

A caption makes a picture a figure. In HTML wrap it in `<figure>` with a `<figcaption>`. In Markdown put the caption in the title of a picture that stands alone in its paragraph: `![alt](iris-image:<id> "Caption")`.

## The classes

HTML documents have these classes and no others, besides `pre.chart` (**Charts** below). Markdown has none (no raw HTML): it uses blockquotes, tables, task lists and figures.

| Class | Use |
|-|-|
| `lead` | The opening paragraph: larger and calmer. `<p class="lead">…</p>` |
| `callout` | A note with a coloured bar. `data-tone` is `neutral`, `info`, `success`, `warning` or `danger`. `<div class="callout" data-tone="warning">…</div>` |
| `facts` | A grid of figures: a `dl` of `div`s, each with a `dt` label and a `dd` value. |
| `cards` | A grid of boxes: a `div` whose children are the cards. |
| `badge` | A short status word inline. `data-tone` as for `callout`. `<span class="badge" data-tone="success">fixed</span>` |
| `figure` with `figcaption` | A picture with its caption (the elements, not a class). |

```html
<p class="lead">One sentence that says what the report found.</p>

<div class="callout" data-tone="info"><strong>Note.</strong> A callout can hold several paragraphs.</div>

<dl class="facts">
  <div><dt>Memos</dt><dd>128</dd></div>
  <div><dt>Failed</dt><dd>2</dd></div>
</dl>

<div class="cards">
  <div><h3>Title <span class="badge" data-tone="warning">open</span></h3><p>Body.</p></div>
  <div><h3>Title</h3><p>Body.</p></div>
</div>

<figure>
  <img src="iris-image:<id>" alt="What the picture shows" />
  <figcaption>What to take from it.</figcaption>
</figure>
```

## Charts

An HTML document holds a real chart as a `pre` with the class `chart` whose text is an `iris-show` spec of type `chart`, as JSON with `<` written `&lt;` and `&` written `&amp;`:

```html
<h2>Memos per day</h2>
<pre class="chart">
{ "type": "chart", "kind": "bar", "x": ["Mon", "Tue", "Wed"],
  "series": [{ "name": "Memos", "values": [4, 7, 5] }] }
</pre>
```

Iris draws it in place of the `pre`, in the reader's scheme and language. The fields and limits are the show spec's (`contracts/schema/artifacts.show-spec.json`): `kind` is `bar`, `line`, `area` or `pie`, and every series has one value per `x`.

- A spec that does not validate, and any other type, stays readable as code. At most 12 charts per document.
- A shared file or a browser has no Iris, so the spec reads as code there: say the finding in the text too.
- Only a document has this. In Markdown, put an `iris-show` fence beside it.

## A complete HTML report

```html
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <title>Pipeline report, week 50</title>
  </head>
  <body>
    <h1>Pipeline report, week 50</h1>
    <p class="lead">
      Memos got through the pipeline in a median of 14 s, down from 19 s. One step still holds most
      of the wait.
    </p>

    <dl class="facts">
      <div>
        <dt>Memos</dt>
        <dd>128</dd>
      </div>
      <div>
        <dt>Median time</dt>
        <dd>14 s</dd>
      </div>
      <div>
        <dt>Failed</dt>
        <dd>2</dd>
      </div>
      <div>
        <dt>Spend</dt>
        <dd>$1.84</dd>
      </div>
    </dl>

    <div class="callout" data-tone="warning">
      <strong>Act is the slow step.</strong> It takes 8.1 s of the 14 s and its tail reaches 31 s
      when the agent runs a long search.
    </div>

    <h2>Where the time goes</h2>
    <figure>
      <img src="iris-image:steps" alt="Bar chart of the median seconds per step" />
      <figcaption>Median seconds per step, week 50. Act is more than half of the total.</figcaption>
    </figure>

    <table>
      <thead>
        <tr>
          <th>Step</th>
          <th>Median</th>
          <th>Slowest</th>
          <th>Share</th>
        </tr>
      </thead>
      <tbody>
        <tr>
          <td data-label="Step">Upload</td>
          <td data-label="Median">1.4 s</td>
          <td data-label="Slowest">3.0 s</td>
          <td data-label="Share">10%</td>
        </tr>
        <tr>
          <td data-label="Step">Transcribe</td>
          <td data-label="Median">4.2 s</td>
          <td data-label="Slowest">9.5 s</td>
          <td data-label="Share">30%</td>
        </tr>
        <tr>
          <td data-label="Step">Act</td>
          <td data-label="Median">8.1 s</td>
          <td data-label="Slowest">31 s</td>
          <td data-label="Share">58%</td>
        </tr>
        <tr>
          <td data-label="Step">Notify</td>
          <td data-label="Median">0.9 s</td>
          <td data-label="Slowest">1.6 s</td>
          <td data-label="Share">2%</td>
        </tr>
      </tbody>
    </table>

    <h2>Findings</h2>
    <div class="cards">
      <div>
        <h3>Transcripts <span class="badge" data-tone="success">fixed</span></h3>
        <p>
          Segments are transcribed while the recording is still running, so the last one is the only
          wait.
        </p>
      </div>
      <div>
        <h3>Long searches <span class="badge" data-tone="warning">open</span></h3>
        <p>A search that runs past 20 s is the whole tail. The builder agent can cut it short.</p>
      </div>
      <div>
        <h3>Notifications <span class="badge" data-tone="info">watching</span></h3>
        <p>The reports sender delivers within 1 s; nothing to change.</p>
      </div>
    </div>

    <blockquote>
      The median is what a person feels; the slowest run is what they remember.
    </blockquote>

    <h2>Reproduce</h2>
    <p>The figures come from the step timeline of each memo:</p>
    <pre><code>make logs | grep step.done | jq -s 'group_by(.step) | map({step: .[0].step, n: length})'</code></pre>
  </body>
</html>
```

## A complete Markdown report

````md
# Pipeline report, week 50

Memos got through the pipeline in a median of **14 s**, down from 19 s. One step still holds most of the wait.

> **Act is the slow step.** It takes 8.1 s of the 14 s and its tail reaches 31 s when the agent runs a long search.

## Where the time goes

![Bar chart of the median seconds per step](iris-image:steps "Median seconds per step, week 50. Act is more than half of the total.")

| Step       | Median | Slowest | Share |
| ---------- | -----: | ------: | ----: |
| Upload     |  1.4 s |   3.0 s |   10% |
| Transcribe |  4.2 s |   9.5 s |   30% |
| Act        |  8.1 s |    31 s |   58% |
| Notify     |  0.9 s |   1.6 s |    2% |

## Findings

1. **Transcripts, fixed.** Segments are transcribed while the recording is still running, so the last one is the only wait.
2. **Long searches, open.** A search that runs past 20 s is the whole tail. The builder agent can cut it short.
3. **Notifications, watching.** The reports sender delivers within 1 s; nothing to change.

### Next

- [x] Transcribe while recording
- [ ] Cap a search at 20 s
- [ ] Count failed memos per day

The figures come from the step timeline of each memo:

```bash
make logs | grep step.done | jq -s 'group_by(.step) | map({step: .[0].step, n: length})'
```
````

## Limits

Your own scripts never run and there is no network: a `<script>`, an `onclick`, a remote image or a web font does nothing. The one script on the page is Iris' own chart renderer, which the app adds to a document with a `pre.chart`. Inline `<style>` and `style=""` work. Mermaid inside documents comes later.

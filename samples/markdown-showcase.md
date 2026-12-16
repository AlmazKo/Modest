---
title: Markdown showcase
purpose: every kind of block and inline the page knows, in one file
---

# Markdown showcase

One of everything Modest shows as a page: text, lists, tasks, code, quotes, tables, pictures and links.
Switch between the page and the source with the button in the toolbar.

Contents: [Text](#text) · [Lists](#lists) · [Tasks](#tasks) · [Code](#code) · [Quotes](#quotes) · [Tables](#tables) · [Pictures](#pictures) · [Links](#links) · [Edge cases](#edge-cases)

## Text

Plain text, **bold**, *italic*, ***bold italic***, ~~struck through~~ and `inline code`.
Underscores work too: __bold__ and _italic_, but a snake_case_name stays as it is.

A long paragraph, to see the wrapping: the quick brown fox jumps over the lazy dog, and then the dog, being lazy, lets it; the fox jumps again, the line runs out of room, and the text goes on below at the same left edge without a break in the middle of a word.

A line ending in two spaces  
breaks here, and one ending in a backslash\
breaks here.

Entities: &amp; &lt; &gt; &quot; &copy; &mdash; &hellip; — and escapes: \*not italic\*, \# not a heading, \`not code\`.

Other scripts and symbols: Привет, мир · 東山トレイル · Ελληνικά · ½ ≠ → ✓ · 😀 🍁 🚀

# Heading 1
## Heading 2
### Heading 3
#### Heading 4
##### Heading 5
###### Heading 6

Underlined heading, level one
=============================

Underlined heading, level two
-----------------------------

## Lists

- First item
- Second item, with **bold** and `code`
  - Nested item
  - Another nested item, long enough to wrap onto a second line so that the continuation can be seen to line up with the text above it and not with the bullet
    - Third level
      - Fourth level
- Third item

* Stars
+ and pluses make lists as well

1. One
2. Two
3. Three
   1. Three point one
   2. Three point two
4. Four

A list may start from any number:

7. Seven
8. Eight, counted on from it

- An item with more than one paragraph.

  The second paragraph belongs to the same item.

  ```sh
  echo "and so does this code"
  ```

- The next item.

## Tasks

- [x] Read a Markdown file
- [x] Show it as a page
- [ ] Select and copy text
- [ ] A task with a [link](https://example.com) and `code`
  - [x] A nested done task
  - [ ] A nested open task

## Code

Inline: call `Page.changed()` after `EditorView.replace(_:_:with:)`, or press `⌘C`.

```swift
/// Adds two numbers.
func add(_ a: Int, _ b: Int) -> Int {
    return a + b   // the sum
}
let names = ["Modest", "Markdown"].map { $0.uppercased() }
```

```kotlin
data class Trail(val name: String, val km: Double)

fun longest(trails: List<Trail>): Trail? = trails.maxByOrNull { it.km }
```

```python
def fib(n: int) -> int:
    """The n-th Fibonacci number."""
    a, b = 0, 1
    for _ in range(n):
        a, b = b, a + b
    return a
```

```json
{"name": "modest", "version": "0.1", "tags": ["editor", "metal"], "fast": true, "plugins": null}
```

```yaml
app:
  name: Modest
  features: [markdown, csv]
```

```sql
select name, km from trails where km > 10 order by km desc;
```

```sh
./gradlew test itest    # unit + integration tests
xcodebuild -project Modest.xcodeproj -scheme Modest -configuration Release -derivedDataPath build build > build.log 2>&1; echo exit=$?
```

```
A fence without a language: plain text,
    with its indentation kept.
```

    Indented by four spaces:
    code as well.

## Quotes

> A quote, with *emphasis* and `code`.
> It goes on for a second line.

> A quote can hold other blocks:
>
> - a list
> - of items
>
> ```swift
> let quoted = true
> ```
>
> > And a quote inside a quote.

## Tables

| Trail | Region | Km | Difficulty | Notes |
|:------|:------:|---:|:-----------|-------|
| Eagle Ridge | North Cascades | 12.4 | hard | Steep, **exposed**; bring poles |
| Lakeside Loop | Olympic | 5.1 | easy | Good for kids |
| Granite Pass Traverse | Sierra Nevada | 28.75 | very hard | Snow until July, `permit` needed |
| 東山トレイル | Kyoto | 9.3 | easy | 紅葉 🍁 |

A table too wide for the page — its columns narrow and the text wraps in its cells, never cut:

| Key | Meaning | Default | Where it is read | Since | Remarks |
|-----|---------|---------|------------------|-------|---------|
| `renderMarkdown` | Whether a Markdown file is shown as a page and a CSV file as a table | on | `Settings.renderMarkdown`, read on every change of the title | 0.1 | The same button and menu item switch both kinds of file |
| `pageSize` | The size of the text of a Markdown page, in points | 15 | `Settings.pageSize` | 0.1 | Headings and code are set from it |

A table with one column:

| Alone |
|-------|
| a |
| b |

## Pictures

A PNG, narrowed to the page when it is wider:

![The editor showing a folder](../docs/images/folder.png)

An SVG chart:

![CPU time of several editors](../docs/images/editors-cpu_s.svg)

A picture that is a link:

[![A Markdown file in the editor](../docs/images/markdown.png)](https://example.com/modest)

A picture in the middle of a line stands on it, as a badge does: ![build: passing](badge.svg) — and one that is a link, [![build: passing](badge.svg)](https://example.com/ci), and the text goes on.

A picture that is not there: ![Missing picture](nowhere.png)

A picture on the web is not fetched — the page does not go to the network:

![A remote picture](https://example.com/picture.png)

## Links

- To a file beside this one: [sample.md](sample.md), [sample.json](sample.json)
- To a file above: [the rules for agents](../AGENTS.md), [the README](../README.md)
- To a heading of this page: [back to Tables](#tables), [to the top](#markdown-showcase)
- To the web: [example.com](https://example.com "with a title")
- An address written out: https://example.com/a/b?c=d, and one in brackets: <https://example.com>
- A mail address: <mailto:hello@example.com>
- A link in **[bold](https://example.com)** and one with `[code](https://example.com)` inside code, which is not a link

---

## References, footnotes and alerts

A reference link [like this][ref], one [named by its text][], and a [shortcut]. A footnote[^note], another[^long], and the first again[^note].

[ref]: https://example.com/reference
[named by its text]: https://example.com/named
[Shortcut]: https://example.com/shortcut "Names are matched whatever their case"
[^note]: The footnote's text — its ↩ leads back to where it was first referred to.
[^long]: A footnote can hold more than a line,
    indented under it,

    and a second paragraph.

> [!NOTE]
> Useful information that users should know, even when skimming content.

> [!TIP]
> Helpful advice for doing things better or more easily.

> [!IMPORTANT]
> Key information users need to know to achieve their goal.

> [!WARNING]
> Urgent info that needs immediate user attention to avoid problems.

> [!CAUTION]
> Advises about risks or negative outcomes of certain actions.

## Character references and HTML

Named and numbered: &copy; &rarr; &hearts; &frac12; &#8212; &#x1F600; — and one that is no name stays as written: &bogus;.

HTML is not laid out, only coloured as the editor colours it: press <kbd>⌘</kbd> <kbd>S</kbd>, or <span style="color:red">a span</span>, and <img src="badge.svg" width="40" alt="x"/>.

<p align="center">
  <b>A block of HTML</b> stays its text as well.
</p>

## Edge cases

<!-- A comment: not on the page. -->

A very long word that cannot be broken at a space: Pneumonoultramicroscopicsilicovolcanoconiosis_Pneumonoultramicroscopicsilicovolcanoconiosis_Pneumonoultramicroscopicsilicovolcanoconiosis_Pneumonoultramicroscopicsilicovolcanoconiosis.

Stars that open nothing: 2 * 3 * 4 = 24, and a lone ` backtick.

An empty list item and an empty quote:

-
- after the empty one

>

***

The end.

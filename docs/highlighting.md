# Replacing tree-sitter for syntax highlighting

**Keep tree-sitter for the editor and diffs.** There are real options
for colouring text. Sanductor does not need a syntax tree for
navigation or refactoring. It does need fast, accurate colours for
incomplete lines, multi-line files and 15 grammars. No alternative
tested here matched all three.

The [release measurements](dependencies.md#release-size-and-compilation)
put the **upper bound** on the Mac saving at 20.27 MB of linked symbols
before adding a replacement. Of this, 20.03 MB is generated grammars.
Swift alone is 7.96 MB, C++ 3.43 MB and Ruby 2.10 MB. Replacing just
the Swift wrapper would save at most 128 kB. The phone links none of
this. No grammar compiled on an ordinary app edit.

## Can the Prism we already ship do it?

[Textual](https://github.com/MikeMcQuaid/textual) uses Prism 1.29.0
in JavaScriptCore to colour Markdown fences. Its bundle is about
139 kB of JavaScript.
Using that for the editor and diffs would avoid a second set of
grammars. [CodeHighlighter](../Sources/TerminalUI/CodeHighlighter.swift)
currently caches lines by their original bytes and parses a whole
document on a cache miss. It does not reuse the old tree between edits.

| Work on Mac, warm | tree-sitter | Bundled Prism | Prism returning compact ranges |
|---|---:|---:|---:|
| 100 different Swift lines, uncached tokens | 1.32 ms | 3.15 ms | n/a |
| Swift file, 10,231 bytes | 2.89 ms | 5.56 ms | 3.88 ms |
| Ruby file, 1,310 bytes | 0.97 ms | 1.37 ms | 1.04 ms |

JavaScriptCore setup and grammar loading took another 37 ms on first
use. A second pass over 100 cached Swift lines took tree-sitter’s
caller 0.052 ms. The existing line-only Swift fallback took 0.38 ms
uncached but missed the Swift macro and Ruby heredoc. It cannot track
strings or comments across lines.

- Prism registered **14 of 15** tree-sitter languages. ERB fell back to
  plain text. The [ERB grammar](https://github.com/PrismJS/prism/blob/v1.29.0/components/prism-erb.min.js)
  also needs template hooks. The current bridge calls `Prism.tokenize`
  directly. In a mixed PHP and HTML probe this coloured text outside
  the PHP tags. Running the before and after hooks fixed that sample.
- Prism left `macro` plain in `macro stringify()`. Tree-sitter recognised
  the keyword. All 90 Prism UTF-16 round trips preserved the original
  text, including combining marks, emoji and CRLF. That check also
  passes for plain text, so it says nothing about colour accuracy.
- The comparison exposed a missing Turtle dependency in the bundled
  JavaScript. SPARQL initialisation stopped registration before diff
  and git. Both now load. The benchmark includes the fix.

The first replacement to trial is **Prism with template hooks, ERB and
compact ranges** if download size becomes the priority. Keep it behind
the same highlighter. Textual’s actor is asynchronous while the editor
expects synchronous UTF-16 ranges. Measure cold start, scrolling and
large or pathological inputs off the main thread before switching.
Check partial lines, embedded languages and cache invalidation against
the [grammar fixtures](../Tests/TerminalUITests/CodeHighlighterTests.swift).
No second editor highlighter was added.

These are standalone measurements on an M5 Max with optimised Swift
and C. The probe used the app highlighter with resource lookup adapted
for the harness and the bundled JavaScriptCore token function. The
compact variant returned offset, length and kind triples instead of
token dictionaries. Values are medians of three process medians after
three warm-ups, 45 batches of 100 varying Swift declarations or 35
whole-file runs. The documents were CodeHighlighter.swift and 30 Ruby
functions. The 90 round trips used six inputs per language including
plain fallback. Timings exclude UI, scheduling and typography.

## Other options

| Option | What we gain | What we lose or take on |
|---|---|---|
| [Rork Highlighter](https://github.com/rorkai/rork-highlighter/tree/0.5.0#application-footprint) | Swift TextMate engine with UTF-16 spans and incremental sessions. Upstream reports about 0.9 MB in a stripped iOS probe plus 332 kB of compressed grammars. | [13 of our 15](https://github.com/rorkai/rork-highlighter/blob/0.5.0/Sources/RorkHighlighter/RorkHighlighter.docc/BundledLanguages.md), missing PHP and ERB. Vendors [archived Oniguruma](https://github.com/kkos/oniguruma). No Mac size measurement here. |
| [HighlightKit](https://github.com/PhraseHQ/HighlightKit/tree/0.2.0#languages) | Pure Swift, no dependencies, UTF-16 tokens and incremental line state. Closest Swift-only candidate. | 14 of 15, missing ERB. Its highlight.js port has [fidelity limits](https://github.com/PhraseHQ/HighlightKit/blob/0.2.0/Docs/FIDELITY.md#incremental-line-by-line-highlighting). Like Rork, tiny adoption and no outside PR sample. |
| [highlight.js](https://github.com/highlightjs/highlight.js) | Custom subset of languages including [ERB](https://github.com/highlightjs/highlight.js/blob/11.13.0/src/languages/erb.js), active releases and outside merges. | New JavaScript engine integration, token mapping and grammar testing. Avoid HTML round trips and language auto-detection in diffs. |
| [HighlightSwift](https://github.com/appstefan/HighlightSwift) or [HighlighterSwift](https://github.com/smittytone/HighlighterSwift) | Swift interfaces to highlight.js that can deliver styled code for display. | The editor needs semantic ranges and its own palette. A wrapper also controls when we get grammar updates. HighlighterSwift has tags without GitHub Releases. |
| [Shiki](https://shiki.style/guide/grammars) or [vscode-textmate](https://github.com/microsoft/vscode-textmate) | TextMate grammars, nested languages and state between lines. Shiki adds themes and packaged grammars. | JavaScript runtime, regular expression engine, grammar and theme assets. Need scope mapping, per-file state and a strategy for fragments without preceding lines. |
| [syntect](https://github.com/trishume/syntect) | Native Rust, cached syntax sets and multiline scopes. | Separate build, Swift bridge, grammar licences, conversion of byte offsets to UTF-16 and no measured Mac saving. |
| [SwiftSyntax and SwiftIDEUtils](https://github.com/swiftlang/swift-syntax/blob/604.0.0/Sources/SwiftIDEUtils/Syntax%2BClassifications.swift#L17-L52) | Swift’s parser and lexical classifications including incomplete Swift. | One of 15 languages. Adds its own build cost and byte range conversion. Leaves another engine for other files. |
| [SourceKit-LSP](https://github.com/swiftlang/sourcekit-lsp) | Project-aware semantic information for supported languages. | Requires a toolchain, server lifecycle and project state. [Semantic tokens](https://forums.swift.org/t/wrong-response-to-semantic-tokens-request-in-swift-6-4/89584) alone leave gaps. Detached diff lines often have no project. |
| [CodeEditLanguages](https://github.com/CodeEditApp/CodeEditLanguages) | Convenience of prepackaged language support. | Uses tree-sitter itself. Can simplify integration but retains parser costs and adds another release cycle. |

## Adoption and releases

Same [snapshot and definitions](dependencies.md#renderer-choices) as
the renderer comparison, 28 December 2026. See [outside merge rates
and waiting times](pull-requests.md#highlighting-alternatives).
Language counts indicate potential coverage. Only tree-sitter, Prism
and the built-in fallback were benchmarked. There is no defensible
linked-code percentage for the other options without building them.

| Repository | Latest release | 2026 | Stars | Forks | Watchers |
|---|---|---:|---:|---:|---:|
| [PrismJS/prism](https://github.com/PrismJS/prism/releases) | [v1.30.0](https://github.com/PrismJS/prism/releases/tag/v1.30.0) 10 Mar 2025 | 0 | 13,163 | 1,454 | 120 |
| [rorkai/rork-highlighter](https://github.com/rorkai/rork-highlighter/releases) | [0.5.0](https://github.com/rorkai/rork-highlighter/releases/tag/0.5.0) 5 Dec 2026 | 6 | 5 | 1 | 0 |
| [swiftlang/swift-syntax](https://github.com/swiftlang/swift-syntax/releases) | [604.0.0](https://github.com/swiftlang/swift-syntax/releases/tag/604.0.0) 15 Sep 2026 | 4 | 3,729 | 580 | 169 |
| [swiftlang/sourcekit-lsp](https://github.com/swiftlang/sourcekit-lsp/releases) | [swift-6.4.4-RELEASE](https://github.com/swiftlang/sourcekit-lsp/releases/tag/swift-6.4.4-RELEASE) 16 Dec 2026 | 4 | 3,950 | 423 | 149 |
| [highlightjs/highlight.js](https://github.com/highlightjs/highlight.js/releases) | [11.13.0](https://github.com/highlightjs/highlight.js/releases/tag/11.13.0) 15 Dec 2026 | 3 | 25,039 | 3,796 | 291 |
| [appstefan/HighlightSwift](https://github.com/appstefan/HighlightSwift/releases) | [v1.2.0](https://github.com/appstefan/HighlightSwift/releases/tag/v1.2.0) 20 Nov 2026 | 1 | 213 | 39 | 6 |
| [shikijs/shiki](https://github.com/shikijs/shiki/releases) | [v4.8.2](https://github.com/shikijs/shiki/releases/tag/v4.8.2) 22 Dec 2026 | 22 | 13,996 | 646 | 23 |
| [microsoft/vscode-textmate](https://github.com/microsoft/vscode-textmate/releases) | [v9.4.1](https://github.com/microsoft/vscode-textmate/releases/tag/v9.4.1) 5 Dec 2026 | 4 | 706 | 141 | 48 |
| [trishume/syntect](https://github.com/trishume/syntect/releases) | [v5.3.0](https://github.com/trishume/syntect/releases/tag/v5.3.0) 27 Sep 2025 | 0 | 2,483 | 194 | 16 |
| [PhraseHQ/HighlightKit](https://github.com/PhraseHQ/HighlightKit/releases) | [0.2.0](https://github.com/PhraseHQ/HighlightKit/releases/tag/0.2.0) 14 Jul 2026 | 1 | 8 | 2 | 0 |
| [smittytone/HighlighterSwift](https://github.com/smittytone/HighlighterSwift/releases) | None | 0 | 116 | 37 | 5 |
| [CodeEditApp/CodeEditLanguages](https://github.com/CodeEditApp/CodeEditLanguages/releases) | [0.1.20](https://github.com/CodeEditApp/CodeEditLanguages/releases/tag/0.1.20) 20 Nov 2024 | 0 | 131 | 60 | 8 |

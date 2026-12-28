# Markdown and dependency review, 28 December 2026

**Use the [Textual fork](https://github.com/MikeMcQuaid/textual) on both platforms.**
It combines [rich copying][pr] with the no-maths path from
[optional maths](https://github.com/gonzalezreal/textual/pull/82).
Neither patch is in 0.5.0. Fenced maths displays and copies as source.
The [selection test][test] exercises the real rendered document.
On stock 0.5.0 it lost bold, inline code and emphasis in a table cell.
Move back to a release when it passes that test without shipping maths
and loads the diff grammar. Check partial selections and rich paste too.

**LiYanan’s MarkdownView is the first replacement worth testing.** It
merged nine of 14 outside PRs this year, averaging 3.2 days for those
merged. Textual merged six of 48, averaging 59 days. See the
[PR times and outcomes for each option](pull-requests.md). If we need
full control of selection, use [swift-markdown][parser] and a native
TextKit document behind the existing component. A rewrite is a larger
commitment than maintaining the small set of local changes.

The largest executable dependency is unrelated to Markdown layout.
See the [tree-sitter alternatives and timings](highlighting.md).

## Renderer choices

GitHub figures were read on 28 December 2026 UTC. Each repository link
opens its releases. Latest means most recently published public GitHub
Release, including backports. The 2026 count excludes drafts,
prereleases and standalone tags. Watchers are notification subscribers.
Forks have their own counts. A release gap alone cannot establish that
a project is abandoned.

| Repository | Latest release | 2026 | Stars | Forks | Watchers | Relevant Swift lines |
|---|---|---:|---:|---:|---:|---:|
| [gonzalezreal/textual](https://github.com/gonzalezreal/textual/releases) | [0.5.0](https://github.com/gonzalezreal/textual/releases/tag/0.5.0) 15 Jun 2026 | 6 | 942 | 170 | 14 | 12,603/13,188 (95.6%) |
| [MikeMcQuaid/textual](https://github.com/MikeMcQuaid/textual/releases) | None | 0 | 0 | 0 | 0 | 12,632/13,217 (95.6%) |
| [y-a-v-a/textual](https://github.com/y-a-v-a/textual/releases) | None | 0 | 0 | 0 | 0 | 15,687/17,834 (88.0%) |
| [modern-swift-dev/swift-markdown-ui](https://github.com/modern-swift-dev/swift-markdown-ui/releases) | [3.5.0](https://github.com/modern-swift-dev/swift-markdown-ui/releases/tag/3.5.0) 24 Dec 2026 | 4 | 0 | 0 | 0 | 8,559/24,082 (35.5%) |
| [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui/releases) | [2.4.1](https://github.com/gonzalezreal/swift-markdown-ui/releases/tag/2.4.1) 13 Oct 2024 | 0 | 3,949 | 558 | 25 | 5,923/7,630 (77.6%) |
| [LiYanan2004/MarkdownView](https://github.com/LiYanan2004/MarkdownView/releases) | [3.1.0](https://github.com/LiYanan2004/MarkdownView/releases/tag/3.1.0) 22 Dec 2026 | 4 | 858 | 83 | 5 | 8,013/11,299 (70.9%) |
| [werk-42/swift-markdown-engine](https://github.com/werk-42/swift-markdown-engine/releases) | [0.16.0](https://github.com/werk-42/swift-markdown-engine/releases/tag/0.16.0) 15 Nov 2026 | 20 | 1,306 | 144 | 4 | 16,559/23,152 (71.5%) |
| [SilverMarcs/SwiftMarkdownView](https://github.com/SilverMarcs/SwiftMarkdownView/releases) | None | 0 | 1 | 0 | 0 | 5,007/5,007 (100.0%) |
| [no-problem-dev/swift-markdown-view](https://github.com/no-problem-dev/swift-markdown-view/releases) | [8.0.0](https://github.com/no-problem-dev/swift-markdown-view/releases/tag/8.0.0) 28 Oct 2026 | 9 | 3 | 3 | 0 | 3,509/8,446 (41.5%) |
| [swiftlang/swift-markdown](https://github.com/swiftlang/swift-markdown/releases) | [0.9.0](https://github.com/swiftlang/swift-markdown/releases/tag/0.9.0) 21 Sep 2026 | 2 | 3,474 | 328 | 115 | 6,707/9,124 (73.5%) |
| [microsoft/SwiftStreamingMarkdown](https://github.com/microsoft/SwiftStreamingMarkdown/releases) | [v0.7.0](https://github.com/microsoft/SwiftStreamingMarkdown/releases/tag/v0.7.0) 2 Aug 2026 | 7 | 407 | 70 | 4 | 7,030/8,435 (83.3%) |
| [markedjs/marked](https://github.com/markedjs/marked/releases) | [v18.4.4](https://github.com/markedjs/marked/releases/tag/v18.4.4) 22 Dec 2026 | 32 | 37,385 | 4,021 | 376 | No JS needed |
| [software-mansion/enriched-markdown](https://github.com/software-mansion/enriched-markdown/releases) | [v1.2.0](https://github.com/software-mansion/enriched-markdown/releases/tag/v1.2.0) 12 Nov 2026 | 19 | 1,410 | 167 | 2 | 13,717/15,417 (89.0%) |
| [markdown-it/markdown-it](https://github.com/markdown-it/markdown-it/releases) | None | 0 | 22,096 | 1,863 | 178 | No JS needed |

**Scope** estimates the fraction of first-party Swift library lines
in files relevant to our rendering path on Mac and iPhone. It counts
physical lines, including comments, in the selected product's library
targets. It excludes tests, demos, DocC, resources, dependencies and
whole files dedicated to unwanted features. Mixed files count in full.
Examples of exclusions are the separate editor, DSL builders and extra
themes in Modern Swift, standalone inline views and maths extensions
in Textual and the editor, maths and Mermaid integrations in
no-problem-dev. The latter's model still recognises their syntax.
100% means no obvious whole files to exclude. The fork figures cover the
rich-copy branch at the time of the comparison. Use these estimates to
compare scope. Test coverage and linked bytes measure different things.

For stock Textual, the Mac index matched **58 of 586** public
declarations (9.9%) directly. Focused Markdown, review and reader tests
executed **3,376 of 7,521** instrumented lines (44.9%) across 123 of
170 instrumented files. Exercising fenced maths and selection as well
reached **4,603 lines** (61.2%) across 137 files. There are 192 Swift
source files in all. Index references miss indirect calls, while test
coverage misses untested paths and other platforms. The linker retains
92.1% of Textual’s attributed symbol bytes in the measured build.
Trimming to the public calls would remove essential layout, selection
and attachment code.

### What would change for readers?

On the Mac, keep one selection across paragraphs, code and tables
within a Markdown region. Rich paste should preserve inline styles and
real HTML cells. Separate comments and disclosures each have their own
selection. The iPhone reader uses the same renderer with simpler
styling and selection. Neither platform needs typeset maths.

[Sanductor’s Markdown component](../Sources/TerminalUI/MarkdownText.swift)
already handles much of the GitHub-specific work. HTML cleaning, native
disclosures, alerts, task state, front matter and link policy can stay.
A replacement still needs adapters for styled runs, local and remote
images, relative links, configurable fonts, code colours and caching.
Where copy behaviour is unverified, test it before deciding whether
the replacement needs additional work.

| Option | Keeps or adds | Losses, work and limits |
|---|---|---|
| [Our sanductor branch](https://github.com/MikeMcQuaid/textual/tree/sanductor) | Both readers, existing styles, table and inline HTML copy. Restores diff and git highlighting. Drops the maths engine, fonts and ConcurrencyExtras. | No typesetting in maths fences. We maintain a separate branch and pin its commits. Partial list selections can include a number and a cell fragment can copy as a one-cell table with a header. |
| Textual 0.5.0 | Upstream updates, same API, links, images, tables and selection. | Loses inline styles in rich selections. Pulls in maths on both platforms. |
| [Rich-copy branch alone][fork] | The same rich copy fix with a single revision pin. Smaller repository. | Same partial-selection quirks. Still brings in maths and lacks the Prism fix. The fork’s default branch lacks the copy fix too. |
| [y-a-v-a/textual][yava] | Includes [rich copying](https://github.com/y-a-v-a/textual/pull/7), lazy layout for long documents, task checkboxes and improved partial selections. | No releases and a second fork for maths. In a Mac probe it omitted the number even for a complete one-item list. Too much divergence for this fix. |
| Modern Swift MarkdownUI | SwiftUI themes, tables, tasks, images and a separate editor product. | Block views need proof of a single rich selection spanning blocks. Editor selection alone cannot establish this. Only collaborators can open PRs. |
| Original MarkdownUI | Mature GitHub themes and cmark parser. | [Maintenance mode](https://github.com/gonzalezreal/swift-markdown-ui) directs users to Textual. Adds NetworkImage. The same cross-block selection concern applies. |
| [LiYanan MarkdownView](https://github.com/LiYanan2004/MarkdownView/tree/3.1.0#text-selection) | Streaming and swift-markdown. The RichText-backed MarkdownText mode offers continuous selection on Mac and iPhone. | The ordinary SwiftUI layout is a separate path. Verify attachment-backed tables, partial rich copy, code highlighting and custom fonts. Adds RichText and Highlightr. |
| [SilverMarcs 1.4.0](https://github.com/SilverMarcs/SwiftMarkdownView/blob/1.4.0/Sources/SwiftMarkdownView/MarkdownTextView.swift#L327-L389) | TextKit, AppKit tables, asynchronous images, per-block copy and selection during streaming. | Tag only. iOS uses tab stops. Custom copy around overlays escapes plain intervening text. Mixed inline styles need a round-trip test. |
| [no-problem-dev 8.0.1](https://github.com/no-problem-dev/swift-markdown-view/blob/8.0.1/Sources/MarkdownAttributedKit/MarkdownAttributedBuilder.swift#L330-L389) | TextKit 2, cross-block selection, GitHub tables and tasks with a separate editor. | Copies rows as tabs, losing HTML cells. Its [Mermaid integration](https://github.com/no-problem-dev/swift-markdown-view/blob/8.0.1/Sources/SwiftMarkdownView/Mermaid/MermaidEnvironment.swift) defaults to a CDN. Keep untrusted fences inert. |
| [werk-42](https://github.com/werk-42/swift-markdown-engine) | Active AppKit editor with a SwiftUI bridge and rich pasteboard support. | Mac only. Re-parsing a selected source substring loses context when it starts inside bold text. A poor fit for a shared reader. |
| [Microsoft SwiftStreamingMarkdown](https://github.com/microsoft/SwiftStreamingMarkdown/blob/v0.7.0/Sources/MarkdownText/UI/DocumentView.swift#L36-L57) | Streaming transitions on both platforms and an image allowlist. | Broad selection uses a plain-text sheet. Its [manifest](https://github.com/microsoft/SwiftStreamingMarkdown/blob/v0.7.0/Package.swift) pins swift-markdown 0.7.3, older than our 0.9.0. |
| [Software Mansion Enriched Markdown](https://github.com/software-mansion/enriched-markdown/blob/v1.2.0/packages/enriched-markdown-ios/Sources/EnrichedMarkdown/Views/MarkdownTextView.swift#L253-L280) | Native iOS selection with selected HTML export. | UIKit only. Counts above cover the monorepo, with scope measured on its iOS Swift libraries only. No shared Mac view. |

### Maintaining the Textual fork

[MikeMcQuaid/textual](https://github.com/MikeMcQuaid/textual) has
three branches. Keep `main` aligned with upstream, leave
`preserve-rich-selections` for [#103][pr] and integrate patches on
`sanductor`. Review new upstream changes there. The branch keeps the
upstream tests and demo, makes maths optional and carries the fixes
below. This keeps 187 third-party Swift files out of Sanductor's
repository. SwiftPM still compiles the renderer.

Sanductor uses `branch: "sanductor", traits: []`. No release is
required. Publish the branch first, then refresh the exact revision
with `swift package update textual` or review the weekly update PR.
Keep old commits reachable so earlier Sanductor builds remain
reproducible. Test both apps before retiring the fork.

### Open Textual PRs on 28 December 2026

The [open PRs](https://github.com/gonzalezreal/textual/pulls) overlap.
We tested the following additions to #103 and the no-maths path of
#82. None fixes partial list numbering or table fragment boundaries.

| Decision | PRs and evidence |
|---|---|
| Take | [#102](https://github.com/gonzalezreal/textual/pull/102) covers [#80](https://github.com/gonzalezreal/textual/pull/80) and guards geometry, movement and copying. Querying a retained range against an empty layout crashed before the fix. |
| Take | [#92](https://github.com/gonzalezreal/textual/pull/92) balances the SwiftUI text tree. A block with 4,096 styled runs crashed even with interpolation. It now lays out at the same size as native text. |
| Take | [#86](https://github.com/gonzalezreal/textual/pull/86) fixes both an image persisting after replacement with plain text and a cancelled load overwriting a newer message. Both cases failed before the fix. |
| Revisit first | [#104](https://github.com/gonzalezreal/textual/pull/104) targets dropped selection updates when resizing. Reproduce lost highlights or dead links first. It adds a native view per region and overlaps [#67](https://github.com/gonzalezreal/textual/pull/67), [#71](https://github.com/gonzalezreal/textual/pull/71) and [#97](https://github.com/gonzalezreal/textual/pull/97). |
| Test on iPhone | [#70](https://github.com/gonzalezreal/textual/pull/70) clears selection on focus loss. [#88](https://github.com/gonzalezreal/textual/pull/88) restores system selection actions. Check selection while replying and weigh exposing Search Web or Share on private messages. [#79](https://github.com/gonzalezreal/textual/pull/79) and [#98](https://github.com/gonzalezreal/textual/pull/98) add more menu customisation. |
| Check with VoiceOver | [#91](https://github.com/gonzalezreal/textual/pull/91) allows attachment labels. Verify actual image and emoji announcements before changing the loaders. |
| Defer layout changes | [#84](https://github.com/gonzalezreal/textual/pull/84) and [#90](https://github.com/gonzalezreal/textual/pull/90) change first rendering and sizing. Verify lazy rows and parsing costs with our caches. [#95](https://github.com/gonzalezreal/textual/pull/95) relies on preference delivery for spacing. |
| No current consumer | [#78](https://github.com/gonzalezreal/textual/pull/78) adds post-processing, [#83](https://github.com/gonzalezreal/textual/pull/83) preserves caller attributes on code, [#96](https://github.com/gonzalezreal/textual/pull/96) changes soft breaks and [#81](https://github.com/gonzalezreal/textual/pull/81) adds reveal animation. |
| Different platforms | [#69](https://github.com/gonzalezreal/textual/pull/69) targets older OS versions and [#100](https://github.com/gonzalezreal/textual/pull/100) targets Catalyst. |

## Building a renderer

Apple frameworks ship with the OS. The SDK views have no separate
GitHub releases or PRs. Custom code has no existing denominator.
The library figures above cover the reusable components.

| Approach | What we reuse | Costs and limits |
|---|---|---|
| SwiftUI [Text](https://developer.apple.com/documentation/swiftui/text) and AttributedString | Native inline emphasis, links, accessibility and dynamic colours. | Inline styling alone cannot lay out our lists, code blocks and tables or provide a continuous multi-view selection. Suitable for short labels. |
| Foundation Markdown and [presentation intents](https://developer.apple.com/documentation/foundation/nspresentationintent) | Native block and inline semantics already used by Textual. | Supply layout, tables, attachments, syntax colours, hit testing and copy. A custom SwiftUI block tree repeats the cross-view selection problem. |
| [swift-markdown][parser] to TextKit | Reuse the parser, existing HTML cleanup, URL policy, highlighting and caches. Map runs and blocks to one selectable native document per region. | Own the mapping from selected UTF-16 ranges to HTML and plain text. AppKit and UIKit have different table and attachment support. Test width changes, accessibility and detached measurement. |
| HTML to attributed text | Reuse the existing [clipboard conversion](../Sources/TerminalUI/MarkdownClipboard.swift) and native text views. | Asynchronous conversion can alter spacing, fonts and table layout. Restrict resource loads. Useful for paste interchange, expensive to repeat in a scrolling timeline. |
| [WKWebView](https://developer.apple.com/documentation/webkit/wkwebview) or SwiftUI [WebView](https://developer.apple.com/documentation/webkit/webkit-for-swiftui) | WebKit displays HTML and CSS and offers browser selection, tables and copy. Convert Markdown to sanitised HTML first with swift-markdown. | No built-in Markdown renderer. Must control navigation, external resources and scripts, synchronise sizing and handle focus. One web view per comment would complicate scrolling and idle behaviour. |
| WebKit with Marked | Extensible HTML generation with GFM and frequent releases. | Adds a JavaScript parser and sanitisation while keeping the web view costs. We already have a Swift parser. |
| WebKit with markdown-it | Configurable HTML rules and plugins. Raw HTML is off by default. | Same JavaScript and browser costs. Need to adapt existing GitHub extensions and sanitise output. Publishes [tags](https://github.com/markdown-it/markdown-it/tags), including 15.2.2. |

[fork]: https://github.com/MikeMcQuaid/textual/commit/4dcc6f1504c901c45b7ef0c8c3c75876f8206a2a
[test]: ../Tests/TerminalUITests/MarkdownSelectionTests.swift
[pr]: https://github.com/gonzalezreal/textual/pull/103
[yava]: https://github.com/y-a-v-a/textual/tree/ed40ed40d9f4099e1963b24d26bd361c0173523b
[parser]: https://github.com/swiftlang/swift-markdown

## Release size and compilation

The Mac's largest cost is **tree-sitter** at 20.27 MB, 52% of the
updated stripped executable. The Swift grammar alone accounts for
7.96 MB. **SwiftSoup and SwiftTerm** dominate clean compilation.
On iPhone the **SSH stack** contributes the most linked code and
**SwiftTerm** has the longest compile. Resource bundles count separately.

| Mac group | Before, MB | Updated, MB | Before, compile s | Updated, compile s |
|---|---:|---:|---:|---:|
| Grammars, tree-sitter runtime and Swift wrapper | 16.301 | 20.275 | 12.55 | 13.73 |
| SwiftSoup | 2.690 | 2.690 | 41.33 | 42.48 |
| SwiftTerm | 2.605 | 2.615 | 37.27 | 38.54 |
| Textual including dependencies | 1.412 | 1.034 | 18.42 | 9.26 |
| swift-markdown with cmark and extensions | 0.789 | 0.790 | 10.00 | 12.43 |

| Updated iPhone group | MB | Compile s |
|---|---:|---:|
| SwiftNIO and NIOSSH including support targets | 3.045 | 33.36 |
| SwiftTerm | 2.438 | 39.01 |
| Textual | 1.014 | 8.94 |

| Build | Stripped executable | Clean | No change | One edit |
|---|---:|---:|---:|---:|
| Mac before | 35,441,304 B | 99.62 s | 0.92 s | 31.92 s |
| Mac updated | 39,085,768 B | 107.84 s | 0.95 s | 30.24 s |
| iPhone updated | 9,475,960 B | 49.44 s | 0.97 s | 6.65 s |

**No dependency recompiled on either edit.** The Mac edit changed
disclosure spacing in MarkdownText. Release rebuilt TerminalUI, four
dependent features and the app shell. The phone edit changed spacing
in MobileReader. Only MobileFeature compiled. Changing libraries to
improve this loop would target the wrong code. Use a focused Debug
build for iteration and keep whole-module optimisation for Release.
One warm Debug repeat of the baseline edit took 6.01 s (8.12 s
end to end) while other tests ran. For a full Debug build use
`XCODE_CONFIGURATION=Debug script/build`.

**Net Mac effect.** The executable grew 3,644,464 bytes, largely from
the new Swift grammar. Package resources fell from 7,565,682 to 204,217
bytes, saving **3,717,001 bytes** overall. Ad hoc signed test bundles
containing the executable, minimal Info.plist and package resources
passed `codesign --verify --deep --strict`. Compressed with `ditto`,
they went from 14.21 to 9.89 MB. This excludes app assets and tools.

**What did removing maths save?** Against the intermediate build with
the same grammar updates and [rich copy fork][fork], the no-maths
build cut the executable by 385,104 bytes on Mac and 380,392 on iPhone.
The maths bundles alone held 7,364,408 and 7,363,928 bytes respectively.
The updated iPhone build has 144,149 bytes of package resources.
Both builds include the Textual and Prism licences.
There is no signing-time font deletion or special archive step.

### Measurement method

One run per scenario on Apple M5 Max, macOS 27.3, Swift 6.4.4 with six
jobs. The baseline was the parent of this change. The updated timings
and sizes predate the three additional selection, layout and attachment
fixes and the move from a local copy to the fork. Each Mac build used
a fresh source snapshot and build directory. Package downloads and
system caches were warm. The iPhone target used fresh device outputs.
SwiftPM's build times above exclude parts of process startup and
package checkout. End-to-end command times for clean, unchanged and
edited builds were 108.05/5.36/33.62 s and 117.44/5.80/31.45 s on
Mac and 54.36/2.43/8.43 s on iPhone. One run cannot establish a
build speed improvement. Load and system caches can affect timings.

Use the normal sandbox SwiftPM flags with `-c release --jobs 6` and
`--target SanductorAppSources`. For iPhone use
`--target SanductoriOSAppSources --triple arm64-apple-ios26.0` and
the iPhoneOS SDK. Sum Swift driver execution and C compilation task
durations for each package target in Swift Build's `build.db`. These
are overlapping job durations, including contention. Removing a
package would not save the sum of its jobs in elapsed time.

SwiftTerm's Xcode plugin cannot run in the nested sandbox. We linked
the arm64 object files for each app target with `swiftc -O`, using
the platform SDK, deployment target 26.0, dead stripping, a linker
map and weak FoundationModels on Mac. We stripped each executable
and checked the resource folders separately. These are app-source
proxies. Timing excludes that manual link, signing and notarisation.
Use the shipping Xcode archive to verify final sizes.

## Other dependency decisions

- **Keep the generated parsers.** All 15 languages have tests for
  recognised captures. The [new Swift grammar][swift-grammar] costs
  4.20 MB more but highlights macros on incomplete lines and improves
  [raw string scanning][scanner]. Both 0.7.3 and 0.7.4 missed the macro
  fixture. PHP 0.26 saves about 210 kB. Only 2.5 kB of the separately
  compiled TSX object survives. A TypeScript fork would save little.
- **Use branches selectively.** Ruby's [heredoc fix][ruby] is on
  `master` and the exact commit is locked. Keep tags for working
  grammars. The 0.25.0 [Python][python] and [CSS][css] manifests can
  omit scanner sources when built from this package. Their default
  branches still have the problem. Keep working revisions until fixed.
  The Swift wrapper is back on a published tag. Its 0.25.x runtime
  constraint rules out independently upgrading to tree-sitter 0.27.
- **Remove unused dependencies at the source.** No extension or code
  path selected the regex grammar. Disabling SwiftTerm's non-Apple
  `PortableGraphics` trait removes swift-png and h from resolution.
  They were already absent from the Apple executables. Together with
  the two dependencies omitted by the Textual fork this takes the
  lockfile from 35 to 30 remote packages.
- **Keep SwiftTerm and SwiftSoup.** [SwiftTerm 1.99.6][term] fixes a
  URL lookup crash. Terminal emulation, PTY teardown and the iOS Metal
  renderer are substantial maintenance commitments. SwiftSoup's HTML
  parsing and original-source spans protect nested review disclosures
  and literal code. Replacing either with a partial implementation to
  save a clean compile risks regressions on untrusted input.
- **Keep NIO and NIOSSH.** Sanductor and its tests now import CryptoKit
  directly. NIOSSH still depends on Swift Crypto. Its Crypto target
  contributes only 1,426 linked bytes on the phone. Reimplementing
  transport or key handling offers little benefit.
- **Remove unused maths and locking dependencies.** The original
  [SwiftUIMath][math] integration loaded fenced maths even with inline
  maths disabled. Removing it saves resources in every configuration.
  The only [LockIsolated cache][cache] now uses a system Mutex.

[swift-grammar]: https://github.com/alex-pinkus/tree-sitter-swift/releases/tag/release-0.7.6
[scanner]: https://github.com/alex-pinkus/tree-sitter-swift/commit/2f2c00525804f39af8f06658f0259c0f4074d00d
[ruby]: https://github.com/tree-sitter/tree-sitter-ruby/commit/ad907a69da0c8a4f7a943a7fe012712208da6dee
[python]: https://github.com/tree-sitter/tree-sitter-python/pull/342
[css]: https://github.com/tree-sitter/tree-sitter-css/pull/99
[term]: https://github.com/migueldeicaza/SwiftTerm/releases/tag/v1.99.6
[math]: https://github.com/gonzalezreal/swiftui-math/tree/0.1.0
[cache]: https://github.com/MikeMcQuaid/textual/blob/4dcc6f1504c901c45b7ef0c8c3c75876f8206a2a/Sources/Textual/Internal/Font/AnyFontProvider%2BFont.swift#L33

## Package inventory

The last column shows linked symbol bytes for the updated build with
[these pins](../Package.resolved), plus the fraction retained
out of live and dead symbol bytes attributed to that target in the map.
It cannot tell us how much code executes. The table uses the Mac map
except for the phone's SSH dependencies, Atomics and DequeModule.
Textual's size is for the earlier local build. The cmark row covers
the core target. The TypeScript row excludes TSX. Absent means there
was no linked target in either app. Sizes use decimal units.

| Repository | Latest release | 2026 | Stars | Forks | Watchers | Linked target |
|---|---|---:|---:|---:|---:|---:|
| [swift-nio-ssh](https://github.com/apple/swift-nio-ssh/releases) | [0.15.5](https://github.com/apple/swift-nio-ssh/releases/tag/0.15.5) 16 Dec 2026 | 9 | 537 | 126 | 22 | 1,047 kB · 95.4% |
| [swift-nio](https://github.com/apple/swift-nio/releases) | [2.106.1](https://github.com/apple/swift-nio/releases/tag/2.106.1) 16 Dec 2026 | 26 | 8,575 | 858 | 184 | See NIO group |
| [swift-crypto](https://github.com/apple/swift-crypto/releases) | [5.4.0](https://github.com/apple/swift-crypto/releases/tag/5.4.0) 17 Dec 2026 | 16 | 1,755 | 259 | 41 | 1 kB · 99.7% |
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm/releases) | [v1.99.6](https://github.com/migueldeicaza/SwiftTerm/releases/tag/v1.99.6) 8 Dec 2026 | 23 | 1,813 | 592 | 18 | 2,615 kB · 94.4% |
| [swiftlang/swift-markdown](https://github.com/swiftlang/swift-markdown/releases) | [0.9.0](https://github.com/swiftlang/swift-markdown/releases/tag/0.9.0) 21 Sep 2026 | 2 | 3,474 | 328 | 115 | 619 kB · 92.7% |
| [gonzalezreal/textual](https://github.com/gonzalezreal/textual/releases) | [0.5.0](https://github.com/gonzalezreal/textual/releases/tag/0.5.0) 15 Jun 2026 | 6 | 942 | 170 | 14 | 1,034 kB · 92.1% |
| [SwiftSoup](https://github.com/scinfu/SwiftSoup/releases) | [2.15.1](https://github.com/scinfu/SwiftSoup/releases/tag/2.15.1) 20 Dec 2026 | 23 | 5,152 | 421 | 53 | 2,690 kB · 98.2% |
| [swift-tree-sitter](https://github.com/tree-sitter/swift-tree-sitter/releases) | [0.10.0](https://github.com/tree-sitter/swift-tree-sitter/releases/tag/0.10.0) 18 Mar 2026 | 1 | 426 | 54 | 7 | 128 kB · 90.9% |
| [tree-sitter-ruby](https://github.com/tree-sitter/tree-sitter-ruby/releases) | [v0.23.1](https://github.com/tree-sitter/tree-sitter-ruby/releases/tag/v0.23.1) 11 Nov 2024 | 0 | 229 | 84 | 14 | 2,104 kB · 100% |
| [tree-sitter-bash](https://github.com/tree-sitter/tree-sitter-bash/releases) | [v0.25.1](https://github.com/tree-sitter/tree-sitter-bash/releases/tag/v0.25.1) 2 Dec 2025 | 0 | 340 | 144 | 10 | 1,364 kB · 100% |
| [tree-sitter-python](https://github.com/tree-sitter/tree-sitter-python/releases) | [v0.25.0](https://github.com/tree-sitter/tree-sitter-python/releases/tag/v0.25.0) 11 Sep 2025 | 0 | 577 | 267 | 20 | 448 kB · 99.7% |
| [tree-sitter-json](https://github.com/tree-sitter/tree-sitter-json/releases) | [v0.24.8](https://github.com/tree-sitter/tree-sitter-json/releases/tag/v0.24.8) 11 Nov 2024 | 0 | 207 | 81 | 7 | 5 kB · 97.2% |
| [tree-sitter-typescript](https://github.com/tree-sitter/tree-sitter-typescript/releases) | [v0.23.2](https://github.com/tree-sitter/tree-sitter-typescript/releases/tag/v0.23.2) 11 Nov 2024 | 0 | 540 | 210 | 10 | 1,402 kB · 99.7% |
| [tree-sitter-c](https://github.com/tree-sitter/tree-sitter-c/releases) | [v0.24.2](https://github.com/tree-sitter/tree-sitter-c/releases/tag/v0.24.2) 22 Apr 2026 | 1 | 403 | 226 | 17 | 627 kB · 99.9% |
| [tree-sitter-cpp](https://github.com/tree-sitter/tree-sitter-cpp/releases) | [v0.23.4](https://github.com/tree-sitter/tree-sitter-cpp/releases/tag/v0.23.4) 11 Nov 2024 | 0 | 474 | 211 | 18 | 3,430 kB · 99.9% |
| [tree-sitter-go](https://github.com/tree-sitter/tree-sitter-go/releases) | [v0.25.0](https://github.com/tree-sitter/tree-sitter-go/releases/tag/v0.25.0) 29 Aug 2025 | 0 | 427 | 109 | 9 | 212 kB · 99.5% |
| [tree-sitter-rust](https://github.com/tree-sitter/tree-sitter-rust/releases) | [v0.24.2](https://github.com/tree-sitter/tree-sitter-rust/releases/tag/v0.24.2) 27 Mar 2026 | 2 | 545 | 170 | 15 | 1,104 kB · 99.8% |
| [tree-sitter-java](https://github.com/tree-sitter/tree-sitter-java/releases) | [v0.23.5](https://github.com/tree-sitter/tree-sitter-java/releases/tag/v0.23.5) 21 Dec 2024 | 0 | 279 | 152 | 11 | 407 kB · 99.7% |
| [tree-sitter-php](https://github.com/tree-sitter/tree-sitter-php/releases) | [v0.26.0](https://github.com/tree-sitter/tree-sitter-php/releases/tag/v0.26.0) 23 Dec 2026 | 5 | 237 | 86 | 13 | 833 kB · 51.5% |
| [tree-sitter-html](https://github.com/tree-sitter/tree-sitter-html/releases) | [v0.23.2](https://github.com/tree-sitter/tree-sitter-html/releases/tag/v0.23.2) 11 Nov 2024 | 0 | 218 | 115 | 8 | 18 kB · 99.5% |
| [tree-sitter-css](https://github.com/tree-sitter/tree-sitter-css/releases) | [v0.25.0](https://github.com/tree-sitter/tree-sitter-css/releases/tag/v0.25.0) 28 Sep 2025 | 0 | 143 | 71 | 5 | 117 kB · 99.8% |
| [tree-sitter-regex](https://github.com/tree-sitter/tree-sitter-regex/releases) | [v0.25.0](https://github.com/tree-sitter/tree-sitter-regex/releases/tag/v0.25.0) 13 Sep 2025 | 0 | 105 | 27 | 7 | Removed |
| [tree-sitter-embedded-template](https://github.com/tree-sitter/tree-sitter-embedded-template/releases) | [v0.25.0](https://github.com/tree-sitter/tree-sitter-embedded-template/releases/tag/v0.25.0) 29 Aug 2025 | 0 | 84 | 29 | 3 | 5 kB · 99.1% |
| [tree-sitter-swift](https://github.com/alex-pinkus/tree-sitter-swift/releases) | [release-0.7.6](https://github.com/alex-pinkus/tree-sitter-swift/releases/tag/release-0.7.6) 27 Dec 2026 | 4 | 225 | 134 | 2 | 7,955 kB · 100% |
| [h](https://github.com/rarestype/h/releases) | [1.0.1](https://github.com/rarestype/h/releases/tag/1.0.1) 20 Mar 2026 | 2 | 29 | 5 | 1 | Removed |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser/releases) | [1.7.2](https://github.com/apple/swift-argument-parser/releases/tag/1.7.2) 8 Jul 2026 | 5 | 3,826 | 450 | 148 | Absent |
| [swift-asn1](https://github.com/apple/swift-asn1/releases) | [1.8.1](https://github.com/apple/swift-asn1/releases/tag/1.8.1) 16 Dec 2026 | 10 | 185 | 85 | 102 | Absent |
| [swift-atomics](https://github.com/apple/swift-atomics/releases) | [1.3.1](https://github.com/apple/swift-atomics/releases/tag/1.3.1) 23 Jun 2026 | 1 | 1,207 | 67 | 120 | 67 kB · 90.2% |
| [swift-cmark](https://github.com/swiftlang/swift-cmark/releases) | [0.9.0](https://github.com/swiftlang/swift-cmark/releases/tag/0.9.0) 21 Sep 2026 | 2 | 336 | 155 | 21 | 152 kB · 81.3% |
| [swift-collections](https://github.com/apple/swift-collections/releases) | [1.7.8](https://github.com/apple/swift-collections/releases/tag/1.7.8) 17 Dec 2026 | 14 | 4,567 | 459 | 146 | 117 kB · 95.4% |
| [swift-concurrency-extras](https://github.com/pointfreeco/swift-concurrency-extras/releases) | [1.4.3](https://github.com/pointfreeco/swift-concurrency-extras/releases/tag/1.4.3) 14 Oct 2026 | 4 | 497 | 50 | 10 | Removed |
| [swift-png](https://github.com/tayloraswift/swift-png/releases) | [4.5.3](https://github.com/tayloraswift/swift-png/releases/tag/4.5.3) 13 Dec 2026 | 4 | 406 | 42 | 7 | Removed |
| [swift-system](https://github.com/apple/swift-system/releases) | [1.9.1](https://github.com/apple/swift-system/releases/tag/1.9.1) 10 Dec 2026 | 13 | 1,445 | 173 | 146 | Absent |
| [swiftui-math](https://github.com/gonzalezreal/swiftui-math/releases) | [0.1.0](https://github.com/gonzalezreal/swiftui-math/releases/tag/0.1.0) 11 Jan 2026 | 1 | 36 | 16 | 1 | Removed |
| [tree-sitter](https://github.com/tree-sitter/tree-sitter/releases) | [v0.27.3](https://github.com/tree-sitter/tree-sitter/releases/tag/v0.27.3) 14 Dec 2026 | 13 | 27,875 | 3,102 | 293 | 114 kB · 92.8% |

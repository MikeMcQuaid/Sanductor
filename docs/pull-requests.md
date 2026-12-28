# Will an outside contribution get merged?

**MarkdownView has the best evidence among the native cross-platform
renderers.** Nine of 14 outside submissions merged, all within 30 days.
Those nine came from nine authors. Textual merged six of 48, the most
recent on 15 June. Looking just at PRs opened since 1 July,
[MarkdownView](https://github.com/LiYanan2004/MarkdownView/pulls?q=is%3Apr+created%3A2026-07-01..2026-12-28)
merged four of nine outside submissions.
[Textual](https://github.com/gonzalezreal/textual/pulls?q=is%3Apr+created%3A2026-07-01..2026-12-28)
merged none of 21 and left 20 open.
At the snapshot, [#103](https://github.com/gonzalezreal/textual/pull/103)
had been open for 32 days and [#82](https://github.com/gonzalezreal/textual/pull/82)
for 148 days. A release, a fast internal merge or a high star count
says little about the prospects for an outside patch.

**Check permission to contribute first.** On 28 December 2026,
[Modern Swift MarkdownUI](https://github.com/modern-swift-dev/swift-markdown-ui/pulls)
and [tree-sitter core](https://github.com/tree-sitter/tree-sitter/pulls)
restricted new PRs to collaborators. Their historical merges cannot
predict access today. Each grammar repository has its own policy.

## How to read the tables

Across 59 repositories, 6,698 public PRs were opened from 1 January
to 28 December 2026. Of these, 3,331 appear to come from outside.
The cut-off was about 11:08 UTC on 28 December. Links open the PR
lists and the latest qualifying merge. The [renderer and dependency
review](dependencies.md) covers releases, stars, usage and features.

- **Outside** is an estimate from GitHub's public author associations
  and PR heads. Exclude owners, members, collaborators, identified bots,
  Copilot, missing accounts and anyone who opened a same-repository
  branch PR there this year. A maintainer working exclusively from a
  fork may still count. Someone granted access later may drop out.
- **Merged / sent** includes drafts and still-open submissions in the
  denominator. **Closed** means closed without merging. That includes
  withdrawals, duplicates and fixes taken another way. **Open** includes
  the number open at least 30 days in brackets.
- **Authors** counts distinct outside submitters. A small group can
  dominate a repository’s activity. For example, one author opened 70
  of the 104 outside PRs to syntect. The percentages weight each PR
  equally.
- **Within 30d** counts merges within 30 days of submission, considering
  only PRs old enough to have had the full 30 days. This is the more
  useful measure when deciding whether to wait for a fix.
- **Mean** and **median** measure elapsed time from creation to merge
  for merged outside PRs only. The last column includes all merged PRs,
  even bots and maintainers. **Latest** covers only PRs opened in 2026.
  No observations means unknown. These figures cannot predict the
  chance that a particular patch will be reviewed, merged or released.

## Markdown renderers and parsers

| Repository | Merged / sent | Authors | Closed | Open (30d+) | Within 30d | Mean | Median | Latest | All authors, mean |
|---|---:|---:|---:|---:|---:|---:|---:|---|---:|
| [gonzalezreal/textual](https://github.com/gonzalezreal/textual/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 6/48 (12.5%) | 41 | 18 | 24 (23) | 3/47 | 59.0 d | 45.2 d | [15 Jun](https://github.com/gonzalezreal/textual/pull/48) | 27.6 d |
| [MikeMcQuaid/textual](https://github.com/MikeMcQuaid/textual/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | n/a |
| [y-a-v-a/textual](https://github.com/y-a-v-a/textual/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | 8.9 h |
| [modern-swift-dev/swift-markdown-ui](https://github.com/modern-swift-dev/swift-markdown-ui/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | 46 min |
| [gonzalezreal/swift-markdown-ui](https://github.com/gonzalezreal/swift-markdown-ui/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/11 (0.0%) | 11 | 4 | 7 (6) | 0/10 | n/a | n/a | n/a | n/a |
| [LiYanan2004/MarkdownView](https://github.com/LiYanan2004/MarkdownView/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 9/14 (64.3%) | 10 | 2 | 3 (3) | 9/14 | 3.2 d | 1.8 d | [8 Nov](https://github.com/LiYanan2004/MarkdownView/pull/170) | 2.0 d |
| [werk-42/swift-markdown-engine](https://github.com/werk-42/swift-markdown-engine/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 29/104 (27.9%) | 34 | 45 | 30 (20) | 22/92 | 14.4 d | 3.1 d | [15 Nov](https://github.com/werk-42/swift-markdown-engine/pull/209) | 4.7 d |
| [SilverMarcs/SwiftMarkdownView](https://github.com/SilverMarcs/SwiftMarkdownView/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | n/a |
| [no-problem-dev/swift-markdown-view](https://github.com/no-problem-dev/swift-markdown-view/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | 7.3 d |
| [swiftlang/swift-markdown](https://github.com/swiftlang/swift-markdown/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 8/31 (25.8%) | 23 | 6 | 17 (13) | 8/27 | 2.5 d | 1.0 d | [2 Nov](https://github.com/swiftlang/swift-markdown/pull/298) | 9.2 d |
| [microsoft/SwiftStreamingMarkdown](https://github.com/microsoft/SwiftStreamingMarkdown/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 7/31 (22.6%) | 16 | 6 | 18 (17) | 7/30 | 3.0 d | 2.4 d | [22 Aug](https://github.com/microsoft/SwiftStreamingMarkdown/pull/170) | 12.8 h |
| [markedjs/marked](https://github.com/markedjs/marked/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 331/466 (71.0%) | 262 | 83 | 52 (0) | 172/232 | 7.2 d | 5.7 d | [28 Dec](https://github.com/markedjs/marked/pull/4586) | 5.3 d |
| [software-mansion/enriched-markdown](https://github.com/software-mansion/enriched-markdown/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 116/213 (54.5%) | 97 | 52 | 45 (22) | 102/182 | 7.1 d | 2.9 d | [23 Dec](https://github.com/software-mansion/enriched-markdown/pull/1364) | 3.5 d |
| [markdown-it/markdown-it](https://github.com/markdown-it/markdown-it/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 8/58 (13.8%) | 37 | 48 | 2 (2) | 8/48 | 6.4 d | 4.1 d | [11 Sep](https://github.com/markdown-it/markdown-it/pull/1209) | 5.8 d |

Neither of the two Textual forks has a measurable outside PR history
in this sample. We can merge fixes on our fork's `sanductor` branch.
A custom renderer would have the same advantage, while parser fixes
might still depend on swift-markdown. The OS views ship with the SDK.
There is no comparable public merge time for SwiftUI, TextKit or the
specific integration of WKWebView in macOS and iOS.

## Highlighting alternatives

See the [features and benchmarks](highlighting.md).

| Repository | Merged / sent | Authors | Closed | Open (30d+) | Within 30d | Mean | Median | Latest | All authors, mean |
|---|---:|---:|---:|---:|---:|---:|---:|---|---:|
| [CodeEditApp/CodeEditLanguages](https://github.com/CodeEditApp/CodeEditLanguages/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/1 (0.0%) | 1 | 0 | 1 (0) | n/a | n/a | n/a | n/a | n/a |
| [PhraseHQ/HighlightKit](https://github.com/PhraseHQ/HighlightKit/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | n/a |
| [PrismJS/prism](https://github.com/PrismJS/prism/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 42/117 (35.9%) | 73 | 14 | 61 (15) | 15/52 | 30.9 d | 8.8 d | [28 Dec](https://github.com/PrismJS/prism/pull/4239) | 11.3 d |
| [appstefan/HighlightSwift](https://github.com/appstefan/HighlightSwift/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | 5 min |
| [highlightjs/highlight.js](https://github.com/highlightjs/highlight.js/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 158/295 (53.6%) | 144 | 67 | 70 (6) | 50/155 | 26.4 d | 2.4 d | [23 Dec](https://github.com/highlightjs/highlight.js/pull/4776) | 21.7 d |
| [microsoft/vscode-textmate](https://github.com/microsoft/vscode-textmate/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 4/13 (30.8%) | 12 | 1 | 8 (3) | 3/8 | 21.0 d | 11.2 d | [24 Aug](https://github.com/microsoft/vscode-textmate/pull/296) | 7.0 d |
| [rorkai/rork-highlighter](https://github.com/rorkai/rork-highlighter/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | 18.2 h |
| [shikijs/shiki](https://github.com/shikijs/shiki/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 65/99 (65.7%) | 70 | 22 | 12 (0) | 34/63 | 26.2 d | 10.4 d | [22 Dec](https://github.com/shikijs/shiki/pull/1400) | 19.2 d |
| [smittytone/HighlighterSwift](https://github.com/smittytone/HighlighterSwift/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 1/2 (50.0%) | 2 | 0 | 1 (1) | 1/2 | 23.0 d | 23.0 d | [16 Nov](https://github.com/smittytone/HighlighterSwift/pull/10) | 23.0 d |
| [swiftlang/sourcekit-lsp](https://github.com/swiftlang/sourcekit-lsp/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 69/159 (43.4%) | 68 | 54 | 36 (26) | 57/139 | 7.6 d | 2.3 d | [15 Dec](https://github.com/swiftlang/sourcekit-lsp/pull/2914) | 8.7 d |
| [swiftlang/swift-syntax](https://github.com/swiftlang/swift-syntax/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 72/162 (44.4%) | 87 | 29 | 61 (49) | 63/145 | 11.4 d | 5.1 d | [14 Dec](https://github.com/swiftlang/swift-syntax/pull/3544) | 10.6 d |
| [trishume/syntect](https://github.com/trishume/syntect/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 41/104 (39.4%) | 21 | 57 | 6 (3) | 26/90 | 14.5 d | 1.3 d | [4 Dec](https://github.com/trishume/syntect/pull/735) | 14.9 d |

## Tree-sitter and individual grammars

The Swift grammar merged 48 of 59 outside submissions. Ruby merged
one of 27 and Python and CSS merged none. A branch pin helps when a
fix has landed but has no release. It cannot fix a missing merge.

| Repository | Merged / sent | Authors | Closed | Open (30d+) | Within 30d | Mean | Median | Latest | All authors, mean |
|---|---:|---:|---:|---:|---:|---:|---:|---|---:|
| [alex-pinkus/tree-sitter-swift](https://github.com/alex-pinkus/tree-sitter-swift/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 48/59 (81.4%) | 32 | 10 | 1 (0) | 35/43 | 1.8 d | 11.2 h | [28 Dec](https://github.com/alex-pinkus/tree-sitter-swift/pull/746) | 1.4 d |
| [tree-sitter/swift-tree-sitter](https://github.com/tree-sitter/swift-tree-sitter/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 5/7 (71.4%) | 4 | 0 | 2 (2) | 4/6 | 9.7 d | 6.0 d | [18 Dec](https://github.com/tree-sitter/swift-tree-sitter/pull/56) | 9.7 d |
| [tree-sitter/tree-sitter](https://github.com/tree-sitter/tree-sitter/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 54/141 (38.3%) | 108 | 87 | 0 (0) | 44/141 | 20.4 d | 3.1 d | [4 Sep](https://github.com/tree-sitter/tree-sitter/pull/5917) | 3.2 d |
| [tree-sitter/tree-sitter-bash](https://github.com/tree-sitter/tree-sitter-bash/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/31 (0.0%) | 25 | 10 | 21 (21) | 0/26 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-c](https://github.com/tree-sitter/tree-sitter-c/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 1/23 (4.3%) | 18 | 5 | 17 (14) | 1/20 | 1.3 d | 1.3 d | [21 Apr](https://github.com/tree-sitter/tree-sitter-c/pull/307) | 8.5 h |
| [tree-sitter/tree-sitter-cpp](https://github.com/tree-sitter/tree-sitter-cpp/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 9/34 (26.5%) | 21 | 7 | 18 (11) | 1/18 | 68.8 d | 55.1 d | [23 Dec](https://github.com/tree-sitter/tree-sitter-cpp/pull/392) | 68.8 d |
| [tree-sitter/tree-sitter-css](https://github.com/tree-sitter/tree-sitter-css/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/10 (0.0%) | 10 | 1 | 9 (8) | 0/9 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-embedded-template](https://github.com/tree-sitter/tree-sitter-embedded-template/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/2 (0.0%) | 2 | 0 | 2 (2) | 0/2 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-go](https://github.com/tree-sitter/tree-sitter-go/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/10 (0.0%) | 8 | 2 | 8 (4) | 0/6 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-html](https://github.com/tree-sitter/tree-sitter-html/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/6 (0.0%) | 6 | 1 | 5 (5) | 0/6 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-java](https://github.com/tree-sitter/tree-sitter-java/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/7 (0.0%) | 7 | 2 | 5 (4) | 0/6 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-json](https://github.com/tree-sitter/tree-sitter-json/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 1/5 (20.0%) | 5 | 1 | 3 (3) | 1/5 | 3 min | 3 min | [17 Aug](https://github.com/tree-sitter/tree-sitter-json/pull/64) | 3 min |
| [tree-sitter/tree-sitter-php](https://github.com/tree-sitter/tree-sitter-php/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 8/9 (88.9%) | 8 | 0 | 1 (0) | 5/5 | 9.2 d | 9.6 d | [23 Dec](https://github.com/tree-sitter/tree-sitter-php/pull/314) | 7.6 d |
| [tree-sitter/tree-sitter-python](https://github.com/tree-sitter/tree-sitter-python/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/24 (0.0%) | 23 | 13 | 11 (7) | 0/19 | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-regex](https://github.com/tree-sitter/tree-sitter-regex/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | n/a |
| [tree-sitter/tree-sitter-ruby](https://github.com/tree-sitter/tree-sitter-ruby/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 1/27 (3.7%) | 13 | 11 | 15 (14) | 1/25 | 27.3 d | 27.3 d | [10 Mar](https://github.com/tree-sitter/tree-sitter-ruby/pull/287) | 27.3 d |
| [tree-sitter/tree-sitter-rust](https://github.com/tree-sitter/tree-sitter-rust/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/18 (0.0%) | 15 | 3 | 15 (11) | 0/14 | n/a | n/a | n/a | 20 min |
| [tree-sitter/tree-sitter-typescript](https://github.com/tree-sitter/tree-sitter-typescript/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/20 (0.0%) | 15 | 3 | 17 (16) | 0/18 | n/a | n/a | n/a | n/a |

## Other dependencies

Includes transitive and removed packages from the original audit.
A package with no outside PRs has no measurable acceptance rate.

| Repository | Merged / sent | Authors | Closed | Open (30d+) | Within 30d | Mean | Median | Latest | All authors, mean |
|---|---:|---:|---:|---:|---:|---:|---:|---|---:|
| [apple/swift-argument-parser](https://github.com/apple/swift-argument-parser/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 17/70 (24.3%) | 55 | 10 | 43 (33) | 12/60 | 19.0 d | 8.9 d | [13 Nov](https://github.com/apple/swift-argument-parser/pull/1001) | 10.1 d |
| [apple/swift-asn1](https://github.com/apple/swift-asn1/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 15/24 (62.5%) | 15 | 2 | 7 (7) | 13/23 | 7.2 d | 12.5 h | [23 Dec](https://github.com/apple/swift-asn1/pull/138) | 6.2 d |
| [apple/swift-atomics](https://github.com/apple/swift-atomics/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 1/8 (12.5%) | 4 | 0 | 7 (7) | 1/8 | 4.8 d | 4.8 d | [9 Nov](https://github.com/apple/swift-atomics/pull/137) | 2.4 d |
| [apple/swift-collections](https://github.com/apple/swift-collections/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 122/150 (81.3%) | 51 | 7 | 21 (5) | 101/115 | 6.3 d | 3.3 d | [17 Dec](https://github.com/apple/swift-collections/pull/918) | 4.0 d |
| [apple/swift-crypto](https://github.com/apple/swift-crypto/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 13/25 (52.0%) | 17 | 7 | 5 (4) | 11/22 | 5.5 d | 3.3 d | [17 Dec](https://github.com/apple/swift-crypto/pull/510) | 2.5 d |
| [apple/swift-nio](https://github.com/apple/swift-nio/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 97/177 (54.8%) | 91 | 30 | 50 (35) | 73/148 | 19.1 d | 4.2 d | [25 Dec](https://github.com/apple/swift-nio/pull/3862) | 11.9 d |
| [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 17/42 (40.5%) | 28 | 6 | 19 (12) | 13/31 | 10.1 d | 5.9 d | [25 Dec](https://github.com/apple/swift-nio-ssh/pull/272) | 7.9 d |
| [apple/swift-system](https://github.com/apple/swift-system/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 47/68 (69.1%) | 27 | 6 | 15 (11) | 37/58 | 12.1 d | 3.0 d | [18 Dec](https://github.com/apple/swift-system/pull/434) | 6.3 d |
| [gonzalezreal/swiftui-math](https://github.com/gonzalezreal/swiftui-math/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0/3 (0.0%) | 3 | 2 | 1 (1) | 0/3 | n/a | n/a | n/a | 2.9 d |
| [migueldeicaza/SwiftTerm](https://github.com/migueldeicaza/SwiftTerm/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 207/335 (61.8%) | 144 | 76 | 52 (23) | 187/292 | 5.5 d | 1.3 d | [24 Dec](https://github.com/migueldeicaza/SwiftTerm/pull/840) | 4.5 d |
| [pointfreeco/swift-concurrency-extras](https://github.com/pointfreeco/swift-concurrency-extras/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 5/9 (55.6%) | 7 | 3 | 1 (1) | 4/9 | 27.5 d | 1.3 d | [14 Oct](https://github.com/pointfreeco/swift-concurrency-extras/pull/78) | 11.6 d |
| [rarestype/h](https://github.com/rarestype/h/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 0 sent | 0 | 0 | 0 (0) | n/a | n/a | n/a | n/a | 19 min |
| [scinfu/SwiftSoup](https://github.com/scinfu/SwiftSoup/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 30/42 (71.4%) | 25 | 7 | 5 (0) | 14/22 | 2.4 d | 13.1 h | [25 Dec](https://github.com/scinfu/SwiftSoup/pull/529) | 1.3 d |
| [swiftlang/swift-cmark](https://github.com/swiftlang/swift-cmark/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 3/15 (20.0%) | 10 | 3 | 9 (5) | 3/11 | 3.7 d | 3.0 d | [12 Oct](https://github.com/swiftlang/swift-cmark/pull/101) | 44.2 d |
| [tayloraswift/swift-png](https://github.com/tayloraswift/swift-png/pulls?q=is%3Apr+created%3A2026-01-01..2026-12-28) | 2/2 (100.0%) | 1 | 0 | 0 (0) | 1/1 | 7.1 h | 7.1 h | [13 Dec](https://github.com/tayloraswift/swift-png/pull/101) | 2.4 h |

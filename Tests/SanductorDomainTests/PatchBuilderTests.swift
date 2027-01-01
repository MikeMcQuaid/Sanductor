import SanductorDomain
import Testing

struct PatchBuilderTests {
    // MARK: Internal

    @Test
    func `selected changes keep their kind and unselected additions become context`() throws {
        let selection: Set<DiffSelection> = [DiffSelection(hunkIndex: 0, lineIndex: 1)]
        let patch = try #require(try PatchBuilder.reversePatch(file: Self.file, selection: selection))
        let expected = """
        diff --git a/f.txt b/f.txt
        --- a/f.txt
        +++ b/f.txt
        @@ -1,4 +1,3 @@
         one
        -two
         THREE
         four

        """
        #expect(patch == expected)
    }

    @Test
    func `empty selections build no patch`() throws {
        #expect(try PatchBuilder.reversePatch(file: Self.file, selection: []) == nil)
    }

    @Test
    func `forward patches keep unselected deletions and count only selected offsets`() throws {
        let diff = """
        diff --git a/f b/f
        --- a/f
        +++ b/f
        @@ -1,2 +1,3 @@
        -one
        +ONE
        +EXTRA
         two
        @@ -10,2 +11,2 @@
         ten
        -eleven
        +ELEVEN
        \\ No newline at end of file
        """
        let parsed = try #require(DiffParser.parse(diff).first)
        let patch = try #require(try PatchBuilder.forwardPatch(file: parsed, selection: [
            DiffSelection(hunkIndex: 0, lineIndex: 1),
            DiffSelection(hunkIndex: 1, lineIndex: 1),
            DiffSelection(hunkIndex: 1, lineIndex: 2),
        ]))
        #expect(patch.contains("@@ -1,2 +1,3 @@\n one\n+ONE\n two\n"))
        #expect(patch.hasSuffix("@@ -10,2 +11,2 @@\n ten\n-eleven\n+ELEVEN\n\\ No newline at end of file\n"))
    }

    // MARK: Private

    private static let file: DiffFile = .init(
        path: "f.txt",
        hunks: [
            DiffHunk(oldStart: 1, newStart: 1, lines: [
                DiffLine(kind: .context, content: "one"),
                DiffLine(kind: .deletion, content: "two"),
                DiffLine(kind: .addition, content: "THREE"),
                DiffLine(kind: .context, content: "four"),
            ]),
        ],
    )
}

public extension BuiltInPrompt {
    /// Sent to the on-device model with the opening task.
    static let branchName: Self = .init(
        title: "Branch name",
        usage: "Suggests a branch name from the opening prompt.",
        model: .onDevice,
        defaultText: """
        Summarise the user's coding task into a short git branch name: two to four \
        lowercase words joined by underscores, letters and digits only, no prefix. \
        Answer with the branch name alone.
        """,
    )

    /// Sent to the on-device model with the selected diff.
    static let commitMessage: Self = .init(
        title: "Commit message",
        usage: "Drafts a commit message from the selected changes.",
        model: .onDevice,
        defaultText: """
        Summarise this git diff as a commit message: a sentence-case imperative \
        subject under fifty characters, then a blank line, then one short \
        paragraph on why. No conventional-commit prefix, no quotes, no code \
        fences. Answer with the message alone.
        """,
    )

    /// Drafts a title and body from the branch and its commit messages.
    static let pullRequestDescription: Self = .init(
        title: "Pull request title and body",
        usage: "Drafts a pull request title and body from the branch and its commits.",
        model: .onDevice,
        defaultText: """
        Draft a pull request description from the git branch name and commits \
        given: every subject is listed first, then each commit's full message \
        while space allows. Synthesise from all of it rather than copying: never repeat \
        commit lines verbatim and never write one dash per commit. Answer with \
        the title on the first line: one imperative, sentence case summary of \
        the whole branch, under 51 characters, no trailing full stop. Leave \
        the second line empty, then summarise what changed and why across the \
        whole branch as a dash list, grouping related work, with every line \
        under 73 characters. Answer with the title and body alone.
        """,
    )

    /// Completes the repository’s PR template from the branch’s commits.
    static let filledTemplate: Self = .init(
        title: "Fill pull request template",
        usage: "Fills in the repository’s pull request template from the branch’s commits.",
        model: .onDevice,
        defaultText: """
        Fill in the pull request template given after the commit messages. \
        Keep the template's structure, headings and checkboxes, replacing \
        placeholders and answering its sections from the commits; tick a \
        checkbox only when the commits clearly justify it. Answer with the \
        completed template alone.
        """,
    )
}

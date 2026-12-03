public extension BuiltInPrompt {
    /// Starts an issue worktree and puts the closing reference in its commit.
    static let issue: Self = .init(
        title: "Issue",
        usage: "Starts a worktree from a GitHub issue.",
        model: .launch,
        defaultText: """
        Work on issue #{{number}}: {{title}}

        {{body}}

        Additional context from the user:
        {{context}}

        Commit your work, with "Fixes #{{number}}" in the commit message. Do not push.
        """,
    )

    /// Continues work on the branch checked out for this pull request.
    static let pullRequest: Self = .init(
        title: "Pull request",
        usage: "Starts work on the checked-out branch of an existing pull request.",
        model: .launch,
        defaultText: """
        Continue pull request #{{number}}: {{title}}

        {{body}}

        Additional context from the user:
        {{context}}

        Continue on the same branch checked out here. Commit your work. Do not push.
        """,
    )

    /// Starts a session from a discussion and its canonical URL.
    static let discussion: Self = .init(
        title: "Discussion",
        usage: "Starts a session from a GitHub discussion.",
        model: .launch,
        defaultText: """
        Work on discussion: {{title}}
        {{url}}

        {{body}}

        Additional context from the user:
        {{context}}

        Commit your work, referencing the discussion URL. Do not push.
        """,
    )

    /// Supplies private advisory details and instructions for writing public commit and PR text.
    static let advisory: Self = .init(
        title: "Security advisory",
        usage: "Starts work on an unpublished security advisory.",
        model: .launch,
        defaultText: """
        Fix security advisory {{advisory}}: {{title}}

        {{body}}

        Additional context from the user:
        {{context}}

        Commit your work. The advisory is unpublished and the branch, its commits and the pull \
        request they open are public, so write the commit message as an ordinary improvement \
        would be written: what changed, in plain terms, and never why. Nothing in the commit \
        message, the pull request title or the pull request body may mention the advisory, its \
        identifier, security, a vulnerability, an exploit or a fix. Do not push.
        """,
    )
}

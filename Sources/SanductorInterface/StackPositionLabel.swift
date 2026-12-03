import SanductorDomain
import SwiftUI

/// A branch's position in its stack, shared by the Mac and iPhone.
public struct StackPositionLabel: View {
    // MARK: Lifecycle

    public init(_ standing: StackStanding) {
        self.standing = standing
    }

    // MARK: Public

    public var body: some View {
        HStack(spacing: Self.spacing) {
            Octicon("octicon-stack", colour: .secondary)
            Text(String(standing.position) + "/" + String(standing.height))
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stack position " + String(standing.position) + " of " + String(standing.height))
    }

    // MARK: Private

    private static let spacing: CGFloat = 2

    private let standing: StackStanding
}

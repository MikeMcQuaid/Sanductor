import SwiftUI

/// Sidebar selections supply their own tint, including inactive Mac selections.
struct StatusIconStyle: ShapeStyle {
    // MARK: Internal

    let colour: Color

    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        if environment.backgroundProminence == .increased {
            return AnyShapeStyle(.tint)
        }
        if environment.colorScheme == .dark, colour == .blue || colour == .accentColor {
            return AnyShapeStyle(colour.mix(with: .primary, by: Self.darkModeLightening, in: .device))
        }
        return AnyShapeStyle(colour)
    }

    // MARK: Private

    private static let darkModeLightening = 0.22
}

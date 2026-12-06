import SwiftUI

// MARK: - BusyButton

/// A button for actions that must not run twice: a tap disables it
/// and swaps the label to its present-tense form instantly, staying
/// that way until the async action finishes. Every button whose
/// action is slow or dangerous to double-press should be one.
public struct BusyButton: View {
    // MARK: Lifecycle

    /// Creates the button; `busy` is the label shown while the
    /// action runs, such as Fixing for Fix. `keepsTitle` holds the
    /// label still and only dims, for surfaces whose status line
    /// already narrates the work. With `systemImage` or `image` the
    /// icon leads and an empty title is fine, but VoiceOver then
    /// needs `accessibilityLabel`. `prominent` marks a surface's one
    /// primary action.
    @preconcurrency
    public init(
        _ title: String,
        busy: String,
        systemImage: String? = nil,
        image: String? = nil,
        accessibilityLabel: String? = nil,
        prominent: Bool = false,
        disabled: Bool = false,
        borderless: Bool = false,
        action: @escaping @MainActor (EventModifiers) async -> Void,
        keepsTitle: Bool = false,
    ) {
        self.title = title
        isBorderless = borderless
        richTitle = nil
        busyTitle = keepsTitle ? title : busy
        self.systemImage = systemImage
        assetImage = image
        spokenLabel = accessibilityLabel
        isProminent = prominent
        isDisabled = disabled
        self.action = action
    }

    /// Actions that do not use click modifiers share the same busy state.
    @preconcurrency
    public init(
        _ title: String,
        busy: String,
        systemImage: String? = nil,
        image: String? = nil,
        accessibilityLabel: String? = nil,
        prominent: Bool = false,
        disabled: Bool = false,
        keepsTitle: Bool = false,
        borderless: Bool = false,
        action: @escaping @MainActor () async -> Void,
    ) {
        self.init(
            title,
            busy: busy,
            systemImage: systemImage,
            image: image,
            accessibilityLabel: accessibilityLabel,
            prominent: prominent,
            disabled: disabled,
            action: { _ in await action() },
            keepsTitle: keepsTitle,
        )
        isBorderless = borderless
    }

    /// The same button over a label that is not plain text: a run
    /// with a symbol in it, such as a count behind the app's copy
    /// glyph. `accessibilityLabel` is what VoiceOver reads for it,
    /// since a `Text` cannot be read back as a string.
    @preconcurrency
    public init(
        label: Text,
        accessibilityLabel: String,
        busy: String,
        prominent: Bool = false,
        disabled: Bool = false,
        action: @escaping @MainActor (EventModifiers) async -> Void,
    ) {
        title = accessibilityLabel
        richTitle = label
        busyTitle = busy
        systemImage = nil
        assetImage = nil
        spokenLabel = accessibilityLabel
        isProminent = prominent
        isDisabled = disabled
        self.action = action
    }

    // MARK: Public

    public var body: some View {
        if isProminent {
            core.buttonStyle(.glassProminent)
        } else if isBorderless {
            core.buttonStyle(.borderless)
        } else {
            core.buttonStyle(.glass)
        }
    }

    // MARK: Internal

    var modifiers: @MainActor () -> EventModifiers = {
        #if os(macOS)
            let flags = NSEvent.modifierFlags
            return [
                (NSEvent.ModifierFlags.capsLock, EventModifiers.capsLock), (.shift, .shift), (.control, .control),
                (.option, .option), (.command, .command), (.numericPad, .numericPad),
            ].reduce(into: EventModifiers()) { result, pair in
                if flags.contains(pair.0) {
                    result.insert(pair.1)
                }
            }
        #else
            return []
        #endif
    }

    // MARK: Private

    private static let iconSpacing: CGFloat = 3

    /// The icon's and the spinner's shared frame, so swapping one
    /// for the other moves nothing.
    private static let iconSlot: CGFloat = 14

    @State private var isBusy = false

    private let title: String

    /// The label as drawn when it is more than its title.
    private let richTitle: Text?
    private let busyTitle: String
    private let systemImage: String?
    private let assetImage: String?
    private let spokenLabel: String?
    private let isProminent: Bool
    private var isBorderless = false
    private let isDisabled: Bool
    private let action: @MainActor (EventModifiers) async -> Void

    /// What VoiceOver reads: the visible label when there is one,
    /// the explicit spoken label for icon-only buttons.
    private var spokenTitle: String {
        let visible = isBusy ? busyTitle : title
        return visible.isEmpty ? spokenLabel ?? "" : visible
    }

    private var core: some View {
        Button {
            guard isBusy == false else {
                return
            }

            isBusy = true
            let clickModifiers = modifiers()
            // Explicitly main-actor: the continuation after the
            // await must not write view state from elsewhere.
            Task { @MainActor in
                await action(clickModifiers)
                isBusy = false
            }
        } label: {
            // Reserve both labels' space so a press never resizes the row.
            ZStack {
                stateLabel(text: title, spinning: false, rich: richTitle)
                    .opacity(isBusy ? 0 : 1)
                stateLabel(text: busyTitle, spinning: true)
                    .opacity(isBusy ? 1 : 0)
            }
            .animation(Motion.quick, value: isBusy)
        }
        .accessibilityLabel(spokenTitle)
        .disabled(isDisabled || isBusy)
    }

    /// One state's content: the icon or the progress spinner in the
    /// same fixed slot, then the state's text.
    private func stateLabel(text: String, spinning: Bool, rich: Text? = nil) -> some View {
        HStack(spacing: Self.iconSpacing) {
            if spinning {
                Color.clear
                    .frame(width: Self.iconSlot, height: Self.iconSlot)
                    .overlay {
                        if isBusy {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .accessibilityHidden(true)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .frame(width: Self.iconSlot, height: Self.iconSlot)
                    .accessibilityLabel(spokenTitle)
            } else if let assetImage {
                Image(assetImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.iconSlot, height: Self.iconSlot)
                    .accessibilityHidden(true)
            }
            if let rich {
                rich
            } else if text.isEmpty == false {
                Text(text)
            }
        }
    }
}

/// Where Sanductor sends a prompt or how its recipient is chosen.
public enum PromptModelSource: Hashable, Sendable {
    case launch
    case scheduled(AgentKind, String)
    case reviewer
    case onDevice
    case codeRabbit
    case session
    case clipboard
    case sessionOrClipboard
}

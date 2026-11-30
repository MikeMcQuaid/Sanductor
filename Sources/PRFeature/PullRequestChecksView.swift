import SanductorDomain
import SwiftUI
import TerminalUI

// MARK: - PullRequestChecksView

/// All checks on the current head, with individual job logs on demand.
struct PullRequestChecksView: View {
    // MARK: Internal

    let model: PullRequestsModel
    let summary: PullRequestSummary
    let filter: PullRequestCheckFilter

    var body: some View {
        if let checks = summary.checkDetails {
            if let id = selectedID, let selected = checks.first(where: { $0.id == id }) {
                CheckLogView(model: model, summary: summary, check: selected) {
                    selectedID = nil
                }
                .id(selected.id)
            } else {
                list(checks)
            }
        } else {
            LaunchProgressView(spinner: "Loading CI checks…")
        }
    }

    // MARK: Private

    private static let spacing: CGFloat = 8

    private static let dotInset: CGFloat = 3
    private static let rowPadding: CGFloat = 4

    @State private var selectedID: String?

    @AppStorage(UtilityTabTarget.key)
    private var utilityTab = ""

    private func list(_ checks: [PullRequestCheck]) -> some View {
        let filtered = filter == .init() ? checks : checks.filter(filter.includes)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(filtered) { check in
                    row(check)
                    Divider()
                }
                if filtered.isEmpty {
                    Text(checks.isEmpty ? "No CI checks." : "No matching checks.")
                        .interfaceFont(.callout)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
        }
    }

    private func row(_ check: PullRequestCheck) -> some View {
        HStack(spacing: Self.spacing) {
            Button { selectedID = check.id } label: { label(check).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .hoverHelp("View the log for " + check.displayName)
            if check.canRerun {
                RerunChecksButton(model: model, summary: summary, check: check)
            }
            BusyButton(
                "",
                busy: "",
                systemImage: "doc.on.doc",
                accessibilityLabel: "Copy log for " + check.displayName,
                disabled: check.canReadLog == false || model.isRerunningChecks,
            ) {
                let clipboard = ClipboardCopy(clearing: true)
                if await model.copyCheckLog(check, for: summary, to: clipboard) == false, clipboard.isCurrent {
                    utilityTab = UtilityTabTarget.errors
                }
            }
            .controlSize(.small)
            .hoverHelp("Copy the log for " + check.displayName)
            Button { selectedID = check.id } label: {
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .hoverHelp("View the log for " + check.displayName)
        }
        .padding(.horizontal, Self.spacing)
        .padding(.vertical, Self.rowPadding)
    }

    private func label(_ check: PullRequestCheck) -> some View {
        HStack(spacing: Self.spacing) {
            HStack(alignment: .top, spacing: Self.spacing) {
                Octicon(ChecksStyle.checksOcticonName, colour: ChecksStyle.colour(for: check.conclusion))
                    .padding(.top, Self.dotInset)
                VStack(alignment: .leading, spacing: Self.dotInset) {
                    Text(check.displayName)
                        .interfaceFont(.callout, weight: .semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    CheckStatusView(check: check)
                }
            }
            Spacer(minLength: 0)
            Text("(" + check.requirement.rawValue + ")")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }
}

// MARK: - CheckStatusView

struct CheckStatusView: View {
    let check: PullRequestCheck

    var body: some View {
        Group {
            if let duration = check.duration {
                Text(check.statusDescription + " in " + Duration.seconds(duration).formatted(
                    .units(allowed: [.hours, .minutes, .seconds], width: .narrow),
                ))
            } else if check.status == "IN_PROGRESS", let start = check.startedAt {
                Text("Running for \(Text(start, style: .timer))")
            } else if check.isComplete || check.status == "IN_PROGRESS" || check.status == "PENDING" {
                Text(check.statusDescription + " · Duration unavailable")
            } else {
                Text(check.statusDescription)
            }
        }
        .interfaceFont(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

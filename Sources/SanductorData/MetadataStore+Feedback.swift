public extension MetadataStore {
    /// Turning the default back on must start from a newly observed head for every PR.
    func clearDefaultDescriptionPins() {
        update { metadata in
            for (key, state) in metadata.pullRequestAutomation
                where state.descriptionPinOverridden == false && state.pinnedDescription != nil
            {
                metadata.pullRequestAutomation[key]?.pinnedDescription = nil
            }
        }
    }

    /// Active loops retain their claims; interrupted local collections can retry after launch.
    func resumeFeedbackLoops() {
        update { metadata in
            for key in metadata.pullRequestAutomation.keys {
                metadata.pullRequestAutomation[key]?.preparingThreadIDs = nil
                guard metadata.pullRequestAutomation[key]?.isAutomatic == true,
                      metadata.pullRequestAutomation[key]?.collection?.isPending == true
                else {
                    continue
                }

                metadata.pullRequestAutomation[key]?.collection = nil
                metadata.pullRequestAutomation[key]?.pending = "Resuming local feedback collection"
            }
        }
    }
}

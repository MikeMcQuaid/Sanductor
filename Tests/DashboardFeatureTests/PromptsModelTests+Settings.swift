import AppKit
@testable import DashboardFeature
import SanductorDomain
import SwiftUI
import TerminalUI
import Testing

extension PromptsModelTests {
    @Test
    func `only supported fields use the code font and edits keep their literal text`() {
        var draft = "🌍 {{url}} then {{unknown}}\n{{url}}"
        let editor = PromptTextStyle().editing(Binding(get: { draft }, set: { draft = $0 }), template: .discussion)
        let styled = editor.wrappedValue
        let tokens = styled.runs.filter { $0.font != nil }.map { String(styled[$0.range].characters) }
        #expect(tokens == ["{{url}}", "{{url}}"])
        #expect(String(styled.characters) == draft)
        editor.wrappedValue += AttributedString(" {{title}}")
        #expect(draft == "🌍 {{url}} then {{unknown}}\n{{url}} {{title}}")
    }

    @Test
    func `previews omit blank lines and keep every line with text`() {
        let twoLines = "First line\n{{url}}"
        #expect(previewHeight("\nFirst line\r\n \t\r\n{{url}}\n") == previewHeight(twoLines))
        #expect(previewHeight(twoLines + "\nLast line") > previewHeight(twoLines))
    }

    @Test
    func `only custom previews are capped when prompt text wraps`() throws {
        let longest = try #require(BuiltInPrompt.Group.allCases.flatMap(\.prompts).max { left, right in
            left.defaultText.count(where: \.isNewline) < right.defaultText.count(where: \.isNewline)
        })
        let text = longest.defaultText
        #expect(previewHeight(text, template: longest) > previewHeight(text))
        let customised = text + "\nMore instructions."
        #expect(previewHeight(customised, template: longest) == previewHeight(customised + text, template: longest))
    }

    @Test
    func `built-in agent badges show both providers regardless of preferences`() async throws {
        let suite = "prompt-badges-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("claude", forKey: "agentKind")
        defaults.set("codex", forKey: "reviewAgent")
        for source in [PromptModelSource.launch, .reviewer, .session, .clipboard, .sessionOrClipboard] {
            let help = await tooltips(in: PromptModelLabel(source: source).defaultAppStorage(defaults))
            for agent in AgentKind.allCases {
                #expect(help.contains { $0.contains(agent.displayName) })
            }
        }
        for (source, provider) in [(PromptModelSource.onDevice, "Apple"), (.codeRabbit, "CodeRabbit")] {
            let help = await tooltips(in: PromptModelLabel(source: source))
            #expect(help.contains { $0.contains(provider) })
            #expect(help.allSatisfy { $0.contains("Claude") == false && $0.contains("Codex") == false })
        }
    }

    @Test
    func `scheduled model warnings follow catalogue changes without editing the prompt`() async {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        var saved = prompt()
        saved.agent = .codexCLI
        saved.model = "gpt-6.3-astra"
        saved.effort = "high"
        saved.lastError = saved.agent.unsupportedModelMessage
        fixture.model.store.update { $0.savedPrompts = [saved] }
        let model = makeModel(fixture)
        let host = NSHostingView(rootView: PromptsView(model: model, dashboard: fixture.model))
        let window = SessionNavigationTests.Fixture.window(hosting: host)
        defer { window.close() }
        #expect(await tooltips(in: host).contains(saved.agent.unsupportedModelMessage))
        fixture.model.modelCatalogues[saved.agent] = AgentModelCatalogue(
            models: [saved.model], efforts: [saved.model: ["high"]],
        )
        #expect(await tooltips(in: host).contains(saved.agent.unsupportedModelMessage) == false)
        fixture.model.modelCatalogues[saved.agent] = AgentModelCatalogue(
            models: [saved.model], efforts: [saved.model: ["low"]],
        )
        #expect(await tooltips(in: host).contains(saved.agent.unsupportedModelMessage))
        fixture.model.modelCatalogues[saved.agent] = nil
        #expect(await tooltips(in: host).contains(saved.agent.unsupportedModelMessage) == false)
        #expect(model.prompts == [saved])
    }

    @Test
    func `removing a schedule removes its model badge from the prompt library`() async {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        let model = makeModel(fixture)
        var saved = prompt()
        saved.agent = .codexCLI
        saved.model = "gpt-6.2-astra"
        #expect(model.save(saved))
        let library = PromptsView(model: model, dashboard: fixture.model)
        let scheduled = await tooltips(in: library)
        #expect(scheduled.contains { $0.contains("Codex") && $0.contains("Astra 6.2") })
        saved.schedule = nil
        #expect(model.save(saved))
        let plain = await tooltips(in: library)
        #expect(plain.contains { $0.contains("Codex") || $0.contains("Claude") } == false)
        let editor = await tooltips(in: PromptEditorSheet(
            prompt: saved, model: model, repositories: [fixture.repository], choices: fixture.model.launchChoices,
        ))
        #expect(editor.contains { $0.contains("Codex") || $0.contains("Claude") } == false)
    }

    @Test
    func `switching prompt libraries keeps a compact inset under the toolbar`() async throws {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        let host = NSHostingView(rootView: PromptsView(model: makeModel(fixture), dashboard: fixture.model))
        let window = SessionNavigationTests.Fixture.window(hosting: host)
        defer { window.close() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        func segmentedControl(in view: NSView) -> NSSegmentedControl? {
            view as? NSSegmentedControl ?? view.subviews.lazy.compactMap { segmentedControl(in: $0) }.first
        }
        let selector = try #require(segmentedControl(in: host))
        for library in 0 ..< selector.segmentCount {
            selector.selectedSegment = library
            selector.sendAction(selector.action, to: selector.target)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let frame = selector.convert(selector.bounds, to: host)
            let inset = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
            #expect((8 ... 16).contains(inset))
        }
    }

    private func tooltips(in content: some View) async -> [String] {
        let host = NSHostingView(rootView: content)
        let window = SessionNavigationTests.Fixture.window(hosting: host)
        defer { window.close() }
        return await tooltips(in: host)
    }

    private func tooltips(in host: NSView) async -> [String] {
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        func collect(_ view: NSView) -> [String] {
            [view.toolTip].compactMap(\.self) + view.subviews.flatMap(collect)
        }
        return collect(host)
    }

    private func previewHeight(_ text: String, template: BuiltInPrompt? = nil) -> CGFloat {
        let width: CGFloat = 320
        return NSHostingView(rootView: PromptLibraryPreview(
            usage: "Starts a session.", text: text, model: .onDevice, template: template,
        ) { Text("Preview") }.frame(width: width))
            .fittingSize
            .height
    }
}

import Foundation
import Testing
@testable import Atlas

@Suite("Dot request policy")
struct DotRequestPlanTests {
    private let chat = DotRequest(prompt: "Hello", name: "Dot", provider: .groq)
    private let pair = [AssistantMessage(role: .user, content: "Question"),
                        AssistantMessage(role: .assistant, content: "Answer")]

    private func plan(_ input: DotRequest, setting: ReasoningEffort = .high) -> DotRequestPlan {
        DotRequestPlan(input, question: input.options.question(input.prompt), setting: setting)
    }

    @Test func directChatUsesPromptBytesAndMode() {
        var input = chat
        input.prompt = String(repeating: "é", count: 400)
        #expect(plan(input, setting: .low).effort == .medium)
        #expect(plan(input, setting: .low).promptLimit(extendedLocal: false) == 4_902)
        input.prompt += "x"
        #expect(plan(input, setting: .low).effort == .high)
        #expect(plan(input, setting: .low).promptLimit(extendedLocal: true) == 3_878)
        input.prompt = "Analyse these trade-offs"
        #expect(plan(input, setting: .medium).effort == .high)
        input.responseMode = .fast
        #expect(plan(input).route == .chat)
        #expect(plan(input).fastConversation)
        #expect(plan(input).promptLimit(extendedLocal: false) == 5_000)
    }

    @Test func voiceHonorsProviderAndOverridesDeep() {
        var input = chat
        input.voice = true
        input.responseMode = .deep
        #expect(plan(input).route == .voice)
        #expect(plan(input).effort == .low)
        #expect(plan(input).fastConversation)
        #expect(plan(input).history(from: pair).count == 2)
        input.provider = .apple
        #expect(!plan(input).fastConversation)
        #expect(plan(input).effort == .low)
        #expect(plan(input).promptLimit(extendedLocal: true) == 6_000)
        #expect(plan(input).promptLimit(extendedLocal: false) == 1_700)
    }

    @Test func onlyDirectChatCanUseTheLastCompletePlainPair() {
        let direct = plan(chat)
        #expect(direct.history(from: pair + pair).count == 2)
        #expect(direct.history(from: Array(pair.reversed())).isEmpty)
        var incomplete = pair
        incomplete[1].isStreaming = true
        #expect(direct.history(from: incomplete).isEmpty)
        var page = pair
        page[0].contextTitle = "Private excerpt"
        #expect(direct.history(from: page).isEmpty)
        var protected = pair
        protected[1].content = "password: synthetic"
        #expect(direct.history(from: protected).isEmpty)
    }

    @Test func standaloneRoutesStayIsolatedEvenWithVoiceAndFastFlags() {
        var input = chat
        input.voice = true
        input.responseMode = .fast
        func check(_ expected: DotRequestPlan.Route) {
            let result = plan(input)
            #expect(result.route == expected)
            #expect(!result.fastConversation)
            #expect(result.history(from: pair).isEmpty)
            #expect(!DotRequestPlan.allowsContext(options: input.options, scheduled: input.scheduled,
                                                  attached: input.attachment != nil, hasSkill: input.skill != nil))
        }
        input.options = .init(tool: .calculator)
        check(.calculator)
        input.options.swarm = true
        check(.invalid)
        input.options.tool = .none
        check(.research)
        input.options = .init(tool: .web)
        check(.research)
        #expect(plan(input).effort == .high)
        input.scheduled = true
        check(.research)
        #expect(plan(input).effort == .low)
        input.options = .init()
        check(.scheduled)
        input.attachment = .init(title: "Page", url: "https://example.org", text: "Excerpt")
        check(.invalid)
        input.scheduled = false
        check(.page)
        input.skill = .init(name: "summarize", description: "Summary", instructions: "Summarize.")
        check(.invalid)
        input.attachment = nil
        check(.skill)
        input.options = .init(tool: .wikipedia)
        check(.invalid)
    }
}

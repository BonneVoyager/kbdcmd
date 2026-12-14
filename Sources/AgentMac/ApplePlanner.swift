import Foundation
import AgentKit
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct ApplePlanner: ModelProvider, StepPlanner {
  private let instructions: String

  public init(instructions: String) {
    self.instructions = instructions
  }

  public static var unavailableReason: String? {
    #if canImport(FoundationModels)
    if #available(macOS 26, *) {
      let model = SystemLanguageModel.default
      switch model.availability {
      case .available:
        return model.supportsLocale(Locale(identifier: "en_US")) ? nil : "English is unavailable on this Mac."
      case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence is disabled in System Settings."
      case .unavailable(.modelNotReady): return "Apple Intelligence is still preparing its on-device model."
      case .unavailable: return "Apple Intelligence is unavailable on this Mac."
      }
    }
    #endif
    return "The Apple planner requires macOS 26 and a build with Foundation Models."
  }

  public func suggest(for request: String, scope: IntentScope) async throws -> Route {
    let input = "Request: \(request)\nWhich action best describes the end result?"
    let name = try await choose(from: scope.routes.map(\.rawValue), input: input)
    guard let route = Route(rawValue: name), scope.routes.contains(route) else { throw Self.invalidProposal }
    return route
  }

  public func nextStep(for context: DecisionContext) async throws -> UIAction {
    let choices = context.options.map(\.rawValue) + [UIAction.stop.rawValue]
    let input = """
      Goal: \(context.goal.rawValue)
      Target: \(context.app)
      Completed steps: \(context.history.map(\.rawValue).joined(separator: ", "))
      Current observations: \(context.facts.map(\.rawValue).joined(separator: ", "))
      Permitted next steps: \(choices.joined(separator: ", "))
      Which one step makes progress towards the goal?
      """
    let name = try await choose(from: choices, input: input)
    guard let step = UIAction(rawValue: name) else { throw Self.invalidProposal }
    return step
  }

  private static var invalidProposal: AgentError {
    AgentError(.modelUnavailable, "The on-device model did not return a supported action.")
  }

  private func choose(from names: [String], input: String) async throws -> String {
    try Task.checkCancellation()
    if let reason = Self.unavailableReason { throw AgentError(.modelUnavailable, reason) }
    #if canImport(FoundationModels)
    if #available(macOS 26, *) {
      do {
        let options = DynamicGenerationSchema(name: "Action", anyOf: names)
        let proposal = DynamicGenerationSchema(name: "Proposal", properties: [
          .init(name: "action", schema: options)
        ])
        let schema = try GenerationSchema(root: proposal, dependencies: [])
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        #if compiler(>=6.4)
        let generation = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 48)
        #else
        let generation = GenerationOptions(sampling: .greedy, maximumResponseTokens: 48)
        #endif
        let response = try await session.respond(to: Prompt(input), schema: schema, options: generation)
        return try response.content.value(String.self, forProperty: "action")
      } catch {
        try Task.checkCancellation()
        // Framework diagnostics can contain the user's request.
        throw AgentError(.modelUnavailable, "Apple Intelligence could not choose an action. Try an exact command with --planner rules.")
      }
    }
    #endif
    throw Self.invalidProposal
  }
}

import Foundation
import AgentKit
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct ApplePlanner: TaskPlanner, StepPlanner {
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

  public func chooseControl(for context: ControlContext) async throws -> String {
    let decision = context.decision
    let options = context.references.map { "\($0.id) \($0.action.rawValue) \($0.role?.rawValue ?? "observation")" }
    let input = """
      Completed goals: \(context.completed.map(\.rawValue).joined(separator: ", "))
      Goal: \(decision.goal.rawValue) in \(decision.app)
      Constraint: \(context.constraint)
      Steps taken this goal: \(decision.history.map(\.rawValue).joined(separator: ", "))
      Observed: \(decision.facts.map(\.rawValue).joined(separator: ", "))
      Current references:
      \(options.joined(separator: "\n"))
      Which one reference advances this goal?
      """
    return try await choose(from: context.references.map(\.id) + ["stop"], input: input)
  }

  public func proposeGoals(for request: String, choices: [String]) async throws -> [String] {
    let input = """
      Request: \(request)
      Available goals: \(choices.joined(separator: ", "))
      What sequence satisfies the whole request?
      """
    return try await generate(from: choices + ["clarify", "unsupported"], input: input, sequence: true)
  }

  private static var invalidProposal: AgentError {
    AgentError(.modelUnavailable, "The on-device model did not return a supported action.")
  }

  private func choose(from names: [String], input: String) async throws -> String {
    let values = try await generate(from: names, input: input, sequence: false)
    guard let name = values.first else { throw Self.invalidProposal }
    return name
  }

  private func generate(from names: [String], input: String, sequence: Bool) async throws -> [String] {
    try Task.checkCancellation()
    if let reason = Self.unavailableReason { throw AgentError(.modelUnavailable, reason) }
    #if canImport(FoundationModels)
    if #available(macOS 26, *) {
      do {
        let options = DynamicGenerationSchema(name: "Action", anyOf: names)
        let key = sequence ? "goals" : "action"
        let output = sequence
          ? DynamicGenerationSchema(arrayOf: options, minimumElements: 1, maximumElements: Planner.maximumGoals)
          : options
        let proposal = DynamicGenerationSchema(name: "Proposal", properties: [
          .init(name: key, schema: output)
        ])
        let schema = try GenerationSchema(root: proposal, dependencies: [])
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        #if compiler(>=6.4)
        let generation = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: sequence ? 128 : 48)
        #else
        let generation = GenerationOptions(sampling: .greedy, maximumResponseTokens: sequence ? 128 : 48)
        #endif
        let response = try await session.respond(to: Prompt(input), schema: schema, options: generation)
        if sequence { return try response.content.value([String].self, forProperty: key) }
        return [try response.content.value(String.self, forProperty: key)]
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

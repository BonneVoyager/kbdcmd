import Foundation

/// A proposal describes the requested result before observing any window.
/// It grants no permissions and cannot supply an app identity or an AX handle.
public protocol GoalPlanner: ModelProvider {
  func proposeGoal(for request: String) async throws -> GoalProposal
}

public struct GoalProposal: Sendable {
  public enum Effect: String, CaseIterable, Sendable {
    case search, enable, disable, choose, fill, read, clarify, unsupported
  }

  public let effect: Effect
  public let target: String
  public let value: String

  public init(_ effect: Effect, target: String = "", value: String = "") {
    self.effect = effect
    self.target = target
    self.value = value
  }
}

extension BoundIntent {
  private static var unclear: AgentError {
    AgentError(.ambiguousTarget, "Specify one desired change and its target. Quote any exact text.")
  }

  /// A search term comes from a literal slot or a contiguous phrase in the
  /// original request. Preserve its spelling and refuse partial substitutions.
  private func query(_ value: String, in request: String) throws -> String {
    let subject = request.replacingOccurrences(of: #"(?i)\s+(?:in|on|using) <app>[.?!]?$"#,
                                               with: "", options: .regularExpression)
    if let literal = values.first {
      guard subject.matches(#".+ <value1>[.?!]?"#) else { throw Self.unclear }
      return literal
    }
    let topic = subject.fields(#".*\b(?:about|containing|mentioning|matching|related to)\s+([^<>]+?)[.?!]?"#)?.first
      ?? subject.fields(#".*?\b(?:for|find|search(?: for)?|look up)\s+([^<>]+?)[.?!]?"#)?.first
    guard let topic, !value.isEmpty else { throw Self.unclear }
    if topic.caseInsensitiveCompare(value) == .orderedSame { return topic }
    guard topic.lowercased().hasPrefix("the "),
          topic.dropFirst(4).lowercased() == value.lowercased() else { throw Self.unclear }
    return String(topic.dropFirst(4))
  }

  func interpretGoal(with model: any GoalPlanner, submitSearch: Bool, windowOnly: Bool = false,
                     onSuggestion: (Route) -> Void) async throws -> Plan? {
    let request = Planner.withoutSubmitQualifier(text)
    // A rationale can contain a negation without negating the request.
    // Do not discard an additional instruction in the rationale.
    let purpose = request.replacingOccurrences(
      of: #"(?i) so (?:I|we) (?:don['’]t|do not) have to [\p{L} ]+[.?!]?$"#, with: "", options: .regularExpression)
    let remainder = String(request.dropFirst(purpose.count))
    let rationale = remainder.replacingOccurrences(of: #"(?i)^ so (?:I|we) (?:don['’]t|do not) have to "#,
                                                   with: "", options: .regularExpression)
    guard request.utf8.count <= 512, values.count <= 1, !app.isBrave, app != .safari,
          purpose.allowsUnboundInference, rationale.allowsUnboundInference,
          !purpose.matches(#".*(?:n['’]t\b|\b(?:avoid|stop|no|should|do I|can I|could I|would I|why|how|whether|when|(?:did|have|has|had|was|were) (?:I|you|we|they|he|she|it))\b).*"#),
          !request.matches(#".*\b(?:and|then|also|but|after|before|while|otherwise)\b.*"#),
          !request.contains(";"), !NativeGoal.isSensitive(request) else { return nil }
    // Never inherit a target when the next clause appears to name a
    // different app that is not in the installed app catalog.
    if inheritedApp, purpose.matches(#"In <app>, .*\b(?:in|using|from|within) (?!its |the |a |an ).+"#) {
      throw Self.unclear
    }
    // Implicit spoken searches have already been bound to literal words.
    // A guessed topic must never be submitted to whichever app is in front.
    let search = !windowOnly && request.matches(#".*\b(?:find|search|look up|look for|show|locate)\b.*"#)
      && request.matches(#".*\b(?:find|look up|about|containing|mentioning|matching|related to|for)\b.*"#)
      && !request.matches(#".*\b(?:menu|field|button|switch|control|checkbox|(?:find|search) (?:bar|box))\b.*"#)
    let change = purpose.matches(#".*\b(?:enable|disable|turn|make|switch|ensure|keep|set|want|need|use|change|select|choose|prefer|pick)\b.*"#)
      && !purpose.matches(#".*\b(?:explain|how|whether|describe|what|which|why|where|check if|can I)\b.*"#)
    let fill = values.count == 1 && purpose.matches(#".*\b(?:fill|set|put|place|insert|write|populate)\b.*"#)
    let read = values.isEmpty && purpose.mentions("field")
      && purpose.matches(#".*\b(?:read|show|tell|what|what['’]s)\b.*"#)
    guard search || change || fill || read else { return nil }

    let proposal = try await model.proposeGoal(for: purpose)
    try Task.checkCancellation()
    let goal: NativeGoal
    switch proposal.effect {
    case .search:
      guard search, !submitSearch || request == text else { throw Self.unclear }
      goal = .search(try query(proposal.value, in: request), mode: request == text ? .run : .fillOnly)
    case .read:
      guard read, !search, !change, !submitSearch, request == text, purpose.mentions(proposal.target) else { throw Self.unclear }
      goal = .adaptive(DesiredControl(app: app, request: purpose, hint: proposal.target, operation: .read))
    case .fill:
      guard fill, !search, !submitSearch, request == text, let literal = values.first,
            purpose.mentions(proposal.target), !purpose.mentions("search") else { throw Self.unclear }
      goal = .adaptive(DesiredControl(app: app, request: purpose, hint: proposal.target, operation: .fill(literal)))
    case .enable, .disable, .choose:
      guard change, !search, !submitSearch, request == text else { throw Self.unclear }
      goal = .adaptive(try preference(proposal, in: purpose))
    case .clarify: throw Self.unclear
    case .unsupported: throw AgentError(.unsupported, "That outcome is not supported.")
    }
    let command = Command.native(app, goal)
    try command.validate()
    onSuggestion(command.route)
    return Plan(command: command, isInferred: true)
  }

  private func preference(_ proposal: GoalProposal, in purpose: String) throws -> DesiredControl {
    let state = purpose.replacingOccurrences(of: "on <app>", with: "", options: .caseInsensitive)
    let positive = state.matches(#".*\b(?:enable|enabled|on|checked)\b.*"#)
    let negative = purpose.matches(#".*\b(?:off|disable|disabled|uncheck|unchecked)\b.*"#)
    // “Use a compact layout” names both a setting and a value, even if the
    // model classifies that as enabling a feature. Preserve both constraints.
    if !positive, !negative, proposal.effect != .disable,
       let selection = selection(proposal, in: purpose) {
      return DesiredControl(app: app, request: purpose, hint: selection.name, operation: .choose(selection.option))
    }
    let behavior = purpose.matches(#".*\b(?:make|want|need|prefer|use)\b.*"#)
    guard proposal.effect != .choose, values.isEmpty,
          proposal.effect == .enable ? !negative && (positive || behavior) : !positive && negative else {
      throw Self.unclear
    }
    return DesiredControl(app: app, request: purpose, hint: proposal.target, operation: .toggle(proposal.effect == .enable))
  }

  /// Keep the user's label and option separate. The model may repeat the
  /// label in the option, or paraphrase the name of the picker.
  private func selection(_ proposal: GoalProposal, in purpose: String) -> (name: String, option: String)? {
    let name = proposal.target
    if let literal = values.first {
      return purpose.mentions(name) ? (name, literal) : nil
    }
    guard !proposal.value.isEmpty, purpose.mentions(proposal.value),
          let range = purpose.range(of: proposal.value, options: .caseInsensitive) else { return nil }
    let option = String(purpose[range])
    guard !DesiredControl.words(option).isEmpty else { return nil }
    if purpose.mentions(name) {
      if proposal.effect == .choose, let suffix = option.range(of: " " + name, options: [.anchored, .backwards, .caseInsensitive]) {
        return (name, String(option[..<suffix.lowerBound]))
      }
      guard DesiredControl.words(option).isDisjoint(with: DesiredControl.words(name)) else { return nil }
      return (name, option)
    }
    guard proposal.effect == .choose,
          let noun = String(purpose[range.upperBound...]).fields(
            #" ([\p{L}\d-]+(?: [\p{L}\d-]+){0,3}?)(?: (?:in|on|using) <app>)?[.?!]?"#)?.first else { return nil }
    return (noun, option)
  }
}

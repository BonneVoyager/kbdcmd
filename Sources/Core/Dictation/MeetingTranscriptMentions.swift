import Foundation

extension MeetingTranscriptArchive {
  /// Listing titles only needs entry metadata. Date intervals are half-open
  /// to avoid including midnight at the beginning of the next day.
  package func recent(limit: Int, during period: DateInterval?) throws -> [Entry] {
    guard (1...5).contains(limit) else { return [] }
    let entries = try entries()
    try Task.checkCancellation()
    return Array(entries.lazy.filter { entry in
      guard let period else { return true }
      return entry.startedAt >= period.start && entry.startedAt < period.end
    }.prefix(limit))
  }

  /// Use the same timestamped, replacement-aware text as Transcripts. Never
  /// infer a time or speaker for an older entry that didn't store one.
  package struct Mention: Sendable {
    package let title: String
    package let startedAt: Date
    package let line: String
  }

  package func mentions(of phrase: String, during period: DateInterval?) throws -> (matches: [Mention], partial: Bool) {
    guard phrase.count >= Self.minimumTextQueryLength else { return ([], false) }
    var results: [Mention] = []
    var remaining = 32 * 1024 * 1024
    var partial = false
    for entry in try entries() {
      try Task.checkCancellation()
      if let period, entry.startedAt < period.start || entry.startedAt >= period.end { continue }
      guard entry.byteCount <= remaining else { return (results, true) }
      remaining -= entry.byteCount
      guard let data = try? textData(for: entry) else { partial = true; continue }
      let text = String(decoding: data, as: UTF8.self)
      guard text.localizedStandardContains(phrase) else { continue }
      for line in text.split(whereSeparator: \.isNewline) {
        try Task.checkCancellation()
        guard let match = line.localizedStandardRange(of: phrase) else { continue }
        guard results.count < 5 else { return (results, true) }
        let excerpt: String
        if line.count <= 200 {
          excerpt = String(line)
        } else {
          // Keep the timestamp and the words around the actual match even
          // when a speaker has a long turn. Never include a neighbouring turn.
          let before = line[..<match.lowerBound]
          let start = before.count > 70 ? before.prefix(32) + "…" + before.suffix(36) : before
          let tail = line[match.lowerBound...]
          excerpt = String(start) + tail.prefix(130) + (tail.count > 130 ? "…" : "")
        }
        results.append(Mention(title: String(entry.displayTitle.prefix(64)), startedAt: entry.startedAt, line: excerpt))
      }
    }
    return (results, partial)
  }
}

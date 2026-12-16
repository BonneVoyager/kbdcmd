import Foundation

/// These requests have no app, UI state, inference or external data source.
/// Never pass a mathematical expression to an interpreter.
public enum LocalAnswer: Equatable, Sendable {
  case calculation(String)
  case clock(ClockQuestion, String)

  var preview: String {
    switch self {
    case .clock(_, let text): "Use this Mac’s clock to answer “\(text)”."
    case .calculation(let equation): "Local calculation\n\(equation)"
    }
  }

  package func result(at instant: Date = Date(), in zone: TimeZone = .current) throws -> String {
    switch self {
    case .clock(let question, _): try question.answer(at: instant, local: zone)
    case .calculation(let equation): equation
    }
  }

  static func parse(_ speech: String) throws -> Self? {
    let text = speech.trimmingCharacters(in: .whitespaces).lowercased()
      .replacingOccurrences(of: #"[.?!]+$"#, with: "", options: .regularExpression)
    if let question = try ClockQuestion.parse(text) { return .clock(question, text) }
    if let equation = try Calculation.parse(text) { return .calculation(equation) }
    return nil
  }
}

/// Recognizers alternate between words and digits. Allow a complete number,
/// never a numeric prefix of an otherwise unrecognised phrase.
enum SpokenNumber {
  private static let small = ["zero"] + VoiceGuide.smallNumbers +
    ["thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
  private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

  static func value(_ input: String) -> Double? {
    let text = input.trimmingCharacters(in: .whitespaces)
    if text.contains(" point ") {
      let sides = text.components(separatedBy: " point ")
      let left = sides[0]
      guard sides.count == 2, !left.contains("."), let whole = value(left) else { return nil }
      var fraction = ""
      for digit in sides[1].split(separator: " ") {
        guard let n = small.firstIndex(of: String(digit)), n < 10, fraction.count < 6 else { return nil }
        fraction += String(n)
      }
      guard !fraction.isEmpty, let part = Double("0." + fraction) else { return nil }
      let negative = whole.sign == .minus || left.hasPrefix("minus ") || left.hasPrefix("negative ")
      return negative ? whole - part : whole + part
    }
    if text.matches(#"-?(?:[0-9]{1,9}|[0-9]{1,3}(?:,[0-9]{3}){1,2})(?:\.[0-9]{1,6})?"#) {
      return Double(text.replacingOccurrences(of: ",", with: ""))
    }
    let negative = text.hasPrefix("minus ") || text.hasPrefix("negative ")
    let number = negative ? String(text.drop(while: { !$0.isWhitespace }).dropFirst()) : text
    guard !number.hasPrefix("-"), !number.hasSuffix("-"), !number.contains("--") else { return nil }
    var words = number.replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init)[...]
    if negative, let digits = Int(number), (0...999_999_999).contains(digits) { return -Double(digits) }
    var total = 0
    if words.starts(with: ["a", "hundred"]) { words[words.startIndex] = "one" }
    if words.count >= 2, words.dropFirst().first == "hundred", let unit = unitDigit(words.first) {
      total = unit * 100
      words = words.dropFirst(2)
      if words.first == "and" {
        words = words.dropFirst()
        if words.isEmpty { return nil }
      }
    }
    if let word = words.popFirst() {
      if let n = small.firstIndex(of: word), words.isEmpty, n != 0 || total == 0 { total += n }
      else if let decade = tens.firstIndex(of: word), words.count <= 1 {
        total += (decade + 2) * 10
        if let digit = words.first {
          guard let n = unitDigit(digit) else { return nil }
          total += n
        }
      } else { return nil }
    } else if total == 0 { return nil }
    return Double(negative ? -total : total)
  }

  private static func unitDigit(_ token: String?) -> Int? {
    guard let token, let index = small.firstIndex(of: token), (1...9).contains(index) else { return nil }
    return index
  }

  static func count(_ input: String, upTo maximum: Int) -> Int? {
    guard !input.contains(" point "), let number = value(input), number.rounded() == number, (1...maximum).contains(Int(number)) else { return nil }
    return Int(number)
  }
}

private enum Calculation {
  static func parse(_ text: String) throws -> String? {
    let intro = #"(?:what(?:['’]s| is)|how much is|calculate|work out)"#
    guard text.first?.isNumber == true || text.matches(#"(?:what['’]s|what|how|calculate|work out|convert|split) .+"#) else {
      return nil
    }
    let expression = text.fields(intro + " (.+)")?.first ?? text
    let invalid = AgentError(.invalidInput, "Say one calculation, such as “What is 15 percent of 240?”")
    if let parts = expression.fields(#"(?:a )?(.+?) ?(?:per ?cent|%) tip (?:on|for) (.+)"#) {
      guard let rate = SpokenNumber.value(parts[0]), (0...100).contains(rate),
            let (bill, symbol) = amount(parts[1]), bill >= 0 else { throw invalid }
      let tip = rate * bill / 100
      return try "\(format(rate))% tip on \(symbol)\(format(bill)) = Tip \(symbol)\(format(tip)) · total \(symbol)\(format(bill + tip))"
    }
    if let parts = expression.fields(#"(.+?) ?(?:per ?cent|%) (of|off) (.+)"#) {
      guard let a = SpokenNumber.value(parts[0]), let (b, symbol) = amount(parts[2]) else { throw invalid }
      let fraction = a / 100
      let result = b * (parts[1] == "off" ? 1 - fraction : fraction)
      return try "\(format(a))% \(parts[1]) \(symbol)\(format(b)) = \(symbol)\(format(result))"
    }
    if let parts = expression.fields(#"split (.+?) (?:between|among) (.+?) (?:people|ways|friends)"#) {
      guard let (sum, symbol) = amount(parts[0]), sum >= 0,
            let n = SpokenNumber.count(parts[1], upTo: 1_000) else { throw invalid }
      return try "\(symbol)\(format(sum)) ÷ \(n) = \(symbol)\(format(sum / Double(n)))"
    }
    if let parts = expression.fields(#"(?:convert )?(.+?) (?:degrees? )?([a-z°]+) (?:in|into|to) (?:degrees? )?([a-z°]+)"#),
       let amount = SpokenNumber.value(parts[0]) {
      return try convert(amount, from: parts[1], to: parts[2])
    }
    if let parts = expression.fields(#"how many ([a-z]+) (?:are (?:there )?)?in (.+?) ([a-z]+)"#),
       let amount = SpokenNumber.value(parts[1]) {
      return try convert(amount, from: parts[2], to: parts[0])
    }
    if let parts = expression.fields(#"(.+?) (plus|minus|times|multiplied by|divided by|over|x|[×÷+*/-]) (.+)"#)
        ?? expression.fields(#"([0-9.]+)([×÷+*/-])([0-9.]+)"#) {
      guard let a = SpokenNumber.value(parts[0]), let b = SpokenNumber.value(parts[2]) else {
        if expression != text || expression.first?.isNumber == true { throw invalid }
        return nil
      }
      switch parts[1] {
      case "plus", "+": return try equation(a, " + ", b, a + b)
      case "minus", "-": return try equation(a, " − ", b, a - b)
      case "times", "multiplied by", "x", "×", "*": return try equation(a, " × ", b, a * b)
      default:
        guard b != 0 else { throw AgentError(.invalidInput, "Division by zero is undefined.") }
        return try equation(a, " ÷ ", b, a / b)
      }
    }
    return nil
  }

  /// Preserve a single amount's label. Never infer an exchange rate.
  private static func amount(_ text: String) -> (Double, String)? {
    if let symbol = text.first, "$£€".contains(symbol) {
      return SpokenNumber.value(String(text.dropFirst())).map { ($0, String(symbol)) }
    }
    if let parts = text.fields(#"(.+?) (dollar|pound|euro)s?"#) {
      let symbol = ["dollar": "$", "pound": "£", "euro": "€"][parts[1]] ?? ""
      return SpokenNumber.value(parts[0]).map { ($0, symbol) }
    }
    return SpokenNumber.value(text).map { ($0, "") }
  }

  private static func equation(_ a: Double, _ op: String, _ b: Double, _ answer: Double) throws -> String {
    try "\(format(a))\(op)\(format(b)) = \(format(answer))"
  }

  private static func format(_ value: Double) throws -> String {
    guard value.isFinite, abs(value) < 1e15, value == 0 || abs(value) >= 1e-6 else {
      throw AgentError(.invalidInput, "That number falls outside the supported range.")
    }
    return value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...6)))
  }

  private enum Unit {
    case length, mass, duration, temperature, volume

    static func lookup(_ word: String) -> (dimension: Unit, scale: Double, symbol: String)? {
      switch word {
      case "mm", "millimeter", "millimeters", "millimetre", "millimetres": (.length, 0.001, "mm")
      case "cm", "centimeter", "centimeters", "centimetre", "centimetres": (.length, 0.01, "cm")
      case "m", "meter", "meters", "metre", "metres": (.length, 1, "m")
      case "km", "kilometer", "kilometers", "kilometre", "kilometres": (.length, 1000, "km")
      case "inch", "inches", "in": (.length, 0.0254, "in")
      case "foot", "feet", "ft": (.length, 0.3048, "ft")
      case "mile", "miles", "mi": (.length, 1609.344, "mi")
      case "ml", "milliliter", "milliliters", "millilitre", "millilitres": (.volume, 1, "mL")
      case "l", "liter", "liters", "litre", "litres": (.volume, 1000, "L")
      case "g", "gram", "grams": (.mass, 1, "g")
      case "kg", "kilo", "kilos", "kilogram", "kilograms": (.mass, 1000, "kg")
      case "lb", "lbs", "pound", "pounds": (.mass, 453.59237, "lb")
      case "oz", "ounce", "ounces": (.mass, 28.349523125, "oz")
      case "s", "sec", "second", "seconds": (.duration, 1, "s")
      case "min", "minute", "minutes": (.duration, 60, "min")
      case "hr", "h", "hour", "hours": (.duration, 3600, "h")
      case "day", "days": (.duration, 86400, "days")
      case "celsius", "°c", "c": (.temperature, 1, "°C")
      case "fahrenheit", "°f", "f": (.temperature, 1.8, "°F")
      default: nil
      }
    }
  }

  private static func convert(_ amount: Double, from: String, to: String) throws -> String {
    guard let source = Unit.lookup(from), let target = Unit.lookup(to), source.dimension == target.dimension else {
      throw AgentError(.unsupported, "Choose two units of length, mass, duration or temperature.")
    }
    let result: Double
    if source.dimension == .temperature {
      let celsius = (amount - (source.symbol == "°F" ? 32 : 0)) / source.scale
      result = celsius * target.scale + (target.symbol == "°F" ? 32 : 0)
    } else {
      result = amount * source.scale / target.scale
    }
    return try "\(format(amount)) \(source.symbol) = \(format(result)) \(target.symbol)"
  }
}

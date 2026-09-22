import Darwin
import Foundation

/// Go-template expression compatibility, with an explicit function registry for extensions.
/// Control-flow actions (if/range/define) are intentionally rejected instead of silently misrendered.
public struct Template {
  public typealias Function = ([String]) throws -> String
  public var functions: [String: Function]
  public init(idStore: IDStore = IDStore()) {
    func arity(_ values: [String], _ n: Int) throws {
      if values.count != n { throw XpixError("模板函数参数数量应为 \(n)") }
    }
    functions = [
      "upper": {
        try arity($0, 1)
        return $0[0].uppercased()
      },
      "lower": {
        try arity($0, 1)
        return $0[0].lowercased()
      },
      "trim": {
        try arity($0, 1)
        return $0[0].trimmingCharacters(in: .whitespacesAndNewlines)
      },
      "trimPrefix": {
        try arity($0, 2)
        return $0[0].hasPrefix($0[1]) ? String($0[0].dropFirst($0[1].count)) : $0[0]
      },
      "trimSuffix": {
        try arity($0, 2)
        return $0[0].hasSuffix($0[1]) ? String($0[0].dropLast($0[1].count)) : $0[0]
      },
      "replace": {
        try arity($0, 3)
        return $0[0].replacingOccurrences(of: $0[1], with: $0[2])
      },
      "contains": {
        try arity($0, 2)
        return String($0[0].contains($0[1]))
      },
      "hasPrefix": {
        try arity($0, 2)
        return String($0[0].hasPrefix($0[1]))
      },
      "hasSuffix": {
        try arity($0, 2)
        return String($0[0].hasSuffix($0[1]))
      },
      "now": {
        try arity($0, 0)
        return ISO8601DateFormatter().string(from: Date())
      },
      "random": {
        try arity($0, 1)
        guard let maximum = Int($0[0]) else { throw XpixError("random 参数必须是整数") }
        return maximum <= 0 ? "0" : String(Int.random(in: 0...maximum))
      },
      "randomInt": {
        try arity($0, 2)
        guard let low = Int($0[0]), let high = Int($0[1]) else {
          throw XpixError("randomInt 参数必须是整数")
        }
        return String(Int.random(in: min(low, high)...max(low, high)))
      },
      "nextId": {
        try arity($0, 0)
        return String(try idStore.value(increment: true))
      },
      "currentId": {
        try arity($0, 0)
        return String(try idStore.value(increment: false))
      },
      "formatDateTime": {
        try arity($0, 2)
        return try Self.formatDate($0[0], layout: $0[1])
      },
    ]
  }
  private enum Token: Equatable {
    case word(String)
    case literal(String)
    case left, right, pipe
  }
  private func lex(_ source: String) throws -> [Token] {
    let chars = Array(source)
    var i = 0
    var tokens = [Token]()
    while i < chars.count {
      let c = chars[i]
      if c.isWhitespace {
        i += 1
        continue
      }
      if c == "(" {
        tokens.append(.left)
        i += 1
        continue
      }
      if c == ")" {
        tokens.append(.right)
        i += 1
        continue
      }
      if c == "|" {
        tokens.append(.pipe)
        i += 1
        continue
      }
      if c == "\"" || c == "`" {
        let quote = c
        i += 1
        var value = ""
        var closed = false
        while i < chars.count {
          let ch = chars[i]
          i += 1
          if ch == quote {
            closed = true
            break
          }
          if ch == "\\" && quote == "\"" {
            guard i < chars.count else { throw XpixError("模板转义不完整") }
            let escaped = chars[i]
            i += 1
            switch escaped {
            case "n": value.append("\n")
            case "r": value.append("\r")
            case "t": value.append("\t")
            case "\\": value.append("\\")
            case "\"": value.append("\"")
            default: throw XpixError("不支持的模板转义")
            }
          } else {
            value.append(ch)
          }
        }
        guard closed else { throw XpixError("模板字符串未闭合") }
        tokens.append(.literal(value))
        continue
      }
      var word = ""
      while i < chars.count && !chars[i].isWhitespace && !["(", ")", "|"].contains(chars[i]) {
        word.append(chars[i])
        i += 1
      }
      tokens.append(.word(word))
    }
    return tokens
  }
  private func closingDelimiter(in text: Substring) -> Range<String.Index>? {
    var cursor = text.startIndex
    var quote: Character?
    var escaped = false
    while cursor < text.endIndex {
      let character = text[cursor]
      let next = text.index(after: cursor)
      if let active = quote {
        if escaped {
          escaped = false
        } else if character == "\\" && active == "\"" {
          escaped = true
        } else if character == active {
          quote = nil
        }
      } else if character == "\"" || character == "`" {
        quote = character
      } else if character == "}", next < text.endIndex, text[next] == "}" {
        return cursor..<text.index(after: next)
      }
      cursor = next
    }
    return nil
  }

  public func render(_ source: String, variables: [String: String]) throws -> String {
    var remaining = source[...]
    var result = ""
    while let open = remaining.range(of: "{{") {
      result += remaining[..<open.lowerBound]
      remaining = remaining[open.upperBound...]
      guard let close = closingDelimiter(in: remaining) else { throw XpixError("模板缺少 }}") }
      var expression = String(remaining[..<close.lowerBound])
      remaining = remaining[close.upperBound...]
      if expression.hasPrefix("- ") {
        result = result.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        expression.removeFirst(2)
      }
      if expression.hasSuffix(" -") {
        expression.removeLast(2)
        remaining = Substring(remaining.drop(while: { $0.isWhitespace }))
      }
      let tokens = try lex(expression)
      var index = 0
      func atom() throws -> String {
        guard index < tokens.count else { throw XpixError("模板缺少参数") }
        let t = tokens[index]
        index += 1
        switch t {
        case .literal(let value): return value
        case .word(let value):
          if value.hasPrefix(".") {
            let key = String(value.dropFirst())
            guard let v = variables[key] else { throw XpixError("未知模板变量 \(value)") }
            return v
          }
          if Double(value) != nil || value == "true" || value == "false" { return value }
          if let function = functions[value] { return try function([]) }
          throw XpixError("未知模板表达式 \(value)")
        case .left:
          let v = try pipeline()
          guard index < tokens.count, tokens[index] == .right else { throw XpixError("模板括号未闭合") }
          index += 1
          return v
        default: throw XpixError("无效模板表达式")
        }
      }
      func command(_ piped: String? = nil) throws -> String {
        if index < tokens.count, case .word(let name) = tokens[index],
          let function = functions[name]
        {
          index += 1
          var args = [String]()
          while index < tokens.count && tokens[index] != .pipe && tokens[index] != .right {
            args.append(try atom())
          }
          if let piped { args.append(piped) }
          return try function(args)
        }
        guard piped == nil else { throw XpixError("管道目标必须是函数") }
        return try atom()
      }
      func pipeline() throws -> String {
        var v = try command()
        while index < tokens.count && tokens[index] == .pipe {
          index += 1
          v = try command(v)
        }
        return v
      }
      result += try pipeline()
      guard index == tokens.count else { throw XpixError("模板含多余参数或不支持的控制语法") }
    }
    return result + remaining
  }
  public static func formatDate(_ value: String, layout: String) throws -> String {
    if value.isEmpty { return "" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    var date = ISO8601DateFormatter().date(from: value)
    for format in ["yyyy:MM:dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] where date == nil {
      formatter.dateFormat = format
      date = formatter.date(from: value)
    }
    guard let date else { throw XpixError("无法解析日期：\(value)") }
    // Tokenize Go's reference date rather than replacing digits in the rendered result.
    let tokens: [(String, String)] = [
      ("January", "MMMM"), ("Monday", "EEEE"), ("2006", "yyyy"), ("MST", "zzz"), ("Jan", "MMM"),
      ("Mon", "EEE"), ("-07:00", "XXX"), ("-0700", "xx"), ("Z07:00", "XXX"), ("Z0700", "XX"),
      ("01", "MM"), ("02", "dd"), ("15", "HH"), ("03", "hh"), ("04", "mm"), ("05", "ss"),
      ("06", "yy"), ("PM", "a"), ("pm", "a"), ("1", "M"), ("2", "d"), ("3", "h"), ("4", "m"),
      ("5", "s"),
    ]
    var rest = layout[...]
    var result = ""
    while !rest.isEmpty {
      if let t = tokens.first(where: { rest.hasPrefix($0.0) }) {
        formatter.dateFormat = t.1
        let rendered = formatter.string(from: date)
        result += t.0 == "pm" ? rendered.lowercased() : rendered
        rest = rest.dropFirst(t.0.count)
      } else {
        result.append(rest.removeFirst())
      }
    }
    return result
  }
}

/// Uses a separate flock inode and atomic replacement, safe across CLI processes.
public final class IDStore {
  public let url: URL
  public let legacyURLs: [URL]
  public init(url: URL? = nil, legacyURLs: [URL]? = nil) {
    let env = ProcessInfo.processInfo.environment
    self.url =
      url
      ?? URL(fileURLWithPath: env["XDG_DATA_HOME"] ?? NSHomeDirectory() + "/.local/share")
      .appendingPathComponent("xpix/id.json")
    self.legacyURLs =
      legacyURLs ?? [
        URL(fileURLWithPath: env["XDG_CONFIG_HOME"] ?? NSHomeDirectory() + "/.config")
          .appendingPathComponent("xpix/id.json"),
        URL(fileURLWithPath: NSHomeDirectory() + "/.config/xpix/id.json"),
      ]
  }
  public func value(increment: Bool) throws -> Int {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw XpixError("无法打开 ID 锁") }
    defer {
      flock(fd, LOCK_UN)
      close(fd)
    }
    guard flock(fd, LOCK_EX) == 0 else { throw XpixError("无法锁定 ID") }
    let source = ([url] + legacyURLs).first { FileManager.default.fileExists(atPath: $0.path) }
    var id = 0
    if let source {
      let data = try Data(contentsOf: source)
      if let object = try? JSONDecoder().decode([String: Int].self, from: data),
        let n = object["id"]
      {
        id = n
      } else if let n = try? JSONDecoder().decode(Int.self, from: data) {
        id = n
      } else {
        throw XpixError("ID 文件损坏，拒绝重置计数")
      }
    }
    guard id >= 0, !increment || id < Int.max else { throw XpixError("ID 数值无效或溢出") }
    let next = id + (increment ? 1 : 0)
    if increment || (source != nil && source != url) {
      try JSONEncoder().encode(["id": next]).write(to: url, options: .atomic)
    }
    return next
  }
}

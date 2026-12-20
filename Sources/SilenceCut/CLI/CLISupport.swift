import Foundation

let cliVersion = "1.2.0"

enum CLIError: Error {
    /// Wrong command line (exit 2).
    case usage(String)
    /// A file could not be read, or a project is invalid (exit 3).
    case input(String)
    /// Rendering or writing failed (exit 1).
    case failed(String)

    var message: String {
        switch self {
        case .usage(let s), .input(let s), .failed(let s): return s
        }
    }

    var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .input: return 3
        case .failed: return 1
        }
    }

    var kind: String {
        switch self {
        case .usage: return "usage"
        case .input: return "input"
        case .failed: return "failed"
        }
    }
}

enum CLITime {
    /// "12", "12.5", "12.5s", "500ms", "1:02", "1:02.5", "01:02:03.25".
    static func parse(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("ms"), let v = Double(s.dropLast(2)), v >= 0 { return v / 1000 }
        if s.hasSuffix("s"), let v = Double(s.dropLast()), v >= 0 { return v }
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (i, p) in parts.enumerated() {
            guard let v = Double(p), v >= 0 else { return nil }
            if i < parts.count - 1, v != v.rounded() { return nil }
            total = total * 60 + v
        }
        return total
    }

    /// "START-END" or "START..END"; END may be "end". Returns nil end for "end".
    static func parseRange(_ raw: String) -> (Double, Double?)? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let pieces: [String]
        if s.contains("..") {
            pieces = s.components(separatedBy: "..")
        } else {
            pieces = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        }
        guard pieces.count == 2, let a = parse(pieces[0]) else { return nil }
        let endText = pieces[1].trimmingCharacters(in: .whitespaces).lowercased()
        if endText == "end" || endText.isEmpty { return (a, nil) }
        guard let b = parse(endText), b > a else { return nil }
        return (a, b)
    }

    /// 83.5 → "00:01:23.500"
    static func format(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}

/// A tiny option parser: `--name value`, `--name=value`, boolean flags, short aliases, `--`.
struct ParsedArgs {
    var positional: [String] = []
    private var values: [String: [String]] = [:]
    private var flags: Set<String> = []

    struct Spec {
        var valued: Set<String>
        var boolean: Set<String>
        var aliases: [String: String] = [:]
    }

    init(_ args: [String], spec: Spec, command: String) throws {
        var i = 0
        var onlyPositional = false
        while i < args.count {
            let a = args[i]
            i += 1
            if onlyPositional || !a.hasPrefix("-") || a == "-" {
                positional.append(a)
                continue
            }
            if a == "--" { onlyPositional = true; continue }
            var name = a
            var inline: String?
            if let eq = a.firstIndex(of: "="), a.hasPrefix("--") {
                name = String(a[..<eq])
                inline = String(a[a.index(after: eq)...])
            }
            name = spec.aliases[name] ?? name
            if spec.valued.contains(name) {
                let v: String
                if let inline { v = inline } else {
                    guard i < args.count else { throw CLIError.usage("\(name) needs a value. See: silencecut help \(command)") }
                    v = args[i]
                    i += 1
                }
                values[name, default: []].append(v)
            } else if spec.boolean.contains(name) {
                guard inline == nil else { throw CLIError.usage("\(name) doesn't take a value.") }
                flags.insert(name)
            } else {
                throw CLIError.usage("Unknown option \(a) for '\(command)'. See: silencecut help \(command)")
            }
        }
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func all(_ name: String) -> [String] { values[name] ?? [] }
    func last(_ name: String) -> String? { values[name]?.last }

    func time(_ name: String) throws -> Double? {
        guard let s = last(name) else { return nil }
        guard let t = CLITime.parse(s) else { throw CLIError.usage("\(name): '\(s)' is not a time. Use seconds (12.5), mm:ss(.ms) or hh:mm:ss(.ms).") }
        return t
    }

    func number(_ name: String, in range: ClosedRange<Double>) throws -> Double? {
        guard var s = last(name)?.lowercased() else { return nil }
        if s.hasSuffix("db") { s = String(s.dropLast(2)) }
        guard let v = Double(s.trimmingCharacters(in: .whitespaces)), range.contains(v) else {
            throw CLIError.usage("\(name): '\(last(name)!)' must be a number from \(range.lowerBound) to \(range.upperBound).")
        }
        return v
    }
}

/// Prints progress and messages to stderr so stdout stays clean for results.
final class Console: @unchecked Sendable {
    let quiet: Bool
    let json: Bool
    private let lock = NSLock()
    private var lastStep = -1
    private let tty = isatty(fileno(stderr)) != 0

    init(quiet: Bool, json: Bool) {
        self.quiet = quiet
        self.json = json
    }

    func info(_ s: String) {
        guard !quiet else { return }
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }

    func warn(_ s: String) {
        FileHandle.standardError.write(("warning: " + s + "\n").data(using: .utf8)!)
    }

    /// Progress 0…1. On a terminal: one updating line; otherwise a line every 10 %.
    func progress(_ label: String, _ p: Double) {
        guard !quiet else { return }
        lock.lock()
        defer { lock.unlock() }
        let pct = Int((p * 100).rounded(.down))
        if tty {
            guard pct != lastStep else { return }
            lastStep = pct
            FileHandle.standardError.write("\r\(label) \(pct)%   \(pct >= 100 ? "\n" : "")".data(using: .utf8)!)
        } else {
            let step = pct / 10
            guard step != lastStep else { return }
            lastStep = step
            FileHandle.standardError.write("\(label) \(step * 10)%\n".data(using: .utf8)!)
        }
    }

    func resetProgress() {
        lock.withLock { lastStep = -1 }
    }

    /// Writes the command result to stdout.
    func result(text: String, json obj: [String: Any]) {
        if json {
            var o = obj
            o["ok"] = true
            print(Self.jsonString(o))
        } else {
            print(text)
        }
    }

    static func jsonString(_ o: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// A number rounded to milliseconds that JSON prints exactly (1.1, not 1.1000000000000001).
func round3(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", v)) }

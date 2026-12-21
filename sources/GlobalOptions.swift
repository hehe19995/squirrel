import Foundation

/// Each app has its own Rime session. Only explicit changes to watched options
/// carry over when another session is activated.
struct GlobalOptions {
  private(set) var names: [String] = []
  private(set) var states: [String: Bool] = [:]

  mutating func configure(_ raw: String?) {
    var seen = Set<String>()
    names = (raw ?? "").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
    states = states.filter { seen.contains($0.key) }
  }

  mutating func record(_ name: String, previous: Bool, current: Bool) {
    if previous != current && names.contains(name) { states[name] = current }
  }
}

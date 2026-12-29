import FakeAppleTVKit
import Foundation

// Developer tool: a pretend Apple TV that only this Mac can see. Usage: swift run fake-apple-tv [name]
setvbuf(stdout, nil, _IOLBF, 0)
let name = CommandLine.arguments.dropFirst().first ?? "Pretend Apple TV"
let tv = FakeAppleTV(pin: String(format: "%04d", Int.random(in: 0...9999)))
tv.onPIN = { print("PIN on screen: \($0)") }
tv.onCommand = { print("\($0.name) \($0.name == "_tiC" ? "(text)" : "\($0.content)")") }
try await tv.start(advertisedAs: name)
print("\(name) is ready. Commands: type <text> | blur | sleep | wake | drop | forget | show")
while let line = readLine() {
    switch line.split(separator: " ", maxSplits: 1).first {
    case "type": tv.focusTextField(String(line.dropFirst(5)))
    case "blur": tv.focusTextField(nil)
    case "sleep": tv.sendPowerState(awake: false)
    case "wake": tv.sendPowerState(awake: true)
    case "drop": tv.dropConnections()
    case "forget": tv.forgetPairings()
    case "show": print("text: \(tv.text ?? "none"), volume: \(tv.volume), paired: \(tv.pairedCount)")
    default: print("?")
    }
}
while true { try await Task.sleep(for: .seconds(3600)) }

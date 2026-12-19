import AppKit

// `scripts/bundle.sh` runs this to make the app icon, then exits.
if let flag = CommandLine.arguments.firstIndex(of: "--write-iconset"),
    CommandLine.arguments.indices.contains(flag + 1)
{
    do {
        try CongaIcon.writeIconset(to: URL(filePath: CommandLine.arguments[flag + 1]))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Could not write the iconset: \(error)\n".utf8))
        exit(1)
    }
}

if let flag = CommandLine.arguments.firstIndex(of: "--haptic-test") {
    let ids = CommandLine.arguments[(flag + 1)...].compactMap { Int32($0) }
    HapticTest.run(ids: ids.isEmpty ? HapticTest.defaultIDs : ids)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

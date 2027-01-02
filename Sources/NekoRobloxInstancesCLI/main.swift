import Foundation
import NekoRobloxInstancesCore

func usage() {
    print("""
    neko-roblox-instances

    Usage:
      neko-roblox-instances setup <count>
      neko-roblox-instances launch <instance>
      neko-roblox-instances rebuild <instance>
      neko-roblox-instances update
      neko-roblox-instances stop-all
      neko-roblox-instances status
      neko-roblox-instances clean

    Examples:
      neko-roblox-instances setup 4
      neko-roblox-instances launch 1
      neko-roblox-instances launch 2
      neko-roblox-instances rebuild 2
      neko-roblox-instances update
      neko-roblox-instances stop-all
      neko-roblox-instances status

    Instance 1 is the official /Applications/Roblox.app.
    Generated instances start at 2.
    "update" checks Roblox's official servers, downloads the latest release
    when the installed app is older, and rebuilds stale generated copies.
    "stop-all" force-quits every running Roblox instance, including instance 1.
    """)
}

func integerArgument(_ args: [String], index: Int, name: String) throws -> Int {
    guard args.count > index, let value = Int(args[index]) else {
        throw AppError.message("Missing or invalid \(name).")
    }
    return value
}

do {
    let args = Array(CommandLine.arguments.dropFirst())

    guard let command = args.first else {
        usage()
        exit(0)
    }

    let app = try NekoRobloxService()
    let progress: ProgressHandler = { line in
        print(line)
    }

    switch command {
    case "setup":
        let count = try integerArgument(args, index: 1, name: "instance count")
        try app.setup(count: count, progress: progress)

    case "launch":
        let number = try integerArgument(args, index: 1, name: "instance number")
        try app.launch(number: number, progress: progress)

    case "rebuild":
        let number = try integerArgument(args, index: 1, name: "instance number")
        try app.rebuild(number: number, progress: progress)

    case "update":
        let report = try app.updateAll(progress: progress)
        if report.lines.isEmpty {
            let version = app.snapshot().source?.display ?? "unknown"
            print("Roblox \(version) is already up to date.")
        }

    case "stop-all":
        try app.stopAll(progress: progress)

    case "status":
        print(try app.statusText())

    case "clean":
        try app.clean(progress: progress)

    case "help", "--help", "-h":
        usage()

    default:
        usage()
        throw AppError.message("Unknown command: \(command)")
    }
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}

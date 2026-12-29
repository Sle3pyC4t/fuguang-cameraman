import Foundation
import FuguangTestSuites

// Parse optional filter argument: `swift run FuguangTestRunner [filter]` or `--filter <pattern>`
let args = Array(ProcessInfo.processInfo.arguments.dropFirst())
let filter: String?
if let idx = args.firstIndex(of: "--filter"), idx + 1 < args.count {
    filter = args[idx + 1]
} else if let first = args.first, !first.hasPrefix("-") {
    filter = first
} else {
    filter = nil
}

let summary = await FuguangTestRegistry.runAll(filter: filter, verbose: true)
exit(summary.exitCode)

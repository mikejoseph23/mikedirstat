import ArgumentParser

extension MDS {
    struct Scan: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "scan",
            abstract: "Scan a directory tree and report totals."
        )

        func run() throws {
            print("mds scan: not implemented yet")
        }
    }
}

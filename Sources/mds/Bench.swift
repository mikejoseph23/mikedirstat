import ArgumentParser

extension MDS {
    struct Bench: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "bench",
            abstract: "Benchmark the scanner against a directory tree."
        )

        func run() throws {
            print("mds bench: not implemented yet")
        }
    }
}

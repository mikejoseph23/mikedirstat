import ArgumentParser

extension MDS {
    struct Synth: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "synth",
            abstract: "Generate a synthetic directory tree for testing."
        )

        func run() throws {
            print("mds synth: not implemented yet")
        }
    }
}

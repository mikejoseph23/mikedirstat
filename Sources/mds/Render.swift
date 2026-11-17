import ArgumentParser

extension MDS {
    struct Render: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "render",
            abstract: "Render a treemap of a directory tree to an image."
        )

        func run() throws {
            print("mds render: not implemented yet")
        }
    }
}

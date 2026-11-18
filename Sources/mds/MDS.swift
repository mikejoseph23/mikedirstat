import ArgumentParser

@main
struct MDS: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mds",
        abstract: "MikeDirStat command line harness: spikes, benchmarks and CI helpers.",
        version: "0.1.0",
        subcommands: [Scan.self, Bench.self, Render.self, Synth.self, Release.self]
    )
}

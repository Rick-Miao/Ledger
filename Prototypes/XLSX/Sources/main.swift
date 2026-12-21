//  main.swift
//  Prototype driver: runs the self-tests, then writes the three fixture workbooks.
//
//  Usage:
//      xlsx-tool [--out <directory>]
//      xlsx-tool --self-test
//
//  Default output directory is ./out (relative to the working directory).

import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())

    if arguments.contains("--self-test") {
        try SelfTests.run()
        exit(0)
    }

    var outputDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        .appendingPathComponent("out", isDirectory: true)
    if let flagIndex = arguments.firstIndex(of: "--out") {
        guard flagIndex + 1 < arguments.count else {
            fail("error: --out requires a directory path")
        }
        outputDirectory = URL(fileURLWithPath: arguments[flagIndex + 1], isDirectory: true)
    }
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    try SelfTests.run()

    let outputs: [(fileName: String, export: LedgerXLSXExport, description: String)] = [
        (
            "ledger-export-sample.xlsx",
            SampleFixture.makeSampleExport(),
            "sample ledger export: CNY + AUD, 9 transactions / 11 postings / 2 currency rows / 5 category rows"
        ),
        (
            "edge-cases.xlsx",
            SampleFixture.makeEdgeExport(),
            "numeric boundaries (2^53-1, Int64.min/max, KWD 3dp, JPY 0dp) + text-safety cases"
        ),
        (
            "empty-export.xlsx",
            SampleFixture.makeEmptyExport(),
            "empty result: four header-only sheets, zero summary rows"
        ),
    ]

    for output in outputs {
        let data = try LedgerXLSXExporter.data(for: output.export)
        let url = outputDirectory.appendingPathComponent(output.fileName)
        try data.write(to: url, options: .atomic)
        print("wrote \(url.path) — \(data.count) bytes — \(output.description)")
    }
} catch {
    fail("error: \(error)")
}

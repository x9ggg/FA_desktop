import Foundation

/// Writes human-readable Analysis Trace Files (ADR-0024).
/// No application-level encryption; secrets are redacted before write (ADR-0011).
/// Historical files are never rewritten in place (ADR-0025): each run uses a unique path.
final class AnalysisTraceWriter: Sendable {
    private let directory: URL
    private let secrets: [String]

    private static func makeTimestampFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        return f
    }

    init(directory: URL = AppPaths.recordsPendingDir, secrets: [String] = []) {
        self.directory = directory
        self.secrets = secrets.filter { !$0.isEmpty }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            print("AnalysisTraceWriter: 创建目录失败 \(directory.path): \(error)")
        }
    }

    /// Persist a sealed Analysis Trace. Returns the file URL, or nil on disk failure.
    @discardableResult
    func write(builder: AnalysisTraceBuilder) -> URL? {
        let doc = builder.sealedDocument()
        let path = directory.appendingPathComponent(Self.basename(for: builder.run) + ".json")
        return writeJSON(doc, to: path)
    }

    /// Basename includes run id so two runs in the same second never overwrite each other.
    static func basename(for run: AnalysisRun) -> String {
        let ts = makeTimestampFormatter().string(from: run.startedAtUTC)
        let symbol = run.snapshot.series.instrument.sourceSymbol
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let tf = run.snapshot.series.timeframe
        return "\(ts)_\(symbol)_\(tf)_\(run.id.shortPrefix)"
    }

    private func writeJSON(_ data: JSONValue, to path: URL) -> URL? {
        let raw = data.serialized(pretty: true)
        let text = AnalysisTraceRedaction.sanitize(raw, secrets: secrets)
        do {
            try text.write(to: path, atomically: true, encoding: .utf8)
            return path
        } catch {
            print("AnalysisTraceWriter: 写盘失败 \(path.path): \(error)")
            return nil
        }
    }
}

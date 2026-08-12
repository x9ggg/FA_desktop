import Foundation

/// Locates the SwiftPM resource bundle from the executable or test bundle.
enum FinanceAgentResourceBundle {
    static let current: Bundle = {
        let bundleName = "FinanceAgent_FinanceAgentCore.bundle"
        var directories: [URL] = []

        var roots = [Bundle.main]
        roots.append(contentsOf: Bundle.allBundles)
        roots.append(contentsOf: Bundle.allFrameworks)

        for root in roots {
            if let resourceURL = root.resourceURL {
                directories.append(resourceURL)
            }

            var directory = root.bundleURL
            for _ in 0..<6 {
                directories.append(directory)
                directory.deleteLastPathComponent()
            }
        }

        for directory in directories {
            let url = directory.appendingPathComponent(bundleName)
            if let bundle = Bundle(url: url) {
                return bundle
            }
        }

        fatalError("Could not locate the application resource bundle")
    }()
}

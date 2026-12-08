import SwiftUI

struct DataSourceNotice: View {
    @Environment(\.showsDataSources) private var showsDataSources
    let sources: [DataSource]

    init(_ sources: DataSource...) {
        self.init(sources: sources)
    }

    init(sources: [DataSource]) {
        self.sources = sources
    }

    var body: some View {
        if showsDataSources, !sources.isEmpty {
            let names = sources.map(\.title).joined(separator: "\n")
            Text(sources.count == 1 ? String(localized: "Источник: \(names)") : String(localized: "Источники:\n\(names)"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

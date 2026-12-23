import KartingCore
import SwiftUI

struct DataSourceNotice: View {
    #if DEBUG
    @AppStorage("showsDataSources") private var showsDataSources = false
    #endif
    let sources: [DataSource]

    init(_ sources: DataSource...) {
        self.init(sources: sources)
    }

    init(sources: [DataSource]) {
        self.sources = sources
    }

    var body: some View {
        #if DEBUG
        if showsDataSources, !sources.isEmpty {
            let names = sources.map(\.title).joined(separator: "\n")
            Text(sources.count == 1 ? String(localized: "Источник: \(names)") : String(localized: "Источники:\n\(names)"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        #else
        EmptyView()
        #endif
    }
}

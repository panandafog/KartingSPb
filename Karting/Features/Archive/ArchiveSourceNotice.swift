import KartingCore
import SwiftUI

struct ArchiveSourceNotice: View {
    let track: RaceTrack
    var body: some View {
        DataSourceNotice(track.archiveDataSource)
    }
}

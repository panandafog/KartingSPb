import AVFoundation
import SwiftUI

extension EngineerSettings {
    static func isBluetooth(_ port: AVAudioSession.Port) -> Bool {
        [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains(port)
    }

    // Bluetooth output classes include car stereos and speakers. Users can opt into
    // a specific device without breaking existing automatic starts with headphones.
    func permits(_ ports: [AVAudioSession.Port], bluetoothIDs: @autoclosure () -> [String]) -> Bool {
        guard requiresHeadphones else { return true }
        guard !ports.isEmpty, ports.allSatisfy({ $0 == .headphones || Self.isBluetooth($0) }) else { return false }
        let wireless = ports.filter(Self.isBluetooth)
        guard !wireless.isEmpty, let trustedBluetoothID else { return true }
        let ids = bluetoothIDs()
        return !trustedBluetoothID.isEmpty && ids.count == wireless.count && ids.allSatisfy { $0 == trustedBluetoothID }
    }
}

struct EngineerBluetoothChoice: View {
    @Environment(RaceEngineer.self) private var engineer
    @State private var outputs = AVAudioSession.sharedInstance().currentRoute.outputs

    var body: some View {
        Group {
            if let port = outputs.first(where: { EngineerSettings.isBluetooth($0.portType) && !$0.uid.isEmpty }) {
                Toggle(isOn: Binding(get: { engineer.settings.trustedBluetoothID == port.uid }, set: { selected in
                    engineer.settings.trustedBluetoothID = selected ? port.uid : nil
                })) {
                    Text("Только это устройство Bluetooth")
                    Text(verbatim: port.portName)
                }
            }
            if let saved = engineer.settings.trustedBluetoothID, !outputs.contains(where: { $0.uid == saved }) {
                Button("Снять ограничение Bluetooth") { engineer.settings.trustedBluetoothID = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        }
    }
}

struct EngineerStatus: View {
    @Environment(PersonalRaceMonitor.self) private var monitor

    var body: some View {
        TimelineView(.periodic(from: .now, by: 3)) { context in
            status(at: context.date).font(.footnote)
        }
    }

    @ViewBuilder private func status(at now: Date) -> some View {
        let engineer = monitor.engineer
        let track = engineer.monitoredTrack ?? monitor.current?.id
        let signal = track.map { monitor.board($0).signal(at: now) }
        if !engineer.settings.enabled {
            Label("Объявления выключены", systemImage: "speaker.slash").foregroundStyle(.secondary)
        } else if !engineer.allowedRoute {
            Label("Проверьте наушники", systemImage: "headphones").foregroundStyle(.orange)
        } else if let issue = engineer.issue {
            Label { Text(verbatim: issue) } icon: { Image(systemName: "speaker.slash") }.foregroundStyle(.orange)
        } else if signal == .disconnected {
            Label("Нет связи с табло", systemImage: "wifi.slash").foregroundStyle(.red)
        } else if signal == .stale {
            Label("Нет свежих данных", systemImage: "clock").foregroundStyle(.orange)
        } else if engineer.waitingFor != nil || signal == .waiting {
            Label("Ожидание начала заезда", systemImage: "clock").foregroundStyle(.secondary)
        } else if signal == .finished {
            Label("Финиш", systemImage: "flag.checkered")
        } else if engineer.entry != nil {
            Label("Гоночный инженер на связи", systemImage: "waveform").foregroundStyle(.green)
        } else {
            Label("Готов к работе", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

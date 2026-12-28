import AVFoundation

@MainActor
struct EngineerAudioSession {
    let outputPorts: () -> [AVAudioSession.Port]
    let activate: () throws -> Void
    let deactivate: () -> Void
    var preparesSpeech = false
    var bluetoothIDs: () -> [String] = {
        AVAudioSession.sharedInstance().currentRoute.outputs.filter { EngineerSettings.isBluetooth($0.portType) }.map(\.uid)
    }
    var makeUtterance: (EngineerSettings, String) -> AVSpeechUtterance? = { $0.utterance($1) }

    #if DEBUG && targetEnvironment(simulator)
    // Paired simulator runs follow the normal control and timing path without opening an audio device.
    var suppressSpeech = false
    static var silentWatchTest: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--watch-silent") && (arguments.contains("--watch-test") || arguments.contains("--simulate-grid"))
    }

    static let silent = Self(outputPorts: { [.headphones] }, activate: {}, deactivate: {}, bluetoothIDs: { [] },
                             makeUtterance: { _, _ in nil }, suppressSpeech: true)
    #endif

    static let live = Self(outputPorts: {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    }, activate: {
        let session = AVAudioSession.sharedInstance()
        // Ducking for an entire race would silence other apps between announcements.
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)
    }, deactivate: {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }, preparesSpeech: true)
}

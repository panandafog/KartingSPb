import KartingCore
import Foundation

extension LiveTimingEndpoint {
    static var apex: Self {
        var request = URLRequest(url: ApexLiveState.socket, timeoutInterval: 15)
        request.setValue(ApexLiveState.origin, forHTTPHeaderField: "Origin")
        return Self(request: request, subscription: nil)
    }
}

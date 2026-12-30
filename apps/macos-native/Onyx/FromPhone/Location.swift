// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Where this device is, for the AI. Nothing is read or sent unless you switched it on for this device. The PC's side is phone/where.py.
import CoreLocation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// What this device is called in sentences such as "on this iPad".
@MainActor enum ThisDevice {
    #if os(macOS)
    static let name = "Mac"
    #else
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    static let name = isPad ? "iPad" : "iPhone"
    #endif
}

@MainActor @Observable final class Whereabouts: NSObject, @preconcurrency CLLocationManagerDelegate {
    private static let key = "shareLocation"
    private(set) var on = UserDefaults.standard.bool(forKey: key)
    private(set) var allowed = CLAuthorizationStatus.notDetermined
    @ObservationIgnored private let id: String
    @ObservationIgnored private let send: (JSON) -> Void
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var waiting: [CheckedContinuation<CLLocation?, Never>] = []
    @ObservationIgnored private var patience: Task<Void, Never>?
    @ObservationIgnored private var named: (at: CLLocation, place: String)?

    init(id: String, send: @escaping (JSON) -> Void) {
        self.id = id; self.send = send
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        allowed = manager.authorizationStatus
    }

    private var may: Bool {
        #if os(macOS)
        allowed == .authorizedAlways
        #else
        allowed == .authorizedAlways || allowed == .authorizedWhenInUse
        #endif
    }
    /// The switch is on, but iOS or macOS does not let Onyx see the location.
    var refused: Bool { on && (allowed == .denied || allowed == .restricted) }

    func set(_ now: Bool) {
        on = now
        UserDefaults.standard.set(now, forKey: Self.key)
        if now, allowed == .notDetermined { manager.requestWhenInUseAuthorization() }
        tell()
    }

    /// Says whether the PC may ask; after every new connection too.
    func tell() {
        var message: JSON = ["op": "where", "id": id, "on": on && may]
        #if os(macOS)
        message["name"] = Host.current().localizedName ?? "Mac"
        #else
        message["name"] = ThisDevice.name
        #endif
        send(message)
    }

    /// The PC asks because the AI needs it; or, without `ask`, a message was just sent and this device may be locked before the AI gets to it.
    func answer(_ ask: String? = nil) {
        guard on, may else { return }
        Task {
            var message: JSON = ["op": "here"]
            message["ask"] = ask
            if let here = await fix() {
                message["lat"] = here.coordinate.latitude; message["lon"] = here.coordinate.longitude
                message["accuracy"] = max(0, here.horizontalAccuracy); message["at"] = here.timestamp.timeIntervalSince1970
                message["place"] = await place(here)
            } else {
                guard ask != nil else { return }
                message["problem"] = "this \(ThisDevice.name) found no position"
            }
            if on { send(message) }
        }
    }

    private func fix() async -> CLLocation? {
        if let last = manager.location, last.timestamp.timeIntervalSinceNow > -30 { return last }
        return await withCheckedContinuation { next in
            waiting.append(next)
            guard waiting.count == 1 else { return }
            manager.requestLocation()
            patience = Task { [weak self] in
                try? await Task.sleep(for: .seconds(9))
                if !Task.isCancelled { self?.found(nil) }
            }
        }
    }

    private func found(_ here: CLLocation?) {
        patience?.cancel()
        let recent = manager.location.flatMap { $0.timestamp.timeIntervalSinceNow > -600 ? $0 : nil }
        let all = waiting
        waiting = []
        all.forEach { $0.resume(returning: here ?? recent) }
    }

    /// The address, from Apple. Asked again only after moving, because Apple limits how often.
    private func place(_ here: CLLocation) async -> String {
        if let named, named.at.distance(from: here) < 60 { return named.place }
        guard let mark = try? await CLGeocoder().reverseGeocodeLocation(here).first else { return "" }
        var parts: [String] = []
        for part in [mark.name, mark.subLocality, mark.locality, mark.administrativeArea, mark.country].compactMap({ $0 }) where !parts.contains(part) { parts.append(part) }
        let place = parts.joined(separator: ", ")
        named = (here, place)
        return place
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { if let last = locations.last { found(last) } }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { found(nil) }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard allowed != manager.authorizationStatus else { return }
        allowed = manager.authorizationStatus
        tell()
    }
}

/// The switch in the settings.
struct LocationSection: View {
    @Environment(Store.self) private var store

    var body: some View {
        Section {
            Toggle("Share this \(ThisDevice.name)'s location", isOn: Binding { store.places.on } set: { store.places.set($0) })
            if store.places.refused {
                Button("Allow it in Settings") {
                    #if os(macOS)
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    #else
                    UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
                    #endif
                }
            }
        } header: { Text("Location") } footer: {
            Text("The AI can look up where you are when a question needs it, such as the weather or places nearby. The position goes to your PC when you send a message or the AI asks. The PC forgets it after six hours, but what the AI looked up stays in that chat.")
                #if os(macOS)
                .font(.callout).foregroundStyle(.secondary)
                #endif
        }
    }
}

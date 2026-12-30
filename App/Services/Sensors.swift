import CoreLocation
import CoreMotion
import Foundation
import RunCore

/// 走行中の測位。画面ロック中も続ける（CLBackgroundActivitySession）
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?
    var onSample: ((LocationSample) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    func requestAuthorization() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    /// 前面にいる間に始める（後ろに回ってからでは始められない）。二度呼んでもよい
    func start() {
        guard backgroundSession == nil else { return }
        requestAuthorization()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        backgroundSession = CLBackgroundActivitySession()
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let samples = locations.map {
            LocationSample(timestamp: $0.timestamp, latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
                           altitude: $0.verticalAccuracy >= 0 ? $0.altitude : nil, horizontalAccuracy: $0.horizontalAccuracy, speed: $0.speed)
        }
        Task { @MainActor in samples.forEach { self.onSample?($0) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// 気圧計の相対高度（m）。登り下りと勾配に使う。シミュレータなど気圧計がなければ何もしない
@MainActor
final class AltitudeService {
    private let altimeter = CMAltimeter()
    var onAltitude: ((Double) -> Void)?

    func start() {
        guard CMAltimeter.isRelativeAltitudeAvailable() else { return }
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let m = data?.relativeAltitude.doubleValue else { return }
            MainActor.assumeIsolated { self?.onAltitude?(m) }
        }
    }

    func stop() { altimeter.stopRelativeAltitudeUpdates() }
}

/// ピッチ（歩/分）
@MainActor
final class CadenceService {
    private let pedometer = CMPedometer()
    var onCadence: ((Double) -> Void)?

    func start(from date: Date) {
        guard CMPedometer.isCadenceAvailable() else { return }
        pedometer.startUpdates(from: date) { [weak self] data, _ in
            guard let spsNumber = data?.currentCadence else { return }
            let spm = spsNumber.doubleValue * 60
            Task { @MainActor in self?.onCadence?(spm) }
        }
    }

    func stop() { pedometer.stopUpdates() }
}

/// 走りに出る前に、位置の許可だけを先に求める
@MainActor
enum LocationPermission {
    private static let manager = CLLocationManager()
    /// 最後に分かっている位置（天気を取るのに使う。走る前でも許可があれば入っている）
    static var lastLocation: CLLocation? { manager.location }

    static func request() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }
}

import Foundation
import RunCore

/// いまの天気（Open-Meteo。キー不要、個人の非商用利用。CC BY 4.0）。コーチに気温や風を渡すために、走り始めに1回だけ取る
public struct WeatherClient: Sendable {
    let http: HTTPClient
    public init(http: HTTPClient = URLSessionHTTPClient()) { self.http = http }

    public func current(latitude: Double, longitude: Double, timeout: TimeInterval = 6) async throws -> String? {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: String(format: "%.2f", latitude)),
            .init(name: "longitude", value: String(format: "%.2f", longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code"),
            .init(name: "wind_speed_unit", value: "ms"),
        ]
        let (data, _) = try await http.send(AppHTTP.request(c.url!, timeout: timeout))
        return Self.parse(data)
    }

    static func parse(_ data: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let cur = o["current"] as? [String: Any] else { return nil }
        func n(_ k: String) -> Double? { (cur[k] as? NSNumber)?.doubleValue }
        return WeatherText.describe(temperature: n("temperature_2m"), apparent: n("apparent_temperature"), humidity: n("relative_humidity_2m"),
                                    wind: n("wind_speed_10m"), code: (cur["weather_code"] as? NSNumber)?.intValue)
    }
}

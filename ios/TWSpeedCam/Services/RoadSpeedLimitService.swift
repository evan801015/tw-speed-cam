import Foundation

struct RoadSpeedInfo: Equatable {
    let roadName: String?
    let speedLimitKmh: Int?
    let isElevatedRoad: Bool
}

/// 透過免費的 OpenStreetMap Overpass API 查詢車輛當下所在路段的「路名」與官方標註「速限 (maxspeed)」。
/// - 內建 150 公尺移動距離與 12 秒節流、本機網格快取、雙節點自動備援與 6 秒逾時保護。
/// - 依目前路層（高架 vs 平面）對重疊道路加權評分（例如同座標同時有市民高架 80 與平面 50 時精準挑選）。
/// - 查不到速限時回傳 nil（絕不亂猜假速限），離線或隧道內靜默忽略不影響測速預警。
actor RoadSpeedLimitService {
    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
    ]

    private var lastQueryLat: Double?
    private var lastQueryLng: Double?
    private var lastQueryLevel: RoadLevel?
    private var lastQueryTime: Date = .distantPast
    private var inFlight: Bool = false
    private var cache: [String: RoadSpeedInfo] = [:]

    private let minMoveMeters: Double = 150.0
    private let minIntervalSeconds: TimeInterval = 12.0

    func lookupIfNeeded(
        lat: Double,
        lng: Double,
        preferredLevel: RoadLevel,
        force: Bool = false
    ) async -> RoadSpeedInfo? {
        let levelBucket: RoadLevel = (preferredLevel == .elevated) ? .elevated : .surface
        let cacheKey = String(format: "%.3f_%.3f_%@", lat, lng, levelBucket.rawValue)

        if let cached = cache[cacheKey] {
            lastQueryLat = lat
            lastQueryLng = lng
            lastQueryLevel = levelBucket
            return cached
        }

        let now = Date()
        if !force {
            if inFlight { return nil }
            let levelChanged = (lastQueryLevel != nil && lastQueryLevel != levelBucket)
            if !levelChanged {
                let elapsed = now.timeIntervalSince(lastQueryTime)
                if elapsed < minIntervalSeconds { return nil }
                if let pLat = lastQueryLat, let pLng = lastQueryLng {
                    let moved = Self.haversineMeters(lat1: pLat, lng1: pLng, lat2: lat, lng2: lng)
                    if moved < minMoveMeters { return nil }
                }
            }
        }

        inFlight = true
        lastQueryTime = now
        lastQueryLat = lat
        lastQueryLng = lng
        lastQueryLevel = levelBucket
        defer { inFlight = false }

        let query = String(
            format: "[out:json][timeout:6];way(around:35,%.6f,%.6f)[\"highway\"];out tags;",
            lat, lng
        )
        guard let bodyStr = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let bodyData = "data=\(bodyStr)".data(using: .utf8) else {
            return nil
        }

        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 6.5)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("TWSpeedCam/1.0 (Personal iOS App)", forHTTPHeaderField: "User-Agent")
            req.httpBody = bodyData

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    continue
                }
                if let info = Self.parseBestRoad(from: data, preferElevated: levelBucket == .elevated) {
                    if cache.count > 400 { cache.removeAll() }
                    cache[cacheKey] = info
                    return info
                }
                return nil
            } catch {
                continue
            }
        }
        return nil
    }

    // MARK: - OSM Way Scoring & Maxspeed Parsing

    private struct OverpassResponse: Decodable {
        let elements: [Element]
        struct Element: Decodable {
            let tags: [String: String]?
        }
    }

    private static let excludedHighways: Set<String> = [
        "footway", "cycleway", "steps", "path", "pedestrian", "service", "track", "bridleway", "corridor", "construction", "proposed"
    ]

    private static func parseBestRoad(from data: Data, preferElevated: Bool) -> RoadSpeedInfo? {
        guard let decoded = try? JSONDecoder().decode(OverpassResponse.self, from: data) else { return nil }

        var bestScore = Int.min
        var bestInfo: RoadSpeedInfo?

        for el in decoded.elements {
            guard let tags = el.tags, let hw = tags["highway"], !excludedHighways.contains(hw) else { continue }

            let isBridge = (tags["bridge"] == "yes" || tags["bridge"] == "viaduct")
            let layerVal = Int(tags["layer"] ?? "0") ?? 0
            let isElevatedWay = isBridge || layerVal >= 1 || hw == "motorway" || hw == "trunk"
            let parsedSpeed = parseMaxspeed(tags["maxspeed"])
            let rawName = tags["name"] ?? tags["ref"]

            var score = 0
            // 路層匹配最高權重（同座標有市民高架 80 與平面 50 時精準對應）
            if preferElevated {
                if isElevatedWay { score += 50 }
                if hw == "motorway" || hw == "trunk" { score += 25 }
                if hw.hasSuffix("_link") { score -= 12 }
            } else {
                if !isElevatedWay { score += 50 }
                if hw == "primary" || hw == "secondary" || hw == "tertiary" { score += 18 }
                if hw == "motorway" || hw == "trunk" { score -= 25 }
            }

            if parsedSpeed != nil { score += 22 }
            if let n = rawName, !n.isEmpty { score += 10 }

            if score > bestScore {
                bestScore = score
                bestInfo = RoadSpeedInfo(
                    roadName: rawName,
                    speedLimitKmh: parsedSpeed,
                    isElevatedRoad: isElevatedWay
                )
            }
        }

        return bestInfo
    }

    private static func parseMaxspeed(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.uppercased().contains("TW:URBAN") { return 50 }
        if raw.uppercased().contains("TW:RURAL") { return 60 }
        // 抓數字（支援 "80", "100", "70 km/h"）
        let digits = raw.prefix { $0.isNumber }
        if let val = Int(digits), (20...120).contains(val) {
            return val
        }
        return nil
    }

    private static func haversineMeters(lat1: Double, lng1: Double, lat2: Double, lng2: Double) -> Double {
        let R = 6_371_000.0
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLng = (lng2 - lng1) * .pi / 180.0
        let a = sin(dLat / 2) * sin(dLat / 2) +
                cos(lat1 * .pi / 180.0) * cos(lat2 * .pi / 180.0) *
                sin(dLng / 2) * sin(dLng / 2)
        return R * 2.0 * atan2(sqrt(a), sqrt(1.0 - a))
    }
}

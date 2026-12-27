import Foundation
import SwiftUI

enum CameraType: String, Codable, CaseIterable {
    case speed
    case techEnforcement = "tech_enforcement"
    case sectionSpeed = "section_speed"
    case redLight = "red_light"
    case mobileLaser = "mobile_laser"
    case parkingTech = "parking_tech"

    var displayName: String {
        switch self {
        case .speed: return "固定測速"
        case .techEnforcement: return "科技執法"
        case .sectionSpeed: return "區間測速"
        case .redLight: return "闖紅燈照相"
        case .mobileLaser: return "移動／雷射熱點"
        case .parkingTech: return "違停科技執法"
        }
    }

    var badgeColor: Color {
        switch self {
        case .speed: return Color(red: 0.94, green: 0.27, blue: 0.27)
        case .techEnforcement: return Color(red: 0.66, green: 0.33, blue: 0.97)
        case .sectionSpeed: return Color(red: 0.98, green: 0.45, blue: 0.09)
        case .redLight: return Color(red: 0.93, green: 0.28, blue: 0.60)
        case .mobileLaser: return Color(red: 0.85, green: 0.60, blue: 0.04)
        case .parkingTech: return Color(red: 0.03, green: 0.57, blue: 0.70)
        }
    }
}

enum RoadLevel: String, Codable {
    case elevated
    case surface
    case tunnel
    case bridge
    case ramp

    var displayName: String {
        switch self {
        case .elevated: return "高架／快速／國道"
        case .surface: return "平面道路"
        case .tunnel: return "隧道／地下道"
        case .bridge: return "橋樑"
        case .ramp: return "交流道／匝道"
        }
    }
}

enum RoadMode: String, Codable, CaseIterable {
    case auto
    case elevated
    case surface

    var shortLabel: String {
        switch self {
        case .auto: return "自動"
        case .elevated: return "高架"
        case .surface: return "平面"
        }
    }

    var voiceName: String {
        switch self {
        case .auto: return "自動偵測模式"
        case .elevated: return "高架快速模式"
        case .surface: return "平面道路模式"
        }
    }
}

struct CameraPoint: Codable, Identifiable, Equatable {
    let id: String
    let type: CameraType
    let roadLevel: RoadLevel?
    let city: String
    let district: String
    let address: String
    let lat: Double
    let lng: Double
    let groundElevation: Double?
    let altitude: Double?
    let endLat: Double?
    let endLng: Double?
    let direction: String
    let bearings: [Double]
    let speedLimit: Int?
    let items: [String]
    let sources: [String]?

    var resolvedRoadLevel: RoadLevel {
        roadLevel ?? .surface
    }
}

struct CameraDatabasePayload: Codable {
    let version: String
    let generatedAt: String
    let totalCount: Int
    let cameras: [CameraPoint]
}

struct CameraVersionMeta: Codable {
    let version: String
    let generatedAt: String
    let totalCount: Int
}

struct PersonalOverrides: Codable {
    var ignoredIds: [String] = []
    var customCameras: [CameraPoint] = []
}

struct AppSettings: Codable {
    var voiceEnabled: Bool = true
    var chimeEnabled: Bool = true
    var quietUnderLimit: Bool = false
    var mobileLaserEnabled: Bool = true
    var parkingTechEnabled: Bool = false
    var autoRevertManualMode: Bool = true
    var roadSpeedLimitEnabled: Bool = true
    var autoUpdateEnabled: Bool = true
    var distanceMultiplier: Double = 1.0
    var speedTolerance: Int = 5
    var otaDatabaseUrl: String = ""
}

struct ActiveAlert: Equatable {
    let camera: CameraPoint
    let distanceMeters: Double
    let maxRadiusMeters: Double
    let isOverspeed: Bool
}

struct SectionTrackState {
    let camera: CameraPoint
    let startTime: Date
    var traveledMeters: Double
    var lastLat: Double
    var lastLng: Double
    var averageSpeedKmh: Int = 0
    var remainingMeters: Double = 0
}

struct TelemetrySnapshot {
    let lat: Double
    let lng: Double
    let speedKmh: Double
    let heading: Double?
    let altitude: Double?
    let verticalAccuracy: Double?
    let horizontalAccuracy: Double
    let timestamp: Date
}

enum SimScenario: String, CaseIterable, Identifiable {
    case elevatedVsSurface = "elevated_vs_surface"
    case freeway = "freeway"
    case cityTech = "city_tech"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .elevatedVsSurface: return "1. 台北高架 vs 平面混合實測"
        case .freeway: return "2. 國道一號高速測速模擬"
        case .cityTech: return "3. 市區路口科技執法巡航"
        }
    }

    var subtitle: String {
        switch self {
        case .elevatedVsSurface: return "測試高架／平面混疊路段，點右側「高架／平面」快切鍵即時驗證過濾"
        case .freeway: return "以 115 km/h 模擬國道一號行駛，測試 1,000 公尺動態預警與壓低音樂語音"
        case .cityTech: return "模擬市區 55 km/h 經過科技執法路口，測試中文播報取締項目"
        }
    }
}

import UIKit
import SwiftUI
import SatelliteForecast
import SatelliteKit

/// The same pass events and whole-second times are used by the chart and planetarium.
struct PassAnnotation: Identifiable {
    let id: Int
    let position: Pass.DatePosition
    let text: String

    static func events(for pass: Pass, includeHorizon: Bool = false) -> [Self] {
        let formatter = SkyChartUtils.labelDateFormatter
        func time(_ position: Pass.DatePosition) -> String {
            let date = Date(julianDate: position.julianDate)
            return formatter.string(from: Date(timeIntervalSince1970: floor(date.timeIntervalSince1970)))
        }
        let highest = NSLocalizedString("PassAlarmSettingsModalView.timingCell.transit", bundle: .module,
            value: "Highest point", comment: "Highest point of a satellite pass")
        var events = pass.illumination.changes.enumerated().map { index, change in
            Self(id: index, position: change.datePosition,
                text: SkyChartPassLabel<PassLabelModifier, Text>.textForIlluminationChange(change, dateFormatter: formatter))
        }
        let elevation = SkyChartUtils.labelAngleFormatter.string(from: NSNumber(value: pass.culmination.elev)) ?? ""
        events.append(Self(id: -1, position: pass.culmination,
            text: "\(highest) · \(elevation)°\n\(time(pass.culmination))"))
        if includeHorizon {
            events.append(Self(id: -2, position: pass.rise, text: "↑ \(time(pass.rise))"))
            events.append(Self(id: -3, position: pass.set, text: "↓ \(time(pass.set))"))
        }
        return events
    }

    static func font(detailed: Bool = false) -> UIFont {
        let size = UIFont.preferredFont(forTextStyle: detailed ? .caption1 : .caption2).pointSize
        return .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    func size(font: UIFont) -> CGSize {
        let text = (text as NSString).boundingRect(with: CGSize(width: 164, height: 160),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
        return CGSize(width: ceil(text.width) + 16, height: ceil(text.height) + 12)
    }
}

/// Places complete annotation boxes beside their anchors, never across the orbit.
/// Screen-space geometry works for both the polar chart and a moving 3D camera.
struct PassAnnotationLayout {
    struct Segment {
        let start: CGPoint
        let end: CGPoint
    }
    struct Placement: Identifiable {
        let id: Int
        let anchor: CGPoint
        let rect: CGRect
    }
    let bounds: CGRect
    var occupied: [CGRect] = []
    var path: [Segment] = []
    var circular: Bool = false

    mutating func place(id: Int, size: CGSize, near anchor: CGPoint) -> Placement? {
        guard anchor.x.isFinite, anchor.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        func fits(_ rect: CGRect) -> Bool {
            let clearance = rect.insetBy(dx: -6, dy: -5)
            guard bounds.contains(clearance), !occupied.contains(where: { $0.intersects(clearance) }) else { return false }
            if circular {
                let radius = min(bounds.width, bounds.height) / 2
                let corners = [CGPoint(x: clearance.minX, y: clearance.minY), CGPoint(x: clearance.maxX, y: clearance.minY),
                    CGPoint(x: clearance.minX, y: clearance.maxY), CGPoint(x: clearance.maxX, y: clearance.maxY)]
                guard corners.allSatisfy({ hypot($0.x - bounds.midX, $0.y - bounds.midY) < radius }) else { return false }
            }
            return !path.contains(where: { Self.intersects($0, rect: clearance) })
        }
        let x = size.width / 2 + 16, y = size.height / 2 + 16
        for extra: CGFloat in [0, 20, 44, 72, 104] {
            let offsets = [CGPoint(x: 0, y: -y - extra), CGPoint(x: 0, y: y + extra),
                CGPoint(x: x + extra, y: 0), CGPoint(x: -x - extra, y: 0),
                CGPoint(x: x + extra, y: -y - extra), CGPoint(x: -x - extra, y: -y - extra),
                CGPoint(x: x + extra, y: y + extra), CGPoint(x: -x - extra, y: y + extra)]
            for offset in offsets {
                let rect = CGRect(x: anchor.x + offset.x - size.width / 2,
                    y: anchor.y + offset.y - size.height / 2, width: size.width, height: size.height)
                if fits(rect) {
                    occupied.append(rect.insetBy(dx: -6, dy: -5))
                    return Placement(id: id, anchor: anchor, rect: rect)
                }
            }
        }
        // A curved orbit and nearby event can block every radial candidate while
        // leaving usable space between them. Search the remaining canvas before hiding.
        var best: CGRect?
        var distance = CGFloat.infinity
        let lastX = bounds.maxX - size.width - 6, lastY = bounds.maxY - size.height - 5
        if lastX >= bounds.minX + 6, lastY >= bounds.minY + 5 {
            for y in stride(from: bounds.minY + 5, through: lastY, by: 12) {
                for x in stride(from: bounds.minX + 6, through: lastX, by: 12) {
                    let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                    let score = hypot(rect.midX - anchor.x, rect.midY - anchor.y)
                    if score < distance, fits(rect) { best = rect; distance = score }
                }
            }
        }
        guard let best else { return nil }
        occupied.append(best.insetBy(dx: -6, dy: -5))
        return Placement(id: id, anchor: anchor, rect: best)
    }

    /// Slab clipping catches crossings even when both endpoints are outside the box.
    static func intersects(_ segment: Segment, rect: CGRect) -> Bool {
        var lower: CGFloat = 0, upper: CGFloat = 1
        for (origin, delta, minimum, maximum) in [
            (segment.start.x, segment.end.x - segment.start.x, rect.minX, rect.maxX),
            (segment.start.y, segment.end.y - segment.start.y, rect.minY, rect.maxY)] {
            if abs(delta) < 0.000001 {
                if origin < minimum || origin > maximum { return false }
            } else {
                let a = (minimum - origin) / delta, b = (maximum - origin) / delta
                lower = max(lower, min(a, b)); upper = min(upper, max(a, b))
                if lower > upper { return false }
            }
        }
        return true
    }
}

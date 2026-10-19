//
//  SkyChartDynamicIndicator.swift
//  SkyChartDynamicIndicator
//
//  Created by Ben Lu on 7/28/21.
//

import Combine
import SwiftUI
import SatelliteForecast
@preconcurrency import SatelliteKit

struct SkyChartDynamicIndicatorState: Equatable {
    let satelliteInfo: SatelliteInfo
    let pass: Pass
    let observer: LatLonAlt
    let julianDateOffset: Double
}

/// A dynamic label describing the position of the passing satellite.
/// It is only visible when the satellite is currently above horizon.
struct SkyChartDynamicIndicator: View {
    var state: SkyChartDynamicIndicatorState
    var labelExclusionZones: (CGRect) -> [CGRect] = { _ in [] }
    var passPath: (CGRect) -> [PassAnnotationLayout.Segment] = { _ in [] }

    @State var snapshotPairAtReferenceDate: SnapshotsAroundPass?

    @State var refreshTimer = Timer.publish(
        every: 0.2,
        on: .main,
        in: .common
    )
    .autoconnect()
    .map(\.julianDate)

    @Environment(\.colorScheme) var colorScheme

    static let labelDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("H:mm:ss")
        return formatter
    }()

    static let labelAngleFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    @ViewBuilder var currentPositionIndicator: some View {
        if let snapshotPair = snapshotPairAtReferenceDate {
            SkyChartSatelliteIndicator(
                state: SkyChartSatelliteIndicatorState(
                    coordinate: snapshotPair.first.position
                )
            )
        }
    }

    @ViewBuilder var currentPositionLabel: some View {
        if let snapshotPair = snapshotPairAtReferenceDate {
            GeometryReader { geometry in
                let rect = geometry.frame(in: .local)

                let snapshot = snapshotPair.first
                let annotation = PassAnnotation(id: -10, position: .init(julianDate: snapshot.julianDate,
                    azim: snapshot.position.azim, elev: snapshot.position.elev), text: """
                    ∠\(Self.labelAngleFormatter.string(from: NSNumber(value: snapshot.position.elev))!)°
                    \(Self.labelDateFormatter.string(from: Date(julianDate: snapshot.julianDate)))
                    """)
                let font = PassAnnotation.font()
                let anchor = SkyChartUtils.point(at: AziEle(snapshot.position.azim, snapshot.position.elev), rect: rect)
                if min(rect.width, rect.height) >= 280,
                   let placement = placement(for: annotation, anchor: anchor, rect: rect, font: font) {
                    Path { path in
                        path.move(to: anchor)
                        path.addLine(to: CGPoint(x: placement.rect.midX, y: placement.rect.midY))
                    }.stroke(AppTheme.accent, lineWidth: 0.75)
                    Text(verbatim: annotation.text)
                        .font(Font(font)).multilineTextAlignment(.center)
                        .foregroundStyle(snapshot.isIlluminated ? AppTheme.background : AppTheme.text)
                        .frame(width: placement.rect.width, height: placement.rect.height)
                        .background(snapshot.isIlluminated ? AppTheme.accent : AppTheme.surface,
                            in: RoundedRectangle(cornerRadius: 8))
                        .position(x: placement.rect.midX, y: placement.rect.midY)
                }
            }
        }
    }

    private func placement(for annotation: PassAnnotation, anchor: CGPoint, rect: CGRect, font: UIFont) -> PassAnnotationLayout.Placement? {
        var layout = PassAnnotationLayout(bounds: rect.insetBy(dx: 4, dy: 4),
            occupied: labelExclusionZones(rect), path: passPath(rect), circular: true)
        return layout.place(id: annotation.id, size: annotation.size(font: font), near: anchor)
    }

    var body: some View {
        currentPositionLabel
            .overlay(currentPositionIndicator)
            .onReceive(refreshTimer) { realJulianDate in
                let julianDate = realJulianDate + state.julianDateOffset
                if (state.pass.rise.julianDate..<state.pass.set.julianDate).contains(julianDate) {
                    do {
                        snapshotPairAtReferenceDate = SnapshotsAroundPass(
                            first: try state.satelliteInfo.generateSnapshot(
                                julianDate: julianDate,
                                observer: state.observer
                            ),
                            second: try state.satelliteInfo.generateSnapshot(
                                julianDate: julianDate + TimeConstants.sec2day * 1,
                                observer: state.observer
                            )
                        )
                    } catch {
                        snapshotPairAtReferenceDate = nil
                    }
                } else {
                    snapshotPairAtReferenceDate = nil
                }
            }
    }
}

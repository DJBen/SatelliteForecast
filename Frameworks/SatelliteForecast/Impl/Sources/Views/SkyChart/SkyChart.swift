import Combine
//
//  SkyChart.swift
//  SatelliteForecastImpl
//
//  Created by Ben Lu on 5/30/21.
//

import SwiftUI
import SwiftUIVisualEffects
@preconcurrency import SatelliteKit
import SatelliteForecast
import StarryNight
import BTree
import CoreMotion
import SolarSystem

/// A state used in a single sky chart view
public struct SkyChartViewState: Equatable {
    /// The julian date offset between the julian date in display and the actual julian date.
    /// This property is being used by the dynamic label
    public var julianDateOffset: Double = 0
    public var resources: SkyChartResources = .init()
    public var backgroundSky: BackgroundSkyResources = .init()
    public var elementsPropagatorResources: ElementsPropagatorResources = .init()

    public init(
        julianDateOffset: Double = 0,
        resources: SkyChartResources = .init(),
        backgroundSky: BackgroundSkyResources = .init(),
        elementsPropagatorResources: ElementsPropagatorResources = .init()
    ) {
        self.julianDateOffset = julianDateOffset
        self.resources = resources
        self.backgroundSky = backgroundSky
        self.elementsPropagatorResources = elementsPropagatorResources
    }
}

public struct SkyChart<ConstellationLabel: View, BackgroundAnnotationView: View>: View {
    @State var viewModel: SkyChartModel
    let context: SkyChartContext<ConstellationLabel, BackgroundAnnotationView>
    let backgroundSkyViewFactory: ViewFactory<BackgroundSkyViewContext<ConstellationLabel, BackgroundAnnotationView>, BackgroundSkyView<ConstellationLabel, BackgroundAnnotationView>>

    @State private var contentSize: CGSize = .zero

    @State var refreshTimer = Timer.publish(
        every: 10,
        on: .main,
        in: .common
    )
    .autoconnect()
    .map(\.julianDate)

    @State var backgroundSkyJulianDateKey: Double?

    @Environment(\.colorScheme) var colorScheme

    private func propagateBackgroundSkyJulianDateKey(_ julianDate: Double) {
        if (context.passSnapshots.pass.rise.julianDate..<context.passSnapshots.pass.set.julianDate).contains(julianDate) {
            backgroundSkyJulianDateKey = julianDate.roundJulianDate(.toMins(1))
            return
        }
        backgroundSkyJulianDateKey = context.passSnapshots.pass.rise.julianDate.roundJulianDate(.toMins(1))
    }
    public init(
        viewModel: SkyChartModel,
        context: SkyChartContext<ConstellationLabel, BackgroundAnnotationView>,
        backgroundSkyViewFactory: ViewFactory<BackgroundSkyViewContext<ConstellationLabel, BackgroundAnnotationView>, BackgroundSkyView<ConstellationLabel, BackgroundAnnotationView>>
    ) {
        self.viewModel = viewModel
        self.context = context
        self.backgroundSkyViewFactory = backgroundSkyViewFactory
    }

    private func orbitSegments(in rect: CGRect) -> [PassAnnotationLayout.Segment] {
        let points = context.passSnapshots.snapshots.map {
            SkyChartUtils.point(at: AziEle($0.position.azim, $0.position.elev), rect: rect)
        }
        return zip(points, points.dropFirst()).map { PassAnnotationLayout.Segment(start: $0, end: $1) }
    }

    private func planetLabelObstacles(in rect: CGRect) -> [CGRect] {
        let date = backgroundSkyJulianDateKey ?? context.passSnapshots.pass.rise.julianDate.roundJulianDate(.toMins(1))
        let sun = SkyChartAtmosphere.sun(observer: context.observer, julianDate: date)
        return context.configs.backgroundSkyConfigs.visibleBodies.compactMap { body in
            guard body.visible(sunElevation: sun.elev) else { return nil }
            let coordinate = body == .moon ? MoonAppearance.coordinate(julianDate: date, observer: context.observer)
                : azel(time: Date(julianDate: date), site: LatLon(context.observer), cele: RADec(body.eci(julianDay: date)))
            guard coordinate.elev >= 0 else { return nil }
            let center = SkyChartUtils.point(at: coordinate, rect: rect)
            let bodyView = PlanetaryBodyView(planetaryBody: body,
                label: context.configs.backgroundSkyConfigs.bodySymbol,
                magFunction: context.configs.backgroundSkyConfigs.starMagToDisplayRadiusMappingFunction,
                referenceDate: date, observer: context.observer, sunElevation: sun.elev)
            return bodyView.labelExclusionRect(at: center, in: rect)
        }
    }

    func passAnnotationPlacements(in rect: CGRect) -> [PassAnnotationLayout.Placement] {
        guard min(rect.width, rect.height) >= 280 else { return [] }
        var layout = PassAnnotationLayout(bounds: rect.insetBy(dx: 4, dy: 4),
            occupied: planetLabelObstacles(in: rect), path: orbitSegments(in: rect), circular: true)
        let font = PassAnnotation.font(detailed: context.configs.showPassInfoLabels)
        return PassAnnotation.events(for: context.passSnapshots.pass, includeHorizon: context.configs.showPassInfoLabels)
            .compactMap { event in
                guard event.position.elev >= 0 || event.id < -1 else { return nil }
                let anchor = SkyChartUtils.point(at: AziEle(event.position.azim, event.position.elev), rect: rect)
                return layout.place(id: event.id, size: event.size(font: font), near: anchor)
            }
    }

    /// Pass events reserve their boxes before the background's star/constellation labels.
    private var passInfoLabels: some View {
        GeometryReader { geometry in
            let rect = geometry.frame(in: .local)
            let events = PassAnnotation.events(for: context.passSnapshots.pass, includeHorizon: context.configs.showPassInfoLabels)
            let font = PassAnnotation.font(detailed: context.configs.showPassInfoLabels)
            ForEach(passAnnotationPlacements(in: rect)) { placement in
                if let event = events.first(where: { $0.id == placement.id }) {
                    Path { path in
                        path.move(to: placement.anchor)
                        path.addLine(to: CGPoint(x: placement.rect.midX, y: placement.rect.midY))
                    }
                    .stroke(AppTheme.muted.opacity(0.75), lineWidth: 0.75)
                    Circle().fill(AppTheme.accent).frame(width: 4, height: 4).position(placement.anchor)
                    Text(verbatim: event.text)
                        .font(Font(font))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(AppTheme.text)
                        .frame(width: placement.rect.width, height: placement.rect.height)
                        .background(AppTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 8))
                        .position(x: placement.rect.midX, y: placement.rect.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var rasterizedSatellitePath: UIImage? {
        switch context.quality {
        case .detailed:
            return viewModel.state.resources.detailedSatellitePaths[SkyPathKey(pass: context.passSnapshots.pass, isDark: colorScheme == .dark)]
        case .full:
            return viewModel.state.resources.rasterizedSatellitePaths[SkyPathKey(pass: context.passSnapshots.pass, isDark: colorScheme == .dark)]
        case .preview:
            return viewModel.state.resources.previewSatellitePaths[SkyPathKey(pass: context.passSnapshots.pass, isDark: colorScheme == .dark)]
        case .onboarding:
            return viewModel.state.resources.onboardingSatellitePaths[SkyPathKey(pass: context.passSnapshots.pass, isDark: colorScheme == .dark)]
        }
    }

    @ViewBuilder private var satellitePath: some View {
        GeometryReader { geometry in
            let rect = geometry.frame(in: .local)
            Group {
                if rect.size.width == 0 || rect.size.height == 0 {
                    Color.clear
                } else if let image = rasterizedSatellitePath {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: rect.width, height: rect.height, alignment: .center)
                } else {
                    Color.clear
                }
            }
            .modifier(SizeModifier())
            .onChange(of: colorScheme) { _, _ in
                guard contentSize.width > 0, contentSize.height > 0 else { return }
                viewModel.send(.requestRasterizedSatellitePath(
                    size: contentSize, quality: context.quality, passSnapshots: context.passSnapshots,
                    traitCollection: UITraitCollection(userInterfaceStyle: UIUserInterfaceStyle(colorScheme))))
            }
            .onPreferenceChange(SizePreferenceKey.self) { contentSize in

                guard !contentSize.width.isZero && !contentSize.height.isZero else {
                    return
                }

                self.contentSize = contentSize

                viewModel.send(
                    .requestRasterizedSatellitePath(
                        size: contentSize,
                        quality: context.quality,
                        passSnapshots: context.passSnapshots,
                        traitCollection: UITraitCollection(userInterfaceStyle: UIUserInterfaceStyle(colorScheme))
                    )
                )
            }
        }
    }

    @ViewBuilder var loadingIndicator: some View {
        if rasterizedSatellitePath == nil {
            ProgressView()
        }
    }

    public var body: some View {
        backgroundSkyViewFactory.view(
            BackgroundSkyViewContext(
                observer: context.observer,
                basicChartConfigs: context.configs.basicChartConfigs,
                configs: context.configs.backgroundSkyConfigs,
                quality: context.quality,
                starManager: context.starManager,
                constellationLabel: context.constellationLabel,
                annotationView: context.backgroundAnnotationView,
                starTapped: context.backgroundStarTapped,
                labelExclusionZones: { rect in
                    let samples = context.passSnapshots.snapshots.filter {
                        $0.julianDate >= context.passSnapshots.pass.rise.julianDate &&
                        $0.julianDate <= context.passSnapshots.pass.set.julianDate && $0.position.elev >= 0
                    }
                    let stride = max(1, samples.count / 80)
                    let pathZones = samples.enumerated().compactMap { index, sample -> CGRect? in
                        guard index % stride == 0 else { return nil }
                        let point = SkyChartUtils.point(at: AziEle(sample.position.azim, sample.position.elev), rect: rect)
                        return CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)
                    }
                    return pathZones + passAnnotationPlacements(in: rect).map { $0.rect.insetBy(dx: -6, dy: -5) }
                }
            )
        )
        .environment(\.backgroundSkyJulianDateKey, backgroundSkyJulianDateKey)
        .overlay(
            satellitePath.overlay(loadingIndicator)
            .clipShape(Circle())
            .allowsHitTesting(false)
        )
        .overlay(passInfoLabels)
        .overlay(
            SkyChartDynamicIndicator(
                state: SkyChartDynamicIndicatorState(
                    satelliteInfo: context.satelliteInfo,
                    pass: context.passSnapshots.pass,
                    observer: context.observer,
                    julianDateOffset: viewModel.state.julianDateOffset
                ),
                labelExclusionZones: { rect in
                    planetLabelObstacles(in: rect) + passAnnotationPlacements(in: rect).map(\.rect)
                },
                passPath: orbitSegments(in:)
            ).clipShape(Circle())
        )
        .onLoad {
            propagateBackgroundSkyJulianDateKey(context.julianDateProvider() + viewModel.state.julianDateOffset)
        }
        .onReceive(refreshTimer) { julianDate in
            propagateBackgroundSkyJulianDateKey(julianDate + viewModel.state.julianDateOffset)
        }
    }
}

public struct SkyChartContext<ConstellationLabel: View, BackgroundAnnotationView: View> {
    public let satelliteInfo: SatelliteInfo
    public let observer: LatLonAlt
    public let passSnapshots: PassSnapshots
    public let configs: SkyChartConfigs
    public let quality: ChartQuality
    public let starManager: AppStarCatalog
    public let julianDateProvider: () -> Double
    public let deviceMotion: Loadable<CMDeviceMotion, Error>
    @ViewBuilder public let constellationLabel: (String) -> ConstellationLabel
    @ViewBuilder public let backgroundAnnotationView: (@escaping (RADec) -> CGPoint) -> BackgroundAnnotationView
    public let backgroundStarTapped: (Star?) -> Void

    public init(
        satelliteInfo: SatelliteInfo,
        observer: LatLonAlt,
        passSnapshots: PassSnapshots,
        configs: SkyChartConfigs,
        quality: ChartQuality,
        starManager: AppStarCatalog,
        julianDateProvider: @escaping () -> Double,
        deviceMotion: Loadable<CMDeviceMotion, Error> = .notLoaded,
        @ViewBuilder constellationLabel: @escaping (String) -> ConstellationLabel,
        @ViewBuilder backgroundAnnotationView: @escaping (@escaping (RADec) -> CGPoint) -> BackgroundAnnotationView,
        backgroundStarTapped: @escaping (Star?) -> Void = { _ in }
    ) {
        self.satelliteInfo = satelliteInfo
        self.observer = observer
        self.passSnapshots = passSnapshots
        self.configs = configs
        self.quality = quality
        self.starManager = starManager
        self.julianDateProvider = julianDateProvider
        self.deviceMotion = deviceMotion
        self.constellationLabel = constellationLabel
        self.backgroundAnnotationView = backgroundAnnotationView
        self.backgroundStarTapped = backgroundStarTapped
    }
}

extension SkyChartContext where ConstellationLabel == EmptyView, BackgroundAnnotationView == EmptyView {
    public init(
        satelliteInfo: SatelliteInfo,
        observer: LatLonAlt,
        passSnapshots: PassSnapshots,
        configs: SkyChartConfigs,
        quality: ChartQuality,
        starManager: AppStarCatalog,
        julianDateProvider: @escaping () -> Double,
        deviceMotion: Loadable<CMDeviceMotion, Error> = .notLoaded,
        backgroundStarTapped: @escaping (Star?) -> Void = { _ in }
    ) {
        self.satelliteInfo = satelliteInfo
        self.observer = observer
        self.passSnapshots = passSnapshots
        self.configs = configs
        self.quality = quality
        self.starManager = starManager
        self.julianDateProvider = julianDateProvider
        self.deviceMotion = deviceMotion
        self.constellationLabel = { _ in EmptyView() }
        self.backgroundAnnotationView = { _ in EmptyView() }
        self.backgroundStarTapped = backgroundStarTapped
    }
}

extension SkyChartPassLabel {
    static func textForIlluminationChange(
        _ change: Pass.Illumination.Change,
        dateFormatter: DateFormatter
    ) -> String {
        // DateFormatter rounds sub-millisecond values up; the timeline's Date.FormatStyle
        // truncates them. Julian-date conversion can land just below a whole second.
        let date = Date(julianDate: change.datePosition.julianDate)
        let time = dateFormatter.string(from: Date(timeIntervalSince1970: floor(date.timeIntervalSince1970)))
        switch change {
        case .entersShadow:
            let format = NSLocalizedString(
                "SkyChartPassLabel.text.illuminationChange.entersShadow",
                tableName: nil,
                bundle: .module,
                value: """
                    Enters shadow
                    %@
                    """,
                comment: "The pass label format text of an illumination change: enters shadow"
            )
            return String(format: format, time)
        case .exitsShadow:
            let format = NSLocalizedString(
                "SkyChartPassLabel.text.illuminationChange.exitsShadow",
                tableName: nil,
                bundle: .module,
                value: """
                    Exits shadow
                    %@
                    """,
                comment: "The pass label format text of an illumination change: exits shadow"
            )
            return String(format: format, time)
        }
    }
}

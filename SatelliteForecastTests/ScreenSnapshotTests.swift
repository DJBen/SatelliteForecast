import XCTest
import SwiftUI
import CoreLocation
import CoreMotion
import BTree
@testable import SatelliteForecastApp
import SatelliteForecast
@testable import SatelliteForecastImpl
import SatelliteKit
import SolarSystem
import SatelliteWidgetSupport
import WidgetKit
import ActivityKit
import UserNotifications

/// Native view snapshots at a fixed phone size, locale, timezone and orbital epoch.
/// No live store middleware, location permissions, notifications or network loaders.
@MainActor
final class ScreenSnapshotTests: XCTestCase {
    private let isSEReview = ProcessInfo.processInfo.environment["SNAPSHOT_DEVICE"] == "se3"
    private var size: CGSize { isSEReview ? CGSize(width: 375, height: 667) : CGSize(width: 402, height: 874) }
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    override func setUp() {
        super.setUp()
        // DateFormatter-based labels must match the SwiftUI snapshot timezone,
        // including when a secondary fixture is run without the main screen suite.
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
    }

    /// Opt-in evidence uses real station TLEs and keeps all images outside Git.
    func testShadowTrajectoryReview() async throws {
        guard ProcessInfo.processInfo.environment["SHADOW_TRAJECTORY_REVIEW"] == "1",
              ProcessInfo.processInfo.environment["SNAPSHOT_OUTPUT"] != nil else {
            throw XCTSkip("Use scripts/capture-shadow-trajectories.py with an explicit cache output")
        }
        let catalog = try await AppStarCatalog.load()
        let now = ISO8601DateFormatter().date(from: "2026-09-10T00:00:00Z")!
        var manifest: [[String: Any]] = []
        let previousTutorial = UserDefaults.standard.object(forKey: "hasCompletedAllPassesOnboarding")
        defer { UserDefaults.standard.set(previousTutorial, forKey: "hasCompletedAllPassesOnboarding") }
        UserDefaults.standard.set(true, forKey: "hasCompletedAllPassesOnboarding")
        for (station, category, file) in [("iss", SatelliteCategory.iss, "iss.tle"),
                                           ("tiangong", .tianhe, "tiangong.tle")] {
            let url = root.appendingPathComponent("SatelliteForecastTests/Fixtures/AppStore/\(file)")
            let tle = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
            var fixtures: [Fixture] = []
            for observer in [LatLonAlt(37.486743, -122.226560, 0), LatLonAlt(-33.87, 151.21, 0),
                             LatLonAlt(51.51, -0.13, 0)] {
                fixtures.append(try await Fixture(catalog: catalog, now: now, tle: tle, observer: observer))
            }
            for entering in [true, false] {
                let match = fixtures.lazy.compactMap { fixture -> (Fixture, PassSnapshots)? in
                    guard let pass = fixture.passes.first(where: { snapshots in
                        snapshots.pass.visibility == .visible && snapshots.pass.illumination.changes.contains { change in
                            guard change.datePosition.elev > 10 else { return false }
                            if case .entersShadow = change { return entering }
                            return !entering
                        }
                    }) else { return nil }
                    return (fixture, pass)
                }.first
                let (fixture, pass) = try XCTUnwrap(match, "Missing \(station) \(entering ? "entry" : "exit") fixture")
                let context = PassViewContext(passIndex: 0, satelliteInfo: fixture.info,
                        satelliteCommonName: station == "iss" ? "ISS" : "Tiangong", category: category,
                        julianDateRange: fixture.range, observer: fixture.observer,
                        passSnapshots: pass, starManager: catalog,
                        julianDateProvider: { fixture.now.julianDate })
                for diameter: CGFloat in [280, 338] {
                    let chart = fixture.factory.sky(SkyChartContext<EmptyView, EmptyView>(satelliteInfo: fixture.info,
                        observer: fixture.observer, passSnapshots: pass,
                        configs: .init(backgroundSkyConfigs: SkyChartDetail.configs(diameter: diameter), showPassInfoLabels: false),
                        quality: .full, starManager: catalog, julianDateProvider: { fixture.now.julianDate }))
                    let placed = chart.passAnnotationPlacements(in: CGRect(x: 0, y: 0, width: diameter, height: diameter))
                    XCTAssertEqual(Set(placed.map(\.id)), Set(PassAnnotation.events(for: pass.pass).map(\.id)),
                        "Do not hide events when another free position fits at \(diameter) pt")
                }
                let view = AnyView(NavigationStack {
                    fixture.factory.pass(context, isCompassEnabled: false)
                })
                try await assertSnapshot(view, name: "shadow-\(station)-\(entering ? "entry" : "exit")-dark",
                    style: .dark, record: true)
                XCTAssertEqual(pass.pass.illumination.changes, pass.notableSnapshots.illuminationChanges.map(\.change))
                if ProcessInfo.processInfo.environment["SHADOW_REVIEW_PLANETARIUM"] == "1" {
                    let controller = PlanetariumController()
                    defer { controller.stop() }
                    controller.view.frame = CGRect(origin: .zero, size: size)
                    controller.view.contentScaleFactor = 1
                    controller.configure(context: context, julianDate: pass.pass.culmination.julianDate)
                    controller.setActive(true)
                    controller.setMotionEnabled(false)
                    let renderer = try XCTUnwrap(controller.renderer)
                    let events = PassAnnotation.events(for: pass.pass)
                    let boundary = try XCTUnwrap(events.first { event in
                        guard event.id >= 0 else { return false }
                        if case .entersShadow = pass.pass.illumination.changes[event.id] { return entering }
                        return !entering
                    })
                    let selected = [boundary] + (entering ? events.filter { $0.id == -1 } : [])
                    for event in selected {
                        controller.pointCamera(azimuth: event.position.azim, elevation: min(85, event.position.elev + 4))
                        try await Task.sleep(for: .milliseconds(400))
                        let image = try await renderer.snapshot(size: size, scale: 1)
                        XCTAssertTrue(controller.visiblePassAnnotationIDs.contains(event.id), "Missing planetarium event \(event.id)")
                        for (index, rect) in controller.visiblePassAnnotationRects.enumerated() {
                            XCTAssertTrue(controller.view.bounds.contains(rect))
                            for other in controller.visiblePassAnnotationRects.dropFirst(index + 1) {
                                XCTAssertFalse(rect.intersects(other))
                            }
                        }
                        let name = event.id == -1 ? "highest" : (entering ? "entry" : "exit")
                        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SNAPSHOT_OUTPUT"]!)
                        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("planetarium-\(station)-\(name)-dark.png"))
                    }
                }
                if station == "iss" && entering {
                    let sizes = AnyView(VStack(spacing: 28) {
                        ForEach([CGFloat(230), 280], id: \.self) { diameter in
                            fixture.factory.sky(.init(satelliteInfo: fixture.info, observer: fixture.observer,
                                passSnapshots: pass, configs: .init(showPassInfoLabels: false), quality: .preview,
                                starManager: catalog, julianDateProvider: { fixture.now.julianDate }))
                                .frame(width: diameter, height: diameter).padding(24)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(AppTheme.background))
                    try await assertSnapshot(sizes, name: "shadow-label-size-boundary-dark", style: .dark, record: true)
                    let liveContext = SkyChartContext<EmptyView, EmptyView>(satelliteInfo: fixture.info,
                        observer: fixture.observer, passSnapshots: pass,
                        configs: .init(backgroundSkyConfigs: SkyChartDetail.configs(diameter: 338), showPassInfoLabels: false),
                        quality: .full, starManager: catalog, julianDateProvider: { Date().julianDate })
                    let liveModel = SkyChartModel(state: .init(
                        julianDateOffset: pass.pass.culmination.julianDate - Date().julianDate))
                    let liveChart = AnyView(SkyChart(viewModel: liveModel, context: liveContext,
                        backgroundSkyViewFactory: ViewFactory { fixture.factory.background($0) })
                        .frame(width: 338, height: 338).padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(AppTheme.background))
                    try await assertSnapshot(liveChart, name: "shadow-live-position-label-dark", style: .dark, record: true)
                }
                manifest.append(["station": station, "transition": entering ? "entry" : "exit",
                    "tle": tle, "latitude": fixture.observer.lat, "longitude": fixture.observer.lon,
                    "riseJulianDate": pass.pass.rise.julianDate, "timeZone": "UTC", "appearance": "dark"])
            }
        }
        let output = ProcessInfo.processInfo.environment["SNAPSHOT_OUTPUT"]!
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("moments.json"))
    }

    /// Opt-in iPad layout evidence. These are hosted native views on explicit canvases,
    /// separate from phone baselines and from end-to-end simulator screenshots.
    func testIPadUXReview() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let output = env["IPAD_UX_OUTPUT"] else { throw XCTSkip("Set IPAD_UX_OUTPUT for iPad UX review") }
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, env["IPAD_UX_DEVICE_KIND"] == "phone" ? .phone : .pad)
        let folder = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = try await AppStarCatalog.load()
        let fixtureFolder = root.appendingPathComponent("SatelliteForecastTests/Fixtures/AppStore")
        func tle(_ name: String) throws -> [String] {
            try String(contentsOf: fixtureFolder.appendingPathComponent(name), encoding: .utf8)
                .split(whereSeparator: \.isNewline).map(String.init)
        }
        let previousTimeZone = NSTimeZone.default
        let reviewTimeZone = TimeZone(identifier: "America/Los_Angeles")!
        NSTimeZone.default = reviewTimeZone
        defer { NSTimeZone.default = previousTimeZone }
        let fixture = try await Fixture(catalog: catalog,
            now: ISO8601DateFormatter().date(from: "2026-09-10T10:11:15Z")!, tle: tle("iss.tle"))
        let tiangong = try await Fixture(catalog: catalog, now: fixture.now, tle: tle("tiangong.tle"))
        let featured = try await Fixture(catalog: catalog,
            now: ISO8601DateFormatter().date(from: "2026-09-10T02:34:57Z")!, tle: tle("iss.tle"))
        UserDefaults.standard.set(true, forKey: "hasCompletedHomeOnboarding")
        UserDefaults.standard.set(true, forKey: "hasCompletedAllPassesOnboarding")
        let primary = await fixture.storeScreens(tianhePasses: tiangong.passes, tianheInfo: tiangong.info, featured: featured)
        var secondary = featured.screens().filter { ["01-welcome", "02-predictions-intro", "05-satellite-list", "10-settings", "11-location", "13-pass-alarm"].contains($0.0) }
        if env["IPAD_UX_SCREENS"]?.split(separator: ",").contains("preview-cards") == true {
            let visible = try XCTUnwrap(featured.passes.first { $0.pass.visibility == .visible && $0.pass.sunElevationAtTransit < -10 })
            let unlit = try XCTUnwrap(featured.passes.first { $0.pass.visibility == .unlit && $0.pass.sunElevationAtTransit < -10 })
            let factory = ViewFactory<SkyChartContext<EmptyView, EmptyView>, SkyChart<EmptyView, EmptyView>> { context in
                XCTAssertEqual(context.configs.backgroundSkyConfigs.stars, .limitedMagnitude(3))
                return featured.factory.sky(context)
            }
            func preview(_ pass: PassSnapshots) -> PassPreviewCell {
                PassPreviewCell(satelliteInfo: featured.info, observer: featured.observer,
                    passSnapshots: pass, hasScheduledAlert: false, skyChartFactory: factory,
                    julianDateOffset: 0, starManager: catalog, julianDateProvider: { featured.now.julianDate })
            }
            secondary.append(("preview-cards", AnyView(VStack(spacing: 24) {
                Text("List preview components · magnitude 3").font(.headline)
                preview(visible).frame(height: 230)
                HStack(alignment: .top, spacing: 12) {
                    preview(unlit).frame(width: 180)
                    preview(unlit).frame(width: 180)
                }
            }.padding(20).frame(maxWidth: 440).background(AppTheme.pageBackground))))
        }
        if env["IPAD_UX_SCREENS"]?.split(separator: ",").contains("08-detailed-sky") == true,
           let detail = featured.screens().first(where: { $0.0 == "08-detailed-sky" }) {
            secondary.append(detail)
        }
        let skyDate = try XCTUnwrap(featured.passes.first).pass.culmination.julianDate
        let skySnapshot = try featured.info.generateSnapshot(julianDate: skyDate, observer: fixture.observer)
        let skyResult = RealtimePropagationResult(noradIndex: featured.info.noradIndex,
            snapshot: skySnapshot, satelliteInfo: featured.info, nextCheckJulianDate: skyDate + 1)
        secondary.append(("09-sky-now", AnyView(RealtimeSkyViewImpl(viewModel: .init(state: .init(
            resources: .init(displayResults: [skyResult]), satellites: .loaded([featured.info]), observer: fixture.observer)),
            context: .init(basicChartConfigs: .init(), backgroundSkyConfigs: .preset,
                satelliteMagToRadiusFunction: .default, starManager: catalog, julianDateProvider: { skyDate }),
            backgroundSkyViewFactory: ViewFactory { fixture.factory.background($0) }))))
        let saved = featured.passes.prefix(3).map { snapshots in
            ScheduledPassNotification(id: snapshots.pass.notificationIdentifier, notification:
                PassNotification(pass: snapshots.pass, satelliteName: "ISS", category: .iss,
                    observer: fixture.observer, timing: .transit, timeOffset: -300))
        }
        let alarms = [("alarms-empty", AnyView(NavigationStack {
            AlarmSettingsView(notifications: [], deleteNotifications: { _ in }, choosePass: {}, authorizationStatus: .authorized)
        })), ("alarms-saved", AnyView(NavigationStack {
            AlarmSettingsView(notifications: saved, deleteNotifications: { _ in }, choosePass: {}, authorizationStatus: .authorized)
        }))]
        let requested = env["IPAD_UX_CANVASES"]?.split(separator: ",").map(String.init) ?? ["pro-portrait", "pro-landscape", "mini-portrait", "narrow-window"]
        let canvases: [(String, CGSize)] = [
            ("pro-portrait", .init(width: 1032, height: 1376)),
            ("pro-landscape", .init(width: 1376, height: 1032)),
            ("mini-portrait", .init(width: 744, height: 1133)),
            ("narrow-window", .init(width: 500, height: 900)),
            ("phone-portrait", .init(width: 440, height: 956)),
            ("phone-small", .init(width: 375, height: 667))
        ]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let selectedScreens = env["IPAD_UX_SCREENS"]?.split(separator: ",").map(String.init)
        var manifest: [[String: Any]] = []
        for (canvas, bounds) in canvases where requested.contains(canvas) {
            let views = canvas == "pro-portrait" || canvas == "pro-landscape" || canvas.hasPrefix("phone-") ? primary + secondary + alarms : primary.filter { $0.0 != "05-planetarium" } + alarms
            for (name, view) in views {
                if let selectedScreens, !selectedScreens.contains(name) { continue }
                let textSizes: [DynamicTypeSize] = canvas == "narrow-window" && ["01-forecast", "alarms-saved"].contains(name) ? [.large, .accessibility3] : [.large]
                for textSize in textSizes {
                    let host = UIHostingController(rootView: view.id(canvas + name)
                        .environment(\.motionManagerKey, CMMotionManager())
                        .environment(\.locale, Locale(identifier: "en_US"))
                        .environment(\.timeZone, reviewTimeZone)
                        .environment(\.colorScheme, .dark)
                        .environment(\.scenePhase, .active)
                        .environment(\.dynamicTypeSize, textSize)
                        .transaction { $0.animation = nil })
                    host.traitOverrides.horizontalSizeClass = bounds.width >= 600 ? .regular : .compact
                    host.traitOverrides.verticalSizeClass = .regular
                    let window = UIWindow(windowScene: scene)
                    window.frame = CGRect(origin: .zero, size: bounds)
                    window.overrideUserInterfaceStyle = .dark
                    window.rootViewController = host
                    window.makeKeyAndVisible()
                    host.view.frame = window.bounds
                    host.view.layoutIfNeeded()
                    try await Task.sleep(for: .seconds(name == "08-detailed-sky" || name == "02-predictions-intro" || name == "preview-cards" ? 15 :
                        (name == "02-pass-chart" || name == "03-pass-list" || name == "05-satellite-list" || name == "09-sky-now" ? 10 :
                        (name == "01-forecast" || name == "05-planetarium" || name == "02-predictions-intro" ? 4 : 1.5))))
                    host.view.layoutIfNeeded()
                    let actual = host.view.bounds.size
                    XCTAssertEqual(actual.width, bounds.width, accuracy: 1)
                    XCTAssertEqual(actual.height, bounds.height, accuracy: 1)
                    let file = "\(canvas)-\(name)\(textSize.isAccessibilitySize ? "-ax3" : "")-dark.png"
                    let format = UIGraphicsImageRendererFormat(); format.scale = 2
                    let image = UIGraphicsImageRenderer(size: actual, format: format).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(file))
                    manifest.append(["file": file, "canvas": canvas, "screen": name,
                        "widthPoints": actual.width, "heightPoints": actual.height,
                        "textSize": textSize.isAccessibilitySize ? "accessibility3" : "large",
                        "source": "hosted-native-view", "appearance": "dark"])
                    window.isHidden = true
                    window.rootViewController = nil
                }
            }
        }
        let manifestURL = folder.appendingPathComponent("manifest.json")
        if selectedScreens != nil, let data = try? Data(contentsOf: manifestURL),
           let previous = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let files = Set(manifest.compactMap { $0["file"] as? String })
            manifest = previous.filter { !files.contains($0["file"] as? String ?? "") } + manifest
        }
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: manifestURL)
    }

    func testIPadSkyDetailExploration() async throws {
        guard let path = ProcessInfo.processInfo.environment["SKY_DETAIL_OUTPUT"] else {
            throw XCTSkip("Set SKY_DETAIL_OUTPUT for the chart detail exploration")
        }
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .pad)
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let catalog = try await AppStarCatalog.load()
        let tle = try String(contentsOf: root.appendingPathComponent("SatelliteForecastTests/Fixtures/AppStore/iss.tle"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
        let fixture = try await Fixture(catalog: catalog, now: ISO8601DateFormatter().date(from: "2026-09-10T02:34:57Z")!, tle: tle)
        let pass = try XCTUnwrap(fixture.passes.first {
            $0.pass.visibility == .visible && ($0.pass.highestIlluminated?.elev ?? 0) > 45 && $0.pass.sunElevationAtTransit < -10
        })
        let date = pass.pass.culmination.julianDate
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        var cases: [(String, CGFloat, Double, Bool, DynamicTypeSize)] = []
        for diameter: CGFloat in [700, 1000] {
            for (name, magnitude, names) in [("baseline", 6.0, false), ("balanced", 6.5, true), ("rich", 7.5, true), ("deep", 8.0, true)] {
                cases.append((name, diameter, magnitude, names, .large))
            }
        }
        cases += [("adaptive-mini", 560, 6.5, true, .large), ("adaptive-phone", 320, 6, false, .large),
                  ("rich-large-text", 700, 7.5, true, .accessibility1)]
        if ProcessInfo.processInfo.environment["SKY_DETAIL_SELECTED_ONLY"] == "1" {
            cases = [180, 239, 240, 320, 479, 480, 700, 1000].map { diameter in
                ("selected", CGFloat(diameter), SkyChartDetail.maximumMagnitude(diameter: CGFloat(diameter)), diameter >= 480, .large)
            }
            cases.append(("selected-large-text", 700, 5.5, true, .accessibility1))
        }
        var records: [[String: Any]] = []
        for (name, diameter, magnitude, names, textSize) in cases {
            let configs = name.hasPrefix("selected") ? SkyChartDetail.configs(diameter: diameter)
                : SkyChartDetail.configs(magnitude: magnitude, names: names)
            let model = BackgroundSkyModel(catalog: catalog, renderer: fixture.session.renderer)
            let chart = SkyChart(viewModel: SkyChartModel(renderer: fixture.session.renderer),
                context: SkyChartContext<EmptyView, EmptyView>(satelliteInfo: fixture.info, observer: fixture.observer,
                    passSnapshots: pass, configs: .init(backgroundSkyConfigs: configs, showPassInfoLabels: false),
                    quality: .full, starManager: catalog, julianDateProvider: { date }),
                backgroundSkyViewFactory: ViewFactory { BackgroundSkyView(viewModel: model, context: $0) })
            let content = VStack(spacing: 14) {
                Text("\(name) · magnitude ≤ \(magnitude.formatted()) · \(Int(diameter)) pt")
                    .font(.system(size: 15, weight: .semibold))
                chart.frame(width: diameter, height: diameter).padding(24)
            }.frame(width: max(400, diameter + 80), height: max(440, diameter + 120))
                .background(AppTheme.pageBackground)
                .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, textSize)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.timeZone, TimeZone(identifier: "America/Los_Angeles")!)
                .environment(\.scenePhase, .active).transaction { $0.animation = nil }
            let host = UIHostingController(rootView: content)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: max(400, diameter + 80), height: max(440, diameter + 120))
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = host; window.makeKeyAndVisible()
            host.view.frame = window.bounds; host.view.layoutIfNeeded()
            for _ in 0..<600 where model.state.resources.rasterizedBackgroundSky.isEmpty {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertFalse(model.state.resources.rasterizedBackgroundSky.isEmpty, "\(name) at \(diameter) pt must finish rendering")
            try await Task.sleep(for: .milliseconds(500))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat(); format.scale = 2
            let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let file = "\(Int(diameter))-\(name)-dark.png"
            try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(file))
            let stars = (model.visibleCatalog ?? catalog).stars(maximumMagnitude: magnitude)
            let aboveHorizon = stars.filter {
                azel(time: Date(julianDate: date), site: LatLon(fixture.observer), cele: RADec($0.coordinate)).elev > 0
            }.count
            records.append(["file": file, "profile": name, "diameter": diameter, "magnitude": magnitude,
                "constellationNames": names, "catalogStars": stars.count, "aboveHorizonStars": aboveHorizon,
                "textSize": textSize.isAccessibilitySize ? "accessibility1" : "large", "julianDate": date,
                "observer": [fixture.observer.lat, fixture.observer.lon], "source": "hosted-native-view"])
            window.isHidden = true; window.rootViewController = nil
        }
        try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
            .write(to: folder.appendingPathComponent("manifest.json"))
    }

    func testCategoryNavigationPushesAndBackSynchronizes() async throws {
        let model = SatelliteCategoryModel()
        let view = SatelliteCategoryViewImpl(viewModel: model,
            context: .init(starManager: AppStarCatalog(), julianDateProvider: { 2459373.9 }),
            listViewFactory: ViewFactory { context in
                SatelliteListView(viewModel: .init(state: .init(satelliteInfo: [context.category: .loaded(Map())])),
                    context: context, allPassesViewFactory: .crash)
            })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view.preferredColorScheme(.dark))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(500))
        func navigation(in parent: UIViewController) -> UINavigationController? {
            if let nav = parent as? UINavigationController { return nav }
            return parent.children.lazy.compactMap { navigation(in: $0) }.first
        }
        let nav = try XCTUnwrap(navigation(in: try XCTUnwrap(window.rootViewController)))
        for category in [SatelliteCategory.brightest100, .active, .last30DayLaunches] {
            var path = NavigationPath()
            path.append(category)
            withAnimation { model.send(.navigate(path)) }
            var animated = false
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(20))
                animated = animated || nav.transitionCoordinator?.isAnimated == true
            }
            XCTAssertTrue(animated, "Category push must use a native animated transition")
            XCTAssertEqual(nav.viewControllers.count, 2)
            nav.popViewController(animated: true)
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(model.state.navigationPath.count, 0, "Native Back must synchronize the session path")
            XCTAssertEqual(nav.viewControllers.count, 1)
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try image.pngData()?.write(to: URL(fileURLWithPath: "/tmp/category-navigation-dark.png"))
    }

    func testLiveActivitySystemLifecycle() async throws {
        XCTAssertTrue(ActivityAuthorizationInfo().areActivitiesEnabled)
        let pass = StationPassActivity.example()
        let activity = try Activity<StationPassActivity>.request(attributes: pass,
            content: .init(state: pass.state(at: Date()), staleDate: pass.set), pushType: nil)
        XCTAssertEqual(activity.attributes.station, 25544)
        let service = StationLiveActivityService()
        XCTAssertEqual(service.followedID, pass.passID)
        await service.stop()
        XCTAssertNil(service.followedID)
        for _ in 0..<30 where activity.activityState != .dismissed { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(activity.activityState, .dismissed)
        let future = StationPassActivity.example(rise: Date().addingTimeInterval(124))
        let scheduled = try Activity<StationPassActivity>.request(attributes: future,
            content: .init(state: future.state(at: Date()), staleDate: future.rise),
            style: .standard, alertConfiguration: .init(title: "ISS", body: "Test", sound: .default),
            start: future.rise.addingTimeInterval(-120))
        XCTAssertEqual(scheduled.activityState, .pending)
        for _ in 0..<100 where scheduled.activityState == .pending { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(scheduled.activityState, .active)
        await scheduled.end(nil, dismissalPolicy: .immediate)
    }

    func testLiveActivityStatesAndLocales() throws {
        let rise = Date(timeIntervalSince1970: 1_800_000_000)
        for station in [25544, 48274] {
            for scenario in 0...2 {
                let pass = StationPassActivity.example(station: station, scenario: scenario, rise: rise)
                XCTAssertLessThan(try JSONEncoder().encode(pass).count, 3500)
                let before = pass.state(at: rise.addingTimeInterval(-60))
                XCTAssertEqual(before.phase, .upcoming)
                XCTAssertEqual(pass.state(at: pass.set).phase, .ended)
                if scenario == 1 {
                    XCTAssertEqual(pass.state(at: rise).phase, .shadow)
                    XCTAssertEqual(pass.state(at: rise.addingTimeInterval(150)).phase, .visible)
                    XCTAssertEqual(before.target, rise.addingTimeInterval(150))
                } else if scenario == 2 {
                    XCTAssertTrue(pass.state(at: rise).targetsShadow)
                    XCTAssertEqual(pass.state(at: rise.addingTimeInterval(360)).phase, .shadow)
                } else {
                    XCTAssertFalse(pass.hasShadow)
                    XCTAssertEqual(pass.state(at: rise).target, pass.set)
                }
            }
        }
        var multiple = StationPassActivity.example(rise: rise)
        multiple.illuminated = [.init(start: rise, end: rise.addingTimeInterval(60)),
            .init(start: rise.addingTimeInterval(180), end: rise.addingTimeInterval(240))]
        XCTAssertEqual(multiple.state(at: rise.addingTimeInterval(60)).phase, .shadow)
        XCTAssertEqual(multiple.state(at: rise.addingTimeInterval(60)).target, rise.addingTimeInterval(180))
        XCTAssertEqual(multiple.state(at: rise.addingTimeInterval(180)).phase, .visible)
        XCTAssertEqual(multiple.state(at: rise.addingTimeInterval(240)).target, multiple.set)
        let keys = ["untilVisible", "untilShadow", "untilSet", "set", "complete", "inShadow", "finished", "openUpdate", "peak", "arcAccessibility", "sunlit", "shadow", "follow", "stop", "disabled", "expired", "tooEarly", "alreadyFollowing", "failed", "startAlert", "followHelp", "followingHelp"]
        for language in WidgetStrings.languages {
            let locale = Locale(identifier: language)
            for key in keys { XCTAssertNotEqual(WidgetStrings.text("live." + key, locale: locale), "live." + key) }
            let peak = String(format: WidgetStrings.text("live.peak", locale: locale), locale: locale, 64)
            XCTAssertTrue(peak.contains("64"))
        }
    }

    func testLiveActivityLocaleMatrix() throws {
        guard let output = ProcessInfo.processInfo.environment["LIVE_ACTIVITY_OUTPUT"] else {
            throw XCTSkip("Set LIVE_ACTIVITY_OUTPUT for the localized Live Activity review")
        }
        let folder = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rise = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [(String, TimeInterval, Bool)] = [("before", -60, false), ("rising", 60, false), ("visible", 180, false), ("late", 400, false), ("ended", 480, false), ("stale", 180, true)]
        var count = 0
        for language in WidgetStrings.languages {
            for station in [25544, 48274] {
                for scenario in 0...2 {
                    let pass = StationPassActivity.example(station: station, scenario: scenario, rise: rise)
                    for (name, offset, stale) in cases {
                        let date = rise.addingTimeInterval(offset)
                        for (sizeName, width, typeSize) in [("lock", CGFloat(370), DynamicTypeSize.large), ("island", CGFloat(320), .large), ("largeText", CGFloat(320), .xxxLarge)] {
                            let content = StationPassActivityView(pass: pass, state: pass.state(at: date), stale: stale, previewDate: date)
                                .frame(width: width)
                                .background(sizeName == "island" ? Color.black : MoonstonePalette.surface)
                                .environment(\.colorScheme, .dark)
                                .environment(\.locale, Locale(identifier: language))
                                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                                .environment(\.dynamicTypeSize, typeSize)
                            let renderer = ImageRenderer(content: content)
                            renderer.scale = 2
                            let image = try XCTUnwrap(renderer.uiImage)
                            XCTAssertLessThanOrEqual(image.size.height, 160, "\(language)/\(station)/\(scenario)/\(name)/\(sizeName) exceeds 160pt")
                            try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("\(language)-\(station)-\(scenario)-\(name)-\(sizeName).png"))
                            count += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(count, 864)
        try "Rendered \(count) native dark Live Activity cases across 8 locales.\n".write(to: folder.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
    }

    /// Renders the actual shared widget view at Home Screen sizes, in dark mode only.
    func testWidgetPreviews() async throws {
        guard let output = ProcessInfo.processInfo.environment["WIDGET_SCREENSHOT_OUTPUT"] else {
            throw XCTSkip("Set WIDGET_SCREENSHOT_OUTPUT to a new evidence directory")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        let pass = try XCTUnwrap(fixture.passes.map(\.pass).first {
            $0.sunElevationAtTransit < -6 && ($0.highestIlluminated?.elev ?? 0) > 20 && $0.culmination.elev < 60
        })
        let now = Date(julianDate: pass.rise.julianDate).addingTimeInterval(-1800)
        let skyService = ForecastService(brightStars: catalog.stars(maximumMagnitude: 3))
        let request = ForecastRequest(observer: fixture.observer, dateRange: fixture.range)
        let skies = try await skyService.widgetSkies(request: request, passes: [pass])
        let dome = try await skyService.widgetDome(pass: pass, info: fixture.info, observer: fixture.observer)
        let track: [WidgetSkyPoint] = try (0...80).map { index in
            let jd = pass.rise.julianDate + (pass.set.julianDate - pass.rise.julianDate) * Double(index) / 80
            let sample = try SatelliteSnapshot(satelliteInfo: fixture.info, julianDate: jd, observer: fixture.observer)
            return WidgetSkyPoint(azimuth: sample.position.azim, elevation: sample.position.elev,
                                  illuminated: pass.isIlluminated(at: jd))
        }
        try JSONEncoder().encode(track).write(to: directory.appendingPathComponent("preview-track.json"))
        let forecast = WidgetForecast(generated: now, expires: now.addingTimeInterval(86400), passes: [
            WidgetPass(station: 25544, rise: Date(julianDate: pass.rise.julianDate),
                peak: Date(julianDate: pass.culmination.julianDate), set: Date(julianDate: pass.set.julianDate),
                elevation: pass.culmination.elev, startDirection: "SW", endDirection: "NE", skyTrack: track,
                skyBackground: skies[pass.rise.julianDate], events: ForecastModel.widgetEvents(pass), dome: dome),
            {
                let preview = WidgetForecast.preview(at: now).passes[1]
                return WidgetPass(station: preview.station, rise: preview.rise, peak: preview.peak, set: preview.set,
                    elevation: preview.elevation, startDirection: preview.startDirection, endDirection: preview.endDirection,
                    skyTrack: preview.skyTrack, dome: dome)
            }()
        ])
        let cases: [(String, WidgetFamily, CGSize, Bool, Int, WidgetForecast?)] = [
            ("small-stations", .systemSmall, .init(width: 170, height: 170), false, 25544, forecast),
            ("small-chart-iss", .systemSmall, .init(width: 170, height: 170), true, 25544, forecast),
            ("small-chart-tiangong", .systemSmall, .init(width: 170, height: 170), true, 48274, forecast),
            ("medium-stations", .systemMedium, .init(width: 364, height: 170), false, 25544, forecast),
            ("large-sky-chart", .systemLarge, .init(width: 364, height: 382), false, 25544, forecast),
            ("large-empty", .systemLarge, .init(width: 364, height: 382), false, 25544,
                .init(generated: now, expires: now.addingTimeInterval(3600), passes: [])),
            ("small-setup", .systemSmall, .init(width: 170, height: 170), false, 25544, nil),
            ("small-expired", .systemSmall, .init(width: 170, height: 170), false, 25544,
                .init(generated: now.addingTimeInterval(-7200), expires: now.addingTimeInterval(-3600), passes: [])),
            ("small-empty", .systemSmall, .init(width: 170, height: 170), false, 25544,
                .init(generated: now, expires: now.addingTimeInterval(3600), passes: []))
        ]
        for (name, family, size, chart, station, data) in cases {
            let content = StationWidgetView(forecast: data, date: now, family: family, chart: chart, station: station)
                .padding(StationWidgetView.contentPadding(for: family))
                .frame(width: size.width, height: size.height)
                .background(StationWidgetView.background)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            let renderer = ImageRenderer(content: content)
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage)
            try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent(name + ".png"))
        }
        func preview(_ family: WidgetFamily, chart: Bool, size: CGSize) -> some View {
            StationWidgetView(forecast: forecast, date: now, family: family, chart: chart)
                .padding(StationWidgetView.contentPadding(for: family)).frame(width: size.width, height: size.height)
                .background(StationWidgetView.background)
                .clipShape(RoundedRectangle(cornerRadius: 24))
        }
        let gallery = VStack(alignment: .leading, spacing: 16) {
            Text("Small widgets").font(.system(.headline, design: .rounded))
            HStack(spacing: 24) {
                preview(.systemSmall, chart: false, size: .init(width: 170, height: 170))
                preview(.systemSmall, chart: true, size: .init(width: 170, height: 170))
            }
            Text("Two-station layout").font(.system(.headline, design: .rounded))
            preview(.systemMedium, chart: false, size: .init(width: 364, height: 170))
        }
        .padding(20).foregroundStyle(.white)
        .background(MoonstonePalette.surface)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        let renderer = ImageRenderer(content: gallery)
        renderer.scale = 3
        try XCTUnwrap(renderer.uiImage?.pngData()).write(to: directory.appendingPathComponent("overview.png"))
    }

    /// Narrow widget frames expose overflow; the red outline marks the content boundary.
    func testWidgetDateLayout() throws {
        guard let output = ProcessInfo.processInfo.environment["WIDGET_SCREENSHOT_OUTPUT"] else {
            throw XCTSkip("Set WIDGET_SCREENSHOT_OUTPUT for date-layout review")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let zone = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 27, hour: 12))!
        let rise = calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 58))!
        let forecast = WidgetForecast(generated: now, expires: now.addingTimeInterval(86400), passes: [25544, 48274].map {
            WidgetPass(station: $0, rise: rise, peak: rise.addingTimeInterval(180),
                set: rise.addingTimeInterval(360), elevation: 68, startDirection: "NW", endDirection: "SE", skyTrack: WidgetSkyPoint.previewTrack)
        })
        let cases: [(String, WidgetFamily, CGSize, Bool)] = [
            ("small-rows", .systemSmall, .init(width: 158, height: 158), false),
            ("small-chart", .systemSmall, .init(width: 158, height: 158), true),
            ("medium", .systemMedium, .init(width: 338, height: 158), false),
            ("large", .systemLarge, .init(width: 338, height: 354), false)
        ]
        for locale in ["en_US", "fr_FR", "de_DE", "zh_Hans"] {
            for (typeName, typeSize) in [("normal", DynamicTypeSize.large), ("large-text", .xxxLarge)] {
                let cards = cases.map { name, family, size, chart in
                    AnyView(VStack(alignment: .leading, spacing: 4) {
                        Text("\(name) · \(locale) · \(typeName)").font(.system(size: 11)).foregroundStyle(.white)
                        StationWidgetView(forecast: forecast, date: now, family: family, chart: chart, station: 48274)
                            .padding(StationWidgetView.contentPadding(for: family)).frame(width: size.width, height: size.height)
                            .background(StationWidgetView.background)
                            .border(.red.opacity(0.6), width: 0.5)
                            .environment(\.dynamicTypeSize, typeSize)
                            .environment(\.locale, Locale(identifier: locale))
                            .environment(\.timeZone, zone)
                            .environment(\.calendar, calendar)
                    }.padding(10))
                }
                let gallery = VStack(alignment: .leading, spacing: 8) {
                    ForEach(cards.indices, id: \.self) { cards[$0] }
                }.padding(10).background(Color(white: 0.15)).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: gallery)
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent("date-\(locale)-\(typeName).png"))
            }
        }
    }

    /// Render every supported language and layout in bounded phone-size viewports.
    func testWidgetLocaleMatrix() throws {
        guard let output = ProcessInfo.processInfo.environment["WIDGET_SCREENSHOT_OUTPUT"] else {
            throw XCTSkip("Set WIDGET_SCREENSHOT_OUTPUT for locale review")
        }
        let folder = URL(fileURLWithPath: output).appendingPathComponent("locale-matrix")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zone = TimeZone(secondsFromGMT: 0)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = calendar.date(from: .init(year: 2026, month: 9, day: 27, hour: 12))!
        let rise = calendar.date(from: .init(year: 2026, month: 9, day: 30, hour: 23, minute: 58))!
        let locales = ["en_US", "es_ES", "fr_FR", "pt_BR", "ru_RU", "zh_Hans", "ja_JP", "ko_KR"]
        let profiles: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("compact", 146, 292, 311), ("narrow", 158, 338, 354),
            ("regular", 170, 364, 382), ("wide", 180, 382, 402)
        ]
        var report = "locale,profile,text,state,layout,width,height,outside_pixels\n"
        var overflow = [String]()
        var count = 0
        func forecast(_ state: String, station: Int) -> WidgetForecast? {
            if state == "setup" { return nil }
            let start = state == "ongoing" ? now.addingTimeInterval(-30) : rise
            return WidgetForecast(generated: now.addingTimeInterval(-7200),
                expires: state == "expired" ? now.addingTimeInterval(-60) : rise.addingTimeInterval(3600),
                passes: state == "empty" ? [] : [station, station == 25544 ? 48274 : 25544].enumerated().map { index, id in
                    WidgetPass(station: id, rise: start.addingTimeInterval(Double(index) * 10),
                        peak: start.addingTimeInterval(180), set: start.addingTimeInterval(360), elevation: 32,
                        startDirection: "SW", endDirection: "NE",
                        skyTrack: state == "legacy" ? nil : WidgetSkyPoint.previewTrack)
                })
        }
        func card(locale: String, profile: String, typeName: String, typeSize: DynamicTypeSize,
                  state: String, name: String, family: WidgetFamily, size: CGSize, chart: Bool, station: Int) throws -> AnyView {
            let margin: CGFloat = 24
            let view = StationWidgetView(forecast: forecast(state, station: station), date: now,
                family: family, chart: chart, station: station)
                .padding(StationWidgetView.contentPadding(for: family)).frame(width: size.width, height: size.height)
                .background(StationWidgetView.background).border(.red.opacity(0.65), width: 0.5)
                .padding(margin)
                .environment(\.locale, Locale(identifier: locale)).environment(\.calendar, calendar)
                .environment(\.timeZone, zone).environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, typeSize)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage)
            let cgImage = try XCTUnwrap(image.cgImage)
            let width = cgImage.width, height = cgImage.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            var outside = 0
            for y in 0..<height {
                for x in 0..<width where x < 23 || x >= width - 23 || y < 23 || y >= height - 23 {
                    if bytes[(y * width + x) * 4 + 3] > 20 { outside += 1 }
                }
            }
            count += 1
            report += "\(locale),\(profile),\(typeName),\(state),\(name),\(size.width),\(size.height),\(outside)\n"
            if outside > 0 { overflow.append("\(locale)/\(profile)/\(typeName)/\(state)/\(name): \(outside)") }
            return AnyView(VStack(spacing: 0) {
                Text("\(name) · \(Int(size.width))×\(Int(size.height)) · \(state)")
                    .font(.system(size: 10)).foregroundStyle(.white)
                Image(uiImage: image)
            })
        }
        func save(_ rows: [[AnyView]], name: String) throws {
            let sheet = VStack(alignment: .leading, spacing: 8) {
                Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                ForEach(rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(rows[row].indices, id: \.self) { col in rows[row][col] }
                    }
                }
            }.padding(12).background(Color(white: 0.15))
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 1.5
            try XCTUnwrap(renderer.uiImage?.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
        }
        for locale in locales {
            for (typeName, typeSize) in [("normal", DynamicTypeSize.large), ("XXXL", .xxxLarge), ("AX5", .accessibility5)] {
                for (profile, small, wide, tall) in profiles {
                    // The largest accessibility setting is additionally stressed on the smallest profile.
                    if typeName == "AX5" && profile != "compact" { continue }
                    var rows = [[AnyView](), [AnyView]()]
                    for (name, family, size, chart, station) in [
                        ("small-rows", WidgetFamily.systemSmall, CGSize(width: small, height: small), false, 25544),
                        ("small-ISS", .systemSmall, CGSize(width: small, height: small), true, 25544),
                        ("small-Tiangong", .systemSmall, CGSize(width: small, height: small), true, 48274),
                        ("medium", .systemMedium, CGSize(width: wide, height: small), false, 25544),
                        ("large-ISS", .systemLarge, CGSize(width: wide, height: tall), false, 25544),
                        ("large-Tiangong", .systemLarge, CGSize(width: wide, height: tall), false, 48274)
                    ] {
                        rows[family == .systemSmall ? 0 : 1].append(try card(locale: locale, profile: profile,
                            typeName: typeName, typeSize: typeSize, state: "future", name: name, family: family,
                            size: size, chart: chart, station: station))
                    }
                    // Compact recovery cases below exercise the text-only fallback.
                    // Include roomier frames to review the symbol and action together.
                    if profile == "regular" {
                        for state in ["setup", "expired"] {
                            let cards = try [("small", WidgetFamily.systemSmall, CGSize(width: small, height: small)),
                                             ("medium", .systemMedium, CGSize(width: wide, height: small)),
                                             ("large", .systemLarge, CGSize(width: wide, height: tall))].map { name, family, size in
                                try card(locale: locale, profile: profile, typeName: typeName, typeSize: typeSize,
                                    state: state, name: name, family: family, size: size, chart: false, station: 25544)
                            }
                            rows.append(cards)
                        }
                    }
                    try save(rows, name: "\(locale)-\(profile)-\(typeName)")
                }
            }
            for state in ["ongoing", "empty", "setup", "expired", "legacy"] {
                var rows = [[AnyView](), [AnyView]()]
                for (typeName, typeSize) in [("normal", DynamicTypeSize.large), ("XXXL", .xxxLarge), ("AX5", .accessibility5)] {
                    let cards = try [("rows", WidgetFamily.systemSmall, CGSize(width: 146, height: 146), false),
                                     ("chart", .systemSmall, CGSize(width: 146, height: 146), true),
                                     ("medium", .systemMedium, CGSize(width: 292, height: 146), false),
                                     ("large", .systemLarge, CGSize(width: 292, height: 311), false)].map { name, family, size, chart in
                        try card(locale: locale, profile: "compact", typeName: typeName, typeSize: typeSize,
                            state: state, name: name + "-" + typeName, family: family, size: size, chart: chart, station: 48274)
                    }
                    rows.append(cards)
                }
                try save(rows.filter { !$0.isEmpty }, name: "\(locale)-states-\(state)")
            }
        }
        try report.write(to: folder.appendingPathComponent("bounds.csv"), atomically: true, encoding: .utf8)
        try ("Rendered \(count) cases.\n" + overflow.joined(separator: "\n")).write(
            to: folder.appendingPathComponent("bounds-summary.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(overflow.isEmpty, "Rendered content crossed widget bounds: \(overflow.prefix(12))")
    }

    /// Opt-in interactive fixture for native navigation gestures (driven by the simulator CLI).
    /// Create /tmp/satellite-pass-navigation-review before running this test; remove it to finish.
    func testInteractivePassNavigation() async throws {
        let marker = "/tmp/satellite-pass-navigation-review"
        guard FileManager.default.fileExists(atPath: marker) else {
            throw XCTSkip("Interactive navigation review was not requested")
        }
        UserDefaults.standard.set(true, forKey: "hasCompletedAllPassesOnboarding")
        UserDefaults.standard.set(false, forKey: "passCompassEnabled")
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        let invisible = fixture.passes.filter { $0.pass.visibility != .visible }
        XCTAssertGreaterThan(invisible.count, 2)
        let trails = SatelliteTrails(observer: fixture.observer, snapshots: fixture.trails.snapshots,
            passSnapshots: Array(invisible.prefix(4)))
        let navigation = PassNavigationReviewState()
        let path = Binding(get: { navigation.path }, set: { navigation.path = $0 })
        let view = NavigationStack(path: path) {
            AllPassesView(viewModel: .init(state: .init(location: CLLocation(latitude: fixture.observer.lat, longitude: fixture.observer.lon),
                satelliteTrails: [fixture.info.noradIndex: trails])),
                context: .init(satelliteInfo: fixture.info, julianDateRange: fixture.range,
                    observer: fixture.observer, starManager: fixture.catalog, julianDateProvider: { fixture.now.julianDate }),
                skyChartFactory: ViewFactory { fixture.factory.sky($0) }, passViewFactory: ViewFactory { fixture.factory.pass($0) })
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: view.environment(\.passNavigationPath, path).environment(\.colorScheme, .dark).environment(\.motionManagerKey, CMMotionManager()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try "ready".write(toFile: marker + "-ready", atomically: true, encoding: .utf8)
        for _ in 0..<1500 {
            if !FileManager.default.fileExists(atPath: marker) {
                XCTAssertEqual(navigation.path.count, 0, "Back navigation must restore the list without leftover destinations")
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("Interactive review timed out")
    }

    func testPlanetariumDebugClockAndLiveEntry() async throws {
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        let pass = try XCTUnwrap(fixture.passes.first { $0.pass.visibility == .visible })
        let rise = pass.pass.rise.julianDate, set = pass.pass.set.julianDate
        let target = pass.pass.culmination.julianDate
        let real = target - 2
        let debug = DebugModel()
        debug.config.mockedOffsetOn = true
        debug.config.mockedOffset = 2
        XCTAssertEqual(debug.config.julianDate(at: real), target)
        XCTAssertEqual(debug.config.julianDate(at: real + 1), target + 1)
        debug.config.frozenAt = target
        XCTAssertEqual(debug.config.julianDate(at: real + 1), target)
        let context = PassViewContext(passIndex: 0, satelliteInfo: fixture.info, satelliteCommonName: "ISS",
            category: .iss, julianDateRange: fixture.range, observer: fixture.observer, passSnapshots: pass,
            starManager: fixture.catalog, julianDateProvider: { real })
        XCTAssertFalse(PlanetariumView.isPassing(context: context, at: rise - 1 / 86400))
        XCTAssertTrue(PlanetariumView.isPassing(context: context, at: rise))
        XCTAssertTrue(PlanetariumView.isPassing(context: context, at: debug.config.julianDate(at: real)))
        XCTAssertFalse(PlanetariumView.isPassing(context: context, at: set))
        var forecastClock = Date(julianDate: real)
        let model = ForecastModel(client: .init(load: { station, _ in station == .iss ? [pass.pass] : [] }, now: { forecastClock }))
        let input = ForecastInput(observer: fixture.observer, frozenJulianDate: target)
        await model.refresh(input)
        XCTAssertEqual(model.upcomingPasses.first, pass.pass)
        forecastClock = Date(julianDate: set + 10)
        await model.refresh(input)
        XCTAssertEqual(model.upcomingPasses.first, pass.pass, "A frozen pass must not expire with real time")
        let controller = PlanetariumController()
        let view = PlanetariumView(context: context, controller: controller, debug: debug)
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                controller.setMotionEnabled(false)
                controller.pointCamera(azimuth: pass.pass.culmination.azim + 110, elevation: 30)
            }
        try await assertSnapshot(AnyView(view), name: "19-planetarium-frozen-now-dark", style: .dark, record: true)
        XCTAssertEqual(debug.config.julianDate(at: real + 10), target)
        debug.send(.setMockedDateOffset(3))
        XCTAssertEqual(try XCTUnwrap(debug.config.frozenAt), Date().julianDate + 3, accuracy: 1 / 86400)
        debug.send(.toggleFreezeTime(false))
        XCTAssertEqual(debug.config.julianDate(at: real), real + 3)
        debug.send(.toggleMockedOffset(false))
        XCTAssertEqual(debug.config.julianDate(at: real), real)
    }

    func testObservationHomeLivePosition() async throws {
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        let featured = try XCTUnwrap(fixture.passes.first {
            $0.pass.visibility == .visible && ($0.pass.highestIlluminated?.elev ?? 0) > 30
                && $0.pass.sunElevationAtTransit < -10
        })
        let pass = featured.pass
        let start = ObservationOpportunity.start(pass), end = ObservationOpportunity.end(pass)
        XCTAssertFalse(ObservationOpportunity.isOccurring(pass, now: start - 1 / 86400))
        XCTAssertTrue(ObservationOpportunity.isOccurring(pass, now: start))
        XCTAssertFalse(ObservationOpportunity.isOccurring(pass, now: end))
        let samples = featured.snapshots.filter { $0.julianDate >= pass.rise.julianDate && $0.julianDate <= pass.set.julianDate }
        let i = samples.count / 3
        let midpoint = (samples[i].julianDate + samples[i + 1].julianDate) / 2
        let position = try XCTUnwrap(ObservationTrackPosition(samples: samples, date: midpoint))
        XCTAssertEqual(position.index, i)
        XCTAssertEqual(position.fraction, 0.5, accuracy: 0.0001)
        XCTAssertEqual(position.elevation, (samples[i].position.elev + samples[i + 1].position.elev) / 2, accuracy: 0.001)
        XCTAssertNil(ObservationTrackPosition(samples: [], date: midpoint))
        XCTAssertNil(ObservationTrackPosition(samples: samples, date: .nan))
        var clock = Date(julianDate: start - 60 / 86400)
        let model = ForecastModel(client: .init(load: { station, _ in station == .iss ? [pass] : [] }, now: { clock }))
        let context = SatelliteOverviewViewContext(starManager: fixture.catalog, julianDateProvider: { clock.julianDate })
        var elevations: [String: Double] = [:]
        for (name, time) in [("upcoming", start - 60 / 86400), ("rising", start + (end - start) * 0.2),
                             ("setting", start + (end - start) * 0.8)] {
            clock = Date(julianDate: time)
            await model.refresh(.init(observer: fixture.observer))
            XCTAssertEqual(model.upcomingPasses.first, pass)
            let home = ObservationHomeView(session: fixture.session, model: model, context: context,
                initialPreview: .init(info: fixture.info, snapshots: featured))
            try await assertSnapshot(AnyView(home), name: "observation-live-\(name)-dark", style: .dark, record: true)
            XCTAssertEqual(model.currentDate.julianDate, time, accuracy: 1e-8)
            let expectedPosition = try XCTUnwrap(ObservationTrackPosition(samples: samples, date: time))
            elevations[name] = expectedPosition.elevation
            XCTAssertEqual(fixture.session.debug.config.effectiveOffset, 0)
            if name == "setting" {
                try await assertSnapshot(AnyView(home.environment(\.dynamicTypeSize, .accessibility2)),
                    name: "observation-live-large-text-dark", style: .dark, record: true)
            }
        }
        if let folder = ProcessInfo.processInfo.environment["SNAPSHOT_OUTPUT"] {
            try JSONEncoder().encode(elevations).write(to: URL(fileURLWithPath: folder).appendingPathComponent("live-elevations.json"))
        }
        clock = Date(julianDate: end + 1 / 86400)
        await model.refresh(.init(observer: fixture.observer))
        XCTAssertTrue(model.upcomingPasses.isEmpty, "An ended observation must leave the live card")
    }

    func testObservationHomeDarkReview() async throws {
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog, now: Date(timeIntervalSince1970: 1789002000), tle: [
            "ISS (ZARYA)",
            "1 25544U 98067A   26256.62713074  .00005522  00000+0  10793-3 0  9997",
            "2 25544  51.6309 222.3825 0004920 137.6518 222.4851 15.49103177585466"
        ])
        let featured = try XCTUnwrap(fixture.passes.first {
            $0.pass.visibility == .visible && ($0.pass.highestIlluminated?.elev ?? 0) > 45
                && $0.pass.sunElevationAtTransit < -10
        })
        let now = Date(julianDate: ObservationOpportunity.start(featured.pass) - 1.0 / 24)
        let model = ForecastModel(client: .init(load: { station, _ in
            station == .iss ? fixture.passes.map(\.pass) : []
        }, now: { now }))
        await model.refresh(.init(observer: fixture.observer))
        XCTAssertEqual(model.upcomingPasses.first, featured.pass)
        let context = SatelliteOverviewViewContext(starManager: catalog, julianDateProvider: { now.julianDate })
        let preview = ObservationPreview(info: fixture.info, snapshots: featured)
        let home = ObservationHomeView(session: fixture.session, model: model, context: context, initialPreview: preview)
        try await assertSnapshot(AnyView(home), name: "observation-home-dark", style: .dark, record: true)
        try await assertSnapshot(AnyView(home.environment(\.dynamicTypeSize, .accessibility2)),
            name: "observation-home-large-text-dark", style: .dark, record: true)
        let weather = HomeWeatherModel(load: { _ in try weatherTestForecast(at: now) }, now: { now })
        await weather.refresh(HomeWeatherLocation(fixture.session.location.resources.location!.coordinate))
        let weatherHome = ObservationHomeView(session: fixture.session, model: model, context: context,
            initialPreview: preview, weather: weather)
        try await assertSnapshot(AnyView(weatherHome), name: "observation-home-weather-dark", style: .dark, record: true)
        try await assertSnapshot(AnyView(weatherHome.environment(\.dynamicTypeSize, .accessibility2)),
            name: "observation-home-weather-large-text-dark", style: .dark, record: true)
        for progress in [0.2, 0.82] {
            let sky = ObservationSkyPreview(preview: preview, observer: fixture.observer, session: fixture.session,
                reviewProgress: progress)
                .frame(height: 320).padding(24).background(AppTheme.background)
            try await assertSnapshot(AnyView(sky), name: "observation-path-\(Int(progress * 100))-dark", style: .dark, record: true)
        }
        // Atmosphere review: a pass during evening or morning twilight shows the violet rim and solar glow.
        if let twilight = fixture.passes.first(where: {
            $0.pass.visibility == .visible && $0.pass.sunElevationAtTransit > -15 && $0.pass.sunElevationAtTransit < -6
        }) {
            let sky = ObservationSkyPreview(preview: .init(info: fixture.info, snapshots: twilight), observer: fixture.observer,
                session: fixture.session, reviewProgress: 0.5)
                .frame(height: 320).padding(24).background(AppTheme.background)
            try await assertSnapshot(AnyView(sky), name: "observation-sky-twilight-dark", style: .dark, record: true)
        } else {
            XCTFail("Fixture has no twilight pass for the atmosphere review")
        }
        let noLocation = AppSession(catalog: catalog, location: LocationService())
        try await assertSnapshot(AnyView(ObservationHomeView(session: noLocation, model: model, context: context)),
            name: "observation-location-dark", style: .dark, record: true)
        let empty = ForecastModel(client: .init(load: { _, _ in [] }, now: { now }))
        await empty.refresh(.init(observer: fixture.observer))
        try await assertSnapshot(AnyView(ObservationHomeView(session: fixture.session, model: empty, context: context)),
            name: "observation-empty-dark", style: .dark, record: true)
    }

    func testPlanetariumEntranceDark() async throws {
        let savedCompass = UserDefaults.standard.object(forKey: "passCompassEnabled")
        UserDefaults.standard.set(true, forKey: "passCompassEnabled")
        defer { UserDefaults.standard.set(savedCompass, forKey: "passCompassEnabled") }
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        for (name, view) in fixture.screens() where name.hasPrefix("07-pass") {
            try await assertSnapshot(view, name: name + "-dark", style: .dark,
                record: FileManager.default.fileExists(atPath: "/tmp/satellite-planetarium-record"))
        }
    }

    func testPointSourceRenderingReview() async throws {
        let mapping = BackgroundSkyConfigs.StarMagToDisplayRadiusMappingFunction.self
        for scale: CGFloat in [0.75, 1, 1.35] {
            let radii = stride(from: -30.0, through: 30.0, by: 0.1).map {
                mapping.pointSourceRadius(magnitude: $0, scale: scale)
            }
            XCTAssertTrue(radii.allSatisfy { $0.isFinite && $0 >= 0.55 * scale && $0 <= 3.2 * scale })
            XCTAssertTrue(zip(radii, radii.dropFirst()).allSatisfy { $0 >= $1 })
        }
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        let cases: [(String, String, LatLonAlt, Double, Bool)] = [
            ("2020-venus-dusk", "2020-04-28T00:00:00Z", LatLonAlt(37.49, -122.23, 0), -9, false),
            ("2023-venus-dawn", "2023-09-19T00:00:00Z", LatLonAlt(37.49, -122.23, 0), -9, true),
            ("2025-winter-night", "2025-01-10T00:00:00Z", LatLonAlt(51.51, -0.13, 0), -30, false),
            ("2026-venus-dusk", "2026-09-16T00:00:00Z", LatLonAlt(37.49, -122.23, 0), -7, false),
            ("2028-southern-night", "2028-07-10T00:00:00Z", LatLonAlt(-33.87, 151.21, 0), -35, false)
        ]
        var report = "Date-based rendering review (UTC; observer degrees)\n"
        for (name, iso, observer, elevation, morning) in cases {
            let start = try XCTUnwrap(ISO8601DateFormatter().date(from: iso)).julianDate
            let candidates = (0..<1440).map { start + Double($0) / 1440 }.filter {
                (SkyChartAtmosphere.sun(observer: observer, julianDate: $0).azim < 180) == morning
            }
            let date = try XCTUnwrap(candidates.min {
                abs(SkyChartAtmosphere.sun(observer: observer, julianDate: $0).elev - elevation) <
                abs(SkyChartAtmosphere.sun(observer: observer, julianDate: $1).elev - elevation)
            })
            let venus = azel(time: Date(julianDate: date), site: LatLon(observer), cele: RADec(SolarSystemBody.venus.eci(julianDay: date)))
            if name.contains("venus") { XCTAssertGreaterThan(venus.elev, 0) }
            report += "\(name): \(ISO8601DateFormatter().string(from: Date(julianDate: date))), observer \(observer), Sun \(SkyChartAtmosphere.sun(observer: observer, julianDate: date).elev), Venus altitude \(venus.elev), magnitude \(SolarSystemBody.venus.apparentMagnitude(julianDay: date) ?? 0)\n"
            for (configuration, configs) in [("standard", BackgroundSkyConfigs.preset),
                ("compact", SkyChartConfigs.preview.backgroundSkyConfigs),
                ("dense", BackgroundSkyConfigs(stars: .limitedMagnitude(6),
                    starMagToDisplayRadiusMappingFunction: .init(id: "review-detail") {
                        mapping.pointSourceRadius(magnitude: $0, scale: 1.35)
                    }))] {
                let view = RealtimeSkyViewImpl(viewModel: .init(state: .init(observer: observer)),
                    context: .init(basicChartConfigs: .init(), backgroundSkyConfigs: configs,
                        satelliteMagToRadiusFunction: .default, starManager: catalog, julianDateProvider: { date }),
                    backgroundSkyViewFactory: ViewFactory { fixture.factory.background($0) })
                try await assertSnapshot(AnyView(view
                    .frame(width: configuration == "compact" ? 210 : 338)
                    .frame(maxWidth: .infinity)), name: "point-source-\(name)-\(configuration)-dark", style: .dark)
            }
        }
        let detail = try XCTUnwrap(fixture.screens().first { $0.0 == "08-detailed-sky" }?.1)
        try await assertSnapshot(detail, name: "point-source-2021-detailed-pass-dark", style: .dark)
        let folder = root.appendingPathComponent("Documentation/DesignReview/PointSources")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try report.write(to: folder.appendingPathComponent("moments.txt"), atomically: true, encoding: .utf8)
    }

    func testGeographicLocalizationGallery() async throws {
        let lookup = GeographicRegionLookup()
        let landResult = await lookup.summary(latitude: 34.05, longitude: -118.24)
        let oceanResult = await lookup.summary(latitude: 0, longitude: -140)
        let land = try XCTUnwrap(landResult)
        let ocean = try XCTUnwrap(oceanResult)
        // Presentation fixture: exercise all names and nearby-country grammar together.
        let nearby = GeographicRegionLookup.Summary(place: ocean.place, isWater: true,
            nearestLand: land.place, distanceKilometers: 200, bearingDegrees: 90)
        for style in [UIUserInterfaceStyle.dark] {
            let view = VStack(alignment: .leading, spacing: 12) {
                ForEach(["en", "fr", "es", "pt-BR", "ru", "ja", "ko", "zh-Hans"], id: \.self) { language in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(language).font(.caption.bold()).foregroundStyle(.primary)
                        GeographicLocationCaption(summary: land)
                        GeographicLocationCaption(summary: nearby)
                        GeographicLocationCaption(summary: nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.locale, Locale(identifier: language))
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppTheme.background)
            try await assertSnapshot(AnyView(view), name: "geography-localization-\(style == .dark ? "dark" : "light")", style: style)
        }
    }

    func testPassListLayoutReview() async throws {
        UserDefaults.standard.set(true, forKey: "hasCompletedAllPassesOnboarding")
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        let view = try XCTUnwrap(fixture.screens().first { $0.0 == "06-pass-forecast" }?.1)
        let visibleCount = fixture.passes.filter { $0.pass.visibility == .visible }.count
        for style in [UIUserInterfaceStyle.dark] {
            let appearance = style == .dark ? "dark" : "light"
            try await assertSnapshot(view, name: "06-pass-forecast-\(appearance)", style: style)
            try await assertSnapshot(view, name: "pass-list-visible-\(appearance)", style: style,
                scrollDistance: 180, checkFullHeight: false)
            try await assertSnapshot(view, name: "pass-list-invisible-\(appearance)", style: style,
                scrollDistance: CGFloat(visibleCount) * (isSEReview ? 192 : 224.5) + 510, checkFullHeight: false)
        }
    }

    func testHomeDiscovery() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "hasCompletedHomeOnboarding")
        defer { defaults.set(previous, forKey: "hasCompletedHomeOnboarding") }
        defaults.set(false, forKey: "hasCompletedHomeOnboarding")
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        let home = try XCTUnwrap(fixture.screens().first { $0.0 == "03-forecast" }?.1)
        for language in ["en", "zh-Hans"] {
            try await assertSnapshot(AnyView(home.environment(\.locale, Locale(identifier: language))),
                name: "home-discovery-\(language)-dark", style: .dark)
        }
        XCTAssertFalse(defaults.bool(forKey: "hasCompletedHomeOnboarding"))
        for language in ["zh", "zh-Hans", "zh-Hant", "zh-TW", "zh-HK"] {
            XCTAssertEqual(SatelliteOverviewViewImpl.stationOrder(for: Locale(identifier: language)), [.tianhe, .iss])
        }
        for language in ["en", "fr", "ja", "ko", "ru", "es", "pt-BR"] {
            XCTAssertEqual(SatelliteOverviewViewImpl.stationOrder(for: Locale(identifier: language)), [.iss, .tianhe])
        }
        defaults.set(true, forKey: "hasCompletedHomeOnboarding")
        DebugModel().send(.resetHomeOnboarding)
        XCTAssertFalse(defaults.bool(forKey: "hasCompletedHomeOnboarding"))
    }

    func testPassDiscoveryGlow() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "hasCompletedAllPassesOnboarding")
        defer { defaults.set(previous, forKey: "hasCompletedAllPassesOnboarding") }
        defaults.set(false, forKey: "hasCompletedAllPassesOnboarding")
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        let view = try XCTUnwrap(fixture.screens().first { $0.0 == "06-pass-forecast" }?.1)
        try await assertSnapshot(view, name: "pass-discovery-glow-dark", style: .dark,
            scrollDistance: 180, checkFullHeight: false)
        XCTAssertFalse(defaults.bool(forKey: "hasCompletedAllPassesOnboarding"),
            "Viewing the list must not consume the Compass tutorial")
    }

    func testFirstCompassUseVideo() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "hasCompletedAllPassesOnboarding")
        defer { defaults.set(previous, forKey: "hasCompletedAllPassesOnboarding") }
        defaults.set(false, forKey: "hasCompletedAllPassesOnboarding")
        let fixture = try await Fixture(catalog: await AppStarCatalog.load())
        // Use an invisible pass to ensure this gate no longer depends on visibility.
        let pass = try XCTUnwrap(fixture.passes.first { $0.pass.visibility != .visible })
        func detail(compass: Bool) -> AnyView {
            AnyView(NavigationStack {
                fixture.factory.pass(.init(passIndex: 0, satelliteInfo: fixture.info,
                    satelliteCommonName: "ISS", category: .iss, julianDateRange: fixture.range,
                    observer: fixture.observer, passSnapshots: pass, starManager: fixture.catalog,
                    julianDateProvider: { fixture.now.julianDate }), isCompassEnabled: compass)
            })
        }
        try await assertSnapshot(detail(compass: false),
            name: "tutorial-compass-off-dark", style: .dark, expectedModal: false)
        XCTAssertFalse(defaults.bool(forKey: "hasCompletedAllPassesOnboarding"))
        try await assertSnapshot(detail(compass: true),
            name: "tutorial-first-compass-use-dark", style: .dark, expectedModal: true)
        XCTAssertTrue(defaults.bool(forKey: "hasCompletedAllPassesOnboarding"))
        try await assertSnapshot(detail(compass: true),
            name: "tutorial-returning-compass-use-dark", style: .dark, expectedModal: false)
    }

    func testCompassTutorialEnableCancellationAndSeenFlag() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "hasCompletedAllPassesOnboarding")
        defer { defaults.set(previous, forKey: "hasCompletedAllPassesOnboarding") }
        defaults.set(false, forKey: "hasCompletedAllPassesOnboarding")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let state = CompassTutorialTestState()
        let host = UIHostingController(rootView: CompassTutorialTriggerHarness(state: state))
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(host.presentedViewController)
        state.enabled = true
        try await Task.sleep(for: .milliseconds(150))
        state.enabled = false
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(host.presentedViewController)
        XCTAssertFalse(defaults.bool(forKey: "hasCompletedAllPassesOnboarding"), "Cancelled first use must not consume the tutorial")
        state.enabled = true
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertNotNil(host.presentedViewController, "Enabling Compass should present the tutorial")
        XCTAssertTrue(defaults.bool(forKey: "hasCompletedAllPassesOnboarding"))
    }

    func testRecordedOnboardingPass() async throws {
        let example = try await OnboardingPassExample.load()
        XCTAssertEqual(example.pass.pass.highestIlluminated?.elev ?? 0, 55.6, accuracy: 1)
        XCTAssertEqual(example.pass.pass.rise.julianDate,
                       Date(timeIntervalSince1970: 1789011297).julianDate, accuracy: 3.0 / 86400)
        XCTAssertTrue(example.samples.contains { $0.isIlluminated })
        XCTAssertTrue(example.samples.contains { !$0.isIlluminated })
        XCTAssertGreaterThan(example.samples.count, 300)
    }

    func testAnimatedOnboardingRetainsItsRenderedSky() async throws {
        let previous = ProcessInfo.processInfo.environment["SATELLITE_SNAPSHOT_TESTS"]
        setenv("SATELLITE_SNAPSHOT_TESTS", "0", 1)
        defer {
            if let previous { setenv("SATELLITE_SNAPSHOT_TESTS", previous, 1) }
            else { unsetenv("SATELLITE_SNAPSHOT_TESTS") }
        }
        let catalog = try await AppStarCatalog.load()
        let session = AppSession(catalog: catalog)
        let model = BackgroundSkyModel(catalog: catalog, renderer: session.renderer)
        let host = UIHostingController(rootView: OnboardingPassAnimation(session: session, isActive: true, backgroundModel: model)
            .environment(\.scenePhase, .active).environment(\.colorScheme, .dark)
            .frame(width: 760, height: 900))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 760, height: 900)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.frame = window.bounds; host.view.layoutIfNeeded()
        for _ in 0..<600 where model.state.resources.rasterizedBackgroundSky.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        let key = try XCTUnwrap(model.state.resources.rasterizedBackgroundSky.keys.first)
        XCTAssertEqual(key.configs.stars, .limitedMagnitude(5.5))
        XCTAssertTrue(key.configs.showConstellationNames)
        XCTAssertFalse(model.state.resources.allConstellations.isEmpty)
        let date = try XCTUnwrap(model.state.resources.rasterizedBackgroundSky[key]?.keys.first)
        let image = try XCTUnwrap(model.state.resources.rasterizedBackgroundSky[key]?[date])
        let example = try await OnboardingPassExample.load()
        XCTAssertEqual(date, example.pass.pass.culmination.julianDate.roundJulianDate(.toMins(1)))
        // Four real seconds advance the satellite by nearly three replay minutes.
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(model.state.resources.rasterizedBackgroundSky[key]?[date] === image,
            "The reference sky must survive animation ticks and replay clock changes")
    }

    func testSkyDensityChangeRendersWithoutResizingTheCanvas() async throws {
        let catalog = try await AppStarCatalog.load()
        let model = BackgroundSkyModel(catalog: catalog)
        let observer = OnboardingPassExample.observer
        let date = 2461293.65
        func sky(diameter: CGFloat) -> some View {
            BackgroundSkyView(viewModel: model, context: BackgroundSkyViewContext(
                observer: observer, basicChartConfigs: .init(), configs: SkyChartDetail.configs(diameter: diameter),
                quality: .full, starManager: catalog, constellationLabel: { _ in EmptyView() },
                annotationView: { _ in EmptyView() }, starTapped: { _ in }))
                .environment(\.backgroundSkyJulianDateKey, date)
                .environment(\.colorScheme, .dark).frame(width: 160, height: 160)
        }
        let host = UIHostingController(rootView: sky(diameter: 700))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()
        for diameter: CGFloat in [700, 320, 180, 700] {
            host.rootView = sky(diameter: diameter)
            host.view.layoutIfNeeded()
            let key = BackgroundSkyKey(observer: observer, configs: SkyChartDetail.configs(diameter: diameter), isDark: true)
            for _ in 0..<400 where model.state.resources.rasterizedBackgroundSky[key]?[date] == nil {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertNotNil(model.state.resources.rasterizedBackgroundSky[key]?[date],
                "Changing density must refresh the fixed-size canvas")
        }
    }

    func testAllScreensLightAndDark() async throws {
        UserDefaults.standard.set(true, forKey: "hasCompletedAllPassesOnboarding")
        NSTimeZone.default = TimeZone(secondsFromGMT: 0)!
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        let catalog = try await AppStarCatalog.load()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-empty-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for style in [UIUserInterfaceStyle.dark] {
            let fixture = try await Fixture(catalog: catalog)
            for (name, view) in fixture.screens() {
                let selected = ProcessInfo.processInfo.environment["SNAPSHOT_SCREEN"] ?? ""
                if !selected.isEmpty && !selected.split(separator: ",").contains(where: { name.hasPrefix($0) }) { continue }
                try await assertSnapshot(AnyView(view.environment(\.ephemerisDirectory, directory)), name: "\(name)-\(style == .dark ? "dark" : "light")", style: style)
            }
        }
    }

    /// Full native sky views at solar-elevation fixtures in both appearances.
    func testAtmosphereScreens() async throws {
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        let times = (0..<1440).map { fixture.now.julianDate + Double($0) / 1440 }
        for (name, elevation, morning) in [("dawn", -3.0, true), ("dusk", -3.0, false),
                                            ("sunset", 2.0, false), ("daylight", 30.0, false), ("night", -25.0, false)] {
            let candidates = times.filter {
                (SkyChartAtmosphere.sun(observer: fixture.observer, julianDate: $0).azim < 180) == morning
            }
            let date = try XCTUnwrap(candidates.min {
                abs(SkyChartAtmosphere.sun(observer: fixture.observer, julianDate: $0).elev - elevation) <
                abs(SkyChartAtmosphere.sun(observer: fixture.observer, julianDate: $1).elev - elevation)
            })
            let sun = SkyChartAtmosphere.sun(observer: fixture.observer, julianDate: date)
            XCTAssertLessThan(abs(sun.elev - elevation), 0.3)
            for style in [UIUserInterfaceStyle.dark, .light] {
                let view = RealtimeSkyViewImpl(viewModel: .init(state: .init(observer: fixture.observer)),
                    context: .init(basicChartConfigs: .init(), backgroundSkyConfigs: .preset,
                        satelliteMagToRadiusFunction: .default, starManager: catalog, julianDateProvider: { date }),
                    backgroundSkyViewFactory: ViewFactory { fixture.factory.background($0) })
                try await assertSnapshot(AnyView(view), name: "atmosphere-\(name)-\(style == .dark ? "dark" : "light")", style: style)
            }
        }
    }

    func testAtmospherePassPath() async throws {
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        let pass = try XCTUnwrap(fixture.passes.max {
            $0.pass.sunElevationAtTransit < $1.pass.sunElevationAtTransit
        })
        for style in [UIUserInterfaceStyle.dark, .light] {
            let view = NavigationStack {
                fixture.factory.pass(.init(passIndex: 0, satelliteInfo: fixture.info,
                    satelliteCommonName: "ISS (ZARYA)", category: .iss, julianDateRange: fixture.range,
                    observer: fixture.observer, passSnapshots: pass, starManager: catalog,
                    julianDateProvider: { fixture.now.julianDate }))
            }
            try await assertSnapshot(AnyView(view), name: "atmosphere-pass-\(style == .dark ? "dark" : "light")", style: style)
        }
    }

    func testDaytimeMoonScreens() async throws {
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        let start = ISO8601DateFormatter().date(from: "2024-04-16T00:00:00Z")!.julianDate
        let dates = (0..<96).map { start + Double($0) / 96 }
        let time = try XCTUnwrap(dates.first {
            let moon = MoonAppearance.Geometry(julianDate: $0, observer: fixture.observer)
            return moon.sunElevation > 25 && moon.coordinate.elev > 30 && moon.illuminatedFraction > 0.4
        })
        for style in [UIUserInterfaceStyle.dark, .light] {
            let view = RealtimeSkyViewImpl(viewModel: .init(state: .init(observer: fixture.observer)),
                context: .init(basicChartConfigs: .init(), backgroundSkyConfigs: .preset,
                    satelliteMagToRadiusFunction: .default, starManager: catalog, julianDateProvider: { time }),
                backgroundSkyViewFactory: ViewFactory { fixture.factory.background($0) })
            try await assertSnapshot(AnyView(view), name: "moon-daytime-\(style == .dark ? "dark" : "light")", style: style)
        }
    }

    func testFloatingTabScreens() async throws {
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        for (name, view) in await fixture.storeScreens(tianhePasses: fixture.passes, featured: fixture)
            where ["01-forecast", "03-pass-list", "04-satellites"].contains(name) {
            try await assertSnapshot(view, name: "tabs-\(name)-scrolled", style: .dark, scrollDistance: 180)
        }
    }

    func testMoonPhaseScreens() async throws {
        let dates = [("Crescent · Earthshine", "2024-04-11T04:00:00Z"),
                     ("First quarter", "2024-04-16T04:00:00Z"),
                     ("Full Moon", "2024-04-24T04:00:00Z"),
                     ("Waning crescent", "2024-05-05T12:00:00Z")]
        let observer = LatLonAlt(37.49, -122.23, 0)
        let images = try dates.map { name, date in
            let jd = ISO8601DateFormatter().date(from: date)!.julianDate
            let geometry = MoonAppearance.Geometry(julianDate: jd, observer: observer)
            return (name, try XCTUnwrap(MoonAppearance.image(geometry: geometry)), geometry.illuminatedFraction, try XCTUnwrap(MoonAppearance.photograph(geometry: geometry)))
        }
        let gallery = VStack(alignment: .leading, spacing: 12) {
            Text("The Moon in your sky").font(.title2.bold())
            Text("Surface detail · phase · Earthshine").font(.subheadline).foregroundStyle(.secondary)
            ForEach(images.indices, id: \.self) { index in
                HStack(spacing: 24) {
                    Image(uiImage: images[index].1).resizable().frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(images[index].0).font(.headline)
                        Text("\(Int(images[index].2 * 100))% illuminated").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Image(uiImage: images[index].3).resizable().frame(width: 72, height: 72).frame(width: 24, height: 24)
                            Text("Chart glow").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("Angles follow the north-up sky chart.\nTexture: NASA’s Scientific Visualization Studio.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black)
        try await assertSnapshot(AnyView(gallery), name: "moon-phases-dark", style: .dark)
        let catalog = try await AppStarCatalog.load()
        let fixture = try await Fixture(catalog: catalog)
        for (name, date) in [("moon-chart", dates[0].1), ("moon-chart-full", dates[2].1)] {
            let time = ISO8601DateFormatter().date(from: date)!.julianDate
            for style in [UIUserInterfaceStyle.dark, .light] {
                let view = RealtimeSkyViewImpl(viewModel: .init(state: .init(observer: observer)),
                    context: .init(basicChartConfigs: .init(), backgroundSkyConfigs: .preset,
                        satelliteMagToRadiusFunction: .default, starManager: catalog, julianDateProvider: { time }),
                    backgroundSkyViewFactory: ViewFactory { fixture.factory.background($0) })
                try await assertSnapshot(AnyView(view), name: "\(name)-\(style == .dark ? "dark" : "light")", style: style)
            }
        }
    }

    /// Full-resolution store captures are separate from regression baselines.
    func testAppStoreScreenshots() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let destination = env["STORE_SCREENSHOT_OUTPUT"] else { throw XCTSkip("Run scripts/capture-store-screenshots.py") }
        let locale = env["STORE_SCREENSHOT_LOCALE"] ?? "en-US"
        let previousTimeZone = NSTimeZone.default
        let locations: [String: (String, Double, Double, String)] = [
            "en-US": ("US", 37.486743, -122.226560, "America/Los_Angeles"),
            "fr-FR": ("FR", 45.764, 4.8357, "Europe/Paris"),
            "es-ES": ("ES", 40.4168, -3.7038, "Europe/Madrid"),
            "pt-BR": ("BR", -23.5505, -46.6333, "America/Sao_Paulo"),
            "ru": ("RU", 48.708, 44.5133, "Europe/Volgograd"),
            "ja": ("JP", 35.6762, 139.6503, "Asia/Tokyo"),
            "ko": ("KR", 37.5665, 126.978, "Asia/Seoul"),
            "zh-Hans": ("CN", 31.2304, 121.4737, "Asia/Shanghai")
        ]
        let location = try XCTUnwrap(locations[locale])
        let timeZone = TimeZone(identifier: location.3)!
        NSTimeZone.default = timeZone
        defer { NSTimeZone.default = previousTimeZone }
        UserDefaults.standard.set(true, forKey: "hasCompletedHomeOnboarding")
        UserDefaults.standard.set(true, forKey: "hasCompletedAllPassesOnboarding")
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        let catalog = try await AppStarCatalog.load()
        let fixtureURL = root.appendingPathComponent("SatelliteForecastTests/Fixtures/AppStore")
        func tle(_ name: String) throws -> [String] {
            try String(contentsOf: fixtureURL.appendingPathComponent(name), encoding: .utf8)
                .split(whereSeparator: \.isNewline).map(String.init)
        }
        let issTLE = try tle("iss.tle")
        let tianheTLE = try tle("tiangong.tle")
        let selectedTLE = locale == "zh-Hans" ? tianheTLE : issTLE
        let satellite = Satellite(withTLE: try Elements(selectedTLE[0], selectedTLE[1], selectedTLE[2]))
        let start = ISO8601DateFormatter().date(from: "2026-09-10T01:00:00Z")!.julianDate
        var candidates: [(Double, Double)] = []
        for offset in stride(from: 0.0, to: 3 * 86400, by: 45) {
            let date = start + offset / 86400
            let point = try satellite.geoPosition(julianDays: date)
            let deltaLongitude = (point.lon - location.2 + 540).truncatingRemainder(dividingBy: 360) - 180
            let distance = pow(point.lat - location.1, 2) + pow(deltaLongitude * cos(location.1 * .pi / 180), 2)
            candidates.append((date, distance))
        }
        var homeDate: Double?
        var geography = ""
        for candidate in candidates.sorted(by: { $0.1 < $1.1 }).prefix(100) {
            let point = try satellite.geoPosition(julianDays: candidate.0)
            if let summary = await GeographicRegionLookup.shared.summary(latitude: point.lat, longitude: point.lon),
               !summary.isWater, summary.place?.countryCode == location.0 {
                homeDate = candidate.0
                geography = summary.compactDescription(locale: Locale(identifier: locale))
                break
            }
        }
        let now = Date(julianDate: try XCTUnwrap(homeDate, "No real overflight found for \(locale)"))
        let observer = LatLonAlt(location.1, location.2, 0)
        let fixture = try await Fixture(catalog: catalog, now: now, tle: issTLE, observer: observer)
        let tiangong = try await Fixture(catalog: catalog, now: now, tle: tianheTLE, observer: observer)
        var bestPass: PassSnapshots?
        for dayOffset in [0.0, -7.0, 7.0] {
            let search = try await Fixture(catalog: catalog, now: Date(julianDate: start + dayOffset),
                tle: selectedTLE, observer: observer)
            for pass in search.passes where pass.pass.visibility == .visible && pass.pass.sunElevationAtTransit < -10 {
                if (pass.pass.highestIlluminated?.elev ?? 0) > (bestPass?.pass.highestIlluminated?.elev ?? 0) {
                    bestPass = pass
                }
            }
            if (bestPass?.pass.highestIlluminated?.elev ?? 0) > 55 { break }
        }
        let best = try XCTUnwrap(bestPass)
        XCTAssertGreaterThan(best.pass.highestIlluminated?.elev ?? 0, 45, "Choose a spectacular dark-sky pass")
        let featured = try await Fixture(catalog: catalog,
            now: Date(julianDate: best.pass.rise.julianDate - 1.0 / 24), tle: selectedTLE, observer: observer)
        let report: [String: Any] = ["locale": locale, "country": location.0,
            "homeDateUTC": ISO8601DateFormatter().string(from: now), "geography": geography,
            "observerLatitude": observer.lat, "observerLongitude": observer.lon,
            "timeZone": location.3, "featuredNORAD": featured.info.noradIndex,
            "passForecastDateUTC": ISO8601DateFormatter().string(from: featured.now),
            "featuredPassUTC": ISO8601DateFormatter().string(from: Date(julianDate: best.pass.rise.julianDate)),
            "elevation": best.pass.highestIlluminated?.elev ?? 0]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: destination).appendingPathComponent("selection-\(locale).json"))
        let passChartBackground = BackgroundSkyModel(catalog: catalog, renderer: fixture.session.renderer)
        let screens = await fixture.storeScreens(tianhePasses: tiangong.passes, tianheInfo: tiangong.info,
            featured: featured, passChartBackground: passChartBackground)
        let selectedScreens = env["STORE_SCREENSHOT_SCREENS"]?.split(separator: ",").map(String.init)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = URL(fileURLWithPath: destination).appendingPathComponent(locale)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = .dark
        let host = StoreHostingController(rootView: AnyView(Color.clear))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        for (name, view) in screens {
            if let selectedScreens, !selectedScreens.contains(name) { continue }
            host.rootView = AnyView(view.id(name)
                .environment(\.motionManagerKey, CMMotionManager())
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.timeZone, timeZone)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, .large)
                .transaction { $0.animation = nil })
            host.setNeedsStatusBarAppearanceUpdate()
            host.view.frame = window.bounds
            // Let UIKit settle its native iPad tab-bar traits on the run loop.
            // Forcing a synchronous layout can re-enter trait resolution when
            // a localized tab bar contains a pushed navigation destination.
            host.view.setNeedsLayout()
            // Allow actual MapKit tiles and actor-rendered star charts to finish.
            try await Task.sleep(for: .seconds(name.hasPrefix("02") || name.hasPrefix("03") ? 15 : 4))
            if name == "02-pass-chart" {
                // Wait for the real background model, rather than publishing a
                // labels-only chart while its dense iPad star catalog loads.
                for _ in 0..<600 where passChartBackground.state.resources.rasterizedBackgroundSky.isEmpty {
                    try await Task.sleep(for: .milliseconds(200))
                }
                XCTAssertFalse(passChartBackground.state.resources.rasterizedBackgroundSky.isEmpty,
                    "The App Store pass chart must finish rendering its stars")
                try await Task.sleep(for: .seconds(2))
            }
            // The CLI captures the actual simulator screen, including native status/tab bars.
            // Hosted unit tests cannot call XCUIScreen (it requires a UI-test runner).
            let ready = folder.appendingPathComponent("capture-ready.txt")
            let acknowledgement = folder.appendingPathComponent("capture-done.txt")
            try? FileManager.default.removeItem(at: acknowledgement)
            try name.write(to: ready, atomically: true, encoding: .utf8)
            var captured = false
            for _ in 0..<300 {
                if FileManager.default.fileExists(atPath: acknowledgement.path) { captured = true; break }
                try await Task.sleep(for: .milliseconds(200))
            }
            XCTAssertTrue(captured, "Capture runner did not acknowledge \(name)")
            try? FileManager.default.removeItem(at: acknowledgement)
        }
    }

    /// Review the actual adaptive controls in every supported locale at narrow widths.
    func testLocalizedChartControls() async throws {
        let folder = root.appendingPathComponent("Documentation/DesignReview/ChartControls")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let locales = ["en", "fr", "es", "pt-BR", "ru", "zh-Hans", "ja", "ko"]
        for (width, typeSize, rowHeight, name) in [
            (320.0, DynamicTypeSize.large, 150.0, "320-default"),
            (375.0, DynamicTypeSize.large, 150.0, "375-default"),
            (320.0, DynamicTypeSize.xxxLarge, 200.0, "320-largest-standard"),
            (320.0, DynamicTypeSize.accessibility5, 620.0, "320-accessibility")
        ] {
            var captures: [UIImage] = []
            for locale in locales {
                let view = VStack(alignment: .leading, spacing: 12) {
                    Text(locale).font(.caption).foregroundStyle(.secondary)
                    PassChartControls(isCompassEnabled: .constant(true), openChart: {}, openPlanetarium: {})
                    Spacer(minLength: 0)
                }
                .padding(20)
                .frame(width: width, height: rowHeight)
                .background(Color.black)
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.dynamicTypeSize, typeSize)
                .environment(\.colorScheme, .dark)
                let host = UIHostingController(rootView: view)
                let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: width, height: rowHeight)
                window.overrideUserInterfaceStyle = .dark
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.frame = window.bounds
                try await Task.sleep(for: .milliseconds(100))
                host.view.layoutIfNeeded()
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                captures.append(UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                })
                window.isHidden = true
                window.rootViewController = nil
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let sheet = UIGraphicsImageRenderer(size: CGSize(width: width * 2, height: rowHeight * 4), format: format).image { _ in
                for (index, image) in captures.enumerated() {
                    image.draw(at: CGPoint(x: Double(index % 2) * width, y: Double(index / 2) * rowHeight))
                }
            }
            try XCTUnwrap(sheet.pngData()).write(to: folder.appendingPathComponent("\(name)-dark.png"))
        }
    }

    /// Locale-driven Text lookup, at a narrow phone width, including the optional dismissal action.
    func testLocalizedOrientationGuidance() async throws {
        let defaults = UserDefaults.standard
        let keys = ["hasDismissedOrientationGuidance", "orientationGuidanceDismissalCount", "orientationGuidanceSuppressed"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.set(false, forKey: keys[0])
        defaults.set(2, forKey: keys[1])
        defaults.set(false, forKey: keys[2])
        let reviewMarker = URL(fileURLWithPath: "/tmp/satellite-orientation-review")
        let folder = FileManager.default.fileExists(atPath: reviewMarker.path)
            ? URL(fileURLWithPath: try String(contentsOf: reviewMarker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
            : root.appendingPathComponent("Documentation/Localization")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["en", "fr", "es", "pt-BR", "ru", "zh-Hans", "ja", "ko", "en-accessibility"] {
            let locale = name == "en-accessibility" ? "en" : name
            let view = DeviceOrientationGuidanceView(deviceMotionResult: .notLoaded, initiallyExpanded: true)
                .environment(\.dynamicTypeSize, name == "en-accessibility" ? .accessibility3 : .large)
                .frame(width: 375, height: 440)
                .background(Color.black)
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.colorScheme, .dark)
            let host = UIHostingController(rootView: view)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 375, height: 440)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            try await Task.sleep(for: .milliseconds(750))
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("guidance-\(name)-dark.png"))
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    /// Opt-in review of the real chart overlay and persisted close/suppression behavior.
    func testInteractiveOrientationGuidanceReview() async throws {
        let marker = URL(fileURLWithPath: "/tmp/satellite-orientation-interaction")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Orientation interaction review was not requested")
        }
        let defaults = UserDefaults.standard
        let keys = ["hasDismissedOrientationGuidance", "orientationGuidanceDismissalCount", "orientationGuidanceSuppressed"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let fixture = try await Fixture(catalog: AppStarCatalog())
        let pass = try XCTUnwrap(fixture.passes.first { $0.pass.visibility == .visible })
        let view = NavigationStack {
            fixture.factory.pass(.init(passIndex: 0, satelliteInfo: fixture.info, satelliteCommonName: "ISS",
                category: .iss, julianDateRange: fixture.range, observer: fixture.observer,
                passSnapshots: pass, starManager: fixture.catalog, julianDateProvider: { pass.pass.rise.julianDate }),
                isCompassEnabled: true)
        }
        .environment(\.motionManagerKey, CMMotionManager())
        .environment(\.colorScheme, .dark)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(800))
        try "ready".write(to: marker, atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(240)
        var firstClose = false
        var secondClose = false
        var suppressed = false
        while Date() < deadline, !suppressed {
            let command = try String(contentsOf: marker, encoding: .utf8)
            if command == "first-close" {
                XCTAssertEqual(defaults.integer(forKey: keys[1]), 1)
                XCTAssertFalse(defaults.bool(forKey: keys[2]))
                firstClose = true
                try "first-verified".write(to: marker, atomically: true, encoding: .utf8)
            } else if command == "second-close" {
                XCTAssertEqual(defaults.integer(forKey: keys[1]), 2)
                XCTAssertFalse(defaults.bool(forKey: keys[2]))
                secondClose = true
                try "second-verified".write(to: marker, atomically: true, encoding: .utf8)
            } else if command == "suppressed" {
                XCTAssertTrue(defaults.bool(forKey: keys[2]), "Don't show again must persist suppression")
                suppressed = true
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(firstClose)
        XCTAssertTrue(secondClose)
        XCTAssertTrue(suppressed)
    }

    /// Review fixtures only: permission states, localized grouped rows and accessible sizes.
    /// The marker contains the explicit output directory, so no earlier release is overwritten.
    func testAlarmsTabDesignReview() async throws {
        let marker = URL(fileURLWithPath: "/tmp/satellite-alarms-tab-review")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Alarms tab visual review was not requested")
        }
        let folder = URL(fileURLWithPath: try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = try await Fixture(catalog: AppStarCatalog())
        let saved = fixture.passes.prefix(3).enumerated().map { index, snapshots in
            let pass = snapshots.pass
            return ScheduledPassNotification(id: pass.notificationIdentifier, notification:
                PassNotification(pass: pass, satelliteName: "ISS", category: .iss, observer: fixture.observer,
                                 timing: index == 1 ? .rise : .transit, timeOffset: index == 1 ? 0 : -300))
        }
        var cases: [(String, UNAuthorizationStatus, Bool, CGSize, DynamicTypeSize)] = []
        for locale in ["en", "fr", "es", "pt-BR", "ru", "zh-Hans", "ja", "ko"] {
            cases.append((locale, .notDetermined, true, CGSize(width: 440, height: 956), .large))
        }
        cases += [("en", .denied, true, CGSize(width: 440, height: 956), .large),
                  ("en", .authorized, true, CGSize(width: 440, height: 956), .large),
                  ("en", .authorized, false, CGSize(width: 440, height: 956), .large),
                  ("en", .denied, true, CGSize(width: 375, height: 667), .large),
                  ("en", .notDetermined, true, CGSize(width: 440, height: 956), .accessibility3)]
        for (locale, permission, hasAlarm, bounds, textSize) in cases {
            let view = NavigationStack {
                AlarmSettingsView(notifications: hasAlarm ? saved : [], deleteNotifications: { _ in }, choosePass: {},
                    alarmEditor: { PassAlarmSettingsModalView(viewModel: PassAlarmModel(session: fixture.session), context: .init(notification: $0.notification)) },
                    authorizationStatus: permission, enableNotifications: {}, openNotificationSettings: {})
            }
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize)
            let host = UIHostingController(rootView: view)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: bounds)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            try await Task.sleep(for: .milliseconds(700))
            host.view.layoutIfNeeded()
            let name = "\(locale)-permission\(permission.rawValue)-\(hasAlarm ? "saved" : "empty")-\(Int(bounds.width))-\(textSize.isAccessibilitySize ? "accessibility" : "normal")"
            func capture(_ suffix: String) throws {
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                let image = UIGraphicsImageRenderer(size: bounds, format: format).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + suffix + "-dark.png"))
            }
            try capture("")
            if textSize.isAccessibilitySize || bounds.width < 400 {
                func scrollViews(_ view: UIView) -> [UIScrollView] {
                    (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews($0) }
                }
                let scroll = try XCTUnwrap(scrollViews(host.view).max { $0.bounds.height < $1.bounds.height })
                let bottom = max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                try await Task.sleep(for: .milliseconds(200))
                try capture("-scrolled")
            }
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    /// Native Alarms tab interaction, driven with the simulator UI tools.
    /// Create /tmp/satellite-alarm-settings-review to run; remove it after deleting the fixture alarm.
    func testInteractiveAlarmSettingsEditing() async throws {
        let marker = URL(fileURLWithPath: "/tmp/satellite-alarm-settings-review")
        guard FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Interactive alarm settings review was not requested")
        }
        let fixture = try await Fixture(catalog: AppStarCatalog())
        let snapshots = try XCTUnwrap(fixture.passes.first)
        let notification = PassNotification(pass: snapshots.pass, satelliteName: "ISS", category: .iss,
            observer: fixture.observer, timing: .transit, timeOffset: -300)
        let saved = ScheduledPassNotification(id: notification.pass.notificationIdentifier, notification: notification)
        let suite = "alarm-settings-review-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notifications = NotificationService(defaults: defaults)
        notifications.scheduled = [saved]
        notifications.persist()
        let session = AppSession(catalog: fixture.catalog, location: fixture.session.location, notifications: notifications)
        let host = UIHostingController(rootView: NavigationStack { AlarmSettingsView(notifications: Array(notifications.scheduled), deleteNotifications: { notifications.cancel(Array($0)) }, alarmEditor: { PassAlarmSettingsModalView(viewModel: PassAlarmModel(session: session), context: .init(notification: $0.notification)) }, authorizationStatus: .authorized) }.preferredColorScheme(.dark))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(800))
        try "ready".write(to: marker, atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(180)
        var cancelled = false
        while FileManager.default.fileExists(atPath: marker.path), Date() < deadline {
            let command = try String(contentsOf: marker, encoding: .utf8)
            if command == "cancelled" {
                XCTAssertEqual(notifications.scheduled, [saved], "Cancelling must keep the original alarm")
                cancelled = true
                try "cancel-verified".write(to: marker, atomically: true, encoding: .utf8)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(cancelled, "The review must check cancel after changing the alarm time")
        XCTAssertTrue(notifications.scheduled.isEmpty, "Deleting from the editor must update shared alarm state")
        let persisted = try JSONDecoder().decode([ScheduledPassNotification].self,
            from: XCTUnwrap(defaults.data(forKey: "scheduledLocalNotifications")))
        XCTAssertTrue(persisted.isEmpty, "Deleted alarm must also be removed from persistence")
    }

    /// Opt-in visual review for new/saved alarms, translations, narrow phones and large text.
    func testAlarmPickerDesignReview() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/satellite-alarm-picker-review") else {
            throw XCTSkip("Alarm picker design review was not requested")
        }
        let fixture = try await Fixture(catalog: AppStarCatalog())
        let snapshots = try XCTUnwrap(fixture.passes.first)
        let saved = PassNotification(pass: snapshots.pass, satelliteName: "ISS", category: .iss,
            observer: fixture.observer, timing: .transit, timeOffset: -300)
        let context = PassAlarmSettingsModalViewContext(satelliteName: "ISS", category: .iss,
            passSnapshots: snapshots, observer: fixture.observer)
        let folder = URL(fileURLWithPath: try String(contentsOfFile: "/tmp/satellite-alarm-picker-review", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var cases = [ (String, Bool, CGSize, DynamicTypeSize) ]()
        for locale in ["en", "fr", "es", "pt-BR", "ru", "zh-Hans", "ja", "ko"] {
            cases.append((locale, false, CGSize(width: 440, height: 956), .large))
        }
        cases.append(("en", true, CGSize(width: 440, height: 956), .large))
        cases.append(("en", false, CGSize(width: 375, height: 667), .large))
        cases.append(("en", true, CGSize(width: 440, height: 956), .accessibility3))
        for (locale, editing, bounds, textSize) in cases {
            let model = PassAlarmModel(state: .init(scheduledPassNotifications: editing ? [
                ScheduledPassNotification(id: snapshots.pass.notificationIdentifier, notification: saved)
            ] : []))
            let view = PassAlarmSettingsModalView(viewModel: model, context: context)
                .environment(\.locale, Locale(identifier: locale))
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize)
            let host = UIHostingController(rootView: view)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: bounds)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            try await Task.sleep(for: .milliseconds(700))
            host.view.layoutIfNeeded()
            let name = "\(locale)-\(editing ? "edit" : "new")-\(Int(bounds.width))-\(textSize.isAccessibilitySize ? "accessibility" : "normal")"
            func capture(_ suffix: String) throws {
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                let image = UIGraphicsImageRenderer(size: bounds, format: format).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + suffix + "-dark.png"))
            }
            try capture("")
            if textSize.isAccessibilitySize || bounds.width < 400 {
                func scrollViews(_ view: UIView) -> [UIScrollView] {
                    (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews($0) }
                }
                let scroll = try XCTUnwrap(scrollViews(host.view).max { $0.bounds.height < $1.bounds.height })
                let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
                scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                try await Task.sleep(for: .milliseconds(200))
                try capture("-scrolled")
            }
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private func assertSnapshot(_ view: AnyView, name: String, style: UIUserInterfaceStyle, scrollDistance: CGFloat? = nil, checkFullHeight: Bool = true, expectedModal: Bool? = nil, record: Bool = false) async throws {
        // A palette review can exercise the full fixture catalog without recording
        // or comparing light appearance, while ordinary runs retain both modes.
        if ProcessInfo.processInfo.environment["SNAPSHOT_DARK_ONLY"] == "1", style != .dark { return }
        let host = UIHostingController(rootView: view
            .environment(\.motionManagerKey, CMMotionManager())
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            .environment(\.colorScheme, style == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, .large)
            .transaction { $0.animation = nil })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        // Allow SwiftUI layout, async star labels and UIKit navigation to settle.
        try await Task.sleep(for: .milliseconds(name.hasPrefix("shadow-") ? 3000 : name.hasPrefix("observation-") ? 6000 :
            ((name.hasPrefix("02-predictions-intro") || name.hasPrefix("19-planetarium") || name.hasPrefix("tutorial-")) ? 2500 : 800)))
        host.view.layoutIfNeeded()
        if let scrollDistance {
            func scrollViews(in view: UIView) -> [UIScrollView] {
                (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
            }
            let scroll = try XCTUnwrap(scrollViews(in: host.view).filter {
                !$0.isHidden && $0.bounds.height > 200
            }.max { $0.bounds.height < $1.bounds.height })
            if checkFullHeight {
                XCTAssertGreaterThanOrEqual(scroll.convert(scroll.bounds, to: window).maxY,
                                            window.bounds.maxY - 1, "Scroll viewport should extend behind the tab bar")
            }
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, min(bottom, scrollDistance))), animated: false)
            try await Task.sleep(for: .milliseconds(500))
            host.view.layoutIfNeeded()
        }
        if let expectedModal {
            XCTAssertEqual(host.presentedViewController != nil, expectedModal,
                "Only unseen Compass use should automatically present the tutorial video")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            if expectedModal == true {
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            } else {
                host.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
        }
        window.isHidden = true
        window.rootViewController = nil
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let mode = ProcessInfo.processInfo.environment["SNAPSHOT_RECORD"] ?? ""
        let reviewFolder = "/tmp/satellite-compass-tutorial-review"
        let reviewPath = try? String(contentsOfFile: reviewFolder, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultFolder = reviewPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? root.appendingPathComponent(name.hasPrefix("point-source-") ? "Documentation/DesignReview/PointSources" : "Documentation/DesignReview/\(mode == "before" ? "before" : "after")")
        let baseFolder = ProcessInfo.processInfo.environment["SNAPSHOT_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultFolder
        let folder = isSEReview ? baseFolder.appendingPathComponent("se3") : baseFolder
        let url = folder.appendingPathComponent(name + ".png")
        let data = try XCTUnwrap(image.pngData())
        // Playback timing is intentionally live. Assert modal presentation above,
        // and keep a review capture instead of pixel-comparing video frames.
        if expectedModal == true, mode != "before", mode != "after", reviewPath == nil { return }
        if record || mode == "before" || mode == "after" || name.hasPrefix("point-source-") || reviewPath != nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
        } else {
            let baseline = try XCTUnwrap(UIImage(contentsOfFile: url.path), "Missing baseline: \(url.path). Record and review it explicitly.")
            XCTAssertEqual(baseline.size, image.size, name)
            let difference = try pixelDifference(baseline, image)
            if difference >= 0.004 {
                let failures = FileManager.default.temporaryDirectory.appendingPathComponent("SatelliteForecastSnapshotFailures")
                try FileManager.default.createDirectory(at: failures, withIntermediateDirectories: true)
                let actual = failures.appendingPathComponent(name + ".png")
                try data.write(to: actual)
                print("Snapshot actual: \(actual.path)")
            }
            XCTAssertLessThan(difference, 0.004, "\(name): average pixel difference \(difference)")
        }
    }

    private func pixelDifference(_ lhs: UIImage, _ rhs: UIImage) throws -> Double {
        func pixels(_ image: UIImage) throws -> [UInt8] {
            let cg = try XCTUnwrap(image.cgImage)
            var result = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let context = try XCTUnwrap(CGContext(data: &result, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return result
        }
        let a = try pixels(lhs), b = try pixels(rhs)
        guard a.count == b.count else { return 1 }
        return Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count * 255)
    }
}

@MainActor @Observable
private final class CompassTutorialTestState {
    var enabled = false
}

private struct CompassTutorialTriggerHarness: View {
    @Bindable var state: CompassTutorialTestState
    var body: some View {
        PassChartControls(isCompassEnabled: $state.enabled, openChart: {}, openPlanetarium: {})
            .modifier(FirstCompassUseTutorial(isCompassEnabled: state.enabled))
    }
}

@MainActor
struct Fixture {
    let catalog: AppStarCatalog
    let now: Date
    let observer: LatLonAlt
    let info: SatelliteInfo
    let passes: [PassSnapshots]
    let textResource: EphemerideResource
    let session: AppSession
    let trails: SatelliteTrails
    var factory: ScreenFactory { ScreenFactory(session: session) }
    var range: ClosedRange<Double> { now.julianDate...(now.julianDate + 7) }

    init(catalog: AppStarCatalog, now: Date = Date(timeIntervalSince1970: 1622592000), tle: [String]? = nil, observer: LatLonAlt = LatLonAlt(37.486743, -122.226560, 0)) async throws {
        self.observer = observer
        self.catalog = catalog
        self.now = now
        let elements = try tle.map { try Elements($0[0], $0[1], $0[2]) } ?? Elements("ISS (ZARYA)",
            "1 25544U 98067A   21152.92855006  .00000952  00000-0  25634-4 0  9993",
            "2 25544  51.6442 295.0433 0002767  53.3435  75.5612 15.48954251286176")
        let textURL = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-ephemeris.tle")
        try "ISS (ZARYA)\n1 25544U 98067A   21152.92855006  .00000952  00000-0  25634-4 0  9993\n2 25544  51.6442 295.0433 0002767  53.3435  75.5612 15.48954251286176".write(to: textURL, atomically: true, encoding: .utf8)
        textResource = EphemerideResource(fileName: "ISS.tle", fullPath: textURL.path, size: 160, modificationDate: nil)
        info = try await SatelliteInfo.load(elements: elements)
        let snapshots = try info.generateSnapshots(observer: observer, julianDateRange: now.julianDate...(now.julianDate + 7))
        passes = try info.findPasses(observer: observer, coarseSnapshots: snapshots)
        trails = SatelliteTrails(observer: observer, snapshots: snapshots, passSnapshots: passes)
        session = AppSession(catalog: catalog, location: LocationService(resources: .init(authorizationStatus: .authorizedWhenInUse, currentLocation: CLLocation(latitude: observer.lat, longitude: observer.lon))))

    }

    func screens() -> [(String, AnyView)] {
        let pass = passes.first { $0.pass.sunElevationAtTransit < -6 && ($0.pass.highestIlluminated?.elev ?? 0) > 10 } ?? passes[0]
        let date = { now.julianDate }
        let nextPass = NextPass(nextVisiblePass: pass.pass, nextProminentPass: pass.pass)
        let forecast = ForecastModel(client: .init(load: { _, _ in [] },
                                     satelliteInfo: { satellite in satellite == .iss ? self.info : nil }, now: { now }),
                                     issNextPass: .loaded(nextPass), tianheNextPass: .loaded(nextPass))
        let overview = SatelliteOverviewViewImpl(model: forecast,
            input: .init(observer: observer, authorizationStatus: .authorizedWhenInUse),
            navigationPath: .constant(NavigationPath()),
            context: .init(starManager: catalog, julianDateProvider: date),
            singleSatelliteWrappingViewFactory: { factory.detail($0) })
        return [
            ("01-welcome", AnyView(OnboardingView(session: session, onComplete: {}))),
            ("02-predictions-intro", AnyView(OnboardingView(session: session, initialPage: 1, onComplete: {}))),
            ("03-forecast", AnyView(overview)),
            ("04-satellites", AnyView(SatelliteCategoryViewImpl(viewModel: .init(state: .init(observer: observer)), context: .init(starManager: catalog, julianDateProvider: date), listViewFactory: ViewFactory { factory.list($0) }))),
            ("05-satellite-list", AnyView(NavigationStack { SatelliteListView(viewModel: .init(state: .init(satelliteInfo: [.brightest100: .loaded(Map([(info.noradIndex, info)]))])), context: .init(category: .brightest100, julianDateRange: range, observer: observer, starManager: catalog, julianDateProvider: date), allPassesViewFactory: ViewFactory { context in
                AllPassesView(viewModel: .init(state: .init(location: CLLocation(latitude: observer.lat, longitude: observer.lon), satelliteTrails: [info.noradIndex: trails])), context: context, skyChartFactory: ViewFactory { factory.sky($0) }, passViewFactory: ViewFactory { factory.pass($0) })
            }) })),
            ("06-pass-forecast", AnyView(NavigationStack { AllPassesView(viewModel: .init(state: .init(location: CLLocation(latitude: observer.lat, longitude: observer.lon), satelliteTrails: [info.noradIndex: trails])), context: .init(satelliteInfo: info, julianDateRange: range, observer: observer, starManager: catalog, julianDateProvider: date), skyChartFactory: ViewFactory { factory.sky($0) }, passViewFactory: ViewFactory { factory.pass($0) }) })),
            ("07-pass", AnyView(NavigationStack { factory.pass(.init(passIndex: 0, satelliteInfo: info, satelliteCommonName: "ISS (ZARYA)", category: .iss, julianDateRange: range, observer: observer, passSnapshots: pass, starManager: catalog, julianDateProvider: date)) })),
            ("07-pass-compass-off", AnyView(NavigationStack { factory.pass(.init(passIndex: 0, satelliteInfo: info, satelliteCommonName: "ISS (ZARYA)", category: .iss, julianDateRange: range, observer: observer, passSnapshots: pass, starManager: catalog, julianDateProvider: date), isCompassEnabled: false) })),
            ("08-detailed-sky", AnyView(DetailedPassView(context: .init(satelliteInfo: info, category: .iss, julianDateRange: range, observer: observer, passSnapshots: pass, starManager: catalog, julianDateProvider: date), skyChartFactory: ViewFactory { factory.sky($0) }))),
            ("09-sky-now", AnyView(RealtimeSkyViewImpl(viewModel: .init(state: .init(observer: observer)), context: .init(basicChartConfigs: .init(), backgroundSkyConfigs: .preset, satelliteMagToRadiusFunction: .default, starManager: catalog, julianDateProvider: { pass.pass.rise.julianDate }), backgroundSkyViewFactory: ViewFactory { factory.background($0) }))),
            ("10-settings", AnyView(NativeSettingsView(session: session))),
            ("11-location", AnyView(NavigationStack { LocationSettingsView(state: .init(currentLocation: CLLocation(latitude: observer.lat, longitude: observer.lon)), selectLocation: { _ in }) })),
            ("12-alarms", AnyView(NavigationStack { AlarmSettingsView(notifications: [], deleteNotifications: { _ in }) })),
            ("13-pass-alarm", AnyView(PassAlarmSettingsModalView(viewModel: .init(), context: .init(satelliteName: "ISS (ZARYA)", category: .iss, passSnapshots: pass, observer: observer)))),
            ("14-ephemerides", AnyView(NavigationStack { EphemeridesManagementView() })),
            ("15-star-detail", AnyView(NavigationStack { SelectedStarLabel(starManager: catalog, star: catalog.brightestStars()[0]).padding().navigationTitle("Star details") })),
            ("17-mission-control", AnyView(MissionControlView(satelliteInfo: info, julianDateProvider: date, julianDateOffset: 0, userLocation: CLLocation(latitude: observer.lat, longitude: observer.lon)))),
            ("18-ephemeris-text", AnyView(NavigationStack { EphemerideTextBrowserView(resource: textResource) })),
            ("19-planetarium", AnyView(PlanetariumView(context: .init(passIndex: 0, satelliteInfo: info, satelliteCommonName: "ISS (ZARYA)", category: .iss, julianDateRange: range, observer: observer, passSnapshots: pass, starManager: catalog, julianDateProvider: date)))),
            ("20-debug", AnyView(DebugMenu(viewModel: .init(state: DebugMenuState(trueJulianDate: now.julianDate, config: .init(), pendingNotifications: [], deliveredNotifications: [], fcmToken: nil))))),
            ("16-night-mode", AnyView(NativeSettingsView(session: session).overlay(Color.red.blendMode(.plusDarker).allowsHitTesting(false)))),
        ].filter { $0.0 != "19-planetarium" || ProcessInfo.processInfo.environment["SNAPSHOT_PLANETARIUM"] == "1" }
    }
}

private struct StoreOverview: SatelliteOverviewView { let content: AnyView; var body: some View { content } }

extension Fixture {
    func storeScreens(tianhePasses: [PassSnapshots], tianheInfo: SatelliteInfo? = nil, featured: Fixture,
                     passChartBackground: BackgroundSkyModel? = nil) async -> [(String, AnyView)] {
        func next(_ passes: [PassSnapshots]) -> NextPass {
            let visible = passes.first { $0.pass.visibility == .visible }
            let prominent = passes.first { $0.pass.visibility == .visible && ($0.pass.highestIlluminated?.elev ?? 0) > 45 }
            return NextPass(nextVisiblePass: visible?.pass, nextProminentPass: prominent?.pass)
        }
        let date = { now.julianDate }
        let forecast = ForecastModel(client: .init(load: { _, _ in [] },
                                     satelliteInfo: { satellite in satellite == .iss ? self.info : tianheInfo }, now: { now }), issNextPass: .loaded(next(passes)), tianheNextPass: .loaded(next(tianhePasses)))
        let overview = AnyView(SatelliteOverviewViewImpl(model: forecast,
            input: .init(observer: observer, authorizationStatus: .authorizedWhenInUse), navigationPath: .constant(NavigationPath()),
            context: .init(starManager: catalog, julianDateProvider: date), singleSatelliteWrappingViewFactory: { factory.detail($0) }))
        let passObserver = featured.observer
        let passRange = featured.range
        let passDate = { featured.now.julianDate }
        let info = featured.info
        let trails = featured.trails
        let passes = featured.passes
        let category: SatelliteCategory = info.noradIndex == 25544 ? .iss : .tianhe
        let passList = AnyView(NavigationStack {
            Color.clear.navigationDestination(isPresented: .constant(true)) {
                AllPassesView(viewModel: .init(state: .init(location: CLLocation(latitude: passObserver.lat, longitude: passObserver.lon), satelliteCategory: category, satelliteTrails: [info.noradIndex: trails])),
                    context: .init(satelliteInfo: info, julianDateRange: passRange, observer: passObserver, starManager: catalog, julianDateProvider: passDate),
                    skyChartFactory: ViewFactory { factory.sky($0) }, passViewFactory: ViewFactory { factory.pass($0) })
            }
        })
        // Feature the strongest genuinely illuminated arc in the forecast window.
        let pass = passes.first { $0.pass.visibility == .visible && $0.pass.sunElevationAtTransit < -10 } ?? passes[0]
        // Match the existing north-up chart screenshot with compass tracking off.
        let passContext = PassViewContext(passIndex: 0, satelliteInfo: info,
            satelliteCommonName: info.noradIndex == 25544 ? "ISS (ZARYA)" : "CSS (TIANHE)", category: category,
            julianDateRange: passRange, observer: passObserver, passSnapshots: pass, starManager: catalog, julianDateProvider: passDate)
        let passView: AnyView
        if let passChartBackground {
            passView = AnyView(PassView(viewModel: PassModel(session: session), context: passContext,
                skyChartFactory: ViewFactory { context in
                    SkyChart(viewModel: SkyChartModel(state: .init(julianDateOffset: session.debug.config.effectiveOffset),
                        renderer: session.renderer), context: context,
                        backgroundSkyViewFactory: ViewFactory {
                            BackgroundSkyView(viewModel: passChartBackground, context: $0)
                        })
                }, passAlarmSettingsFactory: ViewFactory {
                    PassAlarmSettingsModalView(viewModel: PassAlarmModel(session: session), context: $0)
                }, detailedPassViewFactory: ViewFactory {
                    DetailedPassView(context: $0, skyChartFactory: ViewFactory { factory.sky($0) })
                }, isCompassEnabled: false))
        } else {
            passView = AnyView(factory.pass(passContext, isCompassEnabled: false))
        }
        let detail = AnyView(NavigationStack {
            Color.clear.navigationDestination(isPresented: .constant(true)) {
                passView
            }
        })
        // 2.0.0 home: the observation card for the reviewed featured pass, with the other station's
        // later passes in "Coming up". The forecast clock is one hour before the featured rise.
        let featuredCategory: SpecialSatellite = info.noradIndex == 25544 ? .iss : .tianhe
        let otherPasses = (featuredCategory == .iss ? tianhePasses : self.passes)
            .filter { $0.pass.rise.julianDate > pass.pass.rise.julianDate }.map(\.pass)
        let homeNow = featured.now
        let homeModel = ForecastModel(client: .init(
            load: { station, _ in station == featuredCategory ? passes.map(\.pass) : otherPasses },
            satelliteInfo: { station in
                if station == featuredCategory { return info }
                return station == .iss ? self.info : tianheInfo
            }, now: { homeNow }))
        await homeModel.refresh(.init(observer: passObserver))
        // The Satellites tab cards show each station's own next visible pass from the full
        // window, unfiltered, so neither card reads "no visible pass" because of the hero rule.
        let cardsModel = ForecastModel(client: .init(
            load: { station, _ in (station == .iss ? (featuredCategory == .iss ? passes : self.passes) : (featuredCategory == .tianhe ? passes : tianhePasses)).map(\.pass) },
            satelliteInfo: { station in
                if station == featuredCategory { return info }
                return station == .iss ? self.info : tianheInfo
            }, now: { homeNow }))
        await cardsModel.refresh(.init(observer: passObserver))
        let homeContext = SatelliteOverviewViewContext(starManager: catalog, julianDateProvider: passDate)
        // Historical store moments cannot use a live hourly forecast. Render the
        // real weather UI with a deterministic illustrative 16°C partly-cloudy
        // forecast at the fixture clock, without creating a Firebase guest session.
        let homeWeather = HomeWeatherModel(load: { _ in try weatherTestForecast(at: homeNow) }, now: { homeNow })
        await homeWeather.refresh(HomeWeatherLocation(session.location.resources.location!.coordinate))
        let home = AnyView(ObservationHomeView(session: session, model: homeModel, context: homeContext,
            initialPreview: ObservationPreview(info: info, snapshots: pass), weather: homeWeather))
        func root(_ content: AnyView, tab: SatelliteForecast.Tab = .forecast) -> AnyView {
            // The Satellites tab keeps the reviewed home instant so the station cards report the
            // catalogued geography (for example "Over California, US").
            return AnyView(RootView(selectedTab: .constant(tab), settings: session.settings,
                context: .init(starManager: catalog, julianDateProvider: date),
                realtimeSkyViewFactory: { RealtimeSkyViewImpl(viewModel: .init(state: .init(observer: observer)), context: $0, backgroundSkyViewFactory: ViewFactory { factory.background($0) }) },
                satelliteOverviewViewFactory: { _ in StoreOverview(content: content) },
                satelliteCategoryViewFactory: { context in
                    let cards = NativeStationCards(session: session, model: cardsModel, context: context)
                    return SatelliteCategoryViewImpl(viewModel: .init(state: .init(observer: observer)), context: context,
                        listViewFactory: ViewFactory { factory.list($0) },
                        header: AnyView(cards), stationDestination: { AnyView(cards.destination($0)) })
                },
                settingsOverviewFactory: { NativeSettingsView(session: session) },
                alarmsFactory: { AnyView(NativeAlarmsView(session: session)) }))
        }
        let planetariumController = PlanetariumController()
        let planetariumContext = PassViewContext(passIndex: 0, satelliteInfo: info,
            satelliteCommonName: info.noradIndex == 25544 ? "ISS (ZARYA)" : "CSS (TIANHE)", category: category,
            julianDateRange: passRange, observer: passObserver, passSnapshots: pass,
            starManager: catalog, julianDateProvider: passDate)
        let planetarium = AnyView(PlanetariumView(context: planetariumContext, controller: planetariumController)
            .task {
                try? await Task.sleep(for: .milliseconds(750))
                planetariumController.setMotionEnabled(false)
                planetariumController.setOverlays(labels: true, lines: true)
                planetariumController.zoom(by: 100 / planetariumController.fieldOfView)
                planetariumController.pointCamera(azimuth: pass.pass.culmination.azim,
                    elevation: max(25, pass.pass.culmination.elev - 30))
            })
        _ = overview
        return [("01-forecast", root(home)), ("02-pass-chart", root(detail)), ("03-pass-list", root(passList)), ("04-satellites", root(home, tab: .satellites)), ("05-planetarium", planetarium)]
    }
}

private final class StoreHostingController: UIHostingController<AnyView> {
    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

@MainActor @Observable
private final class PassNavigationReviewState {
    var path = NavigationPath()
}

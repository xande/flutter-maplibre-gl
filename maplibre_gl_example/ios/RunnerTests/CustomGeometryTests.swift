import Foundation
import MapLibre
@testable import maplibre_gl
import XCTest

/// The fixtures of `maplibre_gl/test/fixtures/custom_geometry/`, which the
/// Android reader is tested against too.
private let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // RunnerTests
    .deletingLastPathComponent() // ios
    .deletingLastPathComponent() // maplibre_gl_example
    .deletingLastPathComponent() // the repository
    .appendingPathComponent("maplibre_gl/test/fixtures/custom_geometry")

private func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: fixtures.appendingPathComponent("\(name).bin"))
}

/// Every fixture reply against what its `.json` file says it must give: the
/// features, or the rule it breaks.
final class CustomGeometryReplyTests: XCTestCase {
    func testEveryFixtureGivesWhatItsJsonSays() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: fixtures.path)
            .filter { $0.hasSuffix(".bin") }
            .map { String($0.dropLast(4)) }
            .sorted()
        XCTAssertGreaterThanOrEqual(names.count, 30, "expected the fixtures in \(fixtures.path)")
        for name in names {
            let bytes = try fixture(name)
            let json = try Data(contentsOf: fixtures.appendingPathComponent("\(name).json"))
            let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            if let rule = expected["reject"] as? Int {
                do {
                    let features = try CustomGeometryReply.read(bytes)
                    XCTFail("\(name): expected a reject under rule \(rule), read \(features.count) features")
                } catch let error as MalformedReplyError {
                    XCTAssertEqual(error.rule, rule, "\(name): \(error.message)")
                }
            } else {
                let features: [CustomGeometryFeature]
                do {
                    features = try CustomGeometryReply.read(bytes)
                } catch {
                    XCTFail("\(name): rejected: \(error)")
                    continue
                }
                let want = try XCTUnwrap(expected["features"] as? [[String: Any]])
                XCTAssertEqual(features.count, want.count, "\(name): feature count")
                for (i, (w, got)) in zip(want, features).enumerated() {
                    try checkFeature("\(name) feature \(i)", w, got)
                }
            }
        }
    }

    func testARejectAfterGoodFeaturesGivesNone() throws {
        // A valid first feature, then a second one that breaks rule 5: the
        // reader returns no features at all, not the first one.
        let good = try fixture("one_polygon")
        let open = try fixture("open_ring")
        var reply = Data(good.prefix(5))
        reply.append(contentsOf: [2, 0, 0, 0])
        reply.append(good.dropFirst(9))
        reply.append(open.dropFirst(9))
        XCTAssertThrowsError(try CustomGeometryReply.read(reply)) { error in
            XCTAssertEqual((error as? MalformedReplyError)?.rule, 5)
        }
    }

    func testEveryTruncationOfAGoodReplyIsRejected() throws {
        for name in ["one_polygon", "multipolygon", "several_features"] {
            let bytes = try fixture(name)
            for n in 0 ..< bytes.count {
                XCTAssertThrowsError(try CustomGeometryReply.read(Data(bytes.prefix(n))), "\(name) cut to \(n)") {
                    let rule = ($0 as? MalformedReplyError)?.rule
                    XCTAssertTrue(rule == 1 || rule == 2, "\(name) cut to \(n): rule \(String(describing: rule))")
                }
            }
        }
    }

    func testTheShapesAreTheMapLibreFeaturesOfTheirGeometry() throws {
        let shapes = try CustomGeometryReply.read(try fixture("several_features")).map { $0.shape() }
        let polygon = try XCTUnwrap(shapes[0] as? MLNPolygonFeature)
        XCTAssertEqual(polygon.pointCount, 5)
        XCTAssertEqual(polygon.attributes["name"] as? String, "a")
        XCTAssertEqual((polygon.attributes["count"] as? NSNumber)?.int64Value, 1)
        XCTAssertTrue(shapes[1] is MLNPolylineFeature)
        let multi = try XCTUnwrap(shapes[2] as? MLNMultiPolygonFeature)
        XCTAssertEqual(multi.polygons.count, 2)
        XCTAssertEqual(multi.polygons[0].interiorPolygons?.count, 1)
        XCTAssertTrue(try CustomGeometryReply.read(try fixture("multi_line"))[0].shape() is MLNMultiPolylineFeature)
        let hole = try XCTUnwrap(CustomGeometryReply.read(try fixture("polygon_with_hole"))[0].shape() as? MLNPolygonFeature)
        XCTAssertEqual(hole.interiorPolygons?.count, 1)
    }

    private func checkFeature(_ what: String, _ want: [String: Any], _ got: CustomGeometryFeature) throws {
        let geometry = try XCTUnwrap(want["geometry"] as? [String: Any])
        let coordinates = try XCTUnwrap(geometry["coordinates"] as? [Any])
        switch (geometry["type"] as? String, got.geometry) {
        case let ("Polygon", .polygons(polygons)):
            XCTAssertEqual(polygons.count, 1, what)
            assertRings(what, coordinates, polygons[0])
        case let ("MultiPolygon", .polygons(polygons)):
            XCTAssertGreaterThan(polygons.count, 1, what)
            XCTAssertEqual(coordinates.count, polygons.count, what)
            for (p, polygon) in polygons.enumerated() {
                assertRings("\(what) part \(p)", coordinates[p] as? [Any] ?? [], polygon)
            }
        case let ("LineString", .lines(lines)):
            XCTAssertEqual(lines.count, 1, what)
            assertPoints(what, coordinates, lines[0])
        case let ("MultiLineString", .lines(lines)):
            XCTAssertGreaterThan(lines.count, 1, what)
            assertRings(what, coordinates, lines)
        case let (type, geometry):
            XCTFail("\(what): expected \(String(describing: type)), got \(geometry)")
        }
        let properties = try XCTUnwrap(want["properties"] as? [String: [String: Any]])
        XCTAssertEqual(Set(properties.keys), Set(got.properties.keys), "\(what): property keys")
        for (key, spec) in properties {
            let value = got.properties[key]
            switch spec["type"] as? String {
            case "string":
                XCTAssertEqual(value as? String, spec["value"] as? String, "\(what).\(key)")
            case "bool":
                let number = try XCTUnwrap(value as? NSNumber, "\(what).\(key)")
                XCTAssertEqual(CFGetTypeID(number), CFBooleanGetTypeID(), "\(what).\(key) is a boolean")
                XCTAssertEqual(number.boolValue, spec["value"] as? Bool, "\(what).\(key)")
            case "int":
                // An integer NSNumber, so MapLibre gets an integer.
                let number = try XCTUnwrap(value as? NSNumber, "\(what).\(key)")
                XCTAssertFalse(CFNumberIsFloatType(number), "\(what).\(key) is an integer")
                XCTAssertEqual(number.int64Value, Int64(spec["value"] as? String ?? ""), "\(what).\(key)")
            case "double":
                let number = try XCTUnwrap(value as? NSNumber, "\(what).\(key)")
                XCTAssertTrue(CFNumberIsFloatType(number), "\(what).\(key) is a double")
                let expected = try XCTUnwrap((spec["value"] as? NSNumber)?.doubleValue)
                XCTAssertEqual(number.doubleValue, expected, "\(what).\(key)")
                XCTAssertEqual(number.doubleValue.sign, expected.sign, "\(what).\(key) sign")
            case let type:
                XCTFail("\(what).\(key): unknown type \(String(describing: type))")
            }
        }
    }

    private func assertRings(_ what: String, _ want: [Any], _ got: [[CLLocationCoordinate2D]]) {
        XCTAssertEqual(want.count, got.count, "\(what): ring count")
        for (i, ring) in got.enumerated() where i < want.count {
            assertPoints("\(what) ring \(i)", want[i] as? [Any] ?? [], ring)
        }
    }

    private func assertPoints(_ what: String, _ want: [Any], _ got: [CLLocationCoordinate2D]) {
        XCTAssertEqual(want.count, got.count, "\(what): point count")
        for (i, point) in got.enumerated() where i < want.count {
            let p = want[i] as? [NSNumber] ?? []
            XCTAssertEqual(point.longitude, p.first?.doubleValue, "\(what) point \(i) lon")
            XCTAssertEqual(point.latitude, p.last?.doubleValue, "\(what) point \(i) lat")
        }
    }
}

/// The bounded wait of a custom geometry source's tile requests: what each
/// reply, failure and teardown gives MapLibre's worker thread, and that the
/// thread never waits past the timeout.
final class CustomGeometryTilesTests: XCTestCase {
    /// Stands in for the main thread.
    private let main = DispatchQueue(label: "main stand-in")
    private let mainKey = DispatchSpecificKey<Bool>()
    /// Stands in for MapLibre's request threads.
    private let pool = DispatchQueue(label: "pool", attributes: .concurrent)

    private let lock = NSLock()
    private var errors: [(TileErrorKind, String)] = []
    private var asks = 0

    override func setUp() {
        main.setSpecific(key: mainKey, value: true)
    }

    private var onMain: Bool { DispatchQueue.getSpecific(key: mainKey) == true }

    private func tiles(
        timeout: TimeInterval = 2,
        ask: @escaping (Int, Int, Int, @escaping (CustomGeometryTiles.Reply) -> Void) -> Void
    ) -> CustomGeometryTiles {
        CustomGeometryTiles(
            timeout: timeout,
            main: { [main] in main.async(execute: $0) },
            isMainThread: { [unowned self] in onMain },
            ask: { [unowned self] z, x, y, reply in
                XCTAssertTrue(onMain, "ask runs on the main thread")
                lock.lock()
                asks += 1
                lock.unlock()
                ask(z, x, y, reply)
            },
            onError: { [unowned self] _, _, _, kind, message in
                XCTAssertTrue(onMain, "errors are reported on the main thread")
                lock.lock()
                errors.append((kind, message))
                lock.unlock()
            }
        )
    }

    /// Runs `features` on a pool thread and waits for it.
    private func request(_ t: CustomGeometryTiles, _ z: Int = 0, _ x: Int = 0, _ y: Int = 0) -> [CustomGeometryFeature] {
        var result: [CustomGeometryFeature]?
        let done = DispatchSemaphore(value: 0)
        pool.async {
            result = t.features(z: z, x: x, y: y)
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success, "the request ended")
        return result ?? []
    }

    /// Waits until the main stand-in has run everything posted so far.
    private func drainMain() { main.sync {} }

    private var reported: [(TileErrorKind, String)] {
        lock.lock()
        defer { lock.unlock() }
        return errors
    }

    func testAValidReplyGivesItsFeatures() throws {
        let bytes = try fixture("several_features")
        let t = tiles { _, _, _, reply in reply(.success(bytes)) }
        XCTAssertEqual(request(t, 3, 1, 2).count, 3)
        drainMain()
        XCTAssertTrue(reported.isEmpty)
    }

    func testTheAskCarriesTheTile() {
        var seen: [[Int]] = []
        let t = tiles { z, x, y, reply in
            seen.append([z, x, y])
            reply(.success(nil))
        }
        _ = request(t, 14, 8714, 5686)
        XCTAssertEqual(seen, [[14, 8714, 5686]])
    }

    func testANullReplyIsAnEmptyTileWithNoError() {
        let t = tiles { _, _, _, reply in reply(.success(nil)) }
        XCTAssertTrue(request(t).isEmpty)
        drainMain()
        XCTAssertTrue(reported.isEmpty)
    }

    func testAnErrorReplyIsAnEmptyTileAndAnError() {
        let t = tiles { _, _, _, reply in
            reply(.failure(PigeonError(code: "error", message: "the answerer threw", details: nil)))
        }
        XCTAssertTrue(request(t).isEmpty)
        drainMain()
        XCTAssertEqual(reported.map { $0.0 }, [.replyError])
        XCTAssertEqual(reported.first?.1, "the answerer threw")
    }

    func testAMalformedReplyIsAnEmptyTileAndAnError() throws {
        let bytes = try fixture("open_ring")
        let t = tiles { _, _, _, reply in reply(.success(bytes)) }
        XCTAssertTrue(request(t).isEmpty)
        drainMain()
        XCTAssertEqual(reported.map { $0.0 }, [.malformedReply])
        XCTAssertTrue(reported.first?.1.hasPrefix("rule 5") ?? false, reported.first?.1 ?? "")
    }

    func testNoReplyEndsAtTheTimeoutAndALateReplyIsDropped() throws {
        var late: ((CustomGeometryTiles.Reply) -> Void)?
        let t = tiles(timeout: 0.2) { _, _, _, reply in late = reply }
        let start = Date()
        XCTAssertTrue(request(t).isEmpty)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertTrue((0.19 ... 1.5).contains(elapsed), "waited \(elapsed) s")
        drainMain()
        XCTAssertEqual(reported.map { $0.0 }, [.timeout])
        // The reply comes after all: nothing happens.
        let bytes = try fixture("one_polygon")
        main.sync { late?(.success(bytes)) }
        drainMain()
        XCTAssertEqual(reported.count, 1)
    }

    func testCloseReleasesAWaitingRequestAtOnceWithNoError() {
        let asked = DispatchSemaphore(value: 0)
        let t = tiles(timeout: 60) { _, _, _, _ in asked.signal() }
        var result: [CustomGeometryFeature]?
        let done = DispatchSemaphore(value: 0)
        pool.async {
            result = t.features(z: 0, x: 0, y: 0)
            done.signal()
        }
        XCTAssertEqual(asked.wait(timeout: .now() + 5), .success)
        let start = Date()
        t.close()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(result?.isEmpty, true)
        drainMain()
        XCTAssertTrue(reported.isEmpty)
    }

    func testAnErrorStillQueuedWhenTheSourceClosesIsNotReported() {
        // The main stand-in is busy until the request has queued its error
        // and the source has closed.
        let gate = DispatchSemaphore(value: 0)
        let t = tiles { _, _, _, reply in
            reply(.failure(PigeonError(code: "error", message: "no data", details: nil)))
            _ = gate.wait(timeout: .now() + 5)
        }
        XCTAssertTrue(request(t).isEmpty)
        t.close()
        gate.signal()
        drainMain()
        XCTAssertTrue(reported.isEmpty)
    }

    func testARequestAfterCloseIsEmptyAndAsksNothing() throws {
        let bytes = try fixture("one_polygon")
        let t = tiles { _, _, _, reply in reply(.success(bytes)) }
        t.close()
        XCTAssertTrue(request(t).isEmpty)
        drainMain()
        XCTAssertEqual(asks, 0)
        XCTAssertTrue(reported.isEmpty)
    }

    func testARequestOnTheMainThreadIsEmptyAndAsksNothing() throws {
        let bytes = try fixture("one_polygon")
        let t = tiles { _, _, _, reply in reply(.success(bytes)) }
        let features = main.sync { t.features(z: 0, x: 0, y: 0) }
        XCTAssertTrue(features.isEmpty)
        XCTAssertEqual(asks, 0)
    }

    func testManyRequestsRacingAClosingSourceAllEndInTime() throws {
        // 200 rounds: four threads ask, the replies come late, early or
        // never, and close comes at a random moment. Every request ends
        // within the timeout plus a margin, and no timeout follows the close.
        let bytes = try fixture("one_polygon")
        for round in 0 ..< 200 {
            lock.lock()
            errors.removeAll()
            lock.unlock()
            let t = tiles(timeout: 0.3) { [pool] _, _, _, reply in
                switch Int.random(in: 0 ..< 3) {
                case 0: reply(.success(bytes))
                case 1:
                    let delay = Double(Int.random(in: 0 ..< 5)) / 1000
                    pool.asyncAfter(deadline: .now() + delay) { reply(.success(nil)) }
                default: break // never answered
                }
            }
            let group = DispatchGroup()
            for i in 0 ..< 4 {
                pool.async(group: group) { _ = t.features(z: 5, x: i, y: round % 32) }
            }
            Thread.sleep(forTimeInterval: Double(Int.random(in: 0 ..< 3)) / 1000)
            t.close()
            XCTAssertEqual(group.wait(timeout: .now() + 2), .success, "round \(round)")
            drainMain()
            XCTAssertFalse(reported.contains { $0.0 == .timeout }, "round \(round): \(reported)")
        }
    }
}

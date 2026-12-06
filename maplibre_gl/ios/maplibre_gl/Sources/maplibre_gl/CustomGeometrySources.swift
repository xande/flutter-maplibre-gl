import Flutter
import Foundation
import MapLibre

/// The data source of one custom geometry source. MLNComputedShapeSource
/// holds it weakly, so `CustomGeometrySources` holds it for as long as the
/// source is on the map.
final class CustomGeometryDataSource: NSObject, MLNComputedShapeSourceDataSource {
    let tiles: CustomGeometryTiles

    init(tiles: CustomGeometryTiles) {
        self.tiles = tiles
    }

    func featuresInTileAt(x: UInt, y: UInt, zoomLevel: UInt) -> [MLNShape & MLNFeature] {
        tiles.features(z: Int(zoomLevel), x: Int(x), y: Int(y)).map { $0.shape() }
    }
}

/// The custom geometry sources of one map, whose tiles MapLibre asks of Dart
/// through `ask`. Used on the main thread only, except by the tile requests,
/// which `CustomGeometryTiles` serves on MapLibre's own threads.
///
/// An add made without a loaded style waits for the next style load. A source
/// leaves this registry when it is removed, when the style that holds it is
/// replaced and when the map goes; its waiting requests then end at once with
/// an empty tile.
final class CustomGeometrySources {
    typealias Ask = (_ sourceId: String, _ z: Int, _ x: Int, _ y: Int,
                     _ reply: @escaping (CustomGeometryTiles.Reply) -> Void) -> Void
    typealias OnError = (PgCustomGeometryTileError) -> Void

    private struct OnMap {
        let source: MLNComputedShapeSource
        /// Held here, as the source holds it weakly.
        let dataSource: CustomGeometryDataSource
    }

    private struct Queued {
        let sourceId: String
        let options: PgCustomGeometrySourceOptions
        let result: FlutterResult
    }

    private let ask: Ask
    private let onError: OnError
    private var onMap: [String: OnMap] = [:]
    /// The sources of a style being replaced, kept until the next style
    /// loads: the old style may still hold them until then.
    private var dropped: [OnMap] = []
    private var queued: [Queued] = []
    /// The style the sources go to; nil while none has loaded, or while the
    /// one that replaces it loads.
    private var style: MLNStyle?

    init(ask: @escaping Ask, onError: @escaping OnError) {
        self.ask = ask
        self.onError = onError
    }

    /// Adds the source now, or at the next style load when no style is loaded.
    func add(sourceId: String, options: PgCustomGeometrySourceOptions, result: @escaping FlutterResult) {
        if queued.contains(where: { $0.sourceId == sourceId }) {
            result(MethodCallError.sourceAlreadyExists(sourceId: sourceId).flutterError)
            return
        }
        guard let style = style else {
            queued.append(Queued(sourceId: sourceId, options: options, result: result))
            return
        }
        if style.source(withIdentifier: sourceId) != nil {
            result(MethodCallError.sourceAlreadyExists(sourceId: sourceId).flutterError)
            return
        }
        addNow(style, sourceId, options)
        result(nil)
    }

    /// A style finished loading: the queued adds go to it, in the order they were made.
    func styleLoaded(_ style: MLNStyle) {
        self.style = style
        dropped.removeAll()
        let adds = queued
        queued.removeAll()
        for add in adds {
            if style.source(withIdentifier: add.sourceId) != nil {
                add.result(MethodCallError.sourceAlreadyExists(sourceId: add.sourceId).flutterError)
            } else {
                addNow(style, add.sourceId, add.options)
                add.result(nil)
            }
        }
    }

    /// The style that held the sources is being replaced.
    func styleDropped() {
        style = nil
        for entry in onMap.values { entry.dataSource.tiles.close() }
        dropped.append(contentsOf: onMap.values)
        onMap.removeAll()
    }

    /// The map goes: every source goes, and every queued add answers `error`.
    func tornDown(_ error: FlutterError) {
        styleDropped()
        let adds = queued
        queued.removeAll()
        for add in adds { add.result(error) }
    }

    /// Ends a queued add of `sourceId` with SOURCE_REMOVED. True when there
    /// was one, so the remove needs no style.
    func cancelQueued(_ sourceId: String) -> Bool {
        guard let index = queued.firstIndex(where: { $0.sourceId == sourceId }) else { return false }
        let add = queued.remove(at: index)
        add.result(FlutterError(
            code: "SOURCE_REMOVED",
            message: "The source '\(sourceId)' was removed before a style loaded.",
            details: nil
        ))
        return true
    }

    /// The style removed the source `sourceId`.
    func removed(_ sourceId: String) {
        onMap.removeValue(forKey: sourceId)?.dataSource.tiles.close()
    }

    func invalidate(sourceId: String, bounds: PgLatLngBounds?, result: @escaping FlutterResult) {
        if queued.contains(where: { $0.sourceId == sourceId }) {
            // No tile has been asked for yet.
            result(nil)
            return
        }
        guard let entry = onMap[sourceId] else {
            result(FlutterError(
                code: "SOURCE_NOT_FOUND",
                message: "No custom geometry source '\(sourceId)' on the map.",
                details: nil
            ))
            return
        }
        if let bounds = bounds {
            entry.source.invalidateBounds(MLNCoordinateBounds(
                sw: CLLocationCoordinate2D(latitude: bounds.southwest.latitude, longitude: bounds.southwest.longitude),
                ne: CLLocationCoordinate2D(latitude: bounds.northeast.latitude, longitude: bounds.northeast.longitude)
            ))
        } else {
            entry.source.invalidateBounds(Self.world)
        }
        result(nil)
    }

    private func addNow(_ style: MLNStyle, _ sourceId: String, _ options: PgCustomGeometrySourceOptions) {
        let ask = self.ask
        let onError = self.onError
        let tiles = CustomGeometryTiles(
            timeout: TimeInterval(options.replyTimeoutMs) / 1000,
            main: { DispatchQueue.main.async(execute: $0) },
            isMainThread: { Thread.isMainThread },
            ask: { z, x, y, reply in ask(sourceId, z, x, y, reply) },
            onError: { z, x, y, kind, message in
                onError(PgCustomGeometryTileError(
                    sourceId: sourceId,
                    z: Int64(z),
                    x: Int64(x),
                    y: Int64(y),
                    kind: Self.errorKind(kind),
                    message: message
                ))
            }
        )
        let dataSource = CustomGeometryDataSource(tiles: tiles)
        let source = MLNComputedShapeSource(
            identifier: sourceId,
            dataSource: dataSource,
            options: [
                .minimumZoomLevel: NSNumber(value: options.minZoom),
                .maximumZoomLevel: NSNumber(value: options.maxZoom),
                .buffer: NSNumber(value: options.buffer),
                .simplificationTolerance: NSNumber(value: options.tolerance),
                .clipsCoordinates: NSNumber(value: options.clip),
                .wrapsCoordinates: NSNumber(value: options.wrap),
            ]
        )
        style.addSource(source)
        onMap[sourceId] = OnMap(source: source, dataSource: dataSource)
    }

    private static func errorKind(_ kind: TileErrorKind) -> PgCustomGeometryTileErrorKind {
        switch kind {
        case .timeout: return .timeout
        case .replyError: return .replyError
        case .malformedReply: return .malformedReply
        }
    }

    /// Every tile: the latitudes of Web Mercator's square, every longitude.
    private static let world = MLNCoordinateBounds(
        sw: CLLocationCoordinate2D(latitude: -85.05112878, longitude: -180),
        ne: CLLocationCoordinate2D(latitude: 85.05112878, longitude: 180)
    )
}

import Capacitor
import CoreLocation
import Foundation
import UIKit
import WebKit

/// CampusFence — geofence wake-up for the Mikata auto-attendance feature.
///
/// Design (2026-12-08, replaces the continuous background watcher on iOS):
/// - The JS side registers a few generous CLCircularRegions ("fences")
///   covering the campus. Region monitoring is done by iOS itself, so no
///   location updates run while the app is in the background and the iOS
///   location arrow does NOT stay lit.
/// - When the device enters a fence, iOS wakes (or relaunches, if the app
///   was terminated) the app; this plugin then takes ONE one-shot fix via
///   `requestLocation()` and hands it to JS as a `fenceEnter` event. The JS
///   side runs the exact same precise judgement (`geoOnCampusAt`) and
///   attendance gate as the foreground path, so the generous fence radius
///   never decides attendance by itself.
/// - Round 53: presence records ARE persisted on-device (UserDefaults)
///   so a fix taken while the JS side was not running is not lost. The
///   record is the source of truth: `finishFix` persists FIRST, then
///   notifies/delivers, and JS acknowledges processed records via
///   `ackPresence`. Coordinates stay on this device only — they are
///   never sent anywhere and are deleted once JS has judged them.
/// - Round 63: `unregisterFences` must NOT delete the presence store,
///   and stopping CLMonitor must NOT remove its condition. An OFF
///   toggle (or an account whose saved state is OFF being restored)
///   used to wipe every unjudged record plus the monitor's lastEvent,
///   so a later re-enable could never judge those days. Records now
///   survive unregistering; JS-side ack (judged-first) is the only
///   deletion path, and the ring cap bounds what can linger.
/// - Round 54: Significant Location Change (SLC) monitoring runs
///   ALONGSIDE the fences as a second wake-up source. SLC needs
///   authorizedAlways to relaunch a terminated app, so it is started
///   only in that state (under WhenInUse it could never wake the app;
///   the fences + foreground path cover that case, and SLC starts
///   automatically if the user later upgrades to Always). An SLC
///   delivery goes through the SAME presence store: the fix is
///   persisted first, then delivered as a `fenceEnter` hint, so the JS
///   re-judgement path consumes it identically to a fence fix.
///   Honest limit (Apple DTS position): after a swipe force-quit, a
///   system flag can block ALL background relaunch (fences and SLC
///   alike) and there is no documented workaround. The guaranteed
///   path is the next manual launch: `load()` / `registerFences`
///   re-ask `requestState`, and the JS drain judges the stored fix.
/// - `startUpdatingLocation` is never called anywhere in this plugin.
///
/// - Round 55: CLMonitor (iOS 17+) runs ALONGSIDE the fences and SLC as
///   a third, additive source. Its records persist across launches, so
///   an entry that happened while the app was terminated can still be
///   recovered at the next launch: the events stream delivers pending
///   transitions (persisted into the same presence store, with the
///   event's own date), and `getMonitorState` exposes the record's
///   lastEvent (state + date) for the JS reconciliation. The fences
///   remain the mainstay; CLMonitor is never a replacement. Only the
///   campus-center condition is monitored (the resulting fix is judged
///   by the usual centre+buildings logic on the JS side).
/// - Round 68: duplicate one-shot fixes for a single arrival are
///   collapsed (see handleEntry). The several entry paths that fire
///   on one wake no longer each take a background fix when a stored
///   fix ≤120 s old already evidences the arrival — this lowers how
///   often iOS shows its periodic background-location reminder. The
///   reminder itself is an iOS system dialog and cannot be removed;
///   SLC deliveries remain a separate, un-throttleable wake source.
///
/// Terminated-app relaunch: region definitions + the enabled flag are kept
/// in UserDefaults. On `load()` (which also runs when iOS relaunches the
/// app for a region event) monitoring is restored and `requestState` is
/// asked for each region; an `.inside` answer is treated as an entry, the
/// resulting fix is buffered, and the JS side drains it via
/// `getPendingFixes()` right after its boot-time `registerFences` call.
@objc(CampusFencePlugin)
public class CampusFencePlugin: CAPPlugin, CAPBridgedPlugin, CLLocationManagerDelegate {
    public let identifier = "CampusFencePlugin"
    public let jsName = "CampusFence"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "registerFences", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "unregisterFences", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getPendingFixes", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getAuthorizationStatus", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestCurrentFix", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "openAppSettings", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestAlwaysAuthorization", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getStoredPresence", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ackPresence", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getMonitorState", returnType: CAPPluginReturnPromise)
    ]

    private let defaultsRegionsKey = "campusFence.regions.v1"
    private let defaultsEnabledKey = "campusFence.enabled.v1"
    private let defaultsPresenceKey = "campusFence.presence.v1"
    private let defaultsPresenceSeqKey = "campusFence.presenceSeq.v1"
    private let defaultsSLCKey = "campusFence.slc.v1"
    private let defaultsMonitorKey = "campusFence.clmonitor.v1"
    /// round74 (2026-12-21): last launched app "short (build)" string —
    /// the gate for the one-time WKWebView HTTP-cache clear on build
    /// change (same shape as Komazawa master58).
    private let defaultsLaunchedBuildKey = "mikata.launchedBuild.v1"

    /// CLMonitor (iOS 17+) helper holder. Stored as Any because the
    /// helper type does not exist on the iOS 15 deployment target;
    /// every access is inside an @available(iOS 17.0, *) helper method
    /// below. ALL CLMonitor API interaction lives inside
    /// CampusMonitorHelper (end of this file) — the plugin class
    /// itself never names the CLMonitor type and only ever hands the
    /// helper plain values, awaiting it inside detached Tasks.
    /// (Round 56: the round 55 inline version failed CI SwiftCompile;
    /// this isolation is the conservative form. Round 58: the helper
    /// became an actor to serialize its state — see its doc comment.)
    private var monitorHelperHolder: Any?
    private var monitorActive = false
    private let monitorName = "campusFenceMonitor"
    private let monitorConditionId = "campus-center"

    /// True while Significant Location Change monitoring is running in
    /// this process. The persisted flag (defaultsSLCKey) records that
    /// it should be restored on relaunch.
    private var slcActive = false

    private let manager = CLLocationManager()
    private var managerReady = false

    /// Fixes that arrived while no JS listener was attached yet
    /// (terminated-app relaunch). In memory only, capped at 5.
    private var pendingFixes: [PluginCallResultData] = []

    /// One-shot fix state (at most one requestLocation in flight).
    private var fixInFlight = false
    private var fixRegionId: String = ""
    private var fixTimeoutWork: DispatchWorkItem?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var currentFixCall: CAPPluginCall?
    private var alwaysAuthCall: CAPPluginCall?
    /// Best coarse fix (>250 m) seen while waiting for a precise one.
    /// Delivered for map display only if nothing better arrives; the JS
    /// side never uses coarse fixes for attendance judgement.
    private var pendingCoarseFix: CLLocation?
    private var coarseWork: DispatchWorkItem?

    // MARK: - Lifecycle

    @objc public override func load() {
        clearWebHTTPCacheIfBuildChanged()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.manager.delegate = self
            self.manager.desiredAccuracy = kCLLocationAccuracyBest
            // Deliberately NOT set: allowsBackgroundLocationUpdates — that
            // flag is only for continuous updates, which this plugin never
            // starts. Region monitoring + one-shot fixes do not need it.
            self.managerReady = true
            self.restoreMonitoringIfNeeded(requestState: true)
        }
    }

    /// round74 (2026-12-21, following Komazawa master58): on the first
    /// launch after the app version/build changes, remove ONLY the
    /// WKWebView HTTP caches (disk + memory) from the default website
    /// data store, so the new build can never be served the previous
    /// build's cached web files. The removal set contains exactly
    /// those two cache types and nothing else: local storage, session
    /// storage, IndexedDB, cookies and all other website data types
    /// are left untouched, so app data and the Firebase Auth session
    /// (IndexedDB-backed web persistence) survive. Gated by a
    /// UserDefaults record of the last launched "short (build)"
    /// string; launches of the same build do nothing.
    private func clearWebHTTPCacheIfBuildChanged() {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String) ?? ""
        let build = (info?["CFBundleVersion"] as? String) ?? ""
        let current = short + " (" + build + ")"
        let defaults = UserDefaults.standard
        if defaults.string(forKey: defaultsLaunchedBuildKey) == current { return }
        defaults.set(current, forKey: defaultsLaunchedBuildKey)
        let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        WKWebsiteDataStore.default().removeData(
            ofTypes: cacheTypes,
            modifiedSince: Date(timeIntervalSince1970: 0)) { }
    }

    // MARK: - Plugin methods (called from JS)

    @objc func registerFences(_ call: CAPPluginCall) {
        guard let raw = call.getArray("regions"), !raw.isEmpty else {
            return call.reject("registerFences: 'regions' must be a non-empty array")
        }
        var regions: [PluginCallResultData] = []
        for item in raw {
            guard let dict = item as? [String: Any],
                  let lat = Self.doubleValue(dict["latitude"] ?? dict["lat"]),
                  let lon = Self.doubleValue(dict["longitude"] ?? dict["lon"]),
                  let radius = Self.doubleValue(dict["radiusM"] ?? dict["radius"]) else {
                return call.reject("registerFences: each region needs numeric latitude/longitude/radiusM")
            }
            let id = (dict["id"] as? String) ?? "campus"
            regions.append(["id": id, "latitude": lat, "longitude": lon, "radius": radius])
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve() }
            self.ensureManager()
            // Persist so a terminated app can restore monitoring on relaunch.
            UserDefaults.standard.set(regions, forKey: self.defaultsRegionsKey)
            UserDefaults.standard.set(true, forKey: self.defaultsEnabledKey)

            let status = self.manager.authorizationStatus
            if status == .notDetermined {
                // First ask. iOS shows the permission prompt; monitoring is
                // started from locationManagerDidChangeAuthorization once
                // the user decides.
                self.manager.requestAlwaysAuthorization()
            }
            let monitoring = self.startMonitoring(regions: regions)
            self.startSLCIfAppropriate()
            self.startMonitorIfAppropriate()
            // If we are already inside a fence, that counts as an entry.
            for region in self.monitoredRegions(ours: regions) {
                self.manager.requestState(for: region)
            }
            call.resolve([
                "status": Self.authString(status),
                "monitoring": monitoring
            ])
        }
    }

    @objc func unregisterFences(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve() }
            self.ensureManager()
            let ids = Set(self.persistedRegions().map { $0["id"] as? String ?? "" })
            UserDefaults.standard.set(false, forKey: self.defaultsEnabledKey)
            UserDefaults.standard.removeObject(forKey: self.defaultsRegionsKey)
            for region in self.manager.monitoredRegions where ids.contains(region.identifier) {
                self.manager.stopMonitoring(for: region)
            }
            self.pendingFixes.removeAll()
            self.stopSLC()
            self.stopMonitor()
            // Round 63: the presence store is deliberately NOT cleared
            // here. Unjudged records must survive an OFF period so a
            // later re-enable can still judge their days (JS acks only
            // records whose sessions have been judged).
            call.resolve(["status": Self.authString(self.manager.authorizationStatus)])
        }
    }

    @objc func getPendingFixes(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["fixes": []]) }
            let fixes = self.pendingFixes
            self.pendingFixes.removeAll()
            call.resolve(["fixes": fixes])
        }
    }

    /// Stored presence records (round 53). Returns every record JS has
    /// not acknowledged yet; JS judges them and then calls ackPresence.
    @objc func getStoredPresence(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["entries": []]) }
            call.resolve(["entries": self.storedPresence()])
        }
    }

    /// Removes stored presence records with id <= upToId. Records JS has
    /// not processed yet are never removed, so nothing is lost if the
    /// app dies between delivery and acknowledgement.
    @objc func ackPresence(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["remaining": 0]) }
            let upTo = call.getDouble("upToId") ?? 0
            let kept = self.storedPresence().filter { (Self.doubleValue($0["id"]) ?? 0) > upTo }
            UserDefaults.standard.set(kept, forKey: self.defaultsPresenceKey)
            call.resolve(["remaining": kept.count])
        }
    }

    @objc func getAuthorizationStatus(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["status": "unknown"]) }
            self.ensureManager()
            call.resolve(["status": Self.authString(self.manager.authorizationStatus)])
        }
    }

    /// Always-Allow upgrade re-request. JS shows its own explanation
    /// first and only calls this after the user taps to proceed, because
    /// iOS shows the upgrade prompt only once. Resolves with the
    /// resulting authorization status.
    @objc func requestAlwaysAuthorization(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["status": "unknown"]) }
            self.ensureManager()
            let status = self.manager.authorizationStatus
            guard status == .authorizedWhenInUse || status == .notDetermined else {
                return call.resolve(["status": Self.authString(status)])
            }
            self.alwaysAuthCall = call
            self.manager.requestAlwaysAuthorization()
            // If iOS does not show a prompt (already asked), no delegate
            // callback may come; resolve with the current status then.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self, let pending = self.alwaysAuthCall else { return }
                self.alwaysAuthCall = nil
                pending.resolve(["status": Self.authString(self.manager.authorizationStatus)])
            }
        }
    }

    /// Opens this app's page in iOS Settings (location permission etc.).
    @objc func openAppSettings(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            call.resolve()
        }
    }

    /// Explicit one-shot position request from JS (e.g. when the campus
    /// map is opened away from any fence). This reuses the exact same
    /// one-shot machinery as a fence entry — `requestLocation()`, the
    /// 12 s timeout and the fresh-cache fallback in `handleEntry` — and
    /// resolves with the same fix dictionary a `fenceEnter` event carries.
    @objc func requestCurrentFix(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["status": "unavailable"]) }
            self.ensureManager()
            let status = self.manager.authorizationStatus
            if status == .denied || status == .restricted {
                return call.resolve(["status": "unavailable", "auth": Self.authString(status)])
            }
            if self.currentFixCall != nil {
                return call.reject("requestCurrentFix: a current fix request is already in flight")
            }
            self.currentFixCall = call
            self.handleEntry(regionId: "current")
        }
    }

    // MARK: - Region monitoring setup

    private func ensureManager() {
        if !managerReady {
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyBest
            managerReady = true
        }
    }

    private func persistedRegions() -> [PluginCallResultData] {
        return UserDefaults.standard.array(forKey: defaultsRegionsKey) as? [PluginCallResultData] ?? []
    }

    private func restoreMonitoringIfNeeded(requestState: Bool) {
        guard UserDefaults.standard.bool(forKey: defaultsEnabledKey) else { return }
        let regions = persistedRegions()
        guard !regions.isEmpty else { return }
        _ = startMonitoring(regions: regions)
        // SLC was running before this process died: restore it too.
        if UserDefaults.standard.bool(forKey: defaultsSLCKey) {
            startSLCIfAppropriate()
        }
        if UserDefaults.standard.bool(forKey: defaultsMonitorKey) {
            startMonitorIfAppropriate()
        }
        if requestState {
            for region in monitoredRegions(ours: regions) {
                manager.requestState(for: region)
            }
        }
    }

    // MARK: - Significant Location Change (round 54)

    /// Starts SLC monitoring when attendance is enabled and the app
    /// holds authorizedAlways. Under WhenInUse SLC is deliberately NOT
    /// started: it cannot relaunch a terminated app in that state, so
    /// it would add nothing over the fences; it starts automatically
    /// from locationManagerDidChangeAuthorization if the user upgrades
    /// to Always later.
    private func startSLCIfAppropriate() {
        guard UserDefaults.standard.bool(forKey: defaultsEnabledKey) else { return }
        guard manager.authorizationStatus == .authorizedAlways else { return }
        guard CLLocationManager.significantLocationChangeMonitoringAvailable() else { return }
        if !slcActive {
            manager.startMonitoringSignificantLocationChanges()
            slcActive = true
        }
        UserDefaults.standard.set(true, forKey: defaultsSLCKey)
    }

    private func stopSLC() {
        if slcActive {
            manager.stopMonitoringSignificantLocationChanges()
            slcActive = false
        }
        UserDefaults.standard.set(false, forKey: defaultsSLCKey)
    }

    /// Handles a location delivered by SLC (i.e. NOT by the one-shot
    /// requestLocation machinery). Same contract as a fence fix:
    /// persist FIRST into the presence store, then deliver a
    /// `fenceEnter` hint (or buffer it for the boot-time drain).
    /// Dedupes against the newest stored fix: a fence entry and an SLC
    /// delivery for the same arrival typically land seconds apart, and
    /// one stored fix is enough for the JS re-judgement.
    private func handleSLCLocation(_ location: CLLocation) {
        if location.horizontalAccuracy < 0 { return }
        // SLC can hand back a stale cached location on start; a fix
        // older than 10 minutes says nothing about being here now.
        if Date().timeIntervalSince(location.timestamp) > 600 { return }
        let tsMs = Int(location.timestamp.timeIntervalSince1970 * 1000)
        if let lastFix = storedPresence().last(where: { ($0["kind"] as? String) == "fix" }),
           let lastTs = Self.doubleValue(lastFix["time"]),
           abs(tsMs - Int(lastTs)) <= 120000 {
            return // a fence fix for this arrival is already stored
        }
        persistPresence(regionId: "slc", kind: "fix", location: location)
        let fix: PluginCallResultData = [
            "regionId": "slc",
            "latitude": location.coordinate.latitude,
            "longitude": location.coordinate.longitude,
            "accuracy": location.horizontalAccuracy,
            "time": NSNumber(value: tsMs)
        ]
        if hasListeners("fenceEnter") {
            notifyListeners("fenceEnter", data: fix)
        } else {
            pendingFixes.append(fix)
            if pendingFixes.count > 5 {
                pendingFixes.removeFirst(pendingFixes.count - 5)
            }
        }
    }

    /// Starts monitoring the given regions. Returns how many of them are
    /// now monitored. Does nothing when authorization is denied/restricted
    /// (region monitoring cannot work then; JS is told via the status).
    @discardableResult
    private func startMonitoring(regions: [PluginCallResultData]) -> Int {
        let status = manager.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return 0 }
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return 0 }
        var count = 0
        for region in monitoredRegions(ours: regions) {
            manager.startMonitoring(for: region)
            count += 1
        }
        return count
    }

    private func monitoredRegions(ours regions: [PluginCallResultData]) -> [CLCircularRegion] {
        var result: [CLCircularRegion] = []
        for dict in regions {
            guard let lat = Self.doubleValue(dict["latitude"] ?? dict["lat"]),
                  let lon = Self.doubleValue(dict["longitude"] ?? dict["lon"]),
                  let radius = Self.doubleValue(dict["radius"] ?? dict["radiusM"]) else { continue }
            var r = radius
            let maxDistance = manager.maximumRegionMonitoringDistance
            if maxDistance > 0 {
                r = min(r, maxDistance)
            }
            r = max(r, 100) // iOS regions below ~100 m are unreliable
            let region = CLCircularRegion(
                center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                radius: r,
                identifier: (dict["id"] as? String) ?? "campus")
            region.notifyOnEntry = true
            // Round 55: exits are tracked too. Attendance requires
            // presence DURING a class period, so the JS side builds
            // stay intervals (entry -> exit) from the presence store
            // and only records when an interval overlaps the period.
            region.notifyOnExit = true
            result.append(region)
        }
        return result
    }

    // MARK: - Presence persistence (round 53)

    private func storedPresence() -> [PluginCallResultData] {
        return UserDefaults.standard.array(forKey: defaultsPresenceKey) as? [PluginCallResultData] ?? []
    }

    /// Appends one presence record and trims the ring to the last 600.
    /// (Round 61: raised from 20 — on busy days the 20-record ring
    /// evicted entry evidence before the start-time judgement could use
    /// it, and JS now retains records for a 14-day retroactive window.
    /// Round 63: raised again to 600 and bare "entry" records are
    /// deduped — every launch used to persist up to 3 region entries
    /// from requestState (plus 3 more from registerFences, plus one per
    /// explicit fix request), so on a busy day the ring churned through
    /// its whole capacity and could evict still-unjudged evidence. A
    /// bare entry within 120 s of the newest entry/fix adds no
    /// information — the stay is already open — so it is not stored.
    /// An entry right after an "exit" is always stored.)
    /// Called on every fence entry (kind "entry", no coordinates yet)
    /// and again when the resulting one-shot fix lands (kind "fix").
    private func persistPresence(regionId: String, kind: String, location: CLLocation?) {
        var all = storedPresence()
        if kind == "entry", location == nil, let last = all.last,
           let lastKind = last["kind"] as? String, lastKind == "entry" || lastKind == "fix",
           let lastTs = Self.doubleValue(last["time"]),
           Date().timeIntervalSince1970 * 1000 - lastTs < 120000 {
            return
        }
        let seq = UserDefaults.standard.integer(forKey: defaultsPresenceSeqKey) + 1
        UserDefaults.standard.set(seq, forKey: defaultsPresenceSeqKey)
        var record: PluginCallResultData = [
            "id": seq,
            "regionId": regionId,
            "kind": kind,
            "time": NSNumber(value: Int(Date().timeIntervalSince1970 * 1000))
        ]
        if let location = location {
            record["latitude"] = location.coordinate.latitude
            record["longitude"] = location.coordinate.longitude
            record["accuracy"] = location.horizontalAccuracy
            record["time"] = NSNumber(value: Int(location.timestamp.timeIntervalSince1970 * 1000))
        }
        all.append(record)
        if all.count > 600 { all.removeFirst(all.count - 600) }
        UserDefaults.standard.set(all, forKey: defaultsPresenceKey)
    }

    /// Appends a presence record with an explicit timestamp (used for
    /// CLMonitor events, whose date is the actual transition time, not
    /// the time this process happened to handle the event).
    private func persistPresenceAt(regionId: String, kind: String, timeMs: Int) {
        let seq = UserDefaults.standard.integer(forKey: defaultsPresenceSeqKey) + 1
        UserDefaults.standard.set(seq, forKey: defaultsPresenceSeqKey)
        let record: PluginCallResultData = [
            "id": seq,
            "regionId": regionId,
            "kind": kind,
            "time": NSNumber(value: timeMs)
        ]
        var all = storedPresence()
        all.append(record)
        if all.count > 600 { all.removeFirst(all.count - 600) }
        UserDefaults.standard.set(all, forKey: defaultsPresenceKey)
    }

    // MARK: - CLMonitor (round 55, iOS 17+; isolated round 56)
    //
    // All CLMonitor API use lives in CampusMonitorHelper (end of file).
    // The methods below are the plugin-side glue only: runtime guards,
    // plain-value hand-off, and CAPPluginCall resolution. No CLMonitor
    // type is named here; the helper (an actor since round 58) is
    // awaited only inside detached Tasks.

    /// The campus-center condition's geometry as plain values, from
    /// the persisted fences (id "campus-center"), falling back to the
    /// first fence and then to the campus centre.
    private func monitorGeometry() -> (lat: Double, lon: Double, radius: Double) {
        let regions = persistedRegions()
        let center = regions.first(where: { ($0["id"] as? String) == monitorConditionId }) ?? regions.first
        let lat = center.flatMap { Self.doubleValue($0["latitude"] ?? $0["lat"]) } ?? 35.6847
        let lon = center.flatMap { Self.doubleValue($0["longitude"] ?? $0["lon"]) } ?? 139.7323
        let radius = center.flatMap { Self.doubleValue($0["radiusM"] ?? $0["radius"]) } ?? 560
        return (lat, lon, radius)
    }

    @available(iOS 17.0, *)
    private func monitorHelper() -> CampusMonitorHelper {
        if let existing = monitorHelperHolder as? CampusMonitorHelper {
            return existing
        }
        // Round 58 crash audit: the event handler is injected at init
        // (the helper is an actor now; there is no mutable onEvent
        // property to race on). It is only ever invoked from the main
        // queue (the helper dispatches before calling it).
        let helper = CampusMonitorHelper(name: monitorName, conditionId: monitorConditionId) { [weak self] kind, timeMs in
            guard let self = self else { return }
            if kind == "entry" {
                // Persist with the EVENT's date first: even if the
                // fix below never lands, the entry fact and its true
                // time survive for the JS reconcile.
                self.persistPresenceAt(regionId: self.monitorConditionId, kind: "entry", timeMs: timeMs)
                self.handleEntry(regionId: self.monitorConditionId)
            } else if kind == "exit" {
                self.persistPresenceAt(regionId: self.monitorConditionId, kind: "exit", timeMs: timeMs)
            }
        }
        monitorHelperHolder = helper
        return helper
    }

    /// Starts CLMonitor alongside the fences when attendance is enabled
    /// and the app holds authorizedAlways (background relaunch and
    /// record keeping need Always; under WhenInUse the fences +
    /// requestState fallback already cover the launch path).
    private func startMonitorIfAppropriate() {
        guard UserDefaults.standard.bool(forKey: defaultsEnabledKey) else { return }
        guard manager.authorizationStatus == .authorizedAlways else { return }
        guard !monitorActive else { return }
        if #available(iOS 17.0, *) {
            monitorActive = true
            UserDefaults.standard.set(true, forKey: defaultsMonitorKey)
            let g = monitorGeometry()
            let helper = monitorHelper()
            Task { await helper.start(latitude: g.lat, longitude: g.lon, radius: g.radius) }
        }
    }

    private func stopMonitor() {
        UserDefaults.standard.set(false, forKey: defaultsMonitorKey)
        monitorActive = false
        if #available(iOS 17.0, *) {
            if let helper = monitorHelperHolder as? CampusMonitorHelper {
                // Round 63: detach only — stop() would REMOVE the
                // condition, destroying the record (lastEvent) that the
                // JS reconcile relies on for past-day recovery. The
                // helper (and its monitor) is kept so a later start
                // resumes the same monitor.
                Task { await helper.detach() }
            }
        }
    }

    /// CLMonitor record for the campus-center condition: the last
    /// HANDLED event's state + date. JS uses a "satisfied" (entry)
    /// event from today as presence evidence for its retroactive
    /// judgement. Note the platform semantics: an event becomes the
    /// record's lastEvent only after it has been delivered through the
    /// events stream, so a still-pending transition is reported by the
    /// events consumer in CampusMonitorHelper (which persists it),
    /// not by this call.
    @objc func getMonitorState(_ call: CAPPluginCall) {
        // Round 58 crash audit: this was the ONLY plugin method that
        // did not hop to the main queue first. It ran on Capacitor's
        // calling thread and touched monitorHelperHolder (check-then-
        // set) and `manager` concurrently with the main-queue paths
        // (registerFences / restore / auth-change), which could create
        // TWO CampusMonitorHelper instances — and thus two same-name
        // CLMonitors — at launch, when JS calls registerFences and
        // getMonitorState back to back. Hop to main like every other
        // method in this plugin.
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return call.resolve(["state": "unknown"]) }
            if #available(iOS 17.0, *) {
                self.startMonitorIfAppropriate()
                guard UserDefaults.standard.bool(forKey: self.defaultsEnabledKey),
                      self.manager.authorizationStatus == .authorizedAlways else {
                    return call.resolve(["state": "unknown"])
                }
                let g = self.monitorGeometry()
                let helper = self.monitorHelper()
                Task {
                    let result = await helper.lastState(latitude: g.lat, longitude: g.lon, radius: g.radius)
                    DispatchQueue.main.async {
                        if result.state == "unknown" {
                            call.resolve(["state": "unknown"])
                        } else {
                            call.resolve(["state": result.state, "time": NSNumber(value: result.timeMs)])
                        }
                    }
                }
            } else {
                call.resolve(["state": "unsupported"])
            }
        }
    }

    // MARK: - One-shot fix

    private func handleEntry(regionId: String) {
        // Persist the entry itself before anything else: even if this
        // relaunched process is killed before a fix or a JS drain, the
        // fact that the device entered the fence survives on disk.
        persistPresence(regionId: regionId, kind: "entry", location: nil)
        beginBackgroundTask()
        if fixInFlight {
            // A fix is already on its way; it serves this entry too.
            fixRegionId = regionId
            return
        }
        // Round 68 (background-use reduction): one arrival used to
        // stack several one-shot fixes back to back — load()'s
        // requestState, registerFences' requestState, the CLMonitor
        // entry handler and the JS boot-time requestCurrentFix can all
        // reach handleEntry within seconds of the same wake, and each
        // took its own requestLocation() once the previous finished.
        // iOS counts every background fix session toward the periodic
        // "used your location in the background" reminder, so collapse
        // them: when the newest stored fix is at most 120 s old (the
        // same window handleSLCLocation already uses to dedupe an SLC
        // delivery against a fence fix), that fix IS the position
        // evidence for this arrival and no new fix is taken. A waiting
        // requestCurrentFix call is resolved with the stored fix
        // instead (the JS side itself treats a fix <4 min old as
        // current). Entry/exit records are unaffected: the entry above
        // was already persisted, and exits never take a fix.
        if let fresh = freshStoredFix() {
            if let call = currentFixCall {
                currentFixCall = nil
                call.resolve(fresh)
            }
            endBackgroundTask()
            return
        }
        fixInFlight = true
        fixRegionId = regionId
        manager.requestLocation()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self = self, self.fixInFlight else { return }
            // Fall back to the best coarse fix seen, then the system's
            // cached location if it is fresh. Coarse fixes are delivered
            // for map display only (JS gates attendance on accuracy);
            // discarding them left the map at "not obtained" forever
            // when only approximate location was granted.
            if let coarse = self.pendingCoarseFix {
                self.finishFix(coarse)
            } else if let cached = self.manager.location,
               cached.horizontalAccuracy >= 0,
               Date().timeIntervalSince(cached.timestamp) <= 120 {
                self.finishFix(cached)
            } else {
                self.finishWithoutFix()
            }
        }
        fixTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }

    /// The newest stored fix as a fenceEnter-shaped dictionary, when
    /// it is at most 120 s old; nil otherwise. Stored "fix" records
    /// carry latitude/longitude/accuracy/time (see persistPresence).
    /// Used by handleEntry's round 68 duplicate-fix collapse.
    private func freshStoredFix() -> PluginCallResultData? {
        guard let lastFix = storedPresence().last(where: { ($0["kind"] as? String) == "fix" }),
              let lat = Self.doubleValue(lastFix["latitude"]),
              let lon = Self.doubleValue(lastFix["longitude"]),
              let acc = Self.doubleValue(lastFix["accuracy"]),
              let ts = Self.doubleValue(lastFix["time"]),
              Date().timeIntervalSince1970 * 1000 - ts <= 120_000 else { return nil }
        return [
            "regionId": (lastFix["regionId"] as? String) ?? "campus",
            "latitude": lat,
            "longitude": lon,
            "accuracy": acc,
            "time": NSNumber(value: Int(ts))
        ]
    }

    private func finishFix(_ location: CLLocation) {
        fixInFlight = false
        fixTimeoutWork?.cancel()
        fixTimeoutWork = nil
        coarseWork?.cancel()
        coarseWork = nil
        pendingCoarseFix = nil
        // Persist FIRST (source of truth), then notify/deliver. The
        // event is only a hint now; JS re-reads the stored record on
        // launch/foreground and acknowledges it after judging.
        persistPresence(regionId: fixRegionId, kind: "fix", location: location)
        let fix: PluginCallResultData = [
            "regionId": fixRegionId,
            "latitude": location.coordinate.latitude,
            "longitude": location.coordinate.longitude,
            "accuracy": location.horizontalAccuracy,
            "time": NSNumber(value: Int(location.timestamp.timeIntervalSince1970 * 1000))
        ]
        if let call = currentFixCall {
            currentFixCall = nil
            call.resolve(fix)
        } else if hasListeners("fenceEnter") {
            notifyListeners("fenceEnter", data: fix)
        } else {
            pendingFixes.append(fix)
            if pendingFixes.count > 5 {
                pendingFixes.removeFirst(pendingFixes.count - 5)
            }
        }
        endBackgroundTask()
    }

    private func finishWithoutFix() {
        fixInFlight = false
        fixTimeoutWork?.cancel()
        fixTimeoutWork = nil
        coarseWork?.cancel()
        coarseWork = nil
        pendingCoarseFix = nil
        if let call = currentFixCall {
            currentFixCall = nil
            call.resolve(["status": "unavailable",
                          "auth": Self.authString(manager.authorizationStatus)])
        }
        endBackgroundTask()
    }

    private func beginBackgroundTask() {
        if backgroundTask != .invalid { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CampusFenceFix") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: - CLLocationManagerDelegate

    public func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        handleEntry(regionId: region.identifier)
    }

    public func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        if state == .inside {
            handleEntry(regionId: region.identifier)
        } else if state == .outside {
            // Round 55: a launch-time outside determination closes any
            // stay interval whose real exit was missed (e.g. the app
            // was terminated). JS only uses it when an interval is
            // actually open, so a plain off-campus launch is harmless.
            // Only persist when a stay might be open (the newest stored
            // record is not already an exit), so ordinary off-campus
            // launches do not flood the record ring with exits.
            if (storedPresence().last?["kind"] as? String) != "exit" {
                persistPresenceAt(regionId: region.identifier, kind: "exit", timeMs: Int(Date().timeIntervalSince1970 * 1000))
            }
        }
    }

    public func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        // Round 55: persist the exit so the stay interval closes at
        // the real departure time, even if the app was relaunched in
        // the background just for this event and dies again right after.
        persistPresenceAt(regionId: region.identifier, kind: "exit", timeMs: Int(Date().timeIntervalSince1970 * 1000))
    }

    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        if !fixInFlight {
            // No one-shot request is running, so this delivery came
            // from Significant Location Change monitoring.
            if slcActive { handleSLCLocation(location) }
            return
        }
        if location.horizontalAccuracy < 0 { return } // invalid fix; keep waiting for the timeout fallback
        if location.horizontalAccuracy > 250 {
            // Coarse fix (approximate location / indoors): keep waiting
            // briefly for a precise one, but do not discard it — deliver
            // it for map display if nothing better arrives within 4 s.
            if pendingCoarseFix == nil || location.horizontalAccuracy < (pendingCoarseFix?.horizontalAccuracy ?? .greatestFiniteMagnitude) {
                pendingCoarseFix = location
            }
            if coarseWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.fixInFlight, let coarse = self.pendingCoarseFix else { return }
                    self.finishFix(coarse)
                }
                coarseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
            }
            return
        }
        finishFix(location)
    }

    public func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError {
            switch clError.code {
            case .locationUnknown:
                return // transient; the one-shot request may still deliver
            case .denied:
                notifyListeners("fenceAuth", data: ["status": Self.authString(manager.authorizationStatus)])
                finishWithoutFix()
                return
            default:
                return
            }
        }
    }

    public func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
        // A failed region simply never fires. Nothing to record or show;
        // the precise judgement is unaffected.
    }

    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        notifyListeners("fenceAuth", data: ["status": Self.authString(status)])
        if let pending = alwaysAuthCall {
            alwaysAuthCall = nil
            pending.resolve(["status": Self.authString(status)])
        }
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            // Permission arrived (or was upgraded) after registration:
            // start monitoring the persisted fences now. No requestState
            // here — the JS foreground flow does its own immediate check.
            restoreMonitoringIfNeeded(requestState: false)
            // An upgrade to Always also unlocks SLC wake-ups.
            if status == .authorizedAlways {
                startSLCIfAppropriate()
                startMonitorIfAppropriate()
            }
        } else if status == .denied || status == .restricted {
            // SLC cannot work without permission; stop it cleanly.
            if slcActive {
                manager.stopMonitoringSignificantLocationChanges()
                slcActive = false
            }
        }
    }

    // MARK: - Helpers

    private static func authString(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .authorizedAlways: return "always"
        case .authorizedWhenInUse: return "whenInUse"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "notDetermined"
        @unknown default: return "unknown"
        }
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }
}

// MARK: - CLMonitor helper (iOS 17+)

/// Owns every CLMonitor interaction for CampusFencePlugin.
///
/// Round 56 isolation: the round 55 build failed CI SwiftCompile with
/// the CLMonitor code inline in the plugin class (an @available async
/// method returning the actor, called from Task closures inside
/// runtime-guarded — but not availability-annotated — plugin methods,
/// plus casts to the CLMonitor type in a non-annotated function).
/// Here the whole surface is one @available type: the monitor is a
/// stored property (no Any boxing, no casts), async work starts in
/// plain internal Tasks, and the plugin only ever sees plain values
/// (latitude/longitude/radius in, kind+timeMs / state+timeMs out,
/// always delivered on the main queue).
///
/// Round 58 crash audit: the helper is now an ACTOR. As a plain class
/// its state (monitor / eventsTask / sessionHolder) was mutated from
/// several executors at once — the events task, the fetchLastState
/// task, and main-queue stop() — and ensureMonitor's check-then-create
/// spanned an `await CLMonitor(name)` suspension, so at launch (when
/// registerFences → start and getMonitorState → fetchLastState race
/// in) TWO monitors with the same name could be created in one
/// process, and the unsynchronized property access was itself a data
/// race (a plausible intermittent relaunch crash). As an actor, every
/// synchronous check-and-set segment is serialized, and monitor
/// creation is single-flight via a stored Task.
@available(iOS 17.0, *)
actor CampusMonitorHelper {
    /// Called on the main queue for each monitor event: kind is
    /// "entry" (condition satisfied) or "exit" (unsatisfied), timeMs
    /// is the EVENT's own date (the actual transition time). Injected
    /// at init — there is no mutable handler property to race on.
    private let onEvent: (String, Int) -> Void

    private let name: String
    private let conditionId: String
    private var monitor: CLMonitor?
    /// Single-flight monitor creation: concurrent ensureMonitor
    /// callers all await the SAME task instead of each creating a
    /// monitor. Assigned synchronously (no suspension between the
    /// nil-check and the assignment), which the actor serializes.
    private var monitorTask: Task<CLMonitor, Never>?
    private var eventsTask: Task<Void, Never>?
    /// Incremented on every start()/stop() so a stale events consumer
    /// winding down can tell it no longer owns `eventsTask`.
    private var eventsGeneration = 0
    /// CLServiceSession (iOS 18+), boxed as Any so this iOS 17 actor
    /// needs no iOS 18-annotated stored property.
    private var sessionHolder: Any?

    init(name: String, conditionId: String, onEvent: @escaping (String, Int) -> Void) {
        self.name = name
        self.conditionId = conditionId
        self.onEvent = onEvent
    }

    /// Creates the monitor (once), registers the condition if needed,
    /// and starts consuming the events stream. Safe to call repeatedly.
    func start(latitude: Double, longitude: Double, radius: Double) {
        if eventsTask != nil { return }
        eventsGeneration += 1
        let generation = eventsGeneration
        eventsTask = Task { [weak self] in
            await self?.consumeEvents(latitude: latitude, longitude: longitude, radius: radius, generation: generation)
        }
    }

    /// Consumes the monitor's events stream. This is an actor-isolated
    /// method: the round 59 form ran the loop inside the Task closure
    /// itself, but a Task closure created here is a NONISOLATED context
    /// (verified with a real swiftc: mutating `eventsTask` at the end
    /// of the loop was a hard error "actor-isolated property
    /// 'eventsTask' can not be mutated from a nonisolated context",
    /// and reading `onEvent` was an un-awaited async access). Running
    /// the loop in an isolated method makes every state access local.
    private func consumeEvents(latitude: Double, longitude: Double, radius: Double, generation: Int) async {
        let monitor = await ensureMonitor(latitude: latitude, longitude: longitude, radius: radius)
        // CLMonitor.Events is a THROWING async sequence: iterating
        // it requires `try`, and the thrown error must be handled
        // (round 56 CI: 843:17 "call can throw, but the error is
        // not handled"). Whether the stream ends by error or by
        // finishing, clear eventsTask afterwards so a later
        // start() can subscribe again instead of leaving a dead
        // task registered as "running" — but only if this consumer
        // is still the current generation (a stop()/start() cycle
        // must not have its fresh task's handle cleared by the old
        // consumer winding down).
        do {
            for try await event in await monitor.events {
                let kind: String
                switch event.state {
                case .satisfied: kind = "entry"
                case .unsatisfied: kind = "exit"
                default: continue
                }
                let timeMs = Int(event.date.timeIntervalSince1970 * 1000)
                let handler = onEvent
                DispatchQueue.main.async {
                    handler(kind, timeMs)
                }
            }
        } catch {
            // Stream is dead; fall through to the clear below.
        }
        if eventsGeneration == generation {
            eventsTask = nil
        }
    }

    /// Stops consuming events but keeps the monitor, its condition and
    /// the condition's record (lastEvent) intact, so a later start()
    /// resumes exactly where this left off. Round 63: used when the
    /// feature is toggled OFF — removing the condition (stop()) would
    /// destroy past-day evidence the JS reconcile still needs.
    func detach() {
        eventsGeneration += 1
        eventsTask?.cancel()
        eventsTask = nil
    }

    /// Stops consuming events and removes the condition.
    func stop() {
        eventsGeneration += 1
        eventsTask?.cancel()
        eventsTask = nil
        if let monitor = monitor {
            let id = conditionId
            Task { await monitor.remove(id) }
        }
        monitor = nil
        monitorTask = nil
        sessionHolder = nil
    }

    /// Reads the condition's record and returns its lastEvent as
    /// (state, timeMs); ("unknown", 0) when there is no record yet.
    func lastState(latitude: Double, longitude: Double, radius: Double) async -> (state: String, timeMs: Int) {
        let monitor = await ensureMonitor(latitude: latitude, longitude: longitude, radius: radius)
        if let record = await monitor.record(for: conditionId) {
            let ev = record.lastEvent
            var state = "unknown"
            switch ev.state {
            case .satisfied: state = "satisfied"
            case .unsatisfied: state = "unsatisfied"
            default: break
            }
            return (state, Int(ev.date.timeIntervalSince1970 * 1000))
        }
        return ("unknown", 0)
    }

    /// Returns the process's single monitor, creating it (and the
    /// condition, and on iOS 18+ an Always service session) if needed.
    /// Single-flight: the nil-checks and the monitorTask assignment
    /// happen in one synchronous segment, which actor isolation
    /// serializes — concurrent callers await the same creation task.
    private func ensureMonitor(latitude: Double, longitude: Double, radius: Double) async -> CLMonitor {
        if let existing = monitor { return existing }
        if let task = monitorTask {
            let created = await task.value
            if monitor == nil { monitor = created }
            return created
        }
        if #available(iOS 18.0, *) {
            // Background event delivery on iOS 18+ expects the app to
            // hold a service session for Always access.
            if sessionHolder == nil {
                sessionHolder = CLServiceSession(authorization: .always)
            }
        }
        let name = self.name
        let conditionId = self.conditionId
        let task = Task<CLMonitor, Never> {
            let created = await CLMonitor(name)
            let ids = await created.identifiers
            if !ids.contains(conditionId) {
                let condition = CLMonitor.CircularGeographicCondition(
                    center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    radius: radius)
                await created.add(condition, identifier: conditionId)
            }
            return created
        }
        monitorTask = task
        let created = await task.value
        monitor = created
        monitorTask = nil
        return created
    }
}

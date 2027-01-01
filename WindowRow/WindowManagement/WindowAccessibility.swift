import ApplicationServices
import os

struct AXTimeout: Error {}

private func succeeded(_ result: AXError) throws(AXTimeout) -> Bool {
    if result == .cannotComplete {
        throw AXTimeout()
    }
    return result == .success
}

/// Some apps animate every AX geometry write in enhanced mode. Only change
/// the flag for a serialized process batch if it is still enabled and writable.
func suspendEnhancedInterface(_ pid: pid_t) -> (() -> Void)? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.03)
    let name = "AXEnhancedUserInterface"
    guard (try? app.attribute(name)) as? Bool == true else { return nil }

    let result = AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanFalse)

    if result == .cannotComplete { restoreEnhancedInterface(app) }
    guard result == .success else { return nil }

    return { restoreEnhancedInterface(app) }
}

private func restoreEnhancedInterface(_ app: AXUIElement) {
    AXUIElementSetMessagingTimeout(app, 0.1)
    let name = "AXEnhancedUserInterface" as CFString
    var result = AXUIElementSetAttributeValue(app, name, kCFBooleanTrue)

    if result == .cannotComplete {
        result = AXUIElementSetAttributeValue(app, name, kCFBooleanTrue)
    }

    if result != .success, result != .invalidUIElement {
        Logger(subsystem: "timwehrle.WindowRow", category: "Accessibility")
            .error("Could not restore enhanced accessibility (AX error \(result.rawValue))")
    }
}

struct WindowAttributes {
    let minimized: Bool
    let fullscreen: Bool
    let needsWritableChecks: Bool
    let standard: Bool
    let modal: Bool

    init(window: AXUIElement, cached: Bool) throws(AXTimeout) {
        var names = [kAXMinimizedAttribute, "AXFullScreen"]
        if !cached { names += [kAXSubroleAttribute, kAXModalAttribute] }
        let values = try window.attributes(names)
        let attributes = Dictionary(uniqueKeysWithValues: zip(names, values))
        minimized = attributes[kAXMinimizedAttribute] as? Bool == true
        fullscreen = attributes["AXFullScreen"] as? Bool == true
        needsWritableChecks = !cached
        standard = cached || attributes[kAXSubroleAttribute] as? String == kAXStandardWindowSubrole
        modal = attributes[kAXModalAttribute] as? Bool == true
    }
}

extension AXUIElement {
    /// Chromium, Electron, and Gecko apps lazily build their AX tree until
    /// AXManualAccessibility is enabled. Only toggle it when not already set.
    @discardableResult
    func enableManualAccessibility() -> Bool {
        let name = "AXManualAccessibility"
        guard (try? attribute(name)) as? Bool != true else { return false }

        return AXUIElementSetAttributeValue(self, name as CFString, kCFBooleanTrue) == .success
    }

    func attribute(_ name: String) throws(AXTimeout) -> CFTypeRef? {
        var value: CFTypeRef?
        guard try succeeded(AXUIElementCopyAttributeValue(self, name as CFString, &value)) else {
            return nil
        }

        return value
    }

    private func writable(_ name: String) throws(AXTimeout) -> Bool {
        var allowed = DarwinBoolean(false)
        return try succeeded(AXUIElementIsAttributeSettable(self, name as CFString, &allowed))
            && allowed.boolValue
    }

    func element(_ name: String) throws(AXTimeout) -> AXUIElement? {
        guard let value = try attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }

        // AX returns an untyped CF object. The type ID above guarantees this cast.
        // swiftlint:disable:next force_cast
        return (value as! AXUIElement)
    }

    /// The timeout stays on this window for subsequent attribute reads and writes.
    func windowID(timeout: Float = 0.1) throws(AXTimeout) -> CGWindowID? {
        var id: CGWindowID = 0
        AXUIElementSetMessagingTimeout(self, timeout)
        return try succeeded(_AXUIElementGetWindow(self, &id)) ? id : nil
    }

    fileprivate func attributes(_ names: [String]) throws(AXTimeout) -> [Any] {
        var result: CFArray?

        if try succeeded(AXUIElementCopyMultipleAttributeValues(self, names as CFArray, [], &result)),
           let values = result as? [Any], values.count == names.count
        {
            for item in values where CFGetTypeID(item as CFTypeRef) == AXValueGetTypeID() {
                // The Core Foundation type ID above guarantees the cast.
                // swiftlint:disable:next force_cast
                let value = item as! AXValue
                guard AXValueGetType(value) == .axError else { continue }

                var error = AXError.success

                if AXValueGetValue(value, .axError, &error), error == .cannotComplete { throw AXTimeout() }
            }
            return values
        }
        var values: [Any] = []
        for name in names { try values.append(attribute(name) ?? NSNull()) }
        return values
    }

    func tileLocation(
        id: CGWindowID,
        bounds: [CGWindowID: CGRect],
        screens: [CGDirectDisplayID: DisplayArea],
        attributes: WindowAttributes
    ) throws(AXTimeout) -> (CGWindowID, CGDirectDisplayID)? {
        guard let frame = bounds[id], !attributes.fullscreen, attributes.standard, !attributes.modal else { return nil }

        if attributes.needsWritableChecks {
            guard try writable(kAXPositionAttribute),
                  try writable(kAXSizeAttribute)
            else { return nil }
        }

        let overlaps = screens.mapValues { area in
            let overlap = frame.intersection(area.bounds)
            return overlap.width * overlap.height
        }
        guard let best = overlaps.max(by: { $0.value < $1.value }), best.value > 0 else { return nil }

        return (id, best.key)
    }

    func activate(app: AXUIElement, bringForward: Bool) throws(AXTimeout) {
        AXUIElementSetMessagingTimeout(self, 0.1)
        defer { AXUIElementSetMessagingTimeout(self, 0.03) }

        // Some apps support raising a window but not setting AXMain. Continue
        // through unsupported actions, stopping on a communication timeout.
        _ = try succeeded(AXUIElementSetAttributeValue(self, kAXMainAttribute as CFString, kCFBooleanTrue))

        if bringForward, !Task.isCancelled {
            _ = try succeeded(AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue))
        }

        if !Task.isCancelled {
            _ = try succeeded(AXUIElementPerformAction(self, kAXRaiseAction as CFString))
        }
    }

    func currentPosition() -> CGPoint? {
        guard let value = try? attribute(kAXPositionAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }

        var point = CGPoint.zero
        // The type ID check above guarantees the cast.
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }

        return point
    }

    func currentSize() -> CGSize? {
        guard let value = try? attribute(kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }

        var size = CGSize.zero
        // The type ID check above guarantees AXValue.
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }

        return size
    }

    func setSize(_ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }

        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, value)
    }

    func setPosition(_ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .illegalArgument }

        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, value)
    }
}

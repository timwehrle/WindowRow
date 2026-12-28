import ApplicationServices

struct AXTimeout: Error {}

private func succeeded(_ result: AXError) throws(AXTimeout) -> Bool {
    if result == .cannotComplete {
        throw AXTimeout()
    }
    return result == .success
}

extension AXUIElement {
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

    func windowID() throws(AXTimeout) -> CGWindowID? {
        var id: CGWindowID = 0
        AXUIElementSetMessagingTimeout(self, 0.1)
        return try succeeded(_AXUIElementGetWindow(self, &id)) ? id : nil
    }

    func tileLocation(
        id: CGWindowID,
        bounds: [CGWindowID: CGRect],
        screens: [CGDirectDisplayID: DisplayArea],
        skipStaticChecks: Bool = false
    ) throws(AXTimeout) -> (CGWindowID, CGDirectDisplayID)? {
        guard let frame = bounds[id],
              try attribute("AXFullScreen") as? Bool != true
        else { return nil }

        if !skipStaticChecks {
            guard try attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  try attribute(kAXModalAttribute) as? Bool != true,
                  try writable(kAXPositionAttribute),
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

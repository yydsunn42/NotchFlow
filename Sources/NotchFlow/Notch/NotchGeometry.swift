import AppKit

/// Computes physical notch dimensions and overlay panel coordinates for a given screen.
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let hasPhysicalNotch: Bool
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let compactTopCornerRadius: CGFloat = 8
    let expandedTopCornerRadius: CGFloat = 12
    let alertExtraHeight: CGFloat = 38
    let panelSize: CGSize = CGSize(width: 500, height: 224)
    let expandedSize: CGSize = CGSize(width: 436, height: 198)

    var panelFrame: CGRect {
        CGRect(
            x: screenFrame.midX - panelSize.width / 2,
            y: screenFrame.maxY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )
    }

    var closedHeight: CGFloat {
        max(notchHeight, 30)
    }

    func closedWidth(leftWingWidth: CGFloat, rightWingWidth: CGFloat) -> CGFloat {
        if leftWingWidth <= 0 && rightWingWidth <= 0 {
            return notchWidth + compactTopCornerRadius * 2
        }
        return notchWidth + leftWingWidth + rightWingWidth + compactTopCornerRadius * 2
    }

    func closedCenterOffsetX(leftWingWidth: CGFloat, rightWingWidth: CGFloat) -> CGFloat {
        if leftWingWidth <= 0 && rightWingWidth <= 0 {
            return 0
        }
        return (rightWingWidth - leftWingWidth) / 2
    }

    func activeScreenRect(
        isExpanded: Bool,
        hasDropDownAlert: Bool,
        leftWingWidth: CGFloat,
        rightWingWidth: CGFloat
    ) -> CGRect {
        let size: CGSize
        let originX: CGFloat
        if isExpanded {
            size = expandedSize
            originX = screenFrame.midX - size.width / 2
        } else {
            let w = closedWidth(leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
            let h = closedHeight + (hasDropDownAlert ? alertExtraHeight : 0)
            size = CGSize(width: w, height: h)
            let offsetX = closedCenterOffsetX(leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
            originX = screenFrame.midX + offsetX - size.width / 2
        }
        return CGRect(
            x: originX,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    func alertBarScreenRect(leftWingWidth: CGFloat, rightWingWidth: CGFloat) -> CGRect {
        let w = closedWidth(leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
        let offsetX = closedCenterOffsetX(leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth)
        return CGRect(
            x: screenFrame.midX + offsetX - w / 2,
            y: screenFrame.maxY - closedHeight - alertExtraHeight,
            width: w,
            height: alertExtraHeight
        )
    }

    static func forScreen(_ screen: NSScreen) -> NotchGeometry {
        let frame = screen.frame
        let topInset = screen.safeAreaInsets.top

        if topInset > 0,
           let auxLeft = screen.auxiliaryTopLeftArea,
           let auxRight = screen.auxiliaryTopRightArea
        {
            let gap = auxRight.minX - auxLeft.maxX
            let computedWidth = gap > 80 ? gap : 180
            return NotchGeometry(
                screenFrame: frame,
                hasPhysicalNotch: true,
                notchWidth: computedWidth,
                notchHeight: topInset
            )
        }

        return NotchGeometry(
            screenFrame: frame,
            hasPhysicalNotch: false,
            notchWidth: 180,
            notchHeight: 30
        )
    }

    static func identifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func resolveScreen(_ preferredID: String?) -> NSScreen? {
        let screens = NSScreen.screens
        if let preferredID, let match = screens.first(where: { identifier(for: $0) == preferredID }) {
            return match
        }
        return screens.first(where: { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) != 0
        }) ?? screens.first
    }
}

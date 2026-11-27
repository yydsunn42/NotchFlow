import Foundation
import IOKit.pwr_mgt

/// Prevents display and system idle sleep using IOKit power assertions.
@MainActor
final class KeepAwakeService: ObservableObject {
    @Published private(set) var isActive: Bool = false

    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion: Bool = false

    deinit {
        if hasAssertion {
            IOPMAssertionRelease(assertionID)
        }
    }

    func toggle() {
        if isActive {
            deactivate()
        } else {
            activate()
        }
    }

    func activate() {
        guard !hasAssertion else {
            isActive = true
            return
        }
        var id: IOPMAssertionID = 0
        let reason = "NotchFlow Keep Awake" as CFString
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &id
        )
        if result == kIOReturnSuccess {
            assertionID = id
            hasAssertion = true
            isActive = true
        }
    }

    func deactivate() {
        if hasAssertion {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            hasAssertion = false
        }
        isActive = false
    }
}

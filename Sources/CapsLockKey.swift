import CoreGraphics
import Foundation
import IOKit.hid
import IOKit.hidsystem

/// Turns each physical Caps Lock tap into one start/stop toggle and keeps the
/// lock itself switched off, so Caps Lock acts as a dedicated dictation key.
final class CapsLockKey {
    private let manager: IOHIDManager
    private let onTap: () -> Void
    private var heldBy: Set<ObjectIdentifier> = []

    init?(onTap: @escaping () -> Void) {
        guard CGPreflightListenEventAccess() else { return nil }
        self.onTap = onTap
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard
        ] as CFDictionary)
        // Read the physical key rather than the lock state. The lock state ignores quick taps
        // (the Caps Lock delay) and changes again when Parra switches it off.
        IOHIDManagerSetInputValueMatching(manager, [
            kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad,
            kIOHIDElementUsageKey: kHIDUsage_KeyboardCapsLock
        ] as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return nil }

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
            guard result == kIOReturnSuccess, let context else { return }
            let element = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element) == kHIDPage_KeyboardOrKeypad,
                  IOHIDElementGetUsage(element) == kHIDUsage_KeyboardCapsLock else { return }
            let device = IOHIDElementGetDevice(element)
            let key = Unmanaged<CapsLockKey>.fromOpaque(context).takeUnretainedValue()
            key.update(device: device, isDown: IOHIDValueGetIntegerValue(value) != 0)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let key = Unmanaged<CapsLockKey>.fromOpaque(context).takeUnretainedValue()
            key.update(device: device, isDown: false)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        Self.turnOff()
    }

    deinit {
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func update(device: IOHIDDevice, isDown: Bool) {
        let wasDown = !heldBy.isEmpty
        if isDown {
            heldBy.insert(ObjectIdentifier(device))
        } else {
            heldBy.remove(ObjectIdentifier(device))
        }
        if !wasDown, !heldBy.isEmpty { onTap() }
        if wasDown, heldBy.isEmpty {
            // macOS may apply the toggle slightly after the key comes up, so check twice.
            for delay in [0.05, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.turnOff() }
            }
        }
    }

    /// Switches the Caps Lock state (and its light) off if it's on.
    static func turnOff() {
        let service = IOServiceGetMatchingService(mach_port_t(MACH_PORT_NULL), IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS else { return }
        defer { IOServiceClose(connection) }
        var isOn = false
        guard IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &isOn) == KERN_SUCCESS, isOn else { return }
        IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), false)
    }
}

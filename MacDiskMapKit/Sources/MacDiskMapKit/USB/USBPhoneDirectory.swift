import Foundation

/// A USB device that is, or looks like, an Android phone.
public struct USBPhoneCandidate: Hashable, Sendable, Identifiable {
    public var deviceRegistryID: UInt64
    public var vendorID: Int
    public var productID: Int
    public var vendorName: String?
    public var productName: String?
    public var serialNumber: String?
    public var locationID: Int?
    /// The interface to open for MTP; nil when the phone isn't in File Transfer mode.
    public var mtpInterfaceRegistryID: UInt64?
    public var mtpMatch: MTPInterfaceMatch?
    public var hasADB: Bool
    /// The ADB (USB debugging) interface, a separate interface from MTP; present when USB debugging is on.
    public var adbInterfaceRegistryID: UInt64?

    public init(deviceRegistryID: UInt64, vendorID: Int, productID: Int, vendorName: String? = nil,
                productName: String? = nil, serialNumber: String? = nil, locationID: Int? = nil,
                mtpInterfaceRegistryID: UInt64? = nil, mtpMatch: MTPInterfaceMatch? = nil, hasADB: Bool = false,
                adbInterfaceRegistryID: UInt64? = nil) {
        self.deviceRegistryID = deviceRegistryID
        self.vendorID = vendorID
        self.productID = productID
        self.vendorName = vendorName
        self.productName = productName
        self.serialNumber = serialNumber
        self.locationID = locationID
        self.mtpInterfaceRegistryID = mtpInterfaceRegistryID
        self.mtpMatch = mtpMatch
        self.hasADB = hasADB
        self.adbInterfaceRegistryID = adbInterfaceRegistryID
    }

    /// Stable across replugs when the phone reports a serial number (Android does).
    public var key: String {
        if let serial = serialNumber?.trimmingCharacters(in: .whitespaces), !serial.isEmpty {
            return "\(String(vendorID, radix: 16))-\(serial)"
        }
        return "\(String(vendorID, radix: 16))-\(String(productID, radix: 16))-\(String(locationID ?? Int(truncatingIfNeeded: deviceRegistryID), radix: 16))"
    }

    public var id: String { key }
    public var isInFileTransferMode: Bool { mtpInterfaceRegistryID != nil }

    public var displayName: String {
        if let product = productName?.trimmingCharacters(in: .whitespaces), !product.isEmpty { return product }
        if let vendor = vendorName?.trimmingCharacters(in: .whitespaces), !vendor.isEmpty { return "\(vendor) phone" }
        return "Android phone"
    }
}

#if canImport(IOUSBHost)
import IOKit

/// Lists connected USB devices that can be read over MTP, or look like Android phones that
/// aren't in File Transfer mode yet.
public enum USBPhoneDirectory {
    public static func candidates() -> [USBPhoneCandidate] {
        struct Interface {
            var registryID: UInt64
            var interfaceClass: Int, subclass: Int, proto: Int
            var name: String?
        }
        var devices: [UInt64: (candidate: USBPhoneCandidate, deviceClass: Int, interfaces: [Interface])] = [:]

        USBRegistry.forEachService(matching: "IOUSBHostDevice") { device in
            let id = USBRegistry.registryID(device)
            let candidate = USBPhoneCandidate(
                deviceRegistryID: id,
                vendorID: USBRegistry.int(device, "idVendor") ?? 0,
                productID: USBRegistry.int(device, "idProduct") ?? 0,
                vendorName: USBRegistry.string(device, "USB Vendor Name") ?? USBRegistry.string(device, "kUSBVendorString"),
                productName: USBRegistry.string(device, "USB Product Name") ?? USBRegistry.string(device, "kUSBProductString"),
                serialNumber: USBRegistry.string(device, "USB Serial Number") ?? USBRegistry.string(device, "kUSBSerialNumberString"),
                locationID: USBRegistry.int(device, "locationID"))
            devices[id] = (candidate, USBRegistry.int(device, "bDeviceClass") ?? 0, [])
        }

        USBRegistry.forEachService(matching: "IOUSBHostInterface") { interface in
            guard let device = USBRegistry.parentDevice(of: interface) else { return }
            defer { IOObjectRelease(device) }
            let deviceID = USBRegistry.registryID(device)
            let info = Interface(
                registryID: USBRegistry.registryID(interface),
                interfaceClass: USBRegistry.int(interface, "bInterfaceClass") ?? -1,
                subclass: USBRegistry.int(interface, "bInterfaceSubClass") ?? -1,
                proto: USBRegistry.int(interface, "bInterfaceProtocol") ?? -1,
                name: USBRegistry.string(interface, "USB Interface Name") ?? USBRegistry.string(interface, "kUSBString"))
            devices[deviceID]?.interfaces.append(info)
        }

        var result: [USBPhoneCandidate] = []
        for (_, entry) in devices {
            var candidate = entry.candidate
            guard candidate.vendorID != USBDeviceClassifier.appleVendorID, entry.deviceClass != 9 else { continue } // hubs
            let interfaces = entry.interfaces
            let adb = interfaces.first {
                USBDeviceClassifier.isADB(interfaceClass: $0.interfaceClass, subclass: $0.subclass, protocol: $0.proto)
            }
            candidate.hasADB = adb != nil
            candidate.adbInterfaceRegistryID = adb?.registryID
            // Prefer the standard still-image class; older Android kernels use a vendor class named "MTP".
            let matches = interfaces.compactMap { iface in
                USBDeviceClassifier.mtpMatch(interfaceClass: iface.interfaceClass, subclass: iface.subclass,
                                             protocol: iface.proto, name: iface.name).map { (iface, $0) }
            }
            if let best = matches.first(where: { $0.1 == .stillImage }) ?? matches.first {
                candidate.mtpInterfaceRegistryID = best.0.registryID
                candidate.mtpMatch = best.1
                result.append(candidate)
            } else if USBDeviceClassifier.looksLikeAndroidPhone(
                vendorID: candidate.vendorID, productName: candidate.productName,
                interfaceClasses: interfaces.map(\.interfaceClass), hasADB: candidate.hasADB) {
                result.append(candidate)
            }
        }
        return result.sorted { ($0.displayName, $0.key) < ($1.displayName, $1.key) }
    }
}

/// Small IORegistry helpers.
enum USBRegistry {
    static func forEachService(matching className: String, _ body: (io_service_t) -> Void) {
        guard let matching = IOServiceMatching(className) else { return }
        var iterator: io_iterator_t = 0
        // Consumes `matching`.
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var service = IOIteratorNext(iterator)
        while service != 0 {
            body(service)
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
    }

    static func registryID(_ entry: io_registry_entry_t) -> UInt64 {
        var id: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(entry, &id)
        return id
    }

    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func int(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        (property(entry, key) as? NSNumber)?.intValue
    }

    static func string(_ entry: io_registry_entry_t, _ key: String) -> String? {
        property(entry, key) as? String
    }

    /// The `IOUSBHostDevice` an interface belongs to (retained; release it), or nil.
    static func parentDevice(of entry: io_registry_entry_t) -> io_registry_entry_t? {
        var current = entry
        IOObjectRetain(current)
        for _ in 0..<8 {
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard status == KERN_SUCCESS, parent != 0 else { return nil }
            if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 { return parent }
            current = parent
        }
        IOObjectRelease(current)
        return nil
    }

    /// Who holds an interface (or its device) exclusively, as IOKit records it, e.g.
    /// "pid 512, Android File Transfer Agent". Best effort: the key isn't documented.
    static func exclusiveOwner(of interface: io_registry_entry_t) -> String? {
        if let owner = string(interface, "UsbExclusiveOwner") { return owner }
        guard let device = parentDevice(of: interface) else { return nil }
        defer { IOObjectRelease(device) }
        return string(device, "UsbExclusiveOwner")
    }

    static func isSystemImageCapture(_ owner: String) -> Bool {
        let lower = owner.lowercased()
        return lower.contains("ptpcamerad") || lower.contains("imagecapture") || lower.contains("icdd")
    }

    /// "pid 512, Android File Transfer Agent" → "Android File Transfer Agent".
    static func friendlyOwnerName(_ owner: String) -> String {
        if let comma = owner.firstIndex(of: ","), owner.lowercased().hasPrefix("pid") {
            return owner[owner.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        }
        return owner
    }
}

/// Calls `onChange` (debounced, on a private queue) whenever a USB device or interface appears
/// or disappears.
public final class USBHotPlugWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacDiskMap.USB.hotplug")
    private let onChange: @Sendable () -> Void
    private let debounce: TimeInterval
    // Only touched on `queue`.
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pending: DispatchWorkItem?

    public init(debounce: TimeInterval = 0.5, onChange: @escaping @Sendable () -> Void) {
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit {
        // `stop()` must have been called for `self` to be released while armed, since the
        // notification refcon is unretained; tear down defensively anyway.
        for iterator in iterators { IOObjectRelease(iterator) }
        if let port { IONotificationPortDestroy(port) }
    }

    public func start() {
        queue.async { self.arm() }
    }

    public func stop() {
        queue.sync {
            pending?.cancel()
            pending = nil
            for iterator in iterators { IOObjectRelease(iterator) }
            iterators = []
            if let port { IONotificationPortDestroy(port) }
            port = nil
        }
    }

    private func arm() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, queue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            guard let refcon else { return }
            let watcher = Unmanaged<USBHotPlugWatcher>.fromOpaque(refcon).takeUnretainedValue()
            USBHotPlugWatcher.drain(iterator)
            watcher.scheduleChange()
        }
        for className in ["IOUSBHostDevice", "IOUSBHostInterface"] {
            for notification in [kIOMatchedNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                let status = IOServiceAddMatchingNotification(port, notification, IOServiceMatching(className),
                                                              callback, refcon, &iterator)
                guard status == KERN_SUCCESS else { continue }
                Self.drain(iterator) // arms the notification
                iterators.append(iterator)
            }
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        var service = IOIteratorNext(iterator)
        while service != 0 {
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
    }

    private func scheduleChange() {
        pending?.cancel()
        let onChange = self.onChange
        let item = DispatchWorkItem { onChange() }
        pending = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }
}
#endif

import CoreBluetooth

/// Advertises like a THETA: local name = serial, THETA service UUID. Advertising only — no GATT services.
final class BluetoothAdvertiser: NSObject, CBPeripheralManagerDelegate {
    static let serviceUUID = CBUUID(string: "F74D1BA5-BC52-4F10-99C0-85E785EBE43F")
    var onStatus: ((String) -> Void)?
    private var manager: CBPeripheralManager?
    private var enabled = false
    private var name = ""

    func update(enabled: Bool, name: String) {
        self.enabled = enabled
        self.name = name
        if manager == nil {
            guard enabled else { onStatus?("Off"); return }
            manager = CBPeripheralManager(delegate: self, queue: nil)  // applies once powered on
            return
        }
        apply()
    }

    private func apply() {
        guard let m = manager else { return }
        guard m.state == .poweredOn else {
            onStatus?(m.state == .unauthorized ? "Not allowed — enable in System Settings › Privacy › Bluetooth" : "Bluetooth unavailable")
            return
        }
        m.stopAdvertising()
        guard enabled else { onStatus?("Off"); return }
        m.startAdvertising([CBAdvertisementDataLocalNameKey: name,
                            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID]])
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) { apply() }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        onStatus?(error.map { "Failed: \($0.localizedDescription)" } ?? "Advertising as \(name)")
    }
}

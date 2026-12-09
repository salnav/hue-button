import CoreBluetooth
import Foundation

struct FoundDevice: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var looksLikeHue: Bool
}

/// Scans for nearby Bluetooth devices so the user can pick their bulb.
final class LightScanner: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var devices: [FoundDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var problem: String?

    private var central: CBCentralManager?

    func start() {
        devices = []
        problem = nil
        isScanning = true
        if let central, central.state == .poweredOn {
            beginScan(central)
        } else if central == nil {
            // Delegate callbacks arrive on the main queue.
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    func stop() {
        central?.stopScan()
        isScanning = false
    }

    private func beginScan(_ central: CBCentralManager) {
        // Bulbs the Hue app is connected to right now don't advertise; list them too.
        for peripheral in central.retrieveConnectedPeripherals(withServices: [HueGATT.lightService]) {
            upsert(id: peripheral.identifier, name: peripheral.name ?? "Hue light", rssi: 0, hue: true)
        }
        central.scanForPeripherals(withServices: nil, options: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.stop() }
    }

    private func upsert(id: UUID, name: String, rssi: Int, hue: Bool) {
        if let index = devices.firstIndex(where: { $0.id == id }) {
            devices[index].rssi = rssi
            devices[index].looksLikeHue = devices[index].looksLikeHue || hue
        } else {
            devices.append(FoundDevice(id: id, name: name, rssi: rssi, looksLikeHue: hue))
        }
        devices.sort { ($0.looksLikeHue ? 1 : 0, $0.rssi) > ($1.looksLikeHue ? 1 : 0, $1.rssi) }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if isScanning { beginScan(central) }
        case .poweredOff:
            problem = LightError.bluetoothOff.errorDescription
            isScanning = false
        case .unauthorized:
            problem = LightError.bluetoothNotAllowed.errorDescription
            isScanning = false
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name = advertisedName ?? peripheral.name else { return } // skip unnamed devices
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hue = services.contains(HueGATT.advertised)
            || services.contains(HueGATT.lightService)
            || name.localizedCaseInsensitiveContains("hue")
        upsert(id: peripheral.identifier, name: name, rssi: RSSI.intValue, hue: hue)
    }
}

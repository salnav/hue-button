import CoreBluetooth
import Foundation

/// Bluetooth (GATT) identifiers used by Philips Hue bulbs.
/// Not officially documented; these are the community-known values.
enum HueGATT {
    /// Light control service.
    static let lightService = CBUUID(string: "932C32BD-0000-47A2-835A-A8D455B859DD")
    /// Power characteristic: one byte, 0x01 = on, 0x00 = off.
    static let power = CBUUID(string: "932C32BD-0002-47A2-835A-A8D455B859DD")
    /// Service UUID Signify (Hue) bulbs advertise.
    static let advertised = CBUUID(string: "FE0F")
}

enum LightError: LocalizedError {
    case bluetoothOff
    case bluetoothNotAllowed
    case noLightChosen
    case lightNotFound
    case notAHueLight
    case timedOut
    case notPaired
    case bluetooth(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: "Bluetooth is off."
        case .bluetoothNotAllowed: "Hue Button isn't allowed to use Bluetooth. Turn it on in Settings → Hue Button."
        case .noLightChosen: "No light chosen yet. Open Hue Button and tap Find Light."
        case .lightNotFound: "Couldn't find your light. Open Hue Button and choose it again."
        case .notAHueLight: "That device doesn't look like a Hue light."
        case .timedOut: "The light didn't answer. Is it powered and within Bluetooth range?"
        case .notPaired: "This iPhone isn't paired with the bulb yet. In the Hue app, go to Settings → Voice assistants → Alexa or Google → Make visible, close the Hue app, then tap Toggle here and choose Pair."
        case .bluetooth(let message): message
        }
    }
}

/// The light the user picked, remembered between launches.
enum SavedLight {
    private static let idKey = "lightID"
    private static let nameKey = "lightName"

    static var id: UUID? {
        get { UserDefaults.standard.string(forKey: idKey).flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: idKey) }
    }

    static var name: String? {
        get { UserDefaults.standard.string(forKey: nameKey) }
        set { UserDefaults.standard.set(newValue, forKey: nameKey) }
    }

    /// Runs a command on the saved light. Returns whether the light is now on.
    static func run(_ action: LightCommand.Action, timeout: TimeInterval = 12) async throws -> Bool {
        guard let id else { throw LightError.noLightChosen }
        return try await LightCommand.run(action, on: id, timeout: timeout)
    }
}

/// One self-contained Bluetooth round trip: connect, read/write power, disconnect.
final class LightCommand: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Action { case toggle, on, off, read }

    private let action: Action
    private let target: UUID
    private let queue = DispatchQueue(label: "HueButton.bluetooth")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var pendingState: Bool?
    private var power: CBCharacteristic?
    private var retriedAfterPairing = false
    private var continuation: CheckedContinuation<Bool, Error>?
    private var finished = false

    private init(action: Action, target: UUID) {
        self.action = action
        self.target = target
    }

    /// Returns whether the light is on once the command completes.
    static func run(_ action: Action, on target: UUID, timeout: TimeInterval = 12) async throws -> Bool {
        let command = LightCommand(action: action, target: target)
        return try await withCheckedThrowingContinuation { continuation in
            command.queue.async {
                command.continuation = continuation
                command.central = CBCentralManager(
                    delegate: command,
                    queue: command.queue,
                    options: [CBCentralManagerOptionShowPowerAlertKey: true]
                )
                command.queue.asyncAfter(deadline: .now() + timeout) {
                    command.finish(.failure(LightError.timedOut))
                }
            }
        }
    }

    private func finish(_ result: Result<Bool, Error>) {
        guard !finished else { return }
        finished = true
        if let central, let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        continuation?.resume(with: result)
        continuation = nil
    }

    // MARK: Central

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard let peripheral = central.retrievePeripherals(withIdentifiers: [target]).first else {
                finish(.failure(LightError.lightNotFound))
                return
            }
            self.peripheral = peripheral
            peripheral.delegate = self
            central.connect(peripheral)
        case .poweredOff:
            finish(.failure(LightError.bluetoothOff))
        case .unauthorized:
            finish(.failure(LightError.bluetoothNotAllowed))
        case .unsupported:
            finish(.failure(LightError.bluetooth("This device doesn't support Bluetooth LE.")))
        default:
            break // .unknown / .resetting: wait for the next update
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([HueGATT.lightService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finish(.failure(LightError.bluetooth("Couldn't connect: \(error?.localizedDescription ?? "unknown error")")))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        finish(.failure(LightError.bluetooth("The light disconnected: \(error?.localizedDescription ?? "unknown error")")))
    }

    // MARK: Peripheral

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error { return finish(.failure(error)) }
        guard let service = peripheral.services?.first(where: { $0.uuid == HueGATT.lightService }) else {
            return finish(.failure(LightError.notAHueLight))
        }
        peripheral.discoverCharacteristics([HueGATT.power], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error { return finish(.failure(error)) }
        guard let power = service.characteristics?.first(where: { $0.uuid == HueGATT.power }) else {
            return finish(.failure(LightError.notAHueLight))
        }
        self.power = power
        sendPowerCommand(on: peripheral)
    }

    private func sendPowerCommand(on peripheral: CBPeripheral) {
        guard let power else { return }
        switch action {
        case .on: write(true, to: power, on: peripheral)
        case .off: write(false, to: power, on: peripheral)
        case .toggle, .read: peripheral.readValue(for: power)
        }
    }

    /// A read/write the bulb refused for lack of pairing. iOS shows its
    /// "Pair" prompt at this point; try once more after it, then explain.
    private func handleAccessError(_ error: Error, on peripheral: CBPeripheral) {
        let needsPairing: Bool
        if let attError = error as? CBATTError {
            needsPairing = attError.code == .insufficientEncryption
                || attError.code == .insufficientAuthentication
        } else {
            needsPairing = false
        }
        guard needsPairing else { return finish(.failure(error)) }
        guard !retriedAfterPairing else { return finish(.failure(LightError.notPaired)) }
        retriedAfterPairing = true
        queue.asyncAfter(deadline: .now() + 3) { [self] in
            guard !finished else { return }
            sendPowerCommand(on: peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { return handleAccessError(error, on: peripheral) }
        let isOn = (characteristic.value?.first ?? 0) != 0
        if action == .read {
            finish(.success(isOn))
        } else {
            write(!isOn, to: characteristic, on: peripheral)
        }
    }

    private func write(_ on: Bool, to characteristic: CBCharacteristic, on peripheral: CBPeripheral) {
        pendingState = on
        peripheral.writeValue(Data([on ? 0x01 : 0x00]), for: characteristic, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { return handleAccessError(error, on: peripheral) }
        finish(.success(pendingState ?? false))
    }
}

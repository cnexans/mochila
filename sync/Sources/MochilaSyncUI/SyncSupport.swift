import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import MochilaSyncCore
import SwiftUI

/// Free space of the volume that holds the library, for «Este dispositivo». Debug builds under MOCHILA_SYNC_E2E=1
/// accept MOCHILA_SYNC_FREE_MB to simulate a full device (test-environment substitute, never product behavior).
public enum SyncFreeSpace {
    public static func availableBytes(at url: URL = URL(fileURLWithPath: NSHomeDirectory())) -> Int64? {
        if SyncUIConfig.e2eEnabled, let mb = ProcessInfo.processInfo.environment["MOCHILA_SYNC_FREE_MB"].flatMap(Int64.init) {
            return mb * 1_000_000
        }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

/// A QR code image drawn with CoreImage (no third-party code), sharp at any size.
public enum SyncQRImage {
    public static func cgImage(for text: String, scale: CGFloat = 10) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else {
            return nil
        }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: output.extent)
    }
}

/// SF Symbols per platform.
extension SyncPlatform {
    var symbol: String {
        switch self {
        case .mac: "laptopcomputer"
        case .ipad: "ipad"
        case .iphone: "iphone"
        case .android: "candybarphone"
        case .other: "display"
        }
    }
}

/// «Este dispositivo» in the sidebar: name and free space.
public struct SyncSidebarThisDevice: View {
    let config: SyncUIConfig
    @State private var free: Int64? = SyncFreeSpace.availableBytes()

    public init(config: SyncUIConfig) { self.config = config }

    public var body: some View {
        let detail = free.map(SyncText.freeSpace(bytes:)) ?? "Espacio desconocido"
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(config.thisDeviceName)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: config.thisDeviceName.contains("Mac") ? "laptopcomputer" : "ipad")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Este dispositivo, \(config.thisDeviceName), \(detail)")
        .accessibilityIdentifier(SyncAccessibilityID.sidebarThisDevice)
    }
}

/// A paired device in the sidebar: «En la red local», «En pausa», «Sin conexión · hace 1 h».
public struct SyncSidebarDeviceRow: View {
    let device: SyncDeviceSummary
    let paused: Bool
    let now: Date

    public init(device: SyncDeviceSummary, paused: Bool, now: Date) {
        self.device = device
        self.paused = paused
        self.now = now
    }

    public var body: some View {
        let detail = SyncText.sidebarDetail(device, paused: paused, now: now)
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: device.platform.symbol)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(device.name), \(detail)")
        .accessibilityIdentifier(SyncAccessibilityID.sidebarDevice(device.pin.string))
    }
}

/// «Vincular dispositivo» (nothing paired yet) or «Vincular otro».
public struct SyncSidebarPairRow: View {
    let hasDevices: Bool

    public init(hasDevices: Bool) { self.hasDevices = hasDevices }

    public var body: some View {
        let title = hasDevices ? "Vincular otro" : "Vincular dispositivo"
        Label(title, systemImage: "plus")
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(title)
            .accessibilityIdentifier(SyncAccessibilityID.sidebarPair)
    }
}

/// The sidebar note under the library: what this library shares, by consent state.
public enum SyncFooter {
    public static func text(consent: SyncConsentState?, devices: Int, exportExtension: String) -> String {
        switch consent {
        case .on? where devices > 0:
            return "Biblioteca local de este dispositivo\nSincroniza con tus dispositivos en la red local"
        case .on?:
            return "Biblioteca local de este dispositivo\nVinculá un dispositivo para sincronizar"
        case .permissionDenied?:
            return "Biblioteca local de este dispositivo\nSin acceso a la red local · se comparte con \(exportExtension)"
        case .off?, nil:
            return "Biblioteca local de este dispositivo\nSincronización desactivada · se comparte con \(exportExtension)"
        }
    }
}

extension View {
    /// Row actions («Revisar», «Editar», «Pausar», «Ver», «Cerrar»): borderless and tinted like links on every platform.
    /// macOS draws a borderless button in the label color, where it barely reads as an action; iPad and Android tint
    /// them, as the prototype does.
    func syncRowAction() -> some View {
        buttonStyle(.borderless).foregroundStyle(.tint)
    }
}

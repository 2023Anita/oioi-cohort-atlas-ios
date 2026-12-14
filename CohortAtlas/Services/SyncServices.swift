// OiOi Cohort Atlas · P2 app services: this device's identity (Keychain, this device only), the PDF store for
// sync, codebook / template file helpers shared by the screens and the hosted tests, and QR codes for invites.

import Foundation
import Security
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import CohortCore
import CohortStore

enum DeviceKeychain {
    static let service = "com.oioiacademy.cohortatlas.device"

    /// The device's signing / key-agreement identity; created on first use. Never leaves the device, never in
    /// iCloud Keychain (…ThisDeviceOnly, not synchronizable).
    static func identity() -> DeviceIdentity {
        if AppModel.isUITest { return DeviceIdentity(deviceId: AppModel.launchValue("-CA_DEVICE_ID") ?? "uitest-device") }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: "identity", kSecReturnData as String: true]
        var out: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
           let id = try? JSONDecoder().decode(DeviceIdentity.self, from: data) {
            return id
        }
        let id = DeviceIdentity()
        if let data = try? JSONEncoder().encode(id) {
            let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                      kSecAttrAccount as String: "identity", kSecValueData as String: data,
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                      kSecAttrSynchronizable as String: false]
            SecItemAdd(add as CFDictionary, nil)
        }
        return id
    }

    /// b13 (P0-1 换机迁移): take over the identity of the device a library backup came from.
    static func replace(_ id: DeviceIdentity) {
        guard !AppModel.isUITest, let data = try? JSONEncoder().encode(id) else { return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "identity"]
        SecItemDelete(q as CFDictionary)
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: "identity", kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                  kSecAttrSynchronizable as String: false]
        SecItemAdd(add as CFDictionary, nil)
    }
}

enum AppFileStore {
    /// b13 (P0-4): packages carry redacted copies (PDFRedactor); originals stay here and go sealed to the owner only.
    static func make() -> DirectoryFileStore {
        DirectoryFileStore(root: (try? StorageLocation.root()) ?? FileManager.default.temporaryDirectory,
                           redactor: { PDFRedactor.redact($0) })
    }
}

/// Variable catalog as a Codebook: codebook.md (one section per field) + codebook.csv, zipped for the share sheet.
@MainActor
enum CodebookExport {
    static func make(snapshot s: ProjectSnapshot, dictionary: LabDictionary) throws -> URL {
        let entries = VariableCatalog.build(fields: s.fields, rules: s.rules, patients: s.patients, values: s.values)
        let base = Exporter.safeFileName(s.project.name) + "_codebook_" + DayMath.iso(Date(), time: false)
        let files = [
            ZipEntry(name: base + "/codebook.md", data: Data(VariableCatalog.markdown(entries, projectName: s.project.name, dictionary: dictionary).utf8)),
            ZipEntry(name: base + "/codebook.csv", data: Data(VariableCatalog.csv(entries, dictionary: dictionary).utf8)),
        ]
        return try ExportService.write(Zip.write(files), name: base + ".zip")
    }
}

/// Template JSON in / out (template library screen and hosted tests).
@MainActor
enum TemplateIO {
    static func exportFile(_ t: ProjectTemplate) throws -> URL {
        try ExportService.write(t.json(), name: Exporter.safeFileName(t.displayName(AppLanguage.shared.code)) + ".cohort-template.json")
    }

    /// Validate and store an imported template (a copy of a bundled one gets a new id).
    @discardableResult
    static func importData(_ data: Data, repository: CohortRepository) throws -> ProjectTemplate {
        var t = try ProjectTemplate.decode(data)
        if t.source == .builtIn || TemplateLibrary.builtIn(id: t.id) != nil { t.id = NewID.make() }
        t.source = .imported
        try repository.saveTemplate(t)
        return t
    }
}

enum QRCode {
    static let joinScheme = "oioicohortatlas"

    static func joinURL(code: String) -> String { "\(joinScheme)://join?c=\(code)" }

    /// Invite code from a scanned / opened link or pasted text.
    static func inviteCode(from text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let u = URLComponents(string: t), u.scheme == joinScheme, let c = u.queryItems?.first(where: { $0.name == "c" })?.value { return c }
        return t
    }

    static func image(_ text: String, scale: CGFloat = 8) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

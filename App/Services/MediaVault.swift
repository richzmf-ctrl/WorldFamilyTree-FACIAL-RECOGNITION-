import Foundation
import UIKit
import EarthwatchCore

/// Encrypted file storage for photos, videos, documents and face crops.
final class MediaVault {
    let directory: URL
    let vault: Vault

    init(directory: URL, vault: Vault) {
        self.directory = directory
        self.vault = vault
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    @discardableResult
    func write(_ data: Data, fileName: String = UUID().uuidString + ".ewv") throws -> String {
        let sealed = try vault.seal(data)
        try sealed.write(to: directory.appendingPathComponent(fileName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return fileName
    }

    func read(_ fileName: String) throws -> Data {
        try vault.open(try Data(contentsOf: directory.appendingPathComponent(fileName)))
    }

    func image(_ fileName: String) -> UIImage? {
        (try? read(fileName)).flatMap(UIImage.init(data:))
    }

    /// Decrypts to a temporary file for playback/sharing. Caller should delete it when done.
    func temporaryFile(_ fileName: String, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try read(fileName).write(to: url, options: [.completeFileProtection])
        return url
    }

    func delete(_ fileName: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var totalBytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

extension UIImage {
    /// Redraws so pixel data matches `.up` orientation (simplifies Vision coordinates).
    func normalizedUp(maxDimension: CGFloat = 2048) -> UIImage {
        let scaleFactor = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scaleFactor).rounded(), height: (size.height * scaleFactor).rounded())
        if imageOrientation == .up && scaleFactor == 1 && scale == 1 { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }

    func jpeg(_ q: CGFloat = 0.9) -> Data? { jpegData(compressionQuality: q) }
}

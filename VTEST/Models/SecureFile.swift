import Foundation

struct SecureFile: Identifiable {
    var id: URL { url }
    let url: URL
    let creationDate: Date
    let fileType: MediaType
    let bytes: Int

    var title: LocalizedStringResource {
        switch fileType {
        case .image: return LocalizedStringResource("Photo", comment: "Vault row for an encrypted image")
        case .video: return LocalizedStringResource("Video", comment: "Vault row for an encrypted movie")
        case .unknown: return LocalizedStringResource("Private item", comment: "Vault row with unreadable metadata")
        }
    }
}

import Foundation

struct PlaybackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

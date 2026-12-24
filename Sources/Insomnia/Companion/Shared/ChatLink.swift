import Foundation

/// Asks the Mac to summarize one chat, or checks on a summary being written.
/// It names the chat by the short tag from the Mac's report, never by a real
/// session identifier.
struct ChatRequest: Codable, Equatable, Sendable {
    enum Ask: String, Codable, Sendable { case summary }
    let ask: Ask
    let chat: String
    let job: UUID

    static let maxPacket = 4096
    fileprivate func checked() throws -> Self {
        guard chat.utf8.count <= 80, !chat.isEmpty else { throw LinkError.badRecord }
        return self
    }
}

struct ChatUpdate: Codable, Equatable, Sendable {
    let happened: String
    let now: String
    let next: String
    let made: Date
}

struct ChatReply: Codable, Equatable, Sendable {
    var summary: ChatUpdate? = nil
    var working = false
    var problem: String? = nil

    static let maxPacket = 64 * 1024
}

// Older Macs close the connection on this marker, so the phone only uses it
// when the Mac's report says it offers chat summaries.
extension PhonePair {
    func chatMarker(for challenge: Data) -> Data { marker("phone-chat-frame", for: challenge) }
    func acceptsChatMarker(_ marker: Data, for challenge: Data) -> Bool { accepts(marker, as: "phone-chat-frame", for: challenge) }

    func sealChat(_ request: ChatRequest, challenge: Data) throws -> Data {
        try seal(request.checked(), as: "chat-request-v1", challenge: challenge, limit: ChatRequest.maxPacket)
    }
    func openChat(_ packet: Data, challenge: Data) throws -> ChatRequest {
        try (open(packet, as: "chat-request-v1", challenge: challenge) as ChatRequest).checked()
    }
    func sealChat(_ reply: ChatReply, challenge: Data) throws -> Data {
        try seal(reply, as: "chat-reply-v1", challenge: challenge, limit: ChatReply.maxPacket)
    }
    func openReply(_ packet: Data, challenge: Data) throws -> ChatReply {
        try open(packet, as: "chat-reply-v1", challenge: challenge)
    }
}

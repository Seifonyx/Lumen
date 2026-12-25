import Foundation

public enum WebSyncError: Error, LocalizedError {
    case deleted, conflict, unsupported, invalid
    public var errorDescription: String? {
        switch self {
        case .deleted: "This chat was deleted on another device."
        case .conflict: "This chat changed on another device. Your new messages are saved on this iPhone; reopen the chat before continuing."
        case .unsupported: "This chat uses a history format this version cannot update."
        case .invalid: "The saved conversation could not be read."
        }
    }
}

public struct WebChatAppendPlan {
    public let metadata: [String: Any]
    public let messages: [String: [String: Any]]
}

/// The existing web schema. Mutations deliberately patch only fields owned by native chat.
public enum WebChatCodec {
    private static func documentID(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty, !value.contains("/") else { return nil }
        return value
    }
    private static func date(_ value: Any?) -> Date {
        Date(timeIntervalSince1970: ((value as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000) / 1000)
    }
    public static func isTombstone(_ fields: [String: Any]?) -> Bool { fields?["deleted"] as? Bool == true }
    public static func revision(_ fields: [String: Any]) -> Double {
        (fields["rev"] as? NSNumber)?.doubleValue ?? (fields["updatedAt"] as? NSNumber)?.doubleValue ?? 0
    }
    public static func conversation(id: String, fields: [String: Any]) throws -> Conversation {
        guard fields["deleted"] as? Bool != true else { throw WebSyncError.deleted }
        var result = Conversation(id: id, title: fields["title"] as? String ?? "New conversation",
                                  selectedModelId: fields["model"] as? String,
                                  createdAt: date(fields["createdAt"]), updatedAt: date(fields["updatedAt"]))
        result.selectedProviderId = fields["nativeProvider"] as? String
        result.remoteMessageIDs = fields["ids"] as? [String]
        result.remoteRevision = revision(fields)
        result.historyLoaded = false
        result.archived = fields["archived"] as? Bool
        result.pinned = fields["pinned"] as? Bool
        result.lineageRootID = documentID(fields["nativeRoot"])
        result.parentConversationID = documentID(fields["nativeParent"])
        result.revisionLabel = fields["nativeVersionLabel"] as? String
        if let project = fields["projectId"] as? String, !project.isEmpty { result.projectId = project }
        if let section = fields["nativeSection"] as? String, !section.isEmpty { result.sectionId = section }
        result.summary = ChatSummary(fields: fields["summary"])
        return result
    }
    public static func message(id: String, fields: [String: Any]) throws -> ChatMessage {
        guard let rawRole = fields["role"] as? String, let role = MessageRole(rawValue: rawRole) else { throw WebSyncError.invalid }
        let status: MessageStatus
        switch fields["status"] as? String {
        case "streaming": status = .stopped // A web stream is not running inside this app.
        case "stopped": status = .stopped
        case "error": status = .error(fields["error"] as? String ?? "The reply could not finish.")
        default: status = .completed
        }
        var message = ChatMessage(id: id, role: role, content: fields["text"] as? String ?? "",
                                  timestamp: date(fields["createdAt"]),
                                  attachmentNames: (fields["files"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, status: status,
                                  attachments: (fields["files"] as? [[String: Any]])?.compactMap(ChatAttachment.web))
        if role == .assistant {
            message.modelID = fields["model"] as? String
            message.route = fields["route"] as? String
            message.thinking = fields["thinking"] as? String
            message.imagePrompt = fields["imagePrompt"] as? String
            message.notices = fields["notices"] as? [String]
            message.knowledgeSources = KnowledgeSource.web(fields["knowledgeSources"])
            let sources = (fields["sources"] as? [[String: Any]])?.compactMap { item -> WebSource? in
                guard let url = item["url"] as? String, url.hasPrefix("http") else { return nil }
                return WebSource(title: (item["title"] as? String) ?? url, url: url)
            }
            if let sources, !sources.isEmpty { message.sources = Array(sources.prefix(60)) }
            if let research = fields["research"] as? [String: Any], let phase = (research["phase"] as? String).flatMap(ResearchProgress.Phase.init) {
                let steps = (research["steps"] as? [[String: Any]] ?? []).prefix(12).compactMap { step -> ResearchStep? in
                    guard let query = step["query"] as? String else { return nil }
                    let found = (step["sources"] as? [[String: Any]])?.compactMap { item -> WebSource? in
                        guard let url = item["url"] as? String, url.hasPrefix("http") else { return nil }
                        return WebSource(title: (item["title"] as? String) ?? url, url: url)
                    }
                    return ResearchStep(query: query, status: (step["status"] as? String).flatMap(ResearchStep.Status.init) ?? .done, sources: found)
                }
                // A web report still being written isn't being written here.
                message.research = ResearchProgress(phase: [.planning, .searching, .writing].contains(phase) ? .stopped : phase, steps: Array(steps))
            }
        } else if role == .user, fields["deepResearch"] as? Bool == true {
            message.deepResearch = true
        }
        return message
    }
    public static func metadataPatch(_ patch: ChatMetadataPatch, remote: [String: Any]?) throws -> [String: Any] {
        guard let remote else { throw WebSyncError.conflict }
        guard !isTombstone(remote) else { throw WebSyncError.deleted }
        if remote["nativeMetadataOp"] as? String == patch.id { return [:] }
        let now = Date().timeIntervalSince1970 * 1000
        var fields: [String: Any] = ["updatedAt": now, "rev": max(now, revision(remote) + 1), "nativeMetadataOp": patch.id]
        if let title = patch.title { fields["title"] = title }
        if let pinned = patch.pinned { fields["pinned"] = pinned }
        if let archived = patch.archived { fields["archived"] = archived }
        // The web treats a missing or null projectId as "no project".
        if let project = patch.project { fields["projectId"] = project.projectID ?? NSNull() }
        if let section = patch.section { fields["nativeSection"] = section.sectionID ?? NSNull() }
        return fields
    }
    public static func append(chat: Conversation, messageIDs: Set<String>, remote: [String: Any]?,
                              existingMessages: [String: [String: Any]], sourceMetadata: [String: Any]? = nil,
                              inheritedMessages: [String: [String: Any]] = [:]) throws -> WebChatAppendPlan {
        if remote?["deleted"] as? Bool == true { throw WebSyncError.deleted }
        if remote == nil, chat.parentConversationID != nil, sourceMetadata == nil { throw WebSyncError.conflict }
        if remote == nil, isTombstone(sourceMetadata) { throw WebSyncError.conflict }
        if remote != nil, remote?["ids"] == nil, (remote?["count"] as? Int ?? 0) > 0 { throw WebSyncError.unsupported }
        var ids = remote?["ids"] as? [String] ?? []
        var writes: [String: [String: Any]] = [:]
        for message in chat.messages where messageIDs.contains(message.id) {
            if let existing = existingMessages[message.id] {
                guard existing["text"] as? String == message.content, ids.contains(message.id) else { throw WebSyncError.conflict }
                continue
            }
            guard !ids.contains(message.id) else { throw WebSyncError.conflict }
            let inherited = inheritedMessages[message.id]
            if chat.inheritedMessageIDs?.contains(message.id) == true {
                guard sourceMetadata != nil, !isTombstone(sourceMetadata), inherited != nil else { throw WebSyncError.conflict }
            }
            if let inherited {
                guard inherited["role"] as? String == message.role.rawValue else { throw WebSyncError.conflict }
                if message.sourceMessageID == nil, inherited["text"] as? String != message.content { throw WebSyncError.conflict }
            } else if (sourceMetadata?["ids"] as? [String])?.contains(message.sourceMessageID ?? message.id) == true {
                throw WebSyncError.conflict
            }
            let index = ids.count
            ids.append(message.id)
            let status: String
            switch message.status {
            case .completed: status = "done"
            case .stopped: status = "stopped"
            case .error: status = "error"
            default: throw WebSyncError.invalid // Never upload a partial assistant as a completed reply.
            }
            var fields = inherited ?? [:]
            fields.merge(["id": message.id, "role": message.role.rawValue, "text": message.content,
                          "createdAt": message.timestamp.timeIntervalSince1970 * 1000,
                          "index": index, "status": status]) { _, new in new }
            if let model = message.modelID ?? chat.selectedModelId, fields["model"] == nil || message.sourceMessageID != nil { fields["model"] = model }
            if let route = message.route { fields["route"] = route }
            if let thinking = message.thinking, !thinking.isEmpty { fields["thinking"] = String(thinking.prefix(60_000)) }
            if message.deepResearch == true { fields["deepResearch"] = true }
            if let notices = message.notices, !notices.isEmpty { fields["notices"] = notices }
            if let prompt = message.imagePrompt { fields["imagePrompt"] = String(prompt.prefix(1000)) }
            if let sources = message.knowledgeSources, !sources.isEmpty { fields["knowledgeSources"] = sources.prefix(6).map(\.webFields) }
            if let research = message.research {
                fields["research"] = ["phase": research.phase.rawValue, "steps": research.steps.prefix(12).map { step -> [String: Any] in
                    ["query": String(step.query.prefix(300)), "status": step.status.rawValue,
                     "sources": (step.sources ?? []).prefix(12).map { ["title": String($0.title.prefix(300)), "url": String($0.url.prefix(2048))] }]
                }]
            }
            if let sources = message.sources, !sources.isEmpty {
                fields["sources"] = sources.prefix(60).map { ["title": String($0.title.prefix(300)), "url": String($0.url.prefix(2048))] }
            }
            if case .error = message.status {} else { fields.removeValue(forKey: "error") }
            if case .error(let error) = message.status { fields["error"] = error }
            if let attachments = message.attachments, !attachments.isEmpty, fields["files"] == nil {
                fields["files"] = attachments.map(\.webFields)
            }
            writes[message.id] = fields
        }
        let now = Date().timeIntervalSince1970 * 1000
        var metadata: [String: Any] = ["ids": ids, "count": ids.count, "updatedAt": now,
                                        "rev": max(now, ((remote?["rev"] as? NSNumber)?.doubleValue ?? 0) + 1)]
        if remote == nil {
            for key in ["projectId", "assistant", "documents", "context", "repo", "tags"] {
                if let value = sourceMetadata?[key] { metadata[key] = value }
            }
            if metadata["projectId"] == nil, let project = chat.projectId { metadata["projectId"] = project }
            metadata["title"] = chat.title
            metadata["createdAt"] = chat.createdAt.timeIntervalSince1970 * 1000
            metadata["pinned"] = chat.pinned ?? false
            metadata["archived"] = chat.archived ?? false
            metadata["deleted"] = false
            if let root = chat.lineageRootID { metadata["nativeRoot"] = root }
            if let parent = chat.parentConversationID { metadata["nativeParent"] = parent }
            if let label = chat.revisionLabel { metadata["nativeVersionLabel"] = label }
            if let section = chat.sectionId { metadata["nativeSection"] = section }
        }
        if let model = chat.selectedModelId { metadata["model"] = model }
        if let provider = chat.selectedProviderId { metadata["nativeProvider"] = provider }
        // The newer summary wins, so one the web made meanwhile is kept.
        if let summary = chat.summary, summary.createdAt > (ChatSummary(fields: remote?["summary"])?.createdAt ?? 0) { metadata["summary"] = summary.fields }
        return WebChatAppendPlan(metadata: metadata, messages: writes)
    }
}

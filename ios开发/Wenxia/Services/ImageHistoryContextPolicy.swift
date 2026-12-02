import Foundation

/// 发给模型的消息里的图（第 76 条）：没压缩的消息里的图一直带原图；压缩掉的图按 `img_` 编号用 view_earlier_image 取（第 154 条）。
/// 第 154 条删掉了 8 月底停用的"历史图片编号"那一整套（`[历史图片]`、`read_image`、图片轻量摘要）和发送前清理旧标记那一步。
struct ImageHistoryContextPolicy: Sendable {
    /// 没压缩的消息里的图一直带原图（第 76 条，10-24 用户："图片不再搞三轮的准则"）：原来只带最近 3 个完成轮次的，
    /// 每开一轮滑出去一张，从那里往后提示词缓存不中。压缩掉的图要看用 view_earlier_image 取。
    /// `excludedImageAttachmentIDs`：这次不能带的图（模型不支持时的 PDF 页面图）。
    func requestMessages(
        from recentMessages: [ChatMessage],
        activeImageAttachmentIDs: Set<UUID>,
        // Fail closed for callers that have not proved image capability.
        // Production callers pass true only after the selected format/model
        // is confirmed able to carry image input.
        preserveRealImages: Bool = false,
        excludedImageAttachmentIDs: Set<UUID> = []
    ) -> [ChatMessage] {
        recentMessages.map { message in
            var requestMessage = message
            requestMessage.attachments.removeAll {
                $0.kind == .image
                    && !(activeImageAttachmentIDs.contains($0.id)
                        && ($0.isPDFAttachment
                            || (preserveRealImages
                                && !excludedImageAttachmentIDs.contains($0.id)
                                && canPreserveRealImage($0))))
            }
            return requestMessage
        }
    }

    private func canPreserveRealImage(_ attachment: ChatAttachment) -> Bool {
        guard !attachment.isPDFAttachment,
              attachment.isAvailable else {
            return false
        }
        guard let data = attachment.rawData else {
            return false
        }
        return !data.isEmpty && data.count <= ChatAttachment.maxHistoryImageByteCount
    }
}

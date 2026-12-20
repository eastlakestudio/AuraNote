import SwiftUI

/// 收集各段在 ScrollView 坐标系中的位置
struct SegmentFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

class SegmentFrameCache {
    var frames: [String: CGRect] = [:]
}

struct UnifiedTranscriptEditor: View {
    @Binding var segments: [TranscriptSegment]
    @Binding var filterSpeaker: MeetingSpeakerIdentity?
    @Binding var activeSegmentId: String?
    @Binding var scrollToId: String?
    let speakerNames: MeetingSpeakerNames
    var searchQuery: String = ""
    var flashSegmentId: String? = nil
    var onFlashDone: (() -> Void)? = nil
    var onPlaySegment: ((TranscriptSegment) -> Void)?
    var onAssignSpeaker: (String) -> Void
    var onTextChanged: ((String, String) -> Void)?
    var onReplaceSegments: ([String], [TranscriptSegment]) -> Bool

    @State private var frameCache = SegmentFrameCache()
    @State private var scrollViewHeight: CGFloat = 0

    private let speakerColors: [Color] = [.purple, .blue, .orange, .green, .pink, .teal, .indigo, .mint, .cyan, .brown, .yellow]

    private var speakerColorIndices: [MeetingSpeakerIdentity: Int] {
        var indices = [MeetingSpeakerIdentity: Int]()
        for segment in segments {
            let speaker = speakerNames.identity(label: segment.speakerLabel, contactID: segment.contactId, manual: segment.isManualEdit)
            if speaker.label != "?", indices[speaker] == nil { indices[speaker] = indices.count }
        }
        return indices
    }

    private var displayedSegments: [(Int, TranscriptSegment)] {
        segments.filter { $0.isFinal }.enumerated().compactMap { idx, seg in
            if let filter = filterSpeaker, speakerNames.identity(label: seg.speakerLabel, contactID: seg.contactId, manual: seg.isManualEdit) != filter { return nil }
            return (idx, seg)
        }
    }

    var body: some View {
        let visibleRows = displayedSegments
        VStack(spacing: 0) {
            if filterSpeaker != nil, let first = visibleRows.first?.1 {
                let label = speakerNames.name(label: first.speakerLabel, contactID: first.contactId, manual: first.isManualEdit)
                HStack {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .foregroundStyle(.purple)
                    Text(String(format: loc("filter_prefix"), label == "?" ? loc("unassigned_speaker") : label)).font(.subheadline).foregroundStyle(.purple)
                    Spacer()
                    Button { filterSpeaker = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.purple.opacity(0.08))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let colors = speakerColorIndices
                        ForEach(visibleRows, id: \.1.id) { displayedIdx, seg in
                            let identity = speakerNames.identity(label: seg.speakerLabel, contactID: seg.contactId, manual: seg.isManualEdit)
                            TranscriptRow(
                                segment: seg,
                                index: displayedIdx + 1,
                                isFirst: displayedIdx == 0,
                                isActive: seg.id == activeSegmentId,
                                searchQuery: searchQuery,
                                flashSegmentId: flashSegmentId,
                                speakerName: speakerNames.name(label: seg.speakerLabel, contactID: seg.contactId, manual: seg.isManualEdit),
                                speakerColor: identity.label == "?" ? .secondary : speakerColors[(colors[identity] ?? 0) % speakerColors.count],
                                onTextChange: { newText in
                                    if let si = segments.firstIndex(where: { $0.id == seg.id }) {
                                        segments[si].text = newText
                                        onTextChanged?(seg.id, newText)
                                    }
                                },
                                onAssignSpeaker: { onAssignSpeaker(seg.id) },
                                onMergeUp: {
                                    if let si = segments.firstIndex(where: { $0.id == seg.id }) {
                                        mergeUp(si)
                                    }
                                },
                                onSplitAfter: { firstText, secondText in
                                    guard let index = segments.firstIndex(where: { $0.id == seg.id }),
                                          let (first, second) = segments[index].split(
                                              firstText: firstText, secondText: secondText
                                          ),
                                          onReplaceSegments([seg.id], [first, second]) else { return false }
                                    segments.replaceSubrange(index...index, with: [first, second])
                                    return true
                                },
                                onPlay: onPlaySegment.map { play in { play(seg) } },
                                onFlashDone: { onFlashDone?() }
                            )
                            .id(seg.id)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: SegmentFrameKey.self,
                                        value: [seg.id: geo.frame(in: .named("ts"))]
                                    )
                                }
                            )
                            
                            // 淡分割线（非最后一项）
                            if displayedIdx != visibleRows.last?.0 {
                                Rectangle()
                                    .fill(Color.secondary.opacity(0.12))
                                    .frame(height: 1)
                                    .padding(.leading, 80)
                            }
                        }
                    }
                }
                .coordinateSpace(name: "ts")
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { scrollViewHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, h in scrollViewHeight = h }
                    }
                )
                .onPreferenceChange(SegmentFrameKey.self) { frameCache.frames = $0 }
                .onChange(of: activeSegmentId) { _, newId in
                    guard let id = newId else { return }
                    // 底色先切换（即时生效，通过 isActive 绑定）
                    // 延迟滚动，确保高亮切换完成，再判断是否需要滚动
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        let em: CGFloat = 18
                        let threshold: CGFloat = 6 * em
                        let shouldScroll: Bool
                        if let frame = frameCache.frames[id], scrollViewHeight > 0 {
                            // 仅当段在可视区底部 6em 内或已滚出顶部时才触发滚动
                            shouldScroll = frame.minY > scrollViewHeight - threshold || frame.minY < -threshold
                        } else {
                            shouldScroll = true
                        }
                        if shouldScroll {
                            withAnimation(.easeOut(duration: 2.0)) {
                                proxy.scrollTo(id, anchor: .top)
                            }
                        }
                    }
                }
                .onChange(of: scrollToId) { _, targetId in
                    guard let id = targetId else { return }
                    // 搜索定位：立即滚动到目标段
                    withAnimation(.easeOut(duration: 0.5)) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                    // 滚动完成后清除，避免重复触发
                    DispatchQueue.main.async { scrollToId = nil }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func mergeUp(_ idx: Int) {
        guard idx > 0 else { return }
        let prev = segments[idx - 1], curr = segments[idx]
        guard speakerNames.identity(label: prev.speakerLabel, contactID: prev.contactId, manual: prev.isManualEdit) ==
                speakerNames.identity(label: curr.speakerLabel, contactID: curr.contactId, manual: curr.isManualEdit) else { return }
        let merged = TranscriptSegment(
            id: prev.id, startTime: prev.startTime, endTime: max(prev.endTime, curr.endTime),
            text: prev.text.isEmpty ? curr.text : prev.text + " " + curr.text,
            speakerLabel: prev.speakerLabel, contactId: prev.contactId, isFinal: true,
            isManualEdit: prev.isManualEdit || curr.isManualEdit
        )
        guard onReplaceSegments([prev.id, curr.id], [merged]) else { return }
        segments.replaceSubrange((idx - 1)...idx, with: [merged])
    }
}

struct TranscriptRow: View {
    let segment: TranscriptSegment
    let index: Int
    let isFirst: Bool
    let isActive: Bool
    let searchQuery: String
    let flashSegmentId: String?
    let speakerName: String
    let speakerColor: Color
    var onTextChange: (String) -> Void
    var onAssignSpeaker: () -> Void
    var onMergeUp: () -> Void
    var onSplitAfter: (String, String) -> Bool
    var onPlay: (() -> Void)?
    var onFlashDone: (() -> Void)?

    @State private var editText: String
    @State private var failedSplitDraft: String?
    @State private var skipNextNewlineCheck = false
    @State private var isEditing = false          // 编辑模式开关（与 FocusState 分离，避免 LazyVStack 中 focus 失效）
    @FocusState private var isTextFieldFocused: Bool
    @State private var isHovered = false
    @State private var flashOpacity: Double = 0
    @State private var editorHeight: CGFloat = 36

    private var isSearchMatch: Bool {
        guard !searchQuery.isEmpty else { return false }
        return segment.text.lowercased().contains(searchQuery.lowercased())
    }

    private var isFlashTarget: Bool {
        guard let fid = flashSegmentId else { return false }
        return segment.id == fid
    }

    /// 根据文本行数估算 TextEditor 高度（字体 17pt + 行间距 6pt ≈ 23pt/行 + 内边距）
    private var estimatedTextEditorHeight: CGFloat {
        let lineCount = max(1, editText.components(separatedBy: "\n").count)
        return CGFloat(lineCount) * 23 + 16
    }

    init(segment: TranscriptSegment, index: Int, isFirst: Bool, isActive: Bool, searchQuery: String = "", flashSegmentId: String? = nil, speakerName: String, speakerColor: Color, onTextChange: @escaping (String) -> Void, onAssignSpeaker: @escaping () -> Void, onMergeUp: @escaping () -> Void, onSplitAfter: @escaping (String, String) -> Bool, onPlay: (() -> Void)? = nil, onFlashDone: (() -> Void)? = nil) {
        self.segment = segment; self.index = index; self.isFirst = isFirst; self.isActive = isActive
        self.searchQuery = searchQuery; self.flashSegmentId = flashSegmentId
        self.speakerName = speakerName
        self.speakerColor = speakerColor
        self.onTextChange = onTextChange; self.onAssignSpeaker = onAssignSpeaker
        self.onMergeUp = onMergeUp; self.onSplitAfter = onSplitAfter; self.onPlay = onPlay
        self.onFlashDone = onFlashDone
        self._editText = State(initialValue: segment.text)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // 第一行：序号 + 播放 + 时间范围 + 说话人 + 合并
            HStack(spacing: 6) {
                Text(String(format: "#%04d", index))
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            
                if let onPlay {
                    Button(action: onPlay) {
                        Image(systemName: "play.circle.fill").font(.caption).foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                    .help(loc("play"))
                }
            
                Text(segment.formattedTimeRange)
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)

                MeetingSpeakerButton(label: speakerName, tint: speakerColor, action: onAssignSpeaker)
                    .disabled(segment.isPlaceholder)

                Spacer()

                if isHovered {
                    HStack(spacing: 12) {
                        if !isEditing {
                            Button(action: { enterEditMode() }) {
                                Image(systemName: "pencil").font(.system(size: 11, weight: .bold)).foregroundStyle(.blue.opacity(0.7))
                            }.buttonStyle(.plain).help("编辑")
                        } else {
                            Button(action: { commitEdit() }) {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.green.opacity(0.8))
                            }.buttonStyle(.plain).help("完成编辑")
                        }
                        
                        if !isFirst {
                            Button(action: onMergeUp) {
                                Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold)).foregroundStyle(.orange.opacity(0.7))
                            }.buttonStyle(.plain).help(loc("merge"))
                        }
                    }
                } else {
                    // 占位，避免由于按钮出现/消失导致布局闪烁
                    Color.clear.frame(width: 40, height: 16)
                }
            }
            .padding(.trailing, 16)

            // 第二行：文本（左对齐说话人标签位置，右对齐到合并按钮左侧）
            HStack(alignment: .top, spacing: 0) {
                Spacer().frame(width: 32)  // # 序号标签宽度
                Spacer().frame(width: 22)  // ▶ 按钮宽度
                Spacer().frame(width: 42)  // 开始时间宽度
                if segment.isPlaceholder {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.6)
                        Text(loc("transcribing_placeholder"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                } else if isSearchMatch && !searchQuery.isEmpty {
                    highlightedTextView
                } else {
                    if !isEditing {
                        Text(editText.isEmpty ? " " : editText)
                            .font(.body)
                            .lineSpacing(6)
                            .padding(.vertical, 2)
                            .textSelection(.enabled)
                    } else {
                        TextEditor(text: $editText)
                            .font(.body)
                            .lineSpacing(6)
                            .focused($isTextFieldFocused)
                            #if os(macOS)
                            .onExitCommand(perform: commitEdit)
                            #endif
                            .frame(minHeight: editorHeight, maxHeight: max(editorHeight, 300))
                            .scrollContentBackground(.hidden)
                            .padding(.vertical, 1)
                            .padding(.horizontal, 2)
                            .background(Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.blue.opacity(0.3), lineWidth: 1)
                            )
                            .onAppear {
                                // 初始隐藏 focus ring，用自定义边框代替
                                isTextFieldFocused = true
                            }
                    }
                }
                Spacer().frame(width: 28)  // 留出合并按钮区域空间
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .onChange(of: editText) { _, newValue in
            if isEditing {
                // 根据文本行数自适应编辑器高度（+1 行余量防止边框挤压缩行）
                let lines = newValue.components(separatedBy: "\n")
                var totalLines = 1
                for line in lines {
                    let charCount = Double(line.count)
                    let wrapLines = max(1, Int(ceil(charCount / 45.0)))
                    totalLines += wrapLines
                }
                editorHeight = max(36, CGFloat(totalLines) * 23 + 12)

                if skipNextNewlineCheck { skipNextNewlineCheck = false; return }
                failedSplitDraft = nil
                // TextEditor 按 Enter → 插入 \n
                // 检测到 \n 说明用户按了 Enter 或粘贴了包含换行的文本
                if newValue.contains("\n") {
                    let parts = newValue.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    let firstPart = parts[safe: 0] ?? ""
                    let secondPart = parts[safe: 1] ?? ""
                    let trimmedSecond = secondPart.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedSecond.isEmpty {
                        onTextChange(firstPart)
                        editText = firstPart
                    } else if onSplitAfter(firstPart, trimmedSecond) {
                        editText = firstPart
                    } else {
                        failedSplitDraft = newValue
                    }
                }
            }
        }
        .contextMenu {
            Button(speakerText("指定发言人…", "Assign speaker…"), action: onAssignSpeaker)
                .disabled(segment.isPlaceholder)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(segment.text, forType: .string)
            } label: {
                Label(loc("copy"), systemImage: "doc.on.doc")
            }
            .keyboardShortcut("c", modifiers: [])
        }
        .background(
            Group {
                if isEditing { Color.blue.opacity(0.12) }
                else if isActive { Color.purple.opacity(0.18) }
                else if flashOpacity > 0 { Color.yellow.opacity(flashOpacity) }
                else if isSearchMatch { Color.purple.opacity(0.15) }
                else if isHovered { Color.blue.opacity(0.08) }
                else { Color.clear }
            }
        )
        .overlay(alignment: .leading) {
            Group {
                if isEditing { Rectangle().fill(Color.blue.opacity(0.5)).frame(width: 3) }
                else if isActive { Rectangle().fill(Color.purple.opacity(0.6)).frame(width: 3) }
                else if isHovered { Rectangle().fill(Color.blue.opacity(0.3)).frame(width: 3) }
            }
        }
        .onHover { h in withAnimation(.easeInOut(duration: 0.1)) { isHovered = h } }
        .onChange(of: segment.text) { _, newText in skipNextNewlineCheck = newText != editText; editText = newText }
        .onChange(of: flashSegmentId) { _, newId in
            if newId == segment.id { triggerFlash() }
        }
    }
    private func formatTime(_ t: Double) -> String {
        let m = Int(t)/60, s = Int(t)%60; return String(format: "%02d:%02d", m, s)
    }

    /// 搜索定位闪烁动画：黄色底色闪烁 3 次
    private func triggerFlash() {
        Task { @MainActor in
            for i in 0..<6 {
                withAnimation(.easeInOut(duration: 0.1)) {
                    flashOpacity = i % 2 == 0 ? 0.35 : 0
                }
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            flashOpacity = 0
            onFlashDone?()
        }
    }
    private func formatDuration(_ t: Double) -> String {
        if t < 1 { return "" }
        let m = Int(t)/60, s = Int(t)%60
        if m > 0 { return String(format: loc("duration_min_sec"), m, s) }
        return String(format: loc("duration_sec_only"), s)
    }


    /// 进入编辑模式
    private func enterEditMode() {
        isEditing = true
        // 延迟设置 focus，确保 TextField 已渲染（LazyVStack 中需等待视图更新）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            isTextFieldFocused = true
        }
    }

    /// 提交编辑（保存文本并退出编辑模式）
    private func commitEdit() {
        guard editText != failedSplitDraft else { return }
        if editText != segment.text {
            onTextChange(editText)
        }
        isEditing = false
        isTextFieldFocused = false
    }

    /// 将文本按搜索匹配拆分为高亮/非高亮片段
    private var highlightedAttributedText: AttributedString {
        var result = AttributedString(editText)
        let lower = editText.lowercased()
        let query = searchQuery.lowercased()
        guard !query.isEmpty else { return result }
        var searchStart = lower.startIndex
        while let range = lower[searchStart...].range(of: query) {
            guard let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { break }
            result[start..<end].backgroundColor = NSColor.yellow.withAlphaComponent(0.45)
            result[start..<end].font = .body.bold()
            searchStart = range.upperBound
        }
        return result
    }

    /// 带搜索高亮的只读文本视图
    private var highlightedTextView: some View {
        Text(highlightedAttributedText)
            .font(.body)
            .lineSpacing(6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Array {
    subscript(safe idx: Int) -> Element? { indices.contains(idx) ? self[idx] : nil }
}

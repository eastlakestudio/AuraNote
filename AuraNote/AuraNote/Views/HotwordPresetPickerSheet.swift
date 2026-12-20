import SwiftUI

/// 热词词库多选弹窗
struct HotwordPresetPickerSheet: View {
    @Binding var selectedIds: Set<String>
    var onDismiss: () -> Void
    @Environment(\.dismiss) private var dismiss

    /// 所有可选类别（行业词库 + 全局自定义热词）
    private var allCategories: [HotwordCategory] {
        var list = HotwordPresetsManager.shared.categories
        let customStr = SettingsManager.shared.hotwords.trimmingCharacters(in: .whitespaces)
        let words = customStr.split(whereSeparator: \.isWhitespace).map(String.init)
        let customCat = HotwordCategory(
            id: "__custom__",
            name: loc("global_custom_hotwords"),
            words: words
        )
        list.insert(customCat, at: 0)
        return list
    }

    var body: some View {
        let inEnglish = usesEnglishInterface(SettingsManager.shared.langSetting)
        let count = selectedIds.count
        VStack(spacing: 0) {
            // 标题栏
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc("vocabulary_picker_title"))
                        .font(.headline)
                        .fontWeight(.semibold)
                    Text(count == 0 ? loc("vocabulary_no_selection") :
                         String(format: loc(count == 1 ? "vocabulary_selected_one" : "vocabulary_selected_many"), count))
                        .font(.caption)
                        .foregroundStyle(selectedIds.isEmpty ? Color.secondary : Color.purple)
                }
                Spacer()
                Button {
                    onDismiss()
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc("done"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            // 快捷操作行
            HStack(spacing: 12) {
                Button(loc("select_all")) {
                    selectedIds = Set(allCategories.map { $0.id })
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(loc("vocabulary_clear")) {
                    selectedIds = []
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.secondary)

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            // 词库列表
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(allCategories, id: \.id) { category in
                        let isSelected = selectedIds.contains(category.id)
                        Button {
                            if isSelected {
                                selectedIds.remove(category.id)
                            } else {
                                selectedIds.insert(category.id)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.body)
                                    .foregroundStyle(isSelected ? Color.purple : Color.secondary.opacity(0.5))
                                    .frame(width: 20)

                                Text(category.displayName(inEnglish: inEnglish))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 8)

                                let wordCount = category.words.count
                                Text(String(format: loc(wordCount == 1 ? "vocabulary_term_one" : "vocabulary_term_many"), wordCount))
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .layoutPriority(1)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(isSelected
                                        ? Color.purple.opacity(0.06)
                                        : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if category.id != allCategories.last?.id {
                            Divider().padding(.leading, 52)
                        }
                    }
                }
            }

            Divider()

            // 底部确认按钮
            Button {
                onDismiss()
                dismiss()
            } label: {
                Text(count == 0 ? loc("vocabulary_use_none") :
                     String(format: loc(count == 1 ? "vocabulary_use_one" : "vocabulary_use_many"), count))
                    .font(.body)
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(selectedIds.isEmpty ? Color.primary.opacity(0.08) : Color.purple)
                    .foregroundStyle(selectedIds.isEmpty ? Color.primary : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 360, height: 500)
        .background(.regularMaterial)
    }
}

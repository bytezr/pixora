import SwiftUI
import PhotoLibrary

/// Manual assignments are scoped to the selection. The filter list below still
/// covers the full query and combines both sources.
struct KeywordEditor: View {
    let model: LibraryModel
    @State private var draft = ""
    @State private var keywords: [TagCount] = []
    @FocusState private var focused: Bool

    var body: some View {
        let ids = model.selectedPhotoIDs
        VStack(alignment:.leading,spacing:8) {
            if ids.isEmpty {
                Text("选择照片后可添加关键词。").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing:8) {
                    TextField("为所选 \(ids.count) 张添加",text:$draft)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("手动关键词")
                        .focused($focused)
                        .onChange(of:model.keywordFocusRequest,initial:true) {
                            if model.keywordFocusRequest != 0 { focused = true; model.keywordFocusRequest = 0 }
                        }
                        .onSubmit { change(draft,ids:ids,present:true) }
                    Button { change(draft,ids:ids,present:true) } label: { Image(systemName:"plus.circle") }
                        .accessibilityLabel("添加关键词").help("添加到所选 \(ids.count) 张照片")
                        .disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
                ForEach(keywords) { keyword in
                    HStack(spacing:8) {
                        Text(keyword.name).lineLimit(1).truncationMode(.middle).help(keyword.name)
                        Spacer(minLength:0)
                        Text("\(keyword.count)/\(ids.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Button { change(keyword.name,ids:ids,present:false) } label: { Image(systemName:"minus.circle") }
                            .accessibilityLabel("从所选照片移除关键词 \(keyword.name)")
                            .help("从所选照片移除手动关键词，保留同名自动分类")
                    }
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(!model.canMaintainLibrary)
        .task(id:ids) {
            keywords = []
            await load(ids)
        }
    }
    private func load(_ ids: Set<String>) async {
        do {
            let result = try await model.repository.manualKeywordCounts(ids:ids)
            if !Task.isCancelled, ids == model.selectedPhotoIDs { keywords = result }
        } catch is CancellationError {} catch { model.error = error.localizedDescription }
    }
    private func change(_ name: String,ids: Set<String>,present: Bool) {
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        Task {
            guard await model.changeKeyword(name,ids:ids,present:present) else { return }
            if present, draft == name { draft = "" }
            await load(ids)
        }
    }
}

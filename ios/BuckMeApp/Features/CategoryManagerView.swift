import Foundation
import SwiftData
import SwiftUI

@MainActor
struct CategoryManagerView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BuckMeCategory.sortOrder) private var categories: [BuckMeCategory]
    @State private var kind = "expense"
    @State private var sorting = false
    @State private var editor: Editor?
    @State private var name = ""
    @State private var nameError: String?
    @State private var saveFailed = false

    private struct Editor: Identifiable {
        let id = UUID()
        let category: BuckMeCategory?
    }

    private var active: [BuckMeCategory] {
        categories.filter { $0.kindRaw == kind && !$0.isArchived }
    }

    var body: some View {
        List {
            Picker("分类用途", selection: $kind) {
                Text("支出").tag("expense")
                Text("收入").tag("income")
                Text("金库").tag("vault")
            }
            .pickerStyle(.segmented)
            Section("使用中") {
                ForEach(active, id: \.id) { category in
                    row(category)
                        .swipeActions {
                            Button("归档") { toggleArchive(category) }.tint(.orange)
                        }
                }
                .onMove(perform: move)
                if active.isEmpty { Text("还没有使用中的分类").foregroundStyle(.secondary) }
            }
            let archived = categories.filter { $0.kindRaw == kind && $0.isArchived }
            if !archived.isEmpty {
                Section("已归档") {
                    ForEach(archived, id: \.id) { category in
                        row(category)
                            .swipeActions {
                                Button("恢复") { toggleArchive(category) }.tint(BuckMeTheme.purple)
                            }
                    }
                }
            }
        }
        .environment(\.editMode, .constant(sorting ? .active : .inactive))
        .navigationTitle("管理分类").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(sorting ? "完成" : "排序") { sorting.toggle() }
                Button { open(nil) } label: { Image(systemName: "plus") }.accessibilityLabel("添加分类")
            }
        }
        .sheet(item: $editor) { draft in
            NavigationStack {
                Form {
                    TextField("分类名称", text: $name)
                    if let nameError { Text(nameError).font(.footnote).foregroundStyle(BuckMeTheme.danger) }
                    if let category = draft.category {
                        Button(category.isArchived ? "恢复使用" : "归档这个分类") {
                            if toggleArchive(category) { editor = nil }
                        }
                    }
                }
                .navigationTitle(draft.category == nil ? "添加分类" : "编辑分类")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { editor = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { saveName(draft.category) }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("分类没存上，再试一次", isPresented: $saveFailed) { Button("知道了") {} }
    }

    private func row(_ category: BuckMeCategory) -> some View {
        Button { open(category) } label: {
            HStack {
                Label(category.name, systemImage: category.icon)
                Spacer()
                Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func open(_ category: BuckMeCategory?) {
        name = category?.name ?? ""
        nameError = nil
        editor = Editor(category: category)
    }

    private func saveName(_ category: BuckMeCategory?) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !categories.contains(where: { $0.kindRaw == kind && $0.name == trimmed && $0.id != category?.id }) else {
            nameError = "这个名字已经有了"
            return
        }
        if let category {
            category.name = trimmed
            category.updatedAt = .now
        } else {
            let icon = kind == "income" ? "banknote.fill" : kind == "vault" ? "lock.fill" : "tag.fill"
            context.insert(BuckMeCategory(name: trimmed, icon: icon, kindRaw: kind, sortOrder: nextOrder))
        }
        if persist() { editor = nil }
    }

    private var nextOrder: Int {
        (categories.filter { $0.kindRaw == kind }.map(\.sortOrder).max() ?? -1) + 1
    }

    @discardableResult
    private func toggleArchive(_ category: BuckMeCategory) -> Bool {
        if category.isArchived { category.sortOrder = nextOrder }
        category.isArchived.toggle()
        category.updatedAt = .now
        return persist()
    }

    private func move(_ offsets: IndexSet, to destination: Int) {
        var reordered = active
        reordered.move(fromOffsets: offsets, toOffset: destination)
        let now = Date()
        for (index, category) in reordered.enumerated() where category.sortOrder != index {
            category.sortOrder = index
            category.updatedAt = now
        }
        _ = persist()
    }

    private func persist() -> Bool {
        do { try LedgerBook.save(context); return true }
        catch {
            if editor == nil { saveFailed = true }
            else { nameError = "分类没存上，再试一次" }
            return false
        }
    }
}

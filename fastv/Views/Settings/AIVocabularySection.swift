//
//  AIVocabularySection.swift
//  fastv
//
//  设置 → AI 文本处理 → 「易错词」维护区块：
//  支持快速添加常用词、自动生成/手工编辑读音（拼音）、填写近音/常见误听词、批量导入、搜索过滤与行内编辑删除。
//

import SwiftUI

struct AIVocabularySection: View {
    @ObservedObject private var manager = AIVocabularyManager.shared

    @State private var newWord = ""
    @State private var newPhonetic = ""
    @State private var phoneticEditedManually = false
    @State private var newSimilarSounds = ""
    @State private var searchText = ""
    @State private var editingEntry: AIVocabularyWord?
    @State private var showImportSheet = false
    @State private var confirmClear = false

    private var filteredWords: [AIVocabularyWord] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return manager.words }
        return manager.words.filter { entry in
            entry.word.localizedCaseInsensitiveContains(keyword)
                || entry.effectivePhonetic.localizedCaseInsensitiveContains(keyword)
                || entry.similarSounds.contains(where: { $0.localizedCaseInsensitiveContains(keyword) })
                || entry.note.localizedCaseInsensitiveContains(keyword)
        }
    }

    private var enabledCount: Int {
        manager.words.filter(\.isEnabled).count
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("experience.ai.vocabulary.enable", isOn: $manager.isEnabled)
                Text("experience.ai.vocabulary.hint")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            quickAddBar

            if !manager.words.isEmpty {
                listHeaderBar

                if filteredWords.isEmpty {
                    Text("experience.ai.vocabulary.searchEmpty")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(filteredWords) { entry in
                        AIVocabularyRowView(
                            entry: entry,
                            isLibraryEnabled: manager.isEnabled,
                            onToggle: { manager.toggleEnabled(id: entry.id) },
                            onEdit: { editingEntry = entry },
                            onDelete: { manager.remove(id: entry.id) }
                        )
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("experience.ai.vocabulary.empty")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("experience.ai.vocabulary.emptyExample")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("experience.ai.vocabulary.title")
        }
        .sheet(item: $editingEntry) { entry in
            AIVocabularyEditSheet(entry: entry) { updated in
                manager.update(updated)
            }
        }
        .sheet(isPresented: $showImportSheet) {
            AIVocabularyImportSheet { rawText in
                manager.importLines(rawText)
            }
        }
        .confirmationDialog("experience.ai.vocabulary.clearConfirm", isPresented: $confirmClear) {
            Button("experience.ai.vocabulary.clear", role: .destructive) {
                manager.removeAll()
                searchText = ""
            }
        }
    }

    // MARK: - 快速添加区

    private var quickAddBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("experience.ai.vocabulary.wordPlaceholder", text: $newWord)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: newWord) { _, updated in
                        if !phoneticEditedManually {
                            newPhonetic = PhoneticHelper.autoPhonetic(for: updated)
                        }
                    }
                    .onSubmit { addQuickEntry() }

                TextField("experience.ai.vocabulary.phoneticPlaceholder", text: $newPhonetic)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                    .onChange(of: newPhonetic) { _, updated in
                        let auto = PhoneticHelper.autoPhonetic(for: newWord)
                        if updated.trimmingCharacters(in: .whitespacesAndNewlines) != auto {
                            phoneticEditedManually = !updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        } else {
                            phoneticEditedManually = false
                        }
                    }
                    .onSubmit { addQuickEntry() }

                Button("experience.ai.vocabulary.add") {
                    addQuickEntry()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack(spacing: 8) {
                TextField("experience.ai.vocabulary.similarPlaceholder", text: $newSimilarSounds)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addQuickEntry() }

                Button {
                    showImportSheet = true
                } label: {
                    Label("experience.ai.vocabulary.batchImport", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private var listHeaderBar: some View {
        HStack(spacing: 10) {
            Text(
                String(
                    format: NSLocalizedString("experience.ai.vocabulary.stats", comment: ""),
                    manager.words.count,
                    enabledCount
                )
            )
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            if manager.words.count > 5 {
                TextField("experience.ai.vocabulary.searchPlaceholder", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 180)
            }

            Button("experience.ai.vocabulary.clear", role: .destructive) {
                confirmClear = true
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .foregroundStyle(.red)
        }
        .padding(.vertical, 2)
    }

    private func addQuickEntry() {
        let trimmed = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let similar = AIVocabularyWord.parseSimilarSounds(newSimilarSounds, excluding: trimmed)
        manager.add(
            word: trimmed,
            phonetic: newPhonetic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : newPhonetic,
            similarSounds: similar
        )
        newWord = ""
        newPhonetic = ""
        newSimilarSounds = ""
        phoneticEditedManually = false
    }
}

// MARK: - 词条行视图

private struct AIVocabularyRowView: View {
    let entry: AIVocabularyWord
    let isLibraryEnabled: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { entry.isEnabled },
                    set: { _ in onToggle() }
                )
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!isLibraryEnabled)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(entry.word)
                        .font(.body.weight(.medium))
                        .foregroundStyle(entry.isEnabled && isLibraryEnabled ? .primary : .secondary)
                        .textSelection(.enabled)

                    let phonetic = entry.effectivePhonetic
                    if !phonetic.isEmpty {
                        Text(phonetic)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.1), in: Capsule())
                    }

                    if !entry.note.isEmpty {
                        Text(entry.note)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                if !entry.similarSounds.isEmpty {
                    HStack(spacing: 4) {
                        Text("experience.ai.vocabulary.similarLabel")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(entry.similarSounds.joined(separator: "、"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            Spacer(minLength: 8)

            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(Text("ai.common.edit"))

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(Text("delete"))
        }
        .padding(.vertical, 3)
    }
}

// MARK: - 编辑弹窗

private struct AIVocabularyEditSheet: View {
    let entry: AIVocabularyWord
    let onSave: (AIVocabularyWord) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var word: String
    @State private var phonetic: String
    @State private var similarSoundsText: String
    @State private var note: String

    init(entry: AIVocabularyWord, onSave: @escaping (AIVocabularyWord) -> Void) {
        self.entry = entry
        self.onSave = onSave
        _word = State(initialValue: entry.word)
        _phonetic = State(initialValue: entry.effectivePhonetic)
        _similarSoundsText = State(initialValue: entry.similarSounds.joined(separator: "、"))
        _note = State(initialValue: entry.note)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("experience.ai.vocabulary.editTitle")
                .font(.headline)

            Form {
                TextField("experience.ai.vocabulary.wordLabel", text: $word)
                HStack(spacing: 8) {
                    TextField("experience.ai.vocabulary.phoneticLabel", text: $phonetic)
                    Button("experience.ai.vocabulary.autoPhonetic") {
                        phonetic = PhoneticHelper.autoPhonetic(for: word)
                    }
                    .controlSize(.small)
                }
                TextField("experience.ai.vocabulary.similarPlaceholder", text: $similarSoundsText)
                TextField("experience.ai.vocabulary.notePlaceholder", text: $note)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("cancel", role: .cancel) { dismiss() }
                Button("save") {
                    var updated = entry
                    updated.word = word
                    updated.phonetic = phonetic
                    updated.similarSounds = AIVocabularyWord.parseSimilarSounds(similarSoundsText, excluding: word)
                    updated.note = note
                    onSave(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - 批量导入弹窗

private struct AIVocabularyImportSheet: View {
    let onImport: (String) -> Int

    @Environment(\.dismiss) private var dismiss
    @State private var rawText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("experience.ai.vocabulary.importTitle")
                .font(.headline)

            Text("experience.ai.vocabulary.importHint")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $rawText)
                .font(.system(.callout, design: .monospaced))
                .frame(height: 180)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        .allowsHitTesting(false)
                }

            HStack {
                Spacer()
                Button("cancel", role: .cancel) { dismiss() }
                Button("experience.ai.vocabulary.importConfirm") {
                    _ = onImport(rawText)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

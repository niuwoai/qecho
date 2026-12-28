//
//  CommonMistakeManagementView.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import SwiftUI

// MARK: - 常错词管理视图

struct CommonMistakeManagementView: View {
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @ObservedObject private var mistakeManager = CommonMistakeManager.shared
    @State private var searchText = ""
    @State private var showAddDialog = false
    @State private var showEditDialog = false
    @State private var showTerminologyExtraction = false
    @State private var editingMistake: CommonMistake?
    @State private var newWrong = ""
    @State private var newCorrect = ""
    @State private var isAnalyzing = false
    @State private var analysisProgress = ""
    @State private var sortOption: SortOption = .frequency
    @State private var filterType: FilterType = .all
    @State private var selectedCategory: CorrectionCategory? = nil
    @State private var topMode: TopMode = .mistakes

    enum SortOption: String, CaseIterable {
        case frequency = "出现次数"
        case confidence = "置信度"
        case alphabetical = "字母顺序"
    }

    enum FilterType: String, CaseIterable {
        case all = "全部"
        case builtIn = "内置规则"
        case custom = "自定义"
    }

    /// 顶部分栏：「错字纠正」（默认，沿用历史行为）/「术语包」（仅显示并新增 .terminology 条目）。
    enum TopMode: String, CaseIterable {
        case mistakes
        case terminology
    }
    
    @State private var filteredMistakesCache: [CommonMistake] = []
    @State private var lastCacheUpdate: Date?
    
    var filteredMistakes: [CommonMistake] {
        // 如果缓存有效且搜索文本和排序选项没变，使用缓存
        let now = Date()
        if let lastUpdate = lastCacheUpdate,
           now.timeIntervalSince(lastUpdate) < 0.5, // 0.5秒内的缓存有效
           !filteredMistakesCache.isEmpty {
            return filteredMistakesCache
        }
        
        var mistakes = mistakeManager.mistakes

        // 顶部分栏（术语 vs 错字）
        switch topMode {
        case .mistakes:
            mistakes = mistakes.filter { !$0.category.isTerminology }
        case .terminology:
            mistakes = mistakes.filter { $0.category.isTerminology }
        }

        // 类型过滤
        switch filterType {
        case .all:
            break
        case .builtIn:
            mistakes = mistakes.filter { $0.isBuiltIn }
        case .custom:
            mistakes = mistakes.filter { !$0.isBuiltIn }
        }

        // 类别过滤
        if let category = selectedCategory {
            mistakes = mistakes.filter { $0.category == category }
        }
        
        // 搜索过滤
        if !searchText.isEmpty {
            mistakes = mistakes.filter { mistake in
                mistake.wrong.localizedCaseInsensitiveContains(searchText) ||
                mistake.correct.localizedCaseInsensitiveContains(searchText)
            }
        }
        
        // 排序
        switch sortOption {
        case .frequency:
            mistakes.sort { $0.frequency > $1.frequency }
        case .confidence:
            mistakes.sort { $0.confidence > $1.confidence }
        case .alphabetical:
            mistakes.sort { $0.wrong < $1.wrong }
        }
        
        // 更新缓存
        filteredMistakesCache = mistakes
        lastCacheUpdate = now
        
        return mistakes
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 顶部分栏：术语包 / 错字纠正
            Picker("", selection: $topMode) {
                Text(NSLocalizedString("terminology.tab.mistakes", comment: ""))
                    .tag(TopMode.mistakes)
                Text(NSLocalizedString("terminology.tab.terminology", comment: ""))
                    .tag(TopMode.terminology)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: topMode) { _, _ in
                // 切换分栏时清除子级筛选，避免上一档残留
                selectedCategory = nil
                filteredMistakesCache = []
                lastCacheUpdate = nil
            }

            if topMode == .terminology {
                HStack(spacing: 6) {
                    Image(systemName: "text.book.closed")
                        .foregroundStyle(.blue)
                    Text(NSLocalizedString("terminology.tab.terminology.description", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if mistakeManager.isStorageReadOnly {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("词库文件无法读取，当前为只读状态；本次修改不会保存，重启后也不会覆盖原数据。请先备份或修复词库文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // 统计信息和开关
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("内置规则")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text("\(mistakeManager.enabledBuiltInRulesCount())")
                            .font(.title3)
                            .fontWeight(.semibold)
                        Text("/ \(mistakeManager.builtInRulesCount())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("自定义规则")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(mistakeManager.customRulesCount()) 个")
                        .font(.title3)
                        .fontWeight(.semibold)
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("已修正次数")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(mistakeManager.totalCorrections()) 次")
                        .font(.title3)
                        .fontWeight(.semibold)
                }
                
                Spacer()
                
                Toggle("启用自动纠错", isOn: $mistakeManager.enableAutoCorrection)
                    .toggleStyle(.switch)
                    .fixedSize()
            }
            
            Divider()
            
            // 操作按钮
            HStack(spacing: 12) {
                Button(action: {
                    newWrong = ""
                    newCorrect = ""
                    showAddDialog = true
                }) {
                    HStack {
                        Image(systemName: "plus.circle")
                        Text("手动添加")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .fixedSize()

                if workflow.developerMode && topMode == .terminology {
                    Button {
                        showTerminologyExtraction = true
                    } label: {
                        Label("从历史提炼", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
                }
                
                if !mistakeManager.mistakes.isEmpty {
                    Button(action: {
                        mistakeManager.remove(mistakeManager.mistakes)
                    }) {
                        HStack {
                            Image(systemName: "trash")
                            Text("清空全部")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .foregroundStyle(.red)
                    .fixedSize()
                }
            }
            
            // 搜索、筛选和排序
            if !mistakeManager.mistakes.isEmpty {
                VStack(spacing: 8) {
                    HStack {
                        TextField("搜索错误词或正确词", text: $searchText)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.regular)
                        
                        Picker("类型", selection: $filterType) {
                            ForEach(FilterType.allCases, id: \.self) { type in
                                Text(type.rawValue).tag(type)
                            }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.regular)
                        .fixedSize()
                        
                        Picker("排序", selection: $sortOption) {
                            ForEach(SortOption.allCases, id: \.self) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.regular)
                        .fixedSize()
                    }
                    
                    // 类别筛选（仅在显示内置规则时）
                    if filterType == .builtIn || filterType == .all {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Button(action: { selectedCategory = nil }) {
                                    Text("全部类别")
                                        .font(.caption)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .background(selectedCategory == nil ? Color.accentColor.opacity(0.2) : Color.clear)
                                .cornerRadius(6)
                                
                                ForEach(CorrectionCategory.allCases, id: \.self) { category in
                                    Button(action: { selectedCategory = category }) {
                                        Text(category.displayName)
                                            .font(.caption)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .background(selectedCategory == category ? Color.accentColor.opacity(0.2) : Color.clear)
                                    .cornerRadius(6)
                                }
                            }
                        }
                    }
                }
            }
            
            Divider()
            
            // 常错词列表
            if mistakeManager.mistakes.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "text.badge.checkmark")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary.opacity(0.5))
                    
                    Text("暂无常错词")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    
                    Text("请手动添加常错词，系统会在语音转文字时自动修正")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else if filteredMistakes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary.opacity(0.5))
                    Text("未找到匹配的常错词")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredMistakes) { mistake in
                            CommonMistakeRow(
                                mistake: mistake,
                                onEdit: {
                                    editingMistake = mistake
                                    newWrong = mistake.wrong
                                    newCorrect = mistake.correct
                                    showEditDialog = true
                                },
                                onDelete: {
                                    mistakeManager.remove(mistake)
                                },
                                onToggle: {
                                    mistakeManager.toggleBuiltInRule(mistake)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(minHeight: 200, maxHeight: 400)
            }
        }
        .padding(20)
        .frame(minWidth: 700, minHeight: 500)
        .onChange(of: mistakeManager.mistakes.count) { _, _ in
            // 常错词列表改变时清除缓存
            filteredMistakesCache = []
            lastCacheUpdate = nil
        }
        .onChange(of: searchText) { _, _ in
            // 搜索文本改变时清除缓存
            filteredMistakesCache = []
            lastCacheUpdate = nil
        }
        .onChange(of: sortOption) { _, _ in
            // 排序选项改变时清除缓存
            filteredMistakesCache = []
            lastCacheUpdate = nil
        }
        .onChange(of: filterType) { _, _ in
            // 筛选类型改变时清除缓存
            filteredMistakesCache = []
            lastCacheUpdate = nil
        }
        .onChange(of: selectedCategory) { _, _ in
            // 类别改变时清除缓存
            filteredMistakesCache = []
            lastCacheUpdate = nil
        }
        .sheet(isPresented: $showAddDialog) {
            AddMistakeDialog(
                wrong: $newWrong,
                correct: $newCorrect,
                onSave: {
                    if !newWrong.isEmpty && !newCorrect.isEmpty {
                        let category: CorrectionCategory = (topMode == .terminology) ? .terminology : .other
                        mistakeManager.addOrUpdate(
                            wrong: newWrong,
                            correct: newCorrect,
                            category: category
                        )
                        newWrong = ""
                        newCorrect = ""
                    }
                    showAddDialog = false
                },
                onCancel: {
                    showAddDialog = false
                }
            )
        }
        .sheet(isPresented: $showTerminologyExtraction) {
            if workflow.developerMode { TerminologyExtractionSheet() }
        }
        .sheet(isPresented: $showEditDialog) {
            if let mistake = editingMistake {
                EditMistakeDialog(
                    mistake: mistake,
                    wrong: $newWrong,
                    correct: $newCorrect,
                    onSave: {
                        var updated = mistake
                        updated.wrong = newWrong
                        updated.correct = newCorrect
                        mistakeManager.update(updated)
                        showEditDialog = false
                    },
                    onCancel: {
                        showEditDialog = false
                    }
                )
            }
        }
    }
}

// MARK: - 常错词行视图

struct CommonMistakeRow: View {
    let mistake: CommonMistake
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onToggle: () -> Void
    @State private var isHovered = false
    
    var body: some View {
        HStack(spacing: 12) {
            // 内置规则标记和启用开关
            if mistake.isBuiltIn {
                VStack(spacing: 2) {
                    Image(systemName: mistake.isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(mistake.isEnabled ? .green : .secondary)
                        .onTapGesture {
                            onToggle()
                        }
                        .help(mistake.isEnabled ? "点击禁用" : "点击启用")
                    
                    Text(mistake.category.displayName)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 50)
            }
            
            // 错误词 -> 正确词
            HStack(spacing: 8) {
                Text(mistake.wrong)
                    .foregroundStyle(mistake.isEnabled ? .red : .secondary)
                    .strikethrough()
                    .font(.body)
                    .opacity(mistake.isEnabled ? 1.0 : 0.5)
                
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .opacity(mistake.isEnabled ? 1.0 : 0.5)
                
                Text(mistake.correct.isEmpty ? "(删除)" : mistake.correct)
                    .foregroundStyle(mistake.isEnabled ? .green : .secondary)
                    .fontWeight(.medium)
                    .font(.body)
                    .opacity(mistake.isEnabled ? 1.0 : 0.5)
            }
            
            Spacer()
            
            // 出现次数和置信度
            if !mistake.isBuiltIn || mistake.frequency > 0 {
                HStack(spacing: 12) {
                    if mistake.frequency > 0 {
                        Label("\(mistake.frequency)", systemImage: "number")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    
                    if !mistake.isBuiltIn {
                        Label(String(format: "%.0f%%", mistake.confidence * 100), systemImage: "chart.bar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            
            // 操作按钮 - 始终保留空间，hover时显示
            HStack(spacing: 8) {
                if isHovered {
                    // 内置规则不允许编辑和删除
                    if !mistake.isBuiltIn {
                        Button(action: onEdit) {
                            Image(systemName: "pencil")
                                .font(.body)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("编辑")
                        
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                                .font(.body)
                                .foregroundStyle(.red)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("删除")
                    } else {
                        // 内置规则显示切换按钮
                        Button(action: onToggle) {
                            Image(systemName: mistake.isEnabled ? "eye.slash" : "eye")
                                .font(.body)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(mistake.isEnabled ? "禁用" : "启用")
                    }
                } else {
                    // 占位空间，保持布局稳定 - 使用固定宽度避免约束循环
                    Color.clear
                        .frame(width: 60, height: 24)
                }
            }
            .frame(width: 60) // 固定操作按钮区域的宽度
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? Color.secondary.opacity(0.1) : Color.clear)
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - 添加常错词对话框

struct AddMistakeDialog: View {
    @Binding var wrong: String
    @Binding var correct: String
    let onSave: () -> Void
    let onCancel: () -> Void
    
    var body: some View {
        VStack(spacing: 20) {
            Text("手动添加常错词")
                .font(.headline)
            
            VStack(alignment: .leading, spacing: 8) {
                Text("错误词（语音识别结果）")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                TextField("例如：你好", text: $wrong)
                    .textFieldStyle(.roundedBorder)
            }
            
            VStack(alignment: .leading, spacing: 8) {
                Text("正确词（用户修正后）")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                TextField("例如：您好", text: $correct)
                    .textFieldStyle(.roundedBorder)
            }
            
            HStack(spacing: 12) {
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                
                Spacer()
                
                Button("添加", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(wrong.isEmpty || correct.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

// MARK: - 编辑常错词对话框

struct EditMistakeDialog: View {
    let mistake: CommonMistake
    @Binding var wrong: String
    @Binding var correct: String
    let onSave: () -> Void
    let onCancel: () -> Void
    
    var body: some View {
        VStack(spacing: 20) {
            Text("编辑常错词")
                .font(.headline)
            
            VStack(alignment: .leading, spacing: 8) {
                Text("错误词（语音识别结果）")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                TextField("例如：你好", text: $wrong)
                    .textFieldStyle(.roundedBorder)
            }
            
            VStack(alignment: .leading, spacing: 8) {
                Text("正确词（用户修正后）")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                TextField("例如：您好", text: $correct)
                    .textFieldStyle(.roundedBorder)
            }
            
            HStack(spacing: 8) {
                Text("出现次数：\(mistake.frequency)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                Text("置信度：\(String(format: "%.0f%%", mistake.confidence * 100))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            HStack(spacing: 12) {
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                
                Spacer()
                
                Button("保存", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(wrong.isEmpty || correct.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

// MARK: - 从历史提炼术语

struct TerminologyExtractionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var history = AIProcessingHistoryManager.shared
    @ObservedObject private var mistakeManager = CommonMistakeManager.shared
    @State private var candidates: [CommonMistake] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var selectedSources: Set<ExternalTerminologySource> = Set(ExternalTerminologySource.allCases)
    @State private var externalTerms: [ExternalTerminologyToken] = []
    @State private var isScanning = false
    @State private var isNormalizing = false
    @State private var statusMessage = ""

    private var selectedCount: Int {
        selectedIDs.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("从 AI 校正历史提炼术语")
                        .font(.title3.weight(.semibold))
                    Text("从本机 AI 校正记录、Claude Code、Codex 和 ChatGPT 可读记录提取候选；先审核，再加入术语包。扫描本身不联网，也不会自动修改词库。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("重新扫描") {
                    scan()
                }
                .disabled(isScanning)
            }

            HStack(spacing: 12) {
                Text("外部来源")
                    .font(.subheadline.weight(.medium))
                ForEach(ExternalTerminologySource.allCases) { source in
                    Toggle(source.title, isOn: Binding(
                        get: { selectedSources.contains(source) },
                        set: { enabled in
                            if enabled { selectedSources.insert(source) }
                            else { selectedSources.remove(source) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }
                Spacer()
                Button("AI 归一化候选") {
                    normalizeWithAI()
                }
                .buttonStyle(.bordered)
                .disabled(externalTerms.isEmpty || isScanning || isNormalizing)
            }

            if !externalTerms.isEmpty {
                Text("外部来源发现 \(externalTerms.count) 个高频技术词。AI 归一化会把候选词和语音片段发送给当前 AI 服务，只返回待审核规则，不会自动启用。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(selectedCount == candidates.count ? "取消全选" : "全选") {
                    if selectedCount == candidates.count {
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs = Set(candidates.map(\.id))
                    }
                }
                .disabled(candidates.isEmpty || isScanning)

                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if isScanning || isNormalizing {
                ProgressView("正在分析本机校正历史…")
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else if candidates.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text("暂时没有新的术语候选")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text(externalTerms.isEmpty
                         ? "先使用一次 AI 校正，或选择外部来源并重新扫描。只有原文和校正结果不同、且包含英文或数字的片段才会进入候选。"
                         : "已经找到了外部高频技术词。点击“AI 归一化候选”，让当前 AI 根据语音历史推断可能的误识别写法，再逐条审核。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach($candidates) { $candidate in
                            TerminologyCandidateRow(
                                candidate: $candidate,
                                isSelected: selectedIDs.contains(candidate.id),
                                onToggle: { toggle(candidate.id) }
                            )
                        }
                    }
                }
                .frame(minHeight: 220, maxHeight: 420)
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                Button("添加选中词条（\(selectedCount)）") {
                    addSelectedCandidates()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0 || isScanning)
            }
        }
        .padding(20)
        .frame(width: 760, height: 620)
        .onAppear {
            scan()
        }
    }

    private func scan() {
        isScanning = true
        let result = history.queryRecords(
            status: .succeeded,
            onlyModified: true,
            limit: 200
        )
        candidates = TerminologyCandidateAnalyzer.analyze(
            records: result.records,
            existingRules: mistakeManager.mistakes
        )
        selectedIDs = Set(candidates.map(\.id))
        let sources = selectedSources
        let candidateCount = candidates.count
        let sourceText = sources.map(\.title).sorted().joined(separator: "、")
        Task { @MainActor in
            let scannedTerms = await Task.detached(priority: .userInitiated) {
                ExternalTerminologyScanner.scan(sources: sources)
            }.value
            externalTerms = scannedTerms
            statusMessage = "分析了 \(result.totalMatching) 条成功校正记录；外部来源（\(sourceText)）发现 \(scannedTerms.count) 个高频词；当前有 \(candidateCount) 个规则候选"
            isScanning = false
        }
    }

    private func normalizeWithAI() {
        guard !externalTerms.isEmpty else { return }
        isNormalizing = true
        let voiceRecords = VoiceInputHistoryManager.shared.queryRecords(limit: 200).records
        Task { @MainActor in
            defer { isNormalizing = false }
            do {
                let normalized = try await TerminologyCandidateAnalyzer.normalizeWithAI(
                    externalTerms: externalTerms,
                    voiceRecords: voiceRecords,
                    existingRules: mistakeManager.mistakes
                )
                let existingKeys = Set(candidates.map { "\($0.wrong.lowercased())\u{0}\($0.correct.lowercased())" })
                let additions = normalized.filter {
                    !existingKeys.contains("\($0.wrong.lowercased())\u{0}\($0.correct.lowercased())")
                }
                candidates.append(contentsOf: additions)
                selectedIDs.formUnion(additions.map(\.id))
                statusMessage = "AI 返回 \(normalized.count) 个候选，已加入审核列表；请检查后再添加词条"
            } catch {
                statusMessage = "AI 归一化失败：\(error.localizedDescription)"
            }
        }
    }

    private func toggle(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func addSelectedCandidates() {
        for candidate in candidates where selectedIDs.contains(candidate.id) {
            let wrong = candidate.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
            let correct = candidate.correct.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty, !correct.isEmpty, wrong != correct else { continue }
            mistakeManager.addOrUpdate(
                wrong: wrong,
                correct: correct,
                frequency: candidate.frequency,
                confidence: candidate.confidence,
                category: .terminology
            )
        }
        dismiss()
    }
}

private struct TerminologyCandidateRow: View {
    @Binding var candidate: CommonMistake
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { isSelected }, set: { _ in onToggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()

            TextField("误识别片段", text: $candidate.wrong)
                .textFieldStyle(.roundedBorder)
                .frame(width: 190)
            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("正确术语", text: $candidate.correct)
                .textFieldStyle(.roundedBorder)
                .frame(width: 190)

            Spacer()

            Text("出现 \(candidate.frequency) 次")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }
}


import MarkdownUI
import SwiftUI

/// Unified permission content view that renders in either compact (speech bubble)
/// or expanded (fullscreen panel) mode. Handles all 3 permission types:
/// ExitPlanMode (plan), AskUserQuestion, and standard permissions.
///
/// State is shared via `ControlInteractionReading.interactionState(for:)` so
/// selections and feedback survive expand/collapse transitions.
struct RequestContentView: View {
    let state: InteractionDisplayState
    let content: InteractionDisplayContent
    let mode: RequestDisplayMode
    let onDecision: (PermissionDecision) -> Void
    let onAnswers: (([String: String]) -> Void)?
    let onFeedback: ((String) -> Void)?
    let onAllowWithPermissions: (([PermissionSuggestion]) -> Void)?
    let onLater: () -> Void
    let onDismiss: () -> Void
    let onToggleMode: () -> Void
    let onFocus: () -> Void
    let onRequestTextInputFocus: () -> Void
    let interactionState: RequestInteractionState
    let projectName: String?
    var showShortcuts: Bool = false

    @Environment(GlobalHotkeyManager.self) private var hotkeyManager

    @FocusState private var feedbackFocused: Bool
    @FocusState private var otherFieldFocused: String?

    private var formState: RequestInteractionState {
        interactionState
    }

    private var isPlan: Bool { state.requestStyle == .planApproval }
    private var isQuestion: Bool { state.requestStyle == .question }
    private var questions: [ParsedQuestion] { content.questions }
    private var supportsOverlayResponses: Bool {
        state.supportsOverlayResponses
    }
    private var isOpenTerminalFallback: Bool {
        state.isOpenTerminalFallback
    }

    private var isExpanded: Bool { mode == .expanded }

    // Sizing
    private var headerFont: CGFloat { isExpanded ? 15 : 13 }
    private var bodyFont: CGFloat { isExpanded ? 14 : 11 }
    private var codeFont: CGFloat { isExpanded ? 13 : 10 }
    private var iconFont: CGFloat { isExpanded ? 14 : 11 }
    private var optionFont: CGFloat { isExpanded ? 13 : 11 }
    private var outerPadding: CGFloat { isExpanded ? 24 : 8 }
    private var innerSpacing: CGFloat { isExpanded ? 12 : 5 }
    private var contentMaxHeight: CGFloat? { isExpanded ? nil : (isPlan ? 160 : 300) }
    /// 1.5 line height for body copy (lineSpacing is the extra space above 1.0).
    private var bodyLineSpacing: CGFloat { bodyFont * 0.5 }

    var body: some View {
        Group {
            if isExpanded {
                expandedLayout
            } else {
                compactLayout
            }
        }
        .onChange(of: hotkeyManager.selectedButtonIndex) { _, newIdx in
            guard showShortcuts || isExpanded, let idx = newIdx else { return }
            handleShortcutSelection(idx)
        }
        .onChange(of: hotkeyManager.confirmTrigger) { _, _ in
            guard showShortcuts || isExpanded else { return }
            ControlResponseOrigin.byShortcut { handleShortcutConfirm() }
        }
    }

    // MARK: - Layouts

    // Header, content, actions, and the permanent shortcut hint line -
    // the line teaches that holding Cmd reveals the per-button badges.
    private var compactLayout: some View {
        VStack(alignment: .leading, spacing: innerSpacing) {
            headerSection
            contentSection
            if shouldShowStepper { questionStepper }
            actionsSection
            ShortcutHintBar(hotkeyManager: hotkeyManager, isOpenTerminalFallback: isOpenTerminalFallback)
        }
    }

    private var expandedLayout: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, outerPadding)
                .padding(.vertical, 16)

            Rectangle()
                .fill(OverlayStyle.cardBorder)
                .frame(height: 1)

            ScrollView(.vertical, showsIndicators: true) {
                contentSection
                    .padding(outerPadding)
            }

            Rectangle()
                .fill(OverlayStyle.cardBorder)
                .frame(height: 1)

            if shouldShowStepper {
                questionStepper
                    .padding(.horizontal, outerPadding)
                    .padding(.top, 12)
            }

            actionsSection
                .padding(.horizontal, outerPadding)
                .padding(.vertical, 16)
        }
        .background(OverlayStyle.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Constants.cornerRadius)
                .strokeBorder(OverlayStyle.cardBorder, lineWidth: 1)
        )
        .compositingGroup()
    }

    // MARK: - Header

    private var headerSection: some View {
        let shortcutsVisible = showShortcuts || (isExpanded && hotkeyManager.isCmdHeld)
        return HStack {
            // Title
            HStack(spacing: isExpanded ? 8 : 4) {
                Image(systemName: titleIcon)
                    .font(MaskoType.label)
                    .foregroundStyle(OverlayStyle.orange)
                if !shortcutsVisible {
                    Text(titleText)
                        .font(MaskoType.label)
                        .tracking(Constants.headingTracking(for: 14))
                        .foregroundStyle(OverlayStyle.textPrimary)
                }
            }

            // Account chip: which Claude account is asking. Shown in BOTH
            // compact and expanded modes, but only when 2+ accounts exist.
            if !shortcutsVisible, let badge = content.accountBadge {
                HStack(spacing: 4) {
                    Circle()
                        .fill(ClaudeAccountRegistry.color(named: badge.colorName))
                        .frame(width: 6, height: 6)
                    Text(badge.label)
                        .font(MaskoType.metadata)
                        .foregroundStyle(OverlayStyle.textMuted)
                        .lineLimit(1)
                }
                .padding(.horizontal, isExpanded ? 8 : 6)
                .padding(.vertical, 2)
                .background(OverlayStyle.inputBg)
                .clipShape(Capsule())
            }

            if isExpanded, !shortcutsVisible, let project = projectName {
                Text(project)
                    .font(MaskoType.caption)
                    .foregroundStyle(OverlayStyle.textMuted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(OverlayStyle.inputBg)
                    .clipShape(Capsule())
            }

            Spacer()

            if state.hasTerminalFocusTarget {
                headerButton(icon: "terminal.fill", badge: hotkeyManager.focusToggleLabel, help: "Open terminal") {
                    focusPermission()
                }
            }

            // Later button
            headerButton(icon: "clock.arrow.circlepath", badge: hotkeyManager.collapseLabel, help: "Handle later") {
                onLater()
            }

            // Expand/collapse button
            headerButton(
                icon: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                badge: hotkeyManager.expandLabel,
                help: isExpanded ? "Close expanded view" : "Expand"
            ) {
                onToggleMode()
            }

            headerButton(
                icon: "xmark.circle.fill",
                badge: isOpenTerminalFallback ? hotkeyManager.dismissLabel : "",
                help: "Dismiss from overlay"
            ) {
                onDismiss()
            }
        }
    }

    @ViewBuilder
    private func headerButton(icon: String, badge: String, help: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 3) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textHint)
            }
            .buttonStyle(.plain)
            .help(help)

            if (showShortcuts || (isExpanded && hotkeyManager.isCmdHeld)) && !badge.isEmpty {
                ActionBadge(label: badge)
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var contentSection: some View {
        if isPlan {
            planContentView
        } else if isQuestion {
            questionContentView
        } else {
            standardContentView
        }
    }

    // MARK: Plan Content

    @ViewBuilder
    private var planContentView: some View {
        if let planContent = content.planFileContent {
            if isExpanded {
                Markdown(planContent)
                    .markdownTextStyle {
                        FontSize(bodyFont)
                        ForegroundColor(OverlayStyle.codeText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if formState.isContentExpanded {
                ScrollView(.vertical, showsIndicators: true) {
                    Markdown(planContent)
                        .markdownTextStyle {
                            FontSize(codeFont)
                            ForegroundColor(OverlayStyle.codeText)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                .padding(5)
                .background(OverlayStyle.codeBg)
                .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadius).stroke(OverlayStyle.codeBorder, lineWidth: 1))
                .contentShape(Rectangle())
                .onTapGesture { formState.isContentExpanded = false }

                Text("tap to collapse")
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textHint)
            } else {
                let preview = planContent.split(separator: "\n", omittingEmptySubsequences: false)
                    .prefix(4)
                    .joined(separator: "\n")

                Markdown(preview)
                    .markdownTextStyle {
                        FontSize(codeFont)
                        ForegroundColor(OverlayStyle.codeTextMuted)
                    }
                    .lineLimit(4)
                    .padding(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(OverlayStyle.codeBg)
                    .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadius).stroke(OverlayStyle.codeBorder, lineWidth: 1))
                    .contentShape(Rectangle())
                    .onTapGesture { formState.isContentExpanded = true }

                Text("tap to expand full plan")
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textHint)
            }
        } else {
            Text("Plan file not found")
                .font(MaskoType.caption)
                .foregroundStyle(OverlayStyle.textMuted)
        }
    }

    // MARK: Question Content

    // One question at a time: only the current question renders, and the
    // stepper below moves between them. Single-select auto-advances on tap, so
    // the next question fades in without touching the arrows.
    private var questionContentView: some View {
        ZStack(alignment: .topLeading) {
            if let index = currentQuestionClampedIndex {
                questionView(questions[index], questionIndex: index)
                    .id(index)
                    .transition(.opacity)
            }
        }
        .animation(Motion.standard(Motion.fast), value: formState.currentQuestionIndex)
    }

    /// `currentQuestionIndex` clamped into bounds (it can drift if a request's
    /// question list changes); nil when there are no questions.
    private var currentQuestionClampedIndex: Int? {
        guard !questions.isEmpty else { return nil }
        return min(max(formState.currentQuestionIndex, 0), questions.count - 1)
    }

    private var shouldShowStepper: Bool {
        isQuestion && questions.count > 1
    }

    // Progress + back/next, shown only for multi-question requests. Sits in the
    // bottom block, just above the shortcut hint. Single-select still
    // auto-advances; the arrows handle multi-select, Other, and going back.
    private var questionStepper: some View {
        let index = currentQuestionClampedIndex ?? 0
        return HStack(spacing: isExpanded ? 12 : 8) {
            stepperArrow("chevron.left", enabled: index > 0) {
                formState.currentQuestionIndex = max(index - 1, 0)
            }

            HStack(spacing: isExpanded ? 6 : 4) {
                ForEach(0..<questions.count, id: \.self) { dot in
                    Circle()
                        .fill(dot == index ? OverlayStyle.orange : OverlayStyle.radioBorder)
                        .frame(
                            width: dot == index ? (isExpanded ? 7 : 6) : (isExpanded ? 5 : 4),
                            height: dot == index ? (isExpanded ? 7 : 6) : (isExpanded ? 5 : 4)
                        )
                }
            }

            Text("\(index + 1) of \(questions.count)")
                .font(MaskoType.metadata)
                .foregroundStyle(OverlayStyle.textMuted)
                .monospacedDigit()

            stepperArrow("chevron.right", enabled: index < questions.count - 1) {
                formState.currentQuestionIndex = min(index + 1, questions.count - 1)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.standard(Motion.fast), value: formState.currentQuestionIndex)
    }

    private func stepperArrow(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(MaskoType.caption)
                .foregroundStyle(enabled ? OverlayStyle.textPrimary : OverlayStyle.textHint.opacity(0.4))
                .frame(width: isExpanded ? 26 : 22, height: isExpanded ? 22 : 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    @ViewBuilder
    private func questionView(_ question: ParsedQuestion, questionIndex: Int) -> some View {
        let isActive = questionIndex == formState.currentQuestionIndex
        let showBadge = !isOpenTerminalFallback
            && (showShortcuts || (isExpanded && hotkeyManager.isCmdHeld))
            && isActive

        VStack(alignment: .leading, spacing: isExpanded ? 8 : 3) {
            if let header = question.header {
                Text(header)
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.orange)
                    .padding(.horizontal, isExpanded ? 8 : 5)
                    .padding(.vertical, isExpanded ? 2 : 1)
                    .overlay(Capsule().stroke(OverlayStyle.orangeBorder, lineWidth: 1))
            }

            markdownText(question.question)
                .font(MaskoType.body)
                .lineSpacing(bodyLineSpacing)
                .foregroundStyle(OverlayStyle.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture {
                    if questions.count > 1 { formState.currentQuestionIndex = questionIndex }
                    focusPermission()
                }

            VStack(alignment: .leading, spacing: isExpanded ? 4 : 2) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { idx, option in
                    optionRow(question: question, option: option, index: idx, questionIndex: questionIndex, showBadge: showBadge)
                }
                otherRow(question: question, questionIndex: questionIndex, showBadge: showBadge)
            }
        }
    }

    @ViewBuilder
    private func optionRow(question: ParsedQuestion, option: ParsedOption, index: Int, questionIndex: Int, showBadge: Bool) -> some View {
        let isMulti = question.multiSelect
        let isSelected: Bool = {
            guard !formState.usingCustom.contains(question.question) else { return false }
            if isMulti { return formState.multiSelections[question.question]?.contains(option.label) == true }
            return formState.selections[question.question] == option.label
        }()

        Button {
            if isOpenTerminalFallback {
                openInTerminal()
                return
            }
            formState.currentQuestionIndex = questionIndex
            formState.usingCustom.remove(question.question)
            if isMulti {
                var set = formState.multiSelections[question.question] ?? []
                if set.contains(option.label) { set.remove(option.label) } else { set.insert(option.label) }
                formState.multiSelections[question.question] = set
            } else {
                formState.selections[question.question] = option.label
                if questionIndex + 1 < questions.count {
                    formState.currentQuestionIndex = questionIndex + 1
                }
            }
        } label: {
            HStack(alignment: .top, spacing: isExpanded ? 8 : 5) {
                Image(systemName: isMulti
                    ? (isSelected ? "checkmark.square.fill" : "square")
                    : (isSelected ? "checkmark.circle.fill" : "circle"))
                    .font(MaskoType.caption)
                    .foregroundStyle(isSelected ? OverlayStyle.orange : OverlayStyle.radioBorder)
                    .frame(width: isExpanded ? 16 : 13)

                VStack(alignment: .leading, spacing: isExpanded ? 2 : 1) {
                    markdownText(option.label)
                        .font(MaskoType.caption)
                        .foregroundStyle(OverlayStyle.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let desc = option.description, !desc.isEmpty {
                        markdownText(desc)
                            .font(MaskoType.metadata)
                            .foregroundStyle(OverlayStyle.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)

                if showBadge {
                    ShortcutBadge(index: index, isSelected: hotkeyManager.selectedButtonIndex == index, digitPrefix: hotkeyManager.digitModifierPrefix)
                }
            }
            .padding(.vertical, isExpanded ? 6 : 2)
            .padding(.horizontal, isExpanded ? 10 : 5)
            .background(
                (hotkeyManager.selectedButtonIndex == index && showBadge)
                    ? OverlayStyle.orange.opacity(0.12)
                    : (isSelected ? OverlayStyle.selectedBg : Color.clear)
            )
            .contentShape(Rectangle())
            .clipShape(RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall))
            .overlay(
                RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall)
                    .strokeBorder(isSelected ? OverlayStyle.selectedRing : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func otherRow(question: ParsedQuestion, questionIndex: Int, showBadge: Bool) -> some View {
        let isCustom = formState.usingCustom.contains(question.question)
        let otherIndex = question.options.count

        VStack(alignment: .leading, spacing: isExpanded ? 4 : 2) {
            Button {
                if isOpenTerminalFallback {
                    openInTerminal()
                    return
                }
                formState.currentQuestionIndex = questionIndex
                if mode == .compact { onRequestTextInputFocus() }
                formState.usingCustom.insert(question.question)
                formState.selections.removeValue(forKey: question.question)
                otherFieldFocused = question.question
            } label: {
                HStack(spacing: isExpanded ? 8 : 5) {
                    Image(systemName: isCustom ? "checkmark.circle.fill" : "circle")
                        .font(MaskoType.caption)
                        .foregroundStyle(isCustom ? OverlayStyle.orange : OverlayStyle.radioBorder)
                        .frame(width: isExpanded ? 16 : 13)

                    Text("Other")
                        .font(MaskoType.caption)
                        .foregroundStyle(OverlayStyle.textMuted)

                    Spacer(minLength: 0)

                    if showBadge {
                        ShortcutBadge(index: otherIndex, isSelected: hotkeyManager.selectedButtonIndex == otherIndex, digitPrefix: hotkeyManager.digitModifierPrefix)
                    }
                }
                .padding(.vertical, isExpanded ? 6 : 2)
                .padding(.horizontal, isExpanded ? 10 : 5)
                .background(
                    (hotkeyManager.selectedButtonIndex == otherIndex && showBadge)
                        ? OverlayStyle.orange.opacity(0.12)
                        : Color.clear
                )
                .contentShape(Rectangle())
                .clipShape(RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall))
            }
            .buttonStyle(.plain)

            // Progressive field: no orange wash on the row while writing -
            // the open Daidai-bordered well IS the selection (one highlight
            // at a time).
            if isCustom {
                TextField("Type your answer...", text: Binding(
                    get: { formState.customInputs[question.question] ?? "" },
                    set: { formState.customInputs[question.question] = $0 }
                ))
                .focused($otherFieldFocused, equals: question.question)
                .textFieldStyle(.plain)
                .font(MaskoType.caption)
                .foregroundStyle(OverlayStyle.textPrimary)
                .padding(.horizontal, isExpanded ? 10 : 7)
                .padding(.vertical, isExpanded ? 8 : 5)
                .background(OverlayStyle.inputBg)
                .clipShape(RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall))
                .overlay(
                    RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall)
                        .strokeBorder(OverlayStyle.orange, lineWidth: 1.5)
                )
                .padding(.leading, isExpanded ? 28 : 22)
                .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
    }

    // MARK: Standard Content

    @ViewBuilder
    private var standardContentView: some View {
        if isExpanded {
            Text(content.fullToolInputText)
                .font(.system(size: codeFont, design: .monospaced))
                .foregroundStyle(OverlayStyle.codeText)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if formState.isContentExpanded {
            ScrollView(.vertical, showsIndicators: true) {
                Text(content.fullToolInputText)
                    .font(.system(size: codeFont, design: .monospaced))
                    .foregroundStyle(OverlayStyle.codeText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .padding(5)
            .background(OverlayStyle.codeBg)
            .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadius).stroke(OverlayStyle.codeBorder, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture { formState.isContentExpanded = false }

            Text("tap to collapse")
                .font(MaskoType.metadata)
                .foregroundStyle(OverlayStyle.textHint)
        } else {
            Text(state.toolInputPreview)
                .font(.system(size: codeFont, design: .monospaced))
                .foregroundStyle(OverlayStyle.codeTextMuted)
                .lineLimit(4)
                .padding(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OverlayStyle.codeBg)
                .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadius).stroke(OverlayStyle.codeBorder, lineWidth: 1))
                .contentShape(Rectangle())
                .onTapGesture { formState.isContentExpanded = true }
        }
    }

    // MARK: - Actions

    @ViewBuilder
    private var actionsSection: some View {
        if isOpenTerminalFallback {
            terminalFallbackActionsView
        } else if isPlan {
            planActionsView
        } else if isQuestion {
            questionActionsView
        } else {
            standardActionsView
        }
    }

    private var terminalFallbackActionsView: some View {
        terminalFallbackButton
            .frame(maxWidth: .infinity)
    }

    private func openInTerminal() {
        focusPermission()
    }

    private func focusPermission() {
        onFocus()
    }

    private var terminalFallbackButton: some View {
        Button(action: openInTerminal) {
            HStack(spacing: 5) {
                Image(systemName: "terminal.fill")
                Text(state.replyElsewhereLabel)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ChunkyOrangeButtonStyle(variant: .standard, fillsWidth: true))
    }

    // MARK: Plan Actions

    private var planOptions: [String] {
        if state.supportsUpdatedPermissions {
            return [
                "Yes, clear context and auto-accept edits",
                "Yes, auto-accept edits",
                "Yes, manually approve edits",
                "Tell the agent what to change",
            ]
        }
        return [
            "Approve plan",
            "Tell the agent what to change",
        ]
    }

    private var planFeedbackOptionIndex: Int { planOptions.count - 1 }

    private var planActionsView: some View {
        VStack(alignment: .leading, spacing: isExpanded ? 12 : 2) {
            if isExpanded {
                // Horizontal options in expanded mode - equal height via Grid
                Grid(horizontalSpacing: 6) {
                    GridRow {
                        ForEach(Array(planOptions.enumerated()), id: \.offset) { idx, label in
                            planOptionButton(idx: idx, label: label)
                        }
                    }
                }
            } else {
                // Vertical options in compact mode
                ForEach(Array(planOptions.enumerated()), id: \.offset) { idx, label in
                    planOptionButton(idx: idx, label: label)
                }
            }

            // Feedback input
            if formState.selectedOption == planFeedbackOptionIndex {
                if isExpanded {
                    TextEditor(text: Binding(
                        get: { formState.feedbackText },
                        set: { formState.feedbackText = $0 }
                    ))
                    .focused($feedbackFocused)
                    .font(MaskoType.body)
                    .foregroundStyle(OverlayStyle.textPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 60, maxHeight: 120)
                    .background(OverlayStyle.inputBg)
                    .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadius))
                    .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadius).strokeBorder(OverlayStyle.orange, lineWidth: 1.5))
                    .overlay(alignment: .topLeading) {
                        if formState.feedbackText.isEmpty {
                            Text("Tell the agent what to change...")
                                .font(MaskoType.body)
                                .foregroundStyle(OverlayStyle.textHint)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .allowsHitTesting(false)
                        }
                    }
                } else {
                    TextField("Type your feedback...", text: Binding(
                        get: { formState.feedbackText },
                        set: { formState.feedbackText = $0 }
                    ))
                    .focused($feedbackFocused)
                    .textFieldStyle(.plain)
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textPrimary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(OverlayStyle.inputBg)
                    .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall))
                    .overlay(
                        RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall)
                            .strokeBorder(OverlayStyle.orange, lineWidth: 1.5)
                    )
                    .padding(.leading, 22)
                }
            }

            // Approve / Deny
            approveAndDenyButtons(
                approveLabel: "Approve",
                denyLabel: "Deny",
                approveDisabled: formState.selectedOption == planFeedbackOptionIndex && formState.feedbackText.isEmpty,
                onApprove: {
                    if formState.selectedOption == planFeedbackOptionIndex && !formState.feedbackText.isEmpty {
                        onFeedback?(formState.feedbackText)
                    } else if state.supportsUpdatedPermissions && formState.selectedOption <= 1 {
                        let autoAccept = [PermissionSuggestion(type: "setMode", destination: "session", behavior: nil, rules: nil, mode: "acceptEdits")]
                        onAllowWithPermissions?(autoAccept)
                    } else {
                        onDecision(.allow)
                    }
                },
                onDeny: { onDecision(.deny) }
            )
        }
    }

    private func planOptionButton(idx: Int, label: String) -> some View {
        let showBadge = showShortcuts || (isExpanded && hotkeyManager.isCmdHeld)

        return Button {
            formState.selectedOption = idx
            if idx == planFeedbackOptionIndex {
                if mode == .compact { onRequestTextInputFocus() }
                feedbackFocused = true
            }
        } label: {
            HStack(alignment: .top, spacing: isExpanded ? 6 : 5) {
                Image(systemName: formState.selectedOption == idx ? "checkmark.circle.fill" : "circle")
                    .font(MaskoType.caption)
                    .foregroundStyle(formState.selectedOption == idx ? OverlayStyle.orange : OverlayStyle.radioBorder)
                    .frame(width: isExpanded ? nil : 13)
                    .padding(.top, isExpanded ? 2 : 0)

                Text(label)
                    .font(MaskoType.caption)
                    .foregroundStyle(OverlayStyle.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                if showBadge {
                    ShortcutBadge(index: idx, isSelected: hotkeyManager.selectedButtonIndex == idx, digitPrefix: hotkeyManager.digitModifierPrefix)
                        .padding(.top, isExpanded ? 2 : 0)
                }
            }
            .padding(.vertical, isExpanded ? 10 : 2)
            .padding(.horizontal, isExpanded ? 12 : 5)
            .frame(maxWidth: isExpanded ? .infinity : nil, alignment: .leading)
            .background(
                (hotkeyManager.selectedButtonIndex == idx && showBadge)
                    ? OverlayStyle.orange.opacity(0.12)
                    : (formState.selectedOption == idx && idx != planFeedbackOptionIndex ? OverlayStyle.selectedBg : (isExpanded ? OverlayStyle.inputBg : Color.clear))
            )
            .contentShape(Rectangle())
            .clipShape(RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall))
            .overlay(
                RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall)
                    .strokeBorder(formState.selectedOption == idx && idx != planFeedbackOptionIndex ? OverlayStyle.selectedRing : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Question Actions

    private var questionActionsView: some View {
        approveAndDenyButtons(
            approveLabel: "Submit",
            denyLabel: "Skip",
            approveDisabled: !formState.allAnswered(for: questions),
            onApprove: {
                let answers = formState.buildAnswers(for: questions)
                onAnswers?(answers)
            },
            onDeny: { onDecision(.deny) }
        )
    }

    // MARK: Standard Actions

    private var standardActionsView: some View {
        // Compact spacing clears the chunky button's 4pt offset shadow.
        VStack(spacing: isExpanded ? 10 : 8) {
            approveAndDenyButtons(
                approveLabel: "Allow",
                denyLabel: "Deny",
                approveDisabled: false,
                onApprove: { onDecision(.allow) },
                onDeny: { onDecision(.deny) }
            )

            // Always-allow suggestions
            ForEach(Array(content.permissionSuggestions.enumerated()), id: \.element.id) { sugIndex, suggestion in
                let showBadge = showShortcuts || (isExpanded && hotkeyManager.isCmdHeld)
                Button {
                    onAllowWithPermissions?([suggestion])
                } label: {
                    HStack(spacing: 4) {
                        Spacer(minLength: 0)
                        Text(suggestion.displayLabel)
                            .font(MaskoType.caption)
                            .foregroundStyle(OverlayStyle.denyText)
                        if showBadge {
                            ShortcutBadge(index: sugIndex, isSelected: hotkeyManager.selectedButtonIndex == sugIndex, digitPrefix: hotkeyManager.digitModifierPrefix)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, isExpanded ? 6 : 3)
                    .background(
                        (hotkeyManager.selectedButtonIndex == sugIndex && showBadge)
                            ? OverlayStyle.orange.opacity(0.08)
                            : Color.clear
                    )
                    .contentShape(Rectangle())
                    .clipShape(RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall))
                    .overlay(RoundedRectangle(cornerRadius: isExpanded ? Constants.cornerRadius : Constants.cornerRadiusSmall).stroke(
                        (hotkeyManager.selectedButtonIndex == sugIndex && showBadge)
                            ? OverlayStyle.orange
                            : OverlayStyle.denyBorder,
                        lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Shared Approve/Deny Buttons

    @ViewBuilder
    private func approveAndDenyButtons(
        approveLabel: String,
        denyLabel: String,
        approveDisabled: Bool,
        onApprove: @escaping () -> Void,
        onDeny: @escaping () -> Void
    ) -> some View {
        if isExpanded {
            // Shortcut education lives in the Cmd-held ActionBadge overlays below.
            HStack(spacing: 10) {
                Spacer()

                Button(action: onDeny) {
                    HStack(spacing: 5) {
                        Text(denyLabel)
                        if hotkeyManager.isCmdHeld { ActionBadge(label: hotkeyManager.dismissLabel) }
                    }
                }
                .buttonStyle(OverlayGhostButtonStyle())

                Button(action: onApprove) {
                    HStack(spacing: 5) {
                        Text(approveLabel)
                        if hotkeyManager.isCmdHeld { ActionBadge(label: hotkeyManager.confirmLabel) }
                    }
                }
                .buttonStyle(ChunkyOrangeButtonStyle(variant: .standard))
                .disabled(approveDisabled)
            }
            .animation(Motion.standard(Motion.fast), value: hotkeyManager.isCmdHeld)
        } else {
            HStack(spacing: 8) {
                Button(action: onApprove) {
                    HStack(spacing: 4) {
                        Spacer(minLength: 0)
                        Text(approveLabel)
                        if showShortcuts { ActionBadge(label: hotkeyManager.confirmLabel) }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ChunkyOrangeButtonStyle(variant: .standard, fillsWidth: true))
                .disabled(approveDisabled)

                Button(action: onDeny) {
                    HStack(spacing: 4) {
                        Spacer(minLength: 0)
                        Text(denyLabel)
                        if showShortcuts { ActionBadge(label: hotkeyManager.dismissLabel) }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(OverlayGhostButtonStyle())
            }
        }
    }

    // MARK: - Shortcut Handlers (compact mode only, via CGEvent tap)

    private func handleShortcutSelection(_ idx: Int) {
        if isOpenTerminalFallback {
            return
        }
        if isPlan {
            if idx < planOptions.count {
                formState.selectedOption = idx
                if idx == planFeedbackOptionIndex {
                    onRequestTextInputFocus()
                    feedbackFocused = true
                }
            }
        } else if isQuestion {
            let qIdx = formState.currentQuestionIndex
            guard qIdx < questions.count else { return }
            let q = questions[qIdx]
            if idx < q.options.count {
                formState.usingCustom.remove(q.question)
                if q.multiSelect {
                    var set = formState.multiSelections[q.question] ?? []
                    let label = q.options[idx].label
                    if set.contains(label) { set.remove(label) } else { set.insert(label) }
                    formState.multiSelections[q.question] = set
                } else {
                    formState.selections[q.question] = q.options[idx].label
                    if qIdx + 1 < questions.count { formState.currentQuestionIndex = qIdx + 1 }
                }
            } else if idx == q.options.count {
                onRequestTextInputFocus()
                formState.usingCustom.insert(q.question)
                formState.selections.removeValue(forKey: q.question)
                otherFieldFocused = q.question
            }
        }
        // Standard permissions: handled by selectedButtonIndex in suggestion buttons
    }

    private func handleShortcutConfirm() {
        if isOpenTerminalFallback {
            openInTerminal()
            return
        }
        if isPlan {
            if formState.selectedOption == planFeedbackOptionIndex && !formState.feedbackText.isEmpty {
                onFeedback?(formState.feedbackText)
            } else if state.supportsUpdatedPermissions && formState.selectedOption <= 1 {
                let autoAccept = [PermissionSuggestion(type: "setMode", destination: "session", behavior: nil, rules: nil, mode: "acceptEdits")]
                onAllowWithPermissions?(autoAccept)
            } else {
                onDecision(.allow)
            }
        } else if isQuestion {
            guard formState.allAnswered(for: questions) else { return }
            let answers = formState.buildAnswers(for: questions)
            onAnswers?(answers)
        } else {
            // Standard: check if a suggestion is selected
            let sug = content.permissionSuggestions
            if let idx = hotkeyManager.selectedButtonIndex, idx < sug.count {
                onAllowWithPermissions?([sug[idx]])
            } else {
                onDecision(.allow)
            }
        }
    }

    // MARK: - Helpers

    private var titleIcon: String {
        if isPlan { return "doc.text.fill" }
        if isQuestion { return "questionmark.circle.fill" }
        return "shield.checkered"
    }

    private var titleText: String {
        if isPlan { return "Plan Ready" }
        if isQuestion { return "Question" }
        return state.toolName
    }
}

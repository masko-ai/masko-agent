import AppKit
import ApplicationServices

/// An element of another app's window, found by its visible text: a button,
/// a link, a sidebar row, a label. Its frame is in top-left screen points,
/// like a screenshot, which is what `point_at` takes.
struct ScreenElement: Equatable, Sendable {
    let role: String
    let label: String
    let frame: CGRect

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

/// Finds elements on screen through macOS Accessibility, the tree of every
/// window's buttons, rows and texts that screen readers use. Read only: it
/// never presses or changes anything. Needs the Accessibility permission
/// Masko Agent already asks for its keyboard shortcuts.
///
/// Performance: one bounded walk of one app's tree per call (at most
/// `maxElements` elements or `timeBudget` seconds), only when a tool asks.
enum ScreenElementFinder {
    enum Failure: Error, Equatable {
        case noPermission
        case noApp(String)
        /// Nothing matched: labels spelled close to the text, and the
        /// buttons and links on screen, so an agent can pick the right one
        /// whatever the app's language.
        case notFound(nearest: [String], onScreen: [String])
    }

    static let maxElements = 6000
    static let timeBudget: TimeInterval = 0.9

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Elements of `app` (its name, or the frontmost app when nil) whose
    /// label matches `text`, best first.
    @MainActor
    static func find(_ text: String, in app: String?) -> Result<[ScreenElement], Failure> {
        guard isTrusted else { return .failure(.noPermission) }
        guard let running = runningApp(named: app) else { return .failure(.noApp(app ?? "the front app")) }
        var all = elements(of: running.processIdentifier)
        // Electron and Chromium apps build their tree a moment after they are
        // first asked: a nearly empty first read is read again.
        if all.count < 5 {
            Thread.sleep(forTimeInterval: 0.6)
            all = elements(of: running.processIdentifier)
        }
        let screens = NSScreen.screens.map(\.frame)
        let mainHeight = screens.first?.height ?? 0
        // Screen frames in top-left points, to keep only visible elements.
        let visible = screens.map { CGRect(x: $0.minX, y: mainHeight - $0.maxY, width: $0.width, height: $0.height) }
        let matches = rank(all, for: text, visible: visible)
        if matches.isEmpty {
            return .failure(.notFound(nearest: nearest(all, to: text), onScreen: controls(all, visible: visible)))
        }
        return .success(matches)
    }

    // MARK: - Matching (pure)

    static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXRow", "AXCell", "AXTab", "AXRadioButton",
        "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea", "AXComboBox", "AXDisclosureTriangle",
    ]

    /// Lowercased, without accents, single spaces.
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The elements whose label matches, best first: an exact label, then a
    /// label that starts with the text, then one that contains it; buttons,
    /// links and rows before plain text; elements on a screen only; then top
    /// to bottom, left to right.
    static func rank(_ elements: [ScreenElement], for text: String, visible screens: [CGRect]) -> [ScreenElement] {
        let wanted = normalized(text)
        guard !wanted.isEmpty else { return [] }
        let scored: [(score: Int, element: ScreenElement)] = elements.compactMap { element in
            guard element.frame.width >= 2, element.frame.height >= 2,
                  screens.isEmpty || screens.contains(where: { $0.intersects(element.frame) }) else { return nil }
            let label = normalized(element.label)
            let match: Int
            if label == wanted { match = 0 }
            else if label.hasPrefix(wanted) { match = 1 }
            else if label.contains(wanted) { match = 2 }
            else { return nil }
            return (match * 2 + (interactiveRoles.contains(element.role) ? 0 : 1), element)
        }
        let sorted = scored.sorted {
            if $0.score != $1.score { return $0.score < $1.score }
            return readingOrder($0.element, $1.element)
        }.map(\.element)
        // A wide button or row aims at its own text: a sidebar row spans the
        // whole sidebar, its word sits at the left.
        return sorted.map { element in
            guard interactiveRoles.contains(element.role),
                  let text = sorted.first(where: {
                      !interactiveRoles.contains($0.role) && normalized($0.label) == normalized(element.label)
                          && element.frame.contains($0.frame) && $0.frame.width < element.frame.width
                  }) else { return element }
            return ScreenElement(role: element.role, label: element.label, frame: text.frame)
        }
    }

    /// Up to six labels closest to the text, so an agent can correct a typo.
    static func nearest(_ elements: [ScreenElement], to text: String) -> [String] {
        let wanted = normalized(text)
        var seen = Set<String>()
        let labels = elements.map(\.label).filter { label in
            let key = normalized(label)
            guard !key.isEmpty, key.count <= 60, !seen.contains(key) else { return false }
            seen.insert(key)
            return true
        }
        return labels
            .map { ($0, distance(normalized($0), wanted)) }
            .sorted { $0.1 < $1.1 }
            .prefix(6)
            .map(\.0)
    }

    /// Top to bottom in 8-point rows, then left to right: a total order,
    /// so sorting by it is stable.
    static func readingOrder(_ a: ScreenElement, _ b: ScreenElement) -> Bool {
        let rowA = Int((a.frame.minY / 8).rounded(.down)), rowB = Int((b.frame.minY / 8).rounded(.down))
        return rowA != rowB ? rowA < rowB : a.frame.minX < b.frame.minX
    }

    /// Up to 60 labels of buttons, links and rows the person can see: their
    /// middle inside one of the app's windows and on a screen (a scrolled
    /// list keeps frames for rows out of view), top to bottom, each once.
    static func controls(_ elements: [ScreenElement], visible screens: [CGRect]) -> [String] {
        let windows = elements.filter { $0.role == "AXWindow" }.map(\.frame)
        var seen = Set<String>()
        return elements
            .filter { element in
                let middle = element.center
                return interactiveRoles.contains(element.role)
                    && (screens.isEmpty || screens.contains { $0.contains(middle) })
                    && (windows.isEmpty || windows.contains { $0.contains(middle) })
            }
            .sorted(by: readingOrder)
            .compactMap { element -> String? in
                let key = normalized(element.label)
                guard !key.isEmpty, key.count <= 40, !seen.contains(key) else { return nil }
                seen.insert(key)
                return element.label
            }
            .prefix(60)
            .map { $0 }
    }

    /// Edit distance, for suggestions only.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }

    // MARK: - Reading the tree

    /// The running app with this name (or the frontmost one), regular apps first.
    @MainActor
    static func runningApp(named name: String?) -> NSRunningApplication? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return NSWorkspace.shared.frontmostApplication
        }
        let wanted = normalized(name)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return apps.first { normalized($0.localizedName ?? "") == wanted }
            ?? apps.first { normalized($0.localizedName ?? "").hasPrefix(wanted) }
            ?? apps.first { normalized($0.localizedName ?? "").contains(wanted) }
    }

    /// Every element of the app's windows with a label and a frame, front
    /// window first, walked breadth first within the budget.
    static func elements(of pid: pid_t) -> [ScreenElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Electron and Chromium apps (Claude, Slack, Chrome) build their tree
        // only when asked; macOS screen readers set these the same way.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var queue: [AXUIElement] = []
        if let focused: AXUIElement = attribute(app, kAXFocusedWindowAttribute) { queue.append(focused) }
        for window: AXUIElement in attribute(app, kAXWindowsAttribute) ?? [] where !queue.contains(where: { CFEqual($0, window) }) {
            queue.append(window)
        }

        let deadline = Date().addingTimeInterval(timeBudget)
        var found: [ScreenElement] = []
        var visited = 0
        var index = 0
        while index < queue.count, visited < maxElements, Date() < deadline {
            let element = queue[index]
            index += 1
            visited += 1
            if let label = label(of: element), let frame = frame(of: element) {
                found.append(ScreenElement(role: attribute(element, kAXRoleAttribute) ?? "", label: label, frame: frame))
            }
            let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
            queue.append(contentsOf: children)
        }
        return found
    }

    private static func label(of element: AXUIElement) -> String? {
        // An empty field is known by its hint ("Type a message").
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute] {
            if let text: String = attribute(element, key) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.count <= 200 { return trimmed }
            }
        }
        return nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue: AXValue = attribute(element, kAXPositionAttribute),
              let sizeValue: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        return value as? T
    }
}

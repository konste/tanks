import SwiftUI

/// Every point size in this file is written at the original 780×430 design and multiplied by
/// this factor, so the panel scales as one unit. 4/3 is his 2026-09-26 ask ("1/3 larger in both
/// directions").
let S: CGFloat = 4.0 / 3.0

/// The fixed panel (780×388 × S): header, three vendor columns, legend footer. Nothing
/// scrolls; the column content is sized to fit the tallest vendor (Claude: two accounts × up to
/// four windows plus the paid line).
struct TanksDashboardView: View {
    static let size = CGSize(width: 780 * S, height: 388 * S)

    @Environment(TanksContainer.self) private var container
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = TanksPalette.forScheme(scheme)
        VStack(spacing: 0 * S) {
            header(p)
            Divider().overlay(p.line)
            HStack(spacing: 0 * S) {
                ForEach(Vendor.allCases, id: \.self) { vendor in
                    VendorColumn(vendor: vendor, palette: p)
                    if vendor != .cursor { Divider().overlay(p.line) }
                }
            }
            .frame(maxHeight: .infinity)
            Divider().overlay(p.line)
            footer(p)
        }
        .font(.system(size: 12 * S))
        .foregroundStyle(p.fg)
        .background(p.bg)
        .frame(width: Self.size.width, height: Self.size.height)
        .monospacedDigit()
        .overlayPreferenceValue(HoverTipKey.self) { tip in
            HoverTipLayer(tip: tip, palette: p)
        }
    }

    private func header(_ p: TanksPalette) -> some View {
        HStack(spacing: 10 * S) {
            Text("Tanks").font(.system(size: 14 * S, weight: .bold))
            Spacer()
            Text(container.headerMeta).font(.system(size: 11.5 * S)).foregroundStyle(p.dim)
            // The panel is a borderless popover with no title bar, so it carried no visible way to
            // dismiss it beyond clicking the menu-bar icon again or clicking outside (his 2026-09-27
            // report: no traffic light, and Esc did nothing). Esc now closes it too (MenuBarPanel's
            // onEscape); this button is the visible affordance for the same action.
            Button { container.requestClose() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 13 * S))
            }
            .buttonStyle(.plain)
            .foregroundStyle(p.dim)
            .hoverTip("Close (Esc)", tapToggles: false)
        }
        .padding(.horizontal, 14 * S)
        .padding(.top, 9 * S)
        .padding(.bottom, 7 * S)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private func footer(_ p: TanksPalette) -> some View {
        HStack(spacing: 14 * S) {
            Button("Refresh") { container.store.refreshAll() }.buttonStyle(.plain).foregroundStyle(p.link)
            Button("Quit") { NSApplication.shared.terminate(nil) }.buttonStyle(.plain).foregroundStyle(p.link)
            // Drawn by hand: the AppKit checkbox style renders as a broken glyph in the snapshot path.
            Button {
                container.launchAtLogin.update(to: !container.launchAtLogin.isEnabled)
            } label: {
                HStack(spacing: 4 * S) {
                    Image(systemName: container.launchAtLogin.isEnabled ? "checkmark.square.fill" : "square")
                        .foregroundStyle(container.launchAtLogin.isEnabled ? p.link : p.dim)
                    Text("launch at login")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(p.dim)
            .hoverTip(container.launchAtLogin.errorMessage ?? "macOS login item for this app; also in System Settings → General → Login Items", tapToggles: false)
            .onAppear { container.launchAtLogin.refreshStatus() }
            Spacer()
            Text("solid = used · hatch colour = risk by reset (red crosses 100%, amber close) · blue = idle or not signed in")
                .foregroundStyle(p.dim)
        }
        .font(.system(size: 11 * S))
        .padding(.horizontal, 14 * S)
        .padding(.vertical, 5 * S)
    }
}

// MARK: - Buttons

// The advice strip above the columns was removed on his note 2026-12-03 (its two text alerts were
// not useful); the switch buttons in each column remain.
struct TanksButtonStyle: ButtonStyle {
    var fill: Color
    var stroke: Color? = nil
    var text: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12 * S, weight: .semibold))
            .foregroundStyle(text)
            .padding(.horizontal, 9 * S)
            .padding(.vertical, 3 * S)
            .background(RoundedRectangle(cornerRadius: 6 * S).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 6 * S).stroke(stroke ?? .clear, lineWidth: 1 * S))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Vendor column

private struct VendorColumn: View {
    @Environment(TanksContainer.self) private var container
    var vendor: Vendor
    var palette: TanksPalette

    var body: some View {
        let states = container.store.orderedStates(for: vendor)
        VStack(alignment: .leading, spacing: 0 * S) {
            Text(vendor.title)
                .font(.system(size: 12 * S, weight: .bold))
                .tracking(0.6 * S)
                .foregroundStyle(palette.vendor(vendor))
                .padding(.bottom, 4 * S)
            ForEach(states, id: \.account.id) { state in
                AccountBlock(state: state, palette: palette)
            }
            Spacer(minLength: 4 * S)
            if vendor == .claude {
                ClaudeSpendCharts(palette: palette,
                                  activeEmail: states.first(where: \.isActive)?.account.email)
            }
            paidLine(states)
        }
        .padding(.horizontal, 12 * S)
        .padding(.top, 8 * S)
        .padding(.bottom, 6 * S)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The column's bottom line: a meter the whole team shares (Cursor's on-demand spend against
    /// the team cap). Per-account paid lines live in each account block, so vendors without a team
    /// meter have no bottom line.
    @ViewBuilder
    private func paidLine(_ states: [TankStore.AccountState]) -> some View {
        if let team = states.compactMap({ $0.reading?.teamPaid }).first {
            HStack {
                Text(team.label).foregroundStyle(palette.dim)
                Spacer()
                Text(PaidLine.amount(team))
                    .fontWeight(.semibold)
                    .foregroundStyle(PaidLine.isHot(team) ? palette.red : palette.fg)
            }
            .font(.system(size: 11 * S))
            .padding(.top, 5 * S)
            .overlay(alignment: .top) {
                Rectangle().fill(palette.line).frame(height: 1 * S)
            }
            .hoverTip("all members' on-demand spend this cycle against the team cap\(team.windowStart.flatMap { s in team.resetsAt.map { e in ", \(Fmt.fullDate(s)) – \(Fmt.fullDate(e))" } } ?? "")")
        }
    }
}

/// Text for a paid meter: `$41.50 / $50` against a cap, `$129 · no limit` without one.
enum PaidLine {
    static func amount(_ tank: Tank) -> String {
        if tank.limit > 0 { return "\(Fmt.amount(tank.used, tank)) / \(Fmt.amount(tank.limit, tank))" }
        return tank.note.map { "\(Fmt.amount(tank.used, tank)) · \($0)" } ?? Fmt.amount(tank.used, tank)
    }

    static func isHot(_ tank: Tank) -> Bool {
        tank.limit > 0 && tank.fill >= Advisor.creditsGuard
    }
}

private struct AccountBlock: View {
    @Environment(TanksContainer.self) private var container
    var state: TankStore.AccountState
    var palette: TanksPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 0 * S) {
            HStack(spacing: 6 * S) {
                Text(state.account.label)
                    .foregroundStyle(state.isActive ? palette.fg : palette.dim)
                if state.isActive {
                    Text("ACTIVE")
                        .font(.system(size: 9.5 * S, weight: .semibold))
                        .tracking(0.4 * S)
                        .padding(.horizontal, 5 * S).padding(.vertical, 1 * S)
                        .background(RoundedRectangle(cornerRadius: 4 * S).fill(palette.pillBg))
                        .foregroundStyle(palette.pillFg)
                }
                if let plan = state.reading?.plan {
                    Text(plan).font(.system(size: 10 * S)).foregroundStyle(palette.dim2)
                }
                Spacer()
                if !state.isActive {
                    if state.account.id.vendor == .cursor {
                        Button("set active") { container.setCursorActive(to: state.account.id) }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5 * S))
                            .foregroundStyle(palette.link)
                            .hoverTip("Tanks can't detect which Cursor account is signed in — tell it after switching by hand.", tapToggles: false)
                    } else if !(state.account.id.vendor == .claude && TanksConfig.claudeSwitchingDisabled) {
                        Button("switch") { container.performSwitch(to: state.account.id) }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5 * S))
                            .foregroundStyle(palette.link)
                    }
                }
            }
            .font(.system(size: 11.5 * S))
            .padding(.top, 6 * S)
            .padding(.bottom, 2 * S)

            // When this account's gauges were last read (his ask 2026-12-17). A stale reading keeps
            // its old time, so a gauge that stopped moving shows how old it is.
            if let reading = state.reading, !state.projections.isEmpty {
                Text("Updated \(Self.updatedText(reading.fetchedAt))")
                    .font(.system(size: 9.5 * S))
                    .foregroundStyle(palette.dim2)
                    .padding(.bottom, 2 * S)
            }

            if let reading = state.reading, case .signedOut(let reason) = reading.status {
                Text(reason).font(.system(size: 10.5 * S)).foregroundStyle(palette.blue).lineLimit(2)
                    .padding(.vertical, 4 * S)
            } else if !(state.reading?.isLive ?? false),
                      state.lastError?.contains(ClaudeTankSource.signInExpired) == true {
                // Gauges keep their last values; this line says why they stopped moving and copies
                // the one-line fix (his ask 2026-12-07).
                SignInExpiredLine(email: state.account.email, palette: palette)
            } else if state.projections.isEmpty {
                Text(state.lastError ?? "waiting for first reading…").font(.system(size: 10.5 * S)).foregroundStyle(palette.dim2)
                    .padding(.vertical, 4 * S)
            }
            ForEach(state.projections.filter { !$0.tank.isPaid }, id: \.tank.key) { projection in
                TankRow(projection: projection, stale: !(state.reading?.isLive ?? false), palette: palette,
                        labelWidth: Self.labelWidth(state.account.id.vendor))
            }
            // Resets first, in the larger split style; paid meters under them, small and on one
            // line (his ask 2026-12-03: swap the two lines' styles and places).
            if let credits = state.reading?.resetCredits {
                let soon = credits.nearestExpiry.map { $0.timeIntervalSinceNow < 3 * 86400 } ?? false
                HStack(spacing: 6 * S) {
                    Text("\(credits.count) \(credits.count == 1 ? "reset" : "resets")").foregroundStyle(palette.dim)
                        .fixedSize()
                    Spacer(minLength: 0)
                    if let expiry = credits.nearestExpiry {
                        ViewThatFits(in: .horizontal) {
                            Text("nearest expires \(Fmt.dateTime(expiry))")
                            Text("expires \(Fmt.dateTime(expiry))")
                            Text(Fmt.dateTime(expiry))
                        }
                        .foregroundStyle(soon ? palette.amber : palette.dim)
                    }
                }
                .font(.system(size: 11 * S, weight: .regular))
                .padding(.vertical, 2 * S)
                .lineLimit(1)
                .hoverTip(Self.resetsHelp(credits))
            }
            // Paid meters print per account (his ask 2026-09-26: "show the amount spent for each
            // account separately"): Claude extra usage, Codex flex credits, Cursor on-demand.
            ForEach(state.projections.filter(\.tank.isPaid), id: \.tank.key) { projection in
                let tank = projection.tank
                (Text("\(tank.label) ").foregroundColor(palette.dim)
                    + Text(PaidLine.amount(tank)).fontWeight(.semibold)
                    .foregroundColor(PaidLine.isHot(tank) ? palette.red : palette.dim))
                    .font(.system(size: 9.5 * S))
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .padding(.vertical, 1 * S)
            }
            if let reading = state.reading, !reading.byModel.isEmpty {
                Text(reading.byModel.prefix(4).map { "\($0.model) \(Fmt.dollars($0.dollars))" }.joined(separator: " · "))
                    .font(.system(size: 10.5 * S)).foregroundStyle(palette.dim)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .padding(.leading, 48 * S)
            }
        }
    }

    /// Every reset on the account, soonest expiry first: `Full reset · expires Dec 10 14:00`.
    static func resetsHelp(_ credits: ResetCredits) -> String {
        guard credits.count > 0 else { return "No free resets" }
        return credits.sortedItems.map { item in
            item.expiry.map { "\(item.title) · expires \(Fmt.dateTime($0))" } ?? item.title
        }.joined(separator: "\n")
    }

    /// `14:32` for a reading taken today, `Dec 16 14:32` for an older one.
    static func updatedText(_ at: Date, now: Date = Date()) -> String {
        guard Calendar.current.isDate(at, inSameDayAs: now) else { return Fmt.dateTime(at) }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: at)
    }

    /// Design points for the label column: Cursor's pool names ("cursor models") need more than
    /// the window names ("5-hour") do.
    static func labelWidth(_ vendor: Vendor) -> CGFloat {
        vendor == .cursor ? 80 : 40
    }
}

// MARK: - Sign-in expired

/// "CLI sign-in expired" plus a link that copies the one-line login for this account.
private struct SignInExpiredLine: View {
    var email: String
    var palette: TanksPalette
    @State private var copied = false

    var body: some View {
        let command = ClaudeTankSource.loginCommand(email: email)
        HStack(spacing: 6 * S) {
            Text(ClaudeTankSource.signInExpired).foregroundStyle(palette.amber)
            Spacer(minLength: 0)
            Button(copied ? "copied" : "copy login command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.link)
            .hoverTip("\(command)\nPaste it into a terminal; the browser opens with the email filled in.", tapToggles: false)
        }
        .font(.system(size: 10.5 * S))
        .lineLimit(1)
        .padding(.vertical, 2 * S)
    }
}

// MARK: - Tank row

private struct TankRow: View {
    var projection: TankProjection
    var stale: Bool
    var palette: TanksPalette
    var labelWidth: CGFloat = 40

    var body: some View {
        let tank = projection.tank
        VStack(spacing: 0 * S) {
            HStack(spacing: 8 * S) {
                Text(tank.label).font(.system(size: 11 * S)).foregroundStyle(palette.dim).frame(width: labelWidth * S, alignment: .leading).lineLimit(1)
                TankBar(projection: projection, stale: stale, palette: palette).frame(height: 11 * S)
                Text(value).font(.system(size: (tank.format == .percent ? 11.5 : 10.5) * S, weight: .semibold)).frame(width: 40 * S, alignment: .trailing).lineLimit(1)
            }
            // Left: the projection, which keeps its full text (his 2026-09-26 screenshot: "100%
            // a…" was unreadable). Right: the window as start – end (his ask the same day: "show
            // when current period starts/ends"), shortened step by step until it fits beside the
            // projection; the tooltip carries both endpoints in full.
            HStack {
                Text(leftNote).foregroundStyle(tank.format == .dollars ? palette.dim : leftColor).layoutPriority(1)
                Spacer(minLength: 6 * S)
                ViewThatFits(in: .horizontal) {
                    ForEach(rightNoteVariants, id: \.self) { Text($0) }
                }
                .hoverTip(windowHelp)
            }
            .font(.system(size: 10.5 * S)).foregroundStyle(palette.dim)
            .padding(.leading, (labelWidth + 8) * S)
            .lineLimit(1)
            // A spend bar's pace goes on its own line (his ask 2026-12-17), so the line above
            // keeps the monthly maximum.
            if let pace = paceNote {
                HStack {
                    Text(pace).foregroundStyle(leftColor)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 10.5 * S))
                .padding(.leading, (labelWidth + 8) * S)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 1.5 * S)
        .hoverTip(creditsHelp)
    }

    /// A `.credits` tank (Codex's monthly spend-control pool) reads as a percent bar like the
    /// token-quota rows above it, so the one thing that actually tells them apart — it's a credit
    /// balance, not a share of a weekly reset — goes in the hover tooltip rather than competing
    /// with the reset date for room on the narrow note line below the bar.
    private var creditsHelp: String {
        let tank = projection.tank
        guard tank.format == .credits else { return "" }
        let label = tank.note.map { "\($0) — " } ?? ""
        return "\(label)\(Fmt.amount(tank.used, tank)) of \(Fmt.amount(tank.limit, tank)) credits used this cycle"
    }

    private var value: String {
        switch projection.tank.format {
        case .percent, .credits: Fmt.percent(projection.tank.fill)
        case .dollars: Fmt.dollars(projection.tank.used)
        }
    }

    private var leftNote: String {
        let tank = projection.tank
        if stale { return "stale" }
        if tank.format == .dollars { return tank.limit > 0 ? "of \(Fmt.dollars(tank.limit))" : "no limit" }
        if let crosses = projection.crossesAt { return "100% at \(Fmt.clock(crosses))" }
        if let projected = projection.projectedAtReset {
            switch tank.format {
            case .percent, .credits: return "→ \(Fmt.percent(min(1, projected / max(tank.limit, 0.0001)))) at reset"
            case .dollars: return "→ \(Fmt.dollars(projected)) of \(tank.limit > 0 ? Fmt.dollars(tank.limit) : "no limit")"
            }
        }
        if tank.format == .dollars { return "of \(tank.limit > 0 ? Fmt.dollars(tank.limit) : "no limit")" }
        if let note = tank.note { return note }
        return projection.ratePerHour == nil && tank.used == 0 ? "idle" : ""
    }

    /// `$367/day · at max Dec 30 13:28`, or `$40/day → $1,200 at reset` when the pace stays under
    /// the maximum. Dollar bars only; nil until there is a pace.
    private var paceNote: String? {
        let tank = projection.tank
        guard !stale, tank.format == .dollars, let perHour = projection.ratePerHour else { return nil }
        let rate = "\(Fmt.dollars(perHour * 24))/day"
        if let crosses = projection.crossesAt { return "\(rate) · at max \(Fmt.clock(crosses))" }
        if let projected = projection.projectedAtReset { return "\(rate) → \(Fmt.dollars(projected)) at reset" }
        return rate
    }

    private var leftColor: Color {
        if projection.crossesAt != nil { return palette.red }
        if projection.tier == .amber { return palette.amber }
        return palette.dim
    }

    /// Longest first: `Sep 1 – Oct 1 11:24`, then `Sep 1 – Oct 1`, then `↺ Oct 1 11:24`.
    private var rightNoteVariants: [String] {
        let tank = projection.tank
        guard let end = tank.resetsAt else { return [""] }
        let endOnly = "↺ \(Fmt.clock(end))"
        guard let start = tank.windowStart else { return [endOnly] }
        let variants = [Fmt.window(start, end), Fmt.window(start, end, withTime: false), endOnly]
        var seen = Set<String>()
        return variants.filter { seen.insert($0).inserted }
    }

    private var windowHelp: String {
        let tank = projection.tank
        guard let end = tank.resetsAt else { return "" }
        guard let start = tank.windowStart else { return "resets \(Fmt.fullDate(end))" }
        return "window \(Fmt.fullDate(start)) – \(Fmt.fullDate(end))"
    }
}

private struct TankBar: View {
    var projection: TankProjection
    var stale: Bool
    var palette: TanksPalette

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let used = w * projection.fill
            let projected = w * (projection.projectedFill ?? projection.fill)
            let hasProjection = projected > used + S
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3 * S).fill(palette.track)
                RoundedRectangle(cornerRadius: 3 * S)
                    .fill(stale ? palette.dim2 : palette.tier(projection.tier))
                    .frame(width: max(used, projection.fill > 0 ? 3 * S : 0))
                if hasProjection {
                    // The verdict is the hatch's own colour — red once the projection crosses 100%
                    // before reset, amber when it lands close without crossing — so nothing extra
                    // has to be read off a separate mark. A fixed red tick at the right edge used to
                    // sit right where a red-crossing hatch already ended, saying the same thing
                    // twice in two hard-to-parse shapes (his 2026-09-27 correction).
                    Hatch(color: hatchColor)
                        .frame(width: projected - used)
                        .clipShape(RoundedRectangle(cornerRadius: 3 * S))
                        .offset(x: used)
                    // "Now": the one boundary the bar adds beyond the numbers already printed below
                    // it — where today's usage ends and the projection to reset begins.
                    Rectangle().fill(palette.fg.opacity(0.5)).frame(width: 1 * S, height: geo.size.height).offset(x: used)
                }
            }
        }
        .hoverTip(barHelp)
    }

    private var hatchColor: Color {
        switch projection.tier {
        case .red: palette.red
        case .amber: palette.amber
        case .green, .idle, .signedOut: palette.hatch
        }
    }

    private var barHelp: String {
        let tank = projection.tank
        var text = "\(Fmt.amount(tank.used, tank)) used"
        if let projectedFill = projection.projectedFill {
            text += " · projected \(Fmt.percent(projectedFill)) by reset"
        }
        return text
    }
}

/// 45° hatching, the "projected by reset" texture.
private struct Hatch: View {
    var color: Color

    var body: some View {
        Canvas { context, size in
            var x = -size.height
            while x < size.width + size.height {
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                context.stroke(path, with: .color(color), lineWidth: 2.5 * S)
                x += 6 * S
            }
        }
    }
}

// MARK: - Hover tips

/// The panel sits at the pop-up-menu window level, above the level AppKit draws `.help` tooltips
/// at, so a system tooltip opens hidden behind it (his report 2026-12-03: "I don't see
/// tooltips"). A view marked `.hoverTip` publishes its text and bounds while the pointer is over
/// it (or after a click, in case hover tracking misses), and the dashboard root draws the card
/// inside the panel.
struct HoverTip: Equatable {
    var text: String
    var anchor: Anchor<CGRect>
}

struct HoverTipKey: PreferenceKey {
    static let defaultValue: HoverTip? = nil
    static func reduce(value: inout HoverTip?, nextValue: () -> HoverTip?) {
        value = value ?? nextValue()
    }
}

private struct HoverTipModifier: ViewModifier {
    var text: String
    /// Off on buttons, where a click must only press the button.
    var tapToggles: Bool
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                // `TANKS_SNAPSHOT_TIP=<text>` opens the tips containing that text, for snapshots.
                if let probe = ProcessInfo.processInfo.environment["TANKS_SNAPSHOT_TIP"], !probe.isEmpty, text.contains(probe) {
                    shown = true
                }
            }
            .contentShape(Rectangle())
            .onHover { shown = $0 }
            .simultaneousGesture(TapGesture().onEnded { if tapToggles { shown.toggle() } })
            // A tip nested inside another (a bar inside its row) wins over the outer one.
            .transformAnchorPreference(key: HoverTipKey.self, value: .bounds) { value, anchor in
                if value == nil, shown, !text.isEmpty { value = HoverTip(text: text, anchor: anchor) }
            }
    }
}

extension View {
    func hoverTip(_ text: String, tapToggles: Bool = true) -> some View {
        modifier(HoverTipModifier(text: text, tapToggles: tapToggles))
    }
}

private struct HoverTipLayer: View {
    var tip: HoverTip?
    var palette: TanksPalette

    var body: some View {
        GeometryReader { proxy in
            if let tip {
                let rect = proxy[tip.anchor]
                let lines = CGFloat(tip.text.split(separator: "\n").count)
                let height = lines * 14 * S + 12 * S
                let below = rect.maxY + 4 * S + height <= proxy.size.height
                let longest = CGFloat(tip.text.split(separator: "\n").map(\.count).max() ?? 0)
                let width = longest * 6 * S + 18 * S
                let x = max(4 * S, min(rect.minX, proxy.size.width - width - 4 * S))
                Text(tip.text)
                    .font(.system(size: 11 * S, weight: .regular))
                    .foregroundStyle(palette.dim)
                    .fixedSize()
                    .padding(.horizontal, 8 * S).padding(.vertical, 6 * S)
                    // The shadow goes on the card shape alone: applied to the whole view it also
                    // blurred every glyph, which read as smeared bold text (his report 2026-12-03).
                    .background(
                        RoundedRectangle(cornerRadius: 6 * S).fill(palette.bg)
                            .shadow(color: .black.opacity(0.18), radius: 4 * S, y: 1 * S)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 6 * S).stroke(palette.line))
                    .offset(x: x, y: below ? rect.maxY + 4 * S : rect.minY - 4 * S - height)
                    .allowsHitTesting(false)
            }
        }
    }
}

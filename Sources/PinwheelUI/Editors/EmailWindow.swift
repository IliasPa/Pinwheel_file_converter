import AppKit
import Observation
import SwiftUI
import PinwheelCore

/// What Email… will do with the files: attach them as they are, make them
/// smaller to fit one email, or share them out over several emails.
struct EmailPlan: Equatable {
    struct Item: Equatable, Identifiable {
        let file: SourceFile
        let size: Int64
        var included = true

        var id: URL { file.url }
        /// Size Limit can shrink it: pictures, videos, sound, PDFs.
        var canShrink: Bool { [.image, .video, .audio, .pdf].contains(file.kind) }
        var isHEIC: Bool { file.format == .heic }
    }

    enum Choice: Equatable { case smaller, split }

    var items: [Item]
    var limit: Int64
    var asJPEG: Bool
    var choice = Choice.smaller

    /// Room left for the email's own text and the way attachments are sent.
    static let headroom = 0.95

    init(files: [SourceFile], limit: Int64, asJPEG: Bool, sizes: [URL: Int64]? = nil) {
        items = files.map { Item(file: $0, size: sizes?[$0.url] ?? FileSize.of($0.url) ?? 0) }
        self.limit = limit
        self.asJPEG = asJPEG
    }

    var included: [Item] { items.filter(\.included) }
    var total: Int64 { included.reduce(0) { $0 + $1.size } }
    var budget: Int64 { Int64(Double(limit) * Self.headroom) }

    /// A HEIC photo as a JPEG weighs about twice as much.
    func weight(_ item: Item) -> Int64 {
        asJPEG && item.isHEIC ? Int64(Double(item.size) * 1.8) : item.size
    }

    var weight: Int64 { included.reduce(0) { $0 + weight($1) } }
    var fits: Bool { weight <= budget }
    /// HEIC photos to turn into JPEG (that changes nothing anyone would miss).
    var needsJPEG: Bool { asJPEG && included.contains(where: \.isHEIC) }

    /// What can't be made smaller already takes the whole email.
    var fixedWeight: Int64 { included.filter { !$0.canShrink }.reduce(0) { $0 + weight($1) } }

    /// Each file that has to shrink, and the most it may weigh: what's left
    /// after the files that can't shrink, shared out by size.
    var targets: [URL: Int64] {
        guard !fits else { return [:] }
        let room = budget - fixedWeight
        let shrinkable = included.filter(\.canShrink)
        let total = shrinkable.reduce(0) { $0 + weight($1) }
        guard room > 0, total > 0 else { return [:] }
        var result: [URL: Int64] = [:]
        for item in shrinkable {
            result[item.id] = Int64(Double(room) * Double(weight(item)) / Double(total))
        }
        return result
    }

    /// How much of its size a file keeps (1 = all of it).
    func share(of item: Item) -> Double {
        guard let target = targets[item.id], item.size > 0 else { return 1 }
        return min(Double(target) / Double(item.size), 1)
    }

    /// Several emails, each under the limit, nothing made smaller: the
    /// biggest files first, each into the first email with room. Nil when a
    /// file is too big for an email on its own.
    var groups: [[Item]]? {
        var emails: [(items: [Item], weight: Int64)] = []
        for item in included.sorted(by: { weight($0) > weight($1) }) {
            let size = weight(item)
            guard size <= budget else { return nil }
            if let index = emails.firstIndex(where: { $0.weight + size <= budget }) {
                emails[index].items.append(item)
                emails[index].weight += size
            } else {
                emails.append(([item], size))
            }
        }
        return emails.map(\.items)
    }

    /// Why it can't be sent as chosen, or nil.
    var problem: String? {
        if included.isEmpty { return "Choose at least one file." }
        switch choice {
        case .smaller:
            if !fits && fixedWeight >= budget {
                let names = included.filter { !$0.canShrink }.map(\.file.url.lastPathComponent)
                return "\(names.joined(separator: ", ")) can't be made smaller and already take\(names.count == 1 ? "s" : "") the whole email. Leave \(names.count == 1 ? "it" : "them") out, or send in several emails."
            }
            if !fits && targets.isEmpty { return "There's no room left for the others." }
        case .split:
            if groups == nil, let big = included.first(where: { weight($0) > budget }) {
                return "\(big.file.url.lastPathComponent) is bigger than one email on its own. Leave it out, or make them smaller."
            }
        }
        return nil
    }

    /// What's given up, in words, for the kinds that shrink.
    var losses: [String] {
        guard choice == .smaller, !fits else { return [] }
        var lines: [String] = []
        let shrinking = included.filter { $0.canShrink && share(of: $0) < 1 }
        func least(_ kind: FileKind) -> Double? {
            shrinking.filter { $0.file.kind == kind }.map { share(of: $0) }.min()
        }
        if let share = least(.image) {
            lines.append(share < 0.3
                ? "Photos get fewer pixels: fine on a phone or laptop, softer when printed or zoomed in."
                : "Photos look a little softer when you zoom in.")
        }
        if let share = least(.video) {
            lines.append(share < 0.15
                ? "Videos look blurry, most of all in fast scenes, and may get a smaller picture."
                : (share < 0.4 ? "Videos lose some sharpness." : "Videos lose a little sharpness."))
        }
        if least(.audio) != nil { lines.append("Sound is a little less clear (it may become mono).") }
        if least(.pdf) != nil { lines.append("Pictures inside PDFs get blurrier; their text stays sharp.") }
        if shrinking.contains(where: { share(of: $0) < 0.08 }) {
            lines.append("Some files have to shrink a lot. Leaving them out, or several emails, keeps them as they are.")
        }
        return lines
    }

    /// The jobs to make the copies (into `folder`), or none when the files
    /// go as they are.
    func requests(into folder: URL) -> [ConversionRequest] {
        var requests: [ConversionRequest] = []
        let targets = targets
        for item in included {
            if choice == .smaller, let target = targets[item.id], target < weight(item) {
                requests.append(ConversionRequest(
                    file: item.file, action: .tool(.sizeLimit),
                    parameters: .email(EmailCopy(folder: folder, bytes: target, asJPEG: asJPEG))
                ))
            } else if asJPEG && item.isHEIC {
                requests.append(ConversionRequest(
                    file: item.file, action: .convert(.jpeg), parameters: .email(EmailCopy(folder: folder, bytes: nil, asJPEG: true))
                ))
            }
        }
        return requests
    }
}

/// Email…: a new email with the files attached. When they're too big, a
/// window says what would be given up, and lets you choose.
final class Emailer {
    /// Starts the copies' jobs; returns their batch.
    var enqueue: (_ requests: [ConversionRequest]) -> UUID = { _ in UUID() }
    /// Opens a new email with these attached (tests swap this out).
    var compose: (_ urls: [URL], _ subject: String?) -> Void = { urls, subject in
        guard let service = NSSharingService(named: .composeEmail) else { return }
        if let subject { service.subject = subject }
        service.perform(withItems: urls)
    }
    var showWindow: (_ controller: NSWindowController) -> Void = { $0.showWindow(nil) }

    private let settings: SettingsStore
    /// Emails waiting for their copies: the files in order, and which go as they are.
    private var waiting: [UUID: (files: [SourceFile], groups: [[SourceFile]]?)] = [:]

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func start(_ files: [SourceFile]) {
        let plan = EmailPlan(files: files, limit: SizeLimit.bytes(megabytes: settings.emailLimit), asJPEG: settings.emailAsJPEG)
        if plan.fits {
            send(plan)
            return
        }
        let model = EmailModel(plan: plan, settings: settings)
        model.onSend = { [weak self] plan in self?.send(plan) }
        showWindow(EmailWindowController(model: model))
    }

    /// Attaches the files, after making the copies the plan asks for.
    func send(_ plan: EmailPlan) {
        let files = plan.included.map(\.file)
        let groups = plan.choice == .split && !plan.fits ? plan.groups?.map { $0.map(\.file) } : nil
        let folder = (try? EmailCopies.newFolder()) ?? FileManager.default.temporaryDirectory
        let requests = plan.requests(into: folder)
        guard !requests.isEmpty else {
            open(files, groups: groups, copies: [:])
            return
        }
        waiting[enqueue(requests)] = (files, groups)
    }

    func owns(_ batch: UUID) -> Bool { waiting[batch] != nil }

    /// The copies are made: the email opens, with each copy in its file's place.
    func batchFinished(_ jobs: [Job]) {
        guard let batch = jobs.first?.batch, let (files, groups) = waiting.removeValue(forKey: batch) else { return }
        var copies: [URL: URL] = [:]
        var failed: [URL] = []
        for job in jobs {
            guard let original = job.request.files.first?.url else { continue }
            if let copy = job.outputs.first, job.state == .finished {
                copies[original] = copy
            } else {
                failed.append(original)
            }
        }
        let kept = files.filter { !failed.contains($0.url) }
        if !failed.isEmpty {
            let alert = NSAlert()
            alert.messageText = failed.count == 1
                ? "\(failed[0].lastPathComponent) couldn't be made small enough"
                : "\(failed.count) files couldn't be made small enough"
            alert.informativeText = kept.isEmpty ? "Nothing was attached; the progress window says why." : "The email has the others; the progress window says why."
            NSApp.activate()
            alert.runModal()
        }
        guard !kept.isEmpty else { return }
        open(kept, groups: groups?.map { $0.filter { kept.contains($0) } }.filter { !$0.isEmpty }, copies: copies)
    }

    private func open(_ files: [SourceFile], groups: [[SourceFile]]?, copies: [URL: URL]) {
        let attach = { (files: [SourceFile]) in files.map { copies[$0.url] ?? $0.url } }
        guard let groups, groups.count > 1 else {
            compose(attach(files), nil)
            return
        }
        for (index, group) in groups.enumerated() {
            compose(attach(group), "\(index + 1) of \(groups.count)")
        }
    }
}

@Observable
final class EmailModel {
    var plan: EmailPlan
    var onSend: ((EmailPlan) -> Void)?
    var onClose: (() -> Void)?
    private let settings: SettingsStore

    init(plan: EmailPlan, settings: SettingsStore) {
        self.plan = plan
        self.settings = settings
        // When files would have to shrink a lot and a few emails would do, those come first.
        if plan.groups.map({ $0.count <= 3 }) == true && plan.losses.contains(where: { $0.hasPrefix("Some files") }) {
            self.plan.choice = .split
        }
    }

    var megabytes: Double {
        get { Double(plan.limit) / 1_000_000 }
        set {
            plan.limit = SizeLimit.bytes(megabytes: newValue)
            settings.emailLimit = newValue
        }
    }

    var asJPEG: Bool {
        get { plan.asJPEG }
        set {
            plan.asJPEG = newValue
            settings.emailAsJPEG = newValue
        }
    }

    func send() {
        guard plan.problem == nil else { return }
        onSend?(plan)
        onClose?()
    }
}

struct EmailView: View {
    @Bindable var model: EmailModel

    var body: some View {
        let plan = model.plan
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Too big for one email").font(.headline)
                        Text("They're \(SizeLimit.title(bytes: plan.total)) together; an email takes about \(SizeLimit.title(bytes: plan.limit)).")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Email size", selection: $model.megabytes) {
                        ForEach(SettingsStore.emailLimits, id: \.megabytes) { limit in
                            Text("\(SizeLimit.title(megabytes: limit.megabytes)) · \(limit.hint)").tag(limit.megabytes)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("How big your email service lets an email be")
                }
                choice(.smaller, title: "Make them smaller, for one email", detail: plan.choice == .smaller ? plan.losses : ["Quality goes down only as far as needed."])
                if let groups = plan.groups, groups.count > 1 {
                    choice(.split, title: "Send them in \(groups.count) emails", detail: ["Nothing is made smaller; each email opens ready to send."])
                }
                if plan.included.contains(where: \.isHEIC) {
                    Toggle("HEIC photos as JPEG, so every computer and phone opens them", isOn: $model.asJPEG)
                }
            }
            .padding(16)
            Divider()
            List {
                ForEach($model.plan.items) { $item in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $item.included).labelsHidden()
                        Image(nsImage: NSWorkspace.shared.icon(forFile: item.file.url.path)).resizable().frame(width: 20, height: 20)
                        Text(item.file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(SizeLimit.title(bytes: item.size)).monospacedDigit().foregroundStyle(.secondary)
                        Text(after(item, in: plan))
                            .monospacedDigit()
                            .frame(width: 130, alignment: .leading)
                            .foregroundStyle(item.included ? .primary : .tertiary)
                    }
                    .font(.system(size: 12))
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            Divider()
            HStack(spacing: 10) {
                if let problem = plan.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                }
                Spacer()
                Button("Cancel") { model.onClose?() }
                    .keyboardShortcut(.cancelAction)
                Button(plan.choice == .split ? "Open \(plan.groups?.count ?? 1) Emails" : "Make Smaller and Email", action: model.send)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.problem != nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 620, minHeight: 460)
    }

    private func choice(_ choice: EmailPlan.Choice, title: String, detail: [String]) -> some View {
        Button { model.plan.choice = choice } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: model.plan.choice == choice ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(model.plan.choice == choice ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    ForEach(detail, id: \.self) { line in
                        Text(line).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(model.plan.choice == choice ? 0.07 : 0.03)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func after(_ item: EmailPlan.Item, in plan: EmailPlan) -> String {
        guard item.included else { return "Left out" }
        if plan.choice == .split || plan.fits { return plan.asJPEG && item.isHEIC ? "as JPEG" : "As it is" }
        if let target = plan.targets[item.id], target < plan.weight(item) { return "under \(SizeLimit.title(bytes: target))" }
        return item.canShrink ? "As it is" : "As it is (can't shrink)"
    }
}

final class EmailWindowController: EditorWindowController {
    init(model: EmailModel) {
        let count = model.plan.items.count
        super.init(title: count == 1 ? "Email \(model.plan.items[0].file.url.lastPathComponent)" : "Email \(count) Files",
                   size: NSSize(width: 660, height: 520), content: EmailView(model: model))
        model.onClose = { [weak self] in self?.window?.close() }
    }
}

//
//  FeedbackView.swift
//  One Kick
//
//  Anonyme Feedback-Umfrage: Wünsche, Verbesserungsvorschläge, Fehler. Beliebig oft absendbar.
//  Gespeichert in `feedback/{autoId}` OHNE User-ID/Name/E-Mail – nur Kategorie, Text, Zeitpunkt,
//  App-Version. Lesen darf nur der Entwickler-Account (Firestore-Regel).
//

import SwiftUI
import FirebaseFirestore

enum FeedbackCategory: String, CaseIterable, Identifiable {
    case wish = "wish"
    case improvement = "improvement"
    case bug = "bug"
    case other = "other"

    var id: String { rawValue }

    var title: String { LanguageManager.shared.t("feedback.cat.\(rawValue)") }

    var icon: String {
        switch self {
        case .wish:        return "sparkles"
        case .improvement: return "lightbulb.fill"
        case .bug:         return "ladybug.fill"
        case .other:       return "bubble.left.fill"
        }
    }
}

struct FeedbackView: View {
    @State private var category: FeedbackCategory = .wish
    @State private var text = ""
    @State private var isSending = false
    @State private var sentCount = 0
    @State private var showThanks = false
    @State private var errorText: String?

    private let maxLength = 2000
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { trimmed.count >= 3 && !isSending }

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        Image(systemName: "eye.slash.fill").foregroundColor(.oneKickNeon)
                        Text(LanguageManager.shared.t("feedback.anonymousHint"))
                            .font(.caption).foregroundColor(.gray)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.oneKickNeon.opacity(0.08))
                    .cornerRadius(14)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.oneKickNeon.opacity(0.25), lineWidth: 1))

                    Text(LanguageManager.shared.t("feedback.whatAbout"))
                        .font(.caption).bold().foregroundColor(.gray).textCase(.uppercase)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(FeedbackCategory.allCases) { cat in
                            Button(action: {
                                HapticManager.instance.impact(style: .light)
                                category = cat
                            }) {
                                HStack(spacing: 8) {
                                    Image(systemName: cat.icon)
                                    Text(cat.title).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .foregroundColor(category == cat ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(category == cat ? Color.oneKickNeon : Color.oneKickDarkGray)
                                .cornerRadius(12)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(LanguageManager.shared.t("feedback.yourMessage"))
                        .font(.caption).bold().foregroundColor(.gray).textCase(.uppercase)

                    ZStack(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(LanguageManager.shared.t("feedback.placeholder"))
                                .font(.subheadline).foregroundColor(.gray.opacity(0.6))
                                .padding(.horizontal, 16).padding(.vertical, 14)
                        }
                        TextEditor(text: $text)
                            .scrollContentBackground(.hidden)
                            .font(.subheadline).foregroundColor(.white)
                            .padding(10)
                            .frame(minHeight: 180)
                            .onChange(of: text) { _, new in
                                if new.count > maxLength { text = String(new.prefix(maxLength)) }
                            }
                    }
                    .background(Color.oneKickDarkGray)
                    .cornerRadius(14)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.1), lineWidth: 1))

                    HStack {
                        if let errorText {
                            Text(errorText).font(.caption).foregroundColor(.red)
                        }
                        Spacer()
                        Text("\(text.count)/\(maxLength)").font(.caption2).foregroundColor(.gray)
                    }

                    Button(action: send) {
                        HStack {
                            if isSending { ProgressView().tint(.black) }
                            Text(LanguageManager.shared.t("feedback.send")).font(.headline.bold())
                        }
                        .foregroundColor(canSend ? .black : .gray)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(canSend ? Color.oneKickNeon : Color.oneKickDarkGray)
                        .cornerRadius(15)
                    }
                    .disabled(!canSend)

                    if sentCount > 0 {
                        Text(String(format: LanguageManager.shared.t("feedback.sentCountX"), sentCount))
                            .font(.caption).foregroundColor(.oneKickNeon)
                            .frame(maxWidth: .infinity)
                    }

                    if GlobalPollViewModel.isDeveloper {
                        NavigationLink(destination: FeedbackInboxView()) {
                            HStack {
                                Image(systemName: "tray.full.fill").foregroundColor(.oneKickNeon)
                                Text(LanguageManager.shared.t("feedback.inbox")).foregroundColor(.white)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundColor(.gray)
                            }
                            .padding()
                            .background(Color.oneKickDarkGray)
                            .cornerRadius(14)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle(LanguageManager.shared.t("feedback.title"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(LanguageManager.shared.t("feedback.thanksTitle"), isPresented: $showThanks) {
            Button(LanguageManager.shared.t("general.ok"), role: .cancel) {}
        } message: {
            Text(LanguageManager.shared.t("feedback.thanksMsg"))
        }
    }

    private func send() {
        guard canSend else { return }
        HapticManager.instance.impact(style: .medium)
        isSending = true
        errorText = nil
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        // Bewusst keine userId/Name/E-Mail → anonym.
        let data: [String: Any] = [
            "category": category.rawValue,
            "text": trimmed,
            "appVersion": "\(version) (\(build))",
            "language": LanguageManager.shared.currentLanguage,
            "createdAt": FieldValue.serverTimestamp(),
        ]
        Task {
            do {
                try await Firestore.firestore().collection("feedback").addDocument(data: data)
                HapticManager.instance.notification(type: .success)
                text = ""
                sentCount += 1
                showThanks = true
            } catch {
                AppLog.error("Feedback senden fehlgeschlagen", error)
                errorText = LanguageManager.shared.t("feedback.error")
            }
            isSending = false
        }
    }
}

// MARK: - Posteingang (nur Entwickler)

struct FeedbackInboxView: View {
    struct Entry: Identifiable {
        let id: String
        let category: FeedbackCategory
        let text: String
        let appVersion: String
        let date: Date?
    }

    @State private var entries: [Entry] = []
    @State private var filter: FeedbackCategory? = nil
    @State private var isLoading = true

    private var shown: [Entry] { filter.map { f in entries.filter { $0.category == f } } ?? entries }

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()
            List {
                Picker("", selection: $filter) {
                    Text(LanguageManager.shared.t("feedback.all")).tag(FeedbackCategory?.none)
                    ForEach(FeedbackCategory.allCases) { Text($0.title).tag(FeedbackCategory?.some($0)) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if isLoading {
                    ProgressView().tint(.oneKickNeon).frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } else if shown.isEmpty {
                    Text(LanguageManager.shared.t("feedback.inboxEmpty"))
                        .font(.subheadline).foregroundColor(.gray)
                        .listRowBackground(Color.clear)
                }
                ForEach(shown) { e in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(e.category.title, systemImage: e.category.icon)
                                .font(.caption.bold()).foregroundColor(.oneKickNeon)
                            Spacer()
                            Text(e.date?.formatted(date: .abbreviated, time: .shortened) ?? "")
                                .font(.caption2).foregroundColor(.gray)
                        }
                        Text(e.text).font(.subheadline).foregroundColor(.white)
                        Text(e.appVersion).font(.caption2).foregroundColor(.gray)
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.oneKickDarkGray)
                }
            }
            .scrollContentBackground(.hidden)
            .refreshable { await load() }
        }
        .navigationTitle(LanguageManager.shared.t("feedback.inbox"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        guard let snap = try? await Firestore.firestore().collection("feedback")
            .order(by: "createdAt", descending: true).limit(to: 300).getDocuments() else { return }
        entries = snap.documents.map { doc in
            let d = doc.data()
            return Entry(id: doc.documentID,
                         category: FeedbackCategory(rawValue: d["category"] as? String ?? "") ?? .other,
                         text: d["text"] as? String ?? "",
                         appVersion: d["appVersion"] as? String ?? "",
                         date: (d["createdAt"] as? Timestamp)?.dateValue())
        }
    }
}

//
//  AllOpenTipsView.swift
//  One Kick
//
//  Übersicht über alle offenen Tipps (alle Communities) und alle laufenden Spiele.
//  Zwei Reiter: „Offene Tipps" (chronologisch, nächstes Spiel zuerst, tippbar) und
//  „Live-Spiele" (laufende Spiele mit Info-Ansicht). Geöffnet von der Startseite.
//

import SwiftUI

struct AllOpenTipsView: View {
    @ObservedObject var viewModel: StartseiteViewModel
    var onTipSaved: (() -> Void)? = nil

    @Environment(\.dismiss) var dismiss
    @ObservedObject private var lm = LanguageManager.shared

    @State private var selectedTab = 0
    @State private var showBettingPopup = false
    @State private var selectedTip: OpenTipItem?
    @State private var liveMatchForInfo: MatchData?

    var body: some View {
        ZStack {
            Color.oneKickBlack.ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    HStack {
                        Button(lm.t("action.close")) { dismiss() }
                            .foregroundColor(.oneKickNeon)
                        Spacer()
                    }
                    Text(lm.t("home.allOpenTips"))
                        .font(.headline).bold()
                        .foregroundColor(.white)
                }
                .padding(.horizontal).padding(.top, 14).padding(.bottom, 16)

                Picker("", selection: $selectedTab) {
                    Text(lm.t("openTips.tabOpen")).tag(0)
                    Text(lm.t("openTips.tabLive")).tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.bottom, 12)

                if selectedTab == 0 {
                    openTipsList
                } else {
                    liveList
                }
            }

            if showBettingPopup, let tip = selectedTip {
                BettingPopupView(
                    isPresented: $showBettingPopup,
                    match: tip.match,
                    communityId: tip.community.id ?? "",
                    odds: viewModel.odds[tip.match.fixture.id],
                    onSaved: { onTipSaved?() }
                )
                .zIndex(2)
            }
        }
        .sheet(item: $liveMatchForInfo) { LiveMatchView(match: $0) }
    }

    // MARK: - Offene Tipps (alle Communities, nächstes Spiel zuerst)

    @ViewBuilder
    private var openTipsList: some View {
        if viewModel.allOpenTips.isEmpty {
            emptyState(icon: "checkmark.circle.fill", text: lm.t("openTips.noOpen"))
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(viewModel.allOpenTips) { tip in
                        OpenGameCard(
                            tip: tip,
                            odds: viewModel.odds[tip.match.fixture.id],
                            onTap: {
                                HapticManager.instance.impact(style: .light)
                                selectedTip = tip
                                showBettingPopup = true
                            },
                            onInfo: { liveMatchForInfo = tip.match }
                        )
                    }
                }
                .padding(.horizontal).padding(.bottom, 40)
            }
        }
    }

    // MARK: - Live-Spiele

    @ViewBuilder
    private var liveList: some View {
        if viewModel.liveMatches.isEmpty {
            emptyState(icon: "sportscourt", text: lm.t("openTips.noLive"))
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(viewModel.liveMatches, id: \.fixture.id) { match in
                        ApiMatchRow(
                            match: match,
                            showLeague: true,
                            onLiveInfo: { liveMatchForInfo = match },
                            infoOnly: true
                        )
                    }
                }
                .padding(.horizontal).padding(.bottom, 40)
            }
        }
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: icon).font(.system(size: 40)).foregroundColor(.gray)
            Text(text)
                .font(.subheadline).foregroundColor(.gray)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32)
    }
}

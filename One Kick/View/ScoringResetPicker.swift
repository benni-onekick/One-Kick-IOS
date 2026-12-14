//
//  ScoringResetPicker.swift
//  One Kick
//
//  Auswahl, wann die Wertung neu startet: jedes Jahr an einem Tag (Standard 1.8.), einmalig an einem Datum
//  oder nie automatisch. Beim Gründen einer Community und in den Admin-Einstellungen.
//

import SwiftUI

struct ScoringResetPicker: View {
    @Binding var setting: ScoringResetSetting
    private let lm = LanguageManager.shared

    private var monthNames: [String] {
        let df = DateFormatter()
        df.locale = Locale(identifier: lm.currentLanguage)
        return df.standaloneMonthSymbols
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $setting.mode) {
                Text(lm.t("reset.yearly")).tag(ScoringResetSetting.Mode.yearly)
                Text(lm.t("reset.date")).tag(ScoringResetSetting.Mode.date)
                Text(lm.t("reset.never")).tag(ScoringResetSetting.Mode.never)
            }
            .pickerStyle(.segmented)

            switch setting.mode {
            case .yearly:
                HStack {
                    Text(lm.t("reset.yearlyOn")).foregroundColor(.white)
                    Spacer()
                    Picker("", selection: $setting.day) {
                        ForEach(1...31, id: \.self) { Text("\($0).").tag($0) }
                    }
                    .tint(.oneKickNeon)
                    Picker("", selection: $setting.month) {
                        ForEach(1...12, id: \.self) { Text(monthNames[$0 - 1]).tag($0) }
                    }
                    .tint(.oneKickNeon)
                }
                .font(.subheadline)
            case .date:
                DatePicker(lm.t("reset.dateOn"), selection: $setting.date,
                           in: Date()..., displayedComponents: .date)
                    .foregroundColor(.white).tint(.oneKickNeon)
                    .font(.subheadline)
            case .never:
                EmptyView()
            }

            Text(lm.t("reset.desc.\(setting.mode.rawValue)"))
                .font(.caption).foregroundColor(.gray)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: setting.day) { _, d in setting.day = min(d, maxDay(setting.month)) }
        .onChange(of: setting.month) { _, m in setting.day = min(setting.day, maxDay(m)) }
    }

    private func maxDay(_ month: Int) -> Int { [4, 6, 9, 11].contains(month) ? 30 : (month == 2 ? 28 : 31) }
}

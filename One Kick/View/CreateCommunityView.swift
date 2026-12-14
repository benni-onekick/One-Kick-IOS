//
//  CreateCommunityView.swift
//  One Kick
//

import SwiftUI
import PhotosUI

struct CreateCommunityView: View {
    var onDismiss: () -> Void
    var onCreate: (CommunityModel) -> Void

    @State private var groupName: String = ""
    @State private var groupStake: String = ""
    @State private var selectedLeagues: Set<String> = []
    /// Bonus-Kategorien pro Wettbewerb (nur die zum Wettbewerb passenden, siehe `bonusCategoriesForLeague`).
    @State private var bonusPerLeague: [String: Set<String>] = [:]
    @State private var teamFilter: [String: [Int]] = [:]
    @State private var resetSetting = ScoringResetSetting()
    @State private var teamFilterLeague: TeamFilterTarget? = nil

    @State private var showLeagueSelection = false
    @State private var showBonusSelection = false

    @State private var communityLogo: UIImage?
    @State private var cropItem: CropItem? = nil
    @State private var showImageSourceDialog = false
    @State private var showCamera = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false

    // PHPickerViewController state
    @State private var selectedPhotoItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Color.oneKickBlack.ignoresSafeArea()

                CreateCommunityForm(
                    groupName: $groupName,
                    groupStake: $groupStake,
                    selectedLeagues: $selectedLeagues,
                    selectedBonusCategories: .constant(Set(selectedLeagues.flatMap { bonusCategories(for: $0) })),
                    teamFilter: $teamFilter,
                    communityLogo: $communityLogo,
                    resetSetting: $resetSetting,
                    onLogoTap: { showImageSourceDialog = true },
                    onLeaguesTap: { showLeagueSelection = true },
                    onBonusCategoriesTap: { showBonusSelection = true },
                    onTeamFilterTap: { teamFilterLeague = TeamFilterTarget(leagueName: $0) }
                )

                // Fester Button am unteren Rand – bleibt hinter der Tastatur statt mit hochzurutschen
                VStack(spacing: 0) {
                    Button(action: createCommunity) {
                        Text(LanguageManager.shared.t("createCom.found"))
                            .font(.headline).bold()
                            .foregroundColor(canCreate ? .black : .gray)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(canCreate ? Color.oneKickNeon : Color.oneKickDarkGray)
                            .cornerRadius(15)
                            .overlay(
                                RoundedRectangle(cornerRadius: 15)
                                    .stroke(Color.white.opacity(canCreate ? 0 : 0.08), lineWidth: 1)
                            )
                    }
                    .disabled(!canCreate)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                    .shadow(color: canCreate ? Color.oneKickNeon.opacity(0.3) : .clear, radius: 20, x: 0, y: 10)
                    .background(Color.oneKickBlack)
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
            }
            .navigationTitle(LanguageManager.shared.t("onboarding.create"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(LanguageManager.shared.t("action.cancel")) { onDismiss() }.foregroundColor(.white)
                }
            }
            .confirmationDialog("Logo auswählen", isPresented: $showImageSourceDialog) {
                Button(LanguageManager.shared.t("photo.takePhoto")) { showCamera = true }
                Button(LanguageManager.shared.t("photo.choosePhoto")) { showPhotoPicker = true }
                Button(LanguageManager.shared.t("photo.useFile")) { showFileImporter = true }
                Button(LanguageManager.shared.t("action.cancel"), role: .cancel) { }
            }
            .fullScreenCover(isPresented: $showCamera) {
                ImagePicker(selectedImage: $communityLogo, sourceType: .camera).ignoresSafeArea()
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotoItem,
                matching: .images
            )
            .onChange(of: selectedPhotoItem) { _, newItem in
                Task {
                    if let data = try? await newItem?.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await MainActor.run { cropItem = CropItem(image: image) }
                    }
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
                handleFileImport(result: result)
            }
            .fullScreenCover(item: $cropItem) { item in
                ImageCropView(
                    image: item.image,
                    onCancel: { cropItem = nil },
                    onCrop: { cropped in
                        cropItem = nil
                        communityLogo = cropped
                    }
                )
            }
            .sheet(isPresented: $showLeagueSelection) {
                LeagueSelectionSheet(selectedLeagues: $selectedLeagues)
            }
            .sheet(isPresented: $showBonusSelection) {
                CreateBonusPerLeagueSheet(leagues: selectedLeagues, bonusPerLeague: $bonusPerLeague)
            }
            .sheet(item: $teamFilterLeague) { target in
                TeamFilterSheet(leagueName: target.leagueName,
                                selectedTeamIds: teamFilter[target.leagueName] ?? []) { ids in
                    teamFilter[target.leagueName] = ids.isEmpty ? nil : ids
                }
            }
        }
    }

    var canCreate: Bool {
        groupName.trimmingCharacters(in: .whitespaces).count >= 2 && !selectedLeagues.isEmpty
    }

    func createCommunity() {
        HapticManager.instance.notification(type: .success)
        // Globaler Fallback (für später hinzugefügte Wettbewerbe): alle außer WM-Gruppenphase.
        let globalFallback = Array(Set(allBonusCategories).subtracting(wmGroupCategories))
        // Pro Wettbewerb immer explizit speichern (leer = bewusst keine Kategorie).
        var perLeague: [String: [String]] = [:]
        for league in selectedLeagues {
            let cats = bonusCategories(for: league)
            perLeague[league] = cats.isEmpty ? [noBonusCategoriesMarker] : Array(cats)
        }
        // Nur Filter für tatsächlich gewählte Wettbewerbe übernehmen (abgewählte nachträglich verwerfen).
        let filter = teamFilter.filter { selectedLeagues.contains($0.key) && !$0.value.isEmpty }
        var newCommunity = CommunityModel(
            name: groupName,
            activeLeagues: selectedLeagues,
            activeBonusCategories: globalFallback,
            activeBonusCategoriesPerLeague: perLeague,
            teamFilter: filter.isEmpty ? nil : filter
        )
        resetSetting.apply(to: &newCommunity)
        onCreate(newCommunity)
    }

    /// Gewählte Kategorien eines Wettbewerbs; ohne eigene Auswahl der Standard (alle passenden außer WM-Gruppen).
    private func bonusCategories(for league: String) -> Set<String> {
        bonusPerLeague[league] ?? CreateBonusPerLeagueSheet.defaultCategories(for: league)
    }

    func handleFileImport(result: Result<[URL], Error>) {
        if case .success(let urls) = result, let url = urls.first, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                cropItem = CropItem(image: image)
            }
        }
    }
}

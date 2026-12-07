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
    @State private var selectedBonusCategories: Set<String> = []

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
                    selectedBonusCategories: $selectedBonusCategories,
                    communityLogo: $communityLogo,
                    onLogoTap: { showImageSourceDialog = true },
                    onLeaguesTap: { showLeagueSelection = true },
                    onBonusCategoriesTap: { showBonusSelection = true }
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
                BonusCategorySelectionSheet(selected: $selectedBonusCategories)
            }
        }
    }

    var canCreate: Bool {
        groupName.trimmingCharacters(in: .whitespaces).count >= 2 && !selectedLeagues.isEmpty
    }

    func createCommunity() {
        HapticManager.instance.notification(type: .success)
        // Default: alle Bonus-Kategorien AUSSER WM-Gruppenphase (die muss der Admin bewusst aktivieren).
        let bonusCategories: [String] = selectedBonusCategories.isEmpty
            ? Array(Set(allBonusCategories).subtracting(wmGroupCategories))
            : Array(selectedBonusCategories)
        let newCommunity = CommunityModel(
            name: groupName,
            activeLeagues: selectedLeagues,
            activeBonusCategories: bonusCategories
        )
        onCreate(newCommunity)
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

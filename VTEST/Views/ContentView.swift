import AVFoundation
import PhotosUI
import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: ContentViewModel
    @ObservedObject private var lifecycle = AppSecurityManager.shared
    @Environment(\.isSceneCaptured) private var captured

    var body: some View {
        ZStack {
            if captured {
                ContentUnavailableView("Screen capture active", systemImage: "eye.slash", description: Text("Stop recording or mirroring to use your vault."))
            } else if lifecycle.isBlocked {
                AccessLayout(title: "Vault unavailable", subtitle: "This device shows signs of a jailbreak. Access to your vault is blocked.") {
                    VaultHelpButton()
                }
            } else if !lifecycle.isLocked {
                if viewModel.showingSetupCompletion {
                    VaultReadyView(open: viewModel.finishSetup)
                } else {
                    VaultLibrary(viewModel: viewModel)
                }
            } else {
                switch viewModel.state {
                case .checking: ProgressView("Checking vault…").progressViewStyle(PetalProgressStyle(size: 88))
                case .new: SetupView(viewModel: viewModel)
                case .locked: LoginView(viewModel: viewModel)
                case .unavailable:
                    AccessLayout(title: "Vault unavailable", subtitle: "Your files or keys may be inaccessible. Unlock your device and try again before considering a reset.") {
                        Button("Try Again") { Task { await viewModel.checkVault() } }.controlSize(.large).buttonStyle(.bordered)
                        VaultHelpButton()
                        ResetVaultButton(viewModel: viewModel)
                    }
                }
            }
        }
        .id(lifecycle.presentationID)
        .onChange(of: captured, initial: true) { _, value in lifecycle.captureChanged(value) }
        .task { if viewModel.state == .checking { await viewModel.checkVault() } }
        .alert("Vault", isPresented: Binding(get: { viewModel.message != nil }, set: { if !$0 { viewModel.message = nil } })) {
            Button("OK") { viewModel.message = nil }
        } message: { Text(viewModel.message ?? "") }
    }
}

private struct VaultLibrary: View {
    @ObservedObject var viewModel: ContentViewModel
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var showingPicker = false
    @State private var openingFile = false
    @State private var showingCamera = false
    @State private var showingSettings = false
    @State private var selectedFile: ContentViewModel.AuthorizedFile?
    @State private var pendingDeletion: SecureFile?
    @State private var filter = LibraryFilter.all
    @State private var order = LibraryOrder.newest
    @Environment(\.horizontalSizeClass) private var widthClass

    private var viewing: Bool { openingFile || selectedFile != nil }

    // Keep authorizations, sheets and the viewer outside the adaptive navigation
    // hierarchy. Resizing or folding must never create a second media reader.
    var body: some View {
        #if targetEnvironment(macCatalyst)
        // Catalyst sheets transfer key status to a different window. Keep
        // private routes in the vault window so real focus loss still locks.
        if let flow = viewModel.transfer {
            TransferView(flow: flow, close: viewModel.endTransfer)
        } else if showingSettings {
            VaultSettings(viewModel: viewModel) { showingSettings = false }
        } else {
            library
        }
        #else
        library
            .sheet(isPresented: $showingSettings) {
                VaultSettings(viewModel: viewModel) { showingSettings = false }
            }
            .sheet(item: Binding(get: { viewModel.transfer }, set: { if $0 == nil { viewModel.endTransfer() } })) { flow in
                TransferView(flow: flow, close: viewModel.endTransfer)
            }
        #endif
    }

    private var library: some View {
        libraryLayout
            .disabled(viewing)
            .overlay {
                if let progress = viewModel.savingProgress {
                    ProgressView(value: progress.fraction) { Text(progress.label) }
                        .progressViewStyle(PetalProgressStyle())
                        .privacySensitive().padding(24)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        .shadow(color: .black.opacity(0.1), radius: 12)
                }
            }
            .allowsHitTesting(!viewing)
            .accessibilityHidden(viewing)
            .overlay {
                if let selectedFile {
                    SecureMediaViewer(authorization: selectedFile) { self.selectedFile = nil }
                } else if openingFile {
                    PrivacyShield().ignoresSafeArea().accessibilityLabel("Opening item…")
                }
            }
            .statusBarHidden(viewing)
            .photosPicker(isPresented: $showingPicker, selection: $selectedItems,
                          matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: showingPicker) { _, visible in
                AppSecurityManager.shared.setPhotosPickerPresented(visible)
            }
            .fullScreenCover(isPresented: $showingCamera) {
                CameraView(viewModel: viewModel) { media in
                    filter = .all
                    showingCamera = false
                    Task { await viewModel.saveFromCamera(media) }
                }
            }
            .task(id: selectedItems) {
                guard !selectedItems.isEmpty else { return }
                do { try await AppSecurityManager.shared.waitForActivation() } catch { return }
                filter = .all
                await viewModel.saveFromPhotoLibrary(selectedItems)
                selectedItems = []
            }
            .alert("Delete from vault?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), presenting: pendingDeletion) { file in
                Button("Delete", role: .destructive) { viewModel.deleteFile(file) }
                Button("Cancel", role: .cancel) {}
            } message: { file in
                let date = file.creationDate.formatted(date: .abbreviated, time: .standard)
                let size = Int64(file.bytes).formatted(.byteCount(style: .file))
                Text("Permanently delete the \(size) item added \(date) from this vault? Originals, backups and other copies will remain.", comment: "Confirmation for a single deletion. File size and date including seconds.")
            }
            .onChange(of: filter) { AppSecurityManager.shared.recordActivity() }
            .onChange(of: order) { AppSecurityManager.shared.recordActivity() }
    }

    // Keep privacy redaction inside the columns. Applying it to the navigation
    // container itself can leave UIKit with an empty navigation hierarchy.
    @ViewBuilder
    private var libraryLayout: some View {
        if widthClass == .regular {
            NavigationSplitView {
                LibrarySidebar(files: viewModel.secureFiles, filter: $filter, order: $order)
                    .privacySensitive()
                    .disabled(viewModel.isLoading)
                    .navigationTitle("My Vault")
            } detail: {
                column(filtered: true)
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationStack {
                column(filtered: false)
            }
        }
    }

    private func column(filtered: Bool) -> some View {
        libraryList(filtered: filtered)
            #if targetEnvironment(macCatalyst)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let notice = viewModel.importNotice {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).accessibilityHidden(true)
                        Text(notice).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("OK") {
                            viewModel.importNotice = nil
                            AppSecurityManager.shared.recordActivity()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding()
                    .background(.bar)
                }
            }
            #endif
            .privacySensitive()
            .navigationTitle(Text(filtered ? filter.title : "My Vault"))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) { libraryActions }
            }
    }

    @ViewBuilder
    private var libraryActions: some View {
        Button("Settings", systemImage: "gearshape") {
            guard !viewing, AppSecurityManager.shared.recordActivity() else { return }
            showingSettings = true
        }
        .disabled(viewModel.isLoading)
        .keyboardShortcut(",", modifiers: .command)
        Button("Lock Vault", systemImage: "lock.fill", action: viewModel.lock)
            .keyboardShortcut("l", modifiers: [.command, .shift])
    }

    private func libraryList(filtered: Bool) -> some View {
        List {
            Section {
                if viewModel.secureFiles.isEmpty && viewModel.isLoading {
                    ProgressView().progressViewStyle(PetalProgressStyle()).frame(maxWidth: .infinity, minHeight: 100)
                } else if viewModel.secureFiles.isEmpty {
                    VStack(spacing: 14) {
                        VaultFlower().frame(width: 132, height: 132)
                        Text("Your vault is empty", comment: "Headline before the first import").font(.title2.bold())
                        Text("Add a photo or video to keep an encrypted copy on this device.", comment: "Empty library instructions")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Button("Import from Photos", systemImage: "photo.badge.plus") {
                    guard !viewing, AppSecurityManager.shared.recordActivity() else { return }
                    showingPicker = true
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                if AVCaptureDevice.default(for: .video) != nil {
                    Button("Use Camera", systemImage: "camera", action: requestCamera)
                }
                Button(action: {
                    guard !viewing else { return }
                    filter = .all
                    viewModel.beginTransfer()
                }) {
                    Label {
                        Text("Transfer & Backup", comment: "Open nearby copying and encrypted backups from the library.")
                    } icon: { Image(systemName: "arrow.left.arrow.right.circle") }
                }
                .accessibilityIdentifier("library.transfer")
            } footer: {
                Text("Originals stay in Photos. Vault backups are manual.", comment: "Library footer describing originals and explicit backup.")
            }
            if !viewModel.secureFiles.isEmpty {
                let files = order.apply(to: filter.items(in: viewModel.secureFiles))
                Section {
                    if !filtered { LibraryFilterControl(selection: $filter) }
                    if files.isEmpty {
                        VStack(spacing: 8) {
                            if filter == .photos {
                                Text("No photos", comment: "Empty photos filter in the vault")
                            } else {
                                Text("No videos", comment: "Empty videos filter in the vault")
                            }
                            Button("Show All Items") { filter = .all }
                                .buttonStyle(.bordered)
                                .controlSize(.large)
                        }
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                    }
                    ForEach(files) { file in
                        SecureFileRow(file: file) {
                            guard !viewing else { return }
                            openingFile = true
                            Task {
                                selectedFile = await viewModel.authorizeViewing(file)
                                openingFile = false
                            }
                        }
                        .contextMenu { deleteButton(for: file) }
                        .swipeActions(allowsFullSwipe: false) { deleteButton(for: file) }
                    }
                } header: {
                    HStack {
                        Text("Library (\(files.count))", comment: "Section header with vault item count")
                        Spacer()
                        if !filtered, files.count > 1 {
                            Menu {
                                LibraryOrderPicker(order: $order)
                            } label: {
                                Label {
                                    Text("Sort by", comment: "Vault library sort menu")
                                } icon: {
                                    Image(systemName: "arrow.up.arrow.down")
                                }
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                            }
                        }
                    }
                }
            }
        }
        .disabled(viewModel.isLoading)
        .refreshable { await viewModel.refresh() }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { AppSecurityManager.shared.recordActivity() }
        }
    }

    private func deleteButton(for file: SecureFile) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) {
            guard !viewing, AppSecurityManager.shared.recordActivity() else { return }
            pendingDeletion = file
        }
    }

    private func requestCamera() {
        let lifecycle = AppSecurityManager.shared
        guard !viewing, lifecycle.recordActivity() else { return }
        let request = lifecycle.presentationID
        Task {
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await lifecycle.withSystemPrompt {
                    await AVCaptureDevice.requestAccess(for: .video)
                }
            }
            do { try await lifecycle.waitForActivation() } catch { return }
            guard request == lifecycle.presentationID, !viewing, lifecycle.recordActivity() else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                #if targetEnvironment(macCatalyst)
                viewModel.message = String(localized: "Allow camera access in System Settings to take a photo or video.", comment: "Mac camera access denied")
                #else
                viewModel.message = String(localized: "Allow camera access in Settings to take a photo or video.", comment: "Camera denied")
                #endif
                return
            }
            showingCamera = true
        }
    }
}

enum LibraryFilter: Hashable {
    case all, photos, videos

    func items(in files: [SecureFile]) -> [SecureFile] {
        switch self {
        case .all: files
        case .photos: files.filter { $0.fileType == .image }
        case .videos: files.filter { $0.fileType == .video }
        }
    }
}

private struct LibraryFilterControl: View {
    @Binding var selection: LibraryFilter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let picker = Picker("Media type", selection: $selection) {
            Text("All", comment: "Library filter including all media").tag(LibraryFilter.all)
            Text("Photos", comment: "Library filter showing still images").tag(LibraryFilter.photos)
            Text("Videos", comment: "Library filter showing videos").tag(LibraryFilter.videos)
        }
        Group {
            if typeSize.isAccessibilitySize {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented)
            }
        }
    }
}

private struct VaultSettings: View {
    @ObservedObject private var lifecycle = AppSecurityManager.shared
    @ObservedObject var viewModel: ContentViewModel
    let close: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        ChangePasswordView(viewModel: viewModel)
                    } label: { Label("Change Password", systemImage: "key") }
                    NavigationLink {
                        AutoLockSettings(preferences: Binding(get: { lifecycle.autoLock }, set: { lifecycle.updateAutoLock($0) }))
                            .onAppear { lifecycle.recordActivity() }
                    } label: {
                        LabeledContent {
                            lifecycle.autoLock.vault.label
                        } label: {
                            Label("Auto-Lock", systemImage: "timer")
                        }
                    }
                    .accessibilityIdentifier("settings.autoLock")
                }
                Section {
                    NavigationLink {
                        VaultHelp()
                    } label: { Label("Help & Privacy", systemImage: "questionmark.circle") }
                    NavigationLink {
                        VaultPrivacyPolicy()
                    } label: { Label("Privacy Policy", systemImage: "hand.raised") }
                }
                Section {
                    ResetVaultButton(viewModel: viewModel)
                } footer: {
                    #if targetEnvironment(macCatalyst)
                    Text("Changing your fingerprints or losing access to this Mac can permanently lock you out. Make a backup first in Transfer & Backup.", comment: "Settings warning about hardware-bound keys on Mac")
                    #else
                    Text("Changing enrolled biometrics or removing your passcode can permanently lock you out. Make a backup first in Transfer & Backup.", comment: "Settings warning about device-bound keys")
                    #endif
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
            }
            .disabled(viewModel.isLoading)
            .interactiveDismissDisabled(viewModel.isLoading)
        }
    }
}

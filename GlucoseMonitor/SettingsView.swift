import SwiftUI

// MARK: - Backend preset

private enum BackendPreset: String, CaseIterable, Identifiable {
    #if DEBUG
    case local
    #endif
    case remote
    var id: String { rawValue }
    var title: String {
        switch self {
        #if DEBUG
        case .local: return "Local"
        #endif
        case .remote: return "Remote"
        }
    }
    var url: String {
        switch self {
        #if DEBUG
        case .local: return GlucoseMonitorAPI.localBackendURL()
        #endif
        case .remote: return GlucoseMonitorAPI.defaultBackendBaseURL
        }
    }
}

private enum DataSourceKind: String, CaseIterable, Identifiable {
    case libre
    case nightscout
    var id: String { rawValue }
    var title: String {
        switch self {
        case .libre: return "LibreLinkUp"
        case .nightscout: return "Nightscout"
        }
    }
}

// MARK: - Native-style row

private struct SettingsIconRow: View {
    let icon: String
    let color: Color
    let title: String
    var value: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
            Spacer(minLength: 8)
            if let value, !value.isEmpty {
                Text(value)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - Hub

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    /// Bumped by the tab container when Settings is opened, to scroll back to the top.
    var scrollTopTick: Int = 0

    private static let topId = "settingsTop"

    @State private var backendSummary = "Remote"
    @State private var dataSourceSummary = "LibreLinkUp"
    @State private var glucoseUnit = "mmol/L"
    @State private var insulinSummary = ""
    @State private var cobSettings = BackendAPI.COBSettings(
        isf: 2.5, carbHalfLife: 60, maxCOBDuration: 240, bodyWeightKg: nil
    )
    @State private var targetText = ""
    @State private var rescueText = ""
    @State private var saveError: String?
    @State private var isSavingCalculations = false
    /// What was last loaded or saved; Save is off while the screen still matches it.
    @State private var savedSnapshot: String?
    /// True once a settings fetch has succeeded for the signed-in user. Until then `cobSettings`
    /// holds the placeholder above, so Save stays off.
    @State private var settingsLoaded = false
    @State private var settingsLoadFailed = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    Section {
                        NavigationLink {
                            BackendSettingsDetailView(onChange: refreshSummaries)
                                .reservesTabBarSpace()
                        } label: {
                            SettingsIconRow(
                                icon: "server.rack",
                                color: .blue,
                                title: "Backend",
                                value: backendSummary
                            )
                        }
                        .id(Self.topId)
                    }

                    Section {
                        NavigationLink {
                            DataSourceSettingsDetailView(onChange: refreshSummaries)
                                .reservesTabBarSpace()
                        } label: {
                            SettingsIconRow(
                                icon: "waveform.path.ecg",
                                color: .red,
                                title: "Data Source",
                                value: dataSourceSummary
                            )
                        }
                    }

                    if appState.isAuthenticated {
                        Section("User Settings") {
                            Picker("Glucose Units", selection: $glucoseUnit) {
                                Text("mmol/L").tag("mmol/L")
                                Text("mg/dL").tag("mg/dL")
                            }
                            .onChange(of: glucoseUnit) { newValue in
                                GlucoseMonitorAPI.sharedDefaults().set(
                                    newValue,
                                    forKey: GlucoseMonitorAPI.StorageKey.glucoseDisplayUnit
                                )
                                appState.setPreferredGlucoseUnit(newValue)
                                // Re-show the stored target in the new unit; a reformat alone isn't an edit.
                                let wasClean = currentSnapshot == savedSnapshot
                                syncTargetFields()
                                if wasClean { savedSnapshot = currentSnapshot }
                            }

                            SettingsNumericRow(
                                label: "Body Weight",
                                subtitle: "kg * used for glucose model calibration",
                                placeholder: "70",
                                value: bodyWeightBinding,
                                fractionDigits: 0...1
                            )

                            SettingsTextRow(
                                label: "Target Glucose",
                                placeholder: targetPlaceholder,
                                text: $targetText,
                                keyboard: .decimalPad
                            )
                            if let message = targetError {
                                Text(message).font(.footnote).foregroundStyle(.red)
                            }
                            SettingsTextRow(
                                label: "Rescue Carbs",
                                placeholder: "\(TargetGlucoseInput.defaultRescueCarbs)",
                                text: $rescueText,
                                keyboard: .numberPad
                            )
                            if let message = rescueError {
                                Text(message).font(.footnote).foregroundStyle(.red)
                            }

                            NavigationLink {
                                InsulinPreferencesDetailView(onChange: refreshSummaries)
                                    .reservesTabBarSpace()
                            } label: {
                                SettingsIconRow(
                                    icon: "syringe.fill",
                                    color: .orange,
                                    title: "Insulin Preferences",
                                    value: insulinSummary
                                )
                            }
                        }

                        Section("Breakfast · 05:00 – 11:00") {
                            SettingsNumericRow(
                                label: "ISF",
                                subtitle: "mmol/L per unit",
                                placeholder: "2.5",
                                value: isfBreakfastBinding,
                                fractionDigits: 1...2
                            )
                            SettingsOptionalNumericRow(
                                label: "Carb coefficient",
                                subtitle: "mmol/L per 10 g",
                                placeholder: "Not set",
                                value: csfBreakfastBinding,
                                fractionDigits: 1...2
                            )
                            SettingsReadOnlyRow(
                                label: "Carb ratio",
                                subtitle: "grams per unit",
                                text: ratioDisplay(csf: cobSettings.csfBreakfast, windowIsf: cobSettings.isfBreakfast).text,
                                warning: ratioDisplay(csf: cobSettings.csfBreakfast, windowIsf: cobSettings.isfBreakfast).outsideEnvelope
                            )
                        }

                        Section("Lunch · 11:00 – 16:00") {
                            SettingsNumericRow(
                                label: "ISF",
                                subtitle: "mmol/L per unit",
                                placeholder: "2.5",
                                value: isfLunchBinding,
                                fractionDigits: 1...2
                            )
                            SettingsOptionalNumericRow(
                                label: "Carb coefficient",
                                subtitle: "mmol/L per 10 g",
                                placeholder: "Not set",
                                value: csfLunchBinding,
                                fractionDigits: 1...2
                            )
                            SettingsReadOnlyRow(
                                label: "Carb ratio",
                                subtitle: "grams per unit",
                                text: ratioDisplay(csf: cobSettings.csfLunch, windowIsf: cobSettings.isfLunch).text,
                                warning: ratioDisplay(csf: cobSettings.csfLunch, windowIsf: cobSettings.isfLunch).outsideEnvelope
                            )
                        }

                        Section("Dinner · 16:00 – 22:00") {
                            SettingsNumericRow(
                                label: "ISF",
                                subtitle: "mmol/L per unit",
                                placeholder: "2.5",
                                value: isfDinnerBinding,
                                fractionDigits: 1...2
                            )
                            SettingsOptionalNumericRow(
                                label: "Carb coefficient",
                                subtitle: "mmol/L per 10 g",
                                placeholder: "Not set",
                                value: csfDinnerBinding,
                                fractionDigits: 1...2
                            )
                            SettingsReadOnlyRow(
                                label: "Carb ratio",
                                subtitle: "grams per unit",
                                text: ratioDisplay(csf: cobSettings.csfDinner, windowIsf: cobSettings.isfDinner).text,
                                warning: ratioDisplay(csf: cobSettings.csfDinner, windowIsf: cobSettings.isfDinner).outsideEnvelope
                            )
                        }

                        Section("Night · 22:00 – 05:00") {
                            SettingsNumericRow(
                                label: "ISF",
                                subtitle: "mmol/L per unit",
                                placeholder: "2.5",
                                value: isfNightBinding,
                                fractionDigits: 1...2
                            )
                            SettingsOptionalNumericRow(
                                label: "Carb coefficient",
                                subtitle: "mmol/L per 10 g",
                                placeholder: "Not set",
                                value: csfNightBinding,
                                fractionDigits: 1...2
                            )
                            SettingsReadOnlyRow(
                                label: "Carb ratio",
                                subtitle: "grams per unit",
                                text: ratioDisplay(csf: cobSettings.csfNight, windowIsf: cobSettings.isfNight).text,
                                warning: ratioDisplay(csf: cobSettings.csfNight, windowIsf: cobSettings.isfNight).outsideEnvelope
                            )
                        }

                        Section {
                            Button {
                                Task { await saveCalculationSettings() }
                            } label: {
                                Text("Save").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                            .disabled(!CalculationSettingsSaveRule.canSave(
                                settingsLoaded: settingsLoaded,
                                isSaving: isSavingCalculations,
                                targetError: targetError,
                                rescueError: rescueError,
                                hasChanges: currentSnapshot != savedSnapshot
                            ))

                            if CalculationSettingsSaveRule.showsLoadFailure(
                                settingsLoaded: settingsLoaded, lastLoadFailed: settingsLoadFailed
                            ) {
                                Text(CalculationSettingsSaveRule.loadFailedMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                Button("Retry") {
                                    Task { await loadCalculationSettings() }
                                }
                            }

                            Button(role: .destructive) {
                                Task { await appState.logout() }
                            } label: {
                                Text("Sign Out").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                        }
                    }
                }
                .dismissKeyboardOnInteraction()
                .reservesTabBarSpace()
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.large)
                .onAppear(perform: refreshSummaries)
                .refreshable {
                    if appState.isAuthenticated {
                        await loadCalculationSettings()
                    }
                }
                .task(id: appState.isAuthenticated) {
                    if appState.isAuthenticated {
                        await loadCalculationSettings()
                    } else {
                        // Values loaded for a previous sign-in must not be saved into the next account.
                        settingsLoaded = false
                        settingsLoadFailed = false
                    }
                }
                .alert(
                    "Couldn't save settings",
                    isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(saveError ?? "")
                }
                // Tab opened: jump to the top without a vertical scroll animation.
                .onChange(of: scrollTopTick) { _ in
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { proxy.scrollTo(Self.topId, anchor: .top) }
                }
            }
        }
    }

    /// Carb coefficient for the breakfast window; a window with none shows an empty field until typed.
    private var csfBreakfastBinding: Binding<Double?> {
        Binding(
            get: { cobSettings.csfBreakfast },
            set: { cobSettings.csfBreakfast = $0.map { min(max($0, 0.2), 10) } }
        )
    }

    /// Carb coefficient for the lunch window; a window with none shows an empty field until typed.
    private var csfLunchBinding: Binding<Double?> {
        Binding(
            get: { cobSettings.csfLunch },
            set: { cobSettings.csfLunch = $0.map { min(max($0, 0.2), 10) } }
        )
    }

    /// Carb coefficient for the dinner window; a window with none shows an empty field until typed.
    private var csfDinnerBinding: Binding<Double?> {
        Binding(
            get: { cobSettings.csfDinner },
            set: { cobSettings.csfDinner = $0.map { min(max($0, 0.2), 10) } }
        )
    }

    /// Carb coefficient for the night window; a window with none shows an empty field until typed.
    private var csfNightBinding: Binding<Double?> {
        Binding(
            get: { cobSettings.csfNight },
            set: { cobSettings.csfNight = $0.map { min(max($0, 0.2), 10) } }
        )
    }

    /// The read-only ratio row: calculated 10 x window ISF / CSF, flagged when dosing would be off.
    private func ratioDisplay(csf: Double?, windowIsf: Double?) -> (text: String, outsideEnvelope: Bool) {
        BackendAPI.COBSettings.ratioDisplay(csf: csf, windowIsf: windowIsf, baseIsf: cobSettings.isf)
    }

    /// Bridges the optional `bodyWeightKg` to the non-optional `Double` expected by `SettingsNumericRow`.
    /// Reading: returns stored weight or 70 (population default). Writing: stores the value, clears if <= 0.
    private var bodyWeightBinding: Binding<Double> {
        Binding(
            get: { cobSettings.bodyWeightKg ?? 70.0 },
            set: { cobSettings.bodyWeightKg = $0 > 0 ? $0 : nil }
        )
    }

    /// Per-meal-window ISF overrides default to the autotuned `isf` until the user edits them;
    /// any edit pins a manual override for that window (saved on "Save").
    private var isfBreakfastBinding: Binding<Double> {
        Binding(
            get: { cobSettings.isfBreakfast ?? cobSettings.isf },
            set: { cobSettings.isfBreakfast = $0 }
        )
    }

    private var isfLunchBinding: Binding<Double> {
        Binding(
            get: { cobSettings.isfLunch ?? cobSettings.isf },
            set: { cobSettings.isfLunch = $0 }
        )
    }

    private var isfDinnerBinding: Binding<Double> {
        Binding(
            get: { cobSettings.isfDinner ?? cobSettings.isf },
            set: { cobSettings.isfDinner = $0 }
        )
    }

    private var isfNightBinding: Binding<Double> {
        Binding(
            get: { cobSettings.isfNight ?? cobSettings.isf },
            set: { cobSettings.isfNight = $0 }
        )
    }

    private func loadCalculationSettings() async {
        do {
            cobSettings = try await BackendAPI.fetchCOBSettings()
            syncTargetFields()
            savedSnapshot = currentSnapshot
            settingsLoaded = true
            settingsLoadFailed = false
        } catch {
            // A cancelled load (view left, sign-in changed) is re-run by `.task`; not a failure.
            if Task.isCancelled { return }
            settingsLoadFailed = true
        }
    }

    /// Shows the stored values in the display unit; empty when the backend sent none.
    private func syncTargetFields() {
        let unit = appState.preferredGlucoseUnit
        targetText = cobSettings.targetGlucoseMmol.map {
            TargetGlucoseInput.format(TargetGlucoseInput.display(mmol: $0, unit: unit), unit: unit)
        } ?? ""
        rescueText = cobSettings.rescueCarbsG.map(String.init) ?? ""
    }

    private var targetRangeLabel: String {
        GlucoseUnit.isMgdl(appState.preferredGlucoseUnit) ? "79 - 180" : "4.4 - 10.0"
    }

    private var targetPlaceholder: String {
        let unit = appState.preferredGlucoseUnit
        return TargetGlucoseInput.format(
            TargetGlucoseInput.display(mmol: TargetGlucoseInput.defaultMmol, unit: unit), unit: unit)
    }

    /// Empty input is valid: nothing is sent and the backend keeps its stored value.
    private var targetError: String? {
        guard let v = TargetGlucoseInput.parse(targetText) else {
            return targetText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : "Enter a number."
        }
        let unit = appState.preferredGlucoseUnit
        return TargetGlucoseInput.mmol(fromDisplay: v, unit: unit) == nil
            ? "Target must be \(targetRangeLabel) \(unit)." : nil
    }

    private var rescueError: String? {
        let t = rescueText.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        guard let g = Int(t), TargetGlucoseInput.rescueRange.contains(g) else {
            return "Rescue carbs must be \(TargetGlucoseInput.rescueRange.lowerBound)-\(TargetGlucoseInput.rescueRange.upperBound) g."
        }
        return nil
    }

    private func saveCalculationSettings() async {
        isSavingCalculations = true
        defer { isSavingCalculations = false }
        do {
            // Empty/invalid fields stay nil: the backend only overwrites non-null values.
            var toSave = cobSettings
            toSave.targetGlucoseMmol = TargetGlucoseInput.valueToSave(
                text: targetText, stored: cobSettings.targetGlucoseMmol, unit: appState.preferredGlucoseUnit)
            toSave.rescueCarbsG = Int(rescueText.trimmingCharacters(in: .whitespaces)) ?? cobSettings.rescueCarbsG
            cobSettings = try await BackendAPI.saveCOBSettings(toSave)
            syncTargetFields()
            savedSnapshot = currentSnapshot
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// The editable calculation settings as shown, for spotting unsaved changes.
    private var currentSnapshot: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = (try? encoder.encode(cobSettings)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return json + "|" + targetText + "|" + rescueText
    }

    private func refreshSummaries() {
        let ud = GlucoseMonitorAPI.sharedDefaults()
        localIPSummary(ud: ud)
        dataSourceSummary = DataSourceKind(rawValue: appState.dataSource)?.title ?? "LibreLinkUp"
        glucoseUnit = ud.string(forKey: GlucoseMonitorAPI.StorageKey.glucoseDisplayUnit) ?? "mmol/L"
        insulinSummary = appState.insulinPrefs?.rapidInsulin.displayName ?? ""
    }

    private func localIPSummary(ud: UserDefaults) {
        let storedBackend = ud.string(forKey: GlucoseMonitorAPI.StorageKey.backendURL) ?? ""
        let normStored = storedBackend.isEmpty ? "" : SettingsHelpers.normalizeURLString(storedBackend)
        let nRemote = SettingsHelpers.normalizeURLString(BackendPreset.remote.url)
        #if DEBUG
        let localIP = ud.string(forKey: GlucoseMonitorAPI.StorageKey.localIP) ?? ""
        let nLocal = SettingsHelpers.normalizeURLString(GlucoseMonitorAPI.localBackendURL())
        if normStored == nLocal && !localIP.isEmpty {
            backendSummary = "Local"
            return
        }
        #endif
        if normStored == nRemote || normStored.isEmpty {
            backendSummary = "Remote"
        } else {
            backendSummary = "Remote"
        }
    }
}

// MARK: - Backend detail

private struct BackendSettingsDetailView: View {
    @EnvironmentObject var appState: AppState
    var onChange: () -> Void = {}

    @State private var backendPreset: BackendPreset = .remote
    @State private var localIP = ""
    @State private var username = ""
    @State private var password = ""
    @State private var signInStatus = ""
    @State private var isBusy = false

    var body: some View {
        Form {
            Section {
                Picker("Server", selection: $backendPreset) {
                    ForEach(BackendPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .onChange(of: backendPreset) { newValue in
                    GlucoseMonitorAPI.storeBackendBaseURL(newValue.url)
                    WatchSessionBridge.shared.syncSettings()
                    onChange()
                }

                #if DEBUG
                if backendPreset == .local {
                    HStack {
                        Text("IP Address")
                        Spacer()
                        TextField("192.168.1.10", text: $localIP)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onChange(of: localIP) { newIP in
                                let filtered = newIP.filter { $0.isNumber || $0 == "." }
                                if filtered != newIP { localIP = filtered; return }
                                GlucoseMonitorAPI.storeLocalIP(filtered)
                                GlucoseMonitorAPI.storeBackendBaseURL(GlucoseMonitorAPI.localBackendURL())
                                WatchSessionBridge.shared.syncSettings()
                                onChange()
                            }
                    }
                }
                #endif

                LabeledContent("URL") {
                    Text(backendPreset.url)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.trailing)
                }
            }

            Section("Account") {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: username) { _ in persistAppLoginCredentials() }
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onChange(of: password) { _ in persistAppLoginCredentials() }

                Button("Sign In") {
                    hideKeyboard()
                    Task { await signIn() }
                }
                .disabled(isBusy || username.isEmpty || password.isEmpty)

                if !signInStatus.isEmpty {
                    Text(signInStatus)
                        .font(.footnote)
                        .foregroundStyle(signInStatus.hasPrefix("OK") ? .green : .red)
                }
            }
        }
        .dismissKeyboardOnInteraction()
        .navigationTitle("Backend")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadStoredValues)
    }

    private func loadStoredValues() {
        let ud = GlucoseMonitorAPI.sharedDefaults()
        localIP = ud.string(forKey: GlucoseMonitorAPI.StorageKey.localIP) ?? ""
        let storedBackend = ud.string(forKey: GlucoseMonitorAPI.StorageKey.backendURL) ?? ""
        let normStored = storedBackend.isEmpty ? "" : SettingsHelpers.normalizeURLString(storedBackend)
        let nRemote = SettingsHelpers.normalizeURLString(BackendPreset.remote.url)
        #if DEBUG
        let nLocal = SettingsHelpers.normalizeURLString(GlucoseMonitorAPI.localBackendURL())
        if normStored.isEmpty {
            backendPreset = .remote
        } else if normStored == nLocal && !localIP.isEmpty {
            backendPreset = .local
        } else if normStored == nRemote {
            backendPreset = .remote
        } else {
            backendPreset = .remote
            GlucoseMonitorAPI.storeBackendBaseURL(BackendPreset.remote.url)
        }
        #else
        // Release: never keep a cleartext local backend from a prior debug install.
        if normStored != nRemote {
            GlucoseMonitorAPI.storeBackendBaseURL(BackendPreset.remote.url)
        }
        backendPreset = .remote
        #endif
        username = GlucoseMonitorAPI.storedAppUsername()
        password = GlucoseMonitorAPI.storedAppPassword()
    }

    private func persistAppLoginCredentials() {
        GlucoseMonitorAPI.saveAppLoginCredentials(username: username, password: password)
    }

    private func signIn() async {
        isBusy = true
        signInStatus = ""
        defer { isBusy = false }
        do {
            try await GlucoseMonitorAPI.loginAppAccount(
                username: username,
                password: password,
                baseURL: backendPreset.url
            )
            appState.checkAuthentication()
            appState.didSignIn()
            persistAppLoginCredentials()
            signInStatus = "OK: signed in."
            onChange()
        } catch {
            signInStatus = error.localizedDescription
        }
    }
}

// MARK: - Data source detail

private struct DataSourceSettingsDetailView: View {
    @EnvironmentObject var appState: AppState
    var onChange: () -> Void = {}

    @State private var dataSource: DataSourceKind = .libre
    @State private var libreEmail = ""
    @State private var librePassword = ""
    @State private var libreRegion = "en-EU"
    @State private var libreStatus = ""
    @State private var nightscoutURL = ""
    @State private var nightscoutSecret = ""
    @State private var nightscoutStatus = ""
    @State private var isBusy = false

    private static let libreRegions: [(label: String, locale: String)] = [
        ("Europe", "en-EU"),
        ("France", "fr-FR"),
        ("Germany", "de-DE"),
        ("United Kingdom", "en-GB"),
        ("United States", "en-US"),
        ("Australia", "en-AU"),
        ("Japan", "ja-JP"),
        ("UAE", "ar-AE"),
    ]

    var body: some View {
        Form {
            Section {
                Picker("Source", selection: $dataSource) {
                    ForEach(DataSourceKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .onChange(of: dataSource) { newValue in
                    appState.dataSource = newValue.rawValue
                    GlucoseMonitorAPI.sharedDefaults().set(
                        newValue.rawValue,
                        forKey: GlucoseMonitorAPI.StorageKey.dataSource
                    )
                    onChange()
                }
            }

            if dataSource == .libre {
                Section("LibreLinkUp") {
                    if appState.libreStaleCause == .credentialsRejected {
                        Label("LibreLinkUp didn't accept the saved email or password, so syncing is paused. Enter them again and tap Sync LibreLinkUp.",
                              systemImage: "lock.trianglebadge.exclamationmark.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    TextField("Email", text: $libreEmail)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $librePassword)
                        .textContentType(.password)
                    Picker("Region", selection: $libreRegion) {
                        ForEach(Self.libreRegions, id: \.locale) { region in
                            Text(region.label).tag(region.locale)
                        }
                    }
                    .onChange(of: libreRegion) { newValue in
                        GlucoseMonitorAPI.sharedDefaults().set(
                            newValue,
                            forKey: GlucoseMonitorAPI.StorageKey.libreRegion
                        )
                    }

                    Button("Sync LibreLinkUp") {
                        Task { await syncLibre() }
                    }
                    .disabled(isBusy || libreEmail.isEmpty || librePassword.isEmpty || !appState.isAuthenticated)

                    if !libreStatus.isEmpty {
                        Text(libreStatus)
                            .font(.footnote)
                            .foregroundStyle(libreStatus.hasPrefix("OK") ? .green : .red)
                    }
                }
            }

            if dataSource == .nightscout {
                Section("Nightscout") {
                    TextField("URL", text: $nightscoutURL)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Secret (optional)", text: $nightscoutSecret)

                    Button("Save") {
                        Task { await saveNightscout() }
                    }
                    .disabled(isBusy || nightscoutURL.isEmpty || !appState.isAuthenticated)

                    if !nightscoutStatus.isEmpty {
                        Text(nightscoutStatus)
                            .font(.footnote)
                            .foregroundStyle(nightscoutStatus.hasPrefix("OK") ? .green : .red)
                    }
                }
            }
        }
        .dismissKeyboardOnInteraction()
        .navigationTitle("Data Source")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadStoredValues)
        .task {
            if appState.isAuthenticated {
                await loadNightscoutConfig()
            }
        }
    }

    private func loadStoredValues() {
        let ud = GlucoseMonitorAPI.sharedDefaults()
        dataSource = DataSourceKind(rawValue: appState.dataSource) ?? .libre
        libreEmail = ud.string(forKey: GlucoseMonitorAPI.StorageKey.libreEmail) ?? ""
        librePassword = GlucoseMonitorAPI.storedLibrePassword()
        libreRegion = ud.string(forKey: GlucoseMonitorAPI.StorageKey.libreRegion) ?? "en-EU"
    }

    private func loadNightscoutConfig() async {
        if let config = try? await BackendAPI.fetchNightscoutConfig() {
            nightscoutURL = config.url
            nightscoutSecret = config.secret ?? ""
        }
    }

    private func syncLibre() async {
        isBusy = true
        libreStatus = ""
        defer { isBusy = false }
        do {
            try await GlucoseMonitorAPI.loginLibre(
                email: libreEmail,
                password: librePassword,
                regionLocale: libreRegion
            )
            libreStatus = "OK: LibreLinkUp synced."
            // New credentials clear the backend's rejected flag; refresh so the banner goes away.
            appState.resetLibreSyncThrottle()
            await appState.refreshGlucoseOnly(silent: true, forceServerSync: true)
        } catch {
            libreStatus = error.localizedDescription
        }
    }

    private func saveNightscout() async {
        isBusy = true
        nightscoutStatus = ""
        defer { isBusy = false }
        do {
            try await BackendAPI.saveNightscoutConfig(BackendAPI.NightscoutConfig(
                url: nightscoutURL,
                secret: nightscoutSecret.isEmpty ? nil : nightscoutSecret,
                token: nil
            ))
            nightscoutStatus = "OK: Nightscout config saved."
        } catch {
            nightscoutStatus = error.localizedDescription
        }
    }
}

// MARK: - Insulin preferences detail

private struct InsulinPreferencesDetailView: View {
    @EnvironmentObject var appState: AppState
    var onChange: () -> Void = {}

    @State private var rapidCatalog: [BackendAPI.InsulinCatalogEntry] = []
    @State private var longActingCatalog: [BackendAPI.InsulinCatalogEntry] = []
    @State private var selectedRapid = ""
    @State private var selectedLongActing = ""
    @State private var injectionTimeEnabled = false
    @State private var injectionTime = Date()
    @State private var insulinStatus = ""
    @State private var isBusy = false

    var body: some View {
        Form {
            Section {
                if rapidCatalog.isEmpty {
                    HStack {
                        ProgressView()
                        Text("Loading...")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Picker("Rapid Insulin", selection: $selectedRapid) {
                        ForEach(rapidCatalog) { entry in
                            Text(entry.displayName).tag(entry.code)
                        }
                    }
                    Picker("Long-Acting Insulin", selection: $selectedLongActing) {
                        ForEach(longActingCatalog) { entry in
                            Text(entry.displayName).tag(entry.code)
                        }
                    }
                }
            }

            Section {
                Button("Save") {
                    Task { await saveInsulinPrefs() }
                }
                .disabled(isBusy || selectedRapid.isEmpty || selectedLongActing.isEmpty)

                if !insulinStatus.isEmpty {
                    Text(insulinStatus)
                        .font(.footnote)
                        .foregroundStyle(insulinStatus.hasPrefix("OK") ? .green : .red)
                }
            }
        }
        .navigationTitle("Insulin Preferences")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadInsulinCatalog() }
    }

    private func loadInsulinCatalog() async {
        async let rapidFetch = BackendAPI.fetchInsulinCatalog(category: "RAPID")
        async let longFetch = BackendAPI.fetchInsulinCatalog(category: "LONG_ACTING")
        rapidCatalog = (try? await rapidFetch) ?? []
        longActingCatalog = (try? await longFetch) ?? []

        if let prefs = try? await BackendAPI.fetchInsulinPreferences() {
            selectedRapid = prefs.rapidInsulinCode
            selectedLongActing = prefs.longActingInsulinCode
            if let hhmm = prefs.longActingInjectionTime, let parsed = SettingsHelpers.parseHHmm(hhmm) {
                injectionTimeEnabled = true
                injectionTime = parsed
            } else {
                injectionTimeEnabled = false
            }
            appState.insulinPrefs = prefs
            onChange()
        } else {
            selectedRapid = rapidCatalog.first?.code ?? ""
            selectedLongActing = longActingCatalog.first?.code ?? ""
        }
    }

    private func saveInsulinPrefs() async {
        isBusy = true
        insulinStatus = ""
        defer { isBusy = false }
        do {
            let prefs = try await BackendAPI.saveInsulinPreferences(
                rapidCode: selectedRapid,
                longActingCode: selectedLongActing,
                longActingInjectionTime: injectionTimeEnabled
                    ? SettingsHelpers.formatHHmm(injectionTime) : ""
            )
            appState.insulinPrefs = prefs
            insulinStatus = "OK: insulin preferences saved."
            onChange()
        } catch {
            insulinStatus = error.localizedDescription
        }
    }
}

// MARK: - Numeric row

private struct SettingsNumericRow: View {
    let label: String
    var subtitle: String?
    let placeholder: String
    @Binding var value: Double
    var fractionDigits: ClosedRange<Int> = 0...2

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            TextField(
                placeholder,
                value: $value,
                format: .number.precision(.fractionLength(fractionDigits))
            )
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
        }
    }
}

private struct SettingsOptionalNumericRow: View {
    let label: String
    var subtitle: String?
    let placeholder: String
    @Binding var value: Double?
    var fractionDigits: ClosedRange<Int> = 0...2

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            TextField(
                placeholder,
                value: $value,
                format: .number.precision(.fractionLength(fractionDigits))
            )
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
        }
    }
}

private struct SettingsReadOnlyRow: View {
    let label: String
    var subtitle: String?
    let text: String
    var warning: Bool = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let subtitle {
                    Text(subtitle).font(.caption)
                }
            }
            Spacer()
            Text(text)
                .foregroundStyle(warning ? Color.red : Color.secondary)
        }
        .foregroundStyle(.secondary)
    }
}

private struct SettingsTextRow: View {
    let label: String
    var subtitle: String?
    let placeholder: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .decimalPad

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            TextField(placeholder, text: $text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .frame(width: 72)
        }
    }
}

/// Target glucose is typed in the display unit and stored in mmol/L (backend range 4.4-10.0).
enum TargetGlucoseInput {
    static let mmolRange: ClosedRange<Double> = 4.4...10.0
    /// 79-180 mg/dL, the whole-number mirror of `mmolRange`.
    static let mgdlRange: ClosedRange<Double> = 79...180
    static let rescueRange: ClosedRange<Int> = 5...40
    static let defaultMmol = 5.55
    static let defaultRescueCarbs = 15

    /// mmol/L to store for a value typed in `unit`, or nil when outside the accepted range.
    static func mmol(fromDisplay value: Double, unit: String) -> Double? {
        if GlucoseUnit.isMgdl(unit) {
            let mgdl = value.rounded()
            guard mgdlRange.contains(mgdl) else { return nil }
            // 79 mg/dL is 4.38 mmol/L; clamp so the backend's 4.4 floor never rejects an accepted value.
            return min(max(GlucoseUnit.mgdlToMmol(mgdl), mmolRange.lowerBound), mmolRange.upperBound)
        }
        guard mmolRange.contains(value) else { return nil }
        return value
    }

    /// Stored mmol/L value expressed in `unit` (whole mg/dL).
    static func display(mmol: Double, unit: String) -> Double {
        GlucoseUnit.isMgdl(unit) ? GlucoseUnit.mmolToMgdl(mmol).rounded() : mmol
    }

    static func parse(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    /// mg/dL as a whole number, mmol/L to 0.1 rounded half-up (so 5.55 shows "5.6", not "5.5").
    static func format(_ value: Double, unit: String) -> String {
        if GlucoseUnit.isMgdl(unit) { return String(Int(value.rounded())) }
        return String(format: "%.1f", (value * 10 + 1e-9).rounded() / 10)
    }

    /// mmol/L to send on Save. Empty or untouched text keeps `stored` bit-for-bit, so saving other
    /// settings never rewrites the target with its rounded display value; edited text is converted.
    static func valueToSave(text: String, stored: Double?, unit: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return stored }
        if let stored, t == format(display(mmol: stored, unit: unit), unit: unit) { return stored }
        return parse(t).flatMap { mmol(fromDisplay: $0, unit: unit) } ?? stored
    }
}

/// When the calculation settings on the Settings hub may be saved. Save sends every field on screen,
/// and until the user's settings have been fetched those fields hold placeholder defaults
/// (ISF 2.5, carb half-life 60 min, max COB 240 min) that would overwrite the stored values.
enum CalculationSettingsSaveRule {
    static let loadFailedMessage = "Couldn't load your settings — pull to retry."

    static func canSave(settingsLoaded: Bool, isSaving: Bool, targetError: String?, rescueError: String?,
                        hasChanges: Bool = true) -> Bool {
        settingsLoaded && !isSaving && hasChanges && targetError == nil && rescueError == nil
    }

    /// Once a load has succeeded the screen shows the user's own values, so a failed refresh after
    /// that needs no note: Save stays usable.
    static func showsLoadFailure(settingsLoaded: Bool, lastLoadFailed: Bool) -> Bool {
        lastLoadFailed && !settingsLoaded
    }
}

// MARK: - Helpers

private enum SettingsHelpers {
    static func normalizeURLString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func parseHHmm(_ hhmm: String) -> Date? {
        let parts = hhmm.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date())
    }

    static func formatHHmm(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

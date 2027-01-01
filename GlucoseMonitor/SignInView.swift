import SwiftUI

struct SignInView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg.rectangle")
                        .font(.system(size: 52))
                        .foregroundStyle(.tint)
                    Text("Glucose Monitor")
                        .font(.title.bold())
                    Text("Track your glucose, anywhere.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 48)
                .padding(.bottom, 32)

                SignInForm()

                NavigationLink {
                    OnboardingRegisterView()
                        .environmentObject(appState)
                } label: {
                    Text("Don't have an account? **Sign Up**")
                        .font(.subheadline)
                        .padding(.top, 8)
                }

                Spacer()
            }
            .navigationBarHidden(true)
        }
    }
}

// MARK: - Sign In

private struct SignInForm: View {
    @EnvironmentObject var appState: AppState
    #if DEBUG
    @State private var localIP = ""
    @State private var serverChoice = ServerChoice.standard
    @State private var cloudflareURL = ""
    #endif
    @State private var username = ""
    @State private var password = ""
    @State private var status = ""
    @State private var isBusy = false

    var body: some View {
        VStack(spacing: 16) {
            #if DEBUG
            VStack(alignment: .leading, spacing: 8) {
                Picker("Server (debug)", selection: $serverChoice) {
                    ForEach(ServerChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if serverChoice == .cloudflare {
                    HStack {
                        Text("Tunnel URL")
                            .foregroundStyle(.secondary)
                        Spacer()
                        TextField("https://xxxx.trycloudflare.com", text: $cloudflareURL)
                            .keyboardType(.URL)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    Button("Apply Cloudflare server") {
                        GlucoseMonitorAPI.storeLocalIP("")
                        GlucoseMonitorAPI.storeBackendBaseURL(cloudflareURL)
                        WatchSessionBridge.shared.syncSettings()
                        status = "Backend set to Cloudflare tunnel."
                    }
                    .disabled(cloudflareURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if serverChoice == .local {
                    HStack {
                        Text("Server IP")
                            .foregroundStyle(.secondary)
                        Spacer()
                        TextField("192.168.1.10", text: $localIP)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .onChange(of: localIP) { newIP in
                                let filtered = newIP.filter { $0.isNumber || $0 == "." }
                                if filtered != newIP { localIP = filtered }
                            }
                    }
                    Button("Apply local server") {
                        GlucoseMonitorAPI.storeLocalIP(localIP)
                        if !localIP.isEmpty {
                            GlucoseMonitorAPI.storeBackendBaseURL(GlucoseMonitorAPI.localBackendURL())
                            WatchSessionBridge.shared.syncSettings()
                            status = "Backend set to local server."
                        }
                    }
                    .disabled(localIP.isEmpty)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            #endif

            Group {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("Password", text: $password)
                    .textContentType(.password)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))

            Button {
                Task { await signIn() }
            } label: {
                Group {
                    if isBusy {
                        ProgressView()
                    } else {
                        Text("Sign In")
                            .fontWeight(.semibold)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(14)
            }
            .buttonStyle(.cardPrimary)
            .disabled(isBusy || username.isEmpty || password.isEmpty)

            #if DEBUG
            Button {
                Task { await testSignIn() }
            } label: {
                Label("Test login", systemImage: "testtube.2")
                    .frame(maxWidth: .infinity)
                    .padding(12)
            }
            .buttonStyle(.cardOutline)
            .disabled(isBusy)
            #endif
        }
        .padding()
        .statusBanner(status)
        .onAppear {
            #if DEBUG
            localIP = GlucoseMonitorAPI.sharedDefaults().string(forKey: GlucoseMonitorAPI.StorageKey.localIP) ?? ""
            let current = GlucoseMonitorAPI.effectiveBackendBaseURL()
            if !localIP.isEmpty {
                serverChoice = .local
            } else if current.lowercased().contains("trycloudflare.com") {
                serverChoice = .cloudflare
                cloudflareURL = current
            }
            #endif
            username = GlucoseMonitorAPI.storedAppUsername()
            password = GlucoseMonitorAPI.storedAppPassword()
            // Say why the app signed itself out (e.g. the backend couldn't be reached), once.
            let defaults = GlucoseMonitorAPI.sharedDefaults()
            if let reason = defaults.string(forKey: BackendAPI.signOutReasonKey) {
                status = "Error: \(reason)"
                defaults.removeObject(forKey: BackendAPI.signOutReasonKey)
            }
        }
    }

    #if DEBUG
    private enum ServerChoice: String, CaseIterable, Identifiable {
        case standard, local, cloudflare
        var id: String { rawValue }
        var title: String {
            switch self {
            case .standard: return "Default"
            case .local: return "Local"
            case .cloudflare: return "Cloudflare"
            }
        }
    }

    /// The backend the chosen option points at; falls back to the stored one while a field is empty.
    private func selectedBase() -> String {
        let tunnel = cloudflareURL.trimmingCharacters(in: .whitespaces)
        switch serverChoice {
        case .local where !localIP.isEmpty: return GlucoseMonitorAPI.localBackendURL()
        case .cloudflare where !tunnel.isEmpty:
            let withScheme = tunnel.contains("://") ? tunnel : "https://" + tunnel
            return withScheme.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        default: return GlucoseMonitorAPI.effectiveBackendBaseURL()
        }
    }

    /// Signs in as the account the backend names in APP_TEST_LOGIN_USERNAME (synthetic data, no LibreLinkUp).
    /// The backend answers 404 unless that is set, so this does nothing on a normal server.
    private func testSignIn() async {
        isBusy = true
        status = ""
        defer { isBusy = false }
        let base = selectedBase()
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/auth/test-login") else {
            status = "Error: bad server address"
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200 ..< 300).contains(http.statusCode) else {
                status = http.statusCode == 404 ? "Error: test login is off on this server" : "Error: HTTP \(http.statusCode)"
                return
            }
            let body = try GlucoseMonitorAPI.jsonDecoder().decode(GlucoseMonitorAPI.AuthResponseBody.self, from: data)
            GlucoseMonitorAPI.storeBackendBaseURL(base)
            GlucoseMonitorAPI.storeSessionTokens(accessToken: body.accessToken, refreshToken: body.refreshToken)
            await MainActor.run {
                appState.checkAuthentication()
                appState.didSignIn()
            }
        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }
    #endif

    private func signIn() async {
        isBusy = true
        status = ""
        defer { isBusy = false }
        do {
            #if DEBUG
            let base = selectedBase()
            #else
            let base = GlucoseMonitorAPI.effectiveBackendBaseURL()
            #endif
            try await GlucoseMonitorAPI.loginAppAccount(username: username, password: password, baseURL: base)
            GlucoseMonitorAPI.saveAppLoginCredentials(username: username, password: password)
            await MainActor.run {
                appState.checkAuthentication()
                appState.didSignIn()
            }
        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }
}

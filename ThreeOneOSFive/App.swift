import SwiftUI
import UIKit

@main
struct ThreeOneOSFiveApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var patchDraftCoordinator = PatchDraftCoordinator()
    @StateObject private var fileOperationCoordinator = FileOperationCoordinator()
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    @State private var showOnboarding = OnboardingStore.shouldShow()
    @State private var showAttribution = false
    @State private var updateOffer: AppUpdateChecker.Offer?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        setupLogCapture()
        log("app: 3105 launching — iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) \(AppInfo.machineName)")
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    private func checkForUpdate() {
        Task {
            guard let offer = await AppUpdateChecker.check() else { return }
            await MainActor.run { updateOffer = offer }
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                LoginView()
                    .environmentObject(appState)
                    .environmentObject(patchDraftCoordinator)
                    .environmentObject(fileOperationCoordinator)
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .opacity(showOnboarding ? 0 : 1)
                    .allowsHitTesting(!showOnboarding)

                if showOnboarding {
                    OnboardingView {
                        OnboardingStore.markCompleted()
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            showOnboarding = false
                        }
                        appState.detectSupport()
                        checkForUpdate()
                    }
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(1)
                }
            }
            .displayIdentityAttribution(isPresented: $showAttribution, enabled: !showOnboarding)
            .sheet(isPresented: $showAttribution) {
                DisplayAttributionSheet()
            }
            .alert(item: $updateOffer) { offer in
                Alert(
                    title: Text(language.text("update.title")),
                    message: Text(language.text("update.message", offer.version)),
                    primaryButton: .default(Text(language.text("update.agree"))) {
                        UIApplication.shared.open(offer.url)
                    },
                    secondaryButton: .cancel(Text(language.text("update.dismiss"))) {
                        AppUpdateChecker.dismiss(version: offer.version)
                    }
                )
            }
            .onAppear {
                if !showOnboarding {
                    appState.detectSupport()
                    checkForUpdate()
                }
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active, !showOnboarding else { return }
                appState.detectSupport()
            }
            .onOpenURL { url in
                patchDraftCoordinator.presentImport(url)
            }
        }
    }
}

class AppState: ObservableObject {
    @Published var exploitStatus: ExploitStatus = .notStarted
    @Published var unsupportedMessage: String?
    @Published var kernelExploitRunning = false

    private var autoRunAttempted = false

    var kernelExploitApplicable: Bool {
        KernelExploit.isApplicable(
            major: AppInfo.versionTuple.major,
            minor: AppInfo.versionTuple.minor,
            patch: AppInfo.versionTuple.patch,
            build: AppInfo.osBuild
        )
    }

    var isSupported: Bool { unsupportedMessage == nil }

    func detectSupport() {
        let v = AppInfo.versionTuple
        let supported = ExploitSupportPolicy.isSupported(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
#if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--simulate-access") {
            exploitStatus = .success(method: "Simulator preview")
        }
#endif

        unsupportedMessage = supported ? nil : "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))"
        if let unsupportedMessage {
            exploitStatus = .unsupported(unsupportedMessage)
            return
        }

        let applicable = KernelExploit.isApplicable(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
        guard applicable else { return }

        refreshKernelExploitStatus()
        maybeAutoRunKernelExploit()
    }

    private func maybeAutoRunKernelExploit() {
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed,
              !autoRunAttempted else { return }
        autoRunAttempted = true
        log("app: starting kernel exploit automatically")
        runKernelExploitIfNeeded()
    }

    private func refreshKernelExploitStatus() {
        guard !kernelExploitRunning else { return }

        // iOS < 26: kernel R/W success persists (no sandbox probe)
        // iOS >= 26: verify full sandbox escape is still active
        if KernelExploit.requiresSandboxEscape {
            if KernelExploit.hasSandboxAccess() {
                if !exploitStatus.isSuccess {
                    exploitStatus = .success(method: "kexploit")
                    log("app: existing sandbox access is still active; skipping kernel exploit")
                }
            } else if exploitStatus.isSuccess {
                exploitStatus = .notStarted
                log("app: sandbox access is no longer active")
            }
        }
    }

    func runKernelExploitIfNeeded() {
        refreshKernelExploitStatus()
        guard !kernelExploitRunning,
              !exploitStatus.isSuccess,
              !exploitStatus.isFailed else { return }
        kernelExploitRunning = true
        exploitStatus = .notStarted
        log("app: running kernel exploit on background...")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = KernelExploit.run()
            DispatchQueue.main.async {
                self.kernelExploitRunning = false
                if ok {
                    self.exploitStatus = .success(method: "kexploit")
                    if KernelExploit.requiresSandboxEscape {
                        log("app: kernel exploit success — sandbox access verified")
                    } else {
                        log("app: kernel exploit success — kernel access active")
                    }
                } else {
                    self.exploitStatus = .failed(method: "kexploit", code: -1)
                    log("app: kernel exploit failed — relaunch the app before retrying")
                }
            }
        }
    }
}

// ==========================================
// COLE TUDO DAQUI PARA BAIXO NA LINHA 197
// ==========================================

class KeyAuthManager: ObservableObject {
    // 1. PREENCHA ESTES 3 CAMPOS COM OS DADOS DO SEU PAINEL KEYAUTH:
    private let appName = "Demarte9bp's Application"
    private let ownerId = "gCSAX1QBSV"
    private let version = "1.0"
    
    private let baseURL = "https://keyauth.win/api/1.3/"
    
    @Published var isAuthenticated = false
    @Published var statusMessage = ""
    @Published var isLoading = false
    
    private var sessionId: String = ""
    private var isInitialized = false
    
    private var hwid: String {
        return UIDevice.current.identifierForVendor?.uuidString ?? "ios-device-unknown"
    }
    
    func initSession() {
        guard !isInitialized else { return }
        isLoading = true
        
        var components = URLComponents(string: baseURL)!
        components.queryItems = [
            URLQueryItem(name: "type", value: "init"),
            URLQueryItem(name: "ver", value: version),
            URLQueryItem(name: "name", value: appName),
            URLQueryItem(name: "ownerid", value: ownerId)
        ]
        
        guard let url = components.url else { return }
        
        URLSession.shared.dataTask(with: url) { data, _, error in
            DispatchQueue.main.async {
                self.isLoading = false
                guard let data = data, error == nil,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.statusMessage = "Erro de conexão com a KeyAuth 1.3."
                    return
                }
                
                if let success = json["success"] as? Bool, success,
                   let sid = json["sessionid"] as? String {
                    self.sessionId = sid
                    self.isInitialized = true
                } else {
                    self.statusMessage = json["message"] as? String ?? "Falha ao iniciar sessão."
                }
            }
        }.resume()
    }
    
    func login(username: String, password: String) {
        guard !sessionId.isEmpty else {
            self.statusMessage = "Sessão não iniciada. Reinicie o app."
            return
        }
        
        isLoading = true
        var components = URLComponents(string: baseURL)!
        components.queryItems = [
            URLQueryItem(name: "type", value: "login"),
            URLQueryItem(name: "username", value: username),
            URLQueryItem(name: "pass", value: password),
            URLQueryItem(name: "code", value: ""),
            URLQueryItem(name: "hwid", value: hwid),
            URLQueryItem(name: "sessionid", value: sessionId),
            URLQueryItem(name: "name", value: appName),
            URLQueryItem(name: "ownerid", value: ownerId)
        ]
        
        executarRequisicao(url: components.url)
    }
    
    private func executarRequisicao(url: URL?) {
        guard let url = url else { return }
        
        URLSession.shared.dataTask(with: url) { data, _, error in
            DispatchQueue.main.async {
                self.isLoading = false
                guard let data = data, error == nil,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.statusMessage = "Erro ao processar resposta do servidor."
                    return
                }
                
                if let success = json["success"] as? Bool, success {
                    self.isAuthenticated = true
                    self.statusMessage = ""
                } else {
                    self.statusMessage = json["message"] as? String ?? "Usuário ou senha inválidos."
                }
            }
        }.resume()
    }
}

struct LoginView: View {
    @StateObject private var keyAuth = KeyAuthManager()
    @State private var username = ""
    @State private var password = ""
    
    var body: some View {
        if keyAuth.isAuthenticated {
            // ATENÇÃO AQUI: Veja a explicação no passo 3!
            ContentView()
        } else {
            VStack(spacing: 20) {
                Text("Login")
                    .font(.largeTitle)
                    .bold()
                
                TextField("Usuário", text: $username)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .autocapitalization(.none)
                
                SecureField("Senha", text: $password)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                
                if !keyAuth.statusMessage.isEmpty {
                    Text(keyAuth.statusMessage)
                        .foregroundColor(.red)
                        .font(.caption)
                }
                
                Button(action: {
                    keyAuth.login(username: username, password: password)
                }) {
                    if keyAuth.isLoading {
                        ProgressView()
                    } else {
                        Text("Entrar")
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                    }
                }
                .disabled(keyAuth.isLoading)
            }
            .padding()
            .onAppear {
                keyAuth.initSession()
            }
        }
    }
}

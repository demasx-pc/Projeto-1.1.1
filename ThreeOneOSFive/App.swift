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
                ContentView()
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

import SwiftUI
import UIKit

@main
struct ThreeOneOSSixApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var patchDraftCoordinator = PatchDraftCoordinator()
    @StateObject private var fileOperationCoordinator = FileOperationCoordinator()
    @StateObject private var patchStore = PatchProjectStore()
    @StateObject private var repositoryStore = PackageRepositoryStore()
    @StateObject private var migrationTaskCenter = MigrationTaskCenter()
    @StateObject private var auth = KeyAuthManager.shared
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    @State private var showOnboarding = OnboardingStore.shouldShow()
    @State private var showAttribution = false
    @State private var updateOffer: AppUpdateChecker.Offer?
    @State private var configImportError: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {
        // Seed the UI language before the first view body runs. `@AppStorage`
        // reads UserDefaults on every access, so a write here is visible to
        // the first render. A stored value always wins — see seedIfNeeded.
        LanguageResolver.seedIfNeeded()
        setupLogCapture()
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let cpu = DeviceCPU.cpuFamily.map { String(format: "0x%X", $0) } ?? "unknown"
        log("app: 3106 \(appVersion) (\(appBuild)) launching — iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) \(AppInfo.machineName) cpu=\(cpu)")
        SandboxAccess.prepare()
        TempSpaceRegistry.purgeExpired()
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    private func importConfigPackage(at url: URL) {
        do {
            _ = try MigrationConfigBackupService.importPackage(at: url)
            migrationTaskCenter.refreshStoredSets()
            configImportError = nil
            log("migration: config package imported — \(url.lastPathComponent)")
        } catch {
            log("migration: config package import failed — \(error)")
            configImportError = language.errorText(error)
        }
    }

    /// GestaltX #133: a share extension may drop packages into the App Group
    /// inbox without delivering an onOpenURL callback. Read whichever App
    /// Group the side-loaded build was actually signed with.
    private func importSharedConfigPackages() {
        guard let group = SandboxAccess.appGroup,
              let inbox = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: group)?
                .appendingPathComponent("SharedConfigInbox", isDirectory: true) else { return }
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: inbox,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in urls where url.pathExtension.lowercased()
            == MigrationConfigBackupService.packageExtension {
            importConfigPackage(at: url)
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func checkForUpdate() {
        Task {
            guard let offer = await AppUpdateChecker.check() else { return }
            await MainActor.run { updateOffer = offer }
        }
    }

    /// Foreground-switch variant: 30-minute throttle lives in the checker
    /// (persisted), so repeated quick app switches cost nothing.
    private func checkForUpdateThrottled() {
        Task {
            guard let offer = await AppUpdateChecker.throttledForegroundCheck() else { return }
            await MainActor.run { updateOffer = offer }
        }
    }

    // ==========================================
// 1. GERENCIADOR DE CONEXÃO COM O KEYAUTH (API 1.3)
// ==========================================
class KeyAuthManager: ObservableObject {
    static let shared = KeyAuthManager()
    
    // PREENCHA AQUI OS 3 DADOS DO SEU PAINEL KEYAUTH:
    private let appName = "Demarte9bp's Application"
    private let ownerId = "gCSAX1QBSV"
    private let appVersion = "1.0"
    
    @Published var estaLogado = false
    @Published var carregando = false
    @Published var mensagemErro = ""
    
    private var sessionId: String?
    private let baseUrl = "https://keyauth.win/api/1.3/"
    private let chaveSalvaKey = "KeyAuth_Licenca_Salva"
    
    // Roda automaticamente assim que o aplicativo abre
    init() {
        if let chaveGuardada = UserDefaults.standard.string(forKey: chaveSalvaKey), !chaveGuardada.isEmpty {
            verificarLicenca(chave: chaveGuardada)
        }
    }
    
    func verificarLicenca(chave: String) {
        let chaveLimpa = chave.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chaveLimpa.isEmpty else {
            self.mensagemErro = "Digite uma chave válida."
            return
        }
        
        self.carregando = true
        self.mensagemErro = ""
        
        if let session = sessionId {
            enviarLogin(chave: chaveLimpa, session: session)
        } else {
            inicializar { ok, msg in
                if ok, let session = self.sessionId {
                    self.enviarLogin(chave: chaveLimpa, session: session)
                } else {
                    self.carregando = false
                    self.mensagemErro = msg
                }
            }
        }
    }
    
    private func getHWID() -> String {
        return UIDevice.current.identifierForVendor?.uuidString ?? "iOS-Device-Unknown"
    }
    
    private func inicializar(completion: @escaping (Bool, String) -> Void) {
        let params = "type=init&ver=\(appVersion)&name=\(appName)&ownerid=\(ownerId)"
        requisicao(params: params) { json in
            if let success = json["success"] as? Bool, success, let session = json["sessionid"] as? String {
                self.sessionId = session
                completion(true, "OK")
            } else {
                completion(false, json["message"] as? String ?? "Erro ao conectar no servidor")
            }
        }
    }
    
    private func enviarLogin(chave: String, session: String) {
        let hwid = getHWID()
        let params = "type=license&key=\(chave)&hwid=\(hwid)&sessionid=\(session)&name=\(appName)&ownerid=\(ownerId)"
        
        requisicao(params: params) { json in
            self.carregando = false
            if let success = json["success"] as? Bool, success {
                // SALVA A CHAVE NA MEMÓRIA DO IPHONE QUANDO O LOGIN É APROVADO
                UserDefaults.standard.set(chave, forKey: self.chaveSalvaKey)
                self.estaLogado = true
            } else {
                // SE A CHAVE EXPIROU OU FOI BANIDA, APAGA DA MEMÓRIA E PEDE OUTRA
                UserDefaults.standard.removeObject(forKey: self.chaveSalvaKey)
                self.estaLogado = false
                let bruta = json["message"] as? String ?? "Chave inválida ou expirada"
                self.mensagemErro = self.traduzirMensagem(bruta)
            }
        }
    }
    
  /// Troca o texto cru que o servidor KeyAuth manda (em inglês)
    /// pela mensagem em português.
    private func traduzirMensagem(_ bruta: String) -> String {
        let texto = bruta.lowercased()

        if texto.contains("sem conexão") {
            return "Sem conexão com a internet jumento kkkk."
        }
        if texto.contains("hwid") {
            return "Esta key já está vinculada em outro iphone."
        }
        if texto.contains("paused") {
            return "Sua key está pausada. Chame o demarte."
        }
        if texto.contains("expired") {
            return "Sua key expirou. Chama o chefe demas."
        }
        if texto.contains("banned") {
            return "Esta key foi banida, se fudeo kkkk."
        }
        if texto.contains("invalid") {
            return "Key inválida. Chama o demarte."
        }
        if texto.contains("already been used") {
            return "Esta key já foi utilizada, compre outra com o demas."
        }
        if texto.contains("password") {
            return "Key incorreta. Confira se digitou igual, com maiúsculas e minúsculas cz."
        }
        if texto.contains("subscription") {
            return "Nenhuma assinatura ativa encontrada nessa key chama o demarte."
        }
        return "Não foi possível validar a key. Chama o chefe demas."
    }
    
    private func requisicao(params: String, completion: @escaping ([String: Any]) -> Void) {
        let urlCompleta = "\(baseUrl)?\(params)"
        guard let urlEncoded = urlCompleta.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: urlEncoded) else { return }
        
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        
        URLSession.shared.dataTask(with: request) { data, _, error in
            DispatchQueue.main.async {
                guard let data = data, error == nil,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    completion(["success": false, "message": "Sem conexão com a internet"])
                    return
                }
                completion(json)
            }
        }.resume()
    }
}


// ==========================================
// 2. VISUAL DA TELA DE LOGIN
// ==========================================
struct TelaLoginView: View {
    @ObservedObject var auth = KeyAuthManager.shared
    @State private var chaveDigitada = UserDefaults.standard.string(forKey: "KeyAuth_Licenca_Salva") ?? ""
    
    // LINK DIRETO DA SUA IMAGEM DE FUNDO:
    private let linkImagemFundo = "https://i.postimg.cc/tgf6h5P0/Resolucao-certa.png"
    
    var body: some View {
        ZStack {
            // IMAGEM DE FUNDO EM TELA CHEIA
            AsyncImage(url: URL(string: linkImagemFundo)) { fase in
                if let imagem = fase.image {
                    imagem
                        .resizable()
                        .scaledToFill()
                        .ignoresSafeArea()
                } else {
                    Color.black.ignoresSafeArea()
                }
            }
            
            // DEGRADÊ ESCURO SÓ NA PARTE DE BAIXO (Para destacar o login sem tampar a arte)
            LinearGradient(
                gradient: Gradient(colors: [Color.clear, Color.clear, Color.clear]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            
            // CAIXA DE LOGIN POSICIONADA NA PARTE INFERIOR
            VStack {
                Spacer()
                
                VStack(spacing: 14) {
                    Text("DEMARTE IOS • LOGIN")
                        .font(.headline)
                        .bold()
                        .foregroundColor(.white)
                    
                    // Campo de digitar a key
                    TextField("Copie e cola sua key aqui irmão", text: $chaveDigitada)
                        .padding(14)
                        .background(Color.black.opacity(0.75))
                        .foregroundColor(.white)
                        .accentColor(.purple)
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.purple.opacity(0.8), lineWidth: 1.5)
                        )
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    
                    // Mensagem de erro (se a key for inválida)
                    if !auth.mensagemErro.isEmpty {
                        Text(auth.mensagemErro)
                            .foregroundColor(.red)
                            .font(.footnote)
                            .bold()
                            .multilineTextAlignment(.center)
                    }
                    
                    // Botão Roxo Neon
                    Button(action: {
                        auth.verificarLicenca(chave: chaveDigitada)
                    }) {
                        if auth.carregando {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .frame(maxWidth: .infinity)
                                .padding(14)
                        } else {
                            Text("ACESSAR O PODER")
                                .bold()
                                .frame(maxWidth: .infinity)
                                .padding(14)
                        }
                    }
                    .background(
                        LinearGradient(
                            gradient: Gradient(colors: [Color.purple, Color(red: 0.45, green: 0.0, blue: 0.9)]),
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .foregroundColor(.white)
                    .cornerRadius(10)
                    .shadow(color: Color.purple.opacity(0.6), radius: 8, x: 0, y: 0)
                    .disabled(auth.carregando)
                }
                .padding(20)
                .background(Color.black.opacity(0.65))
                .cornerRadius(18)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.purple.opacity(0.5), lineWidth: 1)
                )
                .overlay(BordaNeonLED(raio: 18))
                .padding(.horizontal, 20)
                Spacer()
            }
        }
    }
}

// ==========================================
// 3. BORDA NEON COM LED GIRANDO
// ==========================================
struct BordaNeonLED: View {
    var raio: CGFloat = 18
    var espessura: CGFloat = 3
    var segundosPorVolta: Double = 15
    var comBrilho: Bool = false

    private var gradiente: Gradient {
        Gradient(stops: [
          .init(color: .clear, location: 0.0),
          .init(color: .clear, location: 0.50),
          .init(color: Color.red.opacity(0.6), location: 0.65),
          .init(color: Color.orange, location: 0.78),
          .init(color: Color.pink, location: 0.90),
          .init(color: .white, location: 0.99),
          .init(color: .clear, location: 1.0)
        ])
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { contexto in
            let tempo = contexto.date.timeIntervalSinceReferenceDate
            let fracao = tempo.truncatingRemainder(dividingBy: segundosPorVolta) / segundosPorVolta
            let angulo = Angle.degrees(fracao * 360)

            ZStack {
                if comBrilho {
                    // brilho borrado por trás
                    RoundedRectangle(cornerRadius: raio)
                        .strokeBorder(
                            AngularGradient(gradient: gradiente, center: .center, angle: angulo),
                            lineWidth: espessura + 2
                        )
                        .blur(radius: 6)
                }

                // linha nítida do LED
                RoundedRectangle(cornerRadius: raio)
                    .strokeBorder(
                        AngularGradient(gradient: gradiente, center: .center, angle: angulo),
                        lineWidth: espessura
                    )
            }
        }
        .allowsHitTesting(false)
    }
}
    }
}

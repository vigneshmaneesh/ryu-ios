"""Reproducible MeloNX + Ryubing integration. Never runs supplied build scripts."""
import argparse
import base64
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tarfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DEST = ROOT / 'ios/build/melonx'
GIT = ROOT / 'ios/build/melonx-merge.git'
MELO = '13700519f3abc4e6d7ed8a065b118b2cc59bcd67'
RYU = 'a33bbeead07cfdfed54f5a18f72392c688d8e280'
BASE = '69c22a744e14b2dcc5e2e1ee6f85d305a56a9403'
# Shown in Settings > About. Raise RYU_APP_VERSION for owner-facing releases; the build number
# is the CI run number. Update RYU_VERSION/RYU_BACKPORTS whenever RYU or the backports change.
# Keep x.y.z: AppRootView compares Float(version), and a Float-parsable value such as '1.0' would
# count as an upgrade and show the setup sheet again on existing installs.
RYU_APP_VERSION = '1.0.0'
RYU_VERSION = '1.4.18'
RYU_BACKPORTS = ''
# Source trees of the three commits above. CI reads them, and their merge, from this repository's
# PINS_BRANCH, so builds never depend on the upstream hosts being reachable. Every Ryubing version has
# a branch of its own, so an older app version can still be rebuilt. update_ryubing.py sets these.
MELO_TREE = '82a29e6f593f6244869481e9a489b8d5154175fe'
RYU_TREE = '40d83975c8280d6d4bc2d4c49faab3bbbfd1b349'
BASE_TREE = '17040761c16b5d7bf0d3e55d9334b139f2e1390d'
PINS_URL = (os.environ.get('GITHUB_SERVER_URL', 'https://github.com') + '/'
            + os.environ.get('GITHUB_REPOSITORY', 'vigneshmaneesh/ryu-ios') + '.git')
# The automatic merge takes Ryubing's side of every conflict and drops the files Ryubing deleted.
# PORT_PATCH then restores the MeloNX/iOS behaviour that this loses, on the 1.4 code layout.
MERGED_TREE = 'abdfccfe36462a9164496026219c2e1844854f5b'
PORT_PATCH = HERE / 'ryubing-port.patch'
PINS_BRANCH = 'upstream-pins-' + RYU_VERSION
PINS_REF = 'refs/pins/' + PINS_BRANCH
LIBHAC_PACKAGE = HERE / 'LocalPackages/ryujinx.libhac.0.21.0-alpha.133.nupkg'
LIBHAC_SHA512 = 'Yvuwdo+us8XvmxxNBXcrDelXXyzY6ceiaX/I72VM+RVL9ng0A994usncH3ERkIxhR+qnmI3S9OCORXoCqCgSzQ=='

def git(*args, check=True):
    return subprocess.run(['git', '--git-dir=' + str(GIT), *args], check=check, capture_output=True)

def edit(path, old, new):
    target = DEST / path
    text = target.read_text(encoding='utf-8-sig')
    if old not in text:
        raise RuntimeError('Patch context changed: ' + path + ': ' + old[:80])
    target.write_text(text.replace(old, new), encoding='utf-8', newline='\n')

def tree_of(rev):
    result = git('rev-parse', '--verify', '--quiet', rev + '^{tree}', check=False)
    return result.stdout.decode().strip() if result.returncode == 0 else None

def pinned_snapshot():
    """The repository's PINS_BRANCH: tip^1 has MeloNX's tree, tip^2 Ryubing's, tip^3 their automatic
    merge, and their merge base the common ancestor's. Trees are verified by hash."""
    melo, ryu = PINS_REF + '^1', PINS_REF + '^2'
    if tree_of(melo) != MELO_TREE or tree_of(ryu) != RYU_TREE:
        return None
    base = git('merge-base', melo, ryu, check=False)
    if base.returncode != 0 or tree_of(base.stdout.decode().strip()) != BASE_TREE:
        return None
    return melo, ryu

def pinned_sources(offline):
    # 1. Real upstream commits, e.g. a local cache built from the original repositories.
    ancestry = git('merge-base', MELO, RYU, check=False)
    if ancestry.returncode == 0 and ancestry.stdout.decode().strip() == BASE:
        return MELO, RYU
    # 2. The project's own snapshot of the same trees, fetched only from this GitHub repository.
    snapshot = pinned_snapshot()
    if snapshot is None and not offline:
        git('fetch', '--no-tags', PINS_URL, '+refs/heads/' + PINS_BRANCH + ':' + PINS_REF)
        snapshot = pinned_snapshot()
    if snapshot is None:
        raise RuntimeError('Pinned MeloNX/Ryubing sources are unavailable or do not match the expected trees')
    return snapshot

def apply_console_home(swift):
    """Console-style home screen (overlay UI/Main/GamesList/ConsoleHome). On by default;
    Settings > Console Home switches back to MeloNX's Library and Settings tabs."""
    edit(swift + 'UI/Main/ContentView.swift',
         '''        TabView(selection: $selectedTab) {
            GamesListView()
                .tabItem { Label("Library", systemImage: "gamecontroller.fill") }
                .tag(Tab.games)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(Tab.settings)
        }
        .accentColor(theme.accent.primary)''',
         '''        ZStack {
            if nativeSettingsManager.consoleHome(true).value {
                GamesListView()
            } else {
                TabView(selection: $selectedTab) {
                    GamesListView()
                        .tabItem { Label("Library", systemImage: "gamecontroller.fill") }
                        .tag(Tab.games)

                    SettingsView()
                        .tabItem { Label("Settings", systemImage: "gear") }
                        .tag(Tab.settings)
                }
            }
        }
        .accentColor(theme.accent.primary)''')
    games = swift + 'UI/Main/GamesList/GamesListView.swift'
    edit(games,
         '''            VStack {
                if ryujinxController.games.isEmpty {''',
         '''            VStack {
                if nativeSettings.consoleHome(true).value {
                    consoleHomeScreen
                        .toolbar(.hidden, for: .navigationBar)
                } else if ryujinxController.games.isEmpty {''')
    # The console home shows the JIT dot in its own status bar.
    edit(games, '            if ryujinxController.isJITEnabled {',
         '            if ryujinxController.isJITEnabled && !nativeSettings.consoleHome(true).value {')
    # Every launch (home row, library grid, shortcuts, auto-resume) updates the most-recent-first row.
    edit(swift + 'Core/RyujinxController.swift', '    func startGame(_ game: GameInfo) {\n',
         '    func startGame(_ game: GameInfo) {\n        MainViewController.reclaimControllerInput()\n')
    # Stamp only launches that are accepted, so a refused second start is not recorded as played.
    edit(swift + 'Core/RyujinxController.swift',
         '        guard !emulationThreadActive, !isRunning.hasStarted() else { return }\n',
         '        guard !emulationThreadActive, !isRunning.hasStarted() else { return }\n'
         '        ConsoleRecents.stamp(game)\n')
    # Controller input only reaches the app while MainViewController (a GCEventViewController)
    # holds the first responder; sheets and pickers take it and do not always give it back.
    # See overlay ConsoleHome/ControllerFocus.swift.
    app = swift + 'UI/MeloNXApp.swift'
    edit(app, '''    override func viewDidLoad() {
        super.viewDidLoad()

        controllerUserInteractionEnabled = false
''', '''    let controllerResponder = ConsoleResponderView(frame: .zero)
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        MainViewController.reclaimControllerInput()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        controllerUserInteractionEnabled = false
        MainViewController.current = self
        startControllerFocusWatch()
''')
    edit(swift + 'Core/Controllers/ControllerManager.swift', '        menuNavigator = navigator\n',
         '        menuNavigator = navigator\n        MainViewController.reclaimControllerInput()\n')
    # Only console Settings opts into B to close. Keep the in-game editor unchanged
    # and leave every button available while the mapping screen captures an input.
    mapping = swift + 'UI/Main/Settings/Elements/Controller/ControllerMappingView.swift'
    edit(mapping, '    init(controller: BaseController, playerIndex: Int) {',
         '''    private let consoleClose: (@MainActor () -> Void)?

    init(controller: BaseController, playerIndex: Int, consoleClose: (@MainActor () -> Void)? = nil) {
        self.consoleClose = consoleClose''')
    edit(mapping, '            .onAppear {\n                mapping = ControllerMappingStore.shared.mapping(for: controller)',
         '''            .background {
                if let consoleClose, listening == nil {
                    Color.clear.consoleSheetBack(consoleClose)
                }
            }
            .onAppear {
                mapping = ControllerMappingStore.shared.mapping(for: controller)''')
    # Files can also close by dragging the form sheet down. Complete that path
    # once, even if the document picker calls its cancellation delegate too.
    picker = swift + 'Common/FileImporter.swift'
    edit(picker, 'NSObject, ObservableObject, UIDocumentPickerDelegate {',
         'NSObject, ObservableObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {')
    edit(picker, '            currentCompletion?(.failure(error))\n            return',
         '            currentCompletion?(.failure(error))\n            cleanup()\n            return')
    edit(picker, '            topViewController.present(documentPicker, animated: true)',
         '''            guard documentPicker === self.currentDocumentPicker else { return }
            topViewController.present(documentPicker, animated: true)
            documentPicker.presentationController?.delegate = self
            if documentPicker.presentingViewController == nil {
                self.documentPickerWasCancelled(documentPicker)
            }''')
    edit(picker, '    private func cleanup() {\n',
         '''    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let picker = currentDocumentPicker, presentationController.presentedViewController === picker else { return }
        documentPickerWasCancelled(picker)
    }

    private func cleanup() {
        MainViewController.reclaimControllerInput()
''')
    for method in ['documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL])',
                   'documentPickerWasCancelled(_ controller: UIDocumentPickerViewController)']:
        signature = '    func ' + method + ' {\n'
        edit(picker, signature, signature + '        guard controller === currentDocumentPicker else { return }\n')
    # A deleted game must leave the library at once, or its tile can still be started.
    # Only its entry is removed; a full rescan would stall the UI on large libraries.
    edit(games, '            try fileManager.removeItem(at: game.fileURL)\n',
         '            try fileManager.removeItem(at: game.fileURL)\n'
         '            ryujinxController.games.removeAll { $0.fileURL == game.fileURL }\n')
    # The controller's + (menu/start) button opens a game's Options.
    menu = swift + 'Core/Controllers/Menu/'
    # ConsolePadState.swift owns the shared event enum and the testable button transitions.
    edit(menu + 'MenuNavigator.swift', 'enum MenuNavigation {\n    case up, down, left, right\n    case confirm, cancel\n}', '')
    edit(menu + 'MenuNavigator.swift', '''    private static let buttonEvents: [VirtualControllerButton: MenuNavigation] = [
        .dPadUp: .up,
        .dPadDown: .down,
        .dPadLeft: .left,
        .dPadRight: .right,
        .leftShoulder: .left,
        .rightShoulder: .right,
        .A: .confirm,
        .B: .cancel,
    ]''', '')
    edit(menu + 'MenuNavigator.swift', 'Self.buttonEvents[button]',
         'ConsoleMenuButtons.event(for: button, confirmsWithB: ConsoleMenuButtons.confirmsWithB)')
    # Only change menu handlers. Emulation and the binding editor retain the saved layout.
    menu_inputs = '''    private func installMenuHandlers(_ mapping: ControllerMapping) {
        for input in PhysicalInput.allCases where input != .unbound {
            let targets = mapping.emulatedButtons(for: input)'''
    edit(swift + 'Core/Controllers/NativeController.swift', menu_inputs,
         menu_inputs.replace('mapping.emulatedButtons(for: input)', 'ConsoleMenuButtons.targets(for: input, in: mapping)'))
    edit(menu + 'MenuFocusScope.swift', 'case .confirm, .cancel: return', 'case .confirm, .cancel, .options: return')
    edit(menu + 'MenuFocusView.swift', '            onCancel?()\n',
         '            onCancel?()\n\n        case .options:\n            break\n')
    edit(games, '        case .up, .down, .cancel:', '        case .up, .down, .cancel, .options:')
    edit(swift + 'UI/Main/Settings/SettingsView.swift',
         '                Picker("Library View", selection:',
         '''                NativeToggleRow("Console Home", icon: "square.grid.3x1.below.line.grid.1x2",
                                isOn: nativeSettingsManager.consoleHome(true).projectedValue,
                                info: "Shows your games as a console-style home screen: a row of game tiles with a button dock below. Turn off for the classic Library and Settings tabs.")
                NativeToggleRow(ConsoleMenuButtons.confirmTitle, icon: "b.circle.fill",
                                isOn: Binding(get: { ConsoleMenuButtons.confirmsWithB },
                                              set: { UserDefaults.standard.set($0, forKey: ConsoleMenuButtons.confirmKey) }),
                                info: ConsoleMenuButtons.confirmDetail)
                NativeToggleRow("Menu Sounds", icon: "speaker.wave.2.fill",
                                isOn: Binding(get: { UserDefaults.standard.object(forKey: "consoleHomeSounds") as? Bool ?? true },
                                              set: { UserDefaults.standard.set($0, forKey: "consoleHomeSounds") }),
                                info: "Plays a short tick when the cursor moves on the console home. Follows the silent switch.")

                Picker("Library View", selection:''')
    # Settings > About shows the Ryu release and the exact engine sources of this build.
    melonx_version = re.search(r'MARKETING_VERSION = ([\d.]+);',
                               (DEST / 'src/MeloNX/MeloNX.xcodeproj/project.pbxproj').read_text(encoding='utf-8')).group(1)
    (DEST / swift / 'UI/Main/GamesList/ConsoleHome/RyuBuildInfo.swift').write_text(f'''//
//  RyuBuildInfo.swift
//  MeloNX
//
//  Generated by ios/MeloIntegration/prepare.py. Do not edit.
//

import Foundation

enum RyuBuildInfo {{
    static let version = "{RYU_APP_VERSION}"
    static let ryubingVersion = "{RYU_VERSION}"
    static let ryubingCommit = "{RYU[:7]}"
    static let ryubingBackports = "{RYU_BACKPORTS}"
    static let melonxCommit = "{MELO[:7]}"
    static let melonxVersion = "{melonx_version}"

    /// The CI run number, which is the integration build number.
    static var build: String {{
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }}
}}
''', encoding='utf-8', newline='\n')
    # Console Settings > Interface > Appearance overrides the theme's light or dark choice;
    # picking a theme in the classic Settings hands control back to the theme.
    themes = swift + 'Common/Themes/ThemeManager.swift'
    edit(themes, '''    func select(_ theme: AppTheme) {
        withAnimation''', '''    func select(_ theme: AppTheme) {
        UserDefaults.standard.removeObject(forKey: "consoleAppearance")
        withAnimation''')
    edit(themes, '''struct ThemedViewModifier: ViewModifier {
    @ObservedObject var manager: ThemeManager = .shared
''', '''struct ThemedViewModifier: ViewModifier {
    @ObservedObject var manager: ThemeManager = .shared
    @AppStorage("consoleAppearance") private var consoleAppearance = ""
''')
    edit(themes, '''            .preferredColorScheme(
                manager.currentTheme.backgroundStyle == .systemDefault ? nil : manager.currentTheme.isDark ? .dark : .light
            )
    }
''', '''            .modifier(ConsoleAppearance(scheme: resolvedColorScheme))
    }

    private var resolvedColorScheme: ColorScheme? {
        switch consoleAppearance {
        case "automatic": return nil
        case "light": return .light
        case "dark": return .dark
        default:
            return manager.currentTheme.backgroundStyle == .systemDefault ? nil : manager.currentTheme.isDark ? .dark : .light
        }
    }
''')
    # Rotation must not clear the window's explicit appearance.
    edit(swift + 'Common/OrientationManager.swift',
         '        AlertHandlers.topWindow().overrideUserInterfaceStyle = .unspecified\n', '')
    edit(themes, 'private struct ThemedBackgroundView: View {',
         'private struct ThemedBackgroundView: View {\n    @AppStorage("consoleAppearance") private var appearance = ""')
    edit(themes, 'manager.currentTheme.backgroundStyle.makeBackground()',
         '(appearance.isEmpty ? manager.currentTheme.backgroundStyle : BackgroundStyle.systemDefault).makeBackground()')
    # The add-on managers open from the console Options panel; B closes them like Settings' sheets.
    for sheet in ['DLCManagerSheet', 'UpdateManagerSheet', 'ModsManagerSheet']:
        edit(games, f'                {sheet}(game: game)\n',
             f'                {sheet}(game: game)\n'
             '                    .consoleSheetBack { activeSheet = nil }\n')
    # Display text only: enum cases, raw values and saved keys stay the same.
    edit(mapping, 'Section("Left Joy-Con")', 'Section("Left Buttons")')
    edit(mapping, 'Section("Right Joy-Con")', 'Section("Right Buttons")')
    models = swift + 'Core/Models/Options/NativeModels.swift'
    for old, new in [('Pro Controller', 'Full Controller'), ('Joy-Con Pair', 'Controller Pair'),
                     ('Joy-Con Left', 'Left Controller'), ('Joy-Con Right', 'Right Controller'),
                     ('Poké Ball', 'Ball Controller')]:
        edit(models, f'return String(localized: "{old}")', f'return String(localized: "{new}")')
    # Firmware errors and first-run pages are shown in console mode too.
    edit(swift + 'Core/Extensions/RyujinxController+Firmware.swift',
         'dumped from a modded Nintendo Switch.")', 'dumped from your own modded console.")')
    edit(swift + 'Core/Extensions/RyujinxController+Firmware.swift',
         'Use a Zip or XCI dumped from a modded Nintendo Switch."', 'Use a Zip or XCI dumped from your own modded console."')
    for page in ['FirmwareView', 'KeysView']:
        edit(swift + f'UI/OnBoarding/Pages/{page}.swift',
             'Required to be dumped from a Modded Nintendo Switch.', 'Must be dumped from your own modded console.')
    # Firmware avatars: an exception escaping an UnmanagedCallersOnly export terminates the
    # app (no firmware, missing keys or a damaged archive), and the native copies were never freed.
    edit('src/Ryujinx.Library/Library.cs', '''        public static unsafe AvatarArray GetAvatars()
        {
            var avatars = AvatarLoader.LoadAvatars(_contentManager, _virtualFileSystem);
''', '''        public static unsafe AvatarArray GetAvatars()
        {
            Dictionary<string, byte[]> avatars;
            try
            {
                // Nothing reads the installed firmware's content entries until a game, the firmware
                // version or an install does, so in a fresh session the avatar archive is not listed yet.
                if (string.IsNullOrEmpty(_contentManager.GetInstalledContentPath(0x010000000000080A, Ryujinx.Horizon.Sdk.Ncm.Types.StorageId.BuiltInSystem, NcaContentType.Data)))
                {
                    _contentManager.LoadEntries();
                }
                avatars = AvatarLoader.LoadAvatars(_contentManager, _virtualFileSystem);
            }
            catch (Exception ex)
            {
                Logger.Warning?.Print(LogClass.Application, $"Firmware avatars unavailable: {ex.Message}");
                return new AvatarArray { Count = 0, Avatars = null };
            }
''')
    # The other account exports: an exception (a failed Profiles.json save, a missing manager) must
    # not terminate the app. The console Profiles page re-reads the user list to report failures.
    edit('src/Ryujinx.Library/Library.cs', '''            _accountManager.AddUser(name, image);
        }''', '''            try
            {
                _accountManager.AddUser(name, image);
            }
            catch (Exception error)
            {
                Console.WriteLine($"[Profiles] Create failed: {error.Message}");
            }
        }''')
    edit('src/Ryujinx.Library/Library.cs', '''            Ryujinx.Horizon.Sdk.Account.Types.Uid userIdObj = new(name);
            _accountManager.DeleteUser(userIdObj);''', '''            try
            {
                _accountManager.DeleteUser(new Ryujinx.Horizon.Sdk.Account.Types.Uid(name));
            }
            catch (Exception error)
            {
                Console.WriteLine($"[Profiles] Delete failed: {error.Message}");
            }''')
    edit('src/Ryujinx.Library/Library.cs', '''            Ryujinx.Horizon.Sdk.Account.Types.Uid userIdObj = new(name);
            _accountManager.CloseUser(userIdObj);''', '''            try
            {
                _accountManager.CloseUser(new Ryujinx.Horizon.Sdk.Account.Types.Uid(name));
            }
            catch (Exception error)
            {
                Console.WriteLine($"[Profiles] Close failed: {error.Message}");
            }''')
    edit('src/Ryujinx.Library/Library.cs', '''        public static void RefreshAccountManager()
        {
            _accountManager.Refresh();
        }''', '''        public static void RefreshAccountManager()
        {
            try
            {
                _accountManager?.Refresh();
            }
            catch (Exception error)
            {
                Console.WriteLine($"[Profiles] Refresh failed: {error.Message}");
            }
        }''')
    bridge = swift + 'Core/Ryujinx.swift'
    edit(bridge, '''        let avatarArray = self.avatars
        let count = Int(avatarArray.Count)
''', '''        let avatarArray = self.avatars
        defer { free_avatars(avatarArray) }
        let count = Int(avatarArray.Count)
''')
    # An icon that does not decode would be an empty UIImage, and drawing one over a colour fails.
    edit(bridge, '                result.append(Avatar(icon: image ?? UIImage(), name: filename))\n',
         '                if let image, image.size.width > 0, image.size.height > 0 {\n'
         '                    result.append(Avatar(icon: image, name: filename))\n'
         '                }\n')
    edit(bridge, '''                let imagePtr = bufferpointer.baseAddress!.assumingMemoryBound(to: UInt8.self)
''', '''                guard let base = bufferpointer.baseAddress else { return }
                let imagePtr = base.assumingMemoryBound(to: UInt8.self)
''')
    # (Upstream's blank lines carry 8 spaces; they are spelled out to keep this file free of trailing spaces.)
    edit(swift + 'UI/Main/Accounts/AvatarGridView.swift', '\n'.join([
        '    func withBackground(color: UIColor) -> UIImage? {',
        '        let rect = CGRect(origin: .zero, size: size)',
        ' ' * 8,
        '        UIGraphicsBeginImageContextWithOptions(size, false, scale)',
        '        guard let context = UIGraphicsGetCurrentContext() else { return nil }',
        ' ' * 8,
        '        context.setFillColor(color.cgColor)',
        '        context.fill(rect)',
        ' ' * 8,
        '        draw(in: rect)',
        ' ' * 8,
        '        let result = UIGraphicsGetImageFromCurrentImageContext()',
        '        UIGraphicsEndImageContext()',
        '        return result',
        '    }']), '''    func withBackground(color: UIColor) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(rect)
            draw(in: rect)
        }
    }''')
    edit(bridge, '@_silgen_name("get_avatars")\nfileprivate func get_avatars() -> AvatarArrayC\n',
         '@_silgen_name("get_avatars")\nfileprivate func get_avatars() -> AvatarArrayC\n\n'
         '@_silgen_name("free_avatars")\nfileprivate func free_avatars(_ avatars: AvatarArrayC)\n')

def apply_ldn_unicast_discovery(swift):
    """ldn_mitm finds games by UDP broadcast, which iOS only allows with Apple's managed multicast
    entitlement (not available to sideloaded apps). On iOS, scans and a hosted game's announcements
    are also sent as unicast to every address in the local subnet (at most a /24). Desktop ldn_mitm
    answers a unicast Scan to its sender and keeps any ScanResponse it receives, so no change is
    needed on the other side. Other platforms are unchanged."""
    ldn = 'src/Ryujinx.Horizon/Sdk/Ldn/LdnMitm/'
    edit(ldn + 'Proxy/LdnProxyUdpServer.cs', '''            OptionSendBufferSize = LanProtocol.TxBufferSizeMax;

            Start();''', '''            OptionSendBufferSize = LanProtocol.TxBufferSizeMax;

            try
            {
                Start();
            }
            catch
            {
                // A failed bind must not leave this half-built server subscribed to the protocol.
                Socket?.Dispose();
                Dispose();
                throw;
            }''')
    edit(ldn + 'Proxy/LdnProxyUdpServer.cs', '''        public bool SendPacketAsync(EndPoint endpoint, byte[] data)
        {''', '''        /// Sends one datagram to each endpoint from the bound socket (so replies come back to this
        /// server). Unreachable hosts are expected and skipped quietly.
        public int SendUnicast(IPEndPoint[] endpoints, byte[] data)
        {
            System.Net.Sockets.Socket socket = Socket;
            if (socket == null || !IsStarted)
            {
                return 0;
            }

            int sent = 0;
            foreach (IPEndPoint endpoint in endpoints)
            {
                try
                {
                    if (socket.SendTo(data, endpoint) == data.Length)
                    {
                        sent++;
                    }
                }
                catch (SocketException)
                {
                }
                catch (ObjectDisposedException)
                {
                    break;
                }
            }

            return sent;
        }

        public bool SendPacketAsync(EndPoint endpoint, byte[] data)
        {''')
    edit(ldn + 'LanProtocol.cs', '''        public int SendBroadcast(ILdnSocket s, LanPacketType type, int port)
        {''', '''        public int SendUnicast(LdnProxyUdpServer s, LanPacketType type, byte[] data, IPEndPoint[] endPoints)
        {
            return s.SendUnicast(endPoints, PreparePacket(type, data));
        }

        public int SendBroadcast(ILdnSocket s, LanPacketType type, int port)
        {''')
    d = ldn + 'LanDiscovery.cs'
    edit(d, '''        private readonly AutoResetEvent _apConnected = new(false);
''', '''        private readonly AutoResetEvent _apConnected = new(false);

        private const int AdvertiseIntervalMs = 1000;
        /// iOS only: every other address in the local subnet, for unicast discovery.
        private readonly IPEndPoint[] _unicastPeers;
        /// The real subnet is wider than the /24 that unicast covers, so scans also try broadcast.
        private readonly bool _wideSubnet;
        private Timer _advertiseTimer;
''')
    edit(d, '''        private static NetworkInfo GetEmptyNetworkInfo()
        {''', '''        // Every host address in the local subnet except our own, capped to the local /24.
        private static IPEndPoint[] GetUnicastPeers(IPAddress address, IPAddress mask)
        {
            byte[] a = address.GetAddressBytes();
            byte[] m = mask.GetAddressBytes();
            if (a.Length != 4 || m.Length != 4)
            {
                return [];
            }

            uint ip = (uint)(a[0] << 24 | a[1] << 16 | a[2] << 8 | a[3]);
            uint netmask = (uint)(m[0] << 24 | m[1] << 16 | m[2] << 8 | m[3]);
            if (netmask < 0xFFFFFF00)
            {
                netmask = 0xFFFFFF00;
            }

            uint network = ip & netmask;
            uint broadcast = network | ~netmask;
            List<IPEndPoint> peers = [];
            for (uint host = network + 1; host < broadcast; host++)
            {
                if (host != ip)
                {
                    peers.Add(new IPEndPoint(new IPAddress(new[] { (byte)(host >> 24), (byte)(host >> 16), (byte)(host >> 8), (byte)host }), DefaultPort));
                }
            }

            return peers.ToArray();
        }

        private static NetworkInfo GetEmptyNetworkInfo()
        {''')
    edit(d, '''            LocalBroadcastAddr = GetBroadcastAddress(ipAddress, ipv4Mask);
''', '''            LocalBroadcastAddr = GetBroadcastAddress(ipAddress, ipv4Mask);
            _unicastPeers = OperatingSystem.IsIOS() ? GetUnicastPeers(ipAddress, ipv4Mask) : [];
            byte[] maskBytes = ipv4Mask.GetAddressBytes();
            _wideSubnet = maskBytes.Length == 4 && maskBytes[2] != 0xFF;
            if (_unicastPeers.Length != 0)
            {
                Logger.Info?.PrintMsg(LogClass.ServiceLdn, $"LanDiscovery: unicast discovery across {_unicastPeers.Length} subnet addresses");
            }
''')
    # Binding to the broadcast address may fail on iOS; ldn_mitm must still start on the local address.
    edit(d, '''                    _udp2 = new LdnProxyUdpServer(_protocol, LocalBroadcastAddr, DefaultPort);
''', '''                    try
                    {
                        _udp2 = new LdnProxyUdpServer(_protocol, LocalBroadcastAddr, DefaultPort);
                    }
                    catch (Exception ex) when (OperatingSystem.IsIOS())
                    {
                        Logger.Warning?.PrintMsg(LogClass.ServiceLdn, $"Broadcast listener unavailable, using unicast discovery: {ex.Message}");
                        _udp2 = null;
                    }
''')
    edit(d, '''            _udp.ClearScanResults();

            if (_protocol.SendBroadcast(_udp, LanPacketType.Scan, DefaultPort) < 0)
            {
                return [];
            }
''', '''            LdnProxyUdpServer udp = _udp;
            if (udp == null)
            {
                return [];
            }

            udp.ClearScanResults();

            if (_unicastPeers.Length != 0)
            {
                // Hosts answer a unicast Scan with a ScanResponse to this socket.
                _protocol.SendUnicast(udp, LanPacketType.Scan, [], _unicastPeers);
                if (_wideSubnet)
                {
                    // Quietly: where iOS blocks broadcast, the async path would log an error every scan.
                    _protocol.SendUnicast(udp, LanPacketType.Scan, [], [new IPEndPoint(LocalBroadcastAddr, DefaultPort)]);
                }
            }
            else if (_protocol.SendBroadcast(udp, LanPacketType.Scan, DefaultPort) < 0)
            {
                return [];
            }
''')
    edit(d, "            foreach (KeyValuePair<ulong, NetworkInfo> item in _udp.GetScanResults())",
         "            foreach (KeyValuePair<ulong, NetworkInfo> item in udp.GetScanResults())")
    edit(d, '''            NetworkInfo.Ldn.NodeCount++;

            _parent.InvokeNetworkChange(NetworkInfo, true);

            return true;''', '''            NetworkInfo.Ldn.NodeCount++;

            _parent.InvokeNetworkChange(NetworkInfo, true);

            StartAdvertising();

            return true;''')
    edit(d, '''        public void DestroyNetwork()
        {
''', '''        // Peers that only broadcast their scans never reach an iOS host, so while hosting with free
        // slots, push the game's ScanResponse to every subnet address; ldn_mitm keeps any it receives.
        private void StartAdvertising()
        {
            if (_unicastPeers.Length == 0)
            {
                return;
            }

            _advertiseTimer?.Dispose();
            _advertiseTimer = new Timer(_ => AdvertiseOnce(), null, 0, AdvertiseIntervalMs);
        }

        private void StopAdvertising()
        {
            _advertiseTimer?.Dispose();
            _advertiseTimer = null;
        }

        private void AdvertiseOnce()
        {
            try
            {
                LdnProxyUdpServer udp = _udp;
                if (udp == null || !IsHost)
                {
                    return;
                }

                byte[] info;
                lock (_lock)
                {
                    if (NetworkInfo.Ldn.NodeCount >= NetworkInfo.Ldn.NodeCountMax)
                    {
                        return;
                    }

                    info = SpanHelpers.AsSpan<NetworkInfo, byte>(ref NetworkInfo).ToArray();
                }

                _protocol.SendUnicast(udp, LanPacketType.ScanResponse, info, _unicastPeers);
            }
            catch (Exception ex)
            {
                Logger.Warning?.PrintMsg(LogClass.ServiceLdn, $"LanDiscovery advertise failed: {ex.Message}");
            }
        }

        public void DestroyNetwork()
        {
            StopAdvertising();

''')
    edit(d, '''        public void DisconnectAndStop()
        {
''', '''        public void DisconnectAndStop()
        {
            StopAdvertising();

''')
    edit(d, '''        public void Dispose()
        {
            if (_initialized)''', '''        public void Dispose()
        {
            StopAdvertising();

            if (_initialized)''')

    # The LAN interface: prefer Wi-Fi/Ethernet over cellular, VPN tunnels (LocalDevVPN) and
    # peer-to-peer links, and do not save a fallback over the player's chosen interface.
    opts = swift + 'Core/Models/Options/Options.swift'
    edit(opts, '''    interfaces.sort {
        if $0.name == "en0" { return true }
        if $1.name == "en0" { return false }
        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }''', '''    interfaces.sort {
        let left = lanInterfaceRank($0.name), right = lanInterfaceRank($1.name)
        if left != right { return left < right }
        return $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }''')
    edit(opts, '''struct IPv4NetworkInterface: Hashable {''', '''/// Lower is a better LAN play interface: en0 (Wi-Fi), other Ethernet, bridges, then cellular,
/// VPN tunnels and Apple peer-to-peer links, which other players cannot reach.
func lanInterfaceRank(_ name: String) -> Int {
    if name == "en0" { return 0 }
    if name.hasPrefix("en") { return 1 }
    if name.hasPrefix("bridge") { return 2 }
    for prefix in ["pdp_ip", "utun", "ipsec", "awdl", "llw", "ap"] where name.hasPrefix(prefix) { return 4 }
    return 3
}

struct IPv4NetworkInterface: Hashable {''')
    edit(opts, '''        let requestedInterfaceId = preferredInterfaceId ?? multiplayerLanInterfaceId
        let selectedInterface = interfaces.first(where: { $0.name == requestedInterfaceId }) ?? interfaces.first
''', '''        let requestedInterfaceId = preferredInterfaceId ?? multiplayerLanInterfaceId
        var matched = interfaces.first(where: { $0.name == requestedInterfaceId })
        // Older builds saved a cellular fallback when the app started off Wi-Fi. Cellular cannot reach LAN
        // players, so a saved cellular id loses to Wi-Fi whenever settings resolve without an explicit pick.
        if preferredInterfaceId == nil, let current = matched, current.name.hasPrefix("pdp_ip"),
           let lan = interfaces.first, lanInterfaceRank(lan.name) < 4 {
            matched = nil
        }
        let selectedInterface = matched ?? interfaces.first
''')
    edit(opts, '''        multiplayerLanInterfaceId = selectedInterface.name
        multiplayerLanInterfaceAddress = selectedInterface.address''', '''        // Keep the saved choice when it is only missing for now; use the fallback for this session.
        if matched != nil
            || (multiplayerLanInterfaceId == "0" && lanInterfaceRank(selectedInterface.name) < 4)
            || (multiplayerLanInterfaceId.hasPrefix("pdp_ip") && lanInterfaceRank(selectedInterface.name) < 4) {
            multiplayerLanInterfaceId = selectedInterface.name
        }
        multiplayerLanInterfaceAddress = selectedInterface.address''')
    # Ask for Local Network access before the first game uses the LAN (see LocalNetworkAccess.swift).
    edit(swift + 'Core/RyujinxController.swift',
         '        settings.resolveMultiplayerLanInterface(preferredInterfaceId: preferredNetworkInterfaceId)\n',
         # Resolve the saved choice the way loading does (a stale cellular id loses to Wi-Fi); this
         # copy is local to the launch, so nothing is saved.
         '        if settings.multiplayerLanInterfaceId == "0" { settings.multiplayerLanInterfaceId = preferredNetworkInterfaceId }\n'
         '        settings.resolveMultiplayerLanInterface()\n'
         '        if settings.ldnMitm || settings.enableInternetAccess {\n'
         '            LocalNetworkAccess.request(address: settings.multiplayerLanInterfaceAddress,\n'
         '                                       subnetMask: settings.multiplayerLanInterfaceSubnetMask)\n'
         '        }\n')


def verify_libhac_package():
    digest = hashlib.sha512(LIBHAC_PACKAGE.read_bytes()).digest()
    if base64.b64encode(digest).decode() != LIBHAC_SHA512:
        raise RuntimeError('Unexpected Ryujinx.LibHac package hash')

def extract_merge(dest, tree, base, ryu):
    """Writes the automatic merge to dest, without the source files that Ryubing removed."""
    dest.mkdir(parents=True)
    with tarfile.open(fileobj=io.BytesIO(git('archive', tree).stdout)) as archive:
        archive.extractall(dest, filter='data')
    removed = git('diff', '--no-renames', '--diff-filter=D', '--name-only', '-z', base, ryu).stdout.decode()
    # Case-only renames look like deletions, but name a kept file on Windows and macOS.
    kept = {name.lower() for name in git('ls-tree', '-r', '--name-only', '-z', ryu).stdout.decode().split('\0')}
    for name in filter(None, removed.split('\0')):
        if name.startswith('src/') and name.lower() not in kept:
            (dest / name).unlink(missing_ok=True)

def prepare(offline=False):
    if not GIT.exists():
        subprocess.run(['git', 'init', '--bare', str(GIT)], check=True)
    melo, ryu = pinned_sources(offline)
    # A tree is named by its content, so one that is present is the reviewed merge. Merging again
    # could differ on another git version.
    if tree_of(MERGED_TREE) is None:
        merge = git('merge-tree', '--write-tree', '--messages', '-X', 'theirs', melo, ryu, check=False)
        if merge.returncode not in (0, 1):
            raise RuntimeError(merge.stderr.decode())
        if merge.stdout.decode().splitlines()[0] != MERGED_TREE:
            raise RuntimeError('The automatic merge changed; see update_ryubing.py')
    if DEST.exists():
        assert DEST.resolve().parent == (ROOT / 'ios/build').resolve()
        shutil.rmtree(DEST)
    extract_merge(DEST, MERGED_TREE, git('merge-base', melo, ryu).stdout.decode().strip(), ryu)
    # Outside any repository, so git resolves the patch paths against DEST alone.
    subprocess.run(['git', 'apply', '--whitespace=nowarn', str(PORT_PATCH)], cwd=DEST, check=True,
                   env={**os.environ, 'GIT_CEILING_DIRECTORIES': str(DEST.parent)})
    # Keep original archive/callback/native libraries; apply the focused JIT flow fix.
    overlay = HERE / 'overlay'
    if overlay.exists():
        shutil.copytree(overlay, DEST, dirs_exist_ok=True)
    # Upstream moved sparse-table selection out of AddressTable.CreateForArm;
    # retain MeloNX's iOS restriction at both new call sites.
    for backend in ('Jit/JitCpuContext.cs', 'LightningJit/LightningJitCpuContext.cs'):
        edit('src/Ryujinx.Cpu/' + backend,
             'bool sparse = memory.Type is not MemoryManagerType.SoftwareMmu and not MemoryManagerType.SoftwarePageTable;\n            IAddressTable<ulong> functionTable = sparse ? SparseAddressTable<ulong>.CreateForArm(for64Bit) : AddressTable<ulong>.CreateForArm(for64Bit);',
             'IAddressTable<ulong> functionTable = ArmAddressTableFactory.Create(memory.Type, for64Bit, System.OperatingSystem.IsIOS());')
    swift = 'src/MeloNX/MeloNX/'
    apply_jit_flow_fix(swift)
    apply_guest_ram_fix(swift)
    apply_live_docked_mode(swift)
    apply_profile_manager_fix(swift)
    apply_photo_export(swift)
    apply_upscale_presets(swift)
    apply_mip_chain_downscale_guard()
    apply_dyadic_render_scale()
    apply_small_target_scale_policy()
    apply_moltenvk_texture_view_bounds()
    apply_metal_fx_recovery(swift)
    apply_fsr_presentation_orientation()
    apply_upscaler_telemetry(swift)
    apply_metal_fx_presentation()
    apply_controller_motion_source(swift)
    apply_switch_vsync_frame_limit(swift)
    apply_runtime_overhead(swift)
    apply_live_render_settings(swift)
    apply_console_home(swift)
    remove_airplay(swift)
    apply_mod_switches(swift)
    apply_launch_game_match(swift)
    apply_session_data(swift)
    apply_game_settings(swift)
    remove_memorial(swift)
    remove_credits_section(swift)
    apply_ldn_unicast_discovery(swift)
    # The host menu is revealed only by a narrow top-edge strip above gameplay.
    # Replace the old hide switch, including existing saved values.
    edit(swift + 'UI/Main/Settings/SettingsView.swift',
         '''                NativeToggleRow("Menu Button (in-game)", icon: "arrow.left.circle",
                                isOn: nativeSettingsManager.showScreenShotButton(true).projectedValue,
                                info: "Shows an in-game menu button to exit, lock orientation (iPhone only), change aspect ratio, or change controllers.")''',
         '                LabeledContent("Menu Button (in-game)", value: "Tap top edge (6 seconds)")')
    path = DEST / (swift + 'Core/RyujinxController.swift')
    source = path.read_text(encoding='utf-8-sig')
    # Retain MeloNX's memory-capability gates. The final sideloader must grant
    # the requested entitlement, rather than letting startup fail deep in mmap.
    assert '        if !hasIncreasedMemoryLimitEntitlement {' in source
    assert '        if !hasExtendedVirtualAddressingEntitlement &&' in source
    source = source.replace('        if !hasIncreasedMemoryLimitEntitlement {',
                            '        print("[Memory] Capabilities: increased-memory-limit=\\(hasIncreasedMemoryLimitEntitlement), extended-virtual-addressing=\\(hasExtendedVirtualAddressingEntitlement)")\n        if !hasIncreasedMemoryLimitEntitlement {', 1)
    source = source.replace('return state == .entitlement',
                            'return state == .entitlement || state == .extendedEntitlement')
    source = source.replace('        Thread.detachNewThread {', '        let gameThread = Thread {', 1)
    needle = '\n        }\n    }\n    \n    \n    func redirectStdIOToFile()'
    assert needle in source
    source = source.replace(needle, '\n        }\n        gameThread.name = "Ryu emulation"\n        gameThread.stackSize = 8 * 1024 * 1024\n        gameThread.start()\n    }\n    \n    \n    func redirectStdIOToFile()', 1)
    path.write_text(source, encoding='utf-8', newline='\n')
    apply_game_thread_priority(swift)
    edit(swift + 'UI/Main/ContentView.swift',
         'MeloNX **REQUIRES** the Increased Memory Limit entitlement, Please follow the instructions on how to Install MeloNX and Enable the Entitlement.',
         'iOS has not granted this installation the Increased Memory Limit permission. Reinstall with AltStore Classic 2.2 or later, which supports requesting this permission.')
    edit(swift + 'UI/Main/ContentView.swift',
         'https://git.ryujinx.app/projects/MeloNX#how-to-install',
         'https://faq.altstore.io/release-notes/altstore')
    edit(swift + 'UI/Main/ContentView.swift',
         'The Extended Virtual Addressing entitlement is required for your device, Please read the Information on how to Install MeloNX and Enable the **PAID** Entitlement.',
         'iOS could not reserve the address space needed to start emulation. This installation does not have the Extended Virtual Addressing permission. Check the signing capabilities used to install the app.')
    # Provider selection is an integration default, not a JIT implementation patch.
    for path in (DEST / swift).rglob('*.swift'):
        source = path.read_text(encoding='utf-8-sig')
        updated = source.replace('jitProvider(JITProvider.disabled)', 'jitProvider(JITProvider.stikdebug)')
        if updated != source: path.write_text(updated, encoding='utf-8', newline='\n')
    edit('src/Ryujinx.Library/Window/WindowBase.cs',
         'Thread renderLoopThread = new(Render)', 'Thread renderLoopThread = new(Render, 8 * 1024 * 1024)')
    # Ryujinx.LibHac (the only package not on nuget.org) comes from the checked-in,
    # hash-verified copy instead of the community feed.
    verify_libhac_package()
    edit('nuget.config', 'https://starforgejo.dev/api/packages/Ryulynx/nuget/index.json',
         '../../MeloIntegration/LocalPackages')
    # Source generators execute on the build host; never inherit iOS/AOT globals.
    for project in (DEST / 'src').glob('*Generator*/*.csproj'):
        source = project.read_text(encoding='utf-8-sig')
        source = source.replace('<Project Sdk="Microsoft.NET.Sdk">',
            '<Project Sdk="Microsoft.NET.Sdk" TreatAsLocalProperty="PublishAot;PublishAotUsingRuntimePack;SelfContained;RuntimeIdentifier;IsAotCompatible;SupportedOSPlatformVersion">')
        source = source.replace('</Project>', '<PropertyGroup><PublishAot>false</PublishAot><PublishAotUsingRuntimePack>false</PublishAotUsingRuntimePack><SelfContained>false</SelfContained><RuntimeIdentifier></RuntimeIdentifier><IsAotCompatible>false</IsAotCompatible></PropertyGroup></Project>')
        project.write_text(source, encoding='utf-8', newline='\n')
    spec = importlib.util.spec_from_file_location('ryu_prepare', ROOT / 'ios/scripts/prepare_core.py')
    helper = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(helper)
    helper.SOURCE = DEST
    helper.generate_callback_pointers()
    # Carry forward the reproduced LibHac short-read fix for game inputs.
    stream = (ROOT / 'ios/Overlays/ReadOnlyGameStream.cs').read_text(encoding='utf-8-sig')
    # The virtual file system lives below HLE since Ryubing 1.4, and needs this type too.
    stream = stream.replace('namespace Ryujinx.HLE.Loaders;', 'namespace Ryujinx.Horizon.Common;')
    stream = stream.replace('StartupDiagnostics.Write(',
        'Ryujinx.Common.Logging.Logger.Error?.Print(Ryujinx.Common.Logging.LogClass.Loader, ')
    (DEST / 'src/Ryujinx.Horizon/Common/ReadOnlyGameStream.cs').write_text(stream, encoding='utf-8', newline='\n')
    loader = 'src/Ryujinx.HLE/Loaders/Processes/ProcessLoader.cs'
    edit(loader, 'FileStream stream = new(path, FileMode.Open, FileAccess.Read);',
         'Stream stream = new Ryujinx.Horizon.Common.ReadOnlyGameStream(path);')
    edit(loader, 'FileStream file = new(path, FileMode.Open, FileAccess.Read);',
         'Stream file = new Ryujinx.Horizon.Common.ReadOnlyGameStream(path);')
    edit(loader, 'FileStream input = new(path, FileMode.Open);',
         'Stream input = new Ryujinx.Horizon.Common.ReadOnlyGameStream(path);')
    edit('src/Ryujinx.Horizon/Sdk/Fssrv/Impl/PartitionFileSystemUtils.cs',
         'FileStream file = File.OpenRead(path);', 'Stream file = new Ryujinx.Horizon.Common.ReadOnlyGameStream(path);')
    edit('src/Ryujinx.Library/Library.cs', 'private static FileStream OpenFile(int descriptor)',
         'private static Stream OpenFile(int descriptor)')
    edit('src/Ryujinx.Library/Library.cs', 'return new FileStream(safeHandle, FileAccess.ReadWrite);',
         'return new Ryujinx.Horizon.Common.ReadOnlyGameStream(new FileStream(safeHandle, FileAccess.Read));')
    # Assembly.GetEntryAssembly is null in an embedded NativeAOT dylib.
    for key, value in [('BUILD_VERSION', '1.0.0'), ('BUILD_GIT_HASH', RYU),
                       ('TARGET_RELEASE_CHANNEL_NAME', 'ios-melonx'), ('CONFIG_FILE_NAME', 'Config.json')]:
        edit('src/Ryujinx.Common/ReleaseInformation.cs', '%%RYUJINX_' + key + '%%', value)
    edit('src/Ryujinx.Common/Logging/Targets/ConsoleLogTarget.cs',
         '            Console.ResetColor();\n        }\n    }',
         '            if (!OperatingSystem.IsIOS()) Console.ResetColor();\n        }\n    }')
    # Retain stock MeloNX identities so AltStore can reuse its existing app and
    # RAM helper registrations. AltStore adds the user's team suffix itself.
    project = 'src/MeloNX/MeloNX.xcodeproj/project.pbxproj'
    text = (DEST / project).read_text()
    assert text.count('PRODUCT_BUNDLE_IDENTIFIER = com.stossy11.MeloNX;') == 2
    assert text.count('PRODUCT_BUNDLE_IDENTIFIER = com.stossy11.MeloNX.RamDonor;') == 2
    text = re.sub(r'IPHONEOS_DEPLOYMENT_TARGET = [\d.]+;', 'IPHONEOS_DEPLOYMENT_TARGET = 27.0;', text)
    text = re.sub(r'DEVELOPMENT_TEAM = [^;]*;', 'DEVELOPMENT_TEAM = "";', text)
    # Build the engine explicitly. Never invoke the supplied profile-sourcing
    # legacy build target. Retain the stock RAM donor target and embedding phase.
    text = text.replace('\t\t\t\t4EA2CB242FD924E000BE964F /* PBXTargetDependency */,\n', '')
    assert '\t\t\t\t4EDA000100000000000A000D /* PBXTargetDependency */,\n' in text
    assert '\t\t\t\t4EDA000100000000000A000A /* Embed Foundation Extensions */,\n' in text
    (DEST / project).write_text(text, encoding='utf-8', newline='\n')
    info = DEST / 'src/MeloNX/MeloNX/Info.plist'
    with info.open('rb') as stream: data = plistlib.load(stream)
    data['CFBundleDisplayName'] = 'Ryu MeloNX'
    data['CFBundleShortVersionString'] = RYU_APP_VERSION
    data['NSPhotoLibraryAddUsageDescription'] = 'Save game pictures, screenshots and game artwork to Photos.'
    data['NSMotionUsageDescription'] = 'Use this device’s gyroscope and accelerometer for motion controls in games.'
    data['LSApplicationQueriesSchemes'] = sorted(set(data.get('LSApplicationQueriesSchemes', []) + ['stikdebug', 'stikjit', 'apple-magnifier']))
    with info.open('wb') as stream: plistlib.dump(data, stream)
    # Retain all upstream notices; provenance travels with the app and IPA.
    provenance = dict(melonx=MELO, ryubing=RYU, common_ancestor=BASE, merged_tree=MERGED_TREE,
                      bundle_id='com.stossy11.MeloNX',
                      sideload_identity='stock MeloNX base IDs; AltStore adds account suffix and reuses matching registrations',
                      security_fixes=[],
                      review_runtime_changes='reverted at user request',
                      jit_helper='original BreakpointJIT.framework; StikDebug universal.js with process-local readiness',
                      jit_flow='single activation handoff, explicit retry, cancelled view polling',
                      cpu_tables='multi-level on iOS for both CPU backends; no 1 TiB sparse reservation',
                      ryubing_port='automatic merge (Ryubing side on conflict), files Ryubing removed dropped, then ryubing-port.patch restores the MeloNX and iPhone behaviour',
                      ryubing_corrections='DMA constant fill sizing (#221); kernel lock released when an unstarted thread is terminated; Polish and Thai system languages',
                      in_game_menu='touch opens the pause menu; controller navigation only while manually paused and the menu is open; session-only live docked mode toggle',
                      profiles='engine-backed selection and edits preserve profile IDs; refresh restores the selected profile',
                      photos='add-only Photos access; host screenshots and guest album captures use native image encoding; local copy survives denied access',
                      metalfx='Metal 4 spatial scaler where supported, with spatial compatibility fallback; temporal/depth data is not exposed',
                      metalfx_presentation='direct Lanczos resize for supported full-size drawables; Vulkan fence wait and Metal command-buffer timing in game logs',
                      fsr='FSR1 GPU header from AMD FSR SDK 2.4.0, 7539ae8b6568ad29ed78a753404351daf3b5cca7; 32-bit portable Vulkan EASU/RCAS',
                      upscale_presets='MetalFX and FSR quality presets set launch render scale and upscale to the display; Manual retains saved values',
                      controller_motion='per-controller device gyro with game-screen axes, orientation override, live tilt, recenter, sensitivity, dead zone and steering inversion',
                      switch_vsync_frame_limit='optional 60 FPS compositor pacing while retaining Switch swap intervals; overlay counts composed frames when enabled',
                      runtime_overhead='4 ms unsignalled input poll; cached input routing; 4 Hz HUD statistics observed only by the overlay; reused AVAudioPCMBuffers; released overlay/callback observers',
                      live_render_settings='in-game render scale and upscaler applied between guest frames; optional save to the game or global settings',
                      console_home='console home, inline global and per-game Settings, Profiles, Game Info, View More, loading screen and HUD; Settings > Interface > Console Home restores the original tabs',
                      controller_focus='one console input reader with live mapped controller state, modal suspension, release gating and a first responder subview',
                      console_settings_layout='compact phone settings rows, category rail, adaptive values and description strip',
                      game_thread_priority='engine threads a running game waits for carry an iOS quality-of-service class; switch in Settings > System',
                      engine_instruction_set='NativeAOT compiled with ARMv8.1 atomics (lse)',
                      pipeline_cache='one Vulkan pipeline cache per game, also saved when the game is paused or the app leaves the screen',
                      speed_report='causes of slow frames, saved per game and shown in Game Info',
                      mod_switches='Mod Manager on/off choices are written to the engine mods.json at every launch',
                      launch_game_shortcut='matches the game name instead of comparing it with title IDs',
                      menu_buttons='B confirms and A goes back (or the reverse, by setting) in console and classic menus, independently of gameplay remaps',
                      console_jit='console JIT launch page with provider-aware hints, manual retry and back',
                      console_audio='20 original PCM menu effects rendered at packaging, independent menu volume',
                      console_appearance='window and SwiftUI appearance follow Automatic, Light or Dark, including pause menu',
                      console_home_layout='dock of Add Game, Controllers page, LocalDevVPN via a Shortcuts shortcut (solid while its tunnel is up), JIT (solid while active), System, Settings and Reload, controller-selectable profile picture, balanced top and bottom margins, Appearance in place of Theme, About shows Ryu version and engine sources',
                      ryu_version=RYU_APP_VERSION, ryubing_version=RYU_VERSION, ryubing_backports=RYU_BACKPORTS,
                      console_audit_fixes='firmware avatars cannot crash or leak; battery HUD toggle; anisotropy Auto reachable; VoiceOver slider steps; the back button closes add-on managers; neutral controller and firmware wording',
                      mip_chain_downscale='sub-native rendering keeps mipmapped texture storage and its views at native size',
                      guest_ram='stock MeloNX allocation flags; startup rollback and error details',
                      ram_donor='stock MeloNXRamDonor.appex, com.stossy11.MeloNX.RamDonor',
                      signing='ad-hoc entitlement request for AltStore re-signing; increased-memory-limit and get-task-allow; device grants must be verified after installation',
                      molten_vk='original MeloNX bundled libMoltenVK.dylib',
                      native_dependencies='supplied binary dependencies require independent provenance verification')
    (DEST / 'integration-provenance.json').write_text(json.dumps(provenance, indent=2) + '\n')
    for path in (DEST / 'src').rglob('*.cs'):
        if re.search(r'^<<<<<<< |^>>>>>>> ', path.read_text(encoding='utf-8-sig'), re.M):
            raise RuntimeError('Unresolved conflict: ' + str(path))
    print('Prepared MeloNX', MELO, '+ latest Ryubing', RYU)

def apply_photo_export(swift):
    library = 'src/Ryujinx.Library/Library.cs'
    window = 'src/Ryujinx.Library/Window/WindowBase.cs'
    edit(swift + 'UI/MeloNXApp.swift', '        Ryujinx.initialize()',
         '        Ryujinx.initialize()\n        PhotoExporter.register()')
    edit(swift + 'UI/Main/GamesList/Elements/GameInfoSheet.swift',
         'UIImageWriteToSavedPhotosAlbum(icon, nil, nil, nil)', 'PhotoExporter.save(icon)')
    edit(swift + 'Core/MeloNX-Bridging-Header.h', 'uint8_t request_docked_mode(uint8_t docked);',
         'uint8_t request_docked_mode(uint8_t docked);\nuint8_t request_screenshot(void);')
    edit(library, '        [UnmanagedCallersOnly(EntryPoint = "request_docked_mode")]',
         '''        [UnmanagedCallersOnly(EntryPoint = "request_screenshot")]
        public static byte RequestScreenshot()
        {
            WindowBase window = Volatile.Read(ref _window);
            if (window == null || !window._isActive)
            {
                return 0;
            }
            window.TakeScreenshot();
            return 1;
        }

        [UnmanagedCallersOnly(EntryPoint = "request_docked_mode")]''')
    edit(window, '        private int _pendingDockedMode = -1;',
         '        private int _pendingDockedMode = -1;\n        private int _captureRequested;')
    edit(window, '            Renderer = renderer;',
         '            Renderer = renderer;\n            Renderer.ScreenCaptured += OnScreenCaptured;')
    edit(window, '                    if (Device.PresentLoop(SwapBuffers))',
         '''                    if (Interlocked.Exchange(ref _captureRequested, 0) != 0)
                    {
                        Device.Gpu.Renderer.Screenshot();
                    }

                    if (Device.PresentLoop(SwapBuffers))''')
    edit(window, '''            Logger.Warning?.Print(LogClass.Application, "TakeScreenshot is not supported in headless mode.");''',
         '''            Interlocked.Exchange(ref _captureRequested, 1);''')
    edit(window, '        public void Dispose()',
         '''        private void OnScreenCaptured(object sender, ScreenCaptureImageInfo image)
        {
            // Readback is complete. Encode and write away from the GPU thread.
            Task.Run(() =>
            {
                try
                {
                    if (!ImageCaptureBridge.Export(image.Data, image.Width, image.Height,
                            image.IsBgra, image.FlipX, image.FlipY))
                    {
                        Logger.Warning?.Print(LogClass.Application, "Screenshot export was not available.");
                    }
                }
                catch (Exception error)
                {
                    Logger.Warning?.Print(LogClass.Application, $"Screenshot export failed: {error.Message}");
                }
            });
        }

        public void Dispose()''')
    edit(window, '                _disposed = true;',
         '''                _disposed = true;
                if (Renderer != null)
                {
                    Renderer.ScreenCaptured -= OnScreenCaptured;
                }''')
    edit('src/Ryujinx.Horizon/Services/Capture/CaptureManager.cs',
         '        public CapsResult SaveScreenShot(\n',
         '''        public CapsResult SaveScreenShot(Span<byte> screenshotData, AppletResourceUserId appletResourceUserId,
            ulong titleId, out ApplicationAlbumEntry applicationAlbumEntry)
        {
            try
            {
                return SaveScreenShotCore(screenshotData, appletResourceUserId, titleId, out applicationAlbumEntry);
            }
            catch (Exception error) when (OperatingSystem.IsIOS())
            {
                applicationAlbumEntry = default;
                Logger.Warning?.Print(LogClass.ServiceCaps, $"Cannot save the screenshot: {error.Message}");
                return CapsResult.InvalidArgument;
            }
        }

        private CapsResult SaveScreenShotCore(
''')
    edit('src/Ryujinx.Horizon/Services/Capture/CaptureManager.cs',
         '            using SKBitmap bitmap = new(new SKImageInfo(ScreenshotWidth, ScreenshotHeight, SKColorType.Rgba8888));',
         '''            if (OperatingSystem.IsIOS())
            {
                // The desktop Skia native library isn't bundled for iOS.
                // The native callback writes the guest album JPEG, then offers
                // it to Photos asynchronously without blocking this service.
                try
                {
                    return Ryujinx.Common.Callbacks.ImageCaptureBridge.Export(screenshotData,
                        ScreenshotWidth, ScreenshotHeight, filePath: filePath)
                        ? CapsResult.Success : CapsResult.InvalidArgument;
                }
                catch (Exception error)
                {
                    Logger.Warning?.Print(LogClass.ServiceCaps, $"Image export failed: {error.Message}");
                    return CapsResult.InvalidArgument;
                }
            }

            using SKBitmap bitmap = new(new SKImageInfo(ScreenshotWidth, ScreenshotHeight, SKColorType.Rgba8888));''')


def apply_upscale_presets(swift):
    options = swift + 'Core/Models/Options/Options.swift'
    edit(options, '    var resScale: Float = 1.0',
         '''    var resScale: Float = 1.0
    var upscalePreset: UpscalePreset = .manual

    var usesUpscalePreset: Bool {
        upscalePreset != .manual && (scalingFilter == .metalFx || scalingFilter == .fsr)
    }

    var effectiveRenderScale: Float {
        usesUpscalePreset ? upscalePreset.renderScale : resScale
    }

    // Shared by game launch and the in-game resolution menu.
    var effectiveScalingFilter: ScalingFilter {
        usesUpscalePreset && upscalePreset == .native ? .bilinear : scalingFilter
    }

    // 4.0 selects the display viewport directly in the native MetalFX path.
    var effectiveMetalFxUpscaleFactor: Float {
        usesUpscalePreset && scalingFilter == .metalFx ? 4.0 : metalFxUpscaleFactor
    }''')
    edit(options, 'n.pointee.ResScale                = resScale',
         'n.pointee.ResScale                = effectiveRenderScale')
    edit(options, 'n.pointee.ScalingFilter           = scalingFilter',
         'n.pointee.ScalingFilter           = effectiveScalingFilter')
    edit(options, 'n.pointee.MetalFxUpscaleFactor    = metalFxUpscaleFactor',
         'n.pointee.MetalFxUpscaleFactor    = effectiveMetalFxUpscaleFactor')

    codec = swift + 'Core/Models/Options/Options+Codable.swift'
    edit(codec, 'case antiAliasing, scalingFilter, scalingFilterLevel, metalFxUpscaleFactor',
         'case antiAliasing, scalingFilter, scalingFilterLevel, metalFxUpscaleFactor, upscalePreset')
    edit(codec, '        try c.encode(metalFxUpscaleFactor,        forKey: .metalFxUpscaleFactor)',
         '''        try c.encode(metalFxUpscaleFactor,        forKey: .metalFxUpscaleFactor)
        try c.encode(upscalePreset.rawValue,       forKey: .upscalePreset)''')
    edit(codec, '        let decodedMetalFxFactor',
         '''        let savedUpscalePreset = try c.decodeIfPresent(String.self, forKey: .upscalePreset)
        upscalePreset = savedUpscalePreset.flatMap(UpscalePreset.init(rawValue:)) ?? .manual
        let decodedMetalFxFactor''')

    path_name = swift + 'UI/Main/Settings/SettingsView.swift'
    edit(path_name, 'let val = Float(base) * config.wrappedValue.resScale',
         'let val = Float(base) * config.wrappedValue.effectiveRenderScale')
    edit(path_name, '''                if nativeSettingsManager.allowCustomResValue.value {
                    let formatter''',
         '''                if config.wrappedValue.usesUpscalePreset {
                    let scale = config.wrappedValue.effectiveRenderScale
                    LabeledContent("Render Resolution", value: "≈\\(currentResolution) · \\(String(format: "%.2f", scale))x")
                } else if nativeSettingsManager.allowCustomResValue.value {
                    let formatter''')
    edit(path_name, 'if nativeSettingsManager.allowCustomResValue.value {\n                    Text("Custom scale mode enabled via long-press.")',
         'if !config.wrappedValue.usesUpscalePreset && nativeSettingsManager.allowCustomResValue.value {\n                    Text("Custom scale mode enabled via long-press.")')
    edit(path_name,
         '                if config.wrappedValue.scalingFilter == .fsr {',
         '''                if config.wrappedValue.scalingFilter == .fsr || config.wrappedValue.scalingFilter == .metalFx {
                    UpscalePresetControl(preset: config.upscalePreset)
                }

                if config.wrappedValue.scalingFilter == .fsr && config.wrappedValue.upscalePreset != .native {''')
    path = DEST / path_name
    source = path.read_text(encoding='utf-8-sig')
    start = source.index('                    let outputScaleBinding = Binding<Float>(')
    end = source.index('\n                }', start)
    source = source[:start] + '''                    if config.wrappedValue.upscalePreset == .manual {
                        MetalFxScaleControl(value: config.metalFxUpscaleFactor)
                    }
                    if config.wrappedValue.upscalePreset != .native {
                        MetalFxBackendControl()
                    }''' + source[end:]
    path.write_text(source, encoding='utf-8', newline='\n')
    edit(swift + 'Core/Models/Options/NativeModels.swift',
         'case .metalFx: return String(localized: "MetalFX")',
         'case .metalFx: return String(localized: "MetalFX Spatial")')
    edit(swift + 'Core/Models/Options/NativeModels.swift',
         'case .fsr: return String(localized: "FSR")',
         'case .fsr: return String(localized: "FSR 1 (SDK 2.4 shaders)")')


def apply_dyadic_render_scale():
    # Scaled render targets are Ceiling(size * scale) texels wide, but viewports cover the exact
    # size * scale. At scales such as 1/1.3, 1/1.5, 1/1.7, 1/3 or 1.1x the last column/row of an
    # offscreen target is never drawn, and size queries round up. Tomodachi Life's half-width Mii
    # face texture is mirrored about that edge column, which showed as a dark line down the middle
    # of every face (also reported upstream as Ryubing/Issues#343). Snapping the scale to 1/16 makes
    # size * scale exact for every target whose size is a multiple of 16. 1x, 0.5x, 0.75x, 2x, 3x
    # and 4x are unchanged.
    edit('src/Ryujinx.Graphics.Gpu/GraphicsConfig.cs',
         '        public static float ResScale { get; set; } = 1f;',
         '''        public static float ResScale
        {
            get => _resScale;
            set => _resScale = float.IsFinite(value) && value > 0f
                ? MathF.Max(1f / 16f, MathF.Round(value * 16f) / 16f)
                : 1f;
        }

        private static float _resScale = 1f;''')


def apply_mip_chain_downscale_guard():
    texture_cache = 'src/Ryujinx.Graphics.Gpu/Image/TextureCache.cs'
    edit(texture_cache, '''        private static TextureScaleMode IsUpscaleCompatible(TextureInfo info, bool withUpscale)
        {''', '''        private static TextureScaleMode IsUpscaleCompatible(TextureInfo info, bool withUpscale)
        {
            // A smaller host texture may not support the guest's full mip range.
            // Keep its storage and views at the same native size.
            if (info.Levels > 1 && GraphicsConfig.ResScale < 1f)
            {
                return TextureScaleMode.Blacklisted;
            }
''')

    texture = 'src/Ryujinx.Graphics.Gpu/Image/Texture.cs'
    edit(texture, '            texture._viewStorage = this;',
         '''            texture._viewStorage = this;
            if (Info.Levels > 1 && GraphicsConfig.ResScale < 1f)
            {
                // An existing single-level texture can be reparented as a mip view.
                texture.ScaleMode = TextureScaleMode.Blacklisted;
            }''')
    edit(texture, '''        public void SetScale(float scale)
        {
            bool unscaled''', '''        public void SetScale(float scale)
        {
            // Also protect storage reached through a single-level child view.
            if (scale < 1f && _viewStorage.Info.Levels > 1)
            {
                scale = 1f;
                ScaleMode = TextureScaleMode.Blacklisted;
            }

            bool unscaled''')


def apply_small_target_scale_policy():
    # Small render targets often hold lookup data (colour-grading LUTs, exposure or haze buffers)
    # rather than a picture, and resampling them changes the data. Tomodachi Life's colours went
    # washed out at the upscaler presets and posterised above 1x (Ryubing/Issues#305). Like
    # yuzu/Eden (image_info.cpp: DownscaleHeightThreshold 512, RescaleHeightThreshold 288), only
    # downscale targets whose short side is over 512, and only upscale colour targets over 288.
    # Native uses the downscale rule too, so a live switch from Native to a preset keeps it.
    edit('src/Ryujinx.Graphics.Gpu/Image/TextureCache.cs',
         '''                // Some games do this to generate a tone mapping LUT without rendering into 3D texture slices.

                return false;
            }

            return true;
        }''', '''                // Some games do this to generate a tone mapping LUT without rendering into 3D texture slices.

                return false;
            }

            int shortSide = Math.Min(info.Width, info.Height);

            if (GraphicsConfig.ResScale <= 1f
                ? shortSide <= 512
                : !info.FormatInfo.Format.IsDepthOrStencil && shortSide <= 288)
            {
                // Small targets often hold lookup data rather than a picture, and resampling changes
                // the data. Like yuzu/Eden, downscale only above 512 and upscale colour only above 288.
                return false;
            }

            return true;
        }''')


def apply_moltenvk_texture_view_bounds():
    storage = 'src/Ryujinx.Graphics.Vulkan/TextureStorage.cs'
    edit(storage, '''            int width,
            int height)
        {
            return new TextureCreateInfo(''', '''            int width,
            int height,
            int? levels = null)
        {
            return new TextureCreateInfo(''')
    edit(storage, '                info.Levels,\n                info.Samples,',
         '                levels ?? info.Levels,\n                info.Samples,')

    view = 'src/Ryujinx.Graphics.Vulkan/TextureView.cs'
    edit(view, '''        public TextureView(
            VulkanRenderer gd,
            Device device,
            TextureCreateInfo info,
            TextureStorage storage,''', '''        // A rounded view size can imply more levels than remain in its parent.
        // Keep both Vulkan and subsequent copies within the backing image's range.
        internal static TextureCreateInfo LimitMipRange(TextureCreateInfo info, TextureCreateInfo storage, int firstLevel)
        {
            if ((uint)firstLevel >= (uint)storage.Levels || info.Levels < 1)
            {
                throw new ArgumentOutOfRangeException(nameof(firstLevel),
                    $"Texture view requested mip {firstLevel} with {info.Levels} levels, but its {storage.Width}x{storage.Height} storage has {storage.Levels} levels.");
            }

            int availableLevels = storage.Levels - firstLevel;
            if (info.Levels <= availableLevels)
            {
                return info;
            }

            Ryujinx.Common.Logging.Logger.Warning?.Print(
                Ryujinx.Common.Logging.LogClass.Gpu,
                $"Limited texture view {info.Width}x{info.Height} {info.Format}, mip {firstLevel}, from {info.Levels} to {availableLevels} levels for {storage.Width}x{storage.Height} storage.");
            return TextureStorage.NewCreateInfoWith(ref info, info.Format, info.BytesPerPixel,
                info.Width, info.Height, availableLevels);
        }

        public TextureView(
            VulkanRenderer gd,
            Device device,
            TextureCreateInfo info,
            TextureStorage storage,''')
    edit(view, '''            _info = info;
            Storage = storage;''', '''            info = LimitMipRange(info, storage.Info, firstLevel);
            _info = info;
            Storage = storage;''')


def apply_metal_fx_recovery(swift):
    path = 'src/Ryujinx.Graphics.Vulkan/Effects/MetalFxScalingFilter.cs'
    edit(path, '        private const float HostResolutionFactor = 4.0f;',
         '''        private const float HostResolutionFactor = 4.0f;
        private const int MaxAutomaticSpatialFactor = 2;

        internal static (int Width, int Height) GetAutomaticSpatialSize(
            int sourceWidth, int sourceHeight, int outputWidth, int outputHeight)
        {
            // Lanczos finishes the resize to the display when its size exceeds this budget.
            return (Math.Min(outputWidth, sourceWidth * MaxAutomaticSpatialFactor),
                Math.Min(outputHeight, sourceHeight * MaxAutomaticSpatialFactor));
        }''')
    edit(path, '''                renderWidth = outputWidth;
                renderHeight = outputHeight;''',
         '''                (renderWidth, renderHeight) = GetAutomaticSpatialSize(
                    sourceWidth, sourceHeight, outputWidth, outputHeight);''')
    edit(swift + 'Core/RyujinxController.swift',
         '        let expandedRAM = settings.expandRAM', '''        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        NSLog("MeloNX %@ build %@", version, build)
        MetalFxBridge.beginSession()

        let expandedRAM = settings.expandRAM''')


def apply_controller_motion_source(swift):
    controllers = swift + 'Core/Controllers/'
    model = swift + 'Core/Models/ControllerMapping.swift'
    edit(model, 'struct ControllerMapping: Codable, Hashable {', '''enum ControllerMotionSource: String, Codable {
    case automatic
    case device
    case off
}

struct ControllerMapping: Codable, Hashable {
    private enum LegacyMotionKey: String, CodingKey {
        case motionEnabled
    }
''')
    edit(model, 'var motionEnabled: Bool', 'var motionSource: ControllerMotionSource')
    edit(model, '    var motionSource: ControllerMotionSource\n',
         '    var motionSource: ControllerMotionSource\n    var deviceMotion = DeviceMotionSettings()\n')
    edit(model, 'motionEnabled: Bool = true)', 'motionSource: ControllerMotionSource = .automatic)')
    edit(model, 'self.motionEnabled = motionEnabled', 'self.motionSource = motionSource')
    edit(model, '        motionEnabled = try container.decodeIfPresent(Bool.self, forKey: .motionEnabled) ?? standard.motionEnabled',
         '''        deviceMotion = try container.decodeIfPresent(DeviceMotionSettings.self, forKey: .deviceMotion) ?? DeviceMotionSettings()
        let saved = try container.decodeIfPresent(String.self, forKey: .motionSource)
        if let savedSource = saved.flatMap(ControllerMotionSource.init(rawValue:)) {
            motionSource = savedSource
        } else {
            let legacy = try decoder.container(keyedBy: LegacyMotionKey.self)
            motionSource = try legacy.decodeIfPresent(Bool.self, forKey: .motionEnabled) == false ? .off : .automatic
        }''')

    base = controllers + 'BaseController.swift'
    edit(base, 'import CoreMotion\n', '')
    path = DEST / base
    source = path.read_text(encoding='utf-8-sig')
    start = source.index('    // Motion\n')
    end = source.index('    var inputQueue: DispatchQueue', start)
    source = source[:start] + '''    // Motion state is serialized by motionQueue.
    var motionAttached = false
    var motionRoute: ControllerMotionRoute = .off
    var deviceMotionSettings = DeviceMotionSettings()
    var motionGeneration: UInt64 = 0
    var lastMotionSubmit: UInt64 = 0

    var hasExternalMotionSensors: Bool { false }
    func setExternalMotionSensorsActive(_ active: Bool) {}

    private var rumbleController: RumbleController?

''' + source[end:]
    path.write_text(source, encoding='utf-8', newline='\n')
    edit(base, '''        Ryujinx.attachGamepad(self.pointer, self.name, controllerType == .handheld ? 8 : index, controllerType)
    }''', '''        Ryujinx.attachGamepad(self.pointer, self.name, controllerType == .handheld ? 8 : index, controllerType)
        let mapping = ControllerMappingStore.shared.mapping(for: self)
        motionQueue.sync { motionAttached = true }
        refreshMotion(mapping.motionSource, deviceSettings: mapping.deviceMotion)
    }''')
    edit(base, '''        // Motion setup is usually low frequency, async is fine here
        inputQueue.async { [weak self] in
            guard let self = self else { return }
            self.setupMotion()
        }
        
        setupHaptics()''', '        setupHaptics()')
    edit(controllers + 'NativeController.swift', '''        setupHaptics()
        
        setupMotion()
    }
    
    func refreshMotion() {
        stopMotion()
        
        setupMotion()
    }''', '''        setupHaptics()
    }''')
    steam = controllers + 'SteamController.swift'
    edit(steam, '''    override func applyMapping(_ mapping: ControllerMapping) {
        super.applyMapping(mapping)
        setMotionEnabled(mapping.motionEnabled)
    }
    
    override func refreshMotion() {
        setMotionEnabled(activeMapping.motionEnabled)
    }''', '''    override var hasExternalMotionSensors: Bool { true }

    override func setExternalMotionSensorsActive(_ active: Bool) {
        setMotionEnabled(active)
    }''')
    edit(steam, '''            guard self.activeMapping.motionEnabled else { return }
            
            if let accel = state.accelerometer {
                Ryujinx.setGamepadMotion(self.pointer, motionType: 1, axis: accel)
            }
            
            if let gyro = state.gyroscope {
                Ryujinx.setGamepadMotion(self.pointer, motionType: 2, axis: gyro)
            }''', '''            if state.accelerometer != nil || state.gyroscope != nil {
                self.submitExternalMotion(accelerometer: state.accelerometer, gyroscope: state.gyroscope)
            }''')
    manager = controllers + 'ControllerManager.swift'
    edit(manager, '''            for controller in _privAllControllers {
                Ryujinx.detachGamepad(controller.pointer)''', '''            for controller in _privAllControllers {
                controller.stopMotion()
                Ryujinx.detachGamepad(controller.pointer)''')
    edit(manager, '    var resolvedSelection: [(id: String, controller: BaseController)] {', '''    func stopControllerMotion() {
        controllerQueue.sync {
            for controller in _privAllControllers {
                controller.stopMotion()
            }
        }
    }

    var resolvedSelection: [(id: String, controller: BaseController)] {''')
    edit(swift + 'Core/RyujinxController.swift', '                self.emulationThreadActive = false',
         '                self.controllerManager.stopControllerMotion()\n                self.emulationThreadActive = false')
    app = swift + 'UI/MeloNXApp.swift'
    edit(app, '        let window = UIWindow(windowScene: windowScene)',
         '        DeviceMotionFeed.shared.updateScreenOrientation(windowScene.effectiveGeometry.interfaceOrientation)\n        let window = UIWindow(windowScene: windowScene)')
    edit(app, '    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {',
         '''    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        DeviceMotionFeed.shared.updateScreenOrientation(windowScene.effectiveGeometry.interfaceOrientation)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {''')

    view = swift + 'UI/Main/Settings/Elements/Controller/ControllerMappingView.swift'
    edit(view, 'import GameController\n', 'import GameController\nimport UIKit\n')
    edit(view, '                controllerTypeSection\n', '''                controllerTypeSection
                motionSection
                if mapping.motionSource == .device {
                    DeviceGyroSettingsView(settings: $mapping.deviceMotion)
                }
''')
    edit(view, '\n                    motionSection\n', '\n')
    edit(view, '''            .onChange(of: mapping) { _ in
                save()
            }''', '''            .onChange(of: mapping) { oldMapping, newMapping in
                save()
                if oldMapping.motionSource != newMapping.motionSource || oldMapping.deviceMotion != newMapping.deviceMotion {
                    controller.refreshMotion(newMapping.motionSource, deviceSettings: newMapping.deviceMotion)
                }
            }''')
    edit(view, '''            .onChange(of: mapping.motionEnabled) { _ in
                nativeController?.refreshMotion()
            }
''', '')
    edit(view, '''        if controller.nativeController?.motion != nil, !controller.usesDeviceHandlers {
            Section {
                Toggle("Controller Motion", isOn: $mapping.motionEnabled)
            } footer: {
                Text("Uses \\(controller.name)'s own gyro and accelerometer. Turning it off can reduce input delay in games that do not use motion.")
            }
        }''', '''        let deviceName = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        Section {
            Picker("Motion Source", selection: $mapping.motionSource) {
                Text("Automatic").tag(ControllerMotionSource.automatic)
                Text("\\(deviceName) Gyro").tag(ControllerMotionSource.device)
                Text("Off").tag(ControllerMotionSource.off)
            }
        } footer: {
            if mapping.motionSource == .device {
                Text("Move the \\(deviceName) to use motion controls alongside this controller’s buttons and sticks.")
            } else if mapping.motionSource == .automatic {
                Text("Uses controller motion when available and device motion as a fallback.")
            }
        }''')


def apply_switch_vsync_frame_limit(swift):
    model = swift + 'Core/Models/Options/'
    edit(model + 'Options.swift', '    var customVSyncInterval: Int32 = 120',
         '    var customVSyncInterval: Int32 = 120\n    var limitSwitchVSyncTo60 = false')
    edit(model + 'Options.swift', '        n.pointee.CustomVSyncInterval        = customVSyncInterval',
         '        n.pointee.CustomVSyncInterval        = customVSyncInterval\n        n.pointee.LimitSwitchVSyncTo60        = limitSwitchVSyncTo60')
    codec = model + 'Options+Codable.swift'
    edit(codec, 'case disableVSync, vSyncMode, customVSyncInterval,',
         'case disableVSync, vSyncMode, customVSyncInterval, limitSwitchVSyncTo60,')
    edit(codec, '        try c.encode(customVSyncInterval,        forKey: .customVSyncInterval)',
         '        try c.encode(customVSyncInterval,        forKey: .customVSyncInterval)\n        try c.encode(limitSwitchVSyncTo60,        forKey: .limitSwitchVSyncTo60)')
    edit(codec, '        customVSyncInterval        = try c.decodeIfPresent(Int32.self,  forKey: .customVSyncInterval)      ?? 120',
         '        customVSyncInterval        = try c.decodeIfPresent(Int32.self,  forKey: .customVSyncInterval)      ?? 120\n        limitSwitchVSyncTo60        = try c.decodeIfPresent(Bool.self, forKey: .limitSwitchVSyncTo60) ?? false')
    edit(model + 'NativeOptions.h', '    char*  InputPath;\n} OptionsNative;',
         '    char*  InputPath;\n    bool   LimitSwitchVSyncTo60;\n} OptionsNative;')
    edit(swift + 'UI/Main/Settings/SettingsView.swift',
         '                if config.wrappedValue.vSyncMode == .custom {',
         '''                if config.wrappedValue.vSyncMode == .switchMode {
                    NativeToggleRow("Limit to 60 FPS", icon: "speedometer",
                                    isOn: config.limitSwitchVSyncTo60,
                                    info: "Prevents catch-up bursts while using Switch VSync. Relaunch the game to apply.")
                }

                if config.wrappedValue.vSyncMode == .custom {''')

    options = 'src/Ryujinx.Library/Options.cs'
    edit(options, '        public int CustomVSyncInterval { get; set; }',
         '        public int CustomVSyncInterval { get; set; }\n\n        public bool LimitSwitchVSyncTo60 { get; set; }')
    edit(options, '        public byte*  InputPath;\n    }',
         '        public byte*  InputPath;\n        public bool   LimitSwitchVSyncTo60;\n    }')
    edit(options, '                InputPath = FromUtf8(n->InputPath),',
         '                InputPath = FromUtf8(n->InputPath),\n                LimitSwitchVSyncTo60 = n->LimitSwitchVSyncTo60,')
    edit('src/Ryujinx.Horizon/Common/HorizonConfig.cs', '        public int CustomVSyncInterval { get; }',
         '        public int CustomVSyncInterval { get; }\n\n        public bool LimitSwitchVSyncTo60 { get; init; }')
    edit('src/Ryujinx.Library/Library.cs',
         '                MultiplayerLanInterfaceSubnetMask = options.MultiplayerLanInterfaceSubnetMask,\n            };',
         '                MultiplayerLanInterfaceSubnetMask = options.MultiplayerLanInterfaceSubnetMask,\n'
         '                LimitSwitchVSyncTo60 = options.LimitSwitchVSyncTo60,\n            };')

    composer = 'src/Ryujinx.Horizon/Services/NvnFlinger/SurfaceFlinger.cs'
    edit(composer, '        private bool _isRunning;', '''        private bool _isRunning;

        private static readonly long Minimum60FpsInterval = (Stopwatch.Frequency + 59) / 60;

        private bool HasSwitchFrameLimit => Device.Current.System.Config.LimitSwitchVSyncTo60 && VSyncMode == VSyncMode.Switch;

        internal static long GetFrameInterval(long originalInterval, bool limitTo60) =>
            limitTo60 ? Math.Max(originalInterval, Minimum60FpsInterval) : originalInterval;

        internal static long GetTimingRemainder(long elapsed, long interval, bool limitTo60) =>
            limitTo60 ? 0 : Math.Min(elapsed - interval, interval * 3);''')
    edit(composer, 'SetUnboundedPresentMode(_swapInterval == 0);',
         'SetUnboundedPresentMode(_swapInterval == 0 && !HasSwitchFrameLimit);\n'
         '            SpeedReport.SetTarget(swapInterval > 0 ? (double)TargetVSyncInterval / swapInterval : 0);')
    edit(composer, '''                long ticks = PerformanceCounter.ElapsedTicks;

                if (_swapInterval == 0)''', '''                long ticks = PerformanceCounter.ElapsedTicks;
                bool limitTo60 = HasSwitchFrameLimit;
                long frameInterval = GetFrameInterval(_ticksPerFrame, limitTo60);
                if (_swapInterval == 0 && !limitTo60)''')
    edit(composer, '                    if (_ticks >= _ticksPerFrame)',
         '                    if (_ticks >= frameInterval)')
    edit(composer, 'Compose();', 'Compose(ticks);')
    edit(composer, '''                        // Apply a maximum bound of 3 frames to the tick remainder, in case some event causes Ryujinx to pause for a long time or messes with the timer.
                        _ticks = Math.Min(_ticks - _ticksPerFrame, _ticksPerFrame * 3);''',
         '''                        // A capped tick starts a new interval instead of repaying late ticks in a burst.
                        frameInterval = GetFrameInterval(_ticksPerFrame, limitTo60);
                        _ticks = GetTimingRemainder(_ticks, frameInterval, limitTo60);''')
    edit(composer, '_ticksPerFrame - (_ticks + PerformanceCounter.ElapsedTicks - ticks)',
         'frameInterval - (_ticks + PerformanceCounter.ElapsedTicks - ticks)')
    edit(composer, '        public void Compose()', '        private void Compose(long frameTicks)')
    edit(composer, 'PostFrameBuffer(layer, item);', 'PostFrameBuffer(layer, item, frameTicks);')
    edit(composer, 'private void PostFrameBuffer(Layer layer, BufferItem item)',
         'private void PostFrameBuffer(Layer layer, BufferItem item, long frameTicks)')
    edit(composer, '''                textureCallbackInformation))
            {
                if (item.Fence.FenceCount == 0)''', '''                textureCallbackInformation))
            {
                if (HasSwitchFrameLimit)
                {
                    Device.Current.Statistics.RecordGameFrameTime(frameTicks);
                }

                if (item.Fence.FenceCount == 0)''')
    edit(composer, '            Device.Current.Statistics.RecordGameFrameTime();', '''            if (!HasSwitchFrameLimit)
            {
                Device.Current.Statistics.RecordGameFrameTime();
            }''')

    stats = 'src/Ryujinx.Horizon/Common/PerformanceStatistics.cs'
    edit(stats, '''        public void RecordGameFrameTime()
        {
            RecordFrameTime(FrameTypeGame);
        }''', '''        public void RecordGameFrameTime() => RecordGameFrameTime(PerformanceCounter.ElapsedTicks);

        public void RecordGameFrameTime(long timestamp)
        {
            RecordFrameTime(FrameTypeGame, timestamp * _ticksToSeconds);
        }''')
    edit(stats, '''        private void RecordFrameTime(int frameType)
        {
            double currentFrameTime = PerformanceCounter.ElapsedTicks * _ticksToSeconds;
            double elapsedFrameTime = currentFrameTime - _previousFrameTime[frameType];

            _previousFrameTime[frameType] = currentFrameTime;

            lock (_frameLock[frameType])
            {
                _accumulatedFrameTime[frameType] += elapsedFrameTime;

                _framesRendered[frameType]++;
            }
        }''', '''        private void RecordFrameTime(int frameType, double currentFrameTime)
        {
            lock (_frameLock[frameType])
            {
                double previousFrameTime = _previousFrameTime[frameType];
                if (currentFrameTime <= previousFrameTime)
                {
                    return;
                }

                _previousFrameTime[frameType] = currentFrameTime;
                if (previousFrameTime > 0)
                {
                    _accumulatedFrameTime[frameType] += currentFrameTime - previousFrameTime;
                    _framesRendered[frameType]++;
                    SpeedReport.RecordFrame(currentFrameTime - previousFrameTime);
                }
            }
        }''')


def apply_runtime_overhead(swift):
    """Cut per-frame and per-input work on the host side. No guest timing changes."""
    window = 'src/Ryujinx.Library/Window/WindowBase.cs'
    edit(window, '        private const int TargetFps = 60;',
         '''        private const int TargetFps = 60;
        // Controller buttons, sticks and motion wake the input loop at once
        // through _inputUpdatedEvent. The timeout only paces polling of
        // unsignalled touch and mouse state (250 Hz instead of 1000 Hz).
        private const int InputPollTimeoutMs = 4;
        // The engine recalculates FPS every 750 ms; the overlay needs ~4 Hz.
        private const int StatisticsIntervalFrames = 15;''')
    edit(window, '        private int _captureRequested;',
         '        private int _captureRequested;\n        private int _statisticsFrames;')
    edit(window, '                _inputUpdatedEvent.WaitOne(1);',
         '                _inputUpdatedEvent.WaitOne(InputPollTimeoutMs);')
    # The old desktop title-bar string was built every frame and never used.
    path = DEST / window
    source = path.read_text(encoding='utf-8-sig')
    source, count = re.subn(
        r'( +if \(_ticks >= _ticksPerFrame\)\n +\{\n)'
        r' +string dockedMode = .*?\n +float scale = GraphicsConfig\.ResScale;\n'
        r' +if \(scale != 1\)\n +\{\n +dockedMode \+= .*?\n +\}\n[ \n]*'
        r' +SendStatistics\(\);\n',
        lambda m: m[1] + '''                        if (++_statisticsFrames >= StatisticsIntervalFrames)
                        {
                            _statisticsFrames = 0;
                            SendStatistics();
                        }
''', source)
    if count != 1:
        raise RuntimeError('Patch context changed: ' + window + ': statistics interval')
    path.write_text(source, encoding='utf-8', newline='\n')

    # Input routing was rebuilt (new objects) for each player on every poll.
    npad = 'src/Ryujinx.Input/HLE/NpadManager.cs'
    edit(npad, '        private List<PlayerInputAssignment> _playerInputAssignments;',
         '''        private List<PlayerInputAssignment> _playerInputAssignments;

        // Update() runs at the input polling rate. Reuse each player's routing
        // until the configuration, assignments or keyboard device changes.
        private readonly Dictionary<InputConfig, (string KeyboardId, PlayerInputAssignment Assignment)> _assignmentCache =
            new(ReferenceEqualityComparer.Instance);''')
    edit(npad, '                _playerInputAssignments = playerInputAssignments?.ToList() ?? [];',
         '                _playerInputAssignments = playerInputAssignments?.ToList() ?? [];\n                _assignmentCache.Clear();')
    edit(npad, '''        private PlayerInputAssignment GetPlayerInputAssignment(InputConfig inputConfig)
        {''', '''        private PlayerInputAssignment GetPlayerInputAssignment(InputConfig inputConfig)
        {
            string keyboardId = null;

            if (inputConfig.EnableDynamicGamepadSwap)
            {
                ReadOnlySpan<string> keyboardIds = _keyboardDriver.GamepadsIds;
                keyboardId = keyboardIds.IsEmpty ? null : keyboardIds[0];
            }

            if (_assignmentCache.TryGetValue(inputConfig, out var cached) && cached.KeyboardId == keyboardId)
            {
                return cached.Assignment;
            }

            PlayerInputAssignment assignment = CreatePlayerInputAssignment(inputConfig);
            _assignmentCache[inputConfig] = (keyboardId, assignment);

            return assignment;
        }

        private PlayerInputAssignment CreatePlayerInputAssignment(InputConfig inputConfig)
        {''')

    # Refill consumed AVAudioPCMBuffers instead of allocating one per packet.
    audio = 'src/Ryujinx.Audio.Backends.Apple/AppleHardwareDeviceSession.cs'
    edit(audio, '        private readonly ConcurrentQueue<AppleAudioBuffer> _queuedBuffers;',
         '''        private readonly ConcurrentQueue<AppleAudioBuffer> _queuedBuffers;
        private const int MaxPooledBuffers = 8;
        private readonly ConcurrentQueue<(nint Buffer, uint Capacity)> _bufferPool = new();
        private int _pooledBufferCount;''')
    edit(audio, '''                AVFoundation.Release(buffer.NativeBuffer);

                _updateRequiredEvent.Set();''',
         '''                ReturnPcmBuffer(buffer.NativeBuffer, buffer.SampleCount);

                _updateRequiredEvent.Set();''')
    edit(audio, '''            nint pcmBuffer = AVFoundation.InitPcmBuffer(AVFoundation.Alloc("AVAudioPCMBuffer"), _format, frameCount);''',
         '''            nint pcmBuffer = RentPcmBuffer(frameCount);''')
    edit(audio, '''        public void UpdateEffectiveVolume()''',
         '''        private nint RentPcmBuffer(uint frameCount)
        {
            while (_bufferPool.TryDequeue(out (nint Buffer, uint Capacity) pooled))
            {
                Interlocked.Decrement(ref _pooledBufferCount);

                if (pooled.Capacity == frameCount)
                {
                    return pooled.Buffer;
                }

                AVFoundation.Release(pooled.Buffer);
            }

            return AVFoundation.InitPcmBuffer(AVFoundation.Alloc("AVAudioPCMBuffer"), _format, frameCount);
        }

        private void ReturnPcmBuffer(nint pcmBuffer, ulong sampleCount)
        {
            // The player node calls the completion handler once it has consumed
            // the buffer's data, so the buffer can be refilled for a later packet.
            if (!Volatile.Read(ref _disposed) && sampleCount <= uint.MaxValue)
            {
                if (Interlocked.Increment(ref _pooledBufferCount) <= MaxPooledBuffers)
                {
                    _bufferPool.Enqueue((pcmBuffer, (uint)sampleCount));

                    if (Volatile.Read(ref _disposed))
                    {
                        ReleasePooledBuffers();
                    }

                    return;
                }

                Interlocked.Decrement(ref _pooledBufferCount);
            }

            AVFoundation.Release(pcmBuffer);
        }

        private void ReleasePooledBuffers()
        {
            while (_bufferPool.TryDequeue(out (nint Buffer, uint Capacity) pooled))
            {
                Interlocked.Decrement(ref _pooledBufferCount);
                AVFoundation.Release(pooled.Buffer);
            }
        }

        public void UpdateEffectiveVolume()''')
    edit(audio, '''                ReleaseQueuedBuffers();

                AVFoundation.Release(_format);''',
         '''                ReleaseQueuedBuffers();
                ReleasePooledBuffers();

                AVFoundation.Release(_format);''')


def apply_live_render_settings(swift):
    """In-game render scale and upscaler changes, applied between guest frames."""
    window = 'src/Ryujinx.Library/Window/WindowBase.cs'
    edit(window, '        private int _statisticsFrames;',
         '''        private int _statisticsFrames;
        private RenderSettingsRequest _pendingRenderSettings;

        private sealed record RenderSettingsRequest(float RenderScale, ScalingFilter Filter, float MetalFxUpscaleFactor);

        public bool RequestRenderSettings(float renderScale, int scalingFilter, float metalFxUpscaleFactor)
        {
            if (!_isActive || !float.IsFinite(renderScale) || !float.IsFinite(metalFxUpscaleFactor) ||
                scalingFilter < (int)ScalingFilter.Bilinear || scalingFilter > (int)ScalingFilter.MetalFx)
            {
                return false;
            }

            Interlocked.Exchange(ref _pendingRenderSettings, new RenderSettingsRequest(
                Math.Clamp(renderScale, 0.25f, 4f), (ScalingFilter)scalingFilter, metalFxUpscaleFactor));

            return true;
        }

        private void ApplyPendingRenderSettings()
        {
            RenderSettingsRequest request = Interlocked.Exchange(ref _pendingRenderSettings, null);

            if (request == null)
            {
                return;
            }

            // Render targets are resized lazily as they are next bound, the same
            // way the desktop resolution hotkeys work. Mipmapped textures keep
            // their native size below 1x (see the mip-chain downscale guard).
            GraphicsConfig.ResScale = request.RenderScale;
            ScalingFilter = request.Filter;
            MetalFxUpscaleFactor = request.MetalFxUpscaleFactor;
            SetScalingFilter();

            Logger.Info?.Print(LogClass.Gpu,
                $"Live render settings: {GraphicsConfig.ResScale:0.####}x (requested {request.RenderScale:0.###}x), {request.Filter}, MetalFX output {request.MetalFxUpscaleFactor:0.#}.");
        }''')
    # Apply on the GPU thread between guest frames, never mid-frame.
    edit(window, '''                    _pauseEvent.WaitOne();

                    _ticks += _chrono.ElapsedTicks;''',
         '''                    _pauseEvent.WaitOne();

                    ApplyPendingRenderSettings();

                    _ticks += _chrono.ElapsedTicks;''')
    library = 'src/Ryujinx.Library/Library.cs'
    edit(library, '        [UnmanagedCallersOnly(EntryPoint = "request_docked_mode")]',
         '''        [UnmanagedCallersOnly(EntryPoint = "request_render_settings")]
        public static byte RequestRenderSettings(float renderScale, int scalingFilter, float metalFxUpscaleFactor)
        {
            return Volatile.Read(ref _window)?.RequestRenderSettings(renderScale, scalingFilter, metalFxUpscaleFactor) == true
                ? (byte)1 : (byte)0;
        }

        [UnmanagedCallersOnly(EntryPoint = "request_docked_mode")]''')
    edit(swift + 'Core/MeloNX-Bridging-Header.h', 'uint8_t request_screenshot(void);',
         'uint8_t request_screenshot(void);\nuint8_t request_render_settings(float render_scale, int32_t scaling_filter, float metalfx_upscale_factor);')
    # Remember what the session launched with, so the in-game menu starts there.
    edit(swift + 'Core/RyujinxController.swift', '        isSessionDocked = !settings.disableDockedMode',
         '        isSessionDocked = !settings.disableDockedMode\n        LiveRenderSettings.shared.begin(settings, titleId: game.titleId)')


def apply_fsr_presentation_orientation():
    edit('src/Ryujinx.Graphics.Vulkan/Window.cs',
         '                    new Extents2D(dstX0, dstY0, dstX1, dstY1)\n                    );',
         '''                    // The legacy Area shader has its own Y-coordinate convention.
                    _scalingFilter is AreaScalingFilter
                        ? new Extents2D(dstX0, dstY0, dstX1, dstY1)
                        : destinationRegion);''')


def apply_upscaler_telemetry(swift):
    window = 'src/Ryujinx.Library/Window/WindowBase.cs'
    edit(window, '        private int _captureRequested;',
         '        private int _captureRequested;\n        private string _lastUpscalerStatus;')
    edit(window, '            Device = device;',
         '            Device = device;\n            UpscalerTelemetry.Report("Waiting for renderer");')
    edit(window, '            Span<byte> bytes = stackalloc byte[33];',
         '''            string upscaler = UpscalerTelemetry.Status;
            if (_lastUpscalerStatus != upscaler)
            {
                _lastUpscalerStatus = upscaler;
                CallbackRegistry.Invoke("upscaler_status", Encoding.UTF8.GetBytes(upscaler));
            }
            Span<byte> bytes = stackalloc byte[33];''')
    path = 'src/Ryujinx.Graphics.Vulkan/Window.cs'
    edit(path, '            if (metalFxPrepared)\n            {\n                ClearSwapchain',
         '''            if (!metalFxPrepared)
            {
                string active = _scalingFilter is FsrScalingFilter ? "FSR 1 · SDK 2.4 / 7539ae8"
                    : _scalingFilter is AreaScalingFilter ? "Area"
                    : _currentScalingFilter == ScalingFilter.Nearest ? "Nearest"
                    : _currentScalingFilter == ScalingFilter.MetalFx
                        ? (_metalFxUpscaleFactor <= 1 ? "Bilinear · MetalFX bypassed (1.0x)" : "Bilinear · MetalFX fallback")
                    : "Bilinear";
                Ryujinx.Common.Callbacks.UpscalerTelemetry.Report(active);
            }
            if (metalFxPrepared)
            {
                ClearSwapchain''')
    path = 'src/Ryujinx.Graphics.Vulkan/Effects/MetalFxScalingFilter.cs'
    edit(path, '''            if (Invoke(EncodeCallback, ref _pendingRequest))
            {
                return true;''',
         '''            if (Invoke(EncodeCallback, ref _pendingRequest))
            {
                UpscalerTelemetry.Report(_pendingRequest.Result == 2
                    ? "MetalFX · Metal 4 spatial" : "MetalFX · Compatible spatial");
                return true;''')
    edit(path, '            _available = false;\n            CallbackRegistry.Invoke(ResetCallback);',
         '            _available = false;\n            UpscalerTelemetry.Report("MetalFX encode failed · switching to Bilinear");\n            CallbackRegistry.Invoke(ResetCallback);')
    edit('src/Ryujinx.Graphics.OpenGL/Window.cs',
         '            GL.Disable(EnableCap.FramebufferSrgb);',
         '''            Ryujinx.Common.Callbacks.UpscalerTelemetry.Report(_currentScalingFilter switch
            {
                ScalingFilter.Fsr => "FSR 1 · legacy OpenGL shader",
                ScalingFilter.Area => "Area",
                ScalingFilter.Nearest => "Nearest",
                _ => "Bilinear",
            });
            GL.Disable(EnableCap.FramebufferSrgb);''')
    # The Swift receiver and HUD row are in the overlay's StatisticsHandler.swift
    # and PerformanceOverlay.swift; see apply_runtime_overhead.


def apply_metal_fx_presentation():
    window = 'src/Ryujinx.Graphics.Vulkan/Window.cs'
    edit(window, 'using System.Linq;', 'using System.Diagnostics;\nusing System.Linq;')
    edit(window, '''            if (metalFxPrepared)
            {
                // MoltenVK processes queue submissions asynchronously.''',
         '''            double metalFxWaitMs = 0;
            if (metalFxPrepared)
            {
                // MoltenVK processes queue submissions asynchronously.''')
    edit(window, '''                // synchronously during game startup.
                cbs.GetFence().Wait();''',
         '''                // synchronously during game startup.
                long waitStart = Stopwatch.GetTimestamp();
                cbs.GetFence().Wait();
                metalFxWaitMs = Stopwatch.GetElapsedTime(waitStart).TotalMilliseconds;
                SpeedReport.MoveToPresenting(waitStart);''')
    edit(window, '                    _metalFxScalingFilter.Encode();',
         '                    _metalFxScalingFilter.Encode(metalFxWaitMs);')

    path = 'src/Ryujinx.Graphics.Vulkan/Effects/MetalFxScalingFilter.cs'
    edit(path, '            public int Result;', '            public int Result;\n            public int DirectResize;')
    edit(path, '        private bool _hasLoggedConfiguration;',
         '''        private const int FenceSampleFrames = 240;
        private int _fenceSamples;
        private double _fenceWaitTotalMs;
        private double _fenceWaitMaxMs;

        private bool _hasLoggedConfiguration;''')
    edit(path, '        public bool Encode()', '        public bool Encode(double fenceWaitMs)')
    edit(path, '''                UpscalerTelemetry.Report(_pendingRequest.Result == 2
                    ? "MetalFX · Metal 4 spatial" : "MetalFX · Compatible spatial");''',
         '''                UpscalerTelemetry.Report((_pendingRequest.Result, _pendingRequest.DirectResize) switch
                {
                    (2, 1) => "MetalFX · Metal 4 spatial · Direct resize",
                    (2, _) => "MetalFX · Metal 4 spatial",
                    (_, 1) => "MetalFX · Compatible spatial · Direct resize",
                    _ => "MetalFX · Compatible spatial",
                });

                _fenceWaitTotalMs += fenceWaitMs;
                _fenceWaitMaxMs = Math.Max(_fenceWaitMaxMs, fenceWaitMs);
                if (++_fenceSamples == FenceSampleFrames)
                {
                    Logger.Info?.Print(LogClass.Gpu,
                        $"MetalFX Vulkan fence wait over {_fenceSamples} frames: " +
                        $"mean {_fenceWaitTotalMs / _fenceSamples:F2} ms, max {_fenceWaitMaxMs:F2} ms.");
                    _fenceSamples = 0;
                    _fenceWaitTotalMs = 0;
                    _fenceWaitMaxMs = 0;
                }''')


def apply_live_docked_mode(swift):
    library = 'src/Ryujinx.Library/Library.cs'
    window = 'src/Ryujinx.Library/Window/WindowBase.cs'
    edit(library, '        [UnmanagedCallersOnly(EntryPoint = "toggle_pause_emulation")]',
         '''        [UnmanagedCallersOnly(EntryPoint = "request_docked_mode")]
        public static byte RequestDockedMode(byte docked)
        {
            return Volatile.Read(ref _window)?.RequestDockedMode(docked != 0) == true ? (byte)1 : (byte)0;
        }

        [UnmanagedCallersOnly(EntryPoint = "toggle_pause_emulation")]''')
    edit(window, '        public bool _isActive;',
         '''        public volatile bool _isActive;
        private int _pendingDockedMode = -1;

        public bool RequestDockedMode(bool docked)
        {
            if (!_isActive)
            {
                return false;
            }

            Interlocked.Exchange(ref _pendingDockedMode, docked ? 1 : 0);
            return true;
        }''')
    edit(window, '                UpdateFrame();',
         '''                // Apply on the session thread before updating guest controllers.
                if (Volatile.Read(ref _pendingDockedMode) >= 0)
                {
                    int docked = Interlocked.Exchange(ref _pendingDockedMode, -1);
                    Device.ChangeDockedModeState(docked != 0);
                }

                UpdateFrame();''')
    edit(swift + 'Core/MeloNX-Bridging-Header.h', 'void report_memory_pressure(uint8_t critical);',
         'void report_memory_pressure(uint8_t critical);\nuint8_t request_docked_mode(uint8_t docked);')
    edit(swift + 'Core/RyujinxController.swift', '    @Published var _isPaused: Bool = false',
         '''    @Published private(set) var isSessionDocked = false

    func setSessionDockedMode(_ docked: Bool) {
        guard isRunning.isRunning(), request_docked_mode(docked ? 1 : 0) != 0 else { return }
        isSessionDocked = docked
    }

    @Published var _isPaused: Bool = false''')
    edit(swift + 'Core/RyujinxController.swift', '        settings.backendThreading = .on',
         '        settings.backendThreading = .on\n        isSessionDocked = !settings.disableDockedMode')


def apply_profile_manager_fix(swift):
    library = 'src/Ryujinx.Library/Library.cs'
    accounts = 'src/Ryujinx.Horizon/Sdk/Account/Impl/'
    edit(accounts + 'ApplicationServiceServer.cs',
         '''            // NOTE: As we returned an invalid UserId if there is more than one user earlier, now we can return only the first one.
            userId = Services.Account.AccountService.AccountManager.GetFirst().UserId;''',
         '''            // Honor the profile selected in the frontend when a game auto-selects a user.
            AccountManager manager = Services.Account.AccountService.AccountManager;
            userId = (manager.LastOpenedUser ?? manager.GetFirst()).UserId;''')
    edit(accounts + 'AccountManager.cs',
         'OpenUser(commandLineUserProfileOverride == default ? _accountSaveDataManager.LastOpened : commandLineUserProfileOverride);',
         '''Uid selected = commandLineUserProfileOverride == default ? _accountSaveDataManager.LastOpened : commandLineUserProfileOverride;
                OpenUser(_profiles.ContainsKey(selected.ToString()) ? selected : DefaultUserId);''')
    edit(accounts + 'AccountManager.cs',
         '''            if (_profiles.TryGetValue(userId.ToString(), out UserProfile profile))
            {
                // TODO: Support multiple open users ?
                foreach (UserProfile userProfile in GetAllUsers())
                {
                    if (userProfile == LastOpenedUser)
                    {
                        userProfile.AccountState = AccountState.Closed;

                        break;
                    }
                }

                (LastOpenedUser = profile).AccountState = AccountState.Open;

                _accountSaveDataManager.LastOpened = userId;
            }

            _accountSaveDataManager.Save(_profiles);''',
         '''            if (!_profiles.TryGetValue(userId.ToString(), out UserProfile profile))
            {
                return;
            }

            UserProfile previousUser = LastOpenedUser;
            Uid previousId = _accountSaveDataManager.LastOpened;
            AccountState previousState = previousUser?.AccountState ?? AccountState.Closed;
            long previousTimestamp = previousUser?.LastModifiedTimestamp ?? 0;
            AccountState nextState = profile.AccountState;
            long nextTimestamp = profile.LastModifiedTimestamp;
            if (previousUser != null && previousUser != profile)
            {
                previousUser.AccountState = AccountState.Closed;
            }
            (LastOpenedUser = profile).AccountState = AccountState.Open;
            _accountSaveDataManager.LastOpened = userId;

            try
            {
                _accountSaveDataManager.Save(_profiles);
            }
            catch
            {
                profile.AccountState = nextState;
                profile.LastModifiedTimestamp = nextTimestamp;
                if (previousUser != null)
                {
                    previousUser.AccountState = previousState;
                    previousUser.LastModifiedTimestamp = previousTimestamp;
                }
                LastOpenedUser = previousUser;
                _accountSaveDataManager.LastOpened = previousId;
                throw;
            }''')
    edit(accounts + 'AccountManager.cs',
         '''                AddUser("MeloNX", DefaultUserImage, DefaultUserId);

                OpenUser(DefaultUserId);
            }
        }''',
         '''                AddUser("MeloNX", DefaultUserImage, DefaultUserId);
            }

            Uid selected = _accountSaveDataManager.LastOpened;
            if (!_profiles.ContainsKey(selected.ToString()))
            {
                selected = _profiles.ContainsKey(DefaultUserId.ToString()) ? DefaultUserId : _profiles.Values.First().UserId;
            }
            OpenUser(selected);
        }

        public bool UpdateUser(Uid id, string name, byte[] image)
        {
            if (!_profiles.TryGetValue(id.ToString(), out UserProfile profile) || string.IsNullOrWhiteSpace(name))
            {
                return false;
            }

            string previousName = profile.Name;
            byte[] previousImage = profile.Image;
            long previousTimestamp = profile.LastModifiedTimestamp;
            profile.Name = name;
            if (image != null)
            {
                profile.Image = image;
            }

            try
            {
                _accountSaveDataManager.Save(_profiles);
                return true;
            }
            catch
            {
                profile.Name = previousName;
                profile.Image = previousImage;
                profile.LastModifiedTimestamp = previousTimestamp;
                throw;
            }
        }''')
    edit(accounts + 'AccountSaveDataManager.cs',
         '                        profiles.AddOrUpdate(profile.UserId, addedProfile, (key, old) => addedProfile);',
         '                        profiles.AddOrUpdate(addedProfile.UserId.ToString(), addedProfile, (key, old) => addedProfile);')
    edit(accounts + 'AccountSaveDataManager.cs',
         '            JsonHelper.SerializeToFile(_profilesJsonPath, profilesJson, _serializerContext.ProfilesJson);',
         '''            if (OperatingSystem.IsIOS())
            {
                string temporaryPath = _profilesJsonPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
                try
                {
                    JsonHelper.SerializeToFile(temporaryPath, profilesJson, _serializerContext.ProfilesJson);
                    File.Move(temporaryPath, _profilesJsonPath, overwrite: true);
                }
                finally
                {
                    File.Delete(temporaryPath);
                }
            }
            else
            {
                JsonHelper.SerializeToFile(_profilesJsonPath, profilesJson, _serializerContext.ProfilesJson);
            }''')
    edit(library,
         '''        [UnmanagedCallersOnly(EntryPoint = "open_user")]
        public static void OpenUser(IntPtr userId)
        {
            string name = Marshal.PtrToStringAnsi(userId);

            Ryujinx.Horizon.Sdk.Account.Types.Uid userIdObj = new(name);
            _accountManager.OpenUser(userIdObj);
        }''',
         '''        [UnmanagedCallersOnly(EntryPoint = "open_user")]
        public static byte OpenUser(nint userId)
        {
            try
            {
                AccountManager accountManager = _accountManager;
                var id = new Ryujinx.Horizon.Sdk.Account.Types.Uid(Marshal.PtrToStringUTF8(userId));
                if (accountManager == null || !accountManager.GetAllUsers().Any(profile => profile.UserId == id))
                {
                    return 0;
                }

                accountManager.OpenUser(id);
                return 1;
            }
            catch (Exception error)
            {
                Console.WriteLine($"[Profiles] Select failed: {error.Message}");
                return 0;
            }
        }

        [UnmanagedCallersOnly(EntryPoint = "update_user_profile")]
        public static byte UpdateUserProfile(nint userId, nint name, nint image, int imageLength)
        {
            try
            {
                var id = new Ryujinx.Horizon.Sdk.Account.Types.Uid(Marshal.PtrToStringUTF8(userId));
                byte[] avatar = null;
                if (image != 0 && imageLength > 0)
                {
                    avatar = new byte[imageLength];
                    Marshal.Copy(image, avatar, 0, imageLength);
                }

                return _accountManager?.UpdateUser(id, Marshal.PtrToStringUTF8(name), avatar) == true ? (byte)1 : (byte)0;
            }
            catch (Exception error)
            {
                Console.WriteLine($"[Profiles] Update failed: {error.Message}");
                return 0;
            }
        }''')
    edit(library, '            _accountManager.OpenUser(userIdObj);', '            _accountManager.CloseUser(userIdObj);')
    edit(swift + 'Core/MeloNX-Bridging-Header.h', 'uint8_t request_docked_mode(uint8_t docked);',
         '''uint8_t request_docked_mode(uint8_t docked);
uint8_t open_user(const char* user_id);
uint8_t update_user_profile(const char* user_id, const char* name, const void* image, int32_t image_length);''')
    edit(swift + 'Core/Ryujinx.swift',
         '''    static func openUser(userId: String) {
        userId.withCString { open_user($0) }
    }''',
         '''    @discardableResult
    static func openUser(userId: String) -> Bool {
        userId.withCString { open_user($0) != 0 }
    }

    static func updateUser(userId: String, name: String, image: Data?) -> Bool {
        userId.withCString { id in
            name.withCString { name in
                guard let image else { return update_user_profile(id, name, nil, 0) != 0 }
                return image.withUnsafeBytes { buffer in
                    update_user_profile(id, name, buffer.baseAddress, Int32(buffer.count)) != 0
                }
            }
        }
    }''')
    edit(swift + 'Core/Ryujinx.swift',
         '@_silgen_name("open_user")\nfileprivate func open_user(_ userid: UnsafePointer<CChar>!)\n\n', '')
    edit(swift + 'UI/Main/Accounts/AccountSelector.swift',
         '''                                Ryujinx.closeUser(userId: profiles.last_opened)
                                
                                Ryujinx.openUser(userId: profile.user_id)''',
         '''                                guard Ryujinx.openUser(userId: profile.user_id) else { return }''')
    edit(swift + 'UI/Main/Accounts/EditAccount.swift',
         '    @Binding var account: Account?',
         '    let account: Account\n    @State private var saveFailed = false')
    edit(swift + 'UI/Main/Accounts/EditAccount.swift',
         '        if let account {\n            NavigationStack {',
         '        NavigationStack {')
    edit(swift + 'UI/Main/Accounts/EditAccount.swift',
         '''            }
        }
    }
    
    func saveChanges() {
        if name.isEmpty { return }
        guard let account else { return }
        
        self.account?.name = name
        if let selectedImage {
            let imageData = selectedImage.jpgData() ?? Data()
            self.account?.image = imageData.base64EncodedString()
        }
        
        presentationMode.wrappedValue.dismiss()
        print("Account Updated for \\(account.name)")
    }''',
         '''        }
        .alert("Could not save profile", isPresented: $saveFailed) {
            Button("OK", role: .cancel) { }
        }
    }

    func saveChanges() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let avatar = selectedImage?.jpgData()
        guard (selectedImage == nil || avatar != nil),
              Ryujinx.updateUser(userId: account.id, name: trimmedName, image: avatar) else {
            saveFailed = true
            return
        }
        presentationMode.wrappedValue.dismiss()
    }''')


def apply_guest_ram_fix(swift):
    # The base device owns audio, GPU and guest RAM; Switch adds the kernel. Each constructor unwinds
    # what it created when a later step fails.
    path = 'src/Ryujinx.Horizon/Common/Device.cs'
    edit(path, 'using Ryujinx.Audio.Integration;\n', 'using Ryujinx.Audio.Integration;\nusing Ryujinx.Common;\n')
    edit(path, '''            Current = this;
            Config = config;''', '''            using var startup = new StartupResourceScope();
            Current = this;
            startup.Defer(() => Current = null);
            Config = config;''')
    edit(path, 'new GpuContext(renderer, config.DirtyHacks);', 'startup.Track(new GpuContext(renderer, config.DirtyHacks));')
    edit(path, 'new CompatLayerHardwareDeviceDriver(audioDeviceDriver);',
         'startup.Track(new CompatLayerHardwareDeviceDriver(audioDeviceDriver));')
    edit(path, '''            MemoryAllocationFlags memoryAllocationFlags = OperatingSystem.IsIOS() ||
                    config.MemoryManagerMode == MemoryManagerMode.SoftwarePageTable
                ? MemoryAllocationFlags.None
                : MemoryAllocationFlags.Reserve | MemoryAllocationFlags.Mirrorable;
            
            Memory = new MemoryBlock(config.MemoryConfiguration.DramSize, memoryAllocationFlags);
        }''', '''            Memory = startup.Track(GuestRamAllocator.Create(config.MemoryConfiguration.DramSize, config.MemoryManagerMode, OperatingSystem.IsIOS()));
            startup.Commit();
        }

        /// <summary>
        /// Releases what the base constructor created, for when a derived constructor fails afterwards.
        /// </summary>
        protected void ReleaseFailedStartup()
        {
            Gpu.Dispose();
            AudioDeviceDriver.Dispose();
            Memory.Dispose();
            Current = null;
        }''')
    edit(path, '''            GC.SuppressFinalize(this);
            Dispose(true);''', '''            GC.SuppressFinalize(this);

            if (global::System.Threading.Interlocked.Exchange(ref _disposed, 1) == 0)
            {
                Dispose(true);
            }''')
    edit(path, '        public bool IsPaused { get; private set; }', '        private int _disposed;\n\n        public bool IsPaused { get; private set; }')
    edit(path, '                FileSystem.Dispose();', '                if (!OperatingSystem.IsIOS()) FileSystem.Dispose();')
    path = 'src/Ryujinx.HLE/Switch.cs'
    edit(path, '''            // Assign System first, as some System Init code needs it assigned
            System = new Horizon.Horizon(''', '''            using var startup = new StartupResourceScope();
            startup.Defer(ReleaseFailedStartup);

            // Assign System first, as some System Init code needs it assigned
            System = startup.Track(new Horizon.Horizon(''')
    edit(path, '                crashEmulation);\n\n#pragma', '                crashEmulation));\n\n#pragma')
    edit(path, '''                    "Could not subscribe to host memory pressure notifications; caches will only be trimmed by their own limits.");
            }
''', '''                    "Could not subscribe to host memory pressure notifications; caches will only be trimmed by their own limits.");
            }

            startup.Commit();
''')
    library = 'src/Ryujinx.Library/Library.cs'
    edit(library, 'using CommandLine;', 'using CommandLine;\nusing Ryujinx.Common;')
    edit(library, '                Options managed = OptionsNativeHelper.FromNative(nativeOptions);',
         '                StartupErrors.Clear();\n                Options managed = OptionsNativeHelper.FromNative(nativeOptions);')
    edit(library, '                Console.WriteLine(e.ToString());\n                return -1;',
         '                StartupErrors.Set(e);\n                Console.WriteLine(e.ToString());\n                return -1;')
    edit(library, '            _inputManager.Dispose();',
         '            if (!OperatingSystem.IsIOS()) _inputManager.Dispose();')
    edit(library, '            LibHacHorizonManager.Initialize(_virtualFileSystem);\n\n            _accountManager',
         '''            if (!OperatingSystem.IsIOS())
            {
                LibHacHorizonManager.Initialize(_virtualFileSystem);
            }

            _accountManager''')
    edit(library, '                LoadApplication(option);',
         '                if (!LoadApplication(option)) throw new InvalidOperationException("The title loader could not start this game. See the session log for its load error.");')
    edit(library, '            _emulationContext.Dispose();\n            _window.Dispose();', '')
    p = DEST / library
    source = p.read_text(encoding='utf-8-sig')
    start = source.index('        private static bool LoadApplication(Options options)')
    end = source.index('        // GameInfo', start)
    block = source[start:end]
    block = block.replace('            string path = options.InputPath;',
        '            using var startup = new StartupResourceScope();\n            startup.Defer(() => { _emulationContext = null; _window = null; });\n            string path = options.InputPath;')
    block = block.replace('WindowBase window = CreateWindow(options);',
        'WindowBase window = startup.Track(CreateWindow(options));')
    block = block.replace('IRenderer renderer = CreateRenderer(options, window);',
        'IRenderer renderer = startup.Track(CreateRenderer(options, window));')
    block = block.replace('            _emulationContext = InitializeEmulationContext(window, renderer, options);',
        '''            _emulationContext = null;
            Switch context = InitializeEmulationContext(window, renderer, options);
            _emulationContext = context;
            startup.Release(renderer); // Owned by context.Gpu after construction.
            startup.Defer(() => CleanupSession(context));''')
    block = block.replace('_emulationContext.Dispose(); ', '').replace('                _emulationContext.Dispose();\n', '').replace('                                _emulationContext.Dispose();\n', '')
    assert 'startup.Release(renderer)' in block and '_emulationContext.Dispose();' not in block
    helper = '''        private static void CleanupSession(Switch context)
        {
            void Release(string name, Action action)
            {
                try { action(); }
                catch (ObjectDisposedException) { }
                catch (Exception error) { Console.WriteLine($"[Cleanup] {name}: {error.Message}"); }
            }
            // Stop guest CPU/service threads before releasing GPU resources,
            // then release guest RAM. Keep app-owned files/input available.
            Release("processes", context.Processes.ClearAllProcesses);
            Release("kernel", context.System.Dispose);
            Release("GPU", context.DisposeGpu);
            Release("guest RAM/audio", context.Dispose);
            Console.WriteLine("[Cleanup] Guest session released.");
        }

'''
    source = source[:start] + block + helper + source[end:]
    p.write_text(source, encoding='utf-8', newline='\n')
    window = 'src/Ryujinx.Library/Window/WindowBase.cs'
    # Exit requests stop; resource disposal belongs to the owning session after
    # the GPU worker has finished, not to the UI caller issuing the stop.
    edit(window, '            Device.Dispose();\n\n            if (_isStopped)',
         '            if (_isStopped)')
    edit(library, '                _window.Exit();\n                _emulationContext.Dispose();',
         '                _window.Exit();')
    edit(window, '        private bool _isStopped;', '        private bool _isStopped;\n        private bool _disposed;')
    edit(window, '            if (disposing)\n            {',
         '            if (disposing && !_disposed)\n            {\n                _disposed = true;')
    # Expose the managed exception text to the native UI instead of only -1.
    bridge = swift + 'Core/Ryujinx.swift'
    edit(bridge, '    static func stopEmulation() {', '''    static var lastStartupError: String {
        var buffer = [CChar](repeating: 0, count: 4096)
        _ = buffer.withUnsafeMutableBufferPointer {
            MeloNX.copy_last_startup_error($0.baseAddress, Int32($0.count))
        }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func stopEmulation() {''')
    with (DEST / bridge).open('a', encoding='utf-8', newline='\n') as target:
        target.write('\n@_silgen_name("copy_last_startup_error")\nfileprivate func copy_last_startup_error(_ buffer: UnsafeMutablePointer<CChar>?, _ capacity: Int32) -> Int32\n')
    edit(swift + 'Core/RyujinxController.swift', 'self.isRunning = .crashed(result: "Code: \\(response)")',
         'let detail = Ryujinx.lastStartupError\n                    self.isRunning = .crashed(result: detail.isEmpty ? "Code: \\(response)" : detail)')

def apply_game_thread_priority(swift):
    '''The switch and the engine side are in overlay GameThreadPriority.swift and HostThreadPriority.cs.'''
    edit(swift + 'Core/RyujinxController.swift',
         '        gameThread.stackSize = 8 * 1024 * 1024\n',
         '        gameThread.stackSize = 8 * 1024 * 1024\n        GameThreadPriority.apply(to: gameThread)\n')
    edit(swift + 'UI/Main/Settings/SettingsView.swift',
         '                .pickerStyle(.menu)\n            } header: {\n                Text("CPU Configuration")',
         '                .pickerStyle(.menu)\n                GameThreadPriorityToggle()\n                SpeedReportToggle()\n            } header: {\n                Text("CPU Configuration")')

def apply_mod_switches(swift):
    '''Upstream saves the Mod Manager switches to a file the engine never reads. See overlay ModSwitches.swift.'''
    edit(swift + 'Core/RyujinxController.swift',
         '        settings.inputPath = game.fileURL.path\n',
         '''        ModMetadata.publishSwitches(for: game.titleId)
        settings.inputPath = game.fileURL.path
''')
    edit(swift + 'UI/Main/GamesList/AddonManager/ModsManagerSheet.swift',
         '''    init(mods: [Mod] = []) {
        self.mods = mods
    }
}
''', '''    init(mods: [Mod] = []) {
        self.mods = mods
    }

    /// Hands the saved switches to the engine. Without any (the Mod Manager was never opened for this
    /// game), the engine's own file stays as it is.
    static func publishSwitches(for titleId: String) {
        let saved = URL.modsFolderURL.appendingPathComponent("metadata").appendingPathComponent("\\(titleId).json")
        guard let data = try? Data(contentsOf: saved),
              let metadata = try? JSONDecoder().decode(ModMetadata.self, from: data) else { return }
        do {
            try ModSwitches.publish(documents: URL.documentsDirectory.path, titleId: titleId,
                                    disabled: metadata.mods.filter { !$0.enabled }.map(\\.name))
        } catch {
            print("Failed to pass the mod switches to the engine: \\(error)")
        }
    }
}
''')

def apply_session_data(swift):
    '''The engine side is GameSession.cs, SpeedReport.cs and PipelineCacheManager.cs; the app side SessionData.swift.'''
    controller = swift + 'Core/RyujinxController.swift'
    edit(controller, '            Ryujinx.togglePauseEmulation(_isPaused)\n',
         '''            Ryujinx.togglePauseEmulation(_isPaused)
            if newValue, isRunning.isRunning() { SessionData.save() }
''')
    edit(controller, '        MetalFxBridge.beginSession()\n', '        MetalFxBridge.beginSession()\n        SessionData.begin()\n')

def apply_game_settings(swift):
    '''A game's own settings hold only what makes sense for one game (GameOptions.swift); everything else
    follows the normal settings. The pages are ConsoleSettingsView.swift and PerGameSettings.swift.'''
    edit(swift + 'Core/Models/Options/Options.swift', '    // Value\n    var inputPath: String\n',
         '''    /// Only in a game's own settings: the ones changed for that game. See GameOptions.swift.
    var gameOverrides: [String]?

    // Value
    var inputPath: String
''')
    codec = swift + 'Core/Models/Options/Options+Codable.swift'
    edit(codec, '        case expandRAM, ignoreMissingServices\n', '        case expandRAM, ignoreMissingServices, gameOverrides\n')
    edit(codec, '        try c.encodeIfPresent(graphicsShadersDumpPath, forKey: .graphicsShadersDumpPath)\n',
         '''        try c.encodeIfPresent(graphicsShadersDumpPath, forKey: .graphicsShadersDumpPath)
        try c.encodeIfPresent(gameOverrides, forKey: .gameOverrides)
''')
    edit(codec, '        graphicsShadersDumpPath = try c.decodeIfPresent(String.self, forKey: .graphicsShadersDumpPath)\n',
         '''        graphicsShadersDumpPath = try c.decodeIfPresent(String.self, forKey: .graphicsShadersDumpPath)
        gameOverrides = try c.decodeIfPresent([String].self, forKey: .gameOverrides)
''')
    controller = swift + 'Core/RyujinxController.swift'
    edit(controller, '''    func loadPerGameConfig(_ titleId: String) {
        let url''', '''    func loadPerGameConfig(_ titleId: String) {
        loadConfig()
        GameOptions.removeOldAppSwitches(titleId: titleId)
        let url''')
    edit(controller, '''        if NativeSettingsManager.exists(game.titleId) {
            NativeSettingsManager.setShared(game.titleId, pullOriginal: true)
        }
''', '''        // The app's own switches are the same for every game.
        GameOptions.removeOldAppSwitches(titleId: game.titleId)
''')
    edit(controller, '            perSettings[titleId] = try Options.loadFromJSON(at: url)\n',
         '            perSettings[titleId] = try GameOptions.effective(saved: Options.loadFromJSON(at: url), normal: settings)\n')
    edit(controller, '        guard let gameSettings = perSettings[titleId] else { return }\n',
         '''        guard var gameSettings = perSettings[titleId] else { return }
        gameSettings.gameOverrides = GameOptions.names(in: gameSettings, normal: settings)
''')
    edit(controller, '    @discardableResult\n    func removePerGameConfig(', '''    /// The settings a game has of its own, by name; empty when it follows the normal ones in everything.
    func gameChanges(_ titleId: String) -> [String] {
        perSettings[titleId].map { GameOptions.names(in: $0, normal: settings) } ?? []
    }

    /// A game's settings page changed something.
    func editGameSettings(_ titleId: String, to options: Options) {
        perSettings[titleId] = GameOptions.edited(from: perSettings[titleId] ?? settings, to: options, normal: settings)
        schedulePerGameConfigSave(titleId)
    }

    /// Leaving a game's settings page: a game with no settings of its own needs no file.
    func finishPerGameEditing(_ titleId: String) {
        guard perSettings[titleId] != nil else { return }
        if gameChanges(titleId).isEmpty {
            removePerGameConfig(titleId)
        } else {
            savePerGameConfig(titleId)
        }
    }

    @discardableResult
    func removePerGameConfig(''')
    sheet = swift + 'UI/Main/GamesList/Elements/GameInfoSheet.swift'
    edit(sheet, '    @State var time: String? = nil\n', '    @State var time: String? = nil\n    @State private var shaders: ShaderStorage?\n')
    edit(sheet, '''                    HStack {
                        Text("**File Type**")''', '''                    HStack {
                        Text("**Shaders**")
                        Spacer()
                        Text(shaders?.summary ?? "\u2014")
                            .foregroundColor(Color.secondary)
                    }
                    
                    HStack {
                        Text("**File Type**")''')
    edit(sheet, '            .navigationTitle(game.titleName)\n',
         '            .navigationTitle(game.titleName)\n            .task { shaders = await ShaderStorage.load(titleId: game.titleId) }\n')


def remove_memorial(swift):
    '''The owner asked for no memorial text. A saved "lily" theme falls back to Default in ThemeManager.'''
    settings = DEST / (swift + 'UI/Main/Settings/SettingsView.swift')
    source = settings.read_text(encoding='utf-8-sig')
    line = source.index('''                    Text("In memoriam of 'Lily'")''')
    start = source.rindex('            \n            Section {\n', 0, line)
    end = source.index('\n            }\n', line) + len('\n            }\n')
    settings.write_text(source[:start] + source[end:], encoding='utf-8', newline='\n')
    strings = swift + 'Assets/Localizable.xcstrings'
    edit(strings, '''    "In memoriam of 'Lily'" : {
      "comment" : "A text label that reads \\"In memoriam of 'Lily'\\".",
      "isCommentAutoGenerated" : true
    },
''', '')
    theme = swift + 'Common/Themes/AppTheme.swift'
    edit(theme, '    case lily            = "In Remembrance of Lily"\n', '')
    edit(theme, '''        case .lily:
            LinearGradient(
                colors: [Color(hex: "#0D0A1F"), Color(hex: "#1A0E3D"), Color(hex: "#120D35")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
''', '')
    edit(theme, '''        case .lily:
            return .average(hexes: ["#0D0A1F", "#1A0E3D", "#120D35"])
''', '')
    edit(theme, '        .lily,\n', '')
    edit(theme, '''    static let lily = AppTheme(
        id: "lily",
        name: "Always Remembered",
        accentColorHex: "#9B5EFF",
        accentSecondaryHex: "#BF92FF",
        backgroundStyle: .lily,
        isDark: true
    )
    
''', '')


def remove_credits_section(swift):
    '''The owner wants no credits in Settings. The licence of the cartridge model asks for them, so build.sh
    puts CREDITS.md with the app's other notices.'''
    settings = DEST / (swift + 'UI/Main/Settings/SettingsView.swift')
    source = settings.read_text(encoding='utf-8-sig')
    start = source.index('            \n            Section("Reference/Credits") {\n')
    end = source.index('\n            }\n', start) + len('\n            }\n')
    settings.write_text(source[:start] + source[end:], encoding='utf-8', newline='\n')
    strings = DEST / (swift + 'Assets/Localizable.xcstrings')
    source = strings.read_text(encoding='utf-8-sig')
    for text in ('Reference/Credits', 'https://skfb.ly/', 'https://www.printables.com/', 'Socket by @depmots',
                 '3D Cartridge Inspiration:', '\\"Nintendo Switch Cartridge\\" Model:'):
        start = source.index('    "' + text)
        source = source[:start] + source[source.index('\n    },\n', start) + len('\n    },\n'):]
    json.loads(source)
    strings.write_text(source, encoding='utf-8', newline='\n')


def apply_launch_game_match(swift):
    '''Upstream compared the game's name with title IDs, which always "found" an arbitrary game.'''
    intent = swift + 'Common/Intents/LaunchGameIntent.swift'
    edit(intent, '''        let name = findClosestGameName(input: gameName, games: ryujinx.compactMap(\\.titleName))
        
        var urlString = "melonx://game?name=\\(name ?? gameName)"
        
        if let gameTitleId = findClosestGameName(input: gameName, games: ryujinx.compactMap(\\.titleId)) {
            urlString = "melonx://game?id=\\(gameTitleId)"
        }
        
        if let url = URL(string: urlString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
''', '''        guard let index = GameNameMatch.index(of: gameName, in: ryujinx.map(\\.titleName)) else { return .result() }
        let game = ryujinx[index]
        
        // Homebrew has no ID of its own, so several entries can share one.
        let hasOwnId = ryujinx.filter { $0.titleId == game.titleId }.count == 1
        var link = URLComponents()
        link.scheme = "melonx"
        link.host = "game"
        link.queryItems = [hasOwnId ? URLQueryItem(name: "id", value: game.titleId)
                                    : URLQueryItem(name: "name", value: game.titleName)]
        
        if let url = link.url {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
''')
    text = (DEST / intent).read_text(encoding='utf-8')
    start = text.index('    \n    func levenshteinDistance(')
    end = text.index('}\n\n@available(iOS 16.0, *)\nstruct GameOptionsProvider')
    (DEST / intent).write_text(text[:start] + text[end:], encoding='utf-8', newline='\n')

def remove_airplay(swift):
    '''The owner does not use the second-screen (AirPlay or cable) window, its library page and its
    copy of the game. Without them iOS mirrors the whole device, as for any other app.'''
    for name in ('Common/AirPlay/Air.swift', 'UI/Main/AirplayView.swift'):
        (DEST / swift / name).unlink()
    content = swift + 'UI/Main/ContentView.swift'
    edit(content, '''            Air.play(AnyView(AirplayView().environmentObject(ryujinxController)))
            
            try? await''', '''            try? await''')
    edit(content, '''                .onAppear() {
                    Air.play(AnyView(NoJITView(game: game).environmentObject(ryujinxController)))
                }
                .onDisappear() {
                    if case .started(game: _, state: let state) = ryujinxController.isRunning {
                        switch state {
                        case .entitlement, .extendedEntitlement:
                            Air.play(AnyView(EmptyView()))
                        case .usersList:
                            Air.play(AnyView(EmptyView()))
                        default: break
                        }
                    } else {
                        Air.play(AnyView(AirplayView().environmentObject(ryujinxController)))
                    }
                }
''', '')
    edit(swift + 'Core/Ryujinx.swift', ' ?? Air.shared.airScreen?.maximumFramesPerSecond', '')
    edit(swift + 'Common/Models/CardType.swift', '''    static var airplayCases: [CardType] {
        allCases
    }
    
''', '')
    app = swift + 'UI/MeloNXApp.swift'
    edit(app, '    private var displayRegistration: AnyObject?\n\n', '')
    edit(app, '''
        if #available(iOS 27.0, *) {
            let configuration = UISceneConfiguration()
            configuration.delegateClass = ExternalDisplaySceneDelegate.self
            displayRegistration = registerSceneAccessory(
                .externalNonInteractive(sceneConfiguration: configuration)
            )
        }
''', '')
    edit(swift + 'UI/Main/Settings/SettingsView.swift', '''                Picker("AirPlay Library View", selection: nativeSettingsManager.airplayCard(CardType.carousel).projectedValue) {
                    ForEach(CardType.airplayCases, id: \\.self) { type in
                        Text(type.displayName).tag(type)
                    }
                }.contextMenu {
                    Button("Help") {
                        AppAlerts.showSyncAlert(title: "About \\"AirPlay Library View\\"", message: "When a controller is connected, the library will be shown on the AirPlay view instead of the main screen.", hasCancel: false)
                    }
                }
                
                
''', '')
    edit(swift + 'Assets/Localizable.xcstrings', '    "AirPlay Library View" : {\n\n    },\n', '')
    info = DEST / (swift + 'Info.plist')
    with info.open('rb') as stream: data = plistlib.load(stream)
    scenes = data['UIApplicationSceneManifest']['UISceneConfigurations']
    del scenes['UIWindowSceneSessionRoleExternalDisplay'], scenes['UIWindowSceneSessionRoleExternalDisplayNonInteractive']
    assert list(scenes) == ['UIWindowSceneSessionRoleApplication']
    with info.open('wb') as stream: plistlib.dump(data, stream)
    # Swift is only compiled on CI, so stop here if a MeloNX update adds another use.
    for path in (DEST / swift).rglob('*'):
        if path.suffix in ('.swift', '.plist', '.xcstrings') and re.search(
                rb'airplay|\bAir\.|ExternalDisplay|registerSceneAccessory', path.read_bytes(), re.I):
            raise RuntimeError('AirPlay is still used in ' + str(path))

def apply_jit_flow_fix(swift):
    # The original framework uses BRK 0xf00d/x16=1. Select its matching
    # StikDebug script explicitly, with the current process and bundle ID.
    path = DEST / (swift + 'Common/JIT/EnableJIT.swift')
    source = path.read_text(encoding='utf-8-sig')
    start = source.index('        var urlScheme: String = "stikjit://enable-jit"')
    end = source.index('\n    }\n}', start)
    source = source[:start] + '''        let legacyScript = ProcessInfo.processInfo.hasTXM ? nil : script
        guard let launchURL = JITSessionState.stikDebugURL(
            bundleIdentifier: bundle, pid: getpid(), legacyScript: legacyScript
        ) else {
            jitSessionState.activationFailed()
            return
        }
        openURL(launchURL)''' + source[end:]
    source = source.replace('static func enableJIT(_ provider: JITProvider) {',
        'static func enableJIT(_ provider: JITProvider, explicitRetry: Bool = false) {')
    source = source.replace('        self.provider = provider\n',
        '        guard jitSessionState.beginActivation(explicitRetry: explicitRetry) else { return }\n        self.provider = provider\n')
    source = source.replace('completionHandler: nil)',
        'completionHandler: { opened in\n            if !opened { Task { @MainActor in jitSessionState.activationFailed() } }\n        })')
    path.write_text(source, encoding='utf-8', newline='\n')
    path = DEST / (swift + 'Common/JITChecker.swift')
    source = path.read_text(encoding='utf-8-sig')
    start = source.index('func jitEnabled() -> Bool {')
    end = source.index('\nfunc checkDebugged()', start)
    source = source[:start] + '''let jitSessionState = JITSessionState()

func jitEnabled() -> Bool {
    if jitSessionState.isReady { return true }
    let attached = checkDebugged()
    return jitSessionState.checkReady(debuggerAttached: attached) {
        if #available(iOS 19, *) {
            return RyujinxController.attemptToMapDualMapping()
        }
        return allocateTest()
    }
}
''' + source[end:]
    source = source.replace('var flags: Int = 0', 'var flags: UInt32 = 0')
    source = source.replace('usersize: Int32) -> Int32', 'usersize: Int) -> Int32')
    source = source.replace('Int32(MemoryLayout.size(ofValue: flags))', 'MemoryLayout<UInt32>.size')
    source = source.replace('(flags & Int(CS_DEBUGGED))', '(flags & UInt32(CS_DEBUGGED))')
    path.write_text(source, encoding='utf-8', newline='\n')
    path = DEST / (swift + 'UI/Main/ContentView.swift')
    source = path.read_text(encoding='utf-8-sig')
    start = source.index('            if ryujinxController.lastGameLaunched == nil {')
    end = source.index('            ryujinxController.loadGames()', start)
    source = source[:start] + '            _ = jitEnabled()\n\n' + source[end:]
    path.write_text(source, encoding='utf-8', newline='\n')
    path = DEST / (swift + 'UI/Main/NoJITView.swift')
    source = path.read_text(encoding='utf-8-sig')
    # Retain the stock presentation for people who turned off Console Home.
    classic = source[source.index('        VStack(spacing: 20) {'):source.index('        .onAppear {\n            pulseAnimation = true')]
    classic = (classic[:classic.index('            Button("Go Back") {')] +
               '''            if provider != .disabled {
                Button("Retry JIT activation") { handle(.confirm) }
            }
            Button("Go Back") { handle(.cancel) }
''' + classic[classic.index('            .foregroundStyle(Color.accentColor)', classic.index('            Button("Go Back") {')):])
    source = source[:source.index('struct NoJITView: View {')] + '''struct ClassicJITView: View {
    let game: GameInfo
    let provider: JITProvider
    let handle: (MenuNavigation) -> Void

    var body: some View {
''' + classic + '    }\n}\n'
    path.write_text(source, encoding='utf-8', newline='\n')

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--offline', action='store_true')
    prepare(parser.parse_args().offline)

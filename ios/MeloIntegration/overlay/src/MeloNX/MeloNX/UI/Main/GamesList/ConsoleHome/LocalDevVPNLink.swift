//
//  LocalDevVPNLink.swift
//  MeloNX
//
//  Ryu integration: the home dock's VPN button. LocalDevVPN registers no URL
//  scheme, so another app cannot open it directly; it does ship a "Start
//  LocalDevVPN" Shortcuts action. The button runs a shortcut the owner names
//  "LocalDevVPN" (with that Start action) and returns here through the melonx:// scheme (an unknown host
//  there does nothing). Whether the tunnel is up is read from the network
//  interfaces: LocalDevVPN gives its utun the fixed address 10.7.0.0.
//

import Foundation
import Darwin
import UIKit

enum LocalDevVPNLink {
    /// The shortcut name the button runs.
    nonisolated static let shortcutName = "LocalDevVPN"
    /// Set once the owner has been through the setup panel and run the shortcut from it.
    nonisolated static let setUpDefaultsKey = "consoleVPNShortcutSetUp"

    nonisolated private static let tunnelAddress = "10.7.0.0"

    /// True while a running tunnel interface carries LocalDevVPN's device address.
    /// Plain getifaddrs, safe from any thread (the home also reads it as a property default).
    nonisolated static func isConnected() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        let running = UInt32(IFF_UP | IFF_RUNNING)
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & running == running,
                  String(cString: entry.ifa_name).hasPrefix("utun") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            if String(cString: host) == tunnelAddress { return true }
        }
        return false
    }

    /// Runs the shortcut; `completion(false)` when the Shortcuts app could not be opened.
    static func runShortcut(completion: @escaping (Bool) -> Void) {
        let back = encode("melonx://vpn")
        let link = "shortcuts://x-callback-url/run-shortcut?name=\(encode(shortcutName))"
            + "&x-success=\(back)&x-cancel=\(back)&x-error=\(back)"
        guard let url = URL(string: link) else { return completion(false) }
        UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }

    /// Opens the Shortcuts app on a new shortcut, for the one-time setup; `completion(false)` if it is missing.
    static func openShortcutsApp(completion: @escaping (Bool) -> Void) {
        guard let url = URL(string: "shortcuts://create-shortcut") else { return completion(false) }
        UIApplication.shared.open(url, options: [:], completionHandler: completion)
    }

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? value
    }
}

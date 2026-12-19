//
//  LocalNetworkAccess.swift
//  MeloNX
//
//  Ryu integration: LAN play needs iOS's Local Network permission. iOS asks only when the app
//  first sends traffic into the local network, which would otherwise happen in the middle of a
//  game's first LAN scan (and that scan is lost). Sending one harmless datagram earlier, when
//  LAN play is switched on or a game starts with it on, brings the prompt forward.
//

import Foundation
import Darwin

enum LocalNetworkAccess {
    /// Sends a single UDP byte to the discard port (9) of the subnet's first address, so iOS shows
    /// the Local Network alert if it has not been answered yet. Does nothing once access is decided.
    static func request(address: String? = nil, subnetMask: String? = nil) {
        var address = address, subnetMask = subnetMask
        if address == nil || subnetMask == nil, let lan = availableIPv4NetworkInterfaces().first {
            address = lan.address
            subnetMask = lan.subnetMask
        }
        guard let address, let subnetMask else { return }

        var hostAddress = in_addr(), maskAddress = in_addr()
        guard inet_pton(AF_INET, address, &hostAddress) == 1,
              inet_pton(AF_INET, subnetMask, &maskAddress) == 1 else { return }
        let host = UInt32(bigEndian: hostAddress.s_addr)
        let mask = UInt32(bigEndian: maskAddress.s_addr)
        // A /31 or /32 has no other local hosts to address.
        guard mask < 0xFFFF_FFFE else { return }
        var target = (host & mask) &+ 1
        if target == host { target &+= 1 }

        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = in_port_t(9).bigEndian
        destination.sin_addr = in_addr(s_addr: target.bigEndian)
        var byte: UInt8 = 0
        _ = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(descriptor, &byte, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

extension Options {
    /// A new per-game settings file starts from the defaults, but keeps the global LAN play
    /// choices: a game whose settings were changed for another reason must not silently lose
    /// ldn_mitm or Guest Internet Access. The network interface stays "0" (use the global one).
    static func perGameDefaults(from global: Options) -> Options {
        var options = Options(inputPath: "")
        options.ldnMitm = global.ldnMitm
        options.enableInternetAccess = global.enableInternetAccess
        return options
    }
}

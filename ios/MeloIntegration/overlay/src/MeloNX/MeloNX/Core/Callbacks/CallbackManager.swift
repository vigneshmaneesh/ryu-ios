//
//  CallbackManager.swift
//  MeloNX
//
//  Created by Stossy11 on 4/4/2026.
//  iOS integration: release a replaced callback box after a grace period.
//

import Foundation

@dynamicMemberLookup
class CallbackManager {
    private static let lock = NSLock()
    private static var registrations: [String: UnsafeMutableRawPointer] = [:]

    // The engine may already be inside the previous callback on another
    // thread when a name is registered again. Callbacks are short and
    // synchronous, so keep the old box alive for a while before releasing it.
    private static let replacedCallbackGracePeriod: TimeInterval = 10

    static subscript(dynamicMember name: String) -> (@escaping (CallbackData) -> Void) -> Void {
        return { handler in
            register(name: name, handler: handler)
        }
    }

    static func register(name: String, handler: @escaping (CallbackData) -> Void) {
        let box = CallbackBox(handler)
        let userData = Unmanaged.passRetained(box).toOpaque()

        let fn: DataCallbackFn = { rawPtr, userData in
            guard let userData else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
            let data = rawPtr.map { $0.load(as: CallbackData.self) } ?? CallbackData(ptr: nil, len: 0)
            box.body(data)
        }

        lock.lock()
        let previous = registrations.updateValue(userData, forKey: name)
        name.withCString { RegisterCallback($0, fn, userData) }
        lock.unlock()

        if let previous {
            releaseLater(previous)
        }
    }

    static func unregister(name: String) {
        lock.lock()
        let userData = registrations.removeValue(forKey: name)
        name.withCString { UnregisterCallback($0) }
        lock.unlock()

        if let userData {
            releaseLater(userData)
        }
    }

    private static func releaseLater(_ userData: UnsafeMutableRawPointer) {
        let address = UInt(bitPattern: userData)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + replacedCallbackGracePeriod) {
            guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
            Unmanaged<CallbackBox>.fromOpaque(pointer).release()
        }
    }
}

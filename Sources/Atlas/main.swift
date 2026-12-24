import AppKit
import ChromiumBridge

// Install the selected bridge's application class before SwiftUI starts.
// The isolated target uses plain AppKit event dispatch.
_ = NCApplication.shared
NCChromiumRuntime.configureMesh(port: AtlasMesh.current.port(.browser))
AtlasMesh.current.onExit {
    // Existing fixed proxy connections fail closed. New XPC processes must
    // also avoid reusing a port after the helper has released its listener.
    DispatchQueue.main.async { NCChromiumRuntime.configureMesh(port: 1) }
}
AtlasApp.main()

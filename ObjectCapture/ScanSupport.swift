import Foundation
import SwiftUI
#if !targetEnvironment(simulator)
import RealityKit
#endif

enum ScanSupport {
    @MainActor
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(iOS 17.0, *) {
            return ObjectCaptureSession.isSupported && PhotogrammetrySession.isSupported
        }
        return false
        #endif
    }
}

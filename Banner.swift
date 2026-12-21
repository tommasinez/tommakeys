// The volume/brightness popup of macOS 27, drawn by the system's private SystemBannerUI
// framework inside this process. Everything is checked first: if this macOS does not have it
// in the expected form, banner_show() returns false and tommakeys uses the classic indicator.
import AppKit
import SwiftUI
import SystemBannerUI

private let kindBrightness: Int32 = 1  // the other kinds are volume (3) and muted (4)

@MainActor private final class Banner: SystemBannerPresentationHost {
    static let shared = Banner()
    static let size = NSSize(width: 367, height: 151)
    static let visibleFor = 1.5, exitTime = 0.7

    var onSlide: (@convention(c) (Int32, Double) -> Void)?
    private let presenter = SystemBannerPresenter()
    private(set) var window: NSWindow?
    private var kind: Int32 = 0
    private var showing = false, held = false
    private var changes = 0

    private init() { presenter.presentationHost = self }

    // Weakly linked, so a missing symbol is only a problem if it is used.
    static let available: Bool = {
        let everything = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        if let missing = requiredSymbols.first(where: { dlsym(everything, $0) == nil }) {
            NSLog("the new macOS indicator is not available (%@), using the classic one", missing)
            return false
        }
        return NSClassFromString("SystemBannerUI.SystemBannerWindow") is NSWindow.Type
    }()

    func show(_ kind: Int32, _ level: Double, on display: CGDirectDisplayID) -> Bool {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: { $0.deviceDescription[key] as? CGDirectDisplayID == display }),
              let content = erase(makeContent(kind, level, display)) as? any SystemBannerContent,
              let window = window ?? makeWindow() else { return false }
        self.window = window
        if held && kind == self.kind { return true }  // the pointer is moving the bar: leave it alone
        guard present(content) else { return false }
        if !showing {
            let view = NSHostingView(rootView: presenter.makeBannerView(for: 0))
            view.sizingOptions = []
            view.frame = NSRect(origin: .zero, size: Self.size)
            window.contentView = view
            showing = true
        }
        self.kind = kind
        window.setFrame(NSRect(x: screen.frame.maxX - Self.size.width, y: screen.visibleFrame.maxY - Self.size.height,
                               width: Self.size.width, height: Self.size.height), display: false)
        window.orderFrontRegardless()
        hideLater()
        return true
    }

    private func makeContent(_ kind: Int32, _ level: Double, _ display: CGDirectDisplayID) -> Any {
        let slid: (Double, Double) -> Void = { _, new in
            DispatchQueue.main.async { Banner.shared.slid(kind, new) }
        }
        if kind == kindBrightness {
            return DisplayBrightnessSystemBannerContent.displayBrightness(
                displayName: nil, value: level, range: 0 ... 1, isEnabled: true, duration: nil,
                targetDisplayID: display, onValueChanged: slid)
        }
        return VolumeSystemBannerContent.volume(  // level 0 draws the crossed-out speaker
            value: level, range: 0 ... 1, deviceImage: nil, displayName: nil, displaysDetailedInformation: false,
            duration: nil, isEnabled: true, onValueChanged: slid, onEditingChanged: nil)
    }

    // Casting at run time gives a complete witness table; the one the linker sees is filled lazily.
    @inline(never) private func erase(_ value: Any) -> Any { value }
    private func present<C: SystemBannerContent>(_ content: C) -> Bool { presenter.present(content) }

    private func makeWindow() -> NSWindow? {
        let w = (NSClassFromString("SystemBannerUI.SystemBannerWindow") as? NSObject.Type)?.init() as? NSWindow
        w?.isReleasedWhenClosed = false
        return w
    }

    private func slid(_ kind: Int32, _ level: Double) {
        onSlide?(kind, min(max(level, 0), 1))
        hideLater()
    }

    private func hideLater() {
        changes += 1
        let mine = changes
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleFor) {
            guard mine == self.changes, !self.held else { return }
            self.showing = false
            _ = self.presenter.dismiss(animated: true) {}
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.exitTime) {
                if mine == self.changes { self.window?.orderOut(nil) }
            }
        }
    }

    // The pointer is over the popup or dragging its bar: keep it up until it leaves.
    nonisolated func presenter(_ presenter: SystemBannerPresenter, stayVisibleFor reasons: [SystemBannerKeepAliveReason]) {
        let hold = !reasons.isEmpty
        DispatchQueue.main.async {
            let b = Banner.shared
            if b.held && !hold { b.held = false; b.hideLater() }
            b.held = hold
        }
    }

    nonisolated func presenterDidDismissSystemBanner(_ presenter: SystemBannerPresenter, transitioning: Bool) {}
}

// ---- C interface; both must be called on the main thread ----

@_cdecl("banner_on_slide") func bannerOnSlide(_ callback: @escaping @convention(c) (Int32, Double) -> Void) {
    MainActor.assumeIsolated { if Banner.available { Banner.shared.onSlide = callback } }
}

@_cdecl("banner_show") func bannerShow(_ kind: Int32, _ level: Double, _ display: UInt32) -> Bool {
    MainActor.assumeIsolated { Banner.available && Banner.shared.show(kind, level, on: display) }
}

// Every SystemBannerUI symbol this file links to (nm -um tommakeys | grep SystemBannerUI).
private let requiredSymbols: [String] = [
    "$s14SystemBannerUI017DisplayBrightnessaB7ContentVMa",
    "$s14SystemBannerUI06VolumeaB7ContentVMa",
    "$s14SystemBannerUI0aB16PresentationHostMp",
    "$s14SystemBannerUI0aB16PresentationHostP019presenterDidDismissaB0_13transitioningyAA0aB9PresenterC_SbtFTq",
    "$s14SystemBannerUI0aB16PresentationHostP9presenter_14stayVisibleForyAA0aB9PresenterC_SayAA0aB15KeepAliveReasonOGtFTq",
    "$s14SystemBannerUI0aB7ContentMp",
    "$s14SystemBannerUI0aB7ContentPA2A017DisplayBrightnessabD0VRszrlE07displayF00G4Name5value5range9isEnabled8duration06targetE2ID14onValueChangedAESSSg_SdSNySdGSbSdSgs6UInt32VSgySd_SdtcSgtFZ",
    "$s14SystemBannerUI0aB7ContentPA2A06VolumeabD0VRszrlE6volume5value5range11deviceImage11displayName27displaysDetailedInformation8duration9isEnabled14onValueChanged0s7EditingU0AESd_SNySdG05SwiftC00J0VSgSSSgSbSdSgSbySd_SdtcSgySbcSgtFZ",
    "$s14SystemBannerUI0aB9PresenterC04makeB4View3forQrSi_tFQOMQ",
    "$s14SystemBannerUI0aB9PresenterC04makeB4View3forQrSi_tFTj",
    "$s14SystemBannerUI0aB9PresenterC16presentationHostAA0ab12PresentationF0_pSgvsTj",
    "$s14SystemBannerUI0aB9PresenterC7dismiss8animated10completionS2b_yyctFTj",
    "$s14SystemBannerUI0aB9PresenterC7presentySbxAA0aB7ContentRzlFTj",
    "$s14SystemBannerUI0aB9PresenterCACycfc",
    "$s14SystemBannerUI0aB9PresenterCMa",
    "$s14SystemBannerUI0aB9PresenterCMn",
]

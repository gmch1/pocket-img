import Carbon.HIToolbox
import ServiceManagement
import XCTest
@testable import PocketIMGShot

final class ConfigurationTests: XCTestCase {
    @MainActor
    func testCaptureInputCanReadPhysicalButtonsWithoutInstallingATap() {
        XCTAssertEqual(CaptureInputGuard.pressedButtons >> 32, 0)
    }

    func testCaptureInputSuppressesCompleteClicksForEachMouseButton() {
        let gestures: [(CGEventType, CGEventType, CGEventType, Int64)] = [
            (.leftMouseDown, .leftMouseDragged, .leftMouseUp, 0),
            (.rightMouseDown, .rightMouseDragged, .rightMouseUp, 1),
            (.otherMouseDown, .otherMouseDragged, .otherMouseUp, 2),
            (.otherMouseDown, .otherMouseDragged, .otherMouseUp, 4),
        ]
        for (down, drag, up, button) in gestures {
            var state = CaptureMouseInputState(pressedButtons: 0)
            XCTAssertTrue(state.shouldSuppress(down, button: button))
            XCTAssertTrue(state.shouldSuppress(drag, button: button))
            XCTAssertTrue(state.shouldSuppress(up, button: button))
            XCTAssertEqual(state.swallowedButtons, 0)
        }
    }

    func testCaptureInputPreservesHoverMovementAndEscape() {
        var state = CaptureMouseInputState(pressedButtons: 0)
        XCTAssertFalse(state.shouldSuppress(.mouseMoved))
        XCTAssertFalse(state.shouldSuppress(.keyDown))
        XCTAssertFalse(state.shouldSuppress(.keyUp))
        XCTAssertTrue(state.shouldSuppress(.scrollWheel))
        state.finish()
        XCTAssertFalse(state.shouldSuppress(.scrollWheel))
        XCTAssertFalse(state.shouldSuppress(.leftMouseDown))
    }

    func testCaptureInputLetsAnExistingDragFinishWithoutAStuckButton() {
        var state = CaptureMouseInputState(pressedButtons: 1)
        XCTAssertFalse(state.shouldSuppress(.leftMouseDragged))
        XCTAssertFalse(state.shouldSuppress(.leftMouseUp))
        // A subsequent click during preparation is intercepted normally.
        XCTAssertTrue(state.shouldSuppress(.leftMouseDown))
        XCTAssertTrue(state.shouldSuppress(.leftMouseUp))
    }

    func testCaptureCancellationOnlyDrainsAlreadySuppressedGestures() {
        var state = CaptureMouseInputState(pressedButtons: 0)
        XCTAssertTrue(state.shouldSuppress(.leftMouseDown))
        state.finish()
        // New input is immediately usable while the original button is held.
        XCTAssertFalse(state.shouldSuppress(.rightMouseDown, button: 1))
        XCTAssertFalse(state.shouldSuppress(.rightMouseUp, button: 1))
        XCTAssertFalse(state.shouldSuppress(.scrollWheel))
        XCTAssertTrue(state.shouldSuppress(.leftMouseDragged))
        XCTAssertTrue(state.shouldSuppress(.leftMouseUp))
        XCTAssertEqual(state.swallowedButtons, 0)
        XCTAssertFalse(state.shouldSuppress(.leftMouseDown))
        XCTAssertFalse(state.shouldSuppress(.leftMouseUp))
    }

    func testCaptureInputDrainCanRecoverFromAMissedDeviceRelease() {
        var state = CaptureMouseInputState(pressedButtons: 0)
        XCTAssertTrue(state.shouldSuppress(.leftMouseDown))
        XCTAssertTrue(state.shouldSuppress(.rightMouseDown, button: 1))
        state.finish()
        state.discardReleasedButtons(pressedButtons: 2)
        XCTAssertEqual(state.swallowedButtons, 2)
        state.discardReleasedButtons(pressedButtons: 0)
        XCTAssertEqual(state.swallowedButtons, 0)
    }

    @MainActor
    func testMenuBarIconUsesAReusableTemplateAsset() throws {
        let image = try XCTUnwrap(NSImage(named: "MenuBarIcon"))

        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, CGSize(width: 18, height: 18))
    }

    func testPinnedImageAcceptsTheFirstClickFromAnotherApplication() {
        let view = PinnedImageView(frame: .zero)

        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
    }

    @MainActor
    func testPixelInspectorExitsOnlyAfterCopyingHoveredHexColor() throws {
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 200, width: 2, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let view = CaptureOverlayView(frame: CGRect(x: 0, y: 0, width: 2, height: 1))
        window.contentView = view
        let delegate = ColorCopyExitObserver()
        view.delegate = delegate
        let copy = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_C)
        ))
        // Copy is unavailable before a screenshot and hover position exist.
        XCTAssertFalse(view.performKeyEquivalent(with: copy))
        XCTAssertEqual(delegate.exitCount, 0)
        XCTAssertTrue(view.isSelecting)

        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 4,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 2, y: 0, width: 2, height: 2))
        view.screenshot = try XCTUnwrap(context.makeImage())

        // Retina coordinates must select the same pixel as the magnifier.
        view.initializeHoverPoint(atScreenPoint: CGPoint(x: 100.25, y: 200.75))
        // A failed copy reported by the coordinator must keep the session open.
        view.onCopySampledColor = { false }
        XCTAssertFalse(view.performKeyEquivalent(with: copy))
        XCTAssertEqual(delegate.exitCount, 0)
        XCTAssertTrue(view.isSelecting)
        view.onCopySampledColor = nil

        XCTAssertTrue(view.performKeyEquivalent(with: copy))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "#FF0000")
        XCTAssertEqual(delegate.colorAtExit, "#FF0000")
        XCTAssertEqual(delegate.exitCount, 1)
        XCTAssertFalse(view.isSelecting)
    }

    @MainActor
    func testColorCopyConvertsDisplayP3ToSRGB() throws {
        let window = CaptureWindow(
            contentRect: CGRect(x: 100, y: 100, width: 20, height: 20),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = CaptureOverlayView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        window.contentView = view
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let source = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: p3, bitmapInfo: bitmap
        ))
        let pixel = CGRect(x: 0, y: 0, width: 1, height: 1)
        source.setFillColor(try XCTUnwrap(CGColor(
            colorSpace: p3, components: [0.8, 0.4, 0.2, 1]
        )))
        source.fill(pixel)
        let image = try XCTUnwrap(source.makeImage())
        let reference = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: bitmap
        ))
        reference.draw(image, in: pixel)
        let rgb = try XCTUnwrap(reference.data).assumingMemoryBound(to: UInt8.self)
        let expected = String(format: "#%02X%02X%02X", Int(rgb[0]), Int(rgb[1]), Int(rgb[2]))
        XCTAssertNotEqual(expected, "#CC6633")

        view.screenshot = image
        view.initializeHoverPoint(atScreenPoint: CGPoint(x: 110, y: 110))
        XCTAssertTrue(view.copySampledColor(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), expected)
    }

    @MainActor
    func testColorCopyUsesPointerWindowInsteadOfKeyWindow() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let windows = [0, 1].map { index in
            let window = CaptureWindow(
                contentRect: CGRect(x: 100 + index * 100, y: 100, width: 80, height: 80),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = CaptureOverlayView(frame: CGRect(x: 0, y: 0, width: 80, height: 80))
            window.orderFrontRegardless()
            return window
        }
        defer { windows.forEach { $0.close() } }
        for (index, window) in windows.enumerated() {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 160, height: 160, bitsPerComponent: 8, bytesPerRow: 640,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(srgbRed: index == 0 ? 1 : 0,
                                         green: 0, blue: index == 1 ? 1 : 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 160))
            (window.contentView as? CaptureOverlayView)?.screenshot = try XCTUnwrap(context.makeImage())
        }
        windows[0].makeKey()
        // Start with a stale sample on the original screen.
        (windows[0].contentView as? CaptureOverlayView)?.initializeHoverPoint(
            atScreenPoint: CGPoint(x: 120, y: 120)
        )
        XCTAssertTrue(CaptureCoordinator.copySampledColor(
            at: CGPoint(x: 220, y: 120), in: windows, to: pasteboard
        ))
        XCTAssertEqual(pasteboard.string(forType: .string), "#0000FF")
        // The key window must exit the session after the other screen's color
        // has reached the clipboard through the coordinator callback.
        let receiver = try XCTUnwrap(windows[0].contentView as? CaptureOverlayView)
        let delegate = ColorCopyExitObserver()
        receiver.delegate = delegate
        receiver.onCopySampledColor = {
            CaptureCoordinator.copySampledColor(
                at: CGPoint(x: 220, y: 120), in: windows, to: .general
            )
        }
        let copy = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: windows[0].windowNumber, context: nil,
            characters: "c", charactersIgnoringModifiers: "c", isARepeat: false,
            keyCode: UInt16(kVK_ANSI_C)
        ))
        XCTAssertTrue(receiver.performKeyEquivalent(with: copy))
        XCTAssertEqual(delegate.colorAtExit, "#0000FF")
        XCTAssertEqual(delegate.exitCount, 1)
        XCTAssertFalse(receiver.isSelecting)
        receiver.onCopySampledColor = nil

        XCTAssertFalse(CaptureCoordinator.copySampledColor(
            at: CGPoint(x: 400, y: 120), in: windows, to: pasteboard
        ))
        windows[1].orderOut(nil)
        XCTAssertFalse(CaptureCoordinator.copySampledColor(
            at: CGPoint(x: 220, y: 120), in: windows, to: pasteboard
        ))
        XCTAssertEqual(pasteboard.string(forType: .string), "#0000FF")
    }

    @MainActor
    func testCaptureOverlayInitializesPixelInspectorWithoutClaimingCursorFromInactiveWindow() {
        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 200, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let view = CaptureOverlayView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = view

        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        view.initializeHoverPoint(atScreenPoint: CGPoint(x: 340, y: 440))

        XCTAssertEqual(view.hoverPoint, CGPoint(x: 240, y: 360))
        XCTAssertFalse(view.synchronizeCursor(atScreenPoint: CGPoint(x: 340, y: 440)))
    }

    @MainActor
    func testPixelInspectorSurvivesRepeatedRedraws() throws {
        let frame = CGRect(x: 100, y: 200, width: 240, height: 180)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = CaptureOverlayView(frame: CGRect(origin: .zero, size: frame.size))
        window.contentView = view

        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 240, pixelsHigh: 180,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let graphicsContext = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        graphicsContext.cgContext.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1))
        graphicsContext.cgContext.fill(view.bounds)
        view.screenshot = try XCTUnwrap(graphicsContext.cgContext.makeImage())
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphicsContext
        view.draw(view.bounds)
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        let byteCount = bitmap.bytesPerRow * bitmap.pixelsHigh
        let withoutInspector = Data(bytes: pixels, count: byteCount)

        view.initializeHoverPoint(atScreenPoint: CGPoint(x: 140, y: 240))
        XCTAssertNotNil(view.hoverPoint)
        for _ in 0..<1000 {
            autoreleasepool { view.draw(view.bounds) }
        }
        XCTAssertNotEqual(Data(bytes: pixels, count: byteCount), withoutInspector)
    }

    func testAutomaticUpdateFeedUsesSignedHTTPSAppcast() throws {
        let info = Bundle.main.infoDictionary

        XCTAssertEqual(
            info?["SUFeedURL"] as? String,
            "https://github.com/gmch1/pocket-img/releases/download/macos-appcast/appcast.xml"
        )
        XCTAssertEqual(info?["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info?["SUVerifyUpdateBeforeExtraction"] as? Bool, true)
        XCTAssertEqual(info?["SURequireSignedFeed"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(info?["SUPublicEDKey"] as? String).count, 44)
    }

    func testNormalizesServerAddress() throws {
        XCTAssertEqual(
            try ServiceConfiguration.normalizeBaseURL(" https://img.example.com/ ").absoluteString,
            "https://img.example.com"
        )
        XCTAssertEqual(
            try ServiceConfiguration.normalizeBaseURL("http://192.168.1.10:8080").absoluteString,
            "http://192.168.1.10:8080"
        )
    }

    func testRejectsServerPathAndCredentials() {
        XCTAssertThrowsError(try ServiceConfiguration.normalizeBaseURL("https://img.example.com/gallery"))
        XCTAssertThrowsError(try ServiceConfiguration.normalizeBaseURL("https://user:pass@img.example.com"))
    }

    func testDefaultHotKeyIsF1() {
        XCTAssertEqual(HotKey.default.keyCode, UInt32(kVK_F1))
        XCTAssertEqual(HotKey.default.displayName, "F1")
        XCTAssertEqual(HotKey.default.modifiers, 0)
    }

    func testGlobalHotKeysOnlyHandleTheirOwnCarbonIdentifier() {
        let captureHotKey = GlobalHotKey(identifier: 1)
        let escapeHotKey = GlobalHotKey(identifier: 2)
        let captureIdentifier = EventHotKeyID(signature: GlobalHotKey.signature, id: 1)
        let escapeIdentifier = EventHotKeyID(signature: GlobalHotKey.signature, id: 2)
        let foreignIdentifier = EventHotKeyID(signature: 0, id: 1)

        XCTAssertTrue(captureHotKey.matches(captureIdentifier))
        XCTAssertFalse(captureHotKey.matches(escapeIdentifier))
        XCTAssertFalse(captureHotKey.matches(foreignIdentifier))
        XCTAssertTrue(escapeHotKey.matches(escapeIdentifier))
        XCTAssertFalse(escapeHotKey.matches(captureIdentifier))
    }

    @MainActor
    func testLoginItemFollowsSystemChangesWithoutRegisteringOnLaunch() {
        let service = TestLoginItemService()
        let login = LaunchAtLogin(service: service)
        XCTAssertEqual(login.status, .notRegistered)
        XCTAssertEqual(service.registerCount, 0)

        login.setEnabled(true)
        login.setEnabled(true)
        XCTAssertEqual(login.status, .enabled)
        XCTAssertEqual(service.registerCount, 1)

        service.status = .requiresApproval
        login.refresh()
        XCTAssertEqual(login.status, .requiresApproval)
        login.setEnabled(true)
        XCTAssertEqual(service.registerCount, 1)

        service.status = .enabled
        login.refresh()
        XCTAssertEqual(login.status, .enabled)
        login.setEnabled(false)
        XCTAssertEqual(login.status, .notRegistered)
        XCTAssertFalse(login.updateFailed)
    }

    @MainActor
    func testMissingLoginItemReflectsSystemStatusAndCanRecover() {
        let service = TestLoginItemService()
        service.status = .notFound
        service.failChanges = true
        let login = LaunchAtLogin(service: service)
        login.setEnabled(true)
        XCTAssertEqual(login.status, .notFound)
        XCTAssertTrue(login.updateFailed)

        service.status = .notRegistered
        login.refresh()
        XCTAssertFalse(login.updateFailed)
        service.failChanges = false
        login.setEnabled(true)
        XCTAssertEqual(login.status, .enabled)
    }

    @MainActor
    func testPendingLoginItemCanBeCancelled() {
        let service = TestLoginItemService()
        service.needsApproval = true
        let login = LaunchAtLogin(service: service)
        login.setEnabled(true)
        XCTAssertEqual(login.status, .requiresApproval)
        XCTAssertFalse(login.updateFailed)
        login.setEnabled(false)
        XCTAssertEqual(login.status, .notRegistered)
    }

    @MainActor
    func testFailedLoginChangesKeepActualSystemStatus() {
        let service = TestLoginItemService()
        let login = LaunchAtLogin(service: service)
        service.failChanges = true
        login.setEnabled(true)
        XCTAssertTrue(login.updateFailed)
        XCTAssertEqual(login.status, .notRegistered)

        service.status = .enabled
        login.setEnabled(false)
        XCTAssertTrue(login.updateFailed)
        XCTAssertEqual(login.status, .enabled)
        service.failChanges = false
        login.setEnabled(false)
        XCTAssertFalse(login.updateFailed)
        XCTAssertEqual(login.status, .notRegistered)
    }

    @MainActor
    func testUploadUsesOnlySavedConnectionAndCanBeDisabled() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotUploadState-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = AppSettings(settingsURL: settingsURL)

        try settings.save(serverAddress: "", token: "")
        XCTAssertFalse(settings.hasUploadConfiguration)
        XCTAssertThrowsError(try settings.save(serverAddress: "https://img.example.com", token: ""))
        XCTAssertThrowsError(try settings.save(serverAddress: "", token: "token"))
        XCTAssertFalse(settings.hasUploadConfiguration)

        try settings.save(serverAddress: "https://img.example.com/", token: " test-token ")
        XCTAssertTrue(settings.hasUploadConfiguration)
        let saved = try settings.serviceConfiguration()
        XCTAssertEqual(saved.token, "test-token")
        XCTAssertThrowsError(try settings.save(serverAddress: "not-a-url", token: "draft"))
        settings.persistLanguage(.english)
        settings.flushAnnotationStyle()
        XCTAssertEqual(try settings.serviceConfiguration(), saved)
        XCTAssertEqual(try AppSettings(settingsURL: settingsURL).serviceConfiguration(), saved)

        try settings.save(serverAddress: "", token: "")
        XCTAssertFalse(settings.hasUploadConfiguration)
        let restored = AppSettings(settingsURL: settingsURL)
        XCTAssertFalse(restored.hasUploadConfiguration)
        XCTAssertEqual(restored.language, .english)
    }

    @MainActor
    func testFailedSettingsWriteKeepsPreviouslySavedUploadTarget() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotSaveFailure-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = AppSettings(settingsURL: settingsURL)
        try settings.save(serverAddress: "https://img.example.com", token: "saved")
        let saved = try settings.serviceConfiguration()

        // A directory in place of the file makes the write fail regardless of file permissions.
        try FileManager.default.removeItem(at: settingsURL)
        try FileManager.default.createDirectory(at: settingsURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try settings.save(serverAddress: "https://draft.example.com", token: "draft"))
        XCTAssertEqual(try settings.serviceConfiguration(), saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["settings.json"])
    }

    @MainActor
    func testSettingsPersistAcrossAppInstancesWithoutKeychain() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotTests-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let settings = AppSettings(settingsURL: settingsURL)
        settings.hotKey = HotKey(keyCode: 3, modifiers: 256, keyLabel: "F")
        settings.persistLanguage(.english)
        settings.updateAnnotationStyle(AnnotationStylePreferences(
            rectangleLineWidth: 5.5,
            arrowLineWidth: 7,
            textFontSize: 28,
            color: .blue
        ))
        try settings.save(serverAddress: "https://img.example.com/", token: "test-token")

        let restored = AppSettings(settingsURL: settingsURL)
        XCTAssertEqual(restored.serverAddress, "https://img.example.com")
        XCTAssertEqual(restored.token, "test-token")
        XCTAssertEqual(restored.hotKey, settings.hotKey)
        XCTAssertEqual(restored.language, .english)
        XCTAssertEqual(restored.annotationStyle, settings.annotationStyle)
        let attributes = try FileManager.default.attributesOfItem(atPath: settingsURL.path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
    }

    @MainActor
    func testMigratesLegacyDefaultF2ToF1WithoutLosingConnectionSettings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotLegacyTests-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "serverAddress": "https://img.example.com",
          "token": "legacy-token",
          "hotKeyCode": \(UInt32(kVK_F2)),
          "hotKeyModifiers": 0,
          "hotKeyLabel": "F2"
        }
        """
        try XCTUnwrap(legacyJSON.data(using: .utf8)).write(to: settingsURL)

        let migrated = AppSettings(settingsURL: settingsURL)

        XCTAssertEqual(migrated.serverAddress, "https://img.example.com")
        XCTAssertEqual(migrated.token, "legacy-token")
        XCTAssertEqual(migrated.hotKey, .default)
        let storedObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
        XCTAssertEqual(storedObject["schemaVersion"] as? Int, 7)
        XCTAssertEqual(storedObject["hotKeyLabel"] as? String, "F1")
    }

    @MainActor
    func testMigratesOnlyUntouchedLegacyDefaultLineWidths() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotStyleMigrationTests-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        let customSettingsURL = directory.appendingPathComponent("custom-settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "serverAddress": "https://img.example.com",
          "token": "style-token",
          "hotKeyCode": 122,
          "hotKeyModifiers": 0,
          "hotKeyLabel": "F1",
          "annotationStyle": {
            "rectangleLineWidth": 3,
            "arrowLineWidth": 3,
            "textFontSize": 28,
            "color": "blue"
          }
        }
        """
        try XCTUnwrap(legacyJSON.data(using: .utf8)).write(to: settingsURL)

        let migrated = AppSettings(settingsURL: settingsURL)

        XCTAssertEqual(migrated.serverAddress, "https://img.example.com")
        XCTAssertEqual(migrated.token, "style-token")
        XCTAssertEqual(migrated.annotationStyle.rectangleLineWidth, 2)
        XCTAssertEqual(migrated.annotationStyle.arrowLineWidth, 2)
        XCTAssertEqual(migrated.annotationStyle.textFontSize, 28)
        XCTAssertEqual(migrated.annotationStyle.resolvedColor, .blue)

        let customizedJSON = legacyJSON
            .replacingOccurrences(of: "\"rectangleLineWidth\": 3", with: "\"rectangleLineWidth\": 4")
        try XCTUnwrap(customizedJSON.data(using: .utf8)).write(to: customSettingsURL)
        let customized = AppSettings(settingsURL: customSettingsURL)
        XCTAssertEqual(customized.annotationStyle.rectangleLineWidth, 4)
        XCTAssertEqual(customized.annotationStyle.arrowLineWidth, 4)
    }

    @MainActor
    func testExplicitF2InCurrentSchemaIsNotMigrated() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotCurrentTests-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let settings = AppSettings(settingsURL: settingsURL)
        settings.persistHotKey(HotKey(
            keyCode: UInt32(kVK_F2),
            modifiers: 0,
            keyLabel: "F2"
        ))

        let restored = AppSettings(settingsURL: settingsURL)
        XCTAssertEqual(restored.hotKey.displayName, "F2")
    }

    @MainActor
    func testRemovingLegacyRecordingShortcutPreservesScreenshotSettings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotShortcutMigrationTests-\(UUID().uuidString)", isDirectory: true)
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousSchemaJSON = """
        {
          "schemaVersion": 6,
          "serverAddress": "https://img.example.com",
          "token": "token",
          "hotKeyCode": \(UInt32(kVK_F2)),
          "hotKeyModifiers": 0,
          "hotKeyLabel": "F2",
          "gifHotKeyCode": 4,
          "gifHotKeyModifiers": 512,
          "gifHotKeyLabel": "H",
          "language": "en",
          "annotationStyle": {
            "rectangleLineWidth": 5,
            "arrowLineWidth": 5,
            "textFontSize": 28,
            "color": "blue"
          }
        }
        """
        try XCTUnwrap(previousSchemaJSON.data(using: .utf8)).write(to: settingsURL)

        let migrated = AppSettings(settingsURL: settingsURL)

        XCTAssertEqual(migrated.hotKey, HotKey(keyCode: UInt32(kVK_F2), modifiers: 0, keyLabel: "F2"))
        let storedObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
        XCTAssertEqual(storedObject["schemaVersion"] as? Int, 7)
        XCTAssertNil(storedObject["gifHotKeyCode"])
        XCTAssertNil(storedObject["gifHotKeyModifiers"])
        XCTAssertNil(storedObject["gifHotKeyLabel"])

        let restored = AppSettings(settingsURL: settingsURL)
        XCTAssertEqual(restored.hotKey, migrated.hotKey)
        XCTAssertEqual(restored.serverAddress, "https://img.example.com")
        XCTAssertEqual(restored.token, "token")
        XCTAssertEqual(restored.language, .english)
        XCTAssertEqual(restored.annotationStyle, AnnotationStylePreferences(
            rectangleLineWidth: 5,
            arrowLineWidth: 5,
            textFontSize: 28,
            color: .blue
        ))
    }

    @MainActor
    func testMigratesSeparateLineWidthsToOneSharedValue() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketIMGShotSharedLineWidthTests-\(UUID().uuidString)")
        let settingsURL = directory.appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "schemaVersion": 3,
          "serverAddress": "https://img.example.com",
          "token": "token",
          "hotKeyCode": 122,
          "hotKeyModifiers": 0,
          "hotKeyLabel": "F1",
          "annotationStyle": {
            "rectangleLineWidth": 2,
            "arrowLineWidth": 6,
            "textFontSize": 24,
            "color": "red"
          }
        }
        """
        try XCTUnwrap(legacyJSON.data(using: .utf8)).write(to: settingsURL)

        let migrated = AppSettings(settingsURL: settingsURL)

        XCTAssertEqual(migrated.annotationStyle.rectangleLineWidth, 6)
        XCTAssertEqual(migrated.annotationStyle.arrowLineWidth, 6)
        let storedObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
        XCTAssertEqual(storedObject["schemaVersion"] as? Int, 7)
    }

    @MainActor
    func testExplicitLanguageResourcesAndShortcutLabels() {
        XCTAssertEqual(L10n.text("settings.save", language: .simplifiedChinese), "保存")
        XCTAssertEqual(L10n.text("settings.save", language: .english), "Save")
        XCTAssertEqual(L10n.text("settings.launch_at_login", language: .english), "Launch at Login")
        XCTAssertEqual(L10n.text("settings.launch_at_login", language: .simplifiedChinese), "登录时自动启动")
        XCTAssertEqual(
            L10n.text("settings.server_address.help", language: .simplifiedChinese),
            "局域网地址支持 HTTP。"
        )
        XCTAssertEqual(
            L10n.text("settings.connection_credential", language: .simplifiedChinese),
            "连接凭证（Token）"
        )
        XCTAssertEqual(
            L10n.text("settings.connection_credential", language: .english),
            "Connection Credential (Token)"
        )
        XCTAssertEqual(
            L10n.text("settings.hotkey.help", language: .english),
            "Click and press a new shortcut. Some Macs also require Fn."
        )
        XCTAssertEqual(
            L10n.text("settings.screenshot_hotkey", language: .simplifiedChinese),
            "截图快捷键"
        )
        XCTAssertEqual(
            L10n.text("settings.screenshot_hotkey", language: .english),
            "Screenshot Shortcut"
        )
        let space = HotKey(keyCode: UInt32(kVK_Space), modifiers: 0, keyLabel: "Space")
        XCTAssertEqual(space.localizedDisplayName(language: .simplifiedChinese), "空格")
        XCTAssertEqual(space.localizedDisplayName(language: .english), "Space")
    }
}

@MainActor
private final class ColorCopyExitObserver: CaptureOverlayViewDelegate {
    private(set) var exitCount = 0
    private(set) var colorAtExit: String?

    func captureOverlayDidStartSelection(_ overlay: CaptureOverlayView) {}

    func captureOverlayDidCancel(_ overlay: CaptureOverlayView) {
        exitCount += 1
        colorAtExit = NSPasteboard.general.string(forType: .string)
    }

    func captureOverlay(_ overlay: CaptureOverlayView, didFinish payload: UploadPayload, action: CaptureAction) {
        XCTFail("Copying a color must not export a screenshot")
    }

    func captureOverlay(_ overlay: CaptureOverlayView, didFailWith error: Error) {
        XCTFail("Unexpected color copy error: \(error)")
    }
}

private final class TestLoginItemService: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var registerCount = 0
    var needsApproval = false
    var failChanges = false

    func register() throws {
        registerCount += 1
        if failChanges { throw CocoaError(.fileWriteNoPermission) }
        status = needsApproval ? .requiresApproval : .enabled
    }

    func unregister() throws {
        if failChanges { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
}

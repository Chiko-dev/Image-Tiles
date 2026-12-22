import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    NativeBridge.shared.attach(to: engineBridge.applicationRegistrar.messenger())
  }
}

/// The two things only the operating system can do: print a finished PDF
/// without touching it, and hand over an image sent from another app.
final class NativeBridge: NSObject, UIPrintInteractionControllerDelegate {
  static let shared = NativeBridge()

  private var channel: FlutterMethodChannel?
  private var openedImage: URL?
  private var paperSize = CGSize.zero

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "image_tiles/native", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "takeOpenedImage":
        result(self?.openedImage?.path)
        self?.openedImage = nil
      case "print":
        self?.printPdf(call.arguments as? [String: Any] ?? [:], result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  func receive(_ contexts: Set<UIOpenURLContext>) {
    guard let url = contexts.first(where: { $0.url.isFileURL })?.url else { return }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let files = FileManager.default
    do {
      let folder = try files.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appendingPathComponent("art", isDirectory: true)
      try files.createDirectory(at: folder, withIntermediateDirectories: true)
      let copy = folder.appendingPathComponent(UUID().uuidString)
      try files.copyItem(at: url, to: copy)
      // iOS leaves its own copy behind in the app's Inbox folder.
      if url.path.contains("/Documents/Inbox/") { try? files.removeItem(at: url) }
      openedImage = copy
      channel?.invokeMethod("imageOpened", arguments: nil)
    } catch {
      NSLog("Image Tiles could not copy the shared image: \(error)")
    }
  }

  private func printPdf(_ args: [String: Any], result: @escaping FlutterResult) {
    func number(_ key: String) -> CGFloat { CGFloat((args[key] as? NSNumber)?.doubleValue ?? 0) }
    guard let path = args["path"] as? String, UIPrintInteractionController.isPrintingAvailable else {
      result(
        FlutterError(
          code: "print_failed",
          message: "Printing is not available on this device. Use Share instead.", details: nil))
      return
    }
    let file = URL(fileURLWithPath: path)
    guard let page = CGPDFDocument(file as CFURL)?.page(at: 1) else {
      result(FlutterError(code: "print_failed", message: "This PDF could not be read.", details: nil))
      return
    }
    paperSize = page.getBoxRect(.mediaBox).size

    let info = UIPrintInfo.printInfo()
    info.jobName = args["name"] as? String ?? "Image Tiles"
    info.outputType = .general
    info.orientation = paperSize.width > paperSize.height ? .landscape : .portrait
    info.duplex = .none

    let controller = UIPrintInteractionController.shared
    controller.printInfo = info
    controller.delegate = self
    controller.printingItem = file

    let view = UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.windows.first(where: \.isKeyWindow) }.first
    if UIDevice.current.userInterfaceIdiom == .pad, let view {
      let anchor = CGRect(x: number("x"), y: number("y"), width: number("w"), height: number("h"))
      controller.present(from: anchor, in: view, animated: true)
    } else {
      controller.present(animated: true)
    }
    result(nil)
  }

  func printInteractionController(
    _ controller: UIPrintInteractionController, choosePaper papers: [UIPrintPaper]
  ) -> UIPrintPaper {
    UIPrintPaper.bestPaper(forPageSize: paperSize, withPapersFrom: papers)
  }
}

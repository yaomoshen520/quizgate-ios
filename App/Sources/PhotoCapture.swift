import AVFoundation
import UIKit

/// App 内相机：按下快门到交出 JPEG 的一整段，不经系统相册。
///
/// 为什么不用 `PHPickerViewController`/`UIImagePickerController`：那两条路是"从相册挑一张"
/// 或"交给系统相机 App 拍完回传"。前者让孩子能挑一张两年前的旧图来交作业——`captured_at_ms`
/// 那一格签名保护的是**提交摘要**，不是"这真是刚才拍的"；后者在 iPad 上会把我们的界面整个换掉，
/// 而这一屏正好是闸门刚放行、最需要留在自己界面里的那一刻。自己开 `AVCaptureSession` 还有一层好处：
/// 压缩参数由我们定，长边压到 1600 再算明文摘要，四端拿到的才是同一张图。
///
/// 只在主 App 用（不在 extension）：AVFoundation 采集在扩展里根本不给。
final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate {

    struct Shot {
        var jpeg: Data
        var width: Int
        var height: Int
        var capturedAtMs: Int64
    }

    enum CaptureError: Error, Equatable {
        case deniedOrRestricted
        case noCamera
        case sessionFailed(String)
        case encodeFailed
    }

    /// 长边。1600 是和家长后台"拍照识题"同一档：再大对判"做没做"没有信息量，
    /// 但上传体积和手机端加密耗时会跟着涨（1 MiB 一块，两张原图就吃掉一整块的额度）。
    static let longEdge: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.82

    private var session: AVCaptureSession?
    private var output: AVCapturePhotoOutput?
    private var pending: ((Result<Shot, Error>) -> Void)?

    /// 开摄像头。权限那一格由系统弹框决定，这里只接"给了"与"没给"两种结果——
    /// 没给时返回的是人话，因为界面要把这句话念给孩子，让他知道该去找家长而不是重试。
    @MainActor
    func start() async throws -> UIView {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                throw CaptureError.deniedOrRestricted
            }
        default:
            throw CaptureError.deniedOrRestricted
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else {
            throw CaptureError.noCamera
        }
        let session = AVCaptureSession()
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddInput(input) else { throw CaptureError.sessionFailed("接不上摄像头") }
        session.addInput(input)
        let output = AVCapturePhotoOutput()
        guard session.canAddOutput(output) else { throw CaptureError.sessionFailed("接不上拍照输出") }
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        session.commitConfiguration()

        self.session = session
        self.output = output
        let view = PreviewView(session: session)
        // 放到主线程之外：startRunning 在低端机上实测会卡住调用线程几十到几百毫秒。
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        return view
    }

    @MainActor
    func stop() {
        session?.stopRunning()
        session = nil
        output = nil
    }

    /// 拍一张。回调里给的是**已经压过**的 JPEG：原始 buffer 只在这几十毫秒里存在，
    /// 不落盘、不进 SwiftUI 的 @State——明文在孩子机上停留的每一格都是白送的攻击面。
    @MainActor
    func capture() async throws -> Shot {
        guard let output else { throw CaptureError.noCamera }
        let settings = AVCapturePhotoSettings()
        let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        if camera?.hasFlash == true { settings.flashMode = .auto }
        return try await withCheckedThrowingContinuation { resume in
            pending = { result in
                self.pending = nil
                resume.resume(with: result)
            }
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let raw = photo.fileDataRepresentation(),
              let image = UIImage(data: raw) else {
            pending?(.failure(CaptureError.encodeFailed)); return
        }
        let scaled = Self.downscale(image)
        guard let jpeg = scaled.jpegData(compressionQuality: Self.jpegQuality) else {
            pending?(.failure(CaptureError.encodeFailed)); return
        }
        // 拍摄时刻取本机此刻：EXIF 那个键在 AVCapturePhoto 的 metadata 里并不存在，
        // 硬读会一路回落到别的值。captured_at_ms 进的是签名摘要，说清"这台机以为的当时"即可，
        // 真要卡"是不是刚才拍的"得靠服务端比对 received_at——那一格已记在本轮待拍里。
        let taken = Date()
        pending?(.success(Shot(jpeg: jpeg, width: Int(scaled.size.width * scaled.scale),
                               height: Int(scaled.size.height * scaled.scale),
                               capturedAtMs: Int64(taken.timeIntervalSince1970 * 1000))))
    }

    /// 等比缩到长边 1600。用 `UIGraphicsImageRenderer` 而不是 CIContext：
    /// 前者在后台线程也能跑，且不会把整张图拉进 Core Image 的色彩管线（HEIC 进来时色差会跑偏）。
    static func downscale(_ image: UIImage, edge: CGFloat = longEdge) -> UIImage {
        let largest = max(image.size.width, image.size.height)
        guard largest > edge else { return image }
        let ratio = edge / largest
        let size = CGSize(width: (image.size.width * ratio).rounded(),
                          height: (image.size.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 取景层。`AVCaptureSession` 直接喂给 layer，不用 SwiftUI 的 CameraView 包装：
    /// iOS 16 上唯一稳的写法就是这个 `AVCaptureVideoPreviewLayer`。
    private final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        init(session: AVCaptureSession) {
            super.init(frame: .zero)
            guard let layer = layer as? AVCaptureVideoPreviewLayer else { return }
            layer.session = session
            layer.videoGravity = .resizeAspectFill
            // 16.0 上只有 videoOrientation（17 才换名字，换过去等于让最低支持版本抬一档，
            // 而这条腿此前整轮就是为了"钉在 16.0"才拆的）。
            if let connection = layer.connection,
               connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("不用 storyboard 构造") }
    }
}

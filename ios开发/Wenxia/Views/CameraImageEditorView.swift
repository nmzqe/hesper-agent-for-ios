import SwiftUI
import AVFoundation
import UIKit

struct CameraImageEditorFlow: View {
    let onUse: (UIImage) -> Void
    let onCancel: () -> Void

    @State private var stage: CameraImageEditorStage = .camera
    @State private var cameraSessionID = UUID()

    var body: some View {
        Group {
            switch stage {
            case .camera:
                if AVCaptureDevice.default(for: .video) != nil {
                    CameraCaptureView(
                        onCapture: { image in
                            stage = .editing(image.normalizedForCameraEditing())
                        },
                        onCancel: onCancel
                    )
                    .id(cameraSessionID)
                } else {
                    cameraUnavailableView
                }
            case let .editing(image):
                CapturedImageEditorView(
                    image: image,
                    onUse: onUse,
                    onRetake: {
                        cameraSessionID = UUID()
                        stage = .camera
                    },
                    onCancel: onCancel
                )
            }
        }
        .background(Color.black.ignoresSafeArea())
    }

    private var cameraUnavailableView: some View {
        NavigationStack {
            ContentUnavailableView("相机不可用", systemImage: "camera.fill", description: Text("当前设备无法打开相机。"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭", action: onCancel)
                    }
                }
        }
    }
}

private enum CameraImageEditorStage {
    case camera
    case editing(UIImage)
}

private struct CameraCaptureView: View {
    let onCapture: (UIImage) -> Void
    let onCancel: () -> Void

    @StateObject private var camera = CameraCaptureController()

    var body: some View {
        ZStack {
            CameraPreviewView(session: camera.session)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button("取消", action: onCancel)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 72, minHeight: 44)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.36), in: Capsule())
                        .contentShape(Capsule())

                    Spacer()

                    Text("拍照")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)

                    Spacer()

                    Color.clear
                        .frame(width: 74, height: 40)
                }
                .padding(.horizontal, 16)
                .padding(.top, 18)

                Spacer()

                VStack(spacing: 14) {
                    if let errorMessage = camera.errorMessage {
                        Text(errorMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Button {
                        camera.capture()
                    } label: {
                        ZStack {
                            Circle()
                                .stroke(.white, lineWidth: 4)
                                .frame(width: 76, height: 76)

                            Circle()
                                .fill(.white)
                                .frame(width: 62, height: 62)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!camera.canCapture)
                    .accessibilityLabel("拍照")
                }
                .padding(.bottom, 30)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            camera.onCapture = onCapture
            camera.start()
        }
        .onDisappear {
            camera.stop()
        }
    }
}

private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.videoPreviewLayer.session = session
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}

@MainActor
private final class CameraCaptureController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    var onCapture: ((UIImage) -> Void)?

    @Published private(set) var canCapture = false
    @Published var errorMessage: String?

    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "local.wenxia.camera.session")
    private var isConfigured = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        self?.configureAndStart()
                    } else {
                        self?.errorMessage = "未获得相机权限。"
                        self?.canCapture = false
                    }
                }
            }
        case .denied, .restricted:
            errorMessage = "未获得相机权限，请在系统设置中允许 \(AboutPage.appName) 访问相机。"
            canCapture = false
        @unknown default:
            errorMessage = "无法确认相机权限。"
            canCapture = false
        }
    }

    func stop() {
        canCapture = false
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    func capture() {
        guard canCapture else {
            return
        }

        canCapture = false
        sessionQueue.async { [photoOutput] in
            let settings = AVCapturePhotoSettings()
            photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func configureAndStart() {
        sessionQueue.async { [weak self] in
            guard let self else { return }

            if !self.isConfigured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo

                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                        ?? AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    Task { @MainActor in
                        self.errorMessage = "无法打开相机。"
                        self.canCapture = false
                    }
                    return
                }

                self.session.addInput(input)

                guard self.session.canAddOutput(self.photoOutput) else {
                    self.session.commitConfiguration()
                    Task { @MainActor in
                        self.errorMessage = "无法启动拍照输出。"
                        self.canCapture = false
                    }
                    return
                }

                self.session.addOutput(self.photoOutput)
                self.session.commitConfiguration()
                self.isConfigured = true
            }

            if !self.session.isRunning {
                self.session.startRunning()
            }

            Task { @MainActor in
                self.errorMessage = nil
                self.canCapture = true
            }
        }
    }

    nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            Task { @MainActor in
                self.errorMessage = error.localizedDescription
                self.canCapture = true
            }
            return
        }

        guard let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            Task { @MainActor in
                self.errorMessage = "无法读取拍摄的照片。"
                self.canCapture = true
            }
            return
        }

        Task { @MainActor in
            self.onCapture?(image)
            self.canCapture = true
        }
    }
}

private struct CapturedImageEditorView: View {
    let image: UIImage
    let onUse: (UIImage) -> Void
    let onRetake: () -> Void
    let onCancel: () -> Void

    @State private var mode: CapturedImageEditMode = .crop
    @State private var cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var cropGestureStart: CGRect?
    @State private var strokes: [PhotoMarkupStroke] = []
    @State private var currentStroke: PhotoMarkupStroke?
    @State private var renderErrorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            topBar

            GeometryReader { proxy in
                let bounds = CGRect(origin: .zero, size: proxy.size)
                let imageFrame = aspectFitRect(imageSize: image.size, in: bounds.insetBy(dx: 12, dy: 14))

                ZStack {
                    Color.black

                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: imageFrame.width, height: imageFrame.height)
                        .position(x: imageFrame.midX, y: imageFrame.midY)

                    markupLayer(in: imageFrame)

                    if mode == .draw {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(drawGesture(in: imageFrame))
                    }

                    if mode == .crop {
                        cropLayer(in: imageFrame)
                    }
                }
            }

            toolBar
        }
        .background(Color.black.ignoresSafeArea())
        .alert("图片处理失败", isPresented: Binding(
            get: { renderErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    renderErrorMessage = nil
                }
            }
        )) {
            Button("好", role: .cancel) {
                renderErrorMessage = nil
            }
        } message: {
            Text(renderErrorMessage ?? "")
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("不选择", action: onCancel)
                .buttonStyle(.bordered)

            Spacer()

            Text("编辑照片")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)

            Spacer()

            Button("选择") {
                guard let editedImage = CameraPhotoEditRenderer.render(
                    image: image,
                    cropRect: cropRect,
                    strokes: strokes
                ) else {
                    renderErrorMessage = "无法生成编辑后的图片。"
                    return
                }
                onUse(editedImage)
            }
            .buttonStyle(.borderedProminent)
        }
        .tint(.blue)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(.black.opacity(0.92))
    }

    private var toolBar: some View {
        VStack(spacing: 12) {
            Picker("编辑模式", selection: $mode) {
                ForEach(CapturedImageEditMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                Button {
                    onRetake()
                } label: {
                    Label("重拍", systemImage: "camera.rotate")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                if mode == .crop {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                        }
                    } label: {
                        Label("重置裁剪", systemImage: "crop.rotate")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        if currentStroke != nil {
                            currentStroke = nil
                        } else if !strokes.isEmpty {
                            strokes.removeLast()
                        }
                    } label: {
                        Label("撤销", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(strokes.isEmpty && currentStroke == nil)
                }
            }
        }
        .tint(.blue)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .background(.black.opacity(0.92))
    }

    private func markupLayer(in imageFrame: CGRect) -> some View {
        ZStack {
            ForEach(strokes) { stroke in
                strokePath(stroke, in: imageFrame)
                    .stroke(.red, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }

            if let currentStroke {
                strokePath(currentStroke, in: imageFrame)
                    .stroke(.red, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func cropLayer(in imageFrame: CGRect) -> some View {
        let cropFrame = cropFrame(in: imageFrame)

        return ZStack {
            cropMask(cropFrame: cropFrame, imageFrame: imageFrame)

            Rectangle()
                .stroke(.white, lineWidth: 2)
                .frame(width: cropFrame.width, height: cropFrame.height)
                .position(x: cropFrame.midX, y: cropFrame.midY)

            cropGrid(in: cropFrame)

            Color.clear
                .contentShape(Rectangle())
                .frame(width: cropFrame.width, height: cropFrame.height)
                .position(x: cropFrame.midX, y: cropFrame.midY)
                .gesture(moveCropGesture(in: imageFrame))

            ForEach(CropHandle.allCases) { handle in
                cropHandle(handle, cropFrame: cropFrame, imageFrame: imageFrame)
            }
        }
    }

    private func cropMask(cropFrame: CGRect, imageFrame: CGRect) -> some View {
        Path { path in
            path.addRect(imageFrame)
            path.addRect(cropFrame)
        }
        .fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
    }

    private func cropGrid(in cropFrame: CGRect) -> some View {
        Path { path in
            let thirdWidth = cropFrame.width / 3
            let thirdHeight = cropFrame.height / 3

            for index in 1...2 {
                let x = cropFrame.minX + CGFloat(index) * thirdWidth
                path.move(to: CGPoint(x: x, y: cropFrame.minY))
                path.addLine(to: CGPoint(x: x, y: cropFrame.maxY))

                let y = cropFrame.minY + CGFloat(index) * thirdHeight
                path.move(to: CGPoint(x: cropFrame.minX, y: y))
                path.addLine(to: CGPoint(x: cropFrame.maxX, y: y))
            }
        }
        .stroke(.white.opacity(0.42), lineWidth: 1)
    }

    private func cropHandle(_ handle: CropHandle, cropFrame: CGRect, imageFrame: CGRect) -> some View {
        Circle()
            .fill(.white)
            .frame(width: 24, height: 24)
            .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
            .position(handle.position(in: cropFrame))
            .gesture(resizeCropGesture(handle: handle, in: imageFrame))
    }

    private func drawGesture(in imageFrame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let point = normalizedPoint(value.location, in: imageFrame)
                if currentStroke == nil {
                    currentStroke = PhotoMarkupStroke(points: [point])
                } else {
                    currentStroke?.append(point)
                }
            }
            .onEnded { _ in
                if let currentStroke, currentStroke.points.count > 1 {
                    strokes.append(currentStroke)
                }
                currentStroke = nil
            }
    }

    private func moveCropGesture(in imageFrame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if cropGestureStart == nil {
                    cropGestureStart = cropRect
                }
                guard var start = cropGestureStart else {
                    return
                }

                let deltaX = value.translation.width / max(imageFrame.width, 1)
                let deltaY = value.translation.height / max(imageFrame.height, 1)
                start.origin.x = clamp(start.origin.x + deltaX, lower: 0, upper: 1 - start.width)
                start.origin.y = clamp(start.origin.y + deltaY, lower: 0, upper: 1 - start.height)
                cropRect = normalizedRect(start)
            }
            .onEnded { _ in
                cropGestureStart = nil
            }
    }

    private func resizeCropGesture(handle: CropHandle, in imageFrame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if cropGestureStart == nil {
                    cropGestureStart = cropRect
                }
                guard let start = cropGestureStart else {
                    return
                }

                let deltaX = value.translation.width / max(imageFrame.width, 1)
                let deltaY = value.translation.height / max(imageFrame.height, 1)
                cropRect = resizedCropRect(start, handle: handle, deltaX: deltaX, deltaY: deltaY)
            }
            .onEnded { _ in
                cropGestureStart = nil
            }
    }

    private func resizedCropRect(_ rect: CGRect, handle: CropHandle, deltaX: CGFloat, deltaY: CGFloat) -> CGRect {
        let minSize: CGFloat = 0.12
        var minX = rect.minX
        var minY = rect.minY
        var maxX = rect.maxX
        var maxY = rect.maxY

        switch handle {
        case .topLeft:
            minX = clamp(minX + deltaX, lower: 0, upper: maxX - minSize)
            minY = clamp(minY + deltaY, lower: 0, upper: maxY - minSize)
        case .topRight:
            maxX = clamp(maxX + deltaX, lower: minX + minSize, upper: 1)
            minY = clamp(minY + deltaY, lower: 0, upper: maxY - minSize)
        case .bottomLeft:
            minX = clamp(minX + deltaX, lower: 0, upper: maxX - minSize)
            maxY = clamp(maxY + deltaY, lower: minY + minSize, upper: 1)
        case .bottomRight:
            maxX = clamp(maxX + deltaX, lower: minX + minSize, upper: 1)
            maxY = clamp(maxY + deltaY, lower: minY + minSize, upper: 1)
        }

        return normalizedRect(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }

    private func strokePath(_ stroke: PhotoMarkupStroke, in imageFrame: CGRect) -> Path {
        Path { path in
            guard let firstPoint = stroke.points.first else {
                return
            }
            path.move(to: denormalizedPoint(firstPoint, in: imageFrame))
            for point in stroke.points.dropFirst() {
                path.addLine(to: denormalizedPoint(point, in: imageFrame))
            }
        }
    }

    private func cropFrame(in imageFrame: CGRect) -> CGRect {
        CGRect(
            x: imageFrame.minX + cropRect.minX * imageFrame.width,
            y: imageFrame.minY + cropRect.minY * imageFrame.height,
            width: cropRect.width * imageFrame.width,
            height: cropRect.height * imageFrame.height
        )
    }

    private func normalizedPoint(_ point: CGPoint, in imageFrame: CGRect) -> CGPoint {
        CGPoint(
            x: clamp((point.x - imageFrame.minX) / max(imageFrame.width, 1), lower: 0, upper: 1),
            y: clamp((point.y - imageFrame.minY) / max(imageFrame.height, 1), lower: 0, upper: 1)
        )
    }

    private func denormalizedPoint(_ point: CGPoint, in imageFrame: CGRect) -> CGPoint {
        CGPoint(
            x: imageFrame.minX + point.x * imageFrame.width,
            y: imageFrame.minY + point.y * imageFrame.height
        )
    }

    private func aspectFitRect(imageSize: CGSize, in rect: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, rect.width > 0, rect.height > 0 else {
            return rect
        }

        let scale = min(rect.width / imageSize.width, rect.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func normalizedRect(_ rect: CGRect) -> CGRect {
        let width = clamp(rect.width, lower: 0.12, upper: 1)
        let height = clamp(rect.height, lower: 0.12, upper: 1)
        let x = clamp(rect.minX, lower: 0, upper: 1 - width)
        let y = clamp(rect.minY, lower: 0, upper: 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

private enum CapturedImageEditMode: String, CaseIterable, Identifiable {
    case crop
    case draw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crop:
            return "裁剪"
        case .draw:
            return "涂抹"
        }
    }

    var systemImage: String {
        switch self {
        case .crop:
            return "crop"
        case .draw:
            return "pencil.tip"
        }
    }
}

private enum CropHandle: CaseIterable, Identifiable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var id: String {
        switch self {
        case .topLeft:
            return "topLeft"
        case .topRight:
            return "topRight"
        case .bottomLeft:
            return "bottomLeft"
        case .bottomRight:
            return "bottomRight"
        }
    }

    func position(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft:
            return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight:
            return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft:
            return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight:
            return CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }
}

private struct PhotoMarkupStroke: Identifiable {
    let id = UUID()
    private(set) var points: [CGPoint]

    mutating func append(_ point: CGPoint) {
        guard let lastPoint = points.last else {
            points.append(point)
            return
        }

        let dx = point.x - lastPoint.x
        let dy = point.y - lastPoint.y
        guard hypot(dx, dy) > 0.003 else {
            return
        }
        points.append(point)
    }
}

private enum CameraPhotoEditRenderer {
    static func render(image: UIImage, cropRect: CGRect, strokes: [PhotoMarkupStroke]) -> UIImage? {
        let normalizedImage = image.normalizedForCameraEditing()
        let fullSize = normalizedImage.size
        guard fullSize.width > 1, fullSize.height > 1 else {
            return nil
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true

        let composedImage = UIGraphicsImageRenderer(size: fullSize, format: format).image { rendererContext in
            normalizedImage.draw(in: CGRect(origin: .zero, size: fullSize))

            let context = rendererContext.cgContext
            context.setStrokeColor(UIColor.systemRed.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(max(fullSize.width, fullSize.height) * 0.007)

            for stroke in strokes where stroke.points.count > 1 {
                guard let firstPoint = stroke.points.first else {
                    continue
                }
                context.beginPath()
                context.move(to: imagePoint(firstPoint, in: fullSize))
                for point in stroke.points.dropFirst() {
                    context.addLine(to: imagePoint(point, in: fullSize))
                }
                context.strokePath()
            }
        }

        let crop = imageCropRect(cropRect, imageSize: fullSize)
        guard crop.width > 1, crop.height > 1 else {
            return composedImage
        }

        guard let cgImage = composedImage.cgImage?.cropping(to: crop) else {
            return composedImage
        }

        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    private static func imagePoint(_ point: CGPoint, in imageSize: CGSize) -> CGPoint {
        CGPoint(x: point.x * imageSize.width, y: point.y * imageSize.height)
    }

    private static func imageCropRect(_ cropRect: CGRect, imageSize: CGSize) -> CGRect {
        let normalized = normalizedRect(cropRect)
        let rect = CGRect(
            x: normalized.minX * imageSize.width,
            y: normalized.minY * imageSize.height,
            width: normalized.width * imageSize.width,
            height: normalized.height * imageSize.height
        ).integral

        return rect.intersection(CGRect(origin: .zero, size: imageSize))
    }

    private static func normalizedRect(_ rect: CGRect) -> CGRect {
        let width = min(max(rect.width, 0.01), 1)
        let height = min(max(rect.height, 0.01), 1)
        let x = min(max(rect.minX, 0), 1 - width)
        let y = min(max(rect.minY, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

extension UIImage {
    func normalizedForCameraEditing() -> UIImage {
        guard imageOrientation != .up else {
            return self
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

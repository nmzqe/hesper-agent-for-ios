import SwiftUI
import AVFoundation
import QuickLook
import UIKit
import UniformTypeIdentifiers

/// 点"+ → 拍照"：系统相机拍 → 我们的裁剪页 → 想画就用苹果自带的"标记"。
///
/// 第 231 条（2026-11-18 用户："相机顺手也修改了 改成这个原声调用 最好有手动变焦 原声有就不用管了
/// 拍完了可以编辑 比如裁剪 涂抹 标注"）：原来是自己写的相机，取景铺满屏幕、成片是整幅 4:3，
/// 拍出来比看到的多一圈。改用系统相机（`UIImagePickerController`），预览和成片一致，变焦、
/// 闪光灯、前后摄像头都是系统的。原来自己画的红笔"涂抹"去掉，涂抹、文字、形状、箭头用
/// 苹果的标记（QuickLook 编辑，和"文件"App 里给图片做标记是同一套）。
struct CameraImageEditorFlow: View {
    let onUse: (UIImage) -> Void
    let onCancel: () -> Void

    @State private var stage: CameraImageEditorStage = .camera
    @State private var cameraSessionID = UUID()

    var body: some View {
        Group {
            switch stage {
            case .camera:
                if !UIImagePickerController.isSourceTypeAvailable(.camera) {
                    cameraMessageView(title: "相机不可用", message: "当前设备无法打开相机。")
                } else if Self.cameraAccessDenied {
                    cameraMessageView(
                        title: "没有相机权限",
                        message: "请在系统设置中允许 \(AboutPage.appName) 访问相机。"
                    )
                } else {
                    SystemCameraPicker(
                        onCapture: { image in
                            stage = .editing(image.normalizedForCameraEditing())
                        },
                        onCancel: onCancel
                    )
                    .id(cameraSessionID)
                    .ignoresSafeArea()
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

    /// 第一次用时系统相机自己会问权限；已经拒绝过的，系统相机只给一块黑屏，这里先说清楚。
    private static var cameraAccessDenied: Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            return true
        default:
            return false
        }
    }

    private func cameraMessageView(title: String, message: String) -> some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "camera.fill", description: Text(message))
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

/// 系统相机，只拍照片。
private struct SystemCameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var parent: SystemCameraPicker

        init(parent: SystemCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            guard let image = info[.originalImage] as? UIImage else {
                parent.onCancel()
                return
            }
            parent.onCapture(image)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}

/// 拍完的编辑页：拖四角裁剪；"标记"打开苹果的标记（先按当前裁剪框裁好再画）；"还原"回到刚拍的样子。
private struct CapturedImageEditorView: View {
    let capturedImage: UIImage
    let onUse: (UIImage) -> Void
    let onRetake: () -> Void
    let onCancel: () -> Void

    @State private var image: UIImage
    @State private var cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var cropGestureStart: CGRect?
    @State private var renderErrorMessage: String?
    @State private var markupFileURL: URL?

    init(
        image: UIImage,
        onUse: @escaping (UIImage) -> Void,
        onRetake: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.capturedImage = image
        self.onUse = onUse
        self.onRetake = onRetake
        self.onCancel = onCancel
        _image = State(initialValue: image)
    }

    private static let fullCrop = CGRect(x: 0, y: 0, width: 1, height: 1)

    private var isEdited: Bool {
        image !== capturedImage || cropRect != Self.fullCrop
    }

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

                    cropLayer(in: imageFrame)
                }
            }

            toolBar
        }
        .background(Color.black.ignoresSafeArea())
        .background(
            PhotoMarkupPresenter(fileURL: $markupFileURL) { markedImage in
                if let markedImage {
                    image = markedImage.normalizedForCameraEditing()
                    cropRect = Self.fullCrop
                }
            }
        )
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
                guard let editedImage = CameraPhotoEditRenderer.render(image: image, cropRect: cropRect) else {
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
        HStack(spacing: 10) {
            Button {
                onRetake()
            } label: {
                Label("重拍", systemImage: "camera.rotate")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    image = capturedImage
                    cropRect = Self.fullCrop
                }
            } label: {
                Label("还原", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!isEdited)

            Button {
                startMarkup()
            } label: {
                Label("标记", systemImage: "pencil.tip.crop.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .tint(.blue)
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 18)
        .background(.black.opacity(0.92))
    }

    /// 先按当前裁剪框裁好，存成临时文件交给标记；标记完换成画过的图，裁剪框回到整张。
    private func startMarkup() {
        guard let cropped = CameraPhotoEditRenderer.render(image: image, cropRect: cropRect),
              let data = cropped.jpegData(compressionQuality: 0.95) else {
            renderErrorMessage = "无法生成编辑后的图片。"
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photo-markup-\(UUID().uuidString).jpg", isDirectory: false)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            renderErrorMessage = "无法打开标记。"
            return
        }
        image = cropped
        cropRect = Self.fullCrop
        markupFileURL = url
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

    private func cropFrame(in imageFrame: CGRect) -> CGRect {
        CGRect(
            x: imageFrame.minX + cropRect.minX * imageFrame.width,
            y: imageFrame.minY + cropRect.minY * imageFrame.height,
            width: cropRect.width * imageFrame.width,
            height: cropRect.height * imageFrame.height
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

/// 把一张图交给苹果的标记（QuickLook 编辑，右上角的笔）。标记完、关掉时把画过的图交回来；
/// 没画就交回 nil。临时文件用完删掉。
private struct PhotoMarkupPresenter: UIViewControllerRepresentable {
    @Binding var fileURL: URL?
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.parent = self
        guard let fileURL, !context.coordinator.isPresenting else {
            return
        }
        context.coordinator.isPresenting = true
        context.coordinator.begin(with: fileURL)
        DispatchQueue.main.async {
            let preview = QLPreviewController()
            preview.dataSource = context.coordinator
            preview.delegate = context.coordinator
            host.present(preview, animated: true)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    // QuickLook 的 delegate 协议没标主线程，系统都在主线程调；把这份遵循绑在主线程上（Swift 6 要求）。
    final class Coordinator: NSObject, QLPreviewControllerDataSource, @MainActor QLPreviewControllerDelegate {
        var parent: PhotoMarkupPresenter
        var isPresenting = false
        private var url: URL?
        private var originalData: Data?

        init(parent: PhotoMarkupPresenter) {
            self.parent = parent
        }

        func begin(with url: URL) {
            self.url = url
            originalData = try? Data(contentsOf: url)
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            url == nil ? 0 : 1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            (url ?? FileManager.default.temporaryDirectory) as NSURL
        }

        func previewController(
            _ controller: QLPreviewController,
            editingModeFor previewItem: QLPreviewItem
        ) -> QLPreviewItemEditingMode {
            .updateContents
        }

        /// 画没画过看文件变没变（不靠 didUpdateContentsOf 的先后）。
        func previewControllerDidDismiss(_ controller: QLPreviewController) {
            var marked: UIImage?
            if let url {
                if let data = try? Data(contentsOf: url), data != originalData {
                    marked = UIImage(data: data)
                }
                try? FileManager.default.removeItem(at: url)
            }
            url = nil
            originalData = nil
            isPresenting = false
            parent.fileURL = nil
            parent.onFinish(marked)
        }
    }
}

private enum CameraPhotoEditRenderer {
    static func render(image: UIImage, cropRect: CGRect) -> UIImage? {
        let normalizedImage = image.normalizedForCameraEditing()
        let fullSize = normalizedImage.size
        guard fullSize.width > 1, fullSize.height > 1 else {
            return nil
        }

        let crop = imageCropRect(cropRect, imageSize: fullSize)
        guard crop.width > 1, crop.height > 1,
              crop.size != fullSize,
              let cgImage = normalizedImage.cgImage?.cropping(to: crop) else {
            return normalizedImage
        }

        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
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

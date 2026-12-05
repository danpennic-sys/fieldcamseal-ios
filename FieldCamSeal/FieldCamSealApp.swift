import SwiftUI
import AVFoundation
import CoreLocation
import CryptoKit
import Photos

@main
struct FieldCamSealApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var location = LocationManager()
    @State private var project = ""
    @State private var notes = ""
    @State private var showingSeal = false
    @State private var lastPack: String = ""

    var body: some View {
        ZStack {
            CameraPreview(session: camera.session)
                .ignoresSafeArea()

            VStack {
                // Overlay header (Solocator-style)
                HStack {
                    Text("NW").font(.title2.bold())
                    Spacer()
                    Text("N").font(.title.bold())
                    Spacer()
                    Text("NE").font(.title2.bold())
                }
                .foregroundColor(.white)
                .padding()
                .background(Color.black.opacity(0.7))

                Spacer()

                // Metadata bar
                VStack(alignment: .leading, spacing: 4) {
                    Text(location.coordinateString)
                    Text("Bearing: \(location.headingString)°  Alt: \(location.altitudeString) m")
                    TextField("Project / Job", text: $project)
                        .textFieldStyle(.roundedBorder)
                    TextField("Notes", text: $notes)
                        .textFieldStyle(.roundedBorder)
                }
                .padding()
                .background(Color.green.opacity(0.85))
                .cornerRadius(12)
                .padding()

                Button(action: capture) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 72, height: 72)
                        .overlay(Circle().stroke(Color.black, lineWidth: 4))
                }
                .padding(.bottom, 40)
            }
        }
        .onAppear {
            camera.checkPermissions()
            location.request()
        }
        .sheet(isPresented: $showingSeal) {
            VStack {
                Text("Sealed Evidence Pack")
                    .font(.headline)
                ScrollView {
                    Text(lastPack)
                        .font(.system(.caption, design: .monospaced))
                        .padding()
                }
                Button("Done") { showingSeal = false }
                    .padding()
            }
        }
    }

    func capture() {
        camera.capturePhoto { image in
            guard let image = image else { return }
            let pack = seal(image: image)
            lastPack = pack
            showingSeal = true
            // Also save to Photos
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        }
    }

    func seal(image: UIImage) -> String {
        let photoData = image.jpegData(compressionQuality: 0.9) ?? Data()
        let photoHash = SHA256.hash(data: photoData).compactMap { String(format: "%02x", $0) }.joined()

        let payload: [String: Any] = [
            "version": "1",
            "type": "field_photo",
            "photo_id": "FC-\(Int(Date().timeIntervalSince1970))",
            "project": project,
            "notes": notes,
            "latitude": location.latitude ?? 0,
            "longitude": location.longitude ?? 0,
            "accuracy_m": location.accuracy ?? 0,
            "altitude_m": location.altitude ?? 0,
            "bearing_deg": location.heading ?? 0,
            "captured_at": ISO8601DateFormatter().string(from: Date()),
            "photo_sha256": photoHash,
            "operator": "field-tech"
        ]

        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let payloadString = String(data: payloadData, encoding: .utf8) else {
            return "Failed to build payload"
        }

        let payloadHash = SHA256.hash(data: payloadData)
        // Generate ephemeral key for demo (in production, persist a user key)
        let privateKey = Curve25519.Signing.PrivateKey()
        let signature = try! privateKey.signature(for: payloadHash)
        let publicKey = privateKey.publicKey

        let pack: [String: Any] = [
            "version": "1",
            "payload": payloadString.data(using: .utf8)!.base64EncodedString(),
            "payload_hash": payloadHash.compactMap { String(format: "%02x", $0) }.joined(),
            "signature": signature.compactMap { String(format: "%02x", $0) }.joined(),
            "public_key": publicKey.rawRepresentation.compactMap { String(format: "%02x", $0) }.joined(),
            "alg": "ed25519"
        ]

        if let packData = try? JSONSerialization.data(withJSONObject: pack, options: [.prettyPrinted]),
           let packString = String(data: packData, encoding: .utf8) {
            return packString
        }
        return "Seal failed"
    }
}

// MARK: - Camera
class CameraModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private var completion: ((UIImage?) -> Void)?

    func checkPermissions() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: setup()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted { DispatchQueue.main.async { self.setup() } }
            }
        default: break
        }
    }

    func setup() {
        session.beginConfiguration()
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }

    func capturePhoto(completion: @escaping (UIImage?) -> Void) {
        self.completion = completion
        let settings = AVCapturePhotoSettings()
        output.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let data = photo.fileDataRepresentation(), let image = UIImage(data: data) {
            completion?(image)
        } else {
            completion?(nil)
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = UIScreen.main.bounds
        view.layer.addSublayer(preview)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - Location
class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published var latitude: Double?
    @Published var longitude: Double?
    @Published var accuracy: Double?
    @Published var altitude: Double?
    @Published var heading: Double?

    var coordinateString: String {
        guard let lat = latitude, let lon = longitude else { return "Acquiring GPS..." }
        return String(format: "%.6f, %.6f  ±%.1fm", lat, lon, accuracy ?? 0)
    }
    var headingString: String { heading.map { String(format: "%.0f", $0) } ?? "—" }
    var altitudeString: String { altitude.map { String(format: "%.0f", $0) } ?? "—" }

    func request() {
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        latitude = loc.coordinate.latitude
        longitude = loc.coordinate.longitude
        accuracy = loc.horizontalAccuracy
        altitude = loc.altitude
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        heading = newHeading.trueHeading
    }
}

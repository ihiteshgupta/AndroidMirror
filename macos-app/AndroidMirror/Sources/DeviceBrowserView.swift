import SwiftUI
import Network

struct DeviceBrowserView: View {
    @ObservedObject var vm: MirrorViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            deviceList
        }
        .onAppear { vm.startBrowsing() }
        .onDisappear { vm.stopBrowsing() }
    }

    private var header: some View {
        HStack {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .foregroundStyle(.blue)
            Text("Android Mirror")
                .font(.title3.weight(.semibold))
            Spacer()
            ProgressView()
                .scaleEffect(0.7)
                .help("Scanning local network…")
        }
        .padding()
    }

    private var deviceList: some View {
        Group {
            if vm.discoveredDevices.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "phone.and.waveform")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("Looking for devices…")
                        .foregroundStyle(.secondary)
                    Text("Make sure the Android Mirror app is\nrunning on your phone.")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(vm.discoveredDevices, id: \.hashValue) { result in
                    DeviceRow(result: result) {
                        vm.connect(to: result)
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

private struct DeviceRow: View {
    let result: NWBrowser.Result
    let onConnect: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "android")
                .font(.title2)
                .foregroundStyle(.green)
                .frame(width: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(deviceName)
                    .font(.body.weight(.medium))
                Text("Tap to mirror")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onConnect)
    }

    private var deviceName: String {
        if case let .service(name, _, _, _) = result.endpoint {
            return name
        }
        return "Android Device"
    }
}

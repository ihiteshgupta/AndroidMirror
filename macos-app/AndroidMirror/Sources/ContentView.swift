import SwiftUI
import AppKit

struct ContentView: View {
    @StateObject private var vm = MirrorViewModel()

    var body: some View {
        Group {
            if vm.isConnected {
                MirrorView(vm: vm)
                    .toolbar {
                        ToolbarItem(placement: .automatic) {
                            Button("Disconnect") { vm.disconnect() }
                                .foregroundStyle(.secondary)
                        }
                    }
            } else {
                DeviceBrowserView(vm: vm)
                    .frame(minWidth: 340, minHeight: 420)
            }
        }
        .background(vm.isConnected ? Color.black : Color.clear)
        .animation(.easeInOut(duration: 0.3), value: vm.isConnected)
        .onChange(of: vm.connectedDeviceName) { name in
            NSApp.keyWindow?.title = name.map { "Android Mirror — \($0)" } ?? "Android Mirror"
        }
    }
}

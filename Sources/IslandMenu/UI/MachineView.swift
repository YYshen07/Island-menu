import SceneKit
import SwiftUI

/// Hosts the 3D model. The scene decides when frames are needed; see `MachineScene`.
struct MachineView: NSViewRepresentable {
    let machine: MachineScene
    let thermal: ThermalSnapshot
    let fans: [FanSnapshot]
    let isActive: Bool
    let isPartying: Bool

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.scene = machine.scene
        view.pointOfView = machine.camera
        view.delegate = machine
        view.backgroundColor = .clear
        // Drawing is on demand, so the full-quality multisampling costs next to nothing.
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = false
        machine.attach(view)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        machine.setPartying(isPartying)
        machine.setCardOpen(isActive)
        machine.apply(thermal: thermal, fans: fans, logoLevel: 1)
    }
}

struct MachineSection: View {
    @EnvironmentObject private var engine: MetricsEngine
    @EnvironmentObject private var state: IslandState
    /// Loaded when the card opens and dropped once it has closed, so SceneKit holds no memory in between.
    @State private var machine: MachineScene?
    @ObservedObject private var keepAwake = KeepAwake.shared
    private static let modelHeight: CGFloat = 236
    private static let releaseDelay: TimeInterval = 0.6

    var body: some View {
        let thermal = engine.snapshot.thermal
        VStack(spacing: 6) {
            ZStack {
                if let machine {
                    MachineView(machine: machine, thermal: thermal, fans: engine.snapshot.fans, isActive: state.isOpen && state.mode == .monitor, isPartying: keepAwake.isActive)
                        .onReceive(NotificationCenter.default.publisher(for: .machineCommand)) { note in
                            if note.object as? String == "lid" { machine.setLidOpen(!machine.isLidOpen) } else { machine.flip() }
                        }
                }
            }
            // Right click always opens Clipboard Memory, even if a 3D model is unavailable.
            .overlay(
                MachineGestureOverlay(
                    onLeftClick: { machine?.flip() },
                    onDoubleClick: { if let machine { machine.setLidOpen(!machine.isLidOpen) } },
                    onRightClick: { withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) { state.mode = .memory } }
                )
            )
            .frame(height: Self.modelHeight)
            HeatLegend()
            HStack(spacing: 0) {
                reading("芯片", thermal.dieMean)
                reading("芯片最高", thermal.dieMax)
                reading("SSD", thermal.ssd)
                reading("电池", thermal.battery)
            }
        }
        .padding(.horizontal, Theme.padding)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .onChange(of: state.isOpen, initial: true) { _, open in
            if open {
                if machine == nil { machine = MachineScene.current() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.releaseDelay) {
                    if !state.isOpen { machine = nil }
                }
            }
        }
    }

    private func reading(_ title: String, _ value: Double?) -> some View {
        VStack(spacing: 1) {
            Text(Format.degrees(value)).value()
            Text(title).label()
        }
        .frame(maxWidth: .infinity)
    }
}

/// Colour key for the heat map on the model: the colour is a function of temperature alone.
private struct HeatLegend: View {
    private static let stops = 7

    var body: some View {
        let colors = (0..<Self.stops).map { step -> Color in
            let temperature = HeatRamp.cool + (HeatRamp.hot - HeatRamp.cool) * Double(step) / Double(Self.stops - 1)
            return Color(nsColor: HeatRamp.color(temperature))
        }
        HStack(spacing: 6) {
            Text("\(Int(HeatRamp.cool))°").label()
            Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)).frame(width: 120, height: 4)
            Text("\(Int(HeatRamp.hot))°").label()
        }
    }
}

/// Handles left-click (flip), double-click (lid), and right-click (switch to Clipboard Memory) cleanly via AppKit.
private struct MachineGestureOverlay: NSViewRepresentable {
    let onLeftClick: () -> Void
    let onDoubleClick: () -> Void
    let onRightClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLeftClick: onLeftClick, onDoubleClick: onDoubleClick, onRightClick: onRightClick)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let single = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingle))
        single.buttonMask = 0x1
        single.numberOfClicksRequired = 1
        let double = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDouble))
        double.buttonMask = 0x1
        double.numberOfClicksRequired = 2
        let right = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleRight))
        right.buttonMask = 0x2
        right.numberOfClicksRequired = 1
        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(right)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onLeftClick = onLeftClick
        context.coordinator.onDoubleClick = onDoubleClick
        context.coordinator.onRightClick = onRightClick
    }

    final class Coordinator: NSObject {
        var onLeftClick: () -> Void
        var onDoubleClick: () -> Void
        var onRightClick: () -> Void

        init(onLeftClick: @escaping () -> Void, onDoubleClick: @escaping () -> Void, onRightClick: @escaping () -> Void) {
            self.onLeftClick = onLeftClick
            self.onDoubleClick = onDoubleClick
            self.onRightClick = onRightClick
        }

        @objc func handleSingle() { onLeftClick() }
        @objc func handleDouble() { onDoubleClick() }
        @objc func handleRight() { onRightClick() }
    }
}

#if DEBUG
import AppKit
import BudsCore
import SwiftUI

/// Drive the native controls in a private, offscreen window. All audio
/// operations terminate here and no preference store is attached.
private final class PreviewOutput: OutputHardware {
    let device = HeadphoneOutput(id: 10, uid: "02:01:02:03:04:05:output", model: .redmi8Pro)
    var volume: Float = 0.42
    var writes = [Float]()
    var reads = 0

    func headphones() -> [HeadphoneOutput] { [device] }

    func read(_ device: HeadphoneOutput?) -> OutputState {
        reads += 1
        return OutputState(device: device, currentID: self.device.id, volume: volume, muted: true)
    }

    func write(_ change: OutputChange, to device: HeadphoneOutput) -> Bool {
        guard case .volume(let next) = change, device == self.device else { preconditionFailure() }
        writes.append(next)
        volume = next
        return true
    }

    func observe(_ device: HeadphoneOutput?, change: @escaping @MainActor (Bool) -> Void) -> () -> Void { {} }
}

@MainActor
enum VolumeSliderCheck {
    private static func slider(in view: NSView) -> NSSlider? {
        if let slider = view as? NSSlider { return slider }
        for child in view.subviews {
            if let found = slider(in: child) { return found }
        }
        return nil
    }

    static func run() {
        let driver = PreviewOutput()
        let audio = HeadphoneAudio(hardware: driver)
        let target = Headset(.redmi8Pro, address: "02-01-02-03-04-05")
        audio.show(target, paired: [target])
        defer { audio.stop() }
        for value: Float in [0.42, 0.18, 0.65] {
            driver.volume = value
            audio.reload()
            audio.rememberVolume(from: audio.state)
        }
        precondition(driver.writes.isEmpty)
        let content = OutputControls(audio: audio, checking: false, openSound: {}).frame(width: 316)
        withPanelPreview(content, dark: false) { view in
            guard let window = view.window, let slider = slider(in: view) else { exit(17) }
            // Option modifies the characters on a US keyboard. The key
            // equivalent should still match the unmodified number.
            for (i, value) in audio.presets.values.enumerated() {
                let key = String(i + 1)
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            characters: ["¡", "™", "£"][i],
                                            charactersIgnoringModifiers: key, isARepeat: false,
                                            keyCode: UInt16(18 + i))!
                guard window.performKeyEquivalent(with: event), driver.volume == value else {
                    print("常用音量快捷键未生效", key)
                    exit(17)
                }
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            precondition(driver.writes == audio.presets.values && audio.state.muted == true)
            precondition(abs(slider.floatValue - driver.volume * 100) < 0.01)
            print("三档音量快捷键生效，每次只写入一条音量指令，保持静音")

            driver.writes.removeAll()
            driver.reads = 0
            let count = 200
            let knob = (slider.cell as! NSSliderCell).knobRect(flipped: slider.isFlipped)
            @MainActor func mouse(_ type: NSEvent.EventType, _ step: Int) -> NSEvent {
                let x = knob.midX * (1 - CGFloat(step) / CGFloat(count))
                let point = slider.convert(NSPoint(x: x, y: knob.midY), to: nil)
                return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil,
                                         eventNumber: step, clickCount: 1, pressure: 1)!
            }
            // NSSlider owns the tracking loop. Queue events locally without
            // moving the user's pointer.
            var step = 0
            let timer = Timer(timeInterval: 0.001, repeats: true) { timer in
                MainActor.assumeIsolated {
                    step += 1
                    if step > count {
                        timer.invalidate()
                        NSApp.postEvent(mouse(.leftMouseUp, count), atStart: false)
                    } else {
                        NSApp.postEvent(mouse(.leftMouseDragged, step), atStart: false)
                    }
                }
            }
            let start = ProcessInfo.processInfo.systemUptime
            RunLoop.main.add(timer, forMode: .common)
            NSApp.postEvent(mouse(.leftMouseDown, 0), atStart: true)
            if let event = NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast,
                                           inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            timer.invalidate()
            let writes = driver.writes.count
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            print("连续拖动事件", count, "模拟读取", driver.reads, "模拟写入", writes, "最终音量", driver.volume)
            guard step > count, driver.volume == 0, writes > 0, writes <= Int(elapsed * 60) + 2 else { exit(18) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            precondition(driver.writes.count == writes && slider.floatValue == 0)
        }
    }
}
#endif

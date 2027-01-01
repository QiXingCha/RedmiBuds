import Foundation
import IOBluetooth
import os
import BudsCore

/// Run only if the paired headset did not report its individual levels.
/// Do not launch a profiler process on each advertisement or UI update.
enum SystemBattery {
    private static let queue = DispatchQueue(label: "local.redmibuds.systemBattery", qos: .utility)

    static func read(_ address: String, model: BudsModel) async -> Levels? {
        let tool = Process()
        // A device switch may cancel a request in the serial queue or during
        // Process.run(). Never wait for process startup on the main thread.
        let state = OSAllocatedUnfairLock(initialState: (cancelled: false, started: false))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { completion in
                queue.async {
                    guard !state.withLock({ $0.cancelled }) else {
                        completion.resume(returning: nil)
                        return
                    }
                    let pipe = Pipe()
                    tool.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
                    tool.arguments = ["SPBluetoothDataType", "-json", "-timeout", "4"]
                    tool.standardOutput = pipe
                    tool.standardError = FileHandle.nullDevice
                    do { try tool.run() } catch { completion.resume(returning: nil); return }
                    let cancelled = state.withLock { value in
                        value.started = true
                        return value.cancelled
                    }
                    if cancelled && tool.isRunning { tool.terminate() }
                    let output = pipe.fileHandleForReading.readDataToEndOfFile()
                    tool.waitUntilExit()
                    let levels = tool.terminationStatus == 0 && !state.withLock({ $0.cancelled })
                        ? Levels(systemReport: output, address: address, model: model) : nil
                    completion.resume(returning: levels)
                }
            }
        } onCancel: {
            let started = state.withLock { value in
                value.cancelled = true
                return value.started
            }
            if started && tool.isRunning { tool.terminate() }
        }
    }
}

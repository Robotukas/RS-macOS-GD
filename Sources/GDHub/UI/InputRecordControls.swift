import SwiftUI
import AppKit

// Record in the Input monitor (mockup H, docs/mockups/omega-input-monitor-record.html): the button and the line under the monitor's header, the
// same on every controller's monitor (the Omega's panel and own window, the Envision's panel). They show what `InputRecorder` publishes.

/// What the "Show in Finder" and "Open" links do (a test replaces them, so that no Finder window or text editor opens).
enum InputRecordingFiles {
    /// A Finder window with the file selected.
    static var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// The file in the Mac's default app for text.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
}

/// "● Record" while nothing records; "■ Stop" with the red chip "● REC 0:42 · 318 lines" while it does.
struct InputRecordButton: View {
    @ObservedObject var recorder: InputRecorder
    /// Record can start now (it cannot while Developer mode has the monitor stopped): greyed, not hidden.
    var canStart = true
    /// False where only a running recording is shown (the page's toggle row, when the panel is hidden): nothing to start from there.
    var showRecord = true
    let onStart: () -> Void
    let onStop: () -> Void

    var body: some View {
        if recorder.isRecording {
            HStack(spacing: 6) {
                Text(recorder.chipText)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color(red: 1, green: 0.7, blue: 0.7))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.red.opacity(0.22)))
                    .overlay(Capsule().stroke(Color.red.opacity(0.7), lineWidth: 1))
                    .help("Recording: the time, and the number of lines in the file")
                    .accessibilityIdentifier("monitor.recChip")
                Button(InputRecorder.stopTitle, action: onStop)
                    .help("Stop recording and save the file")
                    .accessibilityIdentifier("monitor.stop")
            }
        } else if showRecord {
            Button(InputRecorder.recordTitle, action: onStart)
                .foregroundStyle(canStart ? Color.red : Color.secondary)
                .disabled(!canStart)
                .help(canStart ? "Record: save everything this monitor shows, from now until you press Stop, to a file"
                               : "Developer mode is on: the monitor is stopped, so nothing can be recorded")
                .accessibilityIdentifier("monitor.record")
        }
    }
}

/// The line under the header after a recording: `Saved "<file>" — 318 lines, 0:42 · Show in Finder · Open`, or in words why nothing was saved.
struct InputRecordSavedLine: View {
    @ObservedObject var recorder: InputRecorder

    var body: some View {
        if let saved = recorder.saved {
            HStack(spacing: 6) {
                Text(saved.text)
                    .foregroundStyle(saved.url == nil ? Color.orange : Color.green)
                    .lineLimit(2)
                    .textSelection(.enabled)
                if let url = saved.url {
                    Text("·").foregroundStyle(.secondary)
                    Button("Show in Finder") { InputRecordingFiles.reveal(url) }
                        .buttonStyle(.link)
                        .help("Opens a Finder window with the file selected")
                        .accessibilityIdentifier("monitor.saved.finder")
                    Text("·").foregroundStyle(.secondary)
                    Button("Open") { InputRecordingFiles.open(url) }
                        .buttonStyle(.link)
                        .help("Opens the file in your text app")
                        .accessibilityIdentifier("monitor.saved.open")
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .accessibilityIdentifier("monitor.saved")
        }
    }
}

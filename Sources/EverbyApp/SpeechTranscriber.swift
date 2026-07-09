@preconcurrency import AVFoundation
@preconcurrency import Speech

/// Push-to-talk dictation backed by Apple's on-device speech recognition.
/// Start it, stream partial transcripts into the composer, and stop either
/// when the user clicks again or after the maximum clip length.
@MainActor
final class SpeechTranscriber {
    /// Called with the full transcript so far and whether it is final.
    var onTranscript: ((String, Bool) -> Void)?
    var onError: ((String) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?

    private(set) var isRecording = false {
        didSet {
            if isRecording != oldValue {
                onRecordingChanged?(isRecording)
            }
        }
    }

    private static let maxClipSeconds: TimeInterval = 60

    private let audioEngine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var stopTimer: Timer?
    private var receivedTranscript = false
    private var userStopped = false

    // Apple's recognizer treats a pause as an utterance boundary: after a gap it
    // either finalizes the current task or restarts its transcription, dropping the
    // earlier words from `formattedString`. To keep dictation continuous we hold the
    // already-recognized utterances in `committedText` and only let the live task
    // drive `currentSegmentText`, then recombine the two for every callback.
    private var committedText = ""
    private var currentSegmentText = ""

    // The microphone tap runs on a real-time audio thread, so it can't touch the
    // main-actor `request` directly. The box hands buffers to whichever request is
    // currently active, which lets us swap in a fresh request after a pause.
    private let requestBox = RecognitionRequestBox()

    func start() {
        guard !isRecording else {
            return
        }

        // Permission and recognition callbacks arrive on background queues, so
        // they must be @Sendable and hop back to the main actor explicitly;
        // letting them inherit @MainActor isolation crashes at runtime.
        SFSpeechRecognizer.requestAuthorization { @Sendable status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard status == .authorized else {
                    self.onError?("Speech recognition is not allowed. Enable it for Everby in System Settings > Privacy & Security > Speech Recognition.")
                    return
                }
                self.requestMicrophoneAccess()
            }
        }
    }

    func stop() {
        guard isRecording else {
            return
        }
        userStopped = true
        isRecording = false
        stopTimer?.invalidate()
        stopTimer = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        // Ending audio lets the task deliver its final transcript before cleanup.
        request?.endAudio()
    }

    private func requestMicrophoneAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            begin()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if granted {
                        self.begin()
                    } else {
                        self.onError?("Microphone access was denied. Enable it for Everby in System Settings > Privacy & Security > Microphone.")
                    }
                }
            }
        default:
            onError?("Microphone access is denied. Enable it for Everby in System Settings > Privacy & Security > Microphone.")
        }
    }

    private func begin() {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            onError?("Speech recognition is not available on this Mac right now.")
            return
        }
        self.recognizer = recognizer

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onError?("No microphone input was found.")
            return
        }

        inputNode.removeTap(onBus: 0)
        let box = requestBox
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            box.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            onError?("Could not start the microphone: \(error.localizedDescription)")
            return
        }

        committedText = ""
        currentSegmentText = ""
        receivedTranscript = false
        userStopped = false
        isRecording = true
        startRecognitionTask()

        stopTimer = Timer.scheduledTimer(withTimeInterval: Self.maxClipSeconds, repeats: false) { @Sendable _ in
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
    }

    private func startRecognitionTask() {
        guard let recognizer else {
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request
        requestBox.setRequest(request)
        currentSegmentText = ""
        AppLog.write("dictation listening onDevice=\(request.requiresOnDeviceRecognition)")

        task = recognizer.recognitionTask(with: request) { @Sendable result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleRecognition(text: text, isFinal: isFinal, failure: failure)
            }
        }
    }

    private func handleRecognition(text: String?, isFinal: Bool, failure: String?) {
        if let text, !text.isEmpty {
            receivedTranscript = true
            // Some pauses reset the transcription inside the same task: the new text
            // no longer extends what we already heard. Commit the prior utterance so
            // the fresh words append to it instead of overwriting it.
            if isUtteranceReset(previous: currentSegmentText, next: text) {
                commitCurrentSegment()
            }
            currentSegmentText = text
            onTranscript?(combinedTranscript(), false)
        }

        guard isFinal || failure != nil else {
            return
        }

        // A pause can finalize the task even though the user is still talking. Commit
        // what we have and start a fresh task so dictation keeps going seamlessly.
        if failure == nil, isRecording, !userStopped {
            commitCurrentSegment()
            onTranscript?(combinedTranscript(), false)
            startRecognitionTask()
            return
        }

        finishRecording(failure: failure)
    }

    private func finishRecording(failure: String?) {
        commitCurrentSegment()
        let wasRecording = isRecording
        if isRecording {
            isRecording = false
            stopTimer?.invalidate()
            stopTimer = nil
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        task = nil
        request = nil
        requestBox.setRequest(nil)
        onTranscript?(committedText, true)

        if let failure {
            AppLog.write("dictation ended with error: \(failure)")
            // "No speech detected" after a manual stop is normal; only surface
            // failures that interrupted an active recording before any words.
            if wasRecording, !receivedTranscript, !userStopped {
                onError?("Dictation stopped: \(failure)")
            }
        } else {
            AppLog.write("dictation finished")
        }
    }

    /// Folds the live utterance into the running transcript so the next utterance
    /// starts clean.
    private func commitCurrentSegment() {
        let segment = currentSegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        currentSegmentText = ""
        guard !segment.isEmpty else {
            return
        }
        committedText = committedText.isEmpty ? segment : committedText + " " + segment
    }

    private func combinedTranscript() -> String {
        let segment = currentSegmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if committedText.isEmpty {
            return segment
        }
        if segment.isEmpty {
            return committedText
        }
        return committedText + " " + segment
    }

    /// Normal in-utterance updates keep the earlier words as a prefix (only the tail
    /// gets revised). A reset drops them, so the incoming text shares little with what
    /// we had — that's the signal to commit the previous utterance.
    private func isUtteranceReset(previous: String, next: String) -> Bool {
        let prev = previous.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let current = next.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !prev.isEmpty, !current.isEmpty else {
            return false
        }
        if current.hasPrefix(prev) || prev.hasPrefix(current) {
            return false
        }
        let shared = current.commonPrefix(with: prev).count
        return shared < prev.count / 2
    }
}

/// Thread-safe holder so the real-time audio tap can feed buffers to whichever
/// recognition request is active without crossing actor isolation.
private final class RecognitionRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func setRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = self.request
        lock.unlock()
        request?.append(buffer)
    }
}

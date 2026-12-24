import AVFoundation
import Speech

extension DotSkillFiles {
    /// Decode only the selected file. Never start a microphone, upload audio,
    /// or fall back to server recognition when the language pack is missing.
    static func transcribe(_ url: URL) async throws -> String {
        try Task.checkCancellation()
        let recording = try AVAudioFile(forReading: url)
        let format = recording.processingFormat
        let rate = format.sampleRate
        guard rate.isFinite, (8_000...96_000).contains(rate), (1...2).contains(format.channelCount),
              recording.length > 0, Double(recording.length) / rate <= 600 else {
            throw AssistantError.api("Choose a mono or stereo recording up to 10 minutes long.")
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw AssistantError.api("On-device transcription is unavailable for your system language. Check the installed Dictation languages in System Settings.")
        }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            let (authorization, callback) = AsyncStream<Void>.makeStream()
            SFSpeechRecognizer.requestAuthorization { _ in callback.finish() }
            for await _ in authorization {}
        }
        try Task.checkCancellation()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw AssistantError.api("Enable Speech Recognition for TACTIX Meridian in System Settings to transcribe audio.")
        }
        return try await transcript(of: recording) { audio in
            try await recognize(audio, with: recognizer)
        }
    }

    /// Keep each request under a minute and spread frames evenly so a few
    /// trailing syllables don't have to be recognised in isolation.
    static func transcript(of recording: AVAudioFile, recognize: (AVAudioPCMBuffer) async throws -> String) async throws -> String {
        let format = recording.processingFormat
        guard format.isStandard else { throw AssistantError.api("Choose a supported audio format.") }
        let maxFrames = AVAudioFramePosition(format.sampleRate * 45)
        var remaining = recording.length
        var result = [String]()
        while remaining > 0 {
            try Task.checkCancellation()
            let parts = (remaining + maxFrames - 1) / maxFrames
            let frames = AVAudioFrameCount((remaining + parts - 1) / parts)
            let failed = AssistantError.api("Couldn’t read the selected recording. Try exporting it again.")
            guard let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw failed }
            try recording.read(into: audio, frameCount: frames)
            // AVAudioFile may stop at a packet boundary before the requested
            // frame count. Accumulate the tail instead of recognising it alone.
            while audio.frameLength < frames {
                try Task.checkCancellation()
                let missing = frames - audio.frameLength
                guard let tail = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: missing),
                      let source = tail.floatChannelData, let target = audio.floatChannelData else { throw failed }
                try recording.read(into: tail, frameCount: missing)
                guard tail.frameLength > 0 else { throw failed }
                for channel in 0..<Int(format.channelCount) {
                    target[channel].advanced(by: Int(audio.frameLength)).update(from: source[channel], count: Int(tail.frameLength))
                }
                audio.frameLength += tail.frameLength
            }
            result.append(try await recognize(audio))
            remaining -= AVAudioFramePosition(audio.frameLength)
        }
        try Task.checkCancellation()
        return result.joined(separator: "\n")
    }

    private static func recognize(_ buffer: AVAudioPCMBuffer, with recognizer: SFSpeechRecognizer) async throws -> String {
        try Task.checkCancellation()
        guard recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw AssistantError.api("On-device transcription stopped. Check your installed Dictation language.")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true
        let (stream, sink) = AsyncThrowingStream<String, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                sink.yield(result.bestTranscription.formattedString)
                sink.finish()
            } else if error != nil {
                sink.finish(throwing: AssistantError.api("Couldn’t transcribe the recording on this Mac. Check the sound and language, or try a shorter clip."))
            }
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(75))
            sink.finish(throwing: AssistantError.api("On-device transcription timed out. Try a shorter clip."))
        }
        defer {
            deadline.cancel()
            task.cancel()
        }
        request.append(buffer)
        request.endAudio()
        for try await value in stream {
            try Task.checkCancellation()
            return value
        }
        throw CancellationError()
    }
}

import AVFoundation
import Foundation
import Speech

guard let r = SFSpeechRecognizer(locale: Locale.current), r.supportsOnDeviceRecognition else {
  print("No local speech assets")
  exit(1)
}
let req = SFSpeechAudioBufferRecognitionRequest()
req.requiresOnDeviceRecognition = true
req.shouldReportPartialResults = true
req.taskHint = .dictation
req.contextualStrings = ["Search for", "YouTube", "Google"]
let task = r.recognitionTask(with: req) { result, error in
  if let res = result {
    print(res.bestTranscription.formattedString)
    if res.isFinal { exit(0) }
  }
  if let error {
    print(error.localizedDescription)
    exit(2)
  }
}
let f = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
DispatchQueue.global().async {
  while f.framePosition < f.length {
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 2048)!
    try! f.read(into: b)
    req.append(b)
    Thread.sleep(forTimeInterval: Double(b.frameLength) / b.format.sampleRate)
  }
  req.endAudio()
}
DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(3) }
RunLoop.main.run()

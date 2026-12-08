import Foundation

/// 旧会话可继续产出文本，但只能更新自己仍拥有的悬浮指示器。
@MainActor
struct VoiceInputSessionPresentation {
    let capture: VoiceCaptureSession
    let coordinator: VoiceInputSessionCoordinator

    var isCurrent: Bool { coordinator.ownsPresentation(capture) }
    private func update(_ body: (WaveformWindowManager) -> Void) {
        guard isCurrent else { return }
        body(WaveformWindowManager.shared)
    }
    func setRecording() { update { $0.setRecording() } }
    func setTranscribing() { update { $0.setTranscribing() } }
    func setAICorrecting() { update { $0.setAICorrecting() } }
    func setAICorrected() { update { $0.setAICorrected() } }
    func setAICorrectionFailed() { update { $0.setAICorrectionFailed() } }
    func setAICorrectionDisabled() { update { $0.setAICorrectionDisabled() } }
    func finishWithoutAICorrection() { update { $0.finishWithoutAICorrection() } }
    func hide() { update { $0.hide() } }
}

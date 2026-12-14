"""Combine aligned XUMX and Open-Unmix estimates before applying faders."""
import torch
from openunmix_core import OpenUnmix

class Refiner:
    def __init__(self, directory):
        self.models = []
        for name in ("bass-8d85a5bd", "vocals-b62c91ce", "other-b52fbbf7", "drums-9619578f"):
            state = torch.load(directory / (name + ".pth"), map_location="cpu", weights_only=True)
            model = OpenUnmix(nb_bins=2049, nb_channels=2, hidden_size=512,
                              max_bin=state["input_mean"].numel())
            for key in ("sample_rate", "stft.window", "transform.0.window"):
                state.pop(key, None)
            model.load_state_dict(state)
            self.models.append(model.eval())
        self.window = torch.hann_window(4096)

    @torch.inference_mode()
    def mix(self, audio, gains, xumx):
        if all(g == 1 for g in gains):
            return audio
        spectrum = torch.stft(audio, 4096, 1024, window=self.window, return_complex=True)
        magnitude = spectrum.abs().unsqueeze(0)
        # Express the requested mix as a common gain plus stem adjustments.
        # This needs one target network for a typical mute or solo.
        values = list(gains)
        common = max(values, key=values.count)
        active = [(i, float(g-common)) for i, g in enumerate(values) if g != common]
        # The phase-bearing XUMX deviation is measured against the untouched input.
        # For a single target its deviation / gain is the estimated isolated stem.
        if not active:
            return float(common) * audio
        adjustment = xumx - float(common) * audio
        xspec = torch.stft(adjustment, 4096, 1024, window=self.window, return_complex=True)
        power = spectrum.abs().square().sum(0).clamp_min(1e-12)
        model_delta = torch.zeros_like(power)
        for i, change in active:
            estimate = self.models[i](magnitude.clone())[0]
            linked = ((estimate * magnitude[0]).sum(0) / power).clamp(0, 1)
            model_delta.add_(linked, alpha=change)
        projection = ((xspec * spectrum.conj()).real.sum(0) / power)
        agreement = (1 - (projection - model_delta).abs()).clamp(0, 1)
        confidence = torch.nn.functional.avg_pool1d(
            agreement.unsqueeze(0), 3, stride=1, padding=1, count_include_pad=False)[0]
        # Be conservative where only one model attributes energy to the target.
        # Retain the stereo XUMX phase for components both models detect.
        conservative = torch.where(projection * model_delta > 0,
            projection.sign() * torch.minimum(projection.abs(), model_delta.abs()),
            torch.zeros_like(model_delta))
        correction = confidence * (0.70*xspec + 0.30*spectrum*model_delta)
        correction += (1-confidence)*spectrum*conservative
        delta = torch.istft(correction, 4096, 1024, window=self.window, length=audio.shape[-1])
        return float(common)*audio + delta

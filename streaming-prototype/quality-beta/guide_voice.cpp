#include "whisper.h"
#include <iostream>
#include <vector>
#include <cstdint>
#include <algorithm>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

// One local model stays warm for the session. The parent supplies mono 16 kHz PCM.
int main(int argc, char **argv) {
    if (argc != 3) return 2;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    auto init = whisper_context_default_params();
    init.use_gpu = false;
    auto *ctx = whisper_init_from_file_with_params(argv[1], init);
    if (!ctx) return 3;
    uint32_t n;
    while (std::cin.read(reinterpret_cast<char*>(&n), sizeof(n))) {
        if (!n || n > 16000 * 12) return 4;
        std::vector<float> pcm(n);
        if (!std::cin.read(reinterpret_cast<char*>(pcm.data()), n * sizeof(float))) return 5;
        auto p = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
        p.language = argv[2];
        p.n_threads = 2;
        p.beam_search.beam_size = 3;
        p.print_progress = p.print_realtime = p.print_timestamps = false;
        p.no_context = true;
        p.token_timestamps = p.split_on_word = true;
        p.max_len = 1;
        p.audio_ctx = std::min(1500, int(n / 320 + 150));
        p.temperature_inc = 0;
        if (whisper_full(ctx, p, pcm.data(), int(n))) return 6;
        for (int i=0; i<whisper_full_n_segments(ctx); ++i) {
            if (whisper_full_get_segment_no_speech_prob(ctx,i) > 0.60f) continue;
            std::string word = whisper_full_get_segment_text(ctx,i);
            std::replace(word.begin(),word.end(),'\n',' ');
            std::cout << whisper_full_get_segment_t0(ctx,i) << '\t' << word << '\n';
        }
        std::cout << ".\n" << std::flush;
    }
    whisper_free(ctx);
}

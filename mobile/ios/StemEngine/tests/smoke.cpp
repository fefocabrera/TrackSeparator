#include "../TS6Engine.h"
#include "../TS6DSP.hpp"
#include <cassert>
#include <chrono>
#include <cmath>
#include <iostream>
#include <limits>
#include <vector>

int main(int argc, char **argv) {
    using namespace ts6;
    std::vector<float> mix(2*N), spec(specCount), freq(specCount), time(2*N,0), roundtrip(2*N);
    // Deliberately synthetic, non-musical low-amplitude test tones.
    for (size_t i=0; i<N; ++i) {
        mix[i]=0.1f*std::sin(2.0*PI*997*i/TS6_SAMPLE_RATE);
        mix[N+i]=0.07f*std::sin(2.0*PI*1379*i/TS6_SAMPLE_RATE);
    }
    DSP dsp;
    dsp.forward(mix.data(),spec.data());
    for (size_t c=0;c<2;++c)
        for (size_t f=0;f<FREQ;++f)
            for(size_t t=0;t<FRAMES;++t) {
                size_t s=((c*FREQ+f)*FRAMES+t)*2;
                freq[(c*2*FREQ+f)*FRAMES+t]=spec[s];
                freq[((c*2+1)*FREQ+f)*FRAMES+t]=spec[s+1];
            }
    // Validate the actual complex layout, FFT sign and scaling independently.
    for (size_t c=0;c<2;++c) {
        size_t f=c == 0 ? 93 : 128, t=72;
        std::complex<double> reference{};
        for (size_t i=0;i<FFT;++i) {
            double window=0.5-0.5*std::cos(2.0*PI*i/FFT);
            reference += double(mix[c*N+t*HOP+i-PAD])*window*std::polar(1.0,-2.0*PI*f*i/FFT);
        }
        reference /= std::sqrt(double(FFT));
        size_t s=((c*FREQ+f)*FRAMES+t)*2;
        assert(std::abs(reference - std::complex<double>(spec[s],spec[s+1])) < 0.01);
    }
    dsp.inverse(freq.data(),time.data(),roundtrip.data());
    double mse=0;
    for(size_t c=0;c<2;++c) for(size_t i=FFT;i<N-FFT;++i) {
        double d=mix[c*N+i]-roundtrip[c*N+i];
        mse+=d*d;
    }
    std::cout << "Interior roundtrip RMSE: "<< std::sqrt(mse/(2*(N-2*FFT))) << "\n";
    assert(std::sqrt(mse/(2*(N-2*FFT))) < 0.00002);

    if (argc < 2) { std::cout << "DSP test PASS; no model supplied\n"; return 0; }
    char error[512]{};
    assert(!TS6Create("/missing-model.onnx",error,sizeof error) && error[0]);
    auto start=std::chrono::steady_clock::now();
    TS6Engine *engine=TS6Create(argv[1],error,sizeof error);
    if(!engine){std::cerr<<error<<"\n";return 1;}
    std::vector<float> out(waveCount);
    assert(!TS6Separate(engine,mix.data(),mix.size()-1,out.data(),out.size(),error,sizeof error));
    float saved=mix[0]; mix[0]=std::numeric_limits<float>::quiet_NaN();
    assert(!TS6Separate(engine,mix.data(),mix.size(),out.data(),out.size(),error,sizeof error));
    mix[0]=saved;
    if(!TS6Separate(engine,mix.data(),mix.size(),out.data(),out.size(),error,sizeof error)){
        std::cerr << error << "\n"; TS6Destroy(engine); return 2;
    }
    for (size_t s=0; s<TS6_STEMS; ++s) {
        double energy=0;
        for(size_t i=0;i<2*N;++i){ float y=out[s*2*N+i];assert(std::isfinite(y));energy+=double(y)*y; }
        assert(energy>0 && energy<2*N);
        std::cout<<"Stem "<<s<<" RMS "<<std::sqrt(energy/(2*N))<<"\n";
    }
    std::cout<<"Model load + inference: "<<std::chrono::duration<double>(std::chrono::steady_clock::now()-start).count()<<" s (host only)\n";
    TS6Destroy(engine);
    std::cout<<"Real HTDemucs 6s synthetic inference PASS\n";
}

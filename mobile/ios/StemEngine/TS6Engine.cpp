#include "TS6Engine.h"
#include "TS6DSP.hpp"
#include <onnxruntime_cxx_api.h>
#include <cstdio>
#include <exception>
#include <memory>
#include <stdexcept>
#include <vector>

namespace {
void setError(char *error, size_t capacity, const char *message) {
    if (error && capacity) std::snprintf(error, capacity, "%s", message);
}
const std::vector<int64_t> mixShape{1, TS6_CHANNELS, TS6_FRAMES};
const std::vector<int64_t> specShape{1, TS6_CHANNELS, ts6::FREQ, ts6::FRAMES, 2};
const std::vector<int64_t> freqShape{1, TS6_STEMS, 4, ts6::FREQ, ts6::FRAMES};
const std::vector<int64_t> timeShape{1, TS6_STEMS, TS6_CHANNELS, TS6_FRAMES};
void checkTensor(const Ort::ConstTensorTypeAndShapeInfo &info,
                 const std::vector<int64_t> &shape) {
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || info.GetShape() != shape)
        throw std::runtime_error("Unexpected HTDemucs 6s tensor contract");
}
Ort::SessionOptions makeOptions() {
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(2);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
    return options;
}
}
struct TS6Engine {
    Ort::Env env{ORT_LOGGING_LEVEL_WARNING, "TrackSeparator6s"};
    Ort::Session session;
    ts6::DSP dsp;
    std::vector<float> mix, spec;
    explicit TS6Engine(const char *path)
        : session(env, path, makeOptions()), mix(2*ts6::N), spec(ts6::specCount) {
        if (session.GetInputCount() != 2 || session.GetOutputCount() != 2)
            throw std::runtime_error("Unexpected HTDemucs input/output count");
        Ort::AllocatorWithDefaultOptions allocator;
        auto checkPort = [&](size_t i, bool input) {
            auto name = input ? session.GetInputNameAllocated(i, allocator) : session.GetOutputNameAllocated(i, allocator);
            auto type = input ? session.GetInputTypeInfo(i) : session.GetOutputTypeInfo(i);
            const std::string n(name.get());
            if (input && n == "mix") checkTensor(type.GetTensorTypeAndShapeInfo(), mixShape);
            else if (input && n == "spec") checkTensor(type.GetTensorTypeAndShapeInfo(), specShape);
            else if (!input && n == "freq") checkTensor(type.GetTensorTypeAndShapeInfo(), freqShape);
            else if (!input && n == "time") checkTensor(type.GetTensorTypeAndShapeInfo(), timeShape);
            else throw std::runtime_error("Unexpected HTDemucs port name");
        };
        for (size_t i = 0; i < 2; ++i) { checkPort(i, true); checkPort(i, false); }
    }
};
extern "C" TS6Engine *TS6Create(const char *path, char *error, size_t capacity) {
    try {
        if (!path || !*path) throw std::runtime_error("Optional model path is required");
        auto engine = std::make_unique<TS6Engine>(path);
        setError(error, capacity, "");
        return engine.release();
    } catch (const std::exception &e) { setError(error, capacity, e.what()); }
    catch (...) { setError(error, capacity, "Unexpected model initialization error"); }
    return nullptr;
}
extern "C" int TS6Separate(TS6Engine *e, const float *input, size_t inputCount,
                           float *output, size_t outputCount, char *error, size_t capacity) {
    try {
        if (!e || !input || !output || inputCount != 2*ts6::N || outputCount != ts6::waveCount)
            throw std::runtime_error("Invalid PCM buffer or inactive model");
        if (!std::all_of(input, input+inputCount, [](float x){ return std::isfinite(x); }))
            throw std::runtime_error("PCM includes nonfinite samples");
        std::copy(input, input+inputCount, e->mix.begin());
        e->dsp.forward(e->mix.data(), e->spec.data());
        Ort::MemoryInfo mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        Ort::Value inputs[] = {
            Ort::Value::CreateTensor<float>(mem, e->mix.data(), e->mix.size(), mixShape.data(), mixShape.size()),
            Ort::Value::CreateTensor<float>(mem, e->spec.data(), e->spec.size(), specShape.data(), specShape.size())
        };
        const char *inNames[] = {"mix", "spec"}, *outNames[] = {"freq", "time"};
        auto outs = e->session.Run(Ort::RunOptions{nullptr}, inNames, inputs, 2, outNames, 2);
        if (outs.size() != 2) throw std::runtime_error("Incomplete HTDemucs output");
        auto f = outs[0].GetTensorTypeAndShapeInfo(), t = outs[1].GetTensorTypeAndShapeInfo();
        if (f.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || f.GetShape() != freqShape ||
            t.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || t.GetShape() != timeShape)
            throw std::runtime_error("Unexpected HTDemucs output tensor");
        const float *freq = outs[0].GetTensorData<float>(), *time = outs[1].GetTensorData<float>();
        for (size_t stem = 0; stem < TS6_STEMS; ++stem)
            e->dsp.inverse(freq + stem*ts6::specCount, time + stem*2*ts6::N, output + stem*2*ts6::N);
        if (!std::all_of(output, output+outputCount, [](float x){ return std::isfinite(x); }))
            throw std::runtime_error("HTDemucs produced nonfinite samples");
        setError(error, capacity, "");
        return 1;
    } catch (const std::exception &ex) { setError(error, capacity, ex.what()); }
    catch (...) { setError(error, capacity, "Unexpected HTDemucs inference error"); }
    return 0;
}
extern "C" void TS6Destroy(TS6Engine *engine) { delete engine; }

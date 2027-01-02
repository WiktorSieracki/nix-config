// Prints where the fields lie that voice_phone.py sets. The phone has no compiler;
// its 64-bit ARM lays these structs out like the machine that builds this.
#include <stddef.h>
#include <stdio.h>
#include "sherpa-onnx/c-api/c-api.h"

#define ASR(path) printf("  \"asr." #path "\": %zu,\n", offsetof(SherpaOnnxOfflineRecognizerConfig, path))
#define VAD(path) printf("  \"vad." #path "\": %zu,\n", offsetof(SherpaOnnxVadModelConfig, path))

int main(void) {
  _Static_assert(sizeof(void *) == 8 && sizeof(int) == 4, "another layout than on the phone");
  puts("{");
  ASR(feat_config.sample_rate);
  ASR(feat_config.feature_dim);
  ASR(model_config.transducer.encoder);
  ASR(model_config.transducer.decoder);
  ASR(model_config.transducer.joiner);
  ASR(model_config.tokens);
  ASR(model_config.num_threads);
  ASR(model_config.provider);
  ASR(model_config.model_type);
  ASR(decoding_method);
  VAD(silero_vad.model);
  VAD(silero_vad.threshold);
  VAD(silero_vad.min_silence_duration);
  VAD(silero_vad.min_speech_duration);
  VAD(silero_vad.max_speech_duration);
  VAD(silero_vad.window_size);
  VAD(sample_rate);
  VAD(num_threads);
  VAD(provider);
  printf("  \"text\": %zu,\n", offsetof(SherpaOnnxOfflineRecognizerResult, text));
  printf("  \"asr\": %zu,\n  \"vad\": %zu\n}\n", sizeof(SherpaOnnxOfflineRecognizerConfig), sizeof(SherpaOnnxVadModelConfig));
}

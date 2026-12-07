// Native port of the ageitgey/face_recognition pipeline (dlib):
// 5-point landmark alignment -> 150x150 face chip (padding 0.25) -> ResNet-29 -> 128-d encoding.
// Two faces are the same person when the Euclidean distance between encodings is <= 0.6.
#pragma once

#include <memory>
#include <string>

namespace wft {

class FaceRecognitionCore {
public:
    static constexpr int kEncodingSize = 128;

    FaceRecognitionCore();
    ~FaceRecognitionCore();

    /// Loads shape_predictor_5_face_landmarks.dat and dlib_face_recognition_resnet_model_v1.dat.
    bool load(const std::string& shapePredictorPath, const std::string& recognitionModelPath, std::string& error);

    bool isLoaded() const;

    /// rgb: tightly packed 8-bit RGB pixels (width * height * 3), row-major, top-left origin.
    /// The face rectangle is in pixel coordinates. numJitters mirrors face_recognition's num_jitters.
    bool encode(const unsigned char* rgb, int width, int height,
                long left, long top, long right, long bottom,
                int numJitters, float out[kEncodingSize]);

    static float distance(const float* a, const float* b);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace wft

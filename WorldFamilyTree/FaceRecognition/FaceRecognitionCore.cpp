#include "FaceRecognitionCore.hpp"

#include <cmath>
#include <mutex>

#include <dlib/dnn.h>
#include <dlib/image_processing.h>
#include <dlib/image_transforms.h>
#include <dlib/serialize.h>

namespace {
using namespace dlib;

// Network definition identical to dlib's dnn_face_recognition_ex.cpp (used by face_recognition).
template <template <int, template <typename> class, int, typename> class block, int N, template <typename> class BN, typename SUBNET>
using residual = add_prev1<block<N, BN, 1, tag1<SUBNET>>>;

template <template <int, template <typename> class, int, typename> class block, int N, template <typename> class BN, typename SUBNET>
using residual_down = add_prev2<avg_pool<2, 2, 2, 2, skip1<tag2<block<N, BN, 2, tag1<SUBNET>>>>>>;

template <int N, template <typename> class BN, int stride, typename SUBNET>
using block = BN<con<N, 3, 3, 1, 1, relu<BN<con<N, 3, 3, stride, stride, SUBNET>>>>>;

template <int N, typename SUBNET> using ares = relu<residual<block, N, affine, SUBNET>>;
template <int N, typename SUBNET> using ares_down = relu<residual_down<block, N, affine, SUBNET>>;

template <typename SUBNET> using alevel0 = ares_down<256, SUBNET>;
template <typename SUBNET> using alevel1 = ares<256, ares<256, ares_down<256, SUBNET>>>;
template <typename SUBNET> using alevel2 = ares<128, ares<128, ares_down<128, SUBNET>>>;
template <typename SUBNET> using alevel3 = ares<64, ares<64, ares<64, ares_down<64, SUBNET>>>>;
template <typename SUBNET> using alevel4 = ares<32, ares<32, ares<32, SUBNET>>>;

using anet_type = loss_metric<fc_no_bias<128, avg_pool_everything<
    alevel0<
    alevel1<
    alevel2<
    alevel3<
    alevel4<
    max_pool<3, 3, 2, 2, relu<affine<con<32, 7, 7, 2, 2,
    input_rgb_image_sized<150>
    >>>>>>>>>>>>;
} // namespace

namespace wft {

struct FaceRecognitionCore::Impl {
    dlib::shape_predictor shapePredictor;
    anet_type net;
    bool loaded = false;
    std::mutex mutex;
    dlib::rand rnd;
};

FaceRecognitionCore::FaceRecognitionCore() : impl_(new Impl()) {}
FaceRecognitionCore::~FaceRecognitionCore() = default;

bool FaceRecognitionCore::load(const std::string& spPath, const std::string& netPath, std::string& error) {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    try {
        dlib::deserialize(spPath) >> impl_->shapePredictor;
        dlib::deserialize(netPath) >> impl_->net;
        impl_->loaded = true;
        return true;
    } catch (const std::exception& e) {
        error = e.what();
        impl_->loaded = false;
        return false;
    }
}

bool FaceRecognitionCore::isLoaded() const { return impl_->loaded; }

bool FaceRecognitionCore::encode(const unsigned char* rgb, int width, int height,
                                 long left, long top, long right, long bottom,
                                 int numJitters, float out[kEncodingSize]) {
    if (!impl_->loaded || rgb == nullptr || width <= 0 || height <= 0) return false;
    std::lock_guard<std::mutex> lock(impl_->mutex);
    try {
        dlib::matrix<dlib::rgb_pixel> img(height, width);
        for (int y = 0; y < height; ++y) {
            const unsigned char* row = rgb + static_cast<size_t>(y) * width * 3;
            for (int x = 0; x < width; ++x) {
                img(y, x) = dlib::rgb_pixel(row[x * 3], row[x * 3 + 1], row[x * 3 + 2]);
            }
        }
        const dlib::rectangle rect(left, top, right, bottom);
        const dlib::full_object_detection shape = impl_->shapePredictor(img, rect);
        dlib::matrix<dlib::rgb_pixel> chip;
        dlib::extract_image_chip(img, dlib::get_face_chip_details(shape, 150, 0.25), chip);

        dlib::matrix<float, 0, 1> descriptor;
        if (numJitters <= 1) {
            descriptor = impl_->net(chip);
        } else {
            std::vector<dlib::matrix<dlib::rgb_pixel>> crops;
            for (int i = 0; i < numJitters; ++i) crops.push_back(dlib::jitter_image(chip, impl_->rnd));
            descriptor = dlib::mean(dlib::mat(impl_->net(crops)));
        }
        if (descriptor.size() != kEncodingSize) return false;
        for (int i = 0; i < kEncodingSize; ++i) out[i] = descriptor(i);
        return true;
    } catch (const std::exception&) {
        return false;
    }
}

float FaceRecognitionCore::distance(const float* a, const float* b) {
    float sum = 0;
    for (int i = 0; i < kEncodingSize; ++i) {
        const float d = a[i] - b[i];
        sum += d * d;
    }
    return std::sqrt(sum);
}

} // namespace wft

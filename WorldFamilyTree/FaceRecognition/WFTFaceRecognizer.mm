#import "WFTFaceRecognizer.h"
#include "FaceRecognitionCore.hpp"
#include <vector>

@implementation WFTFaceRecognizer {
    std::unique_ptr<wft::FaceRecognitionCore> _core;
}

+ (WFTFaceRecognizer *)shared {
    static WFTFaceRecognizer *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[WFTFaceRecognizer alloc] init]; });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _core.reset(new wft::FaceRecognitionCore());
        NSBundle *bundle = [NSBundle mainBundle];
        NSString *sp = [bundle pathForResource:@"shape_predictor_5_face_landmarks" ofType:@"dat"];
        NSString *net = [bundle pathForResource:@"dlib_face_recognition_resnet_model_v1" ofType:@"dat"];
        if (sp == nil || net == nil) {
            _loadError = @"face_recognition model files are missing from the app bundle";
        } else {
            std::string error;
            if (_core->load(sp.UTF8String, net.UTF8String, error)) {
                _isAvailable = YES;
            } else {
                _loadError = [NSString stringWithUTF8String:error.c_str()];
            }
        }
    }
    return self;
}

- (nullable NSData *)encodingForImage:(CGImageRef)image faceRect:(CGRect)faceRect jitters:(NSInteger)jitters {
    if (!_isAvailable || image == NULL) return nil;
    const CGFloat imgW = CGImageGetWidth(image);
    const CGFloat imgH = CGImageGetHeight(image);
    if (faceRect.size.width < 8 || faceRect.size.height < 8) return nil;

    // Work on a padded region around the face so large photos stay fast.
    CGRect region = CGRectInset(faceRect, -faceRect.size.width * 0.6, -faceRect.size.height * 0.6);
    region = CGRectIntegral(CGRectIntersection(region, CGRectMake(0, 0, imgW, imgH)));
    if (CGRectIsEmpty(region)) return nil;
    CGImageRef cropped = CGImageCreateWithImageInRect(image, region);
    if (cropped == NULL) return nil;

    // Downscale very large regions; dlib works on a 150x150 chip anyway.
    const CGFloat maxSide = 900;
    const CGFloat scale = MIN(1.0, maxSide / MAX(region.size.width, region.size.height));
    const size_t w = MAX((size_t)1, (size_t)lround(region.size.width * scale));
    const size_t h = MAX((size_t)1, (size_t)lround(region.size.height * scale));

    std::vector<unsigned char> rgba(w * h * 4);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba.data(), w, h, 8, w * 4, space,
                                             kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (ctx == NULL) { CGImageRelease(cropped); return nil; }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cropped);
    CGContextRelease(ctx);
    CGImageRelease(cropped);

    std::vector<unsigned char> rgb(w * h * 3);
    for (size_t i = 0, n = w * h; i < n; ++i) {
        rgb[i * 3] = rgba[i * 4];
        rgb[i * 3 + 1] = rgba[i * 4 + 1];
        rgb[i * 3 + 2] = rgba[i * 4 + 2];
    }

    const long left = lround((faceRect.origin.x - region.origin.x) * scale);
    const long top = lround((faceRect.origin.y - region.origin.y) * scale);
    const long right = lround((CGRectGetMaxX(faceRect) - region.origin.x) * scale);
    const long bottom = lround((CGRectGetMaxY(faceRect) - region.origin.y) * scale);

    float out[wft::FaceRecognitionCore::kEncodingSize];
    if (!_core->encode(rgb.data(), (int)w, (int)h, left, top, right, bottom, (int)MAX(1, jitters), out)) return nil;
    return [NSData dataWithBytes:out length:sizeof(out)];
}

+ (float)distanceBetween:(NSData *)a and:(NSData *)b {
    const size_t need = wft::FaceRecognitionCore::kEncodingSize * sizeof(float);
    if (a.length < need || b.length < need) return INFINITY;
    return wft::FaceRecognitionCore::distance((const float *)a.bytes, (const float *)b.bytes);
}

@end

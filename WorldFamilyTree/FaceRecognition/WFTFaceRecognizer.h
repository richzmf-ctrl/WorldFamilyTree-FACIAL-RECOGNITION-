#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Objective-C bridge to the dlib face_recognition engine (FaceRecognitionCore).
@interface WFTFaceRecognizer : NSObject

@property (class, nonatomic, readonly) WFTFaceRecognizer *shared;

/// YES once both dlib models were loaded from the app bundle.
@property (nonatomic, readonly) BOOL isAvailable;
@property (nonatomic, readonly, nullable) NSString *loadError;

/// 128 Float32 values (512 bytes) describing the face inside `faceRect`
/// (pixel coordinates, top-left origin) of `image`, or nil.
- (nullable NSData *)encodingForImage:(CGImageRef)image faceRect:(CGRect)faceRect jitters:(NSInteger)jitters
    NS_SWIFT_NAME(encoding(image:faceRect:jitters:));

/// Euclidean distance between two encodings (face_recognition.face_distance). <= 0.6 means same person.
+ (float)distanceBetween:(NSData *)a and:(NSData *)b NS_SWIFT_NAME(distance(between:and:));

@end

NS_ASSUME_NONNULL_END

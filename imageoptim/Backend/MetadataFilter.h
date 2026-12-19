//
//  MetadataFilter.h
//  Optimel
//
//  Decides which metadata survives optimisation, and puts it back.
//
//  The optimisers strip everything they can (that's where most of the
//  savings come from), so this runs once on the winning file: it removes any
//  metadata the tools left behind, then re-inserts exactly what the user chose
//  to keep, copied from the original. Pixel data is never touched — segments
//  and chunks are spliced, not re-encoded.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const IOMetadataKeepColorProfileKey; // ICC profiles (default: on)
extern NSString *const IOMetadataKeepCopyrightKey;    // creator, rights, captions, keywords (default: on)
extern NSString *const IOMetadataKeepCameraKey;       // camera, lens, exposure, dates (default: off)
extern NSString *const IOMetadataKeepLocationKey;     // GPS and place names (default: off)

@interface IOMetadataPolicy : NSObject
@property (nonatomic) BOOL keepColorProfile;
@property (nonatomic) BOOL keepCopyright;
@property (nonatomic) BOOL keepCamera;
@property (nonatomic) BOOL keepLocation;

+ (instancetype)policyFromDefaults:(NSUserDefaults *)defaults;
+ (instancetype)keepEverything;
+ (instancetype)stripEverything;

/// Stable number for the "already optimised with these settings" cache.
@property (nonatomic, readonly) NSInteger settingsIdentifier;
@end

/// What a filtering pass did, so callers can report it.
typedef NS_OPTIONS(NSUInteger, IOMetadataChanges) {
    IOMetadataRemovedLocation = 1 << 0,
    IOMetadataRemovedCamera   = 1 << 1,
    IOMetadataRemovedOther    = 1 << 2,
    IOMetadataKeptGainMap     = 1 << 3, // HDR gain map / multi-picture JPEG carried over
};

/// Filters a TIFF-structured Exif block (no "Exif\0\0" prefix). Orientation and
/// resolution are always kept; the embedded thumbnail and maker notes never are.
/// Returns nil when nothing is left.
NSData *_Nullable IOFilterExif(NSData *tiff, IOMetadataPolicy *policy, IOMetadataChanges *_Nullable changes);

/// Filters an XMP packet. Returns the input unchanged if nothing needs removing,
/// nil if nothing is left.
NSData *_Nullable IOFilterXMP(NSData *xmp, IOMetadataPolicy *policy, IOMetadataChanges *_Nullable changes);

/// Filters a JPEG APP13 payload ("Photoshop 3.0\0" + resources), keeping only
/// the IPTC records allowed by the policy. Returns nil when nothing is left.
NSData *_Nullable IOFilterPhotoshopIPTC(NSData *app13, IOMetadataPolicy *policy, IOMetadataChanges *_Nullable changes);

/// Rebuilds `optimized` so its metadata is the policy-filtered metadata of
/// `original`. Returns nil if either file can't be parsed (the caller should
/// then keep `optimized` as is).
NSData *_Nullable IOApplyJPEGMetadata(NSData *optimized, NSData *original, IOMetadataPolicy *policy, IOMetadataChanges *_Nullable changes);
NSData *_Nullable IOApplyPNGMetadata(NSData *optimized, NSData *original, IOMetadataPolicy *policy, IOMetadataChanges *_Nullable changes);

/// YES for PNGs with an acTL chunk (APNG), which most PNG tools would flatten.
BOOL IOPNGIsAnimated(NSData *png);

/// YES if the PNG has a chunk of this type before its image data.
BOOL IOPNGHasChunk(NSData *png, const char *type);

/// Number of colour components in a JPEG's frame header (1 gray, 3 colour,
/// 4 CMYK/YCCK), or 0 if it can't be read.
NSUInteger IOJPEGComponentCount(NSData *jpeg);

/// YES for JPEGs carrying an HDR gain map or other secondary images (MPF,
/// Ultra HDR, Motion Photos).
BOOL IOJPEGHasSecondaryImages(NSData *jpeg);

NS_ASSUME_NONNULL_END

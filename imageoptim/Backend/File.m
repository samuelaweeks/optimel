//
//  File.m
//  ImageOptim
//
//  Created by Kornel on 11/01/2017.
//
//

#import "File.h"
#import "MetadataFilter.h"
#import "TempFile.h"
#import "../log.h"
#import <assert.h>

static uint32_t ReadBE32(const unsigned char *bytes) {
    return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) |
           ((uint32_t)bytes[2] << 8) | (uint32_t)bytes[3];
}

static uint64_t ReadBE64(const unsigned char *bytes) {
    return ((uint64_t)ReadBE32(bytes) << 32) | (uint64_t)ReadBE32(bytes + 4);
}

/* Locates the major brand and the compatible-brands list of an ISO-BMFF ftyp
   box, which is how AVIF files identify themselves. Returns NO for anything
   that is not a well-formed ftyp box. */
static BOOL ParseFtypBox(const unsigned char *bytes, NSUInteger length,
                         NSUInteger *majorBrandOffset,
                         NSUInteger *compatibleBrandsOffset,
                         NSUInteger *compatibleBrandsLength) {
    const unsigned char ftypmagic[] = {'f','t','y','p'};
    if (!bytes || length < 16 || memcmp(bytes + 4, ftypmagic, sizeof(ftypmagic)) != 0) {
        return NO;
    }

    uint64_t boxSize = ReadBE32(bytes);
    NSUInteger headerSize = 8;

    if (boxSize == 1) {
        if (length < 24) {
            return NO;
        }
        boxSize = ReadBE64(bytes + 8);
        headerSize = 16;
    } else if (boxSize == 0) {
        boxSize = length;
    }

    if (boxSize > length) {
        boxSize = length;
    }
    /* major brand + minor version follow the header */
    if (boxSize < headerSize + 8) {
        return NO;
    }

    *majorBrandOffset = headerSize;
    *compatibleBrandsOffset = headerSize + 8;
    *compatibleBrandsLength = (NSUInteger)boxSize - (headerSize + 8);
    return YES;
}

@implementation File

- (nullable instancetype)initWithType:(enum IOFileType)type size:(NSUInteger)size fromPath:(NSURL *)aPath {
    if (!size) {
        return nil;
    }

    if ((self = [super init])) {
        _path = aPath;
        _byteSize = size;
        fileType = type;
    }
    return self;
}

/// A WebP file is a RIFF container. Only a still, losslessly-compressed image
/// (a VP8L chunk) can be recompressed without losing quality: there is just one
/// WebP encoder, so re-encoding a lossy VP8 bitstream would degrade it, and an
/// animation (ANIM) can't be handled by cwebp at all. Both are rejected here.
///
/// A plain lossless file has VP8L right after the header, but a file with an
/// alpha channel, ICC profile or EXIF is wrapped in an extended (VP8X) header,
/// so the chunks have to be walked to find out.
static BOOL IsLosslessWebP(NSData *fileData) {
    const NSUInteger length = fileData.length;
    if (length < 12) {
        return NO;
    }

    unsigned char header[12];
    [fileData getBytes:header length:sizeof(header)];

    if (0 != memcmp(header, "RIFF", 4) || 0 != memcmp(header + 8, "WEBP", 4)) {
        return NO;
    }

    // Walk the chunk list. A plain lossless file has VP8L first; one with an
    // alpha channel, ICC profile or EXIF starts with an extended VP8X header
    // and VP8L follows further in. Chunks are an 8-byte header plus a payload
    // padded to an even length. The iteration cap bounds the work a malformed
    // file full of tiny chunks could cause.
    NSUInteger offset = 12;
    for (int i = 0; i < 64 && offset + 8 <= length; i++) {
        unsigned char chunk[8];
        [fileData getBytes:chunk range:NSMakeRange(offset, sizeof(chunk))];

        if (0 == memcmp(chunk, "VP8L", 4)) {
            return YES;
        }
        if (0 == memcmp(chunk, "VP8 ", 4) || 0 == memcmp(chunk, "ANIM", 4)) {
            return NO;
        }

        const uint32_t payload = (uint32_t)chunk[4] | ((uint32_t)chunk[5] << 8) |
                                 ((uint32_t)chunk[6] << 16) | ((uint32_t)chunk[7] << 24);
        const NSUInteger step = 8 + (NSUInteger)payload + (payload & 1);
        if (step <= 8 || step > length - offset) {
            return NO; // truncated or malformed
        }
        offset += step;
    }
    return NO;
}

-(instancetype)initWithData:(NSData *)fileData fromPath:(NSURL *)aPath {
    const unsigned char pngheader[] = {0x89,0x50,0x4e,0x47,0x0d,0x0a};
    const unsigned char jpegheader[] = {0xff,0xd8,0xff};
    const unsigned char gifheader[] = {0x47,0x49,0x46,0x38};
    const unsigned char svgheader[] = {'<','s','v','g'};
    const unsigned char jxlheader[] = {0xff,0x0a};
    const unsigned char jxlcontainer[] = {0x00,0x00,0x00,0x0c,'J','X','L',' ',0x0d,0x0a,0x87,0x0a};
    char fileHeaderBytes[6];

    if (!fileData || fileData.length < sizeof(fileHeaderBytes)) {
        return nil;
    }

    [fileData getBytes:fileHeaderBytes length:sizeof(fileHeaderBytes)];

    enum IOFileType type = 0;
    BOOL animated = NO;

    if (0 == memcmp(fileHeaderBytes, pngheader, sizeof(pngheader))) {
        type = FILETYPE_PNG;
        animated = IOPNGIsAnimated(fileData);
    } else if (0 == memcmp(fileHeaderBytes, jpegheader, sizeof(jpegheader))) {
        type = FILETYPE_JPEG;
    } else if (0 == memcmp(fileHeaderBytes, gifheader, sizeof(gifheader))) {
        type = FILETYPE_GIF;
    } else if (0 == memcmp(fileHeaderBytes, svgheader, sizeof(svgheader)) || [aPath.pathExtension isEqualToString:@"svg"]) {
        type = FILETYPE_SVG;
    } else if (0 == memcmp(fileHeaderBytes, jxlheader, sizeof(jxlheader)) ||
               (fileData.length >= sizeof(jxlcontainer) &&
                0 == memcmp(fileData.bytes, jxlcontainer, sizeof(jxlcontainer)))) {
        /* Bare codestream starts ff 0a; the ISO-BMFF container starts with a
           12-byte "JXL " signature box. */
        type = FILETYPE_JXL;
    } else if (IsLosslessWebP(fileData)) {
        type = FILETYPE_WEBP_LOSSLESS;
    } else {
        /* AVIF advertises itself either as the major brand or somewhere in the
           compatible-brands list. "avis" marks an animated sequence, which
           avifenc cannot re-encode, so it is tracked separately. */
        const unsigned char avifbrand[] = {'a','v','i','f'};
        const unsigned char avisbrand[] = {'a','v','i','s'};
        const unsigned char *fileBytes = fileData.bytes;
        NSUInteger majorBrandOffset = 0;
        NSUInteger compatibleBrandsOffset = 0;
        NSUInteger compatibleBrandsLength = 0;
        BOOL hasAvifBrand = NO;
        BOOL hasAvisBrand = NO;

        if (ParseFtypBox(fileBytes, fileData.length, &majorBrandOffset, &compatibleBrandsOffset, &compatibleBrandsLength)) {
            if (0 == memcmp(fileBytes + majorBrandOffset, avifbrand, sizeof(avifbrand))) {
                hasAvifBrand = YES;
            } else if (0 == memcmp(fileBytes + majorBrandOffset, avisbrand, sizeof(avisbrand))) {
                hasAvisBrand = YES;
            }

            NSUInteger compatibleEnd = compatibleBrandsOffset + compatibleBrandsLength;
            for (NSUInteger offset = compatibleBrandsOffset; offset + 4 <= compatibleEnd; offset += 4) {
                if (0 == memcmp(fileBytes + offset, avifbrand, sizeof(avifbrand))) {
                    hasAvifBrand = YES;
                } else if (0 == memcmp(fileBytes + offset, avisbrand, sizeof(avisbrand))) {
                    hasAvisBrand = YES;
                }
            }
        }

        if (hasAvifBrand || hasAvisBrand) {
            type = FILETYPE_AVIF;
            animated = hasAvisBrand;
        }
    }

    File *result = [self initWithType:type size:fileData.length fromPath:aPath];
    if (result) {
        result->isAnimated = animated;
    }
    return result;
}

- (nullable File *)copyOfPath:(NSURL *)path {
    return [[File alloc] initWithType:fileType size:[File byteSize:path] fromPath:path];
}

- (nullable File *)copyOfPath:(NSURL *)path size:(NSUInteger)s {
    return [[File alloc] initWithType:fileType size:s fromPath:path];
}

- (nullable TempFile *)tempCopyOfPath:(NSURL *)path {
    return [[TempFile alloc] initWithType:fileType size:[File byteSize:path] fromPath:path];
}

- (nullable TempFile *)tempCopyOfPath:(NSURL *)path size:(NSUInteger)s {
    if (!s) {
        return nil;
    }

    if (s != [File byteSize:path]) {
        NSLog(@"Expected size %d, but file is actually %d", (int)s, (int)[File byteSize:path]);
        return nil;
    }
    return [[TempFile alloc] initWithType:fileType size:s fromPath:path];
}

- (BOOL)isLarge {
    if (fileType == FILETYPE_PNG) {
        return _byteSize > 250 * 1024;
    }
    return _byteSize > 1 * 1024 * 1024;
}

- (BOOL)isSmall {
    if (fileType == FILETYPE_PNG) {
        return _byteSize < 2048;
    }
    return _byteSize < 10 * 1024;
}

+ (NSInteger)byteSize:(NSURL *)afile {
    NSNumber *value = nil;
    NSError *err = nil;
    if ([afile getResourceValue:&value forKey:NSURLFileSizeKey error:&err] && value) {
        return [value integerValue];
    }
    IOWarn("Could not stat %@: %@", afile.path, err);
    return 0;
}

- (nullable NSString *)mimeType {
    switch (fileType) {
        case FILETYPE_PNG: return @"image/png";
        case FILETYPE_JPEG: return @"image/jpeg";
        case FILETYPE_GIF: return @"image/gif";
        case FILETYPE_SVG: return @"image/svg";
        case FILETYPE_AVIF: return @"image/avif";
        case FILETYPE_JXL: return @"image/jxl";
        case FILETYPE_WEBP_LOSSLESS: return @"image/webp";
        default:
            return nil;
    }
}

@end

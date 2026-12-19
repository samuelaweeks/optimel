//
//  MetadataFilter.m
//  Optimel
//

#import "MetadataFilter.h"
#import <ImageIO/ImageIO.h>

NSString *const IOMetadataKeepColorProfileKey = @"MetadataKeepColorProfile";
NSString *const IOMetadataKeepCopyrightKey = @"MetadataKeepCopyright";
NSString *const IOMetadataKeepCameraKey = @"MetadataKeepCamera";
NSString *const IOMetadataKeepLocationKey = @"MetadataKeepLocation";

static BOOL IOBoolDefault(NSUserDefaults *d, NSString *key, BOOL fallback) {
    id v = [d objectForKey:key];
    return v ? [v boolValue] : fallback;
}

@implementation IOMetadataPolicy

+ (instancetype)policyFromDefaults:(NSUserDefaults *)defaults {
    IOMetadataPolicy *p = [self new];
    p.keepColorProfile = IOBoolDefault(defaults, IOMetadataKeepColorProfileKey, YES);
    p.keepCopyright = IOBoolDefault(defaults, IOMetadataKeepCopyrightKey, YES);
    p.keepCamera = IOBoolDefault(defaults, IOMetadataKeepCameraKey, NO);
    p.keepLocation = IOBoolDefault(defaults, IOMetadataKeepLocationKey, NO);
    return p;
}

+ (instancetype)keepEverything {
    IOMetadataPolicy *p = [self new];
    p.keepColorProfile = p.keepCopyright = p.keepCamera = p.keepLocation = YES;
    return p;
}

+ (instancetype)stripEverything {
    return [self new];
}

- (NSInteger)settingsIdentifier {
    return 16 | (_keepColorProfile ? 1 : 0) | (_keepCopyright ? 2 : 0) | (_keepCamera ? 4 : 0) | (_keepLocation ? 8 : 0);
}

@end

#pragma mark - Byte helpers

static inline uint16_t IOBE16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static inline uint32_t IOBE32(const uint8_t *p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }

static void IOAppendBE16(NSMutableData *d, uint16_t v) {
    uint8_t b[2] = {(uint8_t)(v >> 8), (uint8_t)v};
    [d appendBytes:b length:2];
}

static void IOAppendBE32(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = {(uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v};
    [d appendBytes:b length:4];
}

static BOOL IOHasPrefix(const uint8_t *p, NSUInteger len, const char *prefix, NSUInteger prefixLen) {
    return len >= prefixLen && 0 == memcmp(p, prefix, prefixLen);
}

#pragma mark - TIFF / Exif

typedef struct {
    const uint8_t *b;
    NSUInteger len;
    BOOL le;
} IOTIFF;

static BOOL IOTIFF16(const IOTIFF *t, NSUInteger off, uint16_t *v) {
    if (off + 2 > t->len || off + 2 < off) return NO;
    const uint8_t *p = t->b + off;
    *v = t->le ? (uint16_t)(p[0] | (p[1] << 8)) : IOBE16(p);
    return YES;
}

static BOOL IOTIFF32(const IOTIFF *t, NSUInteger off, uint32_t *v) {
    if (off + 4 > t->len || off + 4 < off) return NO;
    const uint8_t *p = t->b + off;
    *v = t->le ? ((uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24)) : IOBE32(p);
    return YES;
}

static void IOTIFFPut16(NSMutableData *d, uint16_t v, BOOL le) {
    uint8_t b[2];
    if (le) { b[0] = (uint8_t)v; b[1] = (uint8_t)(v >> 8); }
    else { b[0] = (uint8_t)(v >> 8); b[1] = (uint8_t)v; }
    [d appendBytes:b length:2];
}

static void IOTIFFPut32(NSMutableData *d, uint32_t v, BOOL le) {
    uint8_t b[4];
    if (le) { b[0] = (uint8_t)v; b[1] = (uint8_t)(v >> 8); b[2] = (uint8_t)(v >> 16); b[3] = (uint8_t)(v >> 24); }
    else { b[0] = (uint8_t)(v >> 24); b[1] = (uint8_t)(v >> 16); b[2] = (uint8_t)(v >> 8); b[3] = (uint8_t)v; }
    [d appendBytes:b length:4];
}

static NSUInteger IOTIFFTypeSize(uint16_t type) {
    static const uint8_t sizes[] = {0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4};
    return type < sizeof(sizes) ? sizes[type] : 0;
}

@interface IOTIFFEntry : NSObject
@property (nonatomic) uint16_t tag;
@property (nonatomic) uint16_t type;
@property (nonatomic) uint32_t count;
@property (nonatomic, copy) NSData *value; // exactly typeSize * count bytes, in the file's byte order
@end

@implementation IOTIFFEntry
@end

static NSArray<IOTIFFEntry *> *_Nullable IOTIFFReadIFD(const IOTIFF *t, uint32_t off, uint32_t *_Nullable next) {
    uint16_t n;
    if (!off || !IOTIFF16(t, off, &n)) return nil;
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:n];
    for (NSUInteger i = 0; i < n; i++) {
        NSUInteger e = off + 2 + 12 * i;
        uint16_t tag, type;
        uint32_t count;
        if (!IOTIFF16(t, e, &tag) || !IOTIFF16(t, e + 2, &type) || !IOTIFF32(t, e + 4, &count)) return nil;
        NSUInteger unit = IOTIFFTypeSize(type);
        if (!unit || count > (1u << 26)) continue; // unknown or absurd: drop the entry, keep the rest
        NSUInteger size = unit * count;
        NSUInteger at = e + 8;
        if (size > 4) {
            uint32_t valueOffset;
            if (!IOTIFF32(t, e + 8, &valueOffset)) return nil;
            at = valueOffset;
        }
        if (at + size > t->len || at + size < at) continue;
        IOTIFFEntry *entry = [IOTIFFEntry new];
        entry.tag = tag;
        entry.type = type;
        entry.count = count;
        entry.value = [NSData dataWithBytes:t->b + at length:size];
        [entries addObject:entry];
    }
    if (next) {
        uint32_t nextOffset = 0;
        IOTIFF32(t, off + 2 + 12 * (NSUInteger)n, &nextOffset);
        *next = nextOffset;
    }
    return entries;
}

static NSUInteger IOTIFFIFDSize(NSArray<IOTIFFEntry *> *entries) {
    NSUInteger size = 2 + 12 * entries.count + 4;
    for (IOTIFFEntry *e in entries) {
        if (e.value.length > 4) size += e.value.length + (e.value.length & 1);
    }
    return size;
}

static void IOTIFFWriteIFD(NSMutableData *out, NSArray<IOTIFFEntry *> *entries, BOOL le) {
    NSUInteger at = out.length;
    NSUInteger dataAt = at + 2 + 12 * entries.count + 4;
    IOTIFFPut16(out, (uint16_t)entries.count, le);
    for (IOTIFFEntry *e in entries) {
        IOTIFFPut16(out, e.tag, le);
        IOTIFFPut16(out, e.type, le);
        IOTIFFPut32(out, e.count, le);
        if (e.value.length <= 4) {
            uint8_t inlineValue[4] = {0};
            memcpy(inlineValue, e.value.bytes, e.value.length);
            [out appendBytes:inlineValue length:4];
        } else {
            IOTIFFPut32(out, (uint32_t)dataAt, le);
            dataAt += e.value.length + (e.value.length & 1);
        }
    }
    IOTIFFPut32(out, 0, le); // no next IFD: the thumbnail IFD is never carried over
    for (IOTIFFEntry *e in entries) {
        if (e.value.length > 4) {
            [out appendData:e.value];
            if (e.value.length & 1) [out appendBytes:"" length:1];
        }
    }
}

static IOTIFFEntry *IOTIFFPointer(uint16_t tag, uint32_t offset, BOOL le) {
    IOTIFFEntry *e = [IOTIFFEntry new];
    e.tag = tag;
    e.type = 4; // LONG
    e.count = 1;
    NSMutableData *v = [NSMutableData data];
    IOTIFFPut32(v, offset, le);
    e.value = v;
    return e;
}

enum {
    IOTagExifIFD = 0x8769,
    IOTagGPSIFD = 0x8825,
    IOTagInteropIFD = 0xA005,
    IOTagExifVersion = 0x9000,
};

NSData *IOFilterExif(NSData *tiff, IOMetadataPolicy *policy, IOMetadataChanges *changes) {
    IOMetadataChanges localChanges = 0;
    IOTIFF t = {tiff.bytes, tiff.length, NO};
    if (t.len < 8) return nil;
    if (t.b[0] == 'I' && t.b[1] == 'I') t.le = YES;
    else if (!(t.b[0] == 'M' && t.b[1] == 'M')) return nil;
    uint16_t magic;
    uint32_t ifd0Offset, nextIFD = 0;
    if (!IOTIFF16(&t, 2, &magic) || magic != 42 || !IOTIFF32(&t, 4, &ifd0Offset)) return nil;

    NSArray<IOTIFFEntry *> *ifd0 = IOTIFFReadIFD(&t, ifd0Offset, &nextIFD);
    if (!ifd0) return nil;
    if (nextIFD) localChanges |= IOMetadataRemovedOther; // thumbnail

    NSArray<IOTIFFEntry *> *exifIFD = @[], *gpsIFD = @[];
    for (IOTIFFEntry *e in ifd0) {
        if ((e.tag == IOTagExifIFD || e.tag == IOTagGPSIFD) && e.value.length == 4) {
            uint32_t sub;
            IOTIFF pointer = {e.value.bytes, 4, t.le};
            IOTIFF32(&pointer, 0, &sub);
            if (sub == ifd0Offset) continue; // loops are malformed; ignore
            NSArray *entries = IOTIFFReadIFD(&t, sub, NULL) ?: @[];
            if (e.tag == IOTagExifIFD) exifIFD = entries;
            else gpsIFD = entries;
        }
    }

    NSMutableArray<IOTIFFEntry *> *keep0 = [NSMutableArray new], *keepExif = [NSMutableArray new];
    for (IOTIFFEntry *e in ifd0) {
        switch (e.tag) {
            case 0x0112: case 0x011A: case 0x011B: case 0x0128: // orientation, resolution
                [keep0 addObject:e];
                break;
            case 0x010E: case 0x013B: case 0x8298: // description, artist, copyright
            case 0x9C9B: case 0x9C9C: case 0x9C9D: case 0x9C9E: case 0x9C9F: // Windows title/comment/author/keywords/subject
                if (policy.keepCopyright) [keep0 addObject:e];
                else localChanges |= IOMetadataRemovedOther;
                break;
            case 0x010F: case 0x0110: case 0x0131: case 0x0132: // make, model, software, date
                if (policy.keepCamera) [keep0 addObject:e];
                else localChanges |= IOMetadataRemovedCamera;
                break;
            case IOTagExifIFD: case IOTagGPSIFD:
                break; // rebuilt below
            default:
                localChanges |= IOMetadataRemovedOther;
                break;
        }
    }

    IOTIFFEntry *exifVersion = nil;
    for (IOTIFFEntry *e in exifIFD) {
        switch (e.tag) {
            case IOTagExifVersion:
                exifVersion = e;
                break;
            case 0xA001: // colour space
                if (policy.keepColorProfile) [keepExif addObject:e];
                break;
            case 0x9286: // user comment
                if (policy.keepCopyright) [keepExif addObject:e];
                else localChanges |= IOMetadataRemovedOther;
                break;
            case 0x927C: // maker note: proprietary, with offsets that break when moved
            case IOTagInteropIFD: case IOTagExifIFD: case IOTagGPSIFD:
            case 0xA420: case 0xA430: case 0xA431: case 0xA435: // unique ID, owner name, body and lens serial numbers
                localChanges |= IOMetadataRemovedCamera;
                break;
            default:
                if (policy.keepCamera) [keepExif addObject:e];
                else localChanges |= IOMetadataRemovedCamera;
                break;
        }
    }
    if (keepExif.count && exifVersion) {
        [keepExif addObject:exifVersion];
    }

    NSArray<IOTIFFEntry *> *keepGPS = policy.keepLocation ? gpsIFD : @[];
    if (gpsIFD.count && !policy.keepLocation) localChanges |= IOMetadataRemovedLocation;

    if (changes) *changes |= localChanges;
    if (!keep0.count && !keepExif.count && !keepGPS.count) return nil;

    NSSortDescriptor *byTag = [NSSortDescriptor sortDescriptorWithKey:@"tag" ascending:YES];
    BOOL le = t.le;

    // IFD0 holds the pointers, so its size is known before the offsets are.
    NSMutableArray<IOTIFFEntry *> *ifd0Out = [keep0 mutableCopy];
    IOTIFFEntry *exifPointer = keepExif.count ? IOTIFFPointer(IOTagExifIFD, 0, le) : nil;
    IOTIFFEntry *gpsPointer = keepGPS.count ? IOTIFFPointer(IOTagGPSIFD, 0, le) : nil;
    if (exifPointer) [ifd0Out addObject:exifPointer];
    if (gpsPointer) [ifd0Out addObject:gpsPointer];
    [ifd0Out sortUsingDescriptors:@[byTag]];
    [keepExif sortUsingDescriptors:@[byTag]];

    NSUInteger exifAt = 8 + IOTIFFIFDSize(ifd0Out);
    NSUInteger gpsAt = exifAt + (keepExif.count ? IOTIFFIFDSize(keepExif) : 0);
    if (exifPointer) exifPointer.value = IOTIFFPointer(0, (uint32_t)exifAt, le).value;
    if (gpsPointer) gpsPointer.value = IOTIFFPointer(0, (uint32_t)gpsAt, le).value;

    NSMutableData *out = [NSMutableData dataWithCapacity:gpsAt + 256];
    [out appendBytes:(le ? "II" : "MM") length:2];
    IOTIFFPut16(out, 42, le);
    IOTIFFPut32(out, 8, le);
    IOTIFFWriteIFD(out, ifd0Out, le);
    if (keepExif.count) IOTIFFWriteIFD(out, keepExif, le);
    if (keepGPS.count) IOTIFFWriteIFD(out, keepGPS, le);
    return out;
}

#pragma mark - XMP

typedef NS_ENUM(NSInteger, IOMetadataGroup) {
    IOMetadataGroupDrop,
    IOMetadataGroupAlways,
    IOMetadataGroupCopyright,
    IOMetadataGroupCamera,
    IOMetadataGroupLocation,
    IOMetadataGroupIgnore, // synthetic ImageIO bookkeeping, never written
};

static IOMetadataGroup IOXMPGroup(NSString *ns, NSString *name) {
    static NSDictionary<NSString *, NSNumber *> *wholeNamespaces;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        wholeNamespaces = @{
            // Needed to display the image correctly: HDR gain maps, Motion
            // Photos, panoramas.
            @"http://ns.adobe.com/hdr-gain-map/1.0/": @(IOMetadataGroupAlways),
            @"http://ns.google.com/photos/1.0/container/": @(IOMetadataGroupAlways),
            @"http://ns.google.com/photos/1.0/container/item/": @(IOMetadataGroupAlways),
            @"http://ns.google.com/photos/1.0/camera/": @(IOMetadataGroupAlways),
            @"http://ns.google.com/photos/1.0/panorama/": @(IOMetadataGroupAlways),
            @"http://ns.apple.com/pixeldatainfo/1.0/": @(IOMetadataGroupAlways),
            @"http://ns.apple.com/HDRGainMap/1.0/": @(IOMetadataGroupAlways),
            @"http://purl.org/dc/elements/1.1/": @(IOMetadataGroupCopyright),
            @"http://ns.adobe.com/xap/1.0/rights/": @(IOMetadataGroupCopyright),
            @"http://ns.useplus.org/ldf/xmp/1.0/": @(IOMetadataGroupCopyright),
        };
    });
    NSNumber *whole = wholeNamespaces[ns];
    if (whole) {
        if ([ns isEqualToString:@"http://purl.org/dc/elements/1.1/"] && [name isEqualToString:@"format"]) {
            return IOMetadataGroupDrop; // the MIME type: redundant
        }
        return (IOMetadataGroup)whole.integerValue;
    }

    if ([ns hasPrefix:@"http://ns.apple.com/ImageIO/"]) {
        return IOMetadataGroupIgnore;
    }
    if ([ns isEqualToString:@"http://ns.adobe.com/exif/1.0/"]) {
        return [name hasPrefix:@"GPS"] ? IOMetadataGroupLocation : IOMetadataGroupCamera;
    }
    if ([ns isEqualToString:@"http://cipa.jp/exif/1.0/"] || [ns isEqualToString:@"http://ns.adobe.com/exif/1.0/aux/"]) {
        static NSSet *identifying;
        static dispatch_once_t onceIdentifying;
        dispatch_once(&onceIdentifying, ^{
            identifying = [NSSet setWithObjects:@"BodySerialNumber", @"LensSerialNumber", @"CameraOwnerName",
                                                @"ImageUniqueID", @"SerialNumber", @"OwnerName", @"ImageNumber", nil];
        });
        return [identifying containsObject:name] ? IOMetadataGroupDrop : IOMetadataGroupCamera;
    }
    if ([ns isEqualToString:@"http://ns.adobe.com/tiff/1.0/"]) {
        if ([@[@"Orientation", @"XResolution", @"YResolution", @"ResolutionUnit"] containsObject:name]) return IOMetadataGroupAlways;
        if ([@[@"Make", @"Model", @"Software", @"DateTime"] containsObject:name]) return IOMetadataGroupCamera;
        if ([@[@"ImageDescription", @"Artist", @"Copyright"] containsObject:name]) return IOMetadataGroupCopyright;
        return IOMetadataGroupDrop;
    }
    if ([ns isEqualToString:@"http://ns.adobe.com/xap/1.0/"]) {
        if ([@[@"Rating", @"Label"] containsObject:name]) return IOMetadataGroupCopyright;
        if ([@[@"CreateDate", @"ModifyDate", @"MetadataDate", @"CreatorTool"] containsObject:name]) return IOMetadataGroupCamera;
        return IOMetadataGroupDrop; // thumbnails, identifiers
    }
    if ([ns isEqualToString:@"http://ns.adobe.com/photoshop/1.0/"]) {
        if ([@[@"City", @"State", @"Country"] containsObject:name]) return IOMetadataGroupLocation;
        if ([name isEqualToString:@"DateCreated"]) return IOMetadataGroupCamera;
        if ([@[@"Credit", @"Source", @"AuthorsPosition", @"CaptionWriter", @"Headline", @"Instructions",
               @"TransmissionReference", @"Category", @"SupplementalCategories", @"Urgency"] containsObject:name]) {
            return IOMetadataGroupCopyright;
        }
        return IOMetadataGroupDrop; // document ancestors, history, text layers, ICC name
    }
    if ([ns isEqualToString:@"http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/"]) {
        return [@[@"Location", @"CountryCode"] containsObject:name] ? IOMetadataGroupLocation : IOMetadataGroupCopyright;
    }
    if ([ns hasPrefix:@"http://iptc.org/std/Iptc4xmpExt/"]) {
        return [@[@"LocationCreated", @"LocationShown"] containsObject:name] ? IOMetadataGroupLocation : IOMetadataGroupCopyright;
    }
    if ([ns isEqualToString:@"http://ns.adobe.com/lightroom/1.0/"] && [name isEqualToString:@"hierarchicalSubject"]) {
        return IOMetadataGroupCopyright;
    }
    // Edit history, document IDs, Camera Raw settings, app-private data.
    return IOMetadataGroupDrop;
}

static BOOL IOPolicyKeepsGroup(IOMetadataPolicy *policy, IOMetadataGroup group) {
    switch (group) {
        case IOMetadataGroupAlways: return YES;
        case IOMetadataGroupCopyright: return policy.keepCopyright;
        case IOMetadataGroupCamera: return policy.keepCamera;
        case IOMetadataGroupLocation: return policy.keepLocation;
        default: return NO;
    }
}

NSData *IOFilterXMP(NSData *xmp, IOMetadataPolicy *policy, IOMetadataChanges *changes) {
    CGImageMetadataRef parsed = CGImageMetadataCreateFromXMPData((__bridge CFDataRef)xmp);
    if (!parsed) {
        if (changes) *changes |= IOMetadataRemovedOther;
        return nil;
    }
    __block NSMutableArray<NSString *> *drop = [NSMutableArray new];
    __block NSUInteger kept = 0;
    __block IOMetadataChanges localChanges = 0;
    CGImageMetadataEnumerateTagsUsingBlock(parsed, NULL, NULL, ^bool(CFStringRef path, CGImageMetadataTagRef tag) {
        NSString *ns = CFBridgingRelease(CGImageMetadataTagCopyNamespace(tag)) ?: @"";
        NSString *name = CFBridgingRelease(CGImageMetadataTagCopyName(tag)) ?: @"";
        IOMetadataGroup group = IOXMPGroup(ns, name);
        if (group == IOMetadataGroupIgnore) return true;
        if (IOPolicyKeepsGroup(policy, group)) {
            kept++;
        } else {
            [drop addObject:(__bridge NSString *)path];
            localChanges |= group == IOMetadataGroupLocation ? IOMetadataRemovedLocation
                          : group == IOMetadataGroupCamera   ? IOMetadataRemovedCamera
                                                             : IOMetadataRemovedOther;
        }
        return true;
    });
    if (changes) *changes |= localChanges;

    if (!drop.count) {
        CFRelease(parsed);
        return xmp; // untouched: avoids re-serialising
    }
    if (!kept) {
        CFRelease(parsed);
        return nil;
    }

    CGMutableImageMetadataRef filtered = CGImageMetadataCreateMutableCopy(parsed);
    CFRelease(parsed);
    for (NSString *path in drop) {
        CGImageMetadataRemoveTagWithPath(filtered, NULL, (__bridge CFStringRef)path);
    }
    NSData *serialized = CFBridgingRelease(CGImageMetadataCreateXMPData(filtered, NULL));
    CFRelease(filtered);
    if (!serialized) return nil;

    // ImageIO pretty-prints; whitespace between elements carries no meaning.
    NSString *text = [[NSString alloc] initWithData:serialized encoding:NSUTF8StringEncoding];
    if (!text) return serialized;
    NSRegularExpression *between = [NSRegularExpression regularExpressionWithPattern:@">\\s+<" options:0 error:nil];
    text = [between stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"><"];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

#pragma mark - IPTC (Photoshop APP13)

static const char kPhotoshopSignature[] = "Photoshop 3.0"; // followed by its NUL

NSData *IOFilterPhotoshopIPTC(NSData *app13, IOMetadataPolicy *policy, IOMetadataChanges *changes) {
    const uint8_t *b = app13.bytes;
    NSUInteger len = app13.length;
    NSUInteger i = sizeof(kPhotoshopSignature);
    if (!IOHasPrefix(b, len, kPhotoshopSignature, sizeof(kPhotoshopSignature))) return nil;

    IOMetadataChanges localChanges = 0;
    NSRange iptc = NSMakeRange(NSNotFound, 0);
    while (i + 12 <= len) {
        if (memcmp(b + i, "8BIM", 4) != 0) break;
        uint16_t resourceID = IOBE16(b + i + 4);
        NSUInteger nameTotal = (1 + (NSUInteger)b[i + 6] + 1) & ~(NSUInteger)1;
        NSUInteger sizeAt = i + 6 + nameTotal;
        if (sizeAt + 4 > len) break;
        NSUInteger size = IOBE32(b + sizeAt);
        NSUInteger dataAt = sizeAt + 4;
        if (dataAt + size > len || dataAt + size < dataAt) break;
        if (resourceID == 0x0404) {
            iptc = NSMakeRange(dataAt, size);
        } else {
            localChanges |= IOMetadataRemovedOther; // thumbnails, slices, print settings, digests
        }
        i = dataAt + size + (size & 1);
    }
    if (iptc.location == NSNotFound) {
        if (changes) *changes |= localChanges;
        return nil;
    }

    NSMutableData *records = [NSMutableData new];
    BOOL keptContent = NO;
    NSUInteger j = iptc.location, end = NSMaxRange(iptc);
    while (j + 5 <= end && b[j] == 0x1C) {
        uint8_t record = b[j + 1], dataset = b[j + 2];
        NSUInteger header = 5;
        NSUInteger length = IOBE16(b + j + 3);
        if (length & 0x8000) { // extended length
            NSUInteger n = length & 0x7FFF;
            if (n > 4 || j + 5 + n > end) break;
            length = 0;
            for (NSUInteger k = 0; k < n; k++) length = (length << 8) | b[j + 5 + k];
            header += n;
        }
        if (j + header + length > end) break;

        IOMetadataGroup group = IOMetadataGroupDrop;
        if (record == 1) {
            group = dataset == 90 ? IOMetadataGroupAlways : IOMetadataGroupDrop; // character set
        } else if (record == 2) {
            switch (dataset) {
                case 0: group = IOMetadataGroupAlways; break; // record version
                case 4: case 5: case 10: case 12: case 15: case 20: case 25: case 40: case 80: case 85:
                case 103: case 105: case 110: case 115: case 116: case 118: case 120: case 122:
                    group = IOMetadataGroupCopyright; break;
                case 26: case 27: case 90: case 92: case 95: case 100: case 101:
                    group = IOMetadataGroupLocation; break;
                case 55: case 60: case 62: case 63:
                    group = IOMetadataGroupCamera; break;
                default: break;
            }
        }
        if (IOPolicyKeepsGroup(policy, group)) {
            [records appendBytes:b + j length:header + length];
            if (group != IOMetadataGroupAlways) keptContent = YES;
        } else {
            localChanges |= group == IOMetadataGroupLocation ? IOMetadataRemovedLocation
                          : group == IOMetadataGroupCamera   ? IOMetadataRemovedCamera
                                                             : IOMetadataRemovedOther;
        }
        j += header + length;
    }
    if (changes) *changes |= localChanges;
    if (!keptContent) return nil;

    NSMutableData *out = [NSMutableData dataWithBytes:kPhotoshopSignature length:sizeof(kPhotoshopSignature)];
    [out appendBytes:"8BIM\x04\x04\0\0" length:8]; // IPTC resource, empty name
    IOAppendBE32(out, (uint32_t)records.length);
    [out appendData:records];
    if (records.length & 1) [out appendBytes:"" length:1];
    return out;
}

#pragma mark - JPEG

typedef struct {
    uint8_t marker;
    NSUInteger start;         // offset of the 0xFF
    NSUInteger length;        // whole segment, marker included
    NSUInteger payload;       // after the length field
    NSUInteger payloadLength;
} IOJPEGSegment;

/// Header segments up to the first SOS, and where the SOS starts.
static BOOL IOJPEGParse(NSData *data, NSMutableArray<NSValue *> *segments, NSUInteger *sosStart) {
    const uint8_t *b = data.bytes;
    NSUInteger len = data.length;
    if (len < 4 || b[0] != 0xFF || b[1] != 0xD8) return NO;
    NSUInteger i = 2;
    while (i + 4 <= len) {
        if (b[i] != 0xFF) return NO;
        if (b[i + 1] == 0xFF) { i++; continue; } // fill byte
        uint8_t m = b[i + 1];
        if (m == 0xDA) {
            *sosStart = i;
            return YES;
        }
        if (m == 0xD9) return NO;
        if ((m >= 0xD0 && m <= 0xD7) || m == 0x01) { i += 2; continue; }
        NSUInteger L = IOBE16(b + i + 2);
        if (L < 2 || i + 2 + L > len) return NO;
        IOJPEGSegment s = {m, i, 2 + L, i + 4, L - 2};
        [segments addObject:[NSValue valueWithBytes:&s objCType:@encode(IOJPEGSegment)]];
        i += 2 + L;
    }
    return NO;
}

/// Offset just past the primary image's EOI (or the end of the data).
static NSUInteger IOJPEGImageEnd(NSData *data, NSUInteger sosStart) {
    const uint8_t *b = data.bytes;
    NSUInteger len = data.length;
    NSUInteger i = sosStart;
    while (i + 1 < len) {
        if (b[i] != 0xFF) { i++; continue; }
        uint8_t m = b[i + 1];
        if (m == 0x00 || (m >= 0xD0 && m <= 0xD7)) { i += 2; continue; }
        if (m == 0xFF) { i++; continue; }
        if (m == 0xD9) return i + 2;
        if (i + 4 > len) break;
        i += 2 + IOBE16(b + i + 2); // DHT, SOS, DRI... between progressive scans
    }
    return len;
}

static IOJPEGSegment IOSeg(NSValue *v) {
    IOJPEGSegment s;
    [v getValue:&s size:sizeof(s)];
    return s;
}

#define IO_PREFIX(s, lit) IOHasPrefix(b + (s).payload, (s).payloadLength, lit, sizeof(lit) - 1)

static const char kExifPrefix[] = "Exif\0\0";
static const char kXMPPrefix[] = "http://ns.adobe.com/xap/1.0/\0";
static const char kExtXMPPrefix[] = "http://ns.adobe.com/xmp/extension/\0";
static const char kICCPrefix[] = "ICC_PROFILE\0";
static const char kMPFPrefix[] = "MPF\0";
static const char kISOGainMapPrefix[] = "urn:iso:std:iso:ts:21496:-1\0";
static const char kJFIFPrefix[] = "JFIF\0";

static void IOAppendJPEGSegment(NSMutableData *out, uint8_t marker, NSData *prefix, NSData *body) {
    NSUInteger payload = prefix.length + body.length;
    if (payload + 2 > 0xFFFF) return; // doesn't fit in one segment: leave it out
    uint8_t m[2] = {0xFF, marker};
    [out appendBytes:m length:2];
    IOAppendBE16(out, (uint16_t)(payload + 2));
    [out appendData:prefix];
    [out appendData:body];
}

static BOOL IOXMPDescribesContainer(NSData *xmp) {
    for (NSString *needle in @[@"http://ns.google.com/photos/1.0/container/", @"MicroVideo", @"MotionPhoto"]) {
        if ([xmp rangeOfData:[needle dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, xmp.length)].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

/// Whether the bytes after the primary image belong to it (gain map, depth
/// map, motion photo video) rather than being junk.
static BOOL IOJPEGTrailerIsMeaningful(NSData *data, NSArray<NSValue *> *segments, NSUInteger imageEnd) {
    if (imageEnd >= data.length) return NO;
    const uint8_t *b = data.bytes;
    for (NSValue *v in segments) {
        IOJPEGSegment s = IOSeg(v);
        if (s.marker == 0xE2 && IO_PREFIX(s, kMPFPrefix)) return YES;
        if (s.marker == 0xE1 && IO_PREFIX(s, kXMPPrefix)) {
            NSData *xmp = [data subdataWithRange:NSMakeRange(s.payload, s.payloadLength)];
            if (IOXMPDescribesContainer(xmp)) return YES;
        }
    }
    return NO;
}

NSUInteger IOJPEGComponentCount(NSData *jpeg) {
    NSMutableArray<NSValue *> *segments = [NSMutableArray new];
    NSUInteger sos;
    if (!IOJPEGParse(jpeg, segments, &sos)) return 0;
    const uint8_t *b = jpeg.bytes;
    for (NSValue *v in segments) {
        IOJPEGSegment s = IOSeg(v);
        BOOL isFrame = s.marker >= 0xC0 && s.marker <= 0xCF && s.marker != 0xC4 && s.marker != 0xC8 && s.marker != 0xCC;
        if (isFrame && s.payloadLength >= 6) return b[s.payload + 5];
    }
    return 0;
}

BOOL IOJPEGHasSecondaryImages(NSData *jpeg) {
    NSMutableArray *segments = [NSMutableArray new];
    NSUInteger sos;
    if (!IOJPEGParse(jpeg, segments, &sos)) return NO;
    return IOJPEGTrailerIsMeaningful(jpeg, segments, IOJPEGImageEnd(jpeg, sos));
}

/// Moves the MPF offsets to match the rewritten primary image. Offsets in the
/// MP index are relative to the MP header (the byte-order mark after "MPF\0").
static BOOL IOFixMPF(NSMutableData *out, NSUInteger mpHeader, NSUInteger mpLength, NSUInteger primaryLength, NSInteger delta) {
    uint8_t *b = out.mutableBytes;
    IOTIFF t = {b + mpHeader, mpLength, NO};
    if (mpLength < 8) return NO;
    if (b[mpHeader] == 'I' && b[mpHeader + 1] == 'I') t.le = YES;
    else if (!(b[mpHeader] == 'M' && b[mpHeader + 1] == 'M')) return NO;
    uint32_t ifd;
    uint16_t n;
    if (!IOTIFF32(&t, 4, &ifd) || !IOTIFF16(&t, ifd, &n)) return NO;
    for (NSUInteger i = 0; i < n; i++) {
        NSUInteger e = ifd + 2 + 12 * i;
        uint16_t tag;
        uint32_t count, valueOffset;
        if (!IOTIFF16(&t, e, &tag) || !IOTIFF32(&t, e + 4, &count) || !IOTIFF32(&t, e + 8, &valueOffset)) return NO;
        if (tag != 0xB002) continue;
        if ((NSUInteger)valueOffset + count > mpLength) return NO;
        for (NSUInteger k = 0; k + 16 <= count; k += 16) {
            NSUInteger entry = valueOffset + k;
            uint32_t offset;
            IOTIFF32(&t, entry + 8, &offset);
            NSMutableData *patch = [NSMutableData new];
            if (offset == 0) {
                IOTIFFPut32(patch, (uint32_t)primaryLength, t.le);
                memcpy(b + mpHeader + entry + 4, patch.bytes, 4);
            } else {
                NSInteger moved = (NSInteger)offset + delta;
                if (moved <= 0 || moved > UINT32_MAX) return NO;
                IOTIFFPut32(patch, (uint32_t)moved, t.le);
                memcpy(b + mpHeader + entry + 8, patch.bytes, 4);
            }
        }
        return YES;
    }
    return NO;
}

NSData *IOApplyJPEGMetadata(NSData *optimized, NSData *original, IOMetadataPolicy *policy, IOMetadataChanges *changes) {
    NSMutableArray<NSValue *> *origSegs = [NSMutableArray new], *optSegs = [NSMutableArray new];
    NSUInteger origSOS, optSOS;
    if (!IOJPEGParse(original, origSegs, &origSOS) || !IOJPEGParse(optimized, optSegs, &optSOS)) return nil;
    NSUInteger origEnd = IOJPEGImageEnd(original, origSOS);
    NSUInteger optEnd = IOJPEGImageEnd(optimized, optSOS);
    BOOL multi = IOJPEGTrailerIsMeaningful(original, origSegs, origEnd);

    IOMetadataChanges localChanges = 0;
    const uint8_t *b = original.bytes;
    NSData *jfif = nil, *exif = nil, *xmp = nil, *iptc = nil;
    NSMutableArray<NSData *> *iccSegments = [NSMutableArray new], *passThrough = [NSMutableArray new];
    NSData *mpf = nil;

    for (NSValue *v in origSegs) {
        IOJPEGSegment s = IOSeg(v);
        if (s.marker < 0xE0 || s.marker > 0xEF) {
            if (s.marker == 0xFE) localChanges |= IOMetadataRemovedOther; // comment
            continue; // tables and frame headers come from the optimised file
        }
        NSData *whole = [original subdataWithRange:NSMakeRange(s.start, s.length)];
        if (s.marker == 0xE0 && IO_PREFIX(s, kJFIFPrefix)) {
            if (!jfif) jfif = whole;
        } else if (s.marker == 0xE1 && IO_PREFIX(s, kExifPrefix)) {
            if (!exif) {
                NSData *tiff = [original subdataWithRange:NSMakeRange(s.payload + 6, s.payloadLength - 6)];
                exif = IOFilterExif(tiff, policy, &localChanges) ?: [NSData data];
            }
        } else if (s.marker == 0xE1 && IO_PREFIX(s, kXMPPrefix)) {
            if (!xmp) {
                NSUInteger skip = sizeof(kXMPPrefix) - 1;
                NSData *packet = [original subdataWithRange:NSMakeRange(s.payload + skip, s.payloadLength - skip)];
                xmp = multi ? packet : (IOFilterXMP(packet, policy, &localChanges) ?: [NSData data]);
            }
        } else if (s.marker == 0xE1 && IO_PREFIX(s, kExtXMPPrefix) && multi) {
            [passThrough addObject:whole];
        } else if (s.marker == 0xE2 && IO_PREFIX(s, kICCPrefix)) {
            if (policy.keepColorProfile) [iccSegments addObject:whole];
            else localChanges |= IOMetadataRemovedOther;
        } else if (s.marker == 0xE2 && IO_PREFIX(s, kMPFPrefix) && multi) {
            if (!mpf) mpf = whole;
        } else if (s.marker == 0xE2 && IO_PREFIX(s, kISOGainMapPrefix) && multi) {
            [passThrough addObject:whole];
        } else if (s.marker == 0xED && IOHasPrefix(b + s.payload, s.payloadLength, kPhotoshopSignature, sizeof(kPhotoshopSignature))) {
            if (!iptc) {
                NSData *payload = [original subdataWithRange:NSMakeRange(s.payload, s.payloadLength)];
                iptc = IOFilterPhotoshopIPTC(payload, policy, &localChanges) ?: [NSData data];
            }
        } else if (s.marker != 0xEE) { // APP14 "Adobe" describes the colour transform; the encoder writes its own
            localChanges |= IOMetadataRemovedOther;
        }
    }

    NSMutableData *out = [NSMutableData dataWithCapacity:optimized.length + 64 * 1024];
    [out appendBytes:"\xFF\xD8" length:2];

    const uint8_t *ob = optimized.bytes;
    if (!jfif) {
        for (NSValue *v in optSegs) {
            IOJPEGSegment s = IOSeg(v);
            if (s.marker == 0xE0 && IOHasPrefix(ob + s.payload, s.payloadLength, kJFIFPrefix, sizeof(kJFIFPrefix) - 1)) {
                jfif = [optimized subdataWithRange:NSMakeRange(s.start, s.length)];
                break;
            }
        }
    }
    if (jfif) [out appendData:jfif];
    if (exif.length) IOAppendJPEGSegment(out, 0xE1, [NSData dataWithBytes:kExifPrefix length:sizeof(kExifPrefix) - 1], exif);
    if (xmp.length) IOAppendJPEGSegment(out, 0xE1, [NSData dataWithBytes:kXMPPrefix length:sizeof(kXMPPrefix) - 1], xmp);
    for (NSData *icc in iccSegments) [out appendData:icc];
    NSUInteger mpfAt = NSNotFound;
    if (mpf) {
        mpfAt = out.length;
        [out appendData:mpf];
    }
    for (NSData *seg in passThrough) [out appendData:seg];
    if (iptc.length) IOAppendJPEGSegment(out, 0xED, [NSData data], iptc);

    // Everything structural from the optimised file: quantisation and Huffman
    // tables, frame header, restart interval, Adobe colour transform.
    for (NSValue *v in optSegs) {
        IOJPEGSegment s = IOSeg(v);
        BOOL isAppOrComment = (s.marker >= 0xE0 && s.marker <= 0xEF) || s.marker == 0xFE;
        if (!isAppOrComment || s.marker == 0xEE) {
            [out appendBytes:ob + s.start length:s.length];
        }
    }
    [out appendBytes:ob + optSOS length:optEnd - optSOS];

    if (multi) {
        NSUInteger primaryLength = out.length;
        [out appendBytes:b + origEnd length:original.length - origEnd];
        if (mpf && mpfAt != NSNotFound) {
            // Find the original MPF segment's position to compute the shift.
            NSUInteger origMPHeader = NSNotFound;
            for (NSValue *v in origSegs) {
                IOJPEGSegment s = IOSeg(v);
                if (s.marker == 0xE2 && IO_PREFIX(s, kMPFPrefix)) {
                    origMPHeader = s.payload + 4;
                    break;
                }
            }
            NSUInteger newMPHeader = mpfAt + 8;
            NSInteger delta = ((NSInteger)primaryLength - (NSInteger)newMPHeader) - ((NSInteger)origEnd - (NSInteger)origMPHeader);
            if (origMPHeader == NSNotFound || !IOFixMPF(out, newMPHeader, mpf.length - 8, primaryLength, delta)) {
                return nil; // can't keep the gain map consistent; let the caller fall back
            }
        }
        localChanges |= IOMetadataKeptGainMap;
    } else if (origEnd < original.length) {
        localChanges |= IOMetadataRemovedOther; // junk after the image
    }

    if (changes) *changes |= localChanges;
    return out;
}

#pragma mark - PNG

static const uint8_t kPNGSignature[8] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A};

typedef struct {
    char type[5];
    NSUInteger start, length; // whole chunk
    NSUInteger data, dataLength;
} IOPNGChunk;

static BOOL IOPNGParse(NSData *png, NSMutableArray<NSValue *> *chunks) {
    const uint8_t *b = png.bytes;
    NSUInteger len = png.length;
    if (len < 8 || memcmp(b, kPNGSignature, 8) != 0) return NO;
    NSUInteger i = 8;
    while (i + 12 <= len) {
        NSUInteger dataLength = IOBE32(b + i);
        if (i + 12 + dataLength > len || dataLength > 0x7FFFFFFF) return NO;
        IOPNGChunk c = {{0}, i, 12 + dataLength, i + 8, dataLength};
        memcpy(c.type, b + i + 4, 4);
        [chunks addObject:[NSValue valueWithBytes:&c objCType:@encode(IOPNGChunk)]];
        i += 12 + dataLength;
        if (0 == strcmp(c.type, "IEND")) return YES;
    }
    return NO;
}

static IOPNGChunk IOChunk(NSValue *v) {
    IOPNGChunk c;
    [v getValue:&c size:sizeof(c)];
    return c;
}

static uint32_t IOCRC32(const uint8_t *p, NSUInteger len, uint32_t crc) {
    static uint32_t table[256];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t n = 0; n < 256; n++) {
            uint32_t c = n;
            for (int k = 0; k < 8; k++) c = (c & 1) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
            table[n] = c;
        }
    });
    crc = ~crc;
    for (NSUInteger i = 0; i < len; i++) crc = table[(crc ^ p[i]) & 0xFF] ^ (crc >> 8);
    return ~crc;
}

static void IOAppendPNGChunk(NSMutableData *out, const char *type, NSData *data) {
    IOAppendBE32(out, (uint32_t)data.length);
    NSUInteger crcFrom = out.length;
    [out appendBytes:type length:4];
    [out appendData:data];
    IOAppendBE32(out, IOCRC32((const uint8_t *)out.bytes + crcFrom, 4 + data.length, 0));
}

BOOL IOPNGHasChunk(NSData *png, const char *type) {
    NSMutableArray<NSValue *> *chunks = [NSMutableArray new];
    IOPNGParse(png, chunks); // a partial parse is fine: only chunks before IDAT matter
    for (NSValue *v in chunks) {
        IOPNGChunk c = IOChunk(v);
        if (0 == strcmp(c.type, type)) return YES;
        if (0 == strcmp(c.type, "IDAT")) return NO;
    }
    return NO;
}

BOOL IOPNGIsAnimated(NSData *png) {
    return IOPNGHasChunk(png, "acTL");
}

static BOOL IOPNGIsGray(NSData *png, NSArray<NSValue *> *chunks) {
    for (NSValue *v in chunks) {
        IOPNGChunk c = IOChunk(v);
        if (0 == strcmp(c.type, "IHDR") && c.dataLength >= 10) {
            uint8_t colorType = ((const uint8_t *)png.bytes)[c.data + 9];
            return colorType == 0 || colorType == 4;
        }
    }
    return NO;
}

static NSString *IOPNGTextKeyword(NSData *png, IOPNGChunk c) {
    const uint8_t *p = (const uint8_t *)png.bytes + c.data;
    NSUInteger n = 0;
    while (n < c.dataLength && n < 80 && p[n]) n++;
    return [[NSString alloc] initWithBytes:p length:n encoding:NSISOLatin1StringEncoding] ?: @"";
}

/// The XMP packet from an iTXt chunk, decompressed if needed.
static NSData *_Nullable IOPNGXMPFromITXt(NSData *png, IOPNGChunk c) {
    const uint8_t *p = (const uint8_t *)png.bytes + c.data;
    NSUInteger n = c.dataLength;
    NSUInteger i = sizeof("XML:com.adobe.xmp"); // keyword + NUL
    if (i + 2 > n) return nil;
    BOOL compressed = p[i] == 1;
    i += 2;
    for (int field = 0; field < 2; field++) { // language tag, translated keyword
        while (i < n && p[i]) i++;
        i++;
    }
    if (i > n) return nil;
    NSData *text = [NSData dataWithBytes:p + i length:n - i];
    if (!compressed) return text;
    if (text.length < 2) return nil;
    // zlib stream: skip the 2-byte header; NSData's "zlib" is raw DEFLATE.
    NSData *raw = [text subdataWithRange:NSMakeRange(2, text.length - 2)];
    return [raw decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmZlib error:nil];
}

NSData *IOApplyPNGMetadata(NSData *optimized, NSData *original, IOMetadataPolicy *policy, IOMetadataChanges *changes) {
    NSMutableArray<NSValue *> *origChunks = [NSMutableArray new], *optChunks = [NSMutableArray new];
    if (!IOPNGParse(original, origChunks) || !IOPNGParse(optimized, optChunks)) return nil;

    IOMetadataChanges localChanges = 0;
    NSSet<NSString *> *metadataTypes = [NSSet setWithObjects:@"eXIf", @"tEXt", @"zTXt", @"iTXt", @"tIME", nil];
    NSSet<NSString *> *profileTypes = [NSSet setWithObjects:@"iCCP", @"gAMA", @"cHRM", nil];

    NSMutableDictionary<NSString *, NSData *> *origSingles = [NSMutableDictionary new];
    NSMutableArray<NSData *> *inserts = [NSMutableArray new];
    NSData *exif = nil, *xmp = nil;

    for (NSValue *v in origChunks) {
        IOPNGChunk c = IOChunk(v);
        NSString *type = @(c.type);
        NSData *whole = [original subdataWithRange:NSMakeRange(c.start, c.length)];
        if ([@[@"iCCP", @"sRGB", @"cICP", @"pHYs"] containsObject:type]) {
            if (!origSingles[type]) origSingles[type] = whole;
        } else if ([type isEqualToString:@"eXIf"]) {
            if (!exif) exif = IOFilterExif([original subdataWithRange:NSMakeRange(c.data, c.dataLength)], policy, &localChanges) ?: [NSData data];
        } else if ([type isEqualToString:@"tEXt"] || [type isEqualToString:@"zTXt"] || [type isEqualToString:@"iTXt"]) {
            NSString *keyword = IOPNGTextKeyword(original, c);
            if ([type isEqualToString:@"iTXt"] && [keyword isEqualToString:@"XML:com.adobe.xmp"]) {
                if (!xmp) {
                    NSData *packet = IOPNGXMPFromITXt(original, c);
                    xmp = packet ? (IOFilterXMP(packet, policy, &localChanges) ?: [NSData data]) : [NSData data];
                }
            } else if ([@[@"Title", @"Author", @"Description", @"Copyright", @"Disclaimer", @"Source"] containsObject:keyword]) {
                if (policy.keepCopyright) [inserts addObject:whole];
                else localChanges |= IOMetadataRemovedOther;
            } else if ([keyword isEqualToString:@"Creation Time"]) {
                if (policy.keepCamera) [inserts addObject:whole];
                else localChanges |= IOMetadataRemovedCamera;
            } else {
                localChanges |= IOMetadataRemovedOther; // Software, Comment, raw profile dumps
            }
        } else if ([type isEqualToString:@"tIME"]) {
            localChanges |= IOMetadataRemovedOther;
        }
    }

    BOOL optHas[4] = {NO, NO, NO, NO}; // iCCP sRGB cICP pHYs
    NSArray *singles = @[@"iCCP", @"sRGB", @"cICP", @"pHYs"];
    for (NSValue *v in optChunks) {
        NSUInteger idx = [singles indexOfObject:@(IOChunk(v).type)];
        if (idx != NSNotFound) optHas[idx] = YES;
    }
    if (!policy.keepColorProfile) {
        optHas[0] = NO;
        if (origSingles[@"iCCP"]) localChanges |= IOMetadataRemovedOther;
    }

    // Some tools (AdvPNG, Pngcrush) drop chunks that affect display. Put the
    // original's back when the optimised file has nothing in their place.
    NSMutableArray<NSData *> *display = [NSMutableArray new];
    BOOL grayChanged = IOPNGIsGray(original, origChunks) != IOPNGIsGray(optimized, optChunks);
    BOOL addICC = policy.keepColorProfile && origSingles[@"iCCP"] && !optHas[0] && !optHas[1] && !grayChanged;
    if (addICC) [display addObject:origSingles[@"iCCP"]];
    if (origSingles[@"sRGB"] && !optHas[1] && !optHas[0] && !addICC) [display addObject:origSingles[@"sRGB"]];
    if (origSingles[@"cICP"] && !optHas[2]) [display addObject:origSingles[@"cICP"]];
    if (origSingles[@"pHYs"] && !optHas[3]) [display addObject:origSingles[@"pHYs"]];

    NSMutableData *out = [NSMutableData dataWithCapacity:optimized.length + 64 * 1024];
    [out appendBytes:kPNGSignature length:8];
    const uint8_t *ob = optimized.bytes;
    for (NSValue *v in optChunks) {
        IOPNGChunk c = IOChunk(v);
        NSString *type = @(c.type);
        if ([metadataTypes containsObject:type]) continue;
        if (!policy.keepColorProfile && [profileTypes containsObject:type]) continue;
        [out appendBytes:ob + c.start length:c.length];
        if ([type isEqualToString:@"IHDR"]) {
            for (NSData *d in display) [out appendData:d];
            if (exif.length) IOAppendPNGChunk(out, "eXIf", exif);
            if (xmp.length) {
                NSMutableData *itxt = [NSMutableData dataWithBytes:"XML:com.adobe.xmp\0\0\0\0\0" length:22];
                [itxt appendData:xmp];
                IOAppendPNGChunk(out, "iTXt", itxt);
            }
            for (NSData *d in inserts) [out appendData:d];
        }
    }

    if (changes) *changes |= localChanges;
    return out;
}

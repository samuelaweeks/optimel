//
//  MetadataFilterTests.m
//  Optimel
//

#import <XCTest/XCTest.h>
#import <ImageIO/ImageIO.h>
#import "../MetadataFilter.h"

@interface MetadataFilterTests : XCTestCase
@end

@implementation MetadataFilterTests

#pragma mark - Fixtures

static CGImageRef IOTestImage(CGColorSpaceRef space) {
    CGContextRef ctx = CGBitmapContextCreate(NULL, 64, 48, 8, 0, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    for (int y = 0; y < 48; y += 8) {
        for (int x = 0; x < 64; x += 8) {
            CGContextSetRGBFillColor(ctx, x / 64.0, y / 48.0, 0.5, 1);
            CGContextFillRect(ctx, CGRectMake(x, y, 8, 8));
        }
    }
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return image;
}

static NSDictionary *IOTestProperties(void) {
    return @{
        (id)kCGImagePropertyOrientation: @6,
        (id)kCGImagePropertyDPIWidth: @300,
        (id)kCGImagePropertyDPIHeight: @300,
        (id)kCGImagePropertyTIFFDictionary: @{
            (id)kCGImagePropertyTIFFMake: @"Canon",
            (id)kCGImagePropertyTIFFModel: @"EOS R5",
            (id)kCGImagePropertyTIFFCopyright: @"© 2026 Jane Doe",
            (id)kCGImagePropertyTIFFArtist: @"Jane Doe",
            (id)kCGImagePropertyTIFFOrientation: @6,
        },
        (id)kCGImagePropertyExifDictionary: @{
            (id)kCGImagePropertyExifExposureTime: @0.01,
            (id)kCGImagePropertyExifBodySerialNumber: @"SN12345",
        },
        (id)kCGImagePropertyGPSDictionary: @{
            (id)kCGImagePropertyGPSLatitude: @52.52,
            (id)kCGImagePropertyGPSLatitudeRef: @"N",
            (id)kCGImagePropertyGPSLongitude: @13.4,
            (id)kCGImagePropertyGPSLongitudeRef: @"E",
        },
        (id)kCGImagePropertyIPTCDictionary: @{
            (id)kCGImagePropertyIPTCCopyrightNotice: @"© 2026 Jane Doe",
            (id)kCGImagePropertyIPTCCity: @"Berlin",
            (id)kCGImagePropertyIPTCKeywords: @[@"night", @"city"],
        },
    };
}

static NSData *IOEncode(CFStringRef type) {
    CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGImageRef image = IOTestImage(p3);
    NSMutableData *data = [NSMutableData new];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, type, 1, NULL);
    CGImageDestinationAddImage(dest, image, (__bridge CFDictionaryRef)IOTestProperties());
    CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(image);
    CGColorSpaceRelease(p3);
    return data;
}

static NSDictionary *IOProps(NSData *data) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return nil;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    return props;
}

static IOMetadataPolicy *IODefaultPolicy(void) {
    IOMetadataPolicy *p = [IOMetadataPolicy new];
    p.keepColorProfile = YES;
    p.keepCopyright = YES;
    return p;
}

#pragma mark - JPEG

- (void)checkDefaultPolicyOn:(NSData *)result {
    NSDictionary *props = IOProps(result);
    XCTAssertNotNil(props);
    XCTAssertEqualObjects(props[@"Orientation"], @6);
    XCTAssertEqualObjects(props[@"DPIWidth"], @300);
    XCTAssertEqualObjects(props[@"ProfileName"], @"Display P3");
    XCTAssertEqualObjects(props[@"{TIFF}"][@"Copyright"], @"© 2026 Jane Doe");
    XCTAssertEqualObjects(props[@"{TIFF}"][@"Artist"], @"Jane Doe");
    XCTAssertEqualObjects(props[@"{IPTC}"][@"CopyrightNotice"], @"© 2026 Jane Doe");
    XCTAssertNil(props[@"{GPS}"]);
    XCTAssertNil(props[@"{TIFF}"][@"Make"]);
    XCTAssertNil(props[@"{Exif}"][@"ExposureTime"]);
    XCTAssertNil(props[@"{Exif}"][@"BodySerialNumber"]);
    XCTAssertNil(props[@"{IPTC}"][@"City"]);
}

- (void)testJPEGDefaultPolicy {
    NSData *jpeg = IOEncode(CFSTR("public.jpeg"));
    IOMetadataChanges changes = 0;
    NSData *result = IOApplyJPEGMetadata(jpeg, jpeg, IODefaultPolicy(), &changes);
    XCTAssertNotNil(result);
    XCTAssertLessThan(result.length, jpeg.length);
    XCTAssertTrue(changes & IOMetadataRemovedLocation);
    XCTAssertTrue(changes & IOMetadataRemovedCamera);
    [self checkDefaultPolicyOn:result];
}

- (void)testJPEGKeepEverythingStillDropsSerialNumbers {
    NSData *jpeg = IOEncode(CFSTR("public.jpeg"));
    NSDictionary *props = IOProps(IOApplyJPEGMetadata(jpeg, jpeg, [IOMetadataPolicy keepEverything], NULL));
    XCTAssertNotNil(props[@"{GPS}"]);
    XCTAssertEqualObjects(props[@"{TIFF}"][@"Make"], @"Canon");
    XCTAssertEqualObjects(props[@"{Exif}"][@"ExposureTime"], @0.01);
    XCTAssertEqualObjects(props[@"{IPTC}"][@"City"], @"Berlin");
    XCTAssertNil(props[@"{Exif}"][@"BodySerialNumber"]);
}

- (void)testJPEGStripEverythingKeepsOrientation {
    NSData *jpeg = IOEncode(CFSTR("public.jpeg"));
    NSDictionary *props = IOProps(IOApplyJPEGMetadata(jpeg, jpeg, [IOMetadataPolicy stripEverything], NULL));
    XCTAssertEqualObjects(props[@"Orientation"], @6, @"dropping orientation would show photos sideways");
    XCTAssertNil(props[@"{TIFF}"][@"Copyright"]);
    XCTAssertNil(props[@"{IPTC}"]);
    XCTAssertNotEqualObjects(props[@"ProfileName"], @"Display P3");
}

- (void)testJPEGCompressedDataIsUntouched {
    NSData *jpeg = IOEncode(CFSTR("public.jpeg"));
    NSData *result = IOApplyJPEGMetadata(jpeg, jpeg, IODefaultPolicy(), NULL);
    NSData *sos = [NSData dataWithBytes:"\xFF\xDA" length:2];
    NSRange a = [jpeg rangeOfData:sos options:0 range:NSMakeRange(0, jpeg.length)];
    NSRange b = [result rangeOfData:sos options:0 range:NSMakeRange(0, result.length)];
    XCTAssertEqualObjects([jpeg subdataWithRange:NSMakeRange(a.location, jpeg.length - a.location)],
                          [result subdataWithRange:NSMakeRange(b.location, result.length - b.location)]);
}

- (void)testJPEGMetadataComesFromOriginal {
    // The optimised input has had everything stripped (as jpegtran -copy none does).
    NSData *original = IOEncode(CFSTR("public.jpeg"));
    NSData *stripped = IOApplyJPEGMetadata(original, original, [IOMetadataPolicy stripEverything], NULL);
    NSData *result = IOApplyJPEGMetadata(stripped, original, IODefaultPolicy(), NULL);
    [self checkDefaultPolicyOn:result];
}

- (void)testGainMapSurvives {
    if (@available(macOS 15, *)) {
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearDisplayP3);
        CGContextRef ctx = CGBitmapContextCreate(NULL, 128, 96, 16, 0, space,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little);
        for (int x = 0; x < 128; x += 16) {
            CGFloat c[4] = {x / 128.0 * 4.0, 0.5, 0.3, 1};
            CGColorRef color = CGColorCreate(space, c);
            CGContextSetFillColorWithColor(ctx, color);
            CGContextFillRect(ctx, CGRectMake(x, 0, 16, 96));
            CGColorRelease(color);
        }
        CGImageRef hdr = CGBitmapContextCreateImage(ctx);
        NSMutableData *jpeg = [NSMutableData new];
        CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, NULL);
        NSDictionary *options = @{(id)kCGImageDestinationEncodeRequest: (id)kCGImageDestinationEncodeToISOGainmap,
                                  (id)kCGImagePropertyGPSDictionary: IOTestProperties()[(id)kCGImagePropertyGPSDictionary]};
        CGImageDestinationAddImage(dest, hdr, (__bridge CFDictionaryRef)options);
        XCTAssertTrue(CGImageDestinationFinalize(dest));
        CFRelease(dest);
        CGImageRelease(hdr);
        CGContextRelease(ctx);
        CGColorSpaceRelease(space);

        XCTAssertTrue(IOJPEGHasSecondaryImages(jpeg));
        IOMetadataChanges changes = 0;
        NSData *result = IOApplyJPEGMetadata(jpeg, jpeg, IODefaultPolicy(), &changes);
        XCTAssertNotNil(result);
        XCTAssertTrue(changes & IOMetadataKeptGainMap);
        XCTAssertNil(IOProps(result)[@"{GPS}"]);

        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)result, NULL);
        NSDictionary *gainMap = CFBridgingRelease(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap));
        CFRelease(src);
        XCTAssertNotNil(gainMap, @"the gain map must still be found through the rewritten MPF offsets");
    }
}

- (void)testGarbageIsRejected {
    NSData *garbage = [@"not a jpeg at all" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *jpeg = IOEncode(CFSTR("public.jpeg"));
    XCTAssertNil(IOApplyJPEGMetadata(garbage, jpeg, IODefaultPolicy(), NULL));
    XCTAssertNil(IOApplyJPEGMetadata(jpeg, garbage, IODefaultPolicy(), NULL));
    XCTAssertNil(IOApplyJPEGMetadata([jpeg subdataWithRange:NSMakeRange(0, 40)], jpeg, IODefaultPolicy(), NULL));
    XCTAssertNil(IOApplyPNGMetadata(garbage, garbage, IODefaultPolicy(), NULL));
    XCTAssertNil(IOFilterExif([NSData dataWithBytes:"MM\0*\xFF\xFF\xFF\xFF" length:8], IODefaultPolicy(), NULL));
}

- (void)testComponentCount {
    XCTAssertEqual(IOJPEGComponentCount(IOEncode(CFSTR("public.jpeg"))), 3u);
    XCTAssertEqual(IOJPEGComponentCount([NSData dataWithBytes:"\xFF\xD8" length:2]), 0u);
}

#pragma mark - PNG

- (void)testPNGDefaultPolicy {
    NSData *png = IOEncode(CFSTR("public.png"));
    NSData *result = IOApplyPNGMetadata(png, png, IODefaultPolicy(), NULL);
    XCTAssertNotNil(result);
    [self checkDefaultPolicyOn:result];
}

- (void)testPNGRestoresProfileDroppedByTools {
    NSData *original = IOEncode(CFSTR("public.png"));
    IOMetadataPolicy *nothing = [IOMetadataPolicy stripEverything];
    NSData *stripped = IOApplyPNGMetadata(original, original, nothing, NULL);
    XCTAssertNil([IOProps(stripped)[@"{TIFF}"] objectForKey:@"Copyright"]);
    NSData *result = IOApplyPNGMetadata(stripped, original, IODefaultPolicy(), NULL);
    [self checkDefaultPolicyOn:result];
}

- (void)testAPNGDetection {
    NSData *png = IOEncode(CFSTR("public.png"));
    XCTAssertFalse(IOPNGIsAnimated(png));

    // Splice an acTL chunk in after IHDR.
    NSMutableData *apng = [NSMutableData dataWithData:[png subdataWithRange:NSMakeRange(0, 33)]];
    [apng appendBytes:"\0\0\0\x08" "acTL" "\0\0\0\x01\0\0\0\0" "\0\0\0\0" length:20];
    [apng appendData:[png subdataWithRange:NSMakeRange(33, png.length - 33)]];
    XCTAssertTrue(IOPNGIsAnimated(apng));
}

#pragma mark - XMP

- (void)testXMPFilter {
    NSString *xmp =
        @"<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
        @"<rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\""
        @" xmlns:exif=\"http://ns.adobe.com/exif/1.0/\" xmlns:xmpMM=\"http://ns.adobe.com/xap/1.0/mm/\" xmlns:crs=\"http://ns.adobe.com/camera-raw-settings/1.0/\""
        @" photoshop:City=\"Berlin\" photoshop:Credit=\"Studio X\" exif:GPSLatitude=\"52,31.0N\" exif:ExposureTime=\"1/100\" xmpMM:DocumentID=\"xmp.did:1\" crs:Exposure2012=\"+0.5\">"
        @"<dc:creator><rdf:Seq><rdf:li>Jane Doe</rdf:li></rdf:Seq></dc:creator>"
        @"</rdf:Description></rdf:RDF></x:xmpmeta>";
    NSData *data = [xmp dataUsingEncoding:NSUTF8StringEncoding];

    IOMetadataChanges changes = 0;
    NSString *filtered = [[NSString alloc] initWithData:IOFilterXMP(data, IODefaultPolicy(), &changes) encoding:NSUTF8StringEncoding];
    XCTAssertTrue([filtered containsString:@"Jane Doe"]);
    XCTAssertTrue([filtered containsString:@"Studio X"]);
    for (NSString *gone in @[@"Berlin", @"GPSLatitude", @"ExposureTime", @"DocumentID", @"Exposure2012"]) {
        XCTAssertFalse([filtered containsString:gone], @"%@ should have been removed", gone);
    }
    XCTAssertTrue(changes & IOMetadataRemovedLocation);

    XCTAssertEqualObjects(IOFilterXMP(data, [IOMetadataPolicy keepEverything], NULL).length ? @YES : @NO, @YES);
    XCTAssertNil(IOFilterXMP(data, [IOMetadataPolicy stripEverything], NULL));
}

- (void)testPolicyDefaults {
    NSUserDefaults *empty = [[NSUserDefaults alloc] initWithSuiteName:@"com.samuelaweeks.optimel.tests.empty"];
    IOMetadataPolicy *p = [IOMetadataPolicy policyFromDefaults:empty];
    XCTAssertTrue(p.keepColorProfile);
    XCTAssertTrue(p.keepCopyright);
    XCTAssertFalse(p.keepCamera);
    XCTAssertFalse(p.keepLocation);
    XCTAssertNotEqual(p.settingsIdentifier, [IOMetadataPolicy keepEverything].settingsIdentifier);
}

@end

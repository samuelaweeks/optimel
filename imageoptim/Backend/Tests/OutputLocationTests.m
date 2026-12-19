//
//  OutputLocationTests.m
//  Optimel
//
//  Where optimized files go, what they're called, and that originals are
//  never touched outside "replace" mode.
//

@import Cocoa;
#import <XCTest/XCTest.h>
#import "Job.h"
#import "JobQueue.h"
#import "OutputLocation.h"

@interface OutputLocationTests : XCTestCase
@end

@implementation OutputLocationTests {
    NSURL *tmp;
    NSUserDefaults *defaults;
    NSString *suiteName;
}

- (void)setUp {
    [super setUp];
    tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"optimel-tests-" stringByAppendingString:[NSUUID UUID].UUIDString]] isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:tmp withIntermediateDirectories:YES attributes:nil error:nil];

    suiteName = [@"optimel.tests." stringByAppendingString:[NSUUID UUID].UUIDString];
    defaults = [[NSUserDefaults alloc] initWithSuiteName:suiteName];
    NSString *plist = [[NSBundle mainBundle] pathForResource:@"defaults" ofType:@"plist"];
    NSDictionary *appDefaults = plist ? [NSDictionary dictionaryWithContentsOfFile:plist] : nil;
    if (appDefaults) {
        [defaults registerDefaults:appDefaults];
    }
    [defaults setInteger:2 forKey:@"AdvPngLevel"]; // keep the tests quick
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtURL:tmp error:nil];
    [defaults removePersistentDomainForName:suiteName];
    [super tearDown];
}

- (NSURL *)url:(NSString *)relative {
    return [tmp URLByAppendingPathComponent:relative];
}

- (NSURL *)copyFixtureTo:(NSString *)relative {
    NSURL *fixture = [[NSBundle bundleForClass:[self class]] URLForResource:@"unoptimized" withExtension:@"png"];
    NSURL *dest = [self url:relative];
    [[NSFileManager defaultManager] createDirectoryAtURL:[dest URLByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    XCTAssertTrue([[NSFileManager defaultManager] copyItemAtURL:fixture toURL:dest error:nil]);
    return dest;
}

- (Job *)runJobFor:(NSURL *)source batch:(OutputBatch *)batch {
    Job *job = [[Job alloc] initWithFilePath:source resultsDatabase:nil];
    job.batch = batch;
    job.discardsReplacedOriginal = YES; // keep test files out of the user's Trash
    JobQueue *q = [[JobQueue alloc] initWithCPUs:4 dirs:1 files:2 defaults:defaults];
    [q addJob:job];
    [q wait];
    return job;
}

#pragma mark - Naming

- (void)testSuffixGoesBeforeExtension {
    XCTAssertEqualObjects([OutputSettings fileName:@"photo.jpg" withSuffix:@"-web"], @"photo-web.jpg");
    XCTAssertEqualObjects([OutputSettings fileName:@"photo.final.jpg" withSuffix:@"-web"], @"photo.final-web.jpg");
    XCTAssertEqualObjects([OutputSettings fileName:@"README" withSuffix:@"-web"], @"README-web");
    XCTAssertEqualObjects([OutputSettings fileName:@"photo.jpg" withSuffix:@""], @"photo.jpg");
}

- (void)testSuffixGoesBeforeRetinaAndNinePatchMarkers {
    XCTAssertEqualObjects([OutputSettings fileName:@"icon@2x.png" withSuffix:@"-min"], @"icon-min@2x.png");
    XCTAssertEqualObjects([OutputSettings fileName:@"icon@1.5x.png" withSuffix:@"-min"], @"icon-min@1.5x.png");
    XCTAssertEqualObjects([OutputSettings fileName:@"button.9.png" withSuffix:@"-min"], @"button-min.9.png");
    XCTAssertEqualObjects([OutputSettings fileName:@"button@2x.9.png" withSuffix:@"-min"], @"button-min@2x.9.png");
}

- (void)testSuffixIsSanitized {
    XCTAssertEqualObjects([OutputSettings sanitizedSuffix:@" -a/b:c. "], @"-abc");
    XCTAssertEqualObjects([OutputSettings fileName:@"a.png" withSuffix:@"/../x"], @"a..x.png");
}

- (void)testSuffixHistoryKeepsFiveMostRecent {
    for (NSString *s in @[@"-a", @"-b", @"-c", @"-d", @"-e", @"-f", @"-b"]) {
        [OutputSettings rememberSuffix:s inDefaults:defaults];
    }
    XCTAssertEqualObjects([defaults stringForKey:IOOutputSuffixKey], @"-b");
    XCTAssertEqualObjects([defaults arrayForKey:IOOutputSuffixHistoryKey], (@[@"-b", @"-f", @"-e", @"-d", @"-c"]));
}

#pragma mark - Locations

- (void)testDefaultIsOptimizedFolderInsideSourceFolder {
    OutputSettings *s = [OutputSettings settingsFromDefaults:defaults];
    XCTAssertEqual(s.mode, IOOutputModeFolder);
    NSURL *out = [s outputURLForSource:[NSURL fileURLWithPath:@"/Work/Images/hero.png"] batch:nil];
    XCTAssertEqualObjects(out.path, @"/Work/Images/Optimized/hero.png");
}

- (void)testDroppedFolderIsMirroredInsideOneOptimizedFolder {
    OutputSettings *s = [OutputSettings settingsFromDefaults:defaults];
    OutputBatch *b = [OutputBatch batchWithRoot:[NSURL fileURLWithPath:@"/Work/Images" isDirectory:YES] folder:nil];
    XCTAssertEqualObjects([s outputURLForSource:[NSURL fileURLWithPath:@"/Work/Images/hero.png"] batch:b].path, @"/Work/Images/Optimized/hero.png");
    XCTAssertEqualObjects([s outputURLForSource:[NSURL fileURLWithPath:@"/Work/Images/Raw/2026/a.png"] batch:b].path, @"/Work/Images/Optimized/Raw/2026/a.png");
}

- (void)testCustomAndPerBatchFolders {
    [defaults setObject:@"custom" forKey:IOOutputFolderLocationKey];
    [defaults setObject:@"/Exports" forKey:IOOutputCustomFolderKey];
    OutputSettings *s = [OutputSettings settingsFromDefaults:defaults];
    NSURL *src = [NSURL fileURLWithPath:@"/Work/Images/Raw/a.png"];
    OutputBatch *b = [OutputBatch batchWithRoot:[NSURL fileURLWithPath:@"/Work/Images" isDirectory:YES] folder:nil];
    XCTAssertEqualObjects([s outputURLForSource:src batch:b].path, @"/Exports/Raw/a.png");
    XCTAssertEqualObjects([s outputURLForSource:src batch:nil].path, @"/Exports/a.png");

    OutputBatch *chosen = [OutputBatch batchWithRoot:nil folder:[NSURL fileURLWithPath:@"/Client" isDirectory:YES]];
    XCTAssertEqualObjects([s outputURLForSource:src batch:chosen].path, @"/Client/a.png");
}

- (void)testAlongsideAlwaysHasASuffix {
    [defaults setObject:@"alongside" forKey:IOOutputModeKey];
    OutputSettings *s = [OutputSettings settingsFromDefaults:defaults];
    XCTAssertEqualObjects([s outputURLForSource:[NSURL fileURLWithPath:@"/W/a.png"] batch:nil].path, @"/W/a-min.png");
    [defaults setObject:@"-web" forKey:IOOutputSuffixKey];
    s = [OutputSettings settingsFromDefaults:defaults];
    XCTAssertEqualObjects([s outputURLForSource:[NSURL fileURLWithPath:@"/W/a.png"] batch:nil].path, @"/W/a-web.png");
}

- (void)testReoptimizingAnOutputDoesNotNestFolders {
    OutputSettings *s = [OutputSettings settingsFromDefaults:defaults];
    XCTAssertEqualObjects([s outputURLForSource:[NSURL fileURLWithPath:@"/W/Optimized/a.png"] batch:nil].path, @"/W/Optimized/a.png");
}

- (void)testOutputFoldersAreRecognizedForScanning {
    OutputSettings *s = [OutputSettings settingsFromDefaults:defaults];
    XCTAssertTrue([s isOutputDirectory:[NSURL fileURLWithPath:@"/W/Optimized" isDirectory:YES] batch:nil]);
    XCTAssertFalse([s isOutputDirectory:[NSURL fileURLWithPath:@"/W/Raw" isDirectory:YES] batch:nil]);
}

#pragma mark - Collisions

- (void)testNeverOverwritesSomeoneElsesFile {
    NSURL *source = [self copyFixtureTo:@"Images/a.png"];
    NSURL *desired = [self url:@"Images/Optimized/a.png"];
    [[NSFileManager defaultManager] createDirectoryAtURL:[desired URLByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    [@"mine" writeToURL:desired atomically:YES encoding:NSUTF8StringEncoding error:nil];

    NSURL *picked = IOAvailableOutputURL(desired, source);
    XCTAssertEqualObjects(picked.lastPathComponent, @"a 2.png");

    // An earlier output of the same source may be overwritten.
    IOMarkAsOutput(desired, source);
    XCTAssertEqualObjects(IOAvailableOutputURL(desired, source).lastPathComponent, @"a.png");
    // …but not an output of a different source.
    NSURL *other = [self url:@"Other/a.png"];
    XCTAssertEqualObjects(IOAvailableOutputURL(desired, other).lastPathComponent, @"a 2.png");
}

#pragma mark - End to end

- (void)testFolderModeLeavesOriginalUntouched {
    NSURL *source = [self copyFixtureTo:@"Images/photo.png"];
    NSData *original = [NSData dataWithContentsOfURL:source];

    Job *job = [self runJobFor:source batch:nil];
    XCTAssertTrue(job.isDone);
    XCTAssertFalse(job.isFailed, @"%@", job.statusText);

    XCTAssertEqualObjects([NSData dataWithContentsOfURL:source], original, @"original must not change");
    NSURL *expected = [self url:@"Images/Optimized/photo.png"];
    XCTAssertEqualObjects(job.outputPath.path, expected.URLByStandardizingPath.path);
    NSData *optimized = [NSData dataWithContentsOfURL:expected];
    XCTAssertNotNil(optimized);
    XCTAssertLessThan(optimized.length, original.length);
    XCTAssertTrue(IOIsOutputOfSource(expected, source));

    // No temporary files are left behind.
    NSArray *left = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[self url:@"Images/Optimized"].path error:nil];
    XCTAssertEqualObjects(left, @[@"photo.png"]);

    // Running again overwrites its own output instead of making "photo 2.png".
    Job *again = [self runJobFor:source batch:nil];
    XCTAssertFalse(again.isFailed, @"%@", again.statusText);
    left = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[self url:@"Images/Optimized"].path error:nil];
    XCTAssertEqualObjects(left, @[@"photo.png"]);
}

- (void)testSuffixAndMirroredSubfolders {
    [defaults setObject:@"-web" forKey:IOOutputSuffixKey];
    NSURL *root = [self url:@"Shoot"];
    NSURL *source = [self copyFixtureTo:@"Shoot/Day 1/frame@2x.png"];
    Job *job = [self runJobFor:source batch:[OutputBatch batchWithRoot:root folder:nil]];
    XCTAssertFalse(job.isFailed, @"%@", job.statusText);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self url:@"Shoot/Optimized/Day 1/frame-web@2x.png"].path]);
}

- (void)testAlreadyOptimalFilesAreStillCopied {
    NSURL *first = [self copyFixtureTo:@"A/photo.png"];
    Job *job = [self runJobFor:first batch:nil];
    XCTAssertFalse(job.isFailed);

    // Use the optimized output as a fresh source: there's nothing left to gain.
    NSURL *source = [self url:@"B/photo.png"];
    [[NSFileManager defaultManager] createDirectoryAtURL:[source URLByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *optimal = [NSData dataWithContentsOfURL:job.outputPath];
    [optimal writeToURL:source atomically:YES];

    Job *second = [self runJobFor:source batch:nil];
    XCTAssertFalse(second.isFailed, @"%@", second.statusText);
    NSData *copied = [NSData dataWithContentsOfURL:[self url:@"B/Optimized/photo.png"]];
    XCTAssertNotNil(copied, @"unoptimizable file should still be copied to the output folder");
}

- (void)testAlongsideMode {
    [defaults setObject:@"alongside" forKey:IOOutputModeKey];
    NSURL *source = [self copyFixtureTo:@"W/a.png"];
    NSData *original = [NSData dataWithContentsOfURL:source];
    Job *job = [self runJobFor:source batch:nil];
    XCTAssertFalse(job.isFailed, @"%@", job.statusText);
    XCTAssertEqualObjects([NSData dataWithContentsOfURL:source], original);
    XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:[self url:@"W/a-min.png"].path]);
}

- (void)testReplaceModeSwapsAtomicallyAndKeepsNoStrayFiles {
    [defaults setObject:@"replace" forKey:IOOutputModeKey];
    NSURL *source = [self copyFixtureTo:@"R/a.png"];
    NSUInteger before = [NSData dataWithContentsOfURL:source].length;
    Job *job = [self runJobFor:source batch:nil];
    XCTAssertFalse(job.isFailed, @"%@", job.statusText);
    XCTAssertLessThan([NSData dataWithContentsOfURL:source].length, before);
    // Nothing is left beside the file (the replaced original is discarded
    // here; normally it goes to the Trash).
    NSArray *left = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[self url:@"R"].path error:nil];
    XCTAssertEqualObjects(left, @[@"a.png"]);
}

@end

//
//  OutputLocation.h
//  Optimel
//
//  Decides where an optimized file is written, and what it is called.
//
//  By default Optimel never modifies originals: results go into an
//  "Optimized" folder inside the folder the images came from.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, IOOutputMode) {
    /// Write into an output folder (the default). Originals are untouched.
    IOOutputModeFolder = 0,
    /// Write next to the original, with a filename suffix. Originals are untouched.
    IOOutputModeAlongside,
    /// Legacy ImageOptim behaviour: replace the original, which goes to the Trash.
    IOOutputModeReplace,
};

typedef NS_ENUM(NSInteger, IOOutputFolderLocation) {
    /// "Optimized" subfolder inside the images' own folder (the default).
    IOOutputFolderLocationSubfolder = 0,
    /// One fixed folder chosen by the user.
    IOOutputFolderLocationCustom,
    /// Ask for a folder each time a batch is added.
    IOOutputFolderLocationAsk,
};

extern NSString *const IOOutputModeKey;              // "folder" | "alongside" | "replace"
extern NSString *const IOOutputFolderLocationKey;    // "subfolder" | "custom" | "ask"
extern NSString *const IOOutputSubfolderNameKey;     // default "Optimized"
extern NSString *const IOOutputCustomFolderKey;      // path string
extern NSString *const IOOutputRecentFoldersKey;     // array of path strings
extern NSString *const IOOutputSuffixKey;            // last used suffix
extern NSString *const IOOutputSuffixHistoryKey;     // most recent suffixes, newest first
extern NSString *const IOOutputCopyUnoptimizedKey;   // copy files that can't be made smaller

/// Extended attribute set on every file Optimel writes. Its value is the path
/// of the source file, so a re-run overwrites its own earlier output but never
/// a file the user made.
extern const char *const IOOutputXattrName;

/// Where one batch of dropped files came from, and where the user asked for
/// it to go.
@interface OutputBatch : NSObject
/// The folder the user dropped, so its subfolders can be mirrored in the
/// output. nil for loose files.
@property (nullable, copy) NSURL *sourceRoot;
/// A folder chosen for this batch only ("Ask each time", or ⌥-drop).
@property (nullable, copy) NSURL *folderOverride;
+ (instancetype)batchWithRoot:(nullable NSURL *)root folder:(nullable NSURL *)folder;
@end

/// A snapshot of the output preferences, taken when a job starts.
@interface OutputSettings : NSObject
+ (instancetype)settingsFromDefaults:(NSUserDefaults *)defaults;

@property (readonly) IOOutputMode mode;
@property (readonly) IOOutputFolderLocation folderLocation;
@property (readonly, copy) NSString *subfolderName;
@property (readonly, copy, nullable) NSURL *customFolder;
/// The suffix as typed. In "alongside" mode an empty suffix falls back to
/// IOOutputDefaultAlongsideSuffix, because the output would otherwise replace
/// the original.
@property (readonly, copy) NSString *suffix;
@property (readonly) BOOL copyUnoptimized;

@property (readonly) BOOL replacesOriginals;
@property (readonly, copy) NSString *effectiveSuffix;

/// Where the optimized copy of `source` belongs, before collision handling.
- (NSURL *)outputURLForSource:(NSURL *)source batch:(nullable OutputBatch *)batch;

/// YES for a folder the directory scanner must not descend into, because it
/// holds Optimel's own outputs.
- (BOOL)isOutputDirectory:(NSURL *)dir batch:(nullable OutputBatch *)batch;

/// "photo.jpg" + "-web" -> "photo-web.jpg". The suffix goes before a retina
/// marker ("icon@2x.png" -> "icon-web@2x.png") and before Android's 9-patch
/// marker ("button.9.png" -> "button-web.9.png").
+ (NSString *)fileName:(NSString *)name withSuffix:(NSString *)suffix;

/// Removes characters that can't appear in a filename suffix.
+ (NSString *)sanitizedSuffix:(NSString *)suffix;

/// Records a suffix as the current one and at the top of the recent list.
+ (void)rememberSuffix:(NSString *)suffix inDefaults:(NSUserDefaults *)defaults;
/// Records a custom output folder at the top of the recent list.
+ (void)rememberFolder:(NSURL *)folder inDefaults:(NSUserDefaults *)defaults;
@end

extern NSString *const IOOutputDefaultAlongsideSuffix;

/// Picks the final path for writing `source`'s output to `desired`: the path
/// itself if it is free or holds an earlier output of the same source,
/// otherwise "name 2.ext", "name 3.ext", … Never returns a path holding a
/// file Optimel didn't write.
NSURL *IOAvailableOutputURL(NSURL *desired, NSURL *source);

/// YES if `file` was written by Optimel (for any source).
BOOL IOIsOptimelOutput(NSURL *file);
/// YES if `file` was written by Optimel as the output of `source`.
BOOL IOIsOutputOfSource(NSURL *file, NSURL *source);
BOOL IOMarkAsOutput(NSURL *file, NSURL *source);

NS_ASSUME_NONNULL_END

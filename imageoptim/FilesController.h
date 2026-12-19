//
//  FilesController.h
//
//  Created by porneL on 23.wrz.07.
//

@import Cocoa;

@class File, ResultsDb, JobProxy, OutputBatch;
extern NSString *const kJobQueueFinished;

@interface FilesController : NSArrayController<NSTableViewDelegate, NSTableViewDataSource>

- (void)configureWithTableView:(NSTableView *)a;

- (NSString *)tableView:(NSTableView *)aTableView toolTipForCell:(NSCell *)aCell rect:(NSRectPointer)rect tableColumn:(NSTableColumn *)aTableColumn row:(int)row mouseLocation:(NSPoint)mouseLocation;
- (void)addURLsBelowSelection:(NSArray<NSURL *> *)paths;
- (BOOL)addURLs:(NSArray<NSURL *> *)paths;
- (BOOL)addPaths:(NSArray<NSString *> *)paths;
- (BOOL)addURLs:(NSArray<NSURL *> *)paths filesOnly:(BOOL)t;
/// `batch` says where outputs go; nil means "work it out from the preferences".
- (BOOL)addURLs:(NSArray<NSURL *> *)paths filesOnly:(BOOL)t batch:(OutputBatch *)batch;
/// Adds dropped/opened files. `askForFolder` shows a folder picker for this
/// batch only (⌥-drop), whatever the preferences say.
- (void)addURLsInBackground:(NSArray<NSURL *> *)paths askForFolder:(BOOL)askForFolder;

- (void)moveObjectsInArrangedObjectsFromIndexes:(NSIndexSet *)indexSet
                                        toIndex:(NSUInteger)insertIndex;
- (NSUInteger)rowsAboveRow:(NSUInteger)row inIndexSet:(NSIndexSet *)indexSet;
- (NSUInteger)numberOfRowsInTableView:(NSTableView *)tableview;

- (void)startAgainOptimized:(BOOL)optimized;
- (BOOL)canStartAgainOptimized:(BOOL)optimized;
- (void)clearComplete;
@property (readonly) BOOL canClearComplete;
- (void)revert;
@property (readonly) BOOL canRevert;
- (void)cleanup;
- (void)setRow:(NSInteger)row;

- (void)stopSelected;
/// Stops every file that's being optimized or waiting.
- (void)stopAll;
/// Stops everything and empties the list.
- (void)clearAll;
@property (nonatomic) BOOL paused;
@property (readonly) BOOL hasFiles;
- (void)updateStoppableState;
- (NSNumber *)queueCount;

@property (readonly, copy) NSArray *fileTypes;
@property (readonly) BOOL isBusy, isStoppable;

@end

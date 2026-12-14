//
//
//  Created by porneL on 30.wrz.07.
//

@import Cocoa;

@class FilesController, OutputBatch;

@interface DirScanner : NSOperation {
    FilesController *filesController;
    NSURL *path;
    NSArray *extensions;
    OutputBatch *batch;
}

- (instancetype)initWithPath:(NSURL *)path filesController:(FilesController *)q extensions:(NSArray *)e batch:(OutputBatch *)batch;

@property (copy) NSURL *path;
@end

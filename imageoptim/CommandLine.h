//
//  CommandLine.h
//  Optimel
//
//  Files and options given on the command line, e.g.
//  /Applications/Optimel.app/Contents/MacOS/Optimel --lossy --suffix -web *.png
//

#import <Foundation/Foundation.h>

/// Files to optimize from the command line, or nil for a normal launch.
extern NSArray<NSString *> *_Nullable IOCommandLineFiles;
/// --show-window was given.
extern BOOL IOCommandLineShowWindow;

//
//  NodeLocator.h
//  Optimel
//
//  Finds a Node.js binary for SVGO. GUI apps don't inherit the shell's PATH,
//  so Node installed by a version manager (nvm, Volta, fnm, asdf, mise...)
//  used to be invisible (#200, #191).
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// User-chosen node binary; overrides the search when set and executable.
extern NSString *const IONodePathKey;

/// Path to an executable `node`, or nil. Cached; the slow login-shell lookup
/// only runs when nothing is found in the usual places.
NSString *_Nullable IONodePath(void);

/// Forgets the cached result (after the user picks a path or installs Node).
void IONodePathReset(void);

NS_ASSUME_NONNULL_END

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Executes a block and catches Objective-C NSException (e.g. AVFoundation invalid configuration)
/// so Swift never terminates on uncaught framework exceptions.
FOUNDATION_EXPORT BOOL DCTryObjCException(void (NS_NOESCAPE ^block)(void), NSString * _Nullable * _Nullable message);

NS_ASSUME_NONNULL_END

#import "DCCatch.h"

BOOL DCTryObjCException(void (NS_NOESCAPE ^block)(void), NSString * _Nullable * _Nullable message) {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (message != NULL) {
            NSString *name = exception.name ?: @"NSException";
            NSString *reason = exception.reason ?: @"";
            *message = [NSString stringWithFormat:@"%@: %@", name, reason];
        }
        NSLog(@"[DualCam] Caught NSException: %@", exception);
        return NO;
    }
}

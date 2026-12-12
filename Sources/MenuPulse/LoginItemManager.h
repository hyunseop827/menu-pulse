#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MPLoginItemStatus) {
    MPLoginItemStatusDisabled,
    MPLoginItemStatusEnabled,
    MPLoginItemStatusRequiresApproval,
};

typedef void (^MPLoginItemUpdateCompletion)(BOOL success);

/// Whether an app at `bundleURL` may register itself to open at login. NO on a
/// read-only volume: the mounted disk image, or the temporary read-only place
/// macOS runs a downloaded app from until it is moved. A login item
/// registered there would point at a place that goes away.
FOUNDATION_EXPORT BOOL MPLoginItemCanRegisterAppAtURL(NSURL *bundleURL);

@interface MPLoginItemManager : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithLegacyMigrationEnabled:(BOOL)legacyMigrationEnabled NS_DESIGNATED_INITIALIZER;
/// Queries ServiceManagement once per read.
@property(nonatomic, readonly) MPLoginItemStatus status;
/// NO while this copy runs from a read-only volume (see
/// MPLoginItemCanRegisterAppAtURL). Turning the login item off works anywhere.
@property(nonatomic, readonly) BOOL canRegisterAtCurrentLocation;
/// Serializes ServiceManagement updates off the caller's thread. Completion is
/// always delivered on the main thread from the run loop's common modes, not
/// the main dispatch queue, so it still arrives while a block on that queue
/// runs a modal alert, as Sparkle's do. Do not run a modal alert inside it:
/// that would hold back the run loop blocks queued along with it.
- (void)setEnabled:(BOOL)enabled completion:(MPLoginItemUpdateCompletion)completion;
- (void)openSystemSettings;
@end

NS_ASSUME_NONNULL_END

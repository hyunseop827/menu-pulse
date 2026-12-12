#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^MPTemperatureCompletion)(NSNumber *_Nullable temperatureCelsius);

FOUNDATION_EXPORT const NSTimeInterval MPTemperatureFailureRetryInterval;

FOUNDATION_EXPORT BOOL MPTemperatureRetryAllowed(
    NSTimeInterval now,
    NSTimeInterval lastFailureTime
);

/// How long a list of sensors is used before the sensors are listed again.
FOUNDATION_EXPORT const NSTimeInterval MPTemperatureSensorListLifetime;

/// Whether the sensor list loaded at `loadedTime` can still be used at `now`.
FOUNDATION_EXPORT BOOL MPTemperatureSensorListIsCurrent(
    NSTimeInterval now,
    NSTimeInterval loadedTime
);

/// Whether this macOS still has the private IOKit functions that read
/// temperatures. When it does not, every read fails and TEMP shows `--`.
FOUNDATION_EXPORT BOOL MPTemperatureInterfaceIsAvailable(void);

/// Returns YES for HID sensors that do not report a live component
/// temperature and must not be considered for the hottest reading.
FOUNDATION_EXPORT BOOL MPTemperatureSensorIsExcluded(NSString *product);

@interface MPTemperatureReader : NSObject
/// Reads off the main thread. The completion runs on the main thread, from
/// the main run loop's common modes.
- (void)temperatureCelsiusAsync:(MPTemperatureCompletion)completion;
- (void)invalidateHardware;
@end

NS_ASSUME_NONNULL_END

#import "MemoryUserDefaults.h"
#import "RefreshSchedulerTesting.h"
#import "SettingsStore.h"
#import "TestAssert.h"

static void MPAssertInterval(NSTimeInterval actual,
                             NSTimeInterval expected,
                             NSString *message) {
    MPAssert(fabs(actual - expected) < 0.0001, message);
}

@interface MPFakeMonotonicClock : NSObject <MPMonotonicClock>
@property(nonatomic) NSTimeInterval time;
@end

@implementation MPFakeMonotonicClock

- (NSTimeInterval)monotonicTime {
    return self.time;
}

@end

static MPMemoryUserDefaults *MPMakeIsolatedDefaults(void) {
    return [[MPMemoryUserDefaults alloc] init];
}

static void MPTestSettingsDefaultsAndPersistence(void) {
    MPMemoryUserDefaults *defaults = MPMakeIsolatedDefaults();
    [defaults setDouble:9.0 forKey:@"cpuRefreshInterval"];
    [defaults setDouble:9.0 forKey:@"ramRefreshInterval"];
    [defaults setDouble:9.0 forKey:@"temperatureRefreshInterval"];
    [defaults setDouble:9.0 forKey:@"diskRefreshInterval"];

    MPSettingsStore *store = [[MPSettingsStore alloc] initWithUserDefaults:defaults];
    MPAssert(store.showCPU, @"CPU should be enabled by default");
    MPAssert(store.showRAM, @"RAM should be enabled by default");
    MPAssert(!store.showTemperature, @"temperature should be disabled by default");
    MPAssert(!store.showDisk, @"disk should be disabled by default");
    MPAssert([store.temperatureUnit isEqualToString:MPTemperatureUnitCelsius],
             @"temperature should default to Celsius");
    MPAssertInterval(store.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"CPU and RAM should default to a three-second refresh");
    MPAssertInterval(store.temperatureRefreshIntervalSeconds, 30.0,
                     @"temperature should default to a thirty-second refresh");
    MPAssertInterval(store.diskRefreshIntervalSeconds, 300.0,
                     @"disk should default to a five-minute refresh");
    MPAssert(!store.hasCompletedOpenAtLoginPrompt,
             @"the login prompt should be incomplete for a new user");

    MPAssert([[MPSettingsStore supportedCPURAMRefreshIntervals]
                 isEqualToArray:@[@1.0, @3.0, @10.0]],
             @"CPU and RAM should expose exactly the supported intervals");
    MPAssert([[MPSettingsStore supportedTemperatureRefreshIntervals]
                 isEqualToArray:@[@1.0, @3.0, @10.0, @30.0, @60.0]],
             @"temperature should expose exactly the supported intervals");
    MPAssert([[MPSettingsStore supportedDiskRefreshIntervals]
                 isEqualToArray:@[@60.0, @180.0, @300.0, @600.0]],
             @"disk should expose exactly the supported intervals");

    NSArray<NSString *> *legacyKeys = @[
        @"cpuRefreshInterval",
        @"ramRefreshInterval",
        @"temperatureRefreshInterval",
        @"diskRefreshInterval",
    ];
    for (NSString *key in legacyKeys) {
        MPAssert([defaults objectForKey:key] == nil, @"legacy refresh keys should be removed");
    }
    MPAssert([defaults storedObjectForKey:@"showCPU"] == nil &&
             [defaults storedObjectForKey:@"cpuRAMRefreshIntervalSeconds"] == nil,
             @"reading default settings should not write them");

    store.showCPU = NO;
    store.showRAM = NO;
    store.showTemperature = YES;
    store.showDisk = YES;
    store.temperatureUnit = MPTemperatureUnitFahrenheit;
    store.cpuRAMRefreshIntervalSeconds = 1.0;
    store.temperatureRefreshIntervalSeconds = 10.0;
    store.diskRefreshIntervalSeconds = 180.0;
    store.hasCompletedOpenAtLoginPrompt = YES;

    MPSettingsStore *restored = [[MPSettingsStore alloc] initWithUserDefaults:defaults];
    MPAssert(!restored.showCPU && !restored.showRAM,
             @"disabled CPU and RAM settings should persist");
    MPAssert(restored.showTemperature && restored.showDisk,
             @"enabled temperature and disk settings should persist");
    MPAssert([restored.temperatureUnit isEqualToString:MPTemperatureUnitFahrenheit],
             @"Fahrenheit should persist");
    MPAssertInterval(restored.cpuRAMRefreshIntervalSeconds, 1.0,
                     @"one-second refresh should persist");
    MPAssertInterval(restored.temperatureRefreshIntervalSeconds, 10.0,
                     @"ten-second temperature refresh should persist");
    MPAssertInterval(restored.diskRefreshIntervalSeconds, 180.0,
                     @"three-minute disk refresh should persist");
    MPAssert(restored.hasCompletedOpenAtLoginPrompt,
             @"the completed login prompt marker should persist");

    for (NSNumber *interval in MPSettingsStore.supportedCPURAMRefreshIntervals) {
        restored.cpuRAMRefreshIntervalSeconds = interval.doubleValue;
        MPAssertInterval(restored.cpuRAMRefreshIntervalSeconds,
                         interval.doubleValue,
                         @"every supported CPU and RAM interval should persist");
    }
    for (NSNumber *interval in MPSettingsStore.supportedTemperatureRefreshIntervals) {
        restored.temperatureRefreshIntervalSeconds = interval.doubleValue;
        MPAssertInterval(restored.temperatureRefreshIntervalSeconds,
                         interval.doubleValue,
                         @"every supported temperature interval should persist");
    }
    for (NSNumber *interval in MPSettingsStore.supportedDiskRefreshIntervals) {
        restored.diskRefreshIntervalSeconds = interval.doubleValue;
        MPAssertInterval(restored.diskRefreshIntervalSeconds,
                         interval.doubleValue,
                         @"every supported disk interval should persist");
    }

}

static void MPTestSettingsValidationAndReset(void) {
    MPMemoryUserDefaults *defaults = MPMakeIsolatedDefaults();
    MPSettingsStore *store = [[MPSettingsStore alloc] initWithUserDefaults:defaults];

    [defaults setDouble:2.0 forKey:@"cpuRAMRefreshIntervalSeconds"];
    MPAssertInterval(store.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"an unsupported stored refresh should fall back to three seconds");
    MPAssertInterval([defaults doubleForKey:@"cpuRAMRefreshIntervalSeconds"], 2.0,
                     @"reading an unsupported stored refresh should not write to defaults");

    store.cpuRAMRefreshIntervalSeconds = 99.0;
    MPAssertInterval(store.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"an unsupported refresh setter value should use the default");

    [defaults setDouble:-1.0 forKey:@"cpuRAMRefreshIntervalSeconds"];
    MPAssertInterval(store.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"a negative stored CPU and RAM refresh should use its default");
    [defaults setDouble:NAN forKey:@"cpuRAMRefreshIntervalSeconds"];
    MPAssertInterval(store.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"a NaN stored CPU and RAM refresh should use its default");

    [defaults setDouble:-1.0 forKey:@"temperatureRefreshIntervalSeconds"];
    MPAssertInterval(store.temperatureRefreshIntervalSeconds, 30.0,
                     @"a negative stored temperature refresh should use its default");

    [defaults setDouble:NAN forKey:@"temperatureRefreshIntervalSeconds"];
    MPAssertInterval(store.temperatureRefreshIntervalSeconds, 30.0,
                     @"a NaN stored temperature refresh should use its default");

    [defaults setDouble:10.0 forKey:@"temperatureRefreshIntervalSeconds"];
    [defaults setDouble:-300.0 forKey:@"diskRefreshIntervalSeconds"];
    MPAssertInterval(store.diskRefreshIntervalSeconds, 300.0,
                     @"a negative stored disk refresh should use its default");
    MPAssertInterval(store.temperatureRefreshIntervalSeconds, 10.0,
                     @"an invalid disk interval should not alter a valid temperature interval");

    [defaults setDouble:NAN forKey:@"diskRefreshIntervalSeconds"];
    MPAssertInterval(store.diskRefreshIntervalSeconds, 300.0,
                     @"a NaN stored disk refresh should use its default");

    store.temperatureRefreshIntervalSeconds = 2.0;
    store.diskRefreshIntervalSeconds = INFINITY;
    MPAssertInterval(store.temperatureRefreshIntervalSeconds, 30.0,
                     @"an unsupported temperature setter value should use its default");
    MPAssertInterval(store.diskRefreshIntervalSeconds, 300.0,
                     @"a non-finite disk setter value should use its default");

    [defaults setObject:@"Kelvin" forKey:@"temperatureUnit"];
    MPAssert([store.temperatureUnit isEqualToString:MPTemperatureUnitCelsius],
             @"an unsupported unit should fall back to Celsius");
    MPAssert([[defaults storedObjectForKey:@"temperatureUnit"] isEqual:@"Kelvin"],
             @"reading an unsupported unit should not write to defaults");

    [defaults setBool:YES forKey:@"unrelatedSetting"];
    store.showCPU = NO;
    store.showRAM = NO;
    store.showTemperature = YES;
    store.showDisk = YES;
    store.temperatureUnit = MPTemperatureUnitFahrenheit;
    store.cpuRAMRefreshIntervalSeconds = 10.0;
    store.temperatureRefreshIntervalSeconds = 1.0;
    store.diskRefreshIntervalSeconds = 60.0;
    store.hasCompletedOpenAtLoginPrompt = YES;
    [store resetMetricSettings];

    MPAssert(store.showCPU && store.showRAM,
             @"reset should restore CPU and RAM visibility");
    MPAssert(!store.showTemperature && !store.showDisk,
             @"reset should restore temperature and disk visibility");
    MPAssert([store.temperatureUnit isEqualToString:MPTemperatureUnitCelsius],
             @"reset should restore Celsius");
    MPAssertInterval(store.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"reset should restore the three-second refresh");
    MPAssertInterval(store.temperatureRefreshIntervalSeconds, 30.0,
                     @"reset should restore the thirty-second temperature refresh");
    MPAssertInterval(store.diskRefreshIntervalSeconds, 300.0,
                     @"reset should restore the five-minute disk refresh");
    MPAssert([defaults boolForKey:@"unrelatedSetting"],
             @"reset should only remove metric settings");
    MPAssert(store.hasCompletedOpenAtLoginPrompt,
             @"resetting metric settings should preserve the login prompt marker");
    for (NSString *key in @[@"showCPU", @"showRAM", @"showTemperature", @"showDisk",
                            @"temperatureUnit", @"cpuRAMRefreshIntervalSeconds",
                            @"temperatureRefreshIntervalSeconds", @"diskRefreshIntervalSeconds"]) {
        MPAssert([defaults storedObjectForKey:key] == nil,
                 [NSString stringWithFormat:@"reset should remove '%@' so later defaults apply", key]);
    }
}

static void MPTestIntervalDescriptionsAndDefaultSummary(void) {
    MPAssert([MPIntervalDescription(1.0) isEqualToString:@"1 second"] &&
             [MPIntervalDescription(3.0) isEqualToString:@"3 seconds"] &&
             [MPIntervalDescription(60.0) isEqualToString:@"1 minute"] &&
             [MPIntervalDescription(300.0) isEqualToString:@"5 minutes"] &&
             [MPIntervalDescription(90.0) isEqualToString:@"90 seconds"],
             @"intervals should be described in whole seconds or minutes");
    MPAssert([[MPSettingsStore defaultMetricSettingsSummary] isEqualToString:
        @"CPU/RAM: On, every 3 seconds\n"
        @"Temperature: Off, every 30 seconds\n"
        @"Disk: Off, every 5 minutes\n"
        @"Temperature unit: Celsius"],
             @"the defaults summary should list the values Reset restores");

}

static MPRefreshScheduler *MPMakeScheduler(MPFakeMonotonicClock *clock,
                                           NSMutableArray<NSNumber *> *callbacks) {
    return [[MPRefreshScheduler alloc]
        initWithClock:clock
        dueHandler:^(MPRefreshMetric metrics) {
            [callbacks addObject:@(metrics)];
        }];
}

static void MPTestSchedulerIntervals(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 100.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    MPAssertInterval(scheduler.cpuRAMRefreshIntervalSeconds, 3.0,
                     @"the scheduler should default CPU and RAM to three seconds");
    MPAssertInterval(scheduler.temperatureRefreshIntervalSeconds, 30.0,
                     @"the scheduler should default temperature to thirty seconds");
    MPAssertInterval(scheduler.diskRefreshIntervalSeconds, 300.0,
                     @"the scheduler should default disk to five minutes");
    scheduler.activeMetrics = MPRefreshMetricAll;
    [scheduler start];

    MPAssert(callbacks.count == 1 && callbacks.lastObject.unsignedIntegerValue == MPRefreshMetricAll,
             @"all newly active metrics should be due immediately");
    MPAssert(scheduler.isTimerArmed, @"an active scheduler should arm its timer");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"CPU and RAM should define the first deadline");

    clock.time = 102.9;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricNone,
             @"CPU and RAM should not run before three seconds");
    clock.time = 103.0;
    MPAssert([scheduler processDueMetrics] == (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"CPU and RAM should run every three seconds");

    clock.time = 130.0;
    MPRefreshMetric thirtySecondMetrics = [scheduler processDueMetrics];
    MPAssert((thirtySecondMetrics & MPRefreshMetricTemperature) != 0,
             @"temperature should run after thirty seconds");
    MPAssert((thirtySecondMetrics & MPRefreshMetricDisk) == 0,
             @"disk should not run after only thirty seconds");

    clock.time = 400.0;
    MPRefreshMetric threeHundredSecondMetrics = [scheduler processDueMetrics];
    MPAssert((threeHundredSecondMetrics & MPRefreshMetricDisk) != 0,
             @"disk should run after three hundred seconds");
    MPAssert((threeHundredSecondMetrics & MPRefreshMetricTemperature) != 0,
             @"temperature should remain on its fixed interval");

    scheduler.activeMetrics = MPRefreshMetricNone;
    MPAssert(!scheduler.isTimerArmed, @"all metrics off should disarm the timer");
    MPAssert(scheduler.nextDelayAtCurrentTime == MPRefreshSchedulerNoPendingDelay,
             @"all metrics off should have no pending deadline");
    [scheduler stop];
}

static void MPTestSchedulerIntervalChanges(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricCPU;
    [scheduler start];
    MPAssert(callbacks.count == 1, @"CPU should sample when the scheduler starts");

    clock.time = 2.0;
    scheduler.cpuRAMRefreshIntervalSeconds = 10.0;
    MPAssert(callbacks.count == 1, @"lengthening the interval should not sample early");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 8.0,
                     @"lengthening should preserve the original sample time");

    scheduler.cpuRAMRefreshIntervalSeconds = 1.0;
    MPAssert(callbacks.count == 2, @"shortening an overdue interval should sample immediately");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricCPU], 2.0,
                     @"an immediate sample should update the CPU timestamp");

    scheduler.activeMetrics = MPRefreshMetricNone;
    clock.time = 20.0;
    scheduler.activeMetrics = MPRefreshMetricRAM;
    MPAssert(callbacks.lastObject.unsignedIntegerValue == MPRefreshMetricRAM,
             @"a newly enabled metric should sample immediately");

    [scheduler stop];
}

static void MPTestSchedulerConfigurableTemperatureAndDiskIntervals(void) {
    NSArray<NSNumber *> *temperatureIntervals =
        MPSettingsStore.supportedTemperatureRefreshIntervals;
    for (NSNumber *intervalNumber in temperatureIntervals) {
        MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
        clock.time = 100.0;
        NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
        MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
        scheduler.temperatureRefreshIntervalSeconds = intervalNumber.doubleValue;
        scheduler.activeMetrics = MPRefreshMetricTemperature;
        [scheduler start];

        clock.time = 100.0 + intervalNumber.doubleValue - 0.1;
        MPAssert([scheduler processDueMetrics] == MPRefreshMetricNone,
                 @"temperature should not run before its selected interval");
        clock.time = 100.0 + intervalNumber.doubleValue;
        MPAssert([scheduler processDueMetrics] == MPRefreshMetricTemperature,
                 @"temperature should run at each supported selected interval");
        [scheduler stop];
    }

    NSArray<NSNumber *> *diskIntervals = MPSettingsStore.supportedDiskRefreshIntervals;
    for (NSNumber *intervalNumber in diskIntervals) {
        MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
        clock.time = 200.0;
        NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
        MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
        scheduler.diskRefreshIntervalSeconds = intervalNumber.doubleValue;
        scheduler.activeMetrics = MPRefreshMetricDisk;
        [scheduler start];

        clock.time = 200.0 + intervalNumber.doubleValue - 0.1;
        MPAssert([scheduler processDueMetrics] == MPRefreshMetricNone,
                 @"disk should not run before its selected interval");
        clock.time = 200.0 + intervalNumber.doubleValue;
        MPAssert([scheduler processDueMetrics] == MPRefreshMetricDisk,
                 @"disk should run at each supported selected interval");
        [scheduler stop];
    }
}

static void MPTestSchedulerTemperatureAndDiskIntervalChanges(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricTemperature | MPRefreshMetricDisk;
    [scheduler start];

    clock.time = 5.0;
    scheduler.temperatureRefreshIntervalSeconds = 60.0;
    MPAssert(callbacks.count == 1,
             @"lengthening temperature refresh should not sample early");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 55.0,
                     @"lengthening temperature should retain its last sample anchor");

    scheduler.temperatureRefreshIntervalSeconds = 1.0;
    MPAssert(callbacks.count == 2 &&
                 callbacks.lastObject.unsignedIntegerValue == MPRefreshMetricTemperature,
             @"shortening overdue temperature refresh should sample immediately");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricTemperature], 5.0,
                     @"an immediate temperature sample should update its timestamp");

    clock.time = 120.0;
    scheduler.diskRefreshIntervalSeconds = 600.0;
    MPAssert((callbacks.lastObject.unsignedIntegerValue & MPRefreshMetricDisk) == 0,
             @"lengthening disk refresh should not sample disk early");
    scheduler.diskRefreshIntervalSeconds = 60.0;
    MPAssert((callbacks.lastObject.unsignedIntegerValue & MPRefreshMetricDisk) != 0,
             @"shortening overdue disk refresh should sample immediately");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricDisk], 120.0,
                     @"an immediate disk sample should update its timestamp");

    scheduler.temperatureRefreshIntervalSeconds = 2.0;
    scheduler.diskRefreshIntervalSeconds = NAN;
    MPAssertInterval(scheduler.temperatureRefreshIntervalSeconds, 30.0,
                     @"invalid temperature intervals should restore the default");
    MPAssertInterval(scheduler.diskRefreshIntervalSeconds, 300.0,
                     @"invalid disk intervals should restore the default");
    [scheduler stop];
}

static void MPTestSchedulerTemperaturePauseDropsMissedTicks(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.temperatureRefreshIntervalSeconds = 1.0;
    scheduler.activeMetrics = MPRefreshMetricTemperature;
    [scheduler start];
    MPAssert(callbacks.count == 1,
             @"temperature should start its first asynchronous request immediately");

    [scheduler setMetric:MPRefreshMetricTemperature paused:YES];
    MPAssert((scheduler.pausedMetrics & MPRefreshMetricTemperature) != 0,
             @"an in-flight temperature request should be marked paused");
    MPAssert(!scheduler.isTimerArmed,
             @"a paused temperature-only scheduler should fully disarm its timer");
    MPAssert(scheduler.nextDelayAtCurrentTime == MPRefreshSchedulerNoPendingDelay,
             @"a paused temperature-only scheduler should have no deadline");

    clock.time = 20.0;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricNone,
             @"temperature ticks missed during a read should not accumulate");
    [scheduler setMetric:MPRefreshMetricTemperature paused:NO];
    MPAssert(callbacks.count == 1,
             @"resuming temperature should not catch up a missed tick immediately");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricTemperature], 20.0,
                     @"temperature completion should become the new cadence anchor");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 1.0,
                     @"temperature should wait a full interval after completion");

    clock.time = 21.0;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricTemperature,
             @"temperature should resume one interval after completion");
    [scheduler stop];
}

static void MPTestSchedulerPausedTemperatureLeavesOtherDeadlinesArmed(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.temperatureRefreshIntervalSeconds = 1.0;
    scheduler.activeMetrics = MPRefreshMetricCPU | MPRefreshMetricTemperature;
    [scheduler start];
    [scheduler setMetric:MPRefreshMetricTemperature paused:YES];

    MPAssert(scheduler.isTimerArmed,
             @"pausing temperature should leave an active CPU deadline armed");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"paused temperature should not create one-second wake-ups");
    clock.time = 3.0;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricCPU,
             @"CPU should continue while temperature is paused");
    [scheduler stop];
}

static void MPTestSchedulerTemperatureFailureDeferral(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.temperatureRefreshIntervalSeconds = 1.0;
    scheduler.activeMetrics = MPRefreshMetricTemperature;
    [scheduler start];

    [scheduler setMetric:MPRefreshMetricTemperature paused:YES];
    [scheduler deferTemperatureForInterval:300.0];
    [scheduler setMetric:MPRefreshMetricTemperature paused:NO];
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 300.0,
                     @"a failed temperature read should defer the scheduler for five minutes");

    clock.time = 10.0;
    scheduler.activeMetrics = MPRefreshMetricNone;
    MPAssert(!scheduler.isTimerArmed,
             @"disabling the deferred metric should disarm the timer");
    clock.time = 100.0;
    scheduler.activeMetrics = MPRefreshMetricTemperature;
    MPAssert(callbacks.count == 1,
             @"re-enabling temperature should not bypass its failure cooldown");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 200.0,
                     @"temperature deferral should survive disable and re-enable");

    clock.time = 299.9;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricNone,
             @"temperature should remain deferred for the full cooldown");
    clock.time = 300.0;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricTemperature,
             @"temperature should retry when the cooldown expires");
    [scheduler stop];
}

static void MPTestSchedulerCPUWarmUp(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 100.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricCPU;
    [scheduler start];
    MPAssert(callbacks.count == 1, @"the first CPU event should establish its baseline");

    [scheduler prepareCPUWarmUp];
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 1.0,
                     @"CPU warm-up should schedule the first value one second later");
    clock.time = 100.9;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricNone,
             @"CPU warm-up should not finish before one second");
    clock.time = 101.0;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricCPU,
             @"CPU warm-up should finish after one second");

    scheduler.cpuRAMRefreshIntervalSeconds = 10.0;
    [scheduler prepareCPUWarmUp];
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 1.0,
                     @"CPU warm-up should stay one second with a slower normal interval");

    scheduler.cpuRAMRefreshIntervalSeconds = 3.0;
    [scheduler prepareCPUWarmUp];
    scheduler.cpuRAMRefreshIntervalSeconds = 10.0;
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 1.0,
                     @"changing the normal interval should not delay CPU warm-up");
    [scheduler stop];
}

static void MPTestSchedulerCPUWarmUpRejoinsRAMCadence(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 100.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricCPU | MPRefreshMetricRAM;
    [scheduler start];
    [scheduler prepareCPUWarmUp];

    clock.time = 101.0;
    MPAssert([scheduler processDueMetrics] ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"CPU warm-up should refresh RAM on the same timer wake-up");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"CPU and RAM should share one deadline after warm-up");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricCPU], 101.0,
                     @"CPU should retain its truthful warm-up sample time");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricRAM], 101.0,
                     @"RAM should be sampled at the shared warm-up deadline");

    clock.time = 104.0;
    MPAssert([scheduler processDueMetrics] ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"CPU and RAM should remain aligned after CPU warm-up");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"aligned CPU and RAM should need one shared timer wake-up");

    clock.time = 104.1;
    scheduler.cpuRAMRefreshIntervalSeconds = 1.0;
    MPAssert(callbacks.count == 3,
             @"shortening the interval should not repeat a just-finished shared sample");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 0.9,
                     @"shortening should use the truthful shared sample timestamp");
    [scheduler stop];
}

static void MPTestSchedulerLateRAMActivationRejoinsCPUCadence(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 100.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricCPU;
    [scheduler start];

    clock.time = 101.0;
    scheduler.activeMetrics = MPRefreshMetricCPU | MPRefreshMetricRAM;
    MPAssert(callbacks.lastObject.unsignedIntegerValue ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"enabling RAM later should refresh CPU on the same wake-up");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricCPU], 101.0,
                     @"late RAM activation should realign the CPU timestamp");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricRAM], 101.0,
                     @"late RAM activation should record a shared RAM timestamp");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"late RAM activation should leave one shared deadline");

    clock.time = 104.0;
    MPAssert([scheduler processDueMetrics] ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"CPU and late-enabled RAM should remain aligned");
    [scheduler stop];
}

static void MPTestSchedulerLateRAMActivationPreservesCPUWarmUp(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 100.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricCPU;
    [scheduler start];
    [scheduler prepareCPUWarmUp];

    clock.time = 100.2;
    scheduler.activeMetrics = MPRefreshMetricCPU | MPRefreshMetricRAM;
    MPAssert(callbacks.lastObject.unsignedIntegerValue == MPRefreshMetricRAM,
             @"enabling RAM should not finish an in-progress CPU warm-up early");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricCPU], 100.0,
                     @"late RAM activation should preserve the CPU baseline time");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricRAM], 100.2,
                     @"late RAM activation should still sample RAM immediately");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 0.8,
                     @"the original CPU warm-up deadline should remain armed");

    clock.time = 101.0;
    MPAssert([scheduler processDueMetrics] ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"CPU warm-up completion should realign late-enabled RAM");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricCPU], 101.0,
                     @"CPU should finish warm-up at its original deadline");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricRAM], 101.0,
                     @"RAM should rejoin CPU when warm-up finishes");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"CPU and RAM should share a normal deadline after warm-up");
    [scheduler stop];
}

static void MPTestSchedulerLateCPUActivationRejoinsRAMCadence(void) {
    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 200.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricRAM;
    [scheduler start];

    clock.time = 201.0;
    scheduler.activeMetrics = MPRefreshMetricCPU | MPRefreshMetricRAM;
    MPAssert(callbacks.lastObject.unsignedIntegerValue ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"enabling CPU later should refresh RAM on the same wake-up");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricCPU], 201.0,
                     @"late CPU activation should record a shared CPU timestamp");
    MPAssertInterval([scheduler lastSampleTimeForMetric:MPRefreshMetricRAM], 201.0,
                     @"late CPU activation should realign the RAM timestamp");
    MPAssertInterval(scheduler.nextDelayAtCurrentTime, 3.0,
                     @"late CPU activation should leave one shared deadline");

    clock.time = 204.0;
    MPAssert([scheduler processDueMetrics] ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"RAM and late-enabled CPU should remain aligned");
    [scheduler stop];
}

static void MPTestSchedulerTimerFires(void) {
    __block NSUInteger callbackCount = 0;
    __block BOOL callbacksWereOnMainThread = YES;
    MPRefreshScheduler *scheduler = [[MPRefreshScheduler alloc]
        initWithDueHandler:^(MPRefreshMetric metrics) {
            (void)metrics;
            callbacksWereOnMainThread &= NSThread.isMainThread;
            callbackCount += 1;
        }];
    scheduler.cpuRAMRefreshIntervalSeconds = 1.0;
    scheduler.activeMetrics = MPRefreshMetricCPU;
    [scheduler start];
    MPAssert(callbackCount == 1, @"starting should sample immediately");

    // The second sample was scheduled by start, the third from inside the
    // timer's own callback, which is how every later one is scheduled.
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8.0];
    while (callbackCount < 3 && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    MPAssert(callbackCount == 3 && callbacksWereOnMainThread,
             @"the real timer should keep delivering samples on the main thread");
    [scheduler stop];
}

static void MPTestSchedulerTimerFiresDuringModalRunLoop(void) {
    // Sparkle shows "You're up to date" with a modal alert from a block on the
    // main dispatch queue. That queue delivers nothing until the alert closes,
    // while the alert's run loop keeps serving the common modes.
    CFStringRef modalMode = CFSTR("MPTestModalRunLoopMode");
    CFRunLoopAddCommonMode(CFRunLoopGetMain(), modalMode);

    __block NSUInteger callbackCount = 0;
    MPRefreshScheduler *scheduler = [[MPRefreshScheduler alloc]
        initWithDueHandler:^(MPRefreshMetric metrics) {
            (void)metrics;
            callbackCount += 1;
        }];
    scheduler.cpuRAMRefreshIntervalSeconds = 1.0;
    scheduler.activeMetrics = MPRefreshMetricCPU;
    [scheduler start];

    __block BOOL modalFinished = NO;
    __block NSUInteger samplesDuringModal = 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSUInteger countBefore = callbackCount;
        // The next sample is due after one second; the rest is room for a busy machine.
        CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 6.0;
        while (callbackCount == countBefore && CFAbsoluteTimeGetCurrent() < deadline) {
            CFRunLoopRunInMode(modalMode, 0.05, true);
        }
        samplesDuringModal = callbackCount - countBefore;
        modalFinished = YES;
    });

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
    while (!modalFinished && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    MPAssert(modalFinished && samplesDuringModal > 0,
             @"samples should keep arriving while a main-queue block runs a modal run loop");
    [scheduler stop];
}

static void MPTestSchedulerLeewayAndExplicitSamples(void) {
    MPAssertInterval([MPRefreshScheduler leewayForDelay:0.5], 0.1,
                     @"short timer leeway should have a 0.1-second floor");
    MPAssertInterval([MPRefreshScheduler leewayForDelay:3.0], 0.3,
                     @"timer leeway should be ten percent of the delay");
    MPAssertInterval([MPRefreshScheduler leewayForDelay:100.0], 5.0,
                     @"long timer leeway should have a five-second ceiling");

    MPFakeMonotonicClock *clock = [[MPFakeMonotonicClock alloc] init];
    clock.time = 50.0;
    NSMutableArray<NSNumber *> *callbacks = [NSMutableArray array];
    MPRefreshScheduler *scheduler = MPMakeScheduler(clock, callbacks);
    scheduler.activeMetrics = MPRefreshMetricTemperature;
    MPAssert([scheduler processDueMetrics] == MPRefreshMetricTemperature,
             @"an explicit evaluation should sample a newly active metric");
    MPAssert(!scheduler.isTimerArmed,
             @"an explicit evaluation should not arm a stopped scheduler");
    MPAssert([scheduler dueMetricsAtCurrentTime] == MPRefreshMetricNone,
             @"an explicit sample should satisfy the current deadline");
    clock.time = 80.0;
    MPAssert([scheduler dueMetricsAtCurrentTime] == MPRefreshMetricTemperature,
             @"temperature should become due thirty seconds after an explicit sample");
    [scheduler invalidateLastSampleForMetrics:MPRefreshMetricTemperature];
    MPAssert(isnan([scheduler lastSampleTimeForMetric:MPRefreshMetricTemperature]),
             @"invalidating a sample should clear its timestamp");
}

int main(void) {
    @autoreleasepool {
        MPTestSettingsDefaultsAndPersistence();
        MPTestSettingsValidationAndReset();
        MPTestIntervalDescriptionsAndDefaultSummary();
        MPTestSchedulerIntervals();
        MPTestSchedulerIntervalChanges();
        MPTestSchedulerConfigurableTemperatureAndDiskIntervals();
        MPTestSchedulerTemperatureAndDiskIntervalChanges();
        MPTestSchedulerTemperaturePauseDropsMissedTicks();
        MPTestSchedulerPausedTemperatureLeavesOtherDeadlinesArmed();
        MPTestSchedulerTemperatureFailureDeferral();
        MPTestSchedulerCPUWarmUp();
        MPTestSchedulerCPUWarmUpRejoinsRAMCadence();
        MPTestSchedulerLateRAMActivationRejoinsCPUCadence();
        MPTestSchedulerLateRAMActivationPreservesCPUWarmUp();
        MPTestSchedulerLateCPUActivationRejoinsRAMCadence();
        MPTestSchedulerLeewayAndExplicitSamples();
        MPTestSchedulerTimerFires();
        MPTestSchedulerTimerFiresDuringModalRunLoop();

        if (MPFailureCount > 0) {
            fprintf(stderr, "%lu settings/scheduler test(s) failed\n",
                    (unsigned long)MPFailureCount);
            return 1;
        }

        puts("All settings and scheduler tests passed.");
    }
    return 0;
}

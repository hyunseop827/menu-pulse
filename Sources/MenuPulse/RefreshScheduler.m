#import "RefreshScheduler.h"

#import "SettingsStore.h"

const NSTimeInterval MPRefreshSchedulerNoPendingDelay = DBL_MAX;

// A disarmed timer waits this long. Core Foundation recommends one repeating
// timer with a very long interval, moved with CFRunLoopTimerSetNextFireDate,
// for a timer that fires at varying times.
static const CFTimeInterval MPRefreshTimerIdleInterval = 10.0 * 365.0 * 24.0 * 60.0 * 60.0;

@interface MPSystemMonotonicClock : NSObject <MPMonotonicClock>
@end

@implementation MPSystemMonotonicClock

- (NSTimeInterval)monotonicTime {
    return NSProcessInfo.processInfo.systemUptime;
}

@end

@interface MPRefreshScheduler ()
@property(nonatomic, strong) id<MPMonotonicClock> clock;
@property(nonatomic, copy) MPRefreshDueHandler dueHandler;
@property(nonatomic, assign) CFRunLoopTimerRef timer;
@property(nonatomic, readwrite, getter=isRunning) BOOL running;
@property(nonatomic, getter=isTimerArmed) BOOL timerArmed;
@property(nonatomic) NSTimeInterval lastCPUTime;
@property(nonatomic) NSTimeInterval cpuWarmUpDeadline;
@property(nonatomic) NSTimeInterval lastRAMTime;
@property(nonatomic) NSTimeInterval lastTemperatureTime;
@property(nonatomic) NSTimeInterval lastDiskTime;
@property(nonatomic) MPRefreshMetric pausedMetrics;
@property(nonatomic) NSTimeInterval temperatureDeferredUntil;
@end

@implementation MPRefreshScheduler

- (instancetype)initWithDueHandler:(MPRefreshDueHandler)dueHandler {
    return [self initWithClock:[[MPSystemMonotonicClock alloc] init] dueHandler:dueHandler];
}

- (instancetype)initWithClock:(id<MPMonotonicClock>)clock
                    dueHandler:(MPRefreshDueHandler)dueHandler {
    self = [super init];
    if (self) {
        _clock = clock;
        _dueHandler = [dueHandler copy];
        _activeMetrics = MPRefreshMetricNone;
        _cpuRAMRefreshIntervalSeconds = MPCPURAMRefreshIntervalDefault;
        _temperatureRefreshIntervalSeconds = MPTemperatureRefreshIntervalDefault;
        _diskRefreshIntervalSeconds = MPDiskRefreshIntervalDefault;
        _lastCPUTime = NAN;
        _cpuWarmUpDeadline = NAN;
        _lastRAMTime = NAN;
        _lastTemperatureTime = NAN;
        _lastDiskTime = NAN;
        _temperatureDeferredUntil = NAN;

        // A run loop timer in the common modes, not a timer on the main
        // dispatch queue: that queue delivers nothing while one of its blocks
        // runs a modal alert, which is how Sparkle shows "You're up to date".
        __weak typeof(self) weakSelf = self;
        _timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + MPRefreshTimerIdleInterval,
            MPRefreshTimerIdleInterval,
            0,
            0,
            ^(CFRunLoopTimerRef timer) {
                (void)timer;
                [weakSelf timerDidFire];
            }
        );
        CFRunLoopAddTimer(CFRunLoopGetMain(), _timer, kCFRunLoopCommonModes);
    }
    return self;
}

- (void)dealloc {
    if (_timer) {
        CFRunLoopTimerInvalidate(_timer);
        CFRelease(_timer);
    }
}

- (void)timerDidFire {
    // Stopping moves the timer far away instead of removing it, so only a
    // running scheduler samples when it fires.
    if (self.running) {
        [self processDueMetrics];
    }
}

- (void)setActiveMetrics:(MPRefreshMetric)activeMetrics {
    MPRefreshMetric validatedMetrics = activeMetrics & MPRefreshMetricAll;
    if (_activeMetrics == validatedMetrics) {
        return;
    }

    MPRefreshMetric changedMetrics = _activeMetrics ^ validatedMetrics;
    MPRefreshMetric disabledMetrics = _activeMetrics & ~validatedMetrics;
    _activeMetrics = validatedMetrics;
    _pausedMetrics &= ~disabledMetrics;
    [self invalidateTimesForMetrics:changedMetrics];

    if (self.running) {
        [self processDueMetrics];
    }
}

- (void)setCpuRAMRefreshIntervalSeconds:(NSTimeInterval)cpuRAMRefreshIntervalSeconds {
    NSTimeInterval validatedInterval =
        [MPSettingsStore isValidCPURAMRefreshInterval:cpuRAMRefreshIntervalSeconds]
        ? cpuRAMRefreshIntervalSeconds
        : MPCPURAMRefreshIntervalDefault;
    if (_cpuRAMRefreshIntervalSeconds == validatedInterval) {
        return;
    }

    _cpuRAMRefreshIntervalSeconds = validatedInterval;
    if (self.running) {
        [self processDueMetrics];
    }
}

- (void)setTemperatureRefreshIntervalSeconds:(NSTimeInterval)temperatureRefreshIntervalSeconds {
    NSTimeInterval validatedInterval =
        [MPSettingsStore isValidTemperatureRefreshInterval:
            temperatureRefreshIntervalSeconds]
        ? temperatureRefreshIntervalSeconds
        : MPTemperatureRefreshIntervalDefault;
    if (_temperatureRefreshIntervalSeconds == validatedInterval) {
        return;
    }

    _temperatureRefreshIntervalSeconds = validatedInterval;
    if (self.running) {
        [self processDueMetrics];
    }
}

- (void)setDiskRefreshIntervalSeconds:(NSTimeInterval)diskRefreshIntervalSeconds {
    NSTimeInterval validatedInterval =
        [MPSettingsStore isValidDiskRefreshInterval:diskRefreshIntervalSeconds]
        ? diskRefreshIntervalSeconds
        : MPDiskRefreshIntervalDefault;
    if (_diskRefreshIntervalSeconds == validatedInterval) {
        return;
    }

    _diskRefreshIntervalSeconds = validatedInterval;
    if (self.running) {
        [self processDueMetrics];
    }
}

- (void)start {
    if (self.running) {
        return;
    }

    self.running = YES;
    [self processDueMetrics];
}

- (void)stop {
    if (!self.running) {
        return;
    }

    self.running = NO;
    [self disarmTimer];
}

- (MPRefreshMetric)processDueMetrics {
    NSTimeInterval now = self.clock.monotonicTime;
    MPRefreshMetric dueMetrics = [self dueMetricsAtTime:now];
    if (dueMetrics != MPRefreshMetricNone) {
        [self markMetrics:dueMetrics sampledAtTime:now];
        self.dueHandler(dueMetrics);
    }

    if (self.running) {
        [self scheduleNextTimerAtTime:self.clock.monotonicTime];
    }
    return dueMetrics;
}

- (void)prepareCPUWarmUp {
    if ((self.activeMetrics & MPRefreshMetricCPU) == 0) {
        return;
    }

    NSTimeInterval now = self.clock.monotonicTime;
    self.lastCPUTime = now;
    self.cpuWarmUpDeadline = now + 1.0;
    if (self.running) {
        [self scheduleNextTimerAtTime:now];
    }
}

- (void)invalidateLastSampleForMetrics:(MPRefreshMetric)metrics {
    [self invalidateTimesForMetrics:(metrics & MPRefreshMetricAll)];
    if (self.running) {
        [self processDueMetrics];
    }
}

- (void)setMetric:(MPRefreshMetric)metric paused:(BOOL)paused {
    MPRefreshMetric metrics = metric & MPRefreshMetricAll;
    if (paused) {
        metrics &= self.activeMetrics;
    }
    if (metrics == MPRefreshMetricNone) {
        return;
    }

    MPRefreshMetric updatedPausedMetrics = paused
        ? self.pausedMetrics | metrics
        : self.pausedMetrics & ~metrics;
    if (self.pausedMetrics == updatedPausedMetrics) {
        return;
    }

    MPRefreshMetric resumedMetrics = self.pausedMetrics & ~updatedPausedMetrics;
    self.pausedMetrics = updatedPausedMetrics;
    if (resumedMetrics != MPRefreshMetricNone) {
        [self markMetrics:(resumedMetrics & self.activeMetrics)
            sampledAtTime:self.clock.monotonicTime];
    }

    if (self.running) {
        [self scheduleNextTimerAtTime:self.clock.monotonicTime];
    }
}

- (void)deferTemperatureForInterval:(NSTimeInterval)interval {
    if (!isfinite(interval) || interval < 0.0) {
        return;
    }

    NSTimeInterval deferredUntil = self.clock.monotonicTime + interval;
    if (isnan(self.temperatureDeferredUntil) || deferredUntil > self.temperatureDeferredUntil) {
        self.temperatureDeferredUntil = deferredUntil;
    }

    if (self.running) {
        [self scheduleNextTimerAtTime:self.clock.monotonicTime];
    }
}

- (MPRefreshMetric)dueMetricsAtCurrentTime {
    return [self dueMetricsAtTime:self.clock.monotonicTime];
}

- (NSTimeInterval)nextDelayAtCurrentTime {
    return [self nextDelayAtTime:self.clock.monotonicTime];
}

- (NSTimeInterval)lastSampleTimeForMetric:(MPRefreshMetric)metric {
    switch (metric) {
        case MPRefreshMetricCPU:
            return self.lastCPUTime;
        case MPRefreshMetricRAM:
            return self.lastRAMTime;
        case MPRefreshMetricTemperature:
            return self.lastTemperatureTime;
        case MPRefreshMetricDisk:
            return self.lastDiskTime;
        default:
            return NAN;
    }
}

+ (NSTimeInterval)leewayForDelay:(NSTimeInterval)delay {
    return MIN(MAX(delay * 0.1, 0.1), 5.0);
}

- (MPRefreshMetric)dueMetricsAtTime:(NSTimeInterval)now {
    MPRefreshMetric dueMetrics = MPRefreshMetricNone;
    if ([self metric:MPRefreshMetricCPU isDueAtTime:now]) {
        dueMetrics |= MPRefreshMetricCPU;
    }
    if ([self metric:MPRefreshMetricRAM isDueAtTime:now]) {
        dueMetrics |= MPRefreshMetricRAM;
    }
    if ([self metric:MPRefreshMetricTemperature isDueAtTime:now]) {
        dueMetrics |= MPRefreshMetricTemperature;
    }
    if ([self metric:MPRefreshMetricDisk isDueAtTime:now]) {
        dueMetrics |= MPRefreshMetricDisk;
    }

    // CPU and RAM use the same sampling interval. If one is enabled later, its
    // first sample would otherwise leave the two metrics on separate deadlines
    // and double the number of timer wake-ups. Sample both whenever either is
    // due so their cadence stays aligned.
    MPRefreshMetric cpuRAMMetrics = MPRefreshMetricCPU | MPRefreshMetricRAM;
    BOOL bothCPURAMMetricsCanRun =
        [self metricCanRun:MPRefreshMetricCPU atTime:now] &&
        [self metricCanRun:MPRefreshMetricRAM atTime:now];
    BOOL cpuWarmUpIsPending =
        !isnan(self.cpuWarmUpDeadline) &&
        (dueMetrics & MPRefreshMetricCPU) == MPRefreshMetricNone;
    if (bothCPURAMMetricsCanRun &&
        !cpuWarmUpIsPending &&
        (dueMetrics & cpuRAMMetrics) != MPRefreshMetricNone) {
        dueMetrics |= cpuRAMMetrics;
    }
    return dueMetrics;
}

- (BOOL)metric:(MPRefreshMetric)metric isDueAtTime:(NSTimeInterval)now {
    if (![self metricCanRun:metric atTime:now]) {
        return NO;
    }

    if (metric == MPRefreshMetricCPU && !isnan(self.cpuWarmUpDeadline)) {
        return now >= self.cpuWarmUpDeadline;
    }

    NSTimeInterval lastSampleTime = [self lastSampleTimeForMetric:metric];
    if (isnan(lastSampleTime)) {
        return YES;
    }

    return now - lastSampleTime >= [self intervalForMetric:metric];
}

- (BOOL)metricCanRun:(MPRefreshMetric)metric atTime:(NSTimeInterval)now {
    if ((self.activeMetrics & metric) == 0 ||
        (self.pausedMetrics & metric) != 0) {
        return NO;
    }

    return metric != MPRefreshMetricTemperature ||
        isnan(self.temperatureDeferredUntil) ||
        now >= self.temperatureDeferredUntil;
}

- (NSTimeInterval)nextDelayAtTime:(NSTimeInterval)now {
    MPRefreshMetric schedulableMetrics = self.activeMetrics & ~self.pausedMetrics;
    if (schedulableMetrics == MPRefreshMetricNone) {
        return MPRefreshSchedulerNoPendingDelay;
    }

    NSTimeInterval delay = MPRefreshSchedulerNoPendingDelay;
    MPRefreshMetric metrics[] = {
        MPRefreshMetricCPU,
        MPRefreshMetricRAM,
        MPRefreshMetricTemperature,
        MPRefreshMetricDisk,
    };
    for (NSUInteger index = 0; index < sizeof(metrics) / sizeof(metrics[0]); index += 1) {
        MPRefreshMetric metric = metrics[index];
        if ((schedulableMetrics & metric) == 0) {
            continue;
        }

        NSTimeInterval metricDeadline;
        if (metric == MPRefreshMetricCPU && !isnan(self.cpuWarmUpDeadline)) {
            metricDeadline = self.cpuWarmUpDeadline;
        } else {
            NSTimeInterval lastSampleTime = [self lastSampleTimeForMetric:metric];
            metricDeadline = isnan(lastSampleTime)
                ? now
                : lastSampleTime + [self intervalForMetric:metric];
        }

        if (metric == MPRefreshMetricTemperature && !isnan(self.temperatureDeferredUntil)) {
            metricDeadline = MAX(metricDeadline, self.temperatureDeferredUntil);
        }
        delay = MIN(delay, MAX(metricDeadline - now, 0.0));
    }
    return delay;
}

- (NSTimeInterval)intervalForMetric:(MPRefreshMetric)metric {
    switch (metric) {
        case MPRefreshMetricCPU:
        case MPRefreshMetricRAM:
            return self.cpuRAMRefreshIntervalSeconds;
        case MPRefreshMetricTemperature:
            return self.temperatureRefreshIntervalSeconds;
        case MPRefreshMetricDisk:
            return self.diskRefreshIntervalSeconds;
        default:
            return MPRefreshSchedulerNoPendingDelay;
    }
}

- (void)markMetrics:(MPRefreshMetric)metrics sampledAtTime:(NSTimeInterval)time {
    if ((metrics & MPRefreshMetricCPU) != 0) {
        self.lastCPUTime = time;
        self.cpuWarmUpDeadline = NAN;
    }
    if ((metrics & MPRefreshMetricRAM) != 0) {
        self.lastRAMTime = time;
    }
    if ((metrics & MPRefreshMetricTemperature) != 0) {
        self.lastTemperatureTime = time;
    }
    if ((metrics & MPRefreshMetricDisk) != 0) {
        self.lastDiskTime = time;
    }
}

- (void)invalidateTimesForMetrics:(MPRefreshMetric)metrics {
    if ((metrics & MPRefreshMetricCPU) != 0) {
        self.lastCPUTime = NAN;
        self.cpuWarmUpDeadline = NAN;
    }
    if ((metrics & MPRefreshMetricRAM) != 0) {
        self.lastRAMTime = NAN;
    }
    if ((metrics & MPRefreshMetricTemperature) != 0) {
        self.lastTemperatureTime = NAN;
    }
    if ((metrics & MPRefreshMetricDisk) != 0) {
        self.lastDiskTime = NAN;
    }
}

- (void)scheduleNextTimerAtTime:(NSTimeInterval)now {
    NSTimeInterval delay = [self nextDelayAtTime:now];
    if (delay == MPRefreshSchedulerNoPendingDelay) {
        [self disarmTimer];
        return;
    }

    // The tolerance lets macOS group this wake-up with others. It applies to
    // the fire date set after it.
    CFRunLoopTimerSetTolerance(self.timer, [self.class leewayForDelay:delay]);
    CFRunLoopTimerSetNextFireDate(self.timer, CFAbsoluteTimeGetCurrent() + delay);
    self.timerArmed = YES;
}

- (void)disarmTimer {
    CFRunLoopTimerSetNextFireDate(self.timer,
                                  CFAbsoluteTimeGetCurrent() + MPRefreshTimerIdleInterval);
    self.timerArmed = NO;
}

@end

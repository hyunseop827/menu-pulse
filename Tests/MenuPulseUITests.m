#import "LoginItemManager.h"
#import "MemoryUserDefaults.h"
#import "MenuPulse.h"
#import "Monitors.h"
#import "RefreshSchedulerTesting.h"
#import "SettingsStore.h"
#import "SettingsWindowController.h"
#import "TemperatureReader.h"
#import "TestAssert.h"
#import "Updater.h"

static NSUInteger MPLegacyMigrationCallCount = 0;

@interface MPMenuPulse (UITesting)
@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) MPSettingsStore *settingsStore;
@property(nonatomic, strong) MPLoginItemManager *loginItemManager;
@property(nonatomic, strong) MPRefreshScheduler *refreshScheduler;
@property(nonatomic, strong) MPCPUMonitor *cpuMonitor;
@property(nonatomic, strong, nullable) MPSettingsWindowController *settingsWindowController;
@property(nonatomic, strong, nullable) NSNumber *cachedCPU;
@property(nonatomic, strong, nullable) NSNumber *cachedRAM;
@property(nonatomic, strong, nullable) NSNumber *cachedTemperature;
@property(nonatomic, strong, nullable) NSNumber *cachedDisk;
@property(nonatomic, strong, nullable) NSNumber *cachedDiskAvailableBytes;
@property(nonatomic, strong, nullable) MPTemperatureReader *temperatureReader;
@property(nonatomic) BOOL temperatureReadInFlight;
@property(nonatomic) BOOL cachedLoginEnabled;
@property(nonatomic) BOOL screensAsleep;
@property(nonatomic) BOOL sessionInactive;
@property(nonatomic, strong) MPUpdater *updater;
@property(nonatomic) BOOL updatesEnabled;
- (void)applicationDidFinishLaunching:(NSNotification *)notification;
- (MPSettingsWindowController *)activeSettingsWindowController;
- (void)showSettings;
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag;
- (NSArray<NSString *> *)statusRows;
- (NSString *)statusTooltip;
- (void)updateStatusImage;
- (void)requestTemperatureRead;
- (void)releaseTemperatureReaderIfDisabled;
- (void)handleOpenAtLoginPromptIfNeeded;
- (void)scheduleOpenAtLoginPrompt;
- (void)refreshLoginStateFromSystem;
- (BOOL)areScreensAsleep;
- (void)refreshMetrics:(MPRefreshMetric)metrics;
- (void)settingsWindowController:(MPSettingsWindowController *)controller
      didRequestLoginEnabled:(BOOL)enabled;
- (void)settingsWindowControllerDidChangeMetrics:(MPSettingsWindowController *)controller;
- (void)settingsWindowControllerDidChangeRefreshIntervals:
    (MPSettingsWindowController *)controller;
- (void)settingsWindowControllerDidRequestResetDefaults:
    (MPSettingsWindowController *)controller;
- (void)settingsWindowControllerDidRequestUpdateCheck:(MPSettingsWindowController *)controller;
@end

@interface MPTestMenuPulse : MPMenuPulse
@property(nonatomic) BOOL initiallyAsleep;
@end

@implementation MPTestMenuPulse
- (BOOL)areScreensAsleep { return self.initiallyAsleep; }
@end

@interface MPFakeCPUMonitor : MPCPUMonitor
@property(nonatomic) BOOL baseline;
@property(nonatomic) NSUInteger sampleCount;
@end

@implementation MPFakeCPUMonitor
- (BOOL)hasBaseline { return self.baseline; }
- (NSNumber *)usagePercent {
    self.sampleCount += 1;
    if (!self.baseline) {
        self.baseline = YES;
        return nil;
    }
    return @25.0;
}
- (void)reset { self.baseline = NO; }
@end

@interface MPFakeClock : NSObject <MPMonotonicClock>
@property(nonatomic) NSTimeInterval now;
@end

@interface MPTemperatureReader (UITesting)
- (nullable NSNumber *)readTemperatureCelsius;
@end

@interface MPBlockingTemperatureReader : MPTemperatureReader
@property(nonatomic) dispatch_semaphore_t firstReadStarted;
@property(nonatomic) dispatch_semaphore_t allowFirstReadToFinish;
@property(nonatomic) NSUInteger readCount;
@end

@implementation MPBlockingTemperatureReader
- (instancetype)init {
    self = [super init];
    if (self) {
        _firstReadStarted = dispatch_semaphore_create(0);
        _allowFirstReadToFinish = dispatch_semaphore_create(0);
    }
    return self;
}
- (NSNumber *)readTemperatureCelsius {
    @synchronized (self) {
        self.readCount += 1;
        if (self.readCount == 1) {
            dispatch_semaphore_signal(self.firstReadStarted);
        }
    }
    if (self.readCount == 1) {
        dispatch_semaphore_wait(self.allowFirstReadToFinish, DISPATCH_TIME_FOREVER);
    }
    return @42.0;
}
@end

@implementation MPFakeClock
- (NSTimeInterval)monotonicTime {
    return self.now;
}
@end

@interface MPSettingsWindowController (UITesting)
@property(nonatomic, strong) NSButton *cpuCheckbox;
@property(nonatomic, strong) NSButton *temperatureCheckbox;
@property(nonatomic, strong) NSButton *ramCheckbox;
@property(nonatomic, strong) NSButton *diskCheckbox;
@property(nonatomic, strong) NSButton *loginCheckbox;
@property(nonatomic, strong) NSPopUpButton *cpuRAMRefreshPopup;
@property(nonatomic, strong) NSPopUpButton *temperatureRefreshPopup;
@property(nonatomic, strong) NSPopUpButton *diskRefreshPopup;
@property(nonatomic, strong) NSPopUpButton *temperatureUnitPopup;
@property(nonatomic, strong) NSButton *updateButton;
- (void)metricsChanged:(id)sender;
- (void)temperatureUnitChanged:(id)sender;
- (void)refreshIntervalChanged:(id)sender;
- (void)loginChanged:(id)sender;
- (void)closePressed:(id)sender;
- (void)quitPressed:(id)sender;
- (void)resetDefaultsPressed:(id)sender;
- (void)checkForUpdatesPressed:(id)sender;
@end

@interface MPFakeTemperatureReader : MPTemperatureReader
@property(nonatomic, strong) NSMutableArray<MPTemperatureCompletion> *completions;
@property(nonatomic) NSUInteger invalidateCount;
@end

@implementation MPFakeTemperatureReader
- (instancetype)init {
    self = [super init];
    if (self) {
        _completions = [NSMutableArray array];
    }
    return self;
}
- (void)temperatureCelsiusAsync:(MPTemperatureCompletion)completion {
    [self.completions addObject:[completion copy]];
}
- (void)invalidateHardware {
    self.invalidateCount += 1;
}
@end

static void MPCompleteRead(MPFakeTemperatureReader *reader,
                           NSUInteger index,
                           NSNumber *_Nullable temperature) {
    MPAssert(index < reader.completions.count,
             [NSString stringWithFormat:@"temperature request %lu should exist",
                                        (unsigned long)index]);
    if (index < reader.completions.count) {
        reader.completions[index](temperature);
    }
}

@interface MPFakeLoginItemManager : MPLoginItemManager
- (instancetype)init;
@property(nonatomic) BOOL fakeEnabled;
@property(nonatomic) BOOL fakeRequiresApproval;
@property(nonatomic) BOOL setSucceeds;
@property(nonatomic) NSUInteger setCallCount;
@property(nonatomic) BOOL lastRequestedState;
@property(nonatomic) NSUInteger openSettingsCount;
@property(nonatomic) BOOL autoCompletes;
@property(nonatomic) BOOL fakeReadOnlyLocation;
@property(nonatomic) NSUInteger statusReadCount;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *pendingStates;
@property(nonatomic, strong) NSMutableArray<MPLoginItemUpdateCompletion> *pendingCompletions;
- (void)completeRequestAtIndex:(NSUInteger)index success:(BOOL)success;
@end

@implementation MPFakeLoginItemManager
- (instancetype)init {
    self = [super initWithLegacyMigrationEnabled:NO];
    if (self) {
        _setSucceeds = YES;
        _autoCompletes = YES;
        _pendingStates = [NSMutableArray array];
        _pendingCompletions = [NSMutableArray array];
    }
    return self;
}
- (MPLoginItemStatus)status {
    self.statusReadCount += 1;
    if (self.fakeRequiresApproval) {
        return MPLoginItemStatusRequiresApproval;
    }
    return self.fakeEnabled ? MPLoginItemStatusEnabled : MPLoginItemStatusDisabled;
}
- (void)setEnabled:(BOOL)enabled completion:(MPLoginItemUpdateCompletion)completion {
    self.setCallCount += 1;
    self.lastRequestedState = enabled;
    if (!self.autoCompletes) {
        [self.pendingStates addObject:@(enabled)];
        [self.pendingCompletions addObject:[completion copy]];
        return;
    }
    if (self.setSucceeds) {
        self.fakeEnabled = enabled;
    }
    completion(self.setSucceeds);
}
- (void)completeRequestAtIndex:(NSUInteger)index success:(BOOL)success {
    if (index >= self.pendingCompletions.count) {
        return;
    }
    if (success) {
        self.fakeEnabled = self.pendingStates[index].boolValue;
    }
    self.pendingCompletions[index](success);
}
- (void)openSystemSettings {
    self.openSettingsCount += 1;
}
- (BOOL)canRegisterAtCurrentLocation {
    return !self.fakeReadOnlyLocation;
}
@end

@interface MPAsyncTrackingLoginItemManager : MPLoginItemManager
- (instancetype)init;
@property(nonatomic, strong) NSMutableArray<NSNumber *> *performedStates;
@property(nonatomic) BOOL allOperationsOffMainThread;
@end

@implementation MPAsyncTrackingLoginItemManager
- (instancetype)init {
    self = [super initWithLegacyMigrationEnabled:NO];
    if (self) {
        _performedStates = [NSMutableArray array];
        _allOperationsOffMainThread = YES;
    }
    return self;
}
- (BOOL)performSetEnabled:(BOOL)enabled {
    [NSThread sleepForTimeInterval:0.03];
    @synchronized (self) {
        self.allOperationsOffMainThread &= !NSThread.isMainThread;
        [self.performedStates addObject:@(enabled)];
    }
    return YES;
}
@end

@interface MPLoginItemManager (UITesting)
- (BOOL)performSetEnabled:(BOOL)enabled;
@end

// The real manager at a chosen place, without ServiceManagement.
@interface MPLocatedLoginItemManager : MPLoginItemManager
- (instancetype)initWithBundleURL:(NSURL *)bundleURL;
@property(nonatomic, strong) NSURL *locatedBundleURL;
@property(nonatomic) NSUInteger registerCount;
@end

@implementation MPLocatedLoginItemManager
- (instancetype)initWithBundleURL:(NSURL *)bundleURL {
    self = [super initWithLegacyMigrationEnabled:NO];
    if (self) {
        _locatedBundleURL = bundleURL;
    }
    return self;
}
- (NSURL *)bundleURL {
    return self.locatedBundleURL;
}
- (BOOL)performRegisterModernLoginItem {
    self.registerCount += 1;
    return YES;
}
@end

@interface MPTrackingLoginItemManager : MPLoginItemManager
@end

@implementation MPTrackingLoginItemManager
- (void)migrateLegacyLoginItemIfPossible {
    MPLegacyMigrationCallCount += 1;
}
@end

@interface MPFakeUpdater : MPUpdater
@property(nonatomic) BOOL fakeCanCheckForUpdates;
@property(nonatomic, copy, nullable) NSString *fakePendingUpdateVersion;
@property(nonatomic) BOOL fakeShowingUpdate;
@property(nonatomic) NSUInteger startCount;
@property(nonatomic) NSUInteger checkCount;
@end

@implementation MPFakeUpdater
- (void)start {
    self.startCount += 1;
}
- (void)checkForUpdates {
    self.checkCount += 1;
}
- (BOOL)canCheckForUpdates {
    return self.fakeCanCheckForUpdates;
}
- (nullable NSString *)pendingUpdateVersion {
    return self.fakePendingUpdateVersion;
}
- (BOOL)showingUpdate {
    return self.fakeShowingUpdate;
}
- (void)setFakeCanCheckForUpdates:(BOOL)canCheck {
    _fakeCanCheckForUpdates = canCheck;
    if (self.stateDidChange) {
        self.stateDidChange();
    }
}
- (void)setFakeShowingUpdate:(BOOL)showing {
    _fakeShowingUpdate = showing;
    if (self.stateDidChange) {
        self.stateDidChange();
    }
}
- (void)setFakePendingUpdateVersion:(nullable NSString *)version {
    _fakePendingUpdateVersion = [version copy];
    if (self.stateDidChange) {
        self.stateDidChange();
    }
}
@end

@interface MPFakeSettingsDelegate : NSObject <MPSettingsWindowControllerDelegate>
@property(nonatomic) NSUInteger metricsChangeCount;
@property(nonatomic) NSUInteger unitChangeCount;
@property(nonatomic) NSUInteger intervalChangeCount;
@property(nonatomic) NSUInteger loginChangeCount;
@property(nonatomic) BOOL requestedLoginState;
@property(nonatomic) NSUInteger openLoginItemsCount;
@property(nonatomic) NSUInteger resetCount;
@property(nonatomic) NSUInteger quitCount;
@property(nonatomic) NSUInteger updateCheckCount;
@property(nonatomic) NSUInteger closeCount;
@end

@implementation MPFakeSettingsDelegate
- (void)settingsWindowControllerDidChangeMetrics:(MPSettingsWindowController *)controller {
    (void)controller;
    self.metricsChangeCount += 1;
}
- (void)settingsWindowControllerDidChangeTemperatureUnit:(MPSettingsWindowController *)controller {
    (void)controller;
    self.unitChangeCount += 1;
}
- (void)settingsWindowControllerDidChangeRefreshIntervals:(MPSettingsWindowController *)controller {
    (void)controller;
    self.intervalChangeCount += 1;
}
- (void)settingsWindowController:(MPSettingsWindowController *)controller
      didRequestLoginEnabled:(BOOL)enabled {
    (void)controller;
    self.loginChangeCount += 1;
    self.requestedLoginState = enabled;
}
- (void)settingsWindowControllerDidRequestOpenLoginItems:(MPSettingsWindowController *)controller {
    (void)controller;
    self.openLoginItemsCount += 1;
}
- (void)settingsWindowControllerDidRequestResetDefaults:(MPSettingsWindowController *)controller {
    (void)controller;
    self.resetCount += 1;
}
- (void)settingsWindowControllerDidRequestQuit:(MPSettingsWindowController *)controller {
    (void)controller;
    self.quitCount += 1;
}
- (void)settingsWindowControllerDidRequestUpdateCheck:(MPSettingsWindowController *)controller {
    (void)controller;
    self.updateCheckCount += 1;
}
- (void)settingsWindowControllerDidCloseWindow:(MPSettingsWindowController *)controller {
    (void)controller;
    self.closeCount += 1;
}
@end

static void MPRunMainLoopUntil(BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.0];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                               beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static NSUserDefaults *MPMakeIsolatedDefaults(void) {
    return [[MPMemoryUserDefaults alloc] init];
}

static MPMenuPulse *MPMakePulse(NSUserDefaults *defaults,
                                MPFakeLoginItemManager **managerOut) {
    MPMenuPulse *pulse = [[MPTestMenuPulse alloc] initWithLoginItemMigrationEnabled:NO
                                                                updatesEnabled:NO];
    pulse.updater = [[MPFakeUpdater alloc] init];
    pulse.settingsStore = [[MPSettingsStore alloc] initWithUserDefaults:defaults];
    MPFakeLoginItemManager *manager = [[MPFakeLoginItemManager alloc] init];
    pulse.loginItemManager = manager;
    if (managerOut) {
        *managerOut = manager;
    }
    return pulse;
}

static BOOL MPViewContainsText(NSView *view, NSString *expected) {
    if ([view isKindOfClass:[NSTextField class]] &&
        [[(NSTextField *)view stringValue] isEqualToString:expected]) {
        return YES;
    }
    if ([view isKindOfClass:[NSButton class]] &&
        [[(NSButton *)view title] isEqualToString:expected]) {
        return YES;
    }
    for (NSView *subview in view.subviews) {
        if (MPViewContainsText(subview, expected)) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSNumber *> *MPPopupIntervals(NSPopUpButton *popup) {
    NSMutableArray<NSNumber *> *values = [NSMutableArray array];
    for (NSMenuItem *item in popup.itemArray) {
        NSNumber *value = item.representedObject;
        if ([value isKindOfClass:[NSNumber class]]) {
            [values addObject:value];
        }
    }
    return values;
}

static void MPSelectInterval(NSPopUpButton *popup, NSTimeInterval interval) {
    for (NSMenuItem *item in popup.itemArray) {
        NSNumber *value = item.representedObject;
        if ([value isKindOfClass:[NSNumber class]] && value.doubleValue == interval) {
            [popup selectItem:item];
            return;
        }
    }
}

static void MPTestLoginItemMigrationControl(void) {
    MPLegacyMigrationCallCount = 0;
    (void)[[MPTrackingLoginItemManager alloc] initWithLegacyMigrationEnabled:NO];
    MPAssert(MPLegacyMigrationCallCount == 0,
             @"the benchmark/test initializer should skip legacy login migration");
    (void)[[MPTrackingLoginItemManager alloc] initWithLegacyMigrationEnabled:YES];
    MPAssert(MPLegacyMigrationCallCount == 1,
             @"the production initializer should retain legacy login migration");
}

static void MPTestAsyncLoginItemUpdates(void) {
    MPAsyncTrackingLoginItemManager *manager =
        [[MPAsyncTrackingLoginItemManager alloc] init];
    __block NSUInteger completionCount = 0;
    __block BOOL completionsWereOnMainThread = YES;

    CFAbsoluteTime startedAt = CFAbsoluteTimeGetCurrent();
    [manager setEnabled:NO completion:^(BOOL success) {
        MPAssert(success, @"the first asynchronous login update should succeed");
        completionsWereOnMainThread &= NSThread.isMainThread;
        completionCount += 1;
    }];
    [manager setEnabled:YES completion:^(BOOL success) {
        MPAssert(success, @"the second asynchronous login update should succeed");
        completionsWereOnMainThread &= NSThread.isMainThread;
        completionCount += 1;
    }];
    CFAbsoluteTime callDuration = CFAbsoluteTimeGetCurrent() - startedAt;
    MPAssert(callDuration < 0.05,
             @"asynchronous login updates should return without blocking the UI");

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while (completionCount < 2 && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    MPAssert(completionCount == 2 && completionsWereOnMainThread,
             @"every async login completion should arrive on the main thread");
    MPAssert(manager.allOperationsOffMainThread,
             @"ServiceManagement polling should run away from the main thread");
    MPAssert([manager.performedStates isEqualToArray:@[@NO, @YES]],
             @"rapid login updates should execute in request order");
}

static void MPTestStatusRowsAndTooltip(MPMenuPulse *pulse) {
    pulse.settingsStore.showCPU = YES;
    pulse.settingsStore.showRAM = NO;
    pulse.settingsStore.showTemperature = NO;
    pulse.settingsStore.showDisk = NO;
    pulse.cachedCPU = @12.4;
    MPAssert([[pulse statusRows] isEqualToArray:@[@"CPU: 12%"]],
             @"a single metric should produce one centered status row");

    pulse.cachedCPU = nil;
    MPAssert([[pulse statusRows] isEqualToArray:@[@"CPU: --%"]],
             @"a missing percentage should keep the width of a sampled value");
    pulse.cachedCPU = @12.4;

    pulse.settingsStore.showCPU = NO;
    MPAssert([[pulse statusRows] isEqualToArray:@[@"PULSE"]],
             @"all metrics off should display PULSE");
    MPAssert([[pulse statusTooltip] containsString:@"No metrics enabled"],
             @"the tooltip should say when every metric is off");

    pulse.settingsStore.showCPU = YES;
    pulse.settingsStore.showRAM = YES;
    pulse.settingsStore.showTemperature = YES;
    pulse.settingsStore.showDisk = YES;
    pulse.settingsStore.cpuRAMRefreshIntervalSeconds = 3.0;
    pulse.settingsStore.temperatureRefreshIntervalSeconds = 60.0;
    pulse.settingsStore.diskRefreshIntervalSeconds = 180.0;
    pulse.cachedRAM = @47.6;
    pulse.cachedTemperature = @52.0;
    pulse.cachedDisk = @50.0;
    pulse.cachedDiskAvailableBytes = @(50LL * 1000LL * 1000LL * 1000LL);

    MPAssert([[pulse statusRows] isEqualToArray:@[
        @"CPU: 12%  TEMP: 52\u00B0C", @"RAM: 48%  DISK: 50%",
    ]], @"four metrics should form two rows of CPU/RAM beside TEMP/DISK");
    pulse.settingsStore.showRAM = NO;
    MPAssert([[pulse statusRows] isEqualToArray:@[
        @"CPU: 12%  TEMP: 52\u00B0C", @"          DISK: 50%",
    ]], @"a shorter left column should leave the right column in place");
    pulse.settingsStore.showCPU = NO;
    pulse.settingsStore.showRAM = YES;
    MPAssert([[pulse statusRows] isEqualToArray:@[
        @"RAM: 48%  TEMP: 52\u00B0C", @"          DISK: 50%",
    ]], @"DISK should stay under TEMP when RAM is the only left metric");
    pulse.settingsStore.showCPU = YES;
    pulse.settingsStore.showTemperature = NO;
    MPAssert([[pulse statusRows] isEqualToArray:@[@"CPU: 12%  DISK: 50%", @"RAM: 48%"]],
             @"a shorter right column should leave the left column in place");
    pulse.settingsStore.showTemperature = YES;
    pulse.settingsStore.showRAM = NO;
    pulse.settingsStore.showDisk = NO;
    MPAssert([[pulse statusRows] isEqualToArray:@[@"CPU: 12%", @"TEMP: 52\u00B0C"]],
             @"two metrics from different columns should stack one per row");
    pulse.settingsStore.showCPU = NO;
    pulse.settingsStore.showDisk = YES;
    MPAssert([[pulse statusRows] isEqualToArray:@[@"TEMP: 52\u00B0C", @"DISK: 50%"]],
             @"two right-column metrics should stack one per row");
    pulse.settingsStore.showCPU = YES;
    pulse.settingsStore.showRAM = YES;

    NSString *tooltip = [pulse statusTooltip];
    MPAssert([tooltip containsString:@"CPU:  12% (every 3 seconds)"],
             @"the CPU tooltip should show its configured interval");
    MPAssert([tooltip containsString:@"RAM:  48% (every 3 seconds)"],
             @"the RAM tooltip should show its configured interval");
    MPAssert([tooltip containsString:@"TEMP (hottest sensor):  52\u00B0C (every 1 minute)"],
             @"the TEMP tooltip should identify the hottest sensor and interval");
    MPAssert([tooltip containsString:@"Disk (home volume):  50%"],
             @"the disk tooltip should identify the home volume");
    MPAssert([tooltip containsString:@"(every 3 minutes)"],
             @"the disk tooltip should format intervals in minutes");
    // The size is written the way this Mac's language writes it.
    NSString *freeSpace = [NSByteCountFormatter
        stringFromByteCount:50LL * 1000LL * 1000LL * 1000LL
                 countStyle:NSByteCountFormatterCountStyleFile];
    MPAssert([freeSpace containsString:@"50"] &&
             [tooltip containsString:[NSString stringWithFormat:@"50%%, %@ free (every", freeSpace]],
             @"the disk tooltip should show the free space of the home volume");
    MPAssert(![tooltip containsString:@"No metrics enabled"] &&
             ![tooltip containsString:@"Monitoring paused"],
             @"the tooltip should not mention states that do not apply");
    pulse.cachedDiskAvailableBytes = nil;
    MPAssert([[pulse statusTooltip] containsString:@"50%, -- free (every"],
             @"unknown free space should keep its place in the disk tooltip");
    pulse.cachedDiskAvailableBytes = @(50LL * 1000LL * 1000LL * 1000LL);

    pulse.settingsStore.temperatureUnit = MPTemperatureUnitFahrenheit;
    MPAssert([[pulse statusTooltip] containsString:@"TEMP (hottest sensor): 126\u00B0F"],
             @"Fahrenheit should convert and round the Celsius reading");
    pulse.cachedTemperature = nil;
    MPAssert([[pulse statusRows].firstObject hasSuffix:@"TEMP: --\u00B0F"],
             @"a missing Fahrenheit reading should keep the padded width");
    pulse.settingsStore.temperatureUnit = MPTemperatureUnitCelsius;
    pulse.cachedTemperature = @52.0;

    [pulse updateStatusImage];
    NSStatusBarButton *button = pulse.statusItem.button;
    MPAssert([[button accessibilityLabel] isEqualToString:@"Menu Pulse"],
             @"the menu bar item should have an accessibility label");
    MPAssert([[button accessibilityValue] isEqual:tooltip],
             @"the menu bar accessibility value should match the tooltip");
    MPAssert([[button accessibilityHelp] isEqualToString:@"Opens Menu Pulse settings."],
             @"the menu bar item should explain its action");
}

static void MPTestSettingsWindowControls(void) {
    MPSettingsStore *store = [[MPSettingsStore alloc]
        initWithUserDefaults:MPMakeIsolatedDefaults()];
    MPFakeSettingsDelegate *delegate = [[MPFakeSettingsDelegate alloc] init];
    MPSettingsWindowController *controller = [[MPSettingsWindowController alloc]
        initWithSettingsStore:store
                      delegate:delegate];
    MPAssert([controller.cpuRAMRefreshPopup.itemTitles isEqualToArray:@[
        @"Every 1 second", @"Every 3 seconds", @"Every 10 seconds",
    ]], @"CPU and RAM should offer 1, 3, and 10 seconds");
    MPAssert([controller.temperatureRefreshPopup.itemTitles isEqualToArray:@[
        @"Every 1 second", @"Every 3 seconds", @"Every 10 seconds",
        @"Every 30 seconds", @"Every 1 minute",
    ]], @"temperature should offer five requested intervals");
    MPAssert([controller.diskRefreshPopup.itemTitles isEqualToArray:@[
        @"Every 1 minute", @"Every 3 minutes", @"Every 5 minutes", @"Every 10 minutes",
    ]], @"disk should offer four requested intervals");
    MPAssert([MPPopupIntervals(controller.cpuRAMRefreshPopup) isEqualToArray:@[@1, @3, @10]],
             @"CPU and RAM popup items should store their second values");
    MPAssert([MPPopupIntervals(controller.temperatureRefreshPopup)
        isEqualToArray:@[@1, @3, @10, @30, @60]],
             @"temperature popup items should store their second values");
    MPAssert([MPPopupIntervals(controller.diskRefreshPopup)
        isEqualToArray:@[@60, @180, @300, @600]],
             @"disk popup items should store their second values");
    MPAssert([controller.cpuRAMRefreshPopup.titleOfSelectedItem
        isEqualToString:@"Every 3 seconds"] &&
             [controller.temperatureRefreshPopup.titleOfSelectedItem
        isEqualToString:@"Every 30 seconds"] &&
             [controller.diskRefreshPopup.titleOfSelectedItem
        isEqualToString:@"Every 5 minutes"],
             @"all three refresh popups should select their defaults");

    NSView *content = controller.window.contentView;
    NSArray<NSString *> *requiredText = @[
        @"CPU & RAM refresh", @"Temperature refresh", @"Disk refresh",
        @"Faster temperature updates may use more energy.", @"Open at login",
        @"Reset Defaults", @"Close", @"Quit", @"Check for Updates…",
    ];
    for (NSString *text in requiredText) {
        MPAssert(MPViewContainsText(content, text),
                 [NSString stringWithFormat:@"settings should contain '%@'", text]);
    }

    MPAssert(controller.cpuRAMRefreshPopup.enabled,
             @"CPU/RAM refresh should be enabled when either metric is on");
    MPAssert(!controller.temperatureRefreshPopup.enabled &&
             !controller.temperatureUnitPopup.enabled,
             @"temperature controls should be disabled when temperature is off");
    MPAssert(!controller.diskRefreshPopup.enabled,
             @"disk refresh should be disabled when disk is off");

    controller.cpuCheckbox.state = NSControlStateValueOff;
    controller.ramCheckbox.state = NSControlStateValueOff;
    controller.temperatureCheckbox.state = NSControlStateValueOn;
    controller.diskCheckbox.state = NSControlStateValueOn;
    [controller metricsChanged:nil];
    MPAssert(delegate.metricsChangeCount == 1 && !controller.cpuRAMRefreshPopup.enabled,
             @"turning both CPU and RAM off should disable their popup");
    MPAssert(controller.temperatureRefreshPopup.enabled &&
             controller.temperatureUnitPopup.enabled &&
             controller.diskRefreshPopup.enabled,
             @"enabled metrics should enable their related controls");

    MPSelectInterval(controller.cpuRAMRefreshPopup, 10.0);
    MPSelectInterval(controller.temperatureRefreshPopup, 3.0);
    MPSelectInterval(controller.diskRefreshPopup, 600.0);
    [controller refreshIntervalChanged:controller.cpuRAMRefreshPopup];
    [controller refreshIntervalChanged:controller.temperatureRefreshPopup];
    [controller refreshIntervalChanged:controller.diskRefreshPopup];
    MPAssert(store.cpuRAMRefreshIntervalSeconds == 10.0 &&
             store.temperatureRefreshIntervalSeconds == 3.0 &&
             store.diskRefreshIntervalSeconds == 600.0,
             @"each popup should persist only its selected interval");
    MPAssert(delegate.intervalChangeCount == 3,
             @"each interval selection should notify orchestration");

    [controller.temperatureUnitPopup selectItemAtIndex:1];
    [controller temperatureUnitChanged:controller.temperatureUnitPopup];
    MPAssert([store.temperatureUnit isEqualToString:MPTemperatureUnitFahrenheit] &&
             delegate.unitChangeCount == 1,
             @"choosing Fahrenheit should persist it and notify orchestration");

    controller.loginCheckbox.state = NSControlStateValueOff;
    [controller loginChanged:nil];
    MPAssert(delegate.loginChangeCount == 1 && !delegate.requestedLoginState,
             @"turning Open at login off should be sent without an automatic re-enable");

    MPAssert([[controller.temperatureUnitPopup accessibilityLabel]
        isEqualToString:@"Temperature unit"],
             @"temperature unit should have an accessibility label");
    MPAssert([[controller.temperatureUnitPopup accessibilityHelp]
        isEqualToString:@"Choose Celsius or Fahrenheit for temperature."],
             @"temperature unit should have VoiceOver help");
    MPAssert([[controller.cpuRAMRefreshPopup accessibilityLabel]
        isEqualToString:@"CPU and RAM refresh interval"],
             @"CPU/RAM refresh should have an accessibility label");
    MPAssert([[controller.temperatureRefreshPopup accessibilityLabel]
        isEqualToString:@"Temperature refresh interval"],
             @"temperature refresh should have an accessibility label");
    MPAssert([[controller.diskRefreshPopup accessibilityLabel]
        isEqualToString:@"Disk refresh interval"],
             @"disk refresh should have an accessibility label");
    MPAssert([[controller.temperatureRefreshPopup accessibilityHelp]
        containsString:@"hottest temperature sensor"] &&
             [[controller.diskRefreshPopup accessibilityHelp]
        containsString:@"home volume"],
             @"metric popup help should identify what is measured");

    [controller showSettingsWindow];
    [content layoutSubtreeIfNeeded];
    NSRect rootFrame = content.subviews.firstObject.frame;
    MPAssert(fabs(NSMaxY(rootFrame) - (NSHeight(content.bounds) - 18.0)) < 0.5 &&
             NSMinY(rootFrame) >= 17.5 && NSMinY(rootFrame) < 19.5,
             @"the settings window should fit its controls with equal top and bottom margins");
    // The test binary embeds Tests/MenuPulseUITests-Info.plist.
    MPAssert(MPViewContainsText(content, @"Version 9.8.7"),
             @"settings should display this executable's bundle version");
    [controller checkForUpdatesPressed:nil];
    MPAssert(delegate.updateCheckCount == 1,
             @"Check for Updates should ask orchestration to check only on click");
    controller.updateCheckEnabled = NO;
    MPAssert([controller.updateButton.title isEqualToString:@"Check for Updates…"] &&
             !controller.updateButton.enabled,
             @"the update button should ignore clicks while Sparkle is busy");
    controller.updateCheckEnabled = YES;
    MPAssert(controller.updateButton.enabled, @"the update button should be enabled again");
    MPAssert(controller.window.isVisible, @"show should display the settings window");
    [controller closePressed:nil];
    MPAssert(!controller.window.isVisible && delegate.closeCount == 1,
             @"Close should hide only the settings window and report it");

    [controller showSettingsWindow];
    [controller.window cancelOperation:nil];
    MPAssert(!controller.window.isVisible && delegate.closeCount == 2,
             @"Escape should close the settings window");

    [controller showSettingsWindow];
    NSEvent *commandW = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                         location:NSZeroPoint
                                    modifierFlags:NSEventModifierFlagCommand
                                        timestamp:0
                                     windowNumber:controller.window.windowNumber
                                          context:nil
                                       characters:@"w"
                      charactersIgnoringModifiers:@"w"
                                        isARepeat:NO
                                          keyCode:13];
    MPAssert([controller.window performKeyEquivalent:commandW] &&
             !controller.window.isVisible && delegate.closeCount == 3,
             @"Command-W should close the settings window without a main menu");

    [controller showSettingsWindow];
    NSEvent *capsLockCommandW = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                                 location:NSZeroPoint
                                            modifierFlags:NSEventModifierFlagCommand |
                                                          NSEventModifierFlagCapsLock
                                                timestamp:0
                                             windowNumber:controller.window.windowNumber
                                                  context:nil
                                               characters:@"W"
                              charactersIgnoringModifiers:@"W"
                                                isARepeat:NO
                                                  keyCode:13];
    MPAssert([controller.window performKeyEquivalent:capsLockCommandW] &&
             !controller.window.isVisible && delegate.closeCount == 4,
             @"Command-W should close the settings window while Caps Lock is on");

    [controller showSettingsWindow];
    NSEvent *commandShiftW = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                              location:NSZeroPoint
                                         modifierFlags:NSEventModifierFlagCommand |
                                                       NSEventModifierFlagShift
                                             timestamp:0
                                          windowNumber:controller.window.windowNumber
                                               context:nil
                                            characters:@"W"
                           charactersIgnoringModifiers:@"W"
                                             isARepeat:NO
                                               keyCode:13];
    MPAssert(![controller.window performKeyEquivalent:commandShiftW] &&
             controller.window.isVisible,
             @"other Command-W combinations should not close the settings window");

    // AppKit restores a saved position exactly only on the display it opens
    // new windows on; a position on another display is moved onto that one.
    NSRect visibleFrame = NSScreen.mainScreen.visibleFrame;
    [controller.window setFrameOrigin:NSMakePoint(NSMinX(visibleFrame) + 120,
                                                  NSMinY(visibleFrame) + 140)];
    NSPoint movedOrigin = controller.window.frame.origin;
    [controller closeSettingsWindow];
    MPSettingsWindowController *reopened = [[MPSettingsWindowController alloc]
        initWithSettingsStore:store delegate:delegate];
    MPAssert(NSEqualPoints(reopened.window.frame.origin, movedOrigin) &&
             [reopened.window.frameAutosaveName isEqualToString:@"MenuPulseSettings"],
             @"Settings reopened right after closing should restore and keep saving its position");
}

static void MPTestConfirmationAlerts(void) {
    MPSettingsStore *store = [[MPSettingsStore alloc]
        initWithUserDefaults:MPMakeIsolatedDefaults()];
    MPFakeSettingsDelegate *delegate = [[MPFakeSettingsDelegate alloc] init];
    MPSettingsWindowController *controller = [[MPSettingsWindowController alloc]
        initWithSettingsStore:store delegate:delegate];
    __block NSAlert *capturedAlert = nil;
    __block NSModalResponse response = NSAlertSecondButtonReturn;
    controller.alertRunner = ^NSModalResponse(NSAlert *alert) {
        capturedAlert = alert;
        return response;
    };

    [controller quitPressed:nil];
    MPAssert(delegate.quitCount == 0, @"Cancel should keep Menu Pulse running");
    MPAssert([capturedAlert.messageText isEqualToString:@"Quit Menu Pulse?"],
             @"Quit should use the requested confirmation title");
    MPAssert([capturedAlert.informativeText isEqualToString:
        @"Menu bar monitoring will stop.\nYour Open at login setting will stay unchanged."],
             @"Quit should explain both monitoring and login behavior");
    MPAssert([capturedAlert.buttons[0].title isEqualToString:@"Quit"] &&
             [capturedAlert.buttons[1].title isEqualToString:@"Cancel"],
             @"Quit action should be right/default and Cancel left");
    MPAssert([capturedAlert.buttons[0].keyEquivalent isEqualToString:@"\r"] &&
             [capturedAlert.buttons[1].keyEquivalent isEqualToString:@"\e"],
             @"Quit should map Return to action and Escape to Cancel");
    response = NSAlertFirstButtonReturn;
    [controller quitPressed:nil];
    MPAssert(delegate.quitCount == 1, @"confirmed Quit should notify orchestration");

    response = NSAlertSecondButtonReturn;
    [controller resetDefaultsPressed:nil];
    MPAssert(delegate.resetCount == 0, @"Cancel should preserve settings");
    MPAssert([capturedAlert.messageText isEqualToString:@"Reset all settings?"],
             @"Reset should use the requested confirmation title");
    MPAssert([capturedAlert.informativeText hasPrefix:[MPSettingsStore defaultMetricSettingsSummary]] &&
             [capturedAlert.informativeText containsString:@"CPU/RAM: On, every 3 seconds"] &&
             [capturedAlert.informativeText containsString:@"Open at login will also be turned on"] &&
             [capturedAlert.informativeText containsString:@"may require approval"],
             @"Reset should list the settings it restores");
    MPAssert([capturedAlert.buttons[0].title isEqualToString:@"Reset"] &&
             [capturedAlert.buttons[1].title isEqualToString:@"Cancel"],
             @"Reset action should be right/default and Cancel left");
    MPAssert([capturedAlert.buttons[0].keyEquivalent isEqualToString:@"\r"] &&
             [capturedAlert.buttons[1].keyEquivalent isEqualToString:@"\e"],
             @"Reset should map Return to action and Escape to Cancel");
    response = NSAlertFirstButtonReturn;
    [controller resetDefaultsPressed:nil];
    MPAssert(delegate.resetCount == 1, @"confirmed Reset should notify orchestration");

    response = NSAlertSecondButtonReturn;
    BOOL enable = [controller runOpenAtLoginPrompt];
    MPAssert(!enable && [capturedAlert.messageText isEqualToString:@"Open Menu Pulse at Login?"],
             @"Not Now should decline the one-time login prompt");
    MPAssert([capturedAlert.buttons[0].title isEqualToString:@"Enable"] &&
             [capturedAlert.buttons[1].title isEqualToString:@"Not Now"],
             @"Enable should be right/default and Not Now left");
    MPAssert([capturedAlert.buttons[0].keyEquivalent isEqualToString:@"\r"] &&
             [capturedAlert.buttons[1].keyEquivalent isEqualToString:@"\e"],
             @"Enable should be the Return-key default and Not Now should handle Escape");
    response = NSAlertFirstButtonReturn;
    MPAssert([controller runOpenAtLoginPrompt], @"Enable should accept the login prompt");

    [controller showLoginApprovalAlert];
    MPAssert(delegate.openLoginItemsCount == 1,
             @"approval alert should connect to the System Settings action");
}

static void MPTestOpenAtLoginOnboarding(void) {
    MPFakeLoginItemManager *manager = nil;
    MPMenuPulse *notNowPulse = MPMakePulse(MPMakeIsolatedDefaults(), &manager);
    MPSettingsWindowController *notNowController = [notNowPulse activeSettingsWindowController];
    __block NSUInteger promptCount = 0;
    notNowController.alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        promptCount += 1;
        return NSAlertSecondButtonReturn;
    };
    [notNowPulse handleOpenAtLoginPromptIfNeeded];
    [notNowPulse handleOpenAtLoginPromptIfNeeded];
    MPAssert(notNowPulse.settingsStore.hasCompletedOpenAtLoginPrompt && promptCount == 1,
             @"Not Now should be remembered and never prompt again");
    MPAssert(manager.setCallCount == 0,
             @"Not Now should not modify the system login item");

    MPFakeLoginItemManager *enableManager = nil;
    MPMenuPulse *enablePulse = MPMakePulse(MPMakeIsolatedDefaults(), &enableManager);
    MPSettingsWindowController *enableController = [enablePulse activeSettingsWindowController];
    enableController.alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        return NSAlertFirstButtonReturn;
    };
    [enablePulse handleOpenAtLoginPromptIfNeeded];
    MPAssert(enablePulse.settingsStore.hasCompletedOpenAtLoginPrompt &&
             enableManager.setCallCount == 1 && enableManager.lastRequestedState &&
             enableManager.fakeEnabled,
             @"Enable should register login and remember the prompt");

    MPFakeLoginItemManager *existingManager = nil;
    MPMenuPulse *existingPulse = MPMakePulse(MPMakeIsolatedDefaults(), &existingManager);
    existingManager.fakeEnabled = YES;
    [existingPulse start];
    MPAssert(existingPulse.settingsStore.hasCompletedOpenAtLoginPrompt &&
             existingPulse.settingsWindowController == nil,
             @"startup with an existing login item should keep the settings UI lazy");
    [existingPulse.refreshScheduler stop];

    MPFakeLoginItemManager *approvalManager = nil;
    MPMenuPulse *approvalPulse = MPMakePulse(MPMakeIsolatedDefaults(), &approvalManager);
    approvalManager.fakeRequiresApproval = YES;
    approvalManager.autoCompletes = NO;
    [approvalPulse activeSettingsWindowController].alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        return NSAlertFirstButtonReturn;
    };
    [approvalPulse handleOpenAtLoginPromptIfNeeded];
    MPAssert(approvalManager.pendingCompletions.count == 1 &&
             approvalPulse.settingsWindowController == nil,
             @"Enable should start a login request and release the hidden settings UI");

    // The answer arrives later, as it does from the real manager: in a run
    // loop block, here with a temperature result queued right behind it.
    __block NSUInteger approvalAlertCount = 0;
    __block BOOL blockRan = NO;
    __block BOOL blockRanBeforeAlertClosed = NO;
    [approvalPulse activeSettingsWindowController].alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        approvalAlertCount += 1;
        // What a modal alert does until it is answered: serve the run loop.
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
        blockRanBeforeAlertClosed = blockRan;
        return NSAlertFirstButtonReturn;
    };
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
        [approvalManager completeRequestAtIndex:0 success:NO];
    });
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
        blockRan = YES;
    });
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (approvalAlertCount == 0 && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                               beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    MPAssert(approvalAlertCount == 1 && approvalManager.openSettingsCount == 1,
             @"approval-required onboarding should offer System Settings");
    MPAssert(blockRanBeforeAlertClosed,
             @"the open approval alert should not hold back run loop blocks queued along with it");
    MPAssert(approvalPulse.settingsWindowController == nil,
             @"the approval alert should release the hidden settings UI again");

    // An alert that is still on its way belongs to its request.
    MPFakeLoginItemManager *replacedManager = nil;
    MPMenuPulse *replacedPulse = MPMakePulse(MPMakeIsolatedDefaults(), &replacedManager);
    replacedManager.fakeRequiresApproval = YES;
    replacedManager.autoCompletes = NO;
    MPSettingsWindowController *replacedController = [replacedPulse activeSettingsWindowController];
    __block NSUInteger replacedAlertCount = 0;
    replacedController.alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        replacedAlertCount += 1;
        return NSAlertSecondButtonReturn;
    };
    [replacedPulse settingsWindowController:replacedController didRequestLoginEnabled:YES];
    [replacedManager completeRequestAtIndex:0 success:NO];
    MPAssert(replacedAlertCount == 0,
             @"the approval alert should not open inside the login completion");
    [replacedPulse settingsWindowController:replacedController didRequestLoginEnabled:NO];
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false);
    MPAssert(replacedAlertCount == 0 && replacedManager.openSettingsCount == 0,
             @"an approval alert should not open for a request that a newer one replaced");
    [replacedManager completeRequestAtIndex:1 success:YES];
}

static void MPTestRapidLoginChangesDiscardStaleCompletion(void) {
    MPFakeLoginItemManager *manager = nil;
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), &manager);
    manager.fakeEnabled = YES;
    manager.autoCompletes = NO;
    pulse.cachedLoginEnabled = YES;
    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];
    controller.loginEnabled = YES;

    [pulse settingsWindowController:controller didRequestLoginEnabled:NO];
    [pulse showSettings];
    MPAssert(controller.loginCheckbox.state == NSControlStateValueOff,
             @"opening settings during a pending request should keep the requested state");
    [pulse settingsWindowController:controller didRequestLoginEnabled:YES];
    MPAssert(manager.pendingCompletions.count == 2 && controller.loginCheckbox.state,
             @"rapid OFF then ON should queue both operations and show the latest request");

    [manager completeRequestAtIndex:0 success:YES];
    MPAssert(controller.loginCheckbox.state == NSControlStateValueOn &&
             pulse.cachedLoginEnabled,
             @"an older OFF completion must not overwrite the latest ON state");
    [manager completeRequestAtIndex:1 success:YES];
    MPAssert(controller.loginCheckbox.state == NSControlStateValueOn &&
             pulse.cachedLoginEnabled && manager.fakeEnabled,
             @"the latest login completion should synchronize actual system state");

    [controller closeSettingsWindow];
    MPRunMainLoopUntil(^BOOL {
        return pulse.settingsWindowController == nil;
    });
    MPAssert(pulse.settingsWindowController == nil,
             @"closing settings should release its window until it is opened again");
}

static void MPTestActivationRefreshesLoginState(void) {
    MPFakeLoginItemManager *manager = nil;
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), &manager);
    pulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];
    [pulse start];
    manager.fakeEnabled = YES;

    [NSNotificationCenter.defaultCenter
        postNotificationName:NSApplicationDidBecomeActiveNotification
                      object:NSApp];
    MPAssert(pulse.cachedLoginEnabled &&
             controller.loginCheckbox.state == NSControlStateValueOn,
             @"app activation should refresh the open login checkbox from SMAppService");
    MPAssert([[pulse statusTooltip] containsString:@"Open at login: On"],
             @"app activation should refresh the cached tooltip login state");
    NSUInteger readsAfterActivation = manager.statusReadCount;
    for (NSUInteger index = 0; index < 10; index += 1) {
        [pulse updateStatusImage];
    }
    MPAssert(manager.statusReadCount == readsAfterActivation,
             @"rendering repeated samples should not query system login status");
    [pulse refreshLoginStateFromSystem];
    MPAssert(manager.statusReadCount == readsAfterActivation + 1,
             @"refreshing login state should query ServiceManagement once");
    manager.fakeRequiresApproval = YES;
    [pulse refreshLoginStateFromSystem];
    MPAssert([[pulse statusTooltip] containsString:@"Open at login: Needs approval"],
             @"an explicit refresh should update cached approval state");
    [pulse.refreshScheduler stop];
}

static void MPTestResetDefaults(void) {
    MPFakeLoginItemManager *manager = nil;
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), &manager);
    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];
    pulse.settingsStore.showCPU = NO;
    pulse.settingsStore.showRAM = NO;
    pulse.settingsStore.showTemperature = YES;
    pulse.settingsStore.showDisk = YES;
    pulse.settingsStore.temperatureUnit = MPTemperatureUnitFahrenheit;
    pulse.settingsStore.cpuRAMRefreshIntervalSeconds = 10.0;
    pulse.settingsStore.temperatureRefreshIntervalSeconds = 1.0;
    pulse.settingsStore.diskRefreshIntervalSeconds = 60.0;

    [pulse settingsWindowControllerDidRequestResetDefaults:controller];
    MPAssert(pulse.settingsStore.showCPU && pulse.settingsStore.showRAM &&
             !pulse.settingsStore.showTemperature && !pulse.settingsStore.showDisk,
             @"Reset should restore the default metric visibility");
    MPAssert([pulse.settingsStore.temperatureUnit isEqualToString:MPTemperatureUnitCelsius] &&
             pulse.settingsStore.cpuRAMRefreshIntervalSeconds == 3.0 &&
             pulse.settingsStore.temperatureRefreshIntervalSeconds == 30.0 &&
             pulse.settingsStore.diskRefreshIntervalSeconds == 300.0,
             @"Reset should restore unit and all refresh intervals");
    MPAssert(manager.setCallCount == 1 && manager.lastRequestedState &&
             pulse.settingsStore.hasCompletedOpenAtLoginPrompt,
             @"Reset should turn Open at login on, which answers the first-launch question");
}

static void MPTestOpenAtLoginNeedsWritableLocation(void) {
    MPAssert(!MPLoginItemCanRegisterAppAtURL(
                 [NSURL fileURLWithPath:@"/System/Library/CoreServices/Finder.app"]),
             @"an app on a read-only volume, as in the mounted disk image, should not open at login");
    MPAssert(MPLoginItemCanRegisterAppAtURL([NSURL fileURLWithPath:NSTemporaryDirectory()]) &&
             MPLoginItemCanRegisterAppAtURL([NSURL fileURLWithPath:@"/nonexistent/Menu Pulse.app"]),
             @"a writable or unknown location should leave the decision to macOS");

    // The manager itself: where it looks, and that it never registers there.
    MPLocatedLoginItemManager *readOnlyManager = [[MPLocatedLoginItemManager alloc]
        initWithBundleURL:[NSURL fileURLWithPath:@"/System/Library/CoreServices/Finder.app"]];
    MPAssert(!readOnlyManager.canRegisterAtCurrentLocation &&
             ![readOnlyManager performSetEnabled:YES] && readOnlyManager.registerCount == 0,
             @"the login item manager should refuse to register from a read-only volume");
    MPLocatedLoginItemManager *writableManager = [[MPLocatedLoginItemManager alloc]
        initWithBundleURL:[NSURL fileURLWithPath:NSTemporaryDirectory()]];
    MPAssert(writableManager.canRegisterAtCurrentLocation &&
             [writableManager performSetEnabled:YES] && writableManager.registerCount == 1,
             @"the login item manager should register from a writable volume");

    NSUserDefaults *defaults = MPMakeIsolatedDefaults();
    MPFakeLoginItemManager *manager = nil;
    MPMenuPulse *pulse = MPMakePulse(defaults, &manager);
    manager.fakeReadOnlyLocation = YES;
    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];
    __block NSUInteger alertCount = 0;
    __block NSAlert *capturedAlert = nil;
    controller.alertRunner = ^NSModalResponse(NSAlert *alert) {
        alertCount += 1;
        capturedAlert = alert;
        return NSAlertFirstButtonReturn;
    };

    [pulse handleOpenAtLoginPromptIfNeeded];
    MPAssert(alertCount == 0 && manager.setCallCount == 0 &&
             !pulse.settingsStore.hasCompletedOpenAtLoginPrompt,
             @"the one-time question should wait for a copy that can open at login");
    MPAssert(!controller.loginCheckbox.enabled && controller.loginCheckbox.toolTip.length > 0,
             @"Open at login should be unavailable there and say why");
    [pulse settingsWindowController:controller didRequestLoginEnabled:YES];
    MPAssert(manager.setCallCount == 0 && controller.loginCheckbox.state == NSControlStateValueOff,
             @"no login item should be registered from a read-only location");

    [controller resetDefaultsPressed:nil];
    MPAssert(alertCount == 1 &&
             [capturedAlert.informativeText isEqualToString:
                 [MPSettingsStore defaultMetricSettingsSummary]],
             @"Reset should not promise Open at login where it cannot be turned on");
    MPAssert(manager.setCallCount == 0 && !pulse.settingsStore.hasCompletedOpenAtLoginPrompt,
             @"Reset there should leave Open at login and its question alone");

    manager.fakeEnabled = YES;
    [pulse refreshLoginStateFromSystem];
    MPAssert(controller.loginCheckbox.enabled &&
             controller.loginCheckbox.state == NSControlStateValueOn &&
             controller.loginCheckbox.toolTip == nil,
             @"a login item that is already on should stay switchable, without the hint");
    [pulse settingsWindowController:controller didRequestLoginEnabled:NO];
    MPAssert(manager.setCallCount == 1 && !manager.lastRequestedState && !manager.fakeEnabled &&
             !controller.loginCheckbox.enabled && controller.loginCheckbox.toolTip.length > 0,
             @"turning Open at login off should work from any location, and the hint returns");

    // The installed copy shares these preferences and asks at its first launch.
    MPMenuPulse *installedPulse = MPMakePulse(defaults, NULL);
    __block NSUInteger installedPromptCount = 0;
    [installedPulse activeSettingsWindowController].alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        installedPromptCount += 1;
        return NSAlertSecondButtonReturn;
    };
    [installedPulse handleOpenAtLoginPromptIfNeeded];
    MPAssert(installedPromptCount == 1 && installedPulse.settingsStore.hasCompletedOpenAtLoginPrompt &&
             [installedPulse activeSettingsWindowController].loginCheckbox.enabled &&
             [installedPulse activeSettingsWindowController].loginCheckbox.toolTip == nil,
             @"the installed copy should still ask the one-time question");
}

static void MPTestScheduledOpenAtLoginPrompt(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];
    __block NSUInteger promptCount = 0;
    __block BOOL blockRan = NO;
    __block BOOL blockRanBeforePromptClosed = NO;
    controller.alertRunner = ^NSModalResponse(NSAlert *alert) {
        (void)alert;
        promptCount += 1;
        // What a modal alert does until it is answered: serve the run loop.
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
        blockRanBeforePromptClosed = blockRan;
        return NSAlertSecondButtonReturn;
    };

    [pulse scheduleOpenAtLoginPrompt];
    // A temperature result arrives as a run loop block like this one.
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
        blockRan = YES;
    });
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (promptCount == 0 && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    MPAssert(promptCount == 1 && pulse.settingsStore.hasCompletedOpenAtLoginPrompt,
             @"the scheduled first-launch question should be asked once");
    MPAssert(blockRanBeforePromptClosed,
             @"the open question should not hold back run loop blocks queued along with it");
}

static void MPTestResetDefaultsWhileRunning(void) {
    MPFakeLoginItemManager *manager = nil;
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), &manager);
    pulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    pulse.settingsStore.showTemperature = YES;
    pulse.settingsStore.showDisk = YES;
    pulse.settingsStore.cpuRAMRefreshIntervalSeconds = 10.0;
    pulse.settingsStore.diskRefreshIntervalSeconds = 60.0;
    MPFakeTemperatureReader *reader = [[MPFakeTemperatureReader alloc] init];
    pulse.temperatureReader = reader;
    [pulse start];
    MPAssert(pulse.refreshScheduler.activeMetrics == MPRefreshMetricAll &&
             pulse.refreshScheduler.cpuRAMRefreshIntervalSeconds == 10.0,
             @"startup should schedule every enabled metric at its interval");

    [pulse settingsWindowControllerDidRequestResetDefaults:[pulse activeSettingsWindowController]];
    MPAssert(pulse.refreshScheduler.isRunning &&
             pulse.refreshScheduler.activeMetrics ==
                 (MPRefreshMetricCPU | MPRefreshMetricRAM),
             @"Reset should keep monitoring running with the default metrics");
    MPAssert(pulse.refreshScheduler.cpuRAMRefreshIntervalSeconds == 3.0 &&
             pulse.refreshScheduler.diskRefreshIntervalSeconds == 300.0,
             @"Reset should restore the scheduler intervals");
    MPAssert(reader.invalidateCount == 1 && !pulse.temperatureReadInFlight &&
             pulse.cachedTemperature == nil && pulse.cachedDisk == nil,
             @"Reset should cancel the sensor read and drop disabled values");
    [pulse.refreshScheduler stop];
}

static void MPTestSettingsChangesUpdateMonitoring(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    pulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    MPFakeCPUMonitor *cpu = [[MPFakeCPUMonitor alloc] init];
    MPFakeTemperatureReader *reader = [[MPFakeTemperatureReader alloc] init];
    pulse.cpuMonitor = cpu;
    pulse.temperatureReader = reader;
    [pulse start];
    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];

    pulse.settingsStore.showTemperature = YES;
    [pulse settingsWindowControllerDidChangeMetrics:controller];
    MPAssert((pulse.refreshScheduler.activeMetrics & MPRefreshMetricTemperature) != 0 &&
             reader.completions.count == 1 && pulse.temperatureReadInFlight,
             @"turning temperature on should schedule it and start a sensor read");

    pulse.cachedCPU = @40.0;
    pulse.settingsStore.showCPU = NO;
    [pulse settingsWindowControllerDidChangeMetrics:controller];
    MPAssert((pulse.refreshScheduler.activeMetrics & MPRefreshMetricCPU) == 0 &&
             pulse.cachedCPU == nil && !cpu.hasBaseline,
             @"turning CPU off should unschedule it and drop its baseline");

    pulse.settingsStore.showTemperature = NO;
    [pulse settingsWindowControllerDidChangeMetrics:controller];
    MPAssert(reader.invalidateCount == 1 && !pulse.temperatureReadInFlight,
             @"turning temperature off should cancel its in-flight read");

    pulse.settingsStore.cpuRAMRefreshIntervalSeconds = 1.0;
    pulse.settingsStore.temperatureRefreshIntervalSeconds = 10.0;
    pulse.settingsStore.diskRefreshIntervalSeconds = 600.0;
    [pulse settingsWindowControllerDidChangeRefreshIntervals:controller];
    MPAssert(pulse.refreshScheduler.cpuRAMRefreshIntervalSeconds == 1.0 &&
             pulse.refreshScheduler.temperatureRefreshIntervalSeconds == 10.0 &&
             pulse.refreshScheduler.diskRefreshIntervalSeconds == 600.0,
             @"interval changes should reach the scheduler");
    MPAssert([pulse.statusItem.button.toolTip containsString:@"(every 1 second)"] &&
             [[pulse.statusItem.button accessibilityValue] containsString:@"(every 1 second)"],
             @"interval changes should update the menu bar tooltip");
    [pulse.refreshScheduler stop];
}

static void MPTestTemperatureLifecycle(MPMenuPulse *pulse) {
    MPFakeTemperatureReader *reader = [[MPFakeTemperatureReader alloc] init];
    pulse.temperatureReader = reader;
    pulse.settingsStore.showTemperature = YES;
    pulse.refreshScheduler = [[MPRefreshScheduler alloc] initWithDueHandler:^(MPRefreshMetric metrics) {
        (void)metrics;
    }];
    pulse.refreshScheduler.activeMetrics = MPRefreshMetricTemperature;

    [pulse requestTemperatureRead];
    [pulse requestTemperatureRead];
    MPAssert(reader.completions.count == 1 && pulse.temperatureReadInFlight,
             @"a slow temperature read should not overlap another request");
    MPAssert((pulse.refreshScheduler.pausedMetrics & MPRefreshMetricTemperature) != 0,
             @"an in-flight temperature read should pause its scheduler deadline");

    pulse.settingsStore.showTemperature = NO;
    [pulse releaseTemperatureReaderIfDisabled];
    MPAssert(reader.invalidateCount == 1 && !pulse.temperatureReadInFlight,
             @"turning temperature off should cancel UI state and release hardware");
    MPAssert(pulse.temperatureReader == reader,
             @"turning temperature off should preserve the reader cooldown state");
    MPAssert((pulse.refreshScheduler.pausedMetrics & MPRefreshMetricTemperature) == 0,
             @"turning temperature off should clear an in-flight pause");

    pulse.settingsStore.showTemperature = YES;
    pulse.refreshScheduler.activeMetrics = MPRefreshMetricTemperature;
    [pulse requestTemperatureRead];
    MPCompleteRead(reader, 0, @99.0);
    MPAssert(pulse.cachedTemperature == nil && pulse.temperatureReadInFlight,
             @"an older completion should be discarded");
    MPCompleteRead(reader, 1, @55.0);
    MPAssert([pulse.cachedTemperature isEqualToNumber:@55.0] &&
             !pulse.temperatureReadInFlight &&
             (pulse.refreshScheduler.pausedMetrics & MPRefreshMetricTemperature) == 0,
             @"the current completion should apply and resume from completion time");

    [pulse requestTemperatureRead];
    MPCompleteRead(reader, 2, nil);
    NSTimeInterval delay = pulse.refreshScheduler.nextDelayAtCurrentTime;
    MPAssert(delay > 299.0 && delay <= MPTemperatureFailureRetryInterval,
             @"a failed read should defer the scheduler for five minutes");
    MPAssert([[pulse statusTooltip] containsString:@"unavailable (retrying every 5 minutes)"],
             @"a failed sensor read should explain why the value is unavailable");
    [pulse requestTemperatureRead];
    MPAssert([[pulse statusTooltip] containsString:@"warming up"],
             @"a retry should display progress instead of a stale failure");
    MPCompleteRead(reader, 3, @42.0);
    MPAssert(![[pulse statusTooltip] containsString:@"unavailable"],
             @"a successful retry should clear the failure explanation");
}

static void MPTestDisplaySleepAndWake(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    pulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    pulse.settingsStore.showTemperature = YES;
    pulse.settingsStore.showDisk = YES;
    MPFakeCPUMonitor *cpu = [[MPFakeCPUMonitor alloc] init];
    MPFakeTemperatureReader *temperature = [[MPFakeTemperatureReader alloc] init];
    pulse.cpuMonitor = cpu;
    pulse.temperatureReader = temperature;
    [pulse start];
    MPAssert(cpu.sampleCount == 1 && cpu.hasBaseline && pulse.cachedCPU == nil,
             @"startup should establish a CPU baseline");
    MPAssert(temperature.completions.count == 1, @"startup should schedule one sensor read");
    NSTimeInterval warmUpDelay = pulse.refreshScheduler.nextDelayAtCurrentTime;
    MPAssert(warmUpDelay > 0.0 && warmUpDelay <= 1.0,
             @"the first CPU value should follow its baseline after one second, not a full interval");
    pulse.cachedCPU = @90.0;

    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspaceCenter postNotificationName:NSWorkspaceScreensDidSleepNotification object:nil];
    MPAssert(pulse.screensAsleep && !pulse.refreshScheduler.isRunning &&
             !pulse.refreshScheduler.isTimerArmed && !cpu.hasBaseline,
             @"display sleep should stop the timer and invalidate CPU baseline");
    MPAssert(!pulse.temperatureReadInFlight && temperature.invalidateCount == 1 &&
             pulse.cachedCPU == nil && pulse.cachedRAM == nil && pulse.cachedDisk == nil,
             @"display sleep should cancel pending reads and discard old values");
    MPAssert([[pulse statusTooltip] containsString:@"Monitoring paused while displays are asleep"],
             @"the tooltip should explain why the values are blank during display sleep");
    [pulse refreshMetrics:MPRefreshMetricAll];
    [pulse requestTemperatureRead];
    MPAssert(cpu.sampleCount == 1 && temperature.completions.count == 1,
             @"late timer callbacks and explicit temperature reads must do no sampling while asleep");
    MPCompleteRead(temperature, 0, @99.0);
    MPAssert(pulse.cachedTemperature == nil && !pulse.temperatureReadInFlight,
             @"a pre-sleep completion must not restore stale sensor data");
    [workspaceCenter postNotificationName:NSWorkspaceScreensDidSleepNotification object:nil];
    MPAssert(temperature.invalidateCount == 1, @"repeated sleep notifications should be harmless");

    [workspaceCenter postNotificationName:NSWorkspaceScreensDidWakeNotification object:nil];
    MPAssert(!pulse.screensAsleep && pulse.refreshScheduler.isRunning &&
             cpu.sampleCount == 2 && cpu.hasBaseline && pulse.cachedCPU == nil,
             @"wake should establish a fresh CPU baseline before reporting usage");
    MPAssert(temperature.completions.count == 2 && pulse.temperatureReadInFlight,
             @"wake should start a fresh sensor request");
    warmUpDelay = pulse.refreshScheduler.nextDelayAtCurrentTime;
    MPAssert(warmUpDelay > 0.0 && warmUpDelay <= 1.0 &&
             ![[pulse statusTooltip] containsString:@"Monitoring paused"],
             @"wake should bring the first CPU value after one second and drop the paused note");
    MPCompleteRead(temperature, 1, @51.0);
    MPAssert([pulse.cachedTemperature isEqualToNumber:@51.0],
             @"the new post-wake sensor reading should be applied");
    [workspaceCenter postNotificationName:NSWorkspaceScreensDidWakeNotification object:nil];
    MPAssert(cpu.sampleCount == 2, @"repeated wake notifications should not duplicate sampling");
    [pulse.refreshScheduler stop];

    MPTestMenuPulse *asleepPulse = (MPTestMenuPulse *)MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    asleepPulse.initiallyAsleep = YES;
    asleepPulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    MPFakeCPUMonitor *asleepCPU = [[MPFakeCPUMonitor alloc] init];
    asleepPulse.cpuMonitor = asleepCPU;
    [asleepPulse start];
    MPAssert(!asleepPulse.refreshScheduler.isRunning && asleepCPU.sampleCount == 0,
             @"an app launched while displays are already asleep should not sample");
    [asleepPulse settingsWindowControllerDidRequestResetDefaults:[asleepPulse activeSettingsWindowController]];
    MPAssert(!asleepPulse.refreshScheduler.isRunning && asleepCPU.sampleCount == 0,
             @"resetting settings while asleep must not restart monitoring");
    [workspaceCenter postNotificationName:NSWorkspaceScreensDidWakeNotification object:nil];
    MPAssert(asleepPulse.refreshScheduler.isRunning && asleepCPU.sampleCount == 1,
             @"an initially sleeping app should begin sampling at its first wake");
    [asleepPulse.refreshScheduler stop];
}

static void MPTestInactiveSessionPausesMonitoring(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    pulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    MPFakeCPUMonitor *cpu = [[MPFakeCPUMonitor alloc] init];
    pulse.cpuMonitor = cpu;
    [pulse start];
    MPAssert(pulse.refreshScheduler.isRunning && cpu.sampleCount == 1,
             @"monitoring should start in an active session");

    NSNotificationCenter *workspaceCenter = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspaceCenter postNotificationName:NSWorkspaceSessionDidResignActiveNotification object:nil];
    MPAssert(pulse.sessionInactive && !pulse.refreshScheduler.isRunning && !cpu.hasBaseline,
             @"switching to another user should pause monitoring");
    [pulse refreshMetrics:MPRefreshMetricAll];
    MPAssert(cpu.sampleCount == 1, @"an inactive session should not sample");

    [workspaceCenter postNotificationName:NSWorkspaceScreensDidSleepNotification object:nil];
    [workspaceCenter postNotificationName:NSWorkspaceSessionDidBecomeActiveNotification object:nil];
    MPAssert(!pulse.refreshScheduler.isRunning && cpu.sampleCount == 1,
             @"monitoring should stay paused while displays are still asleep");
    [workspaceCenter postNotificationName:NSWorkspaceScreensDidWakeNotification object:nil];
    MPAssert(pulse.refreshScheduler.isRunning && cpu.sampleCount == 2,
             @"monitoring should resume once the session is active and displays are awake");
    [pulse.refreshScheduler stop];
}

static void MPTestReopenShowsSettings(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    pulse.settingsStore.hasCompletedOpenAtLoginPrompt = YES;
    [pulse start];
    MPAssert(NSApp.delegate == (id<NSApplicationDelegate>)pulse,
             @"Menu Pulse should receive application reopen events");
    MPAssert(![pulse applicationShouldHandleReopen:NSApp hasVisibleWindows:NO] &&
             pulse.settingsWindowController.window.isVisible,
             @"opening the app again should show Settings even if the menu bar item is hidden");
    [pulse.settingsWindowController closeSettingsWindow];
    [pulse.refreshScheduler stop];
}

static void MPTestUpdateFlow(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    MPFakeUpdater *updater = (MPFakeUpdater *)pulse.updater;
    [pulse applicationDidFinishLaunching:[NSNotification notificationWithName:@"test" object:nil]];
    MPAssert(updater.startCount == 0,
             @"Sparkle should not start when updates are disabled for tests and benchmarks");
    pulse.updatesEnabled = YES;
    [pulse applicationDidFinishLaunching:[NSNotification notificationWithName:@"test" object:nil]];
    MPAssert(updater.startCount == 1, @"Sparkle should start once the app has launched");

    MPSettingsWindowController *controller = [pulse activeSettingsWindowController];
    MPAssert(!controller.updateButton.enabled,
             @"Check for Updates should be disabled until Sparkle can check");
    updater.fakeCanCheckForUpdates = YES;
    MPAssert(controller.updateButton.enabled,
             @"Check for Updates should follow Sparkle's canCheckForUpdates");
    [controller checkForUpdatesPressed:nil];
    MPAssert(updater.checkCount == 1, @"Check for Updates should start Sparkle's check");

    updater.fakeCanCheckForUpdates = NO;
    MPAssert(!controller.updateButton.enabled, @"a running check should disable the button");
    pulse.settingsWindowController = nil;
    MPSettingsWindowController *reopened = [pulse activeSettingsWindowController];
    MPAssert(!reopened.updateButton.enabled,
             @"Settings opened during a check should show the button disabled");
    updater.fakeCanCheckForUpdates = YES;
    MPAssert(reopened.updateButton.enabled, @"a finished check should enable the button again");

    // A scheduled check's window can open behind other apps: the menu bar item
    // says so, and clicking it brings the window forward instead of Settings.
    [reopened closeSettingsWindow];
    pulse.settingsWindowController = nil;
    NSUInteger checksBeforeReminder = updater.checkCount;
    updater.fakeShowingUpdate = YES;
    updater.fakePendingUpdateVersion = @"9.9.0";
    MPAssert([[pulse statusTooltip] containsString:@"Menu Pulse 9.9.0 is available."] &&
             [[pulse statusTooltip] hasSuffix:@"Click to show the update"] &&
             [[pulse.statusItem.button accessibilityHelp] isEqualToString:
                 @"Shows the Menu Pulse update."],
             @"the tooltip and VoiceOver help should say a click shows the update");
    [pulse showSettings];
    MPAssert(updater.checkCount == checksBeforeReminder + 1 && !pulse.settingsWindowController,
             @"clicking the menu bar item should bring the waiting update forward");
    updater.fakePendingUpdateVersion = nil;
    MPAssert(![[pulse statusTooltip] containsString:@"is available"],
             @"the reminder should disappear once the user has seen the update");
    [pulse showSettings];
    MPAssert(updater.checkCount == checksBeforeReminder + 2 && !pulse.settingsWindowController,
             @"until Sparkle's session ends, clicks should bring its windows forward");
    updater.fakeShowingUpdate = NO;
    MPAssert([[pulse statusTooltip] hasSuffix:@"Click to open settings"] &&
             [[pulse.statusItem.button accessibilityHelp] isEqualToString:
                 @"Opens Menu Pulse settings."],
             @"after the update session the menu bar item should open Settings again");
    [pulse showSettings];
    MPAssert(updater.checkCount == checksBeforeReminder + 2 &&
             pulse.settingsWindowController.window.isVisible,
             @"without a waiting update the menu bar item should open Settings");
    reopened = pulse.settingsWindowController;
    [reopened closeSettingsWindow];

    MPFakeUpdater *replacement = [[MPFakeUpdater alloc] init];
    replacement.fakeCanCheckForUpdates = YES;
    pulse.updater = replacement;
    updater.fakeCanCheckForUpdates = NO;
    MPAssert(reopened.updateButton.enabled,
             @"a replaced updater should no longer change the button");
}

static void MPTestStaleTemperatureFailurePreservesCooldown(void) {
    MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
    MPFakeTemperatureReader *reader = [[MPFakeTemperatureReader alloc] init];
    pulse.temperatureReader = reader;
    pulse.settingsStore.showTemperature = YES;

    MPFakeClock *clock = [[MPFakeClock alloc] init];
    clock.now = 100.0;
    pulse.refreshScheduler = [[MPRefreshScheduler alloc]
        initWithClock:clock
        dueHandler:^(MPRefreshMetric metrics) {
            (void)metrics;
        }];
    pulse.refreshScheduler.activeMetrics = MPRefreshMetricTemperature;
    [pulse requestTemperatureRead];

    pulse.settingsStore.showTemperature = NO;
    [pulse releaseTemperatureReaderIfDisabled];
    pulse.refreshScheduler.activeMetrics = MPRefreshMetricNone;
    MPCompleteRead(reader, 0, nil);

    clock.now = 399.0;
    pulse.settingsStore.showTemperature = YES;
    pulse.refreshScheduler.activeMetrics = MPRefreshMetricTemperature;
    NSTimeInterval delay = pulse.refreshScheduler.nextDelayAtCurrentTime;
    MPAssert(fabs(delay - 1.0) < 0.001,
             @"a stale failed completion should preserve cooldown across OFF/ON");
    MPAssert(!pulse.temperatureReadInFlight,
             @"a stale completion should not restore the canceled in-flight UI state");
}

static void MPTestQueuedTemperatureCancellation(void) {
    MPBlockingTemperatureReader *reader = [[MPBlockingTemperatureReader alloc] init];
    __block NSUInteger firstCompletionCount = 0;
    __block NSUInteger canceledCompletionCount = 0;
    __block NSUInteger finalCompletionCount = 0;

    [reader temperatureCelsiusAsync:^(NSNumber *temperature) {
        (void)temperature;
        firstCompletionCount += 1;
    }];
    long didStart = dispatch_semaphore_wait(
        reader.firstReadStarted,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC)
    );
    MPAssert(didStart == 0, @"the first fake temperature read should start");

    [reader temperatureCelsiusAsync:^(NSNumber *temperature) {
        (void)temperature;
        canceledCompletionCount += 1;
    }];
    [reader invalidateHardware];
    [reader temperatureCelsiusAsync:^(NSNumber *temperature) {
        (void)temperature;
        finalCompletionCount += 1;
    }];
    dispatch_semaphore_signal(reader.allowFirstReadToFinish);

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while (firstCompletionCount + finalCompletionCount < 2 &&
           deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                              beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    MPAssert(reader.readCount == 2,
             @"only the active and post-invalidation temperature reads should touch sensors");
    MPAssert(firstCompletionCount == 1 && finalCompletionCount == 1 &&
             canceledCompletionCount == 0,
             @"a queued pre-invalidation temperature request should be canceled silently");
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];

        MPMenuPulse *pulse = MPMakePulse(MPMakeIsolatedDefaults(), NULL);
        MPTestStatusRowsAndTooltip(pulse);
        MPTestSettingsWindowControls();
        MPTestConfirmationAlerts();
        MPTestOpenAtLoginOnboarding();
        MPTestRapidLoginChangesDiscardStaleCompletion();
        MPTestActivationRefreshesLoginState();
        MPTestResetDefaults();
        MPTestOpenAtLoginNeedsWritableLocation();
        MPTestScheduledOpenAtLoginPrompt();
        MPTestResetDefaultsWhileRunning();
        MPTestSettingsChangesUpdateMonitoring();
        MPTestTemperatureLifecycle(pulse);
        MPTestStaleTemperatureFailurePreservesCooldown();
        MPTestQueuedTemperatureCancellation();
        MPTestDisplaySleepAndWake();
        MPTestInactiveSessionPausesMonitoring();
        MPTestAsyncLoginItemUpdates();
        MPTestLoginItemMigrationControl();
        MPTestReopenShowsSettings();
        MPTestUpdateFlow();

        // AppKit saves window frames and menu bar positions in this test
        // binary's own defaults domain. Remove them here; `make test` also
        // removes the domain if the binary stops early.
        [NSUserDefaults.standardUserDefaults
            removePersistentDomainForName:NSProcessInfo.processInfo.processName];

        if (MPFailureCount != 0) {
            fprintf(stderr, "%lu UI test(s) failed\n", (unsigned long)MPFailureCount);
            return 1;
        }
        fprintf(stdout, "Menu Pulse UI tests passed\n");
    }
    return 0;
}

// SPDX-License-Identifier: BSD-2-Clause-Patent
// PianoPenDaemon: zero-idle-overhead macOS companion daemon for Xiaomi Focus Pen
// Pro (P81c, 0x0022:0x5081), Xiaomi Focus Pen (M80p, 0x0022:0x4D80), and Xiaomi
// Smart Pen on Xiaomi Pad 8 Pro (piano, SM8750).
//
// Factory-verified protocols (extracted from stock HyperOS OS4.0.5.0.XPYCNXM
// sc96231_tx.ko, mca_wireless_revchg.ko, and BluetoothExtension.apk):
//   - IOKit PianoPenCharger watcher (IONotificationPort + IOServiceAddInterestNotification,
//     0.0% idle CPU when detached; zero continuous BLE scanning).
//   - Magnetic auto-connect/pair using exact 6-byte PenMAC read over Qi from SC96231
//     (0x200001de..01e3) on attach / RTX_INT_TX_BLE_CONNECT.
//   - Xiaomi MiPP GATT Service (0000FE10 / FE11 / FE12):
//       17-step non-blocking 120 Hz radio init handshake, OEM configuration
//       (5C squeeze threshold, 5A haptic level, 5F double-tap, 63 slide,
//       59 write texture, 5B IMU twist), instant haptics (5E type 3/4),
//       Find Pen buzz (60), sleep/wake sync (56/61), dock sync (51), and
//       gesture + 3 s long-squeeze handling.
//   - Pure IOKit system sleep/wake (IORegisterForSystemPower, zero AppKit/GPU cost).
//
// 120 Hz FE10/FE11/FE12 radio init sequence, OEM config opcodes, P81c/M80p dual
// model identification, and verified P81c motor tick types adapted from MIT-licensed:
//   - Allenwdk/XiaomiFocusPenPro-WoA (Copyright (c) 2026 uke-woa-repository contributors)
//   - PianoPen Native contributors (Copyright (c) 2026 PianoPen Native contributors)

#import <Foundation/Foundation.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <IOBluetooth/IOBluetooth.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <ApplicationServices/ApplicationServices.h>
#import <signal.h>
#import <time.h>

static NSString *const kPenDefaultsDomain = @"org.piano.pen";
static NSString *const kPenConfigDomain = @"org.piano.pen.config";
static NSString *const kChargerServiceName = @"PianoPenCharger";
static NSString *const kGestureNotificationName = @"org.piano.pen.gesture";
static NSString *const kCommandNotificationName = @"org.piano.pen.command";

static const uint16_t kPenPidP81c = 0x5081u;
static const uint16_t kPenPidM80p = 0x4D80u;
static const NSUInteger kRadioInitStepCount = 17;
static const uint8_t kRadioInitOps[17] = {
    0x61, 0x52, 0x00, 0x01, 0x02, 0x03,
    0x04, 0x30, 0x31, 0x32,
    0x04, 0x30, 0x31, 0x32,
    0x33, 0x51, 0x5F
};
static const uint8_t kRadioInitMinReplyPayload[17] = {
    0, 1, 1, 2, 2, 3,
    1, 0, 0, 0,
    1, 0, 0, 0,
    0, 0, 1
};

// Standard BLE Services & Characteristics
static CBUUID *kBatteryServiceUUID;
static CBUUID *kBatteryLevelCharUUID;
static CBUUID *kDeviceInfoServiceUUID;
static CBUUID *kModelNumberCharUUID;
static CBUUID *kFirmwareRevCharUUID;
static CBUUID *kPnpIdCharUUID;
static CBUUID *kHidServiceUUID;

// Factory-verified Xiaomi MiPP (Xiaomi Pen Protocol) GATT UUIDs
static CBUUID *kMiPPServiceUUID;
static CBUUID *kMiPPWriteCharUUID;
static CBUUID *kMiPPReadNotifyCharUUID;

// Verified MiPP command frames
static const uint8_t kCmdReadPenFeature[]   = {0x01, 0x00};
static const uint8_t kCmdReadChargerState[] = {0x54, 0x00};
static const uint8_t kCmdForceSleepEnter[]  = {0x56, 0x01, 0x01};
static const uint8_t kCmdForceSleepExit[]   = {0x56, 0x01, 0x00};
static const uint8_t kCmdPadScreenOn[]      = {0x61, 0x01, 0x01};
static const uint8_t kCmdPadScreenOff[]     = {0x61, 0x01, 0x00};
static const uint8_t kRespDisconnectAck[]   = {0xD8, 0x00};
static const uint8_t kRespErrorAck[]        = {0xDD, 0x00};

static dispatch_source_t gSigIntSource = nil;
static dispatch_source_t gSigTermSource = nil;

static void installAsyncSafeSignals(void) {
    signal(SIGINT, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    dispatch_queue_t q = dispatch_get_main_queue();
    gSigIntSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, q);
    dispatch_source_set_event_handler(gSigIntSource, ^{
        CFRunLoopStop(CFRunLoopGetMain());
    });
    dispatch_resume(gSigIntSource);

    gSigTermSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, q);
    dispatch_source_set_event_handler(gSigTermSource, ^{
        CFRunLoopStop(CFRunLoopGetMain());
    });
    dispatch_resume(gSigTermSource);
}

static BOOL isXiaomiStylusName(NSString *name) {
    if (!name || name.length == 0) return NO;
    NSString *lower = name.lowercaseString;
    NSArray<NSString *> *keywords = @[
        @"xiaomi focus pen pro",
        @"xiaomi focus pen",
        @"xiaomi smart pen",
        @"xiaomi active pen",
        @"swd lux pen",
        @"n83c pen",
        @"poco focus pen",
        @"poco smart pen",
        @"redmi smart pen",
        @"focus pen",
        @"smart pen",
        @"xiaomi stylus",
        @"mi stylus",
        @"小米焦点触控笔",
        @"小米灵感触控笔",
        @"m80p",
        @"p81c",
    ];
    for (NSString *kw in keywords) {
        if ([lower containsString:kw]) return YES;
    }
    return NO;
}

static NSString *normalizeMac(NSString *raw) {
    if (!raw || raw.length == 0) return nil;
    NSString *upper = [[raw stringByReplacingOccurrencesOfString:@"-" withString:@":"] uppercaseString];
    return upper.length == 17 ? upper : nil;
}

static BOOL parseMacBytes(NSString *mac, uint8_t out[6]) {
    memset(out, 0, 6);
    NSString *norm = normalizeMac(mac);
    if (!norm) return NO;
    unsigned int b[6] = {0};
    if (sscanf(norm.UTF8String, "%02X:%02X:%02X:%02X:%02X:%02X",
               &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) != 6) {
        return NO;
    }
    for (int i = 0; i < 6; ++i) out[i] = (uint8_t)(b[i] & 0xFFu);
    return YES;
}

static NSString *hexString(NSData *data) {
    const uint8_t *b = data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 3];
    for (NSUInteger i = 0; i < data.length; ++i) {
        [s appendFormat:(i + 1 < data.length) ? @"%02X " : @"%02X", b[i]];
    }
    return s;
}

static void readLocalHostBtAddress(uint8_t out[6]) {
    memset(out, 0, 6);
    IOBluetoothHostController *ctrl = [IOBluetoothHostController defaultController];
    if (ctrl) {
        NSString *addr = [ctrl addressAsString];
        if (addr.length > 0) {
            parseMacBytes(addr, out);
        }
    }
}

@interface PianoPenSnapshot : NSObject
@property (nonatomic, assign) BOOL servicePresent;
@property (nonatomic, assign) BOOL attached;
@property (nonatomic, assign) BOOL mislocated;
@property (nonatomic, assign) BOOL charging;
@property (nonatomic, assign) BOOL full;
@property (nonatomic, assign) BOOL chargerSocValid;
@property (nonatomic, assign) NSInteger chargerSoc;
@property (nonatomic, assign) NSUInteger bleConnectSeq;
@property (nonatomic, copy, nullable) NSString *penMac;
@end

@implementation PianoPenSnapshot
@end

@interface PianoPenUserConfig : NSObject
@property (nonatomic, assign) BOOL squeezeEnable;
@property (nonatomic, assign) NSUInteger squeezeLevel;       // 0..4 -> {300,450,600,750,900}
@property (nonatomic, assign) double squeezeLongSeconds;     // 0.8..8.0 (default 3.0)
@property (nonatomic, assign) BOOL doubleTapEnable;
@property (nonatomic, assign) BOOL slideEnable;
@property (nonatomic, assign) BOOL hapticsEnabled;
@property (nonatomic, assign) NSUInteger hapticLevel;        // 0..5
@property (nonatomic, assign) NSUInteger writeTexture;       // 0..4
@property (nonatomic, assign) NSUInteger writeTextureLevel;  // 1..5
@property (nonatomic, assign) BOOL twistImuEnable;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *gestureHaptics;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *gestureActions;
+ (instancetype)loadFromDefaults;
@end

@implementation PianoPenUserConfig
+ (instancetype)loadFromDefaults {
    PianoPenUserConfig *c = [[PianoPenUserConfig alloc] init];
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] persistentDomainForName:kPenConfigDomain] ?: @{};

    c.squeezeEnable = d[@"SqueezeEnable"] ? [d[@"SqueezeEnable"] boolValue] : YES;
    NSInteger sqLvl = d[@"SqueezeLevel"] ? [d[@"SqueezeLevel"] integerValue] : 2;
    c.squeezeLevel = (NSUInteger)(sqLvl < 0 ? 0 : (sqLvl > 4 ? 4 : sqLvl));

    double sqLong = d[@"SqueezeLongSeconds"] ? [d[@"SqueezeLongSeconds"] doubleValue] : 3.0;
    if (sqLong < 0.8) sqLong = 0.8;
    if (sqLong > 8.0) sqLong = 8.0;
    c.squeezeLongSeconds = sqLong;

    c.doubleTapEnable = d[@"DoubleTapEnable"] ? [d[@"DoubleTapEnable"] boolValue] : YES;
    c.slideEnable = d[@"SlideEnable"] ? [d[@"SlideEnable"] boolValue] : YES;
    c.hapticsEnabled = d[@"HapticsEnabled"] ? [d[@"HapticsEnabled"] boolValue] : YES;

    NSInteger hLvl = d[@"HapticLevel"] ? [d[@"HapticLevel"] integerValue] : 3;
    c.hapticLevel = (NSUInteger)(hLvl < 0 ? 0 : (hLvl > 5 ? 5 : hLvl));

    NSInteger tex = d[@"WriteTexture"] ? [d[@"WriteTexture"] integerValue] : 0;
    c.writeTexture = (NSUInteger)(tex < 0 ? 0 : (tex > 4 ? 4 : tex));

    NSInteger texLvl = d[@"WriteTextureLevel"] ? [d[@"WriteTextureLevel"] integerValue] : 3;
    c.writeTextureLevel = (NSUInteger)(texLvl < 1 ? 1 : (texLvl > 5 ? 5 : texLvl));

    c.twistImuEnable = d[@"TwistImuEnable"] ? [d[@"TwistImuEnable"] boolValue] : NO;

    NSString *(^strOr)(NSString *, NSString *) = ^NSString *(NSString *key, NSString *fallback) {
        id v = d[key];
        return ([v isKindOfClass:[NSString class]] && [v length] > 0) ? v : fallback;
    };
    c.gestureHaptics = @{
        @"doubletap":    strOr(@"HapticDoubleTap", @"short"),
        @"swipe_up":     strOr(@"HapticSwipeUp", @"light"),
        @"swipe_down":   strOr(@"HapticSwipeDown", @"light"),
        @"squeeze":      strOr(@"HapticSqueeze", @"short"),
        @"squeeze_long": strOr(@"HapticSqueezeLong", @"long"),
    };
    c.gestureActions = @{
        @"doubletap":    strOr(@"ActionDoubleTap", @"undo"),
        @"swipe_up":     strOr(@"ActionSwipeUp", @"none"),
        @"swipe_down":   strOr(@"ActionSwipeDown", @"none"),
        @"squeeze":      strOr(@"ActionSqueeze", @"none"),
        @"squeeze_long": strOr(@"ActionSqueezeLong", @"screenshot"),
    };
    return c;
}
@end

static PianoPenSnapshot *readChargerSnapshot(io_service_t svc) {
    PianoPenSnapshot *snap = [[PianoPenSnapshot alloc] init];
    if (svc == IO_OBJECT_NULL) return snap;
    snap.servicePresent = YES;

    CFTypeRef prop = IORegistryEntryCreateCFProperty(svc, CFSTR("PenCharger"), kCFAllocatorDefault, 0);
    if (!prop) return snap;
    if (CFGetTypeID(prop) == CFDictionaryGetTypeID()) {
        NSDictionary *dict = (__bridge NSDictionary *)prop;
        snap.attached = [dict[@"Attached"] boolValue];
        snap.mislocated = [dict[@"Mislocated"] boolValue];
        snap.charging = [dict[@"Charging"] boolValue];
        snap.full = [dict[@"Full"] boolValue];
        NSInteger rawSoc = [dict[@"PenSOC"] integerValue];
        if (dict[@"PenSocValid"] != nil) {
            snap.chargerSocValid = [dict[@"PenSocValid"] boolValue];
        } else {
            snap.chargerSocValid = (rawSoc > 0);
        }
        snap.chargerSoc = rawSoc;
        snap.bleConnectSeq = [dict[@"BleConnectSeq"] unsignedIntegerValue];
        if ([dict[@"PenMAC"] isKindOfClass:[NSString class]]) {
            snap.penMac = normalizeMac(dict[@"PenMAC"]);
        }
    }
    CFRelease(prop);
    return snap;
}

@interface PianoPenDaemon : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate, IOBluetoothDevicePairDelegate>
@property (nonatomic, strong) CBCentralManager *central;
@property (nonatomic, strong, nullable) CBPeripheral *penPeripheral;
@property (nonatomic, strong, nullable) IOBluetoothDevicePair *activePair;
@property (nonatomic, strong, nullable) CBCharacteristic *mippWriteChar;
@property (nonatomic, strong, nullable) CBCharacteristic *mippNotifyChar;
@property (nonatomic, assign) BOOL dumpGattMode;
@property (nonatomic, assign) BOOL verbose;
@property (nonatomic, assign) BOOL bleConnected;
@property (nonatomic, assign) BOOL mippReady;
@property (nonatomic, assign) BOOL mippCharging;
@property (nonatomic, assign) BOOL scanning;
@property (nonatomic, assign) BOOL pendingRepairReconnect;
@property (nonatomic, strong, nullable) dispatch_source_t repairFallbackTimer;
@property (nonatomic, strong, nullable) dispatch_source_t scanTimeoutTimer;
@property (nonatomic, strong, nullable) dispatch_source_t chargerPollFallback;
@property (nonatomic, assign) IONotificationPortRef notifyPort;
@property (nonatomic, assign) io_iterator_t matchIter;
@property (nonatomic, assign) io_object_t interestNotif;
@property (nonatomic, assign) io_service_t chargerService;

// IOKit system sleep/wake notification handles
@property (nonatomic, assign) io_connect_t rootPowerDomain;
@property (nonatomic, assign) IONotificationPortRef powerNotifyPort;
@property (nonatomic, assign) io_object_t powerNotifier;

// 17-step non-blocking FE10/FE11/FE12 120 Hz radio init state machine
@property (nonatomic, assign) BOOL radioInitActive;
@property (nonatomic, assign) BOOL radioInitOK;
@property (nonatomic, assign) BOOL oemConfigSent;
@property (nonatomic, assign) BOOL radioReadInFlight;
@property (nonatomic, assign) NSUInteger radioReadStep;
@property (nonatomic, assign) NSUInteger radioReadGen;
@property (nonatomic, assign) NSUInteger radioInitStep;
@property (nonatomic, assign) NSUInteger radioInitGen;
@property (nonatomic, assign) uint32_t radioInitUnixSec;
@property (nonatomic, assign) uint16_t capFlags;
@property (nonatomic, assign) uint16_t healthFlags;
@property (nonatomic, strong, nullable) dispatch_source_t radioStepTimer;
@property (nonatomic, strong, nullable) dispatch_source_t radioFallbackReadTimer;

// Non-blocking OEM config queue + haptics / Find Pen / long-squeeze timers
@property (nonatomic, strong) PianoPenUserConfig *userConfig;
@property (nonatomic, strong, nullable) NSMutableArray<NSDictionary *> *pendingConfigQueue;
@property (nonatomic, strong, nullable) dispatch_source_t configQueueTimer;
@property (nonatomic, strong, nullable) dispatch_source_t hapticStepTimer;
@property (nonatomic, strong, nullable) dispatch_source_t findPenStopTimer;
@property (nonatomic, assign) BOOL findPenActive;
@property (nonatomic, strong, nullable) dispatch_source_t squeezeLongTimer;
@property (nonatomic, assign) BOOL squeezeActive;
@property (nonatomic, assign) BOOL squeezeLongFired;
@property (nonatomic, assign) BOOL loggedAccessibilityHint;
@property (nonatomic, strong, nullable) id commandObserver;

// Cached state
@property (nonatomic, copy, nullable) NSString *targetMac;
@property (nonatomic, copy) NSString *penName;
@property (nonatomic, copy) NSString *penModel;
@property (nonatomic, copy, nullable) NSString *firmwareRev;
@property (nonatomic, copy, nullable) NSString *lastGesture;
@property (nonatomic, assign) NSUInteger gestureSeq;
@property (nonatomic, assign) uint16_t pnpVid;
@property (nonatomic, assign) uint16_t pnpPid;
@property (nonatomic, assign) NSInteger bleSoc;
@property (nonatomic, assign) NSInteger lastPublishedSoc;
@property (nonatomic, assign) NSUInteger lastBleConnectSeq;
@property (nonatomic, assign) NSUInteger dockRetryCount;
@property (nonatomic, assign) NSTimeInterval lastConnectAttempt;
@property (nonatomic, strong, nullable) dispatch_source_t dockRetryTimer;
@property (nonatomic, strong) PianoPenSnapshot *lastCharger;

- (void)start;
- (void)stop;
- (void)handleChargerUpdated;
- (void)attachChargerService:(io_service_t)svc;
- (void)handleSystemSleepWithNotification:(long)notificationID;
- (void)handleSystemWake;
- (void)scheduleDockReconnectRetry;
- (void)cancelDockReconnectRetry;
- (void)handleRawBodyGestureCode:(uint8_t)code;
@end

static void onChargerInterest(void *refcon, io_service_t service, natural_t messageType, void *messageArgument) {
    (void)service;
    (void)messageArgument;
    PianoPenDaemon *daemon = (__bridge PianoPenDaemon *)refcon;
    if (messageType == kIOMessageServiceIsTerminated) {
        if (daemon.interestNotif != IO_OBJECT_NULL) {
            IOObjectRelease(daemon.interestNotif);
            daemon.interestNotif = IO_OBJECT_NULL;
        }
        if (daemon.chargerService != IO_OBJECT_NULL) {
            IOObjectRelease(daemon.chargerService);
            daemon.chargerService = IO_OBJECT_NULL;
        }
        daemon.lastCharger = [[PianoPenSnapshot alloc] init];
        [daemon handleChargerUpdated];
        return;
    }
    [daemon handleChargerUpdated];
}

static void onChargerMatched(void *refcon, io_iterator_t iterator) {
    PianoPenDaemon *daemon = (__bridge PianoPenDaemon *)refcon;
    io_service_t svc = IO_OBJECT_NULL;
    while ((svc = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        [daemon attachChargerService:svc];
        IOObjectRelease(svc);
    }
}

static void onSystemPowerEvent(void *refcon, io_service_t service, natural_t messageType, void *messageArgument) {
    (void)service;
    PianoPenDaemon *daemon = (__bridge PianoPenDaemon *)refcon;
    switch (messageType) {
        case kIOMessageCanSystemSleep:
            IOAllowPowerChange(daemon.rootPowerDomain, (long)messageArgument);
            break;
        case kIOMessageSystemWillSleep:
            [daemon handleSystemSleepWithNotification:(long)messageArgument];
            break;
        case kIOMessageSystemHasPoweredOn:
            [daemon handleSystemWake];
            break;
        default:
            break;
    }
}

@implementation PianoPenDaemon {
    uint8_t _radioSlots[2];
    uint8_t _hostBtAddr[6];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _penName = @"Xiaomi Focus Pen";
        _penModel = @"Unknown";
        _bleSoc = -1;
        _lastPublishedSoc = -1;
        _lastCharger = [[PianoPenSnapshot alloc] init];
        _userConfig = [PianoPenUserConfig loadFromDefaults];
        _radioSlots[0] = 0;
        _radioSlots[1] = 1;
        readLocalHostBtAddress(_hostBtAddr);

        NSDictionary *saved = [[NSUserDefaults standardUserDefaults] persistentDomainForName:kPenDefaultsDomain];
        if ([saved[@"MAC"] isKindOfClass:[NSString class]]) {
            _targetMac = normalizeMac(saved[@"MAC"]);
        }
        if ([saved[@"Name"] isKindOfClass:[NSString class]] && [saved[@"Name"] length] > 0) {
            _penName = [saved[@"Name"] copy];
        }
        [self refreshPenModel];
    }
    return self;
}

- (void)log:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    fprintf(stderr, "[piano-pen-daemon] %s\n", msg.UTF8String);
}

- (BOOL)isConfirmedM80p {
    return [self.penModel isEqualToString:@"M80p"];
}

- (NSInteger)resolvedPressureMax {
    return [self isConfirmedM80p] ? 8191 : 16383;
}

- (void)refreshPenModel {
    NSString *next = @"Unknown";
    if (self.pnpPid == kPenPidP81c) {
        next = @"P81c";
    } else if (self.pnpPid == kPenPidM80p) {
        next = @"M80p";
    } else if (self.penName.length > 0) {
        NSString *lower = self.penName.lowercaseString;
        if ([lower containsString:@"pro"] || [lower containsString:@"p81c"]) {
            next = @"P81c";
        } else if ([lower containsString:@"m80p"]) {
            next = @"M80p";
        }
    }
    self.penModel = next;
}

- (void)start {
    dispatch_queue_t btQueue = dispatch_get_main_queue();
    NSDictionary *opts = @{CBCentralManagerOptionShowPowerAlertKey: @NO};
    self.central = [[CBCentralManager alloc] initWithDelegate:self queue:btQueue options:opts];

    // Subscribe to PianoPenCharger IOKit service appearance & property updates.
    self.notifyPort = IONotificationPortCreate(kIOMainPortDefault);
    if (self.notifyPort) {
        CFRunLoopAddSource(CFRunLoopGetMain(),
                           IONotificationPortGetRunLoopSource(self.notifyPort),
                           kCFRunLoopDefaultMode);
        CFMutableDictionaryRef match = IOServiceMatching(kChargerServiceName.UTF8String);
        kern_return_t kr = IOServiceAddMatchingNotification(
            self.notifyPort, kIOFirstMatchNotification, match,
            onChargerMatched, (__bridge void *)self, &_matchIter);
        if (kr == KERN_SUCCESS) {
            onChargerMatched((__bridge void *)self, self.matchIter);
        }
    }

    // Subscribe to system sleep/wake via pure IOKit (zero AppKit overhead).
    self.rootPowerDomain = IORegisterForSystemPower((__bridge void *)self, &_powerNotifyPort,
                                                    onSystemPowerEvent, &_powerNotifier);
    if (self.rootPowerDomain != IO_OBJECT_NULL && self.powerNotifyPort != NULL) {
        CFRunLoopAddSource(CFRunLoopGetMain(),
                           IONotificationPortGetRunLoopSource(self.powerNotifyPort),
                           kCFRunLoopDefaultMode);
    }

    // Subscribe to distributed IPC commands from PianoPencilBanner / CLI.
    __weak typeof(self) weakSelf = self;
    self.commandObserver = [[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:kCommandNotificationName
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    [weakSelf handleDistributedCommand:note];
                }];

    [self syncFromIOBluetoothPairedDevices];
    [self publishUserDefaults];
}

- (void)stop {
    if (self.commandObserver) {
        [[NSDistributedNotificationCenter defaultCenter] removeObserver:self.commandObserver];
        self.commandObserver = nil;
    }
    [self stopFindPenBuzzIfNeeded];
    if (self.activePair) {
        [self.activePair stop];
        self.activePair = nil;
    }
    self.pendingRepairReconnect = NO;
    [self cancelTimer:&_repairFallbackTimer];
    [self stopBoundedScan];
    [self cancelDockReconnectRetry];
    [self cancelAllMiPPTimers];
    if (self.chargerPollFallback) {
        dispatch_source_cancel(self.chargerPollFallback);
        self.chargerPollFallback = nil;
    }
    if (self.powerNotifier != IO_OBJECT_NULL) {
        IODeregisterForSystemPower(&_powerNotifier);
        self.powerNotifier = IO_OBJECT_NULL;
    }
    if (self.powerNotifyPort != NULL) {
        IONotificationPortDestroy(self.powerNotifyPort);
        self.powerNotifyPort = NULL;
    }
    if (self.rootPowerDomain != IO_OBJECT_NULL) {
        IOServiceClose(self.rootPowerDomain);
        self.rootPowerDomain = IO_OBJECT_NULL;
    }
    if (self.interestNotif != IO_OBJECT_NULL) {
        IOObjectRelease(self.interestNotif);
        self.interestNotif = IO_OBJECT_NULL;
    }
    if (self.chargerService != IO_OBJECT_NULL) {
        IOObjectRelease(self.chargerService);
        self.chargerService = IO_OBJECT_NULL;
    }
    if (self.matchIter != IO_OBJECT_NULL) {
        IOObjectRelease(self.matchIter);
        self.matchIter = IO_OBJECT_NULL;
    }
    if (self.notifyPort) {
        IONotificationPortDestroy(self.notifyPort);
        self.notifyPort = NULL;
    }
}

- (void)cancelTimer:(dispatch_source_t __strong *)slot {
    if (*slot) {
        dispatch_source_cancel(*slot);
        *slot = nil;
    }
}

- (void)cancelRadioInitTimers {
    [self cancelTimer:&_radioStepTimer];
    [self cancelTimer:&_radioFallbackReadTimer];
}

- (void)cancelAllMiPPTimers {
    self.radioInitActive = NO;
    self.radioReadInFlight = NO;
    self.radioInitGen += 1;
    [self cancelRadioInitTimers];
    [self cancelTimer:&_configQueueTimer];
    self.pendingConfigQueue = nil;
    [self cancelTimer:&_hapticStepTimer];
    [self cancelTimer:&_findPenStopTimer];
    self.findPenActive = NO;
    [self cancelTimer:&_squeezeLongTimer];
    self.squeezeActive = NO;
    self.squeezeLongFired = NO;
}

- (void)resetPeripheralIdentity {
    self.pnpVid = 0;
    self.pnpPid = 0;
    self.firmwareRev = nil;
    self.capFlags = 0;
    self.healthFlags = 0;
    self.bleSoc = -1;
    [self refreshPenModel];
}

- (void)attachChargerService:(io_service_t)svc {
    if (self.interestNotif != IO_OBJECT_NULL) {
        IOObjectRelease(self.interestNotif);
        self.interestNotif = IO_OBJECT_NULL;
    }
    if (self.chargerService != IO_OBJECT_NULL) {
        IOObjectRelease(self.chargerService);
        self.chargerService = IO_OBJECT_NULL;
    }

    IOObjectRetain(svc);
    self.chargerService = svc;
    if (self.notifyPort) {
        IOServiceAddInterestNotification(
            self.notifyPort, svc, kIOGeneralInterest,
            onChargerInterest, (__bridge void *)self, &_interestNotif);
    }
    [self log:@"attached to IOKit service %@", kChargerServiceName];
    [self handleChargerUpdated];
}

- (void)updateActivePollTimer:(BOOL)needActiveWatch {
    if (needActiveWatch) {
        if (self.chargerPollFallback) return;
        dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                                  (uint64_t)(2.5 * NSEC_PER_SEC), (uint64_t)(0.5 * NSEC_PER_SEC));
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(t, ^{
            [weakSelf handleChargerUpdated];
        });
        dispatch_resume(t);
        self.chargerPollFallback = t;
    } else if (self.chargerPollFallback) {
        dispatch_source_cancel(self.chargerPollFallback);
        self.chargerPollFallback = nil;
    }
}

- (void)handleChargerUpdated {
    PianoPenSnapshot *snap = readChargerSnapshot(self.chargerService);
    const BOOL attachChanged = (snap.attached != self.lastCharger.attached);
    const BOOL newlyAttached = snap.attached && !self.lastCharger.attached;
    const BOOL seqAdvanced = (snap.bleConnectSeq > self.lastBleConnectSeq);
    self.lastCharger = snap;
    [self updateActivePollTimer:snap.attached || snap.charging];

    if (snap.penMac.length == 17) {
        self.targetMac = snap.penMac;
    }

    if (attachChanged && self.mippReady) {
        [self sendMiPPHallState:snap.attached];
        if (!snap.attached) {
            [self sendMiPPBytes:kCmdForceSleepExit length:sizeof(kCmdForceSleepExit) label:@"FORCE_SLEEP_EXIT"];
        }
    }

    if (seqAdvanced) {
        self.lastBleConnectSeq = snap.bleConnectSeq;
        [self log:@"SC96231 BLE connect trigger #%lu (MAC=%@, SOC=%ld%%)",
             (unsigned long)snap.bleConnectSeq, snap.penMac ?: @"unknown", (long)snap.chargerSoc];
        [self requestMagneticConnect];
    } else if (newlyAttached && !self.bleConnected) {
        [self log:@"pen magnetically attached (MAC=%@); initiating connect check", snap.penMac ?: @"unknown"];
        [self requestMagneticConnect];
    }

    [self publishUserDefaults];
}

// -----------------------------------------------------------------------------
// Xiaomi MiPP (0000FE10/FE11/FE12) Low-Level TX & 17-Step 120 Hz Radio Init
// -----------------------------------------------------------------------------
- (void)sendMiPPBytes:(const uint8_t *)bytes length:(NSUInteger)len label:(NSString *)label {
    if (!self.penPeripheral || !self.mippWriteChar || !self.bleConnected) return;
    NSData *payload = [NSData dataWithBytes:bytes length:len];
    CBCharacteristicWriteType wtype = (self.mippWriteChar.properties & CBCharacteristicPropertyWriteWithoutResponse)
        ? CBCharacteristicWriteWithoutResponse
        : CBCharacteristicWriteWithResponse;
    [self.penPeripheral writeValue:payload forCharacteristic:self.mippWriteChar type:wtype];
    if (self.verbose) {
        [self log:@"MiPP TX %@: [%@]", label, hexString(payload)];
    }
}

- (void)sendMiPPHallState:(BOOL)attached {
    const uint8_t cmd[3] = {0x51, 0x01, attached ? 0x01 : 0x00};
    [self sendMiPPBytes:cmd length:sizeof(cmd) label:attached ? @"SET_HALL(attached)" : @"SET_HALL(detached)"];
}

- (NSData *)buildRadioInitPacketForStep:(NSUInteger)step {
    const uint8_t op = kRadioInitOps[step];
    const unsigned int cycle = (step >= 10) ? 1u : 0u;
    const uint8_t slot = _radioSlots[cycle];
    uint8_t out[32] = {0};
    out[0] = op;
    out[1] = 0;

    switch (op) {
        case 0x61:
            out[1] = 1;
            out[2] = 1;
            break;
        case 0x51:
            out[1] = 1;
            out[2] = self.lastCharger.attached ? 1 : 0;
            break;
        case 0x5F:
            out[1] = 1;
            out[2] = self.userConfig.doubleTapEnable ? 1 : 0;
            break;
        case 0x30: {
            static const uint8_t kTiming[7] = {0xA0, 0x1E, 0x3E, 0x17, 0x1A, 0x04, 0x1A};
            static const uint8_t kIntervals[14] = {
                0x00, 0x00, 0x0D, 0x68, 0x00, 0x00, 0x05, 0x28, 0x00, 0x00, 0x0D, 0x68, 0xF4, 0x01
            };
            out[1] = 30;
            memcpy(out + 2, _hostBtAddr, 6);
            out[8] = 3;
            out[9] = slot;
            memcpy(out + 10, kTiming, sizeof(kTiming));
            out[17] = cycle ? 1 : 3;
            memcpy(out + 18, kIntervals, sizeof(kIntervals));
            break;
        }
        case 0x31: {
            static const uint8_t kFreq[7] = {0x03, 0x9B, 0x6F, 0xEF, 0x43, 0x28, 0x00};
            out[1] = 8;
            out[2] = slot;
            memcpy(out + 3, kFreq, sizeof(kFreq));
            break;
        }
        case 0x32:
            out[1] = 3;
            out[2] = slot;
            out[3] = 0x28;
            out[4] = 0x00;
            break;
        case 0x33:
            out[1] = 4;
            out[2] = (uint8_t)((self.radioInitUnixSec >> 24) & 0xFFu);
            out[3] = (uint8_t)((self.radioInitUnixSec >> 16) & 0xFFu);
            out[4] = (uint8_t)((self.radioInitUnixSec >> 8) & 0xFFu);
            out[5] = (uint8_t)(self.radioInitUnixSec & 0xFFu);
            break;
        default:
            break;
    }
    return [NSData dataWithBytes:out length:(NSUInteger)out[1] + 2u];
}

- (void)startFe10RadioInit {
    if (!self.mippReady) return;
    [self cancelRadioInitTimers];
    self.userConfig = [PianoPenUserConfig loadFromDefaults];
    readLocalHostBtAddress(_hostBtAddr);
    _radioSlots[0] = 0;
    _radioSlots[1] = 1;
    self.radioInitUnixSec = (uint32_t)time(NULL);
    self.radioInitStep = 0;
    self.radioInitOK = NO;
    self.oemConfigSent = NO;
    self.radioInitActive = YES;
    self.radioInitGen += 1;
    [self sendCurrentRadioInitStep];
}

- (void)sendCurrentRadioInitStep {
    if (!self.radioInitActive || !self.mippReady) return;
    if (self.radioInitStep >= kRadioInitStepCount) {
        [self finishFe10RadioInitSuccess:YES reason:@"completed"];
        return;
    }

    const NSUInteger step = self.radioInitStep;
    const NSUInteger gen = self.radioInitGen;
    const uint8_t op = kRadioInitOps[step];
    NSData *pkt = [self buildRadioInitPacketForStep:step];
    [self sendMiPPBytes:pkt.bytes length:pkt.length
                  label:[NSString stringWithFormat:@"RADIO_INIT[%lu/17 op=0x%02X]", (unsigned long)(step + 1), op]];

    [self cancelRadioInitTimers];

    // 150 ms uncached FE12 read fallback if notification was delayed/dropped.
    dispatch_source_t fb = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(fb, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)),
                              DISPATCH_TIME_FOREVER, (uint64_t)(20 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(fb, ^{
        __strong typeof(self) s = weakSelf;
        if (!s || !s.radioInitActive || s.radioInitGen != gen || s.radioInitStep != step) return;
        if (s.penPeripheral && s.mippNotifyChar && (s.mippNotifyChar.properties & CBCharacteristicPropertyRead)) {
            s.radioReadInFlight = YES;
            s.radioReadStep = step;
            s.radioReadGen = gen;
            [s.penPeripheral readValueForCharacteristic:s.mippNotifyChar];
        }
    });
    dispatch_resume(fb);
    self.radioFallbackReadTimer = fb;

    // 1200 ms per-step timeout (gracefully falls back on non-Pro / M80p firmware).
    dispatch_source_t to = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(to, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)),
                              DISPATCH_TIME_FOREVER, (uint64_t)(50 * NSEC_PER_MSEC));
    dispatch_source_set_event_handler(to, ^{
        __strong typeof(self) s = weakSelf;
        if (!s || !s.radioInitActive || s.radioInitGen != gen || s.radioInitStep != step) return;
        [s finishFe10RadioInitSuccess:NO
                               reason:[NSString stringWithFormat:@"timeout step=%lu op=0x%02X", (unsigned long)step, op]];
    });
    dispatch_resume(to);
    self.radioStepTimer = to;
}

- (void)finishFe10RadioInitSuccess:(BOOL)ok reason:(NSString *)reason {
    self.radioInitActive = NO;
    self.radioInitOK = ok;
    [self cancelRadioInitTimers];
    [self log:@"FE10 120Hz radio init %@ (%@; slots=%u/%u caps=0x%04X health=0x%04X fw=%@)",
         ok ? @"OK" : @"fallback", reason, _radioSlots[0], _radioSlots[1],
         self.capFlags, self.healthFlags, self.firmwareRev ?: @"-"];

    if (self.mippReady) {
        [self sendMiPPBytes:kCmdForceSleepExit length:sizeof(kCmdForceSleepExit) label:@"FORCE_SLEEP_EXIT"];
        [self sendMiPPBytes:kCmdReadChargerState length:sizeof(kCmdReadChargerState) label:@"READ_CHARGER_STATE"];
        if (!ok) {
            [self sendMiPPBytes:kCmdPadScreenOn length:sizeof(kCmdPadScreenOn) label:@"PAD_SCREEN_ON"];
            [self sendMiPPHallState:self.lastCharger.attached];
            [self sendMiPPBytes:kCmdReadPenFeature length:sizeof(kCmdReadPenFeature) label:@"READ_PEN_FEATURE"];
        }
        // Only push Pro-only FE11 config once P81c is confirmed (by PnP/name or passing Pro 120Hz init).
        if ([self.penModel isEqualToString:@"P81c"] || ok) {
            [self enqueueOemPenConfig];
        }
    }
    [self publishUserDefaults];
}

// Non-blocking OEM FE11 configuration queue (5C, 5A, 5F, 63, 59, 5B) spaced 45 ms apart.
- (void)enqueueOemPenConfig {
    if (!self.mippReady || [self isConfirmedM80p]) return;
    self.userConfig = [PianoPenUserConfig loadFromDefaults];
    PianoPenUserConfig *cfg = self.userConfig;

    static const uint16_t kDownThr[5] = {300u, 450u, 600u, 750u, 900u};
    const uint16_t dn = cfg.squeezeEnable ? kDownThr[cfg.squeezeLevel < 5 ? cfg.squeezeLevel : 2] : 0u;
    const uint16_t up = cfg.squeezeEnable ? 300u : 0u;
    const uint8_t cmd5C[6] = {
        0x5C, 0x04,
        (uint8_t)((dn >> 8) & 0xFFu), (uint8_t)(dn & 0xFFu),
        (uint8_t)((up >> 8) & 0xFFu), (uint8_t)(up & 0xFFu)
    };
    const uint8_t effHaptic = cfg.hapticsEnabled ? (uint8_t)(cfg.hapticLevel <= 5 ? cfg.hapticLevel : 5) : 0u;
    const uint8_t cmd5A[3] = {0x5A, 0x01, effHaptic};
    const uint8_t cmd5F[3] = {0x5F, 0x01, cfg.doubleTapEnable ? 0x01 : 0x00};
    const uint8_t cmd63[3] = {0x63, 0x01, cfg.slideEnable ? 0x01 : 0x00};
    const uint8_t cmd59[4] = {0x59, 0x02, (uint8_t)(cfg.writeTexture <= 4 ? cfg.writeTexture : 0),
                              (uint8_t)(cfg.writeTextureLevel >= 1 && cfg.writeTextureLevel <= 5 ? cfg.writeTextureLevel : 3)};
    const uint8_t cmd5B[3] = {0x5B, 0x01, cfg.twistImuEnable ? 0x01 : 0x00};

    self.pendingConfigQueue = [NSMutableArray arrayWithObjects:
        @{@"label": @"CFG_5C_SQUEEZE", @"data": [NSData dataWithBytes:cmd5C length:sizeof(cmd5C)]},
        @{@"label": @"CFG_5A_HAPTIC",  @"data": [NSData dataWithBytes:cmd5A length:sizeof(cmd5A)]},
        @{@"label": @"CFG_5F_DBLTAP",  @"data": [NSData dataWithBytes:cmd5F length:sizeof(cmd5F)]},
        @{@"label": @"CFG_63_SLIDE",   @"data": [NSData dataWithBytes:cmd63 length:sizeof(cmd63)]},
        @{@"label": @"CFG_59_TEXTURE", @"data": [NSData dataWithBytes:cmd59 length:sizeof(cmd59)]},
        @{@"label": @"CFG_5B_IMU",     @"data": [NSData dataWithBytes:cmd5B length:sizeof(cmd5B)]},
        nil];
    self.oemConfigSent = YES;

    [self cancelTimer:&_configQueueTimer];
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, DISPATCH_TIME_NOW, (uint64_t)(45 * NSEC_PER_MSEC), (uint64_t)(10 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        __strong typeof(self) s = weakSelf;
        if (!s || !s.mippReady || s.pendingConfigQueue.count == 0) {
            if (s) [s cancelTimer:&s->_configQueueTimer];
            return;
        }
        NSDictionary *item = s.pendingConfigQueue.firstObject;
        [s.pendingConfigQueue removeObjectAtIndex:0];
        NSData *data = item[@"data"];
        NSString *label = item[@"label"];
        [s sendMiPPBytes:data.bytes length:data.length label:label];
        if (s.pendingConfigQueue.count == 0) {
            [s cancelTimer:&s->_configQueueTimer];
            [s log:@"applied OEM FE11 config (sq=%d/%lu hap=%u dt=%d sl=%d tex=%lu imu=%d)",
                 s.userConfig.squeezeEnable, (unsigned long)s.userConfig.squeezeLevel,
                 effHaptic, s.userConfig.doubleTapEnable, s.userConfig.slideEnable,
                 (unsigned long)s.userConfig.writeTexture, s.userConfig.twistImuEnable];
        }
    });
    dispatch_resume(t);
    self.configQueueTimer = t;
}

// -----------------------------------------------------------------------------
// Verified P81c Motor Haptics (5E type 3/4) & Find Pen Buzz (60)
// -----------------------------------------------------------------------------
- (void)sendHapticTickType:(uint8_t)hapticType strength:(uint8_t)strength {
    if (!self.mippReady || [self isConfirmedM80p]) return;
    const uint8_t pkt[4] = {0x5E, 0x02, hapticType, strength};
    [self sendMiPPBytes:pkt length:sizeof(pkt)
                  label:[NSString stringWithFormat:@"HAPTIC_TICK(t=%u s=%u)", hapticType, strength]];
}

- (void)stopFindPenBuzzIfNeeded {
    [self cancelTimer:&_findPenStopTimer];
    if (!self.findPenActive) return;
    self.findPenActive = NO;
    if (!self.mippReady) return;
    const uint8_t offCmd[3] = {0x60, 0x01, 0x00};
    [self sendMiPPBytes:offCmd length:sizeof(offCmd) label:@"FIND_PEN_OFF"];
    const uint8_t restoreLvl = self.userConfig.hapticsEnabled
        ? (uint8_t)(self.userConfig.hapticLevel <= 5 ? self.userConfig.hapticLevel : 5) : 0u;
    const uint8_t lvlCmd[3] = {0x5A, 0x01, restoreLvl};
    [self sendMiPPBytes:lvlCmd length:sizeof(lvlCmd) label:@"FIND_PEN_RESTORE_LEVEL"];
}

- (void)triggerFindPenBuzz {
    if (!self.mippReady || [self isConfirmedM80p]) {
        [self log:@"find-pen ignored (mippReady=%d model=%@)", self.mippReady, self.penModel];
        return;
    }
    // Strip any pending CFG_5A_HAPTIC so it does not clobber FIND_PEN_LEVEL5.
    if (self.pendingConfigQueue.count > 0) {
        NSIndexSet *idx = [self.pendingConfigQueue indexesOfObjectsPassingTest:^BOOL(NSDictionary *obj, NSUInteger i, BOOL *stop) {
            (void)i; (void)stop;
            return [obj[@"label"] isEqualToString:@"CFG_5A_HAPTIC"];
        }];
        if (idx.count > 0) [self.pendingConfigQueue removeObjectsAtIndexes:idx];
    }
    [self cancelTimer:&_findPenStopTimer];
    self.findPenActive = YES;
    const uint8_t lvlMax[3] = {0x5A, 0x01, 0x05};
    const uint8_t onCmd[3]  = {0x60, 0x01, 0x01};
    [self sendMiPPBytes:lvlMax length:sizeof(lvlMax) label:@"FIND_PEN_LEVEL5"];
    [self sendMiPPBytes:onCmd length:sizeof(onCmd) label:@"FIND_PEN_ON"];

    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1200 * NSEC_PER_MSEC)),
                              DISPATCH_TIME_FOREVER, (uint64_t)(30 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        __strong typeof(self) s = weakSelf;
        if (!s) return;
        [s stopFindPenBuzzIfNeeded];
    });
    dispatch_resume(t);
    self.findPenStopTimer = t;
}

- (void)playHapticPattern:(NSString *)pattern force:(BOOL)force {
    if (!self.mippReady || [self isConfirmedM80p]) return;
    if (!force && !self.userConfig.hapticsEnabled) return;
    if (!pattern || [pattern isEqualToString:@"none"]) return;

    if ([pattern isEqualToString:@"long"]) {
        [self triggerFindPenBuzz];
        return;
    }
    if ([pattern isEqualToString:@"light"]) {
        [self sendHapticTickType:4 strength:255];
        return;
    }
    if ([pattern isEqualToString:@"short"]) {
        [self sendHapticTickType:3 strength:255];
        return;
    }
    if ([pattern isEqualToString:@"short2"]) {
        [self sendHapticTickType:3 strength:255];
        [self cancelTimer:&_hapticStepTimer];
        dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(85 * NSEC_PER_MSEC)),
                                  DISPATCH_TIME_FOREVER, (uint64_t)(10 * NSEC_PER_MSEC));
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(t, ^{
            __strong typeof(self) s = weakSelf;
            if (!s) return;
            [s cancelTimer:&s->_hapticStepTimer];
            [s sendHapticTickType:3 strength:255];
        });
        dispatch_resume(t);
        self.hapticStepTimer = t;
    }
}

// -----------------------------------------------------------------------------
// macOS Synthetic Shortcut Action Execution (CGEvent, Accessibility-Guarded)
// -----------------------------------------------------------------------------
- (void)postKeyCombo:(CGKeyCode)keyCode flags:(CGEventFlags)flags {
    if (!AXIsProcessTrusted()) {
        if (!self.loggedAccessibilityHint) {
            self.loggedAccessibilityHint = YES;
            [self log:@"skipping CGEvent shortcut (grant Accessibility permission to piano-pen-daemon to enable gesture actions)"];
        }
        return;
    }
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    CGEventRef down = CGEventCreateKeyboardEvent(src, keyCode, true);
    CGEventRef up = CGEventCreateKeyboardEvent(src, keyCode, false);
    if (down && up) {
        CGEventSetFlags(down, flags);
        CGEventSetFlags(up, flags);
        CGEventPost(kCGHIDEventTap, down);
        CGEventPost(kCGHIDEventTap, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    if (src) CFRelease(src);
}

- (void)executeGestureAction:(NSString *)gesture {
    NSString *act = self.userConfig.gestureActions[gesture];
    if (!act || [act isEqualToString:@"none"]) return;

    if ([act isEqualToString:@"undo"]) {
        [self postKeyCombo:0x06 flags:kCGEventFlagMaskCommand];
    } else if ([act isEqualToString:@"redo"]) {
        [self postKeyCombo:0x06 flags:(kCGEventFlagMaskCommand | kCGEventFlagMaskShift)];
    } else if ([act isEqualToString:@"screenshot"]) {
        [self postKeyCombo:0x15 flags:(kCGEventFlagMaskCommand | kCGEventFlagMaskShift)];
    } else if ([act isEqualToString:@"copy"]) {
        [self postKeyCombo:0x08 flags:kCGEventFlagMaskCommand];
    } else if ([act isEqualToString:@"paste"]) {
        [self postKeyCombo:0x09 flags:kCGEventFlagMaskCommand];
    } else if ([act isEqualToString:@"mission_control"]) {
        [self postKeyCombo:0x7E flags:kCGEventFlagMaskControl];
    } else if ([act isEqualToString:@"escape"]) {
        [self postKeyCombo:0x35 flags:0];
    }
}

// -----------------------------------------------------------------------------
// Gesture State Machine (FE12 + Retail P81c Report 2 + 3 s Long-Squeeze Timer)
// -----------------------------------------------------------------------------
- (void)handleSqueezePressWithPayload:(NSData *)payload {
    if (self.squeezeActive) return;
    self.squeezeActive = YES;
    self.squeezeLongFired = NO;
    [self cancelTimer:&_squeezeLongTimer];

    const uint64_t delayNs = (uint64_t)(self.userConfig.squeezeLongSeconds * (double)NSEC_PER_SEC);
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)delayNs),
                              DISPATCH_TIME_FOREVER, (uint64_t)(50 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    NSData *captured = [payload copy];
    dispatch_source_set_event_handler(t, ^{
        __strong typeof(self) s = weakSelf;
        if (!s) return;
        [s cancelTimer:&s->_squeezeLongTimer];
        if (!s.squeezeActive) return;
        s.squeezeLongFired = YES;
        [s emitGesture:@"squeeze_long" payload:captured];
    });
    dispatch_resume(t);
    self.squeezeLongTimer = t;
}

- (void)handleSqueezeReleaseWithPayload:(NSData *)payload {
    [self cancelTimer:&_squeezeLongTimer];
    if (!self.squeezeActive) return;
    const BOOL firedLong = self.squeezeLongFired;
    self.squeezeActive = NO;
    self.squeezeLongFired = NO;
    if (!firedLong) {
        [self emitGesture:@"squeeze" payload:payload];
    }
}

- (void)handleRawBodyGestureCode:(uint8_t)code {
    NSData *raw = [NSData dataWithBytes:&code length:1];
    if ([self isConfirmedM80p]) {
        switch (code) {
            case 0x6E: [self emitGesture:@"m80p_focus" payload:raw]; return;
            case 0x4B: [self emitGesture:@"m80p_screenshot" payload:raw]; return;
            case 0x4E: [self emitGesture:@"m80p_write" payload:raw]; return;
            default: break;
        }
    }
    switch (code) {
        case 0x00:
            [self handleSqueezeReleaseWithPayload:raw];
            break;
        case 0x6E:
        case 0x01:
            [self handleSqueezePressWithPayload:raw];
            break;
        case 0x58:
        case 0x02:
            [self emitGesture:@"doubletap" payload:raw];
            break;
        case 0x61:
        case 0x03:
            [self emitGesture:@"swipe_up" payload:raw];
            break;
        case 0x5B:
        case 0x04:
            [self emitGesture:@"swipe_down" payload:raw];
            break;
        default:
            break;
    }
}

- (void)emitGesture:(NSString *)gesture payload:(NSData *)payload {
    self.lastGesture = gesture;
    self.gestureSeq += 1;
    if (self.verbose) {
        [self log:@"stylus gesture=%@ seq=%lu raw=[%@]",
             gesture, (unsigned long)self.gestureSeq, payload ? hexString(payload) : @""];
    }
    NSString *pat = self.userConfig.gestureHaptics[gesture];
    if (pat.length > 0) {
        [self playHapticPattern:pat force:NO];
    }
    [self executeGestureAction:gesture];

    NSDictionary *info = @{
        @"gesture": gesture,
        @"seq": @(self.gestureSeq),
        @"hex": payload ? hexString(payload) : @"",
    };
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:kGestureNotificationName
                                                                   object:gesture
                                                                 userInfo:info
                                                       deliverImmediately:YES];
    [self publishUserDefaults];
}

// -----------------------------------------------------------------------------
// Distributed Command Channel (org.piano.pen.command)
// -----------------------------------------------------------------------------
- (void)handleDistributedCommand:(NSNotification *)note {
    NSString *cmd = [note.object isKindOfClass:[NSString class]] ? note.object : @"";
    if ([cmd isEqualToString:@"find-pen"]) {
        [self log:@"command: find-pen"];
        [self triggerFindPenBuzz];
    } else if ([cmd isEqualToString:@"haptic-tick"]) {
        NSString *pat = [note.userInfo[@"pattern"] isKindOfClass:[NSString class]]
            ? note.userInfo[@"pattern"] : @"short";
        [self log:@"command: haptic-tick (%@)", pat];
        [self playHapticPattern:pat force:YES];
    } else if ([cmd isEqualToString:@"apply-config"]) {
        [self log:@"command: apply-config"];
        self.userConfig = [PianoPenUserConfig loadFromDefaults];
        [self enqueueOemPenConfig];
    } else if ([cmd isEqualToString:@"repair-ble"]) {
        [self log:@"command: repair-ble (if SC96231 shows no PenMAC on battery power, plug in AC power and snap pen onto magnetic dock for 2-3s)"];
        [self stopBoundedScan];
        [self cancelDockReconnectRetry];
        [self cancelTimer:&_repairFallbackTimer];
        self.dockRetryCount = 0;
        self.lastConnectAttempt = 0;
        if (self.penPeripheral && self.central.state == CBManagerStatePoweredOn &&
            (self.bleConnected || self.penPeripheral.state == CBPeripheralStateConnected ||
             self.penPeripheral.state == CBPeripheralStateConnecting)) {
            self.pendingRepairReconnect = YES;
            [self.central cancelPeripheralConnection:self.penPeripheral];
            // Safety fallback if didDisconnectPeripheral does not fire within 2s.
            dispatch_source_t fb = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(fb, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                                      DISPATCH_TIME_FOREVER, (uint64_t)(200 * NSEC_PER_MSEC));
            __weak typeof(self) weakSelf = self;
            dispatch_source_set_event_handler(fb, ^{
                __strong typeof(self) s = weakSelf;
                if (!s) return;
                [s cancelTimer:&s->_repairFallbackTimer];
                if (s.pendingRepairReconnect) {
                    s.pendingRepairReconnect = NO;
                    s.bleConnected = NO;
                    s.mippReady = NO;
                    [s handleChargerUpdated];
                    [s requestMagneticConnectForce:YES];
                }
            });
            dispatch_resume(fb);
            self.repairFallbackTimer = fb;
        } else {
            self.pendingRepairReconnect = NO;
            [self handleChargerUpdated];
            [self requestMagneticConnectForce:YES];
        }
    }
}

// -----------------------------------------------------------------------------
// Power Management & Reconnect Retry
// -----------------------------------------------------------------------------
- (void)handleSystemSleepWithNotification:(long)notificationID {
    [self stopBoundedScan];
    [self cancelDockReconnectRetry];
    [self stopFindPenBuzzIfNeeded];
    [self cancelAllMiPPTimers];
    if (self.mippReady) {
        [self sendMiPPBytes:kCmdPadScreenOff length:sizeof(kCmdPadScreenOff) label:@"PAD_SCREEN_OFF"];
        [self sendMiPPBytes:kCmdForceSleepEnter length:sizeof(kCmdForceSleepEnter) label:@"FORCE_SLEEP_ENTER"];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            __strong typeof(self) s = weakSelf;
            if (s && s.rootPowerDomain != IO_OBJECT_NULL) {
                IOAllowPowerChange(s.rootPowerDomain, notificationID);
            }
        });
        return;
    }
    if (self.rootPowerDomain != IO_OBJECT_NULL) {
        IOAllowPowerChange(self.rootPowerDomain, notificationID);
    }
}

- (void)cancelDockReconnectRetry {
    [self cancelTimer:&_dockRetryTimer];
}

- (void)scheduleDockReconnectRetry {
    if (self.bleConnected || !self.lastCharger.attached) return;
    if (self.dockRetryCount >= 4) return;
    [self cancelDockReconnectRetry];
    const uint64_t delaySec = (uint64_t)(2u << self.dockRetryCount);
    self.dockRetryCount += 1;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)),
                              DISPATCH_TIME_FOREVER, (uint64_t)(0.5 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf cancelDockReconnectRetry];
        if (!strongSelf.bleConnected && strongSelf.lastCharger.attached) {
            [strongSelf log:@"retrying BLE connect while docked (attempt %lu)", (unsigned long)strongSelf.dockRetryCount];
            [strongSelf requestMagneticConnectForce:YES];
        }
    });
    dispatch_resume(t);
    self.dockRetryTimer = t;
}

- (void)handleSystemWake {
    if (self.mippReady) {
        [self sendMiPPBytes:kCmdForceSleepExit length:sizeof(kCmdForceSleepExit) label:@"FORCE_SLEEP_EXIT"];
        [self sendMiPPBytes:kCmdPadScreenOn length:sizeof(kCmdPadScreenOn) label:@"PAD_SCREEN_ON"];
        [self sendMiPPBytes:kCmdReadChargerState length:sizeof(kCmdReadChargerState) label:@"READ_CHARGER_STATE"];
    }
}

// -----------------------------------------------------------------------------
// MiPP FE12 Notification / Read Parser
// -----------------------------------------------------------------------------
- (void)handleMiPPNotify:(NSData *)value {
    if (value.length < 1) return;
    const uint8_t *b = value.bytes;
    const uint8_t op = b[0];
    if (self.verbose) {
        [self log:@"MiPP RX: [%@]", hexString(value)];
    }

    if (self.radioInitActive && self.radioInitStep < kRadioInitStepCount) {
        // Discard a late fallback read completion from a previous radio init step/generation.
        if (self.radioReadInFlight) {
            const BOOL staleRead = (self.radioReadGen != self.radioInitGen ||
                                    self.radioReadStep != self.radioInitStep);
            self.radioReadInFlight = NO;
            if (staleRead) {
                if (self.verbose) [self log:@"ignoring stale FE12 read completion for step %lu", (unsigned long)self.radioReadStep];
                return;
            }
        }
        const uint8_t expectedOp = kRadioInitOps[self.radioInitStep];
        const uint8_t minPayload = kRadioInitMinReplyPayload[self.radioInitStep];
        const NSUInteger minLen = (NSUInteger)(2u + minPayload);
        const BOOL opMatches = (op == expectedOp || op == (uint8_t)(expectedOp | 0x80u));
        const BOOL lenMatches = (value.length >= minLen && (minPayload == 0u || b[1] >= minPayload));
        if (opMatches && lenMatches) {
            if (expectedOp == 0x04) {
                if (b[2] == 0xFFu) {
                    [self finishFe10RadioInitSuccess:NO reason:@"slot_exhausted"];
                    return;
                }
                _radioSlots[(self.radioInitStep >= 10) ? 1 : 0] = b[2];
            } else if (expectedOp == 0x01) {
                self.capFlags = (uint16_t)b[2] | ((uint16_t)b[3] << 8);
            } else if (expectedOp == 0x02) {
                self.healthFlags = (uint16_t)b[2] | ((uint16_t)b[3] << 8);
            } else if (expectedOp == 0x03) {
                self.firmwareRev = [NSString stringWithFormat:@"%u.%u.%u", b[2], b[3], b[4]];
            }
            self.radioInitStep += 1;
            [self sendCurrentRadioInitStep];
            return;
        }
    }

    switch (op) {
        case 0x55: // CHARGER_STATE_CHANGE
        case 0xD4: // READ_CHARGER_STATE_RESPONSE
            if (value.length >= 3) {
                self.mippCharging = (b[2] != 0);
                [self publishUserDefaults];
            }
            break;

        case 0x58: // NOTIFY_TO_DISCONNECT
            [self sendMiPPBytes:kRespDisconnectAck length:sizeof(kRespDisconnectAck) label:@"DISCONNECT_ACK"];
            break;

        case 0x5D: // STYLUS_ERROR_REPORT
            [self sendMiPPBytes:kRespErrorAck length:sizeof(kRespErrorAck) label:@"ERROR_REPORT_ACK"];
            break;

        case 0xDF: // STYLUS_DOUBLE_TAP_REPORT
            [self emitGesture:@"doubletap" payload:value];
            break;

        case 0xE3: { // STYLUS_SLIDE_REPORT
            NSString *dir = @"swipe_up";
            if (value.length >= 3 && (b[2] == 0x02u || b[2] == 0x5Bu)) {
                dir = @"swipe_down";
            }
            [self emitGesture:dir payload:value];
            break;
        }

        case 0xDC: // STYLUS_PINCH_PRESSURE_REPORT
            if (value.length >= 3 && b[2] == 0x00u) {
                [self handleSqueezeReleaseWithPayload:value];
            } else {
                [self handleSqueezePressWithPayload:value];
            }
            break;

        case 0x81: // READ_PEN_FEATURE_RESPONSE
            [self log:@"MiPP pen features: [%@]", hexString(value)];
            break;

        default:
            break;
    }
}

// -----------------------------------------------------------------------------
// Bounded, rate-limited Bluetooth connect / auto-pair (zero continuous scan)
// -----------------------------------------------------------------------------
- (void)connectionComplete:(id)device status:(IOReturn)status {
    (void)device;
    if (self.verbose) {
        [self log:@"IOBluetooth async openConnection completed status=0x%x", status];
    }
}

- (void)devicePairingFinished:(id)sender error:(IOReturn)error {
    (void)sender;
    [self log:@"IOBluetoothDevicePair finished error=0x%x", error];
    self.activePair = nil;
    if (error == kIOReturnSuccess) {
        [self tryCoreBluetoothReconnect:YES];
    }
}

- (void)requestMagneticConnect {
    [self requestMagneticConnectForce:NO];
}

- (void)requestMagneticConnectForce:(BOOL)force {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!force && (now - self.lastConnectAttempt < 5.0)) return;
    self.lastConnectAttempt = now;

    if (self.targetMac.length == 17) {
        IOBluetoothDevice *dev = [IOBluetoothDevice deviceWithAddressString:self.targetMac];
        if (dev) {
            if (dev.name.length > 0) {
                self.penName = dev.name;
                [self refreshPenModel];
            }
            if (!dev.isConnected) {
                [self log:@"connecting IOBluetoothDevice %@ (%@)", self.targetMac, dev.name ?: @"Xiaomi Focus Pen"];
                IOReturn kr = [dev openConnection:self withPageTimeout:4000 authenticationRequired:NO];
                if (kr != kIOReturnSuccess && !dev.isPaired && !self.activePair) {
                    [self log:@"device not yet paired; starting IOBluetoothDevicePair for %@", self.targetMac];
                    IOBluetoothDevicePair *pair = [IOBluetoothDevicePair pairWithDevice:dev];
                    pair.delegate = self;
                    self.activePair = pair;
                    [pair start];
                }
            }
        }
    }

    [self tryCoreBluetoothReconnect:YES];
}

- (void)syncFromIOBluetoothPairedDevices {
    NSArray *paired = [IOBluetoothDevice pairedDevices];
    for (IOBluetoothDevice *dev in paired) {
        NSString *addr = normalizeMac(dev.addressString);
        BOOL matchesMac = (self.targetMac.length == 17 && [addr isEqualToString:self.targetMac]);
        BOOL matchesName = isXiaomiStylusName(dev.name);
        if (!matchesMac && !matchesName) continue;

        if (dev.name.length > 0) {
            self.penName = dev.name;
            [self refreshPenModel];
        }
        if (addr.length == 17 && !self.targetMac) self.targetMac = addr;
        if (dev.isConnected) {
            self.bleConnected = YES;
        }
    }
}

- (void)tryCoreBluetoothReconnect:(BOOL)allowBoundedScan {
    if (self.central.state != CBManagerStatePoweredOn) return;

    NSArray<CBPeripheral *> *connected = [self.central retrieveConnectedPeripheralsWithServices:@[
        kMiPPServiceUUID, kHidServiceUUID, kBatteryServiceUUID
    ]];
    for (CBPeripheral *p in connected) {
        if (isXiaomiStylusName(p.name)) {
            [self connectPeripheral:p];
            return;
        }
    }

    if (allowBoundedScan && !self.scanning && !self.bleConnected) {
        [self startBoundedScan:12.0];
    }
}

- (void)startBoundedScan:(NSTimeInterval)durationSec {
    if (self.central.state != CBManagerStatePoweredOn || self.scanning) return;
    self.scanning = YES;
    [self log:@"starting bounded BLE discovery (%.0fs max)", durationSec];
    [self.central scanForPeripheralsWithServices:@[kMiPPServiceUUID, kHidServiceUUID, kBatteryServiceUUID]
                                         options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @NO}];

    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(durationSec * NSEC_PER_SEC)),
                              DISPATCH_TIME_FOREVER, (uint64_t)(0.5 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(t, ^{
        [weakSelf stopBoundedScan];
        if (weakSelf.dumpGattMode && !weakSelf.bleConnected) {
            [weakSelf log:@"--dump-gatt timed out without finding a Xiaomi stylus"];
            CFRunLoopStop(CFRunLoopGetMain());
        }
    });
    dispatch_resume(t);
    self.scanTimeoutTimer = t;
}

- (void)stopBoundedScan {
    [self cancelTimer:&_scanTimeoutTimer];
    if (self.scanning) {
        [self.central stopScan];
        self.scanning = NO;
        if (self.verbose) [self log:@"stopped bounded BLE scan"];
    }
}

- (void)connectPeripheral:(CBPeripheral *)p {
    [self stopBoundedScan];
    [self cancelAllMiPPTimers];
    [self resetPeripheralIdentity];
    self.penPeripheral = p;
    self.mippWriteChar = nil;
    self.mippNotifyChar = nil;
    self.mippReady = NO;
    self.radioInitOK = NO;
    self.oemConfigSent = NO;
    p.delegate = self;
    if (p.name.length > 0) {
        self.penName = p.name;
        [self refreshPenModel];
    }
    [self log:@"connecting CoreBluetooth peripheral: %@ (%@)", p.name ?: @"unknown", p.identifier.UUIDString];
    [self.central connectPeripheral:p options:nil];
}

// -----------------------------------------------------------------------------
// CBCentralManagerDelegate & CBPeripheralDelegate
// -----------------------------------------------------------------------------
- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central.state == CBManagerStatePoweredOn) {
        [self tryCoreBluetoothReconnect:self.dumpGattMode || self.lastCharger.attached];
    } else if (central.state == CBManagerStatePoweredOff) {
        [self stopBoundedScan];
        [self cancelAllMiPPTimers];
        self.bleConnected = NO;
        self.mippReady = NO;
        self.radioInitOK = NO;
        [self publishUserDefaults];
    }
}

- (void)centralManager:(CBCentralManager *)central
 didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                  RSSI:(NSNumber *)RSSI {
    (void)central;
    (void)RSSI;
    NSString *advName = advertisementData[CBAdvertisementDataLocalNameKey];
    NSString *candidate = peripheral.name.length > 0 ? peripheral.name : advName;
    if (!isXiaomiStylusName(candidate)) return;
    if (candidate.length > 0) {
        self.penName = candidate;
        [self refreshPenModel];
    }
    [self connectPeripheral:peripheral];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    (void)central;
    self.bleConnected = YES;
    self.dockRetryCount = 0;
    [self cancelDockReconnectRetry];
    [self log:@"connected to %@; discovering GATT services", peripheral.name ?: self.penName];
    if (self.dumpGattMode) {
        [peripheral discoverServices:nil];
    } else {
        [peripheral discoverServices:@[kMiPPServiceUUID, kBatteryServiceUUID, kDeviceInfoServiceUUID, kHidServiceUUID]];
    }
    [self publishUserDefaults];
}

- (void)centralManager:(CBCentralManager *)central
didFailToConnectPeripheral:(CBPeripheral *)peripheral
                     error:(NSError *)error {
    (void)central;
    (void)peripheral;
    [self cancelAllMiPPTimers];
    self.bleConnected = NO;
    self.mippReady = NO;
    self.radioInitOK = NO;
    [self log:@"connect failed (%@)", error ? error.localizedDescription : @"unknown"];
    [self publishUserDefaults];
    [self scheduleDockReconnectRetry];
}

- (void)centralManager:(CBCentralManager *)central
didDisconnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    (void)central;
    (void)peripheral;
    [self cancelAllMiPPTimers];
    [self resetPeripheralIdentity];
    self.bleConnected = NO;
    self.mippReady = NO;
    self.radioInitOK = NO;
    self.oemConfigSent = NO;
    self.mippWriteChar = nil;
    self.mippNotifyChar = nil;
    self.mippCharging = NO;
    self.penPeripheral = nil;
    [self log:@"disconnected (%@)", error ? error.localizedDescription : @"clean"];
    [self publishUserDefaults];
    if (self.pendingRepairReconnect) {
        self.pendingRepairReconnect = NO;
        [self cancelTimer:&_repairFallbackTimer];
        [self handleChargerUpdated];
        [self requestMagneticConnectForce:YES];
        return;
    }
    if (self.lastCharger.attached) {
        [self scheduleDockReconnectRetry];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (error) return;
    for (CBService *svc in peripheral.services) {
        if (self.dumpGattMode) {
            printf("GATT Service: %s\n", svc.UUID.UUIDString.UTF8String);
            [peripheral discoverCharacteristics:nil forService:svc];
        } else if ([svc.UUID isEqual:kMiPPServiceUUID]) {
            [peripheral discoverCharacteristics:@[kMiPPWriteCharUUID, kMiPPReadNotifyCharUUID] forService:svc];
        } else if ([svc.UUID isEqual:kBatteryServiceUUID]) {
            [peripheral discoverCharacteristics:@[kBatteryLevelCharUUID] forService:svc];
        } else if ([svc.UUID isEqual:kDeviceInfoServiceUUID]) {
            [peripheral discoverCharacteristics:@[kModelNumberCharUUID, kFirmwareRevCharUUID, kPnpIdCharUUID] forService:svc];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
didDiscoverCharacteristicsForService:(CBService *)service
             error:(NSError *)error {
    if (error) return;
    for (CBCharacteristic *ch in service.characteristics) {
        if (self.dumpGattMode) {
            printf("  Char %s props=0x%lx\n", ch.UUID.UUIDString.UTF8String, (unsigned long)ch.properties);
            if (ch.properties & CBCharacteristicPropertyRead) {
                [peripheral readValueForCharacteristic:ch];
            }
            continue;
        }
        if ([ch.UUID isEqual:kMiPPWriteCharUUID]) {
            self.mippWriteChar = ch;
        } else if ([ch.UUID isEqual:kMiPPReadNotifyCharUUID]) {
            self.mippNotifyChar = ch;
            if (ch.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate)) {
                [peripheral setNotifyValue:YES forCharacteristic:ch];
            }
        } else if ([ch.UUID isEqual:kBatteryLevelCharUUID]) {
            [peripheral readValueForCharacteristic:ch];
            if (ch.properties & CBCharacteristicPropertyNotify) {
                [peripheral setNotifyValue:YES forCharacteristic:ch];
            }
        } else if ([ch.UUID isEqual:kModelNumberCharUUID] ||
                   [ch.UUID isEqual:kFirmwareRevCharUUID] ||
                   [ch.UUID isEqual:kPnpIdCharUUID]) {
            [peripheral readValueForCharacteristic:ch];
        }
    }

    if (!self.dumpGattMode && !self.mippReady && self.mippWriteChar && self.mippNotifyChar) {
        const BOOL waitsForCccd = (self.mippNotifyChar.properties &
                                   (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate)) != 0;
        if (!waitsForCccd || self.mippNotifyChar.isNotifying) {
            self.mippReady = YES;
            [self log:@"MiPP service ready (0000FE10/FE11/FE12); starting 17-step 120Hz radio init"];
            [self startFe10RadioInit];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic
             error:(NSError *)error {
    (void)peripheral;
    if (self.dumpGattMode) return;
    if (![characteristic.UUID isEqual:kMiPPReadNotifyCharUUID]) return;
    if (error) {
        [self log:@"FE12 CCCD notify enable failed (%@); starting fallback handshake", error.localizedDescription];
    }
    if (!self.mippReady && self.mippWriteChar && self.mippNotifyChar) {
        self.mippReady = YES;
        [self log:@"MiPP FE12 notifications active; starting 17-step 120Hz radio init"];
        [self startFe10RadioInit];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
             error:(NSError *)error {
    (void)peripheral;
    if (error || !characteristic.value) return;

    if (self.dumpGattMode) {
        printf("    Value %s (%lu B): %s\n",
               characteristic.UUID.UUIDString.UTF8String,
               (unsigned long)characteristic.value.length,
               hexString(characteristic.value).UTF8String);
        return;
    }

    if ([characteristic.UUID isEqual:kMiPPReadNotifyCharUUID]) {
        [self handleMiPPNotify:characteristic.value];
        return;
    }

    if ([characteristic.UUID isEqual:kBatteryLevelCharUUID] && characteristic.value.length >= 1) {
        const uint8_t *b = characteristic.value.bytes;
        if (b[0] <= 100) {
            self.bleSoc = b[0];
            [self publishUserDefaults];
        }
    } else if ([characteristic.UUID isEqual:kFirmwareRevCharUUID]) {
        NSString *fw = [[NSString alloc] initWithData:characteristic.value encoding:NSUTF8StringEncoding];
        if (fw.length > 0 && self.firmwareRev.length == 0) {
            self.firmwareRev = [fw stringByTrimmingCharactersInSet:[NSCharacterSet controlCharacterSet]];
            [self publishUserDefaults];
        }
    } else if ([characteristic.UUID isEqual:kPnpIdCharUUID] && characteristic.value.length >= 7) {
        const uint8_t *p = characteristic.value.bytes;
        self.pnpVid = (uint16_t)(p[1] | ((uint16_t)p[2] << 8));
        self.pnpPid = (uint16_t)(p[3] | ((uint16_t)p[4] << 8));
        [self refreshPenModel];
        [self log:@"PnP ID: src=%u vid=0x%04x pid=0x%04x model=%@ pressureMax=%ld",
             p[0], self.pnpVid, self.pnpPid, self.penModel, (long)[self resolvedPressureMax]];
        if (self.mippReady && !self.radioInitActive && !self.oemConfigSent &&
            [self.penModel isEqualToString:@"P81c"]) {
            [self enqueueOemPenConfig];
        }
        [self publishUserDefaults];
    } else if ([characteristic.UUID isEqual:kModelNumberCharUUID]) {
        NSString *model = [[NSString alloc] initWithData:characteristic.value encoding:NSUTF8StringEncoding];
        if (model.length > 0) {
            [self log:@"pen model number: %@", model];
        }
    }
}

// -----------------------------------------------------------------------------
// Unified org.piano.pen UserDefaults publication (read by PianoPencilBanner)
// -----------------------------------------------------------------------------
- (void)publishUserDefaults {
    NSInteger effectiveSoc = self.lastCharger.chargerSocValid ? self.lastCharger.chargerSoc
                           : (self.bleSoc >= 0 ? self.bleSoc : -1);
    BOOL effectiveCharging = self.lastCharger.charging || self.mippCharging;

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"Name"] = self.penName ?: @"Xiaomi Focus Pen";
    d[@"PenModel"] = self.penModel ?: @"Unknown";
    d[@"PressureMax"] = @([self resolvedPressureMax]);
    d[@"HapticsSupported"] = @(self.mippReady && ![self isConfirmedM80p]);
    d[@"RadioInitOK"] = @(self.radioInitOK);
    d[@"CapFlags"] = @(self.capFlags);
    d[@"HealthFlags"] = @(self.healthFlags);
    if (self.targetMac.length == 17) d[@"MAC"] = self.targetMac;
    if (effectiveSoc >= 0 && effectiveSoc <= 100) d[@"SOC"] = @(effectiveSoc);
    d[@"Connected"] = @(self.bleConnected);
    d[@"MiPPReady"] = @(self.mippReady);
    d[@"Attached"] = @(self.lastCharger.attached);
    d[@"Charging"] = @(effectiveCharging);
    d[@"Full"] = @(self.lastCharger.full);
    if (self.firmwareRev.length > 0) d[@"Firmware"] = self.firmwareRev;
    if (self.pnpPid > 0) d[@"PnPPid"] = @(self.pnpPid);
    if (self.lastGesture.length > 0) {
        d[@"LastGesture"] = self.lastGesture;
        d[@"GestureSeq"] = @(self.gestureSeq);
    }
    d[@"UpdatedAt"] = @((NSInteger)[[NSDate date] timeIntervalSince1970]);

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setPersistentDomain:d forName:kPenDefaultsDomain];
    [defaults synchronize];

    if (effectiveSoc != self.lastPublishedSoc) {
        self.lastPublishedSoc = effectiveSoc;
        if (self.verbose) {
            [self log:@"published org.piano.pen: name=%@ model=%@ mac=%@ soc=%ld%% connected=%d mipp=%d radio=%d attached=%d charging=%d",
                 d[@"Name"], d[@"PenModel"], d[@"MAC"] ?: @"-", (long)effectiveSoc,
                 self.bleConnected, self.mippReady, self.radioInitOK, self.lastCharger.attached, effectiveCharging];
        }
    }
}

@end

static int printStatusOnly(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kChargerServiceName.UTF8String));
    PianoPenSnapshot *snap = readChargerSnapshot(svc);
    if (svc != IO_OBJECT_NULL) IOObjectRelease(svc);

    NSDictionary *saved = [[NSUserDefaults standardUserDefaults] persistentDomainForName:kPenDefaultsDomain];
    printf("PianoPenCharger service: %s\n", snap.servicePresent ? "present" : "not loaded");
    if (snap.servicePresent) {
        printf("  Attached=%d Mislocated=%d Charging=%d Full=%d PenSOC=%ld PenMAC=%s BleConnectSeq=%lu\n",
               snap.attached, snap.mislocated, snap.charging, snap.full,
               (long)snap.chargerSoc, snap.penMac ? snap.penMac.UTF8String : "(none)",
               (unsigned long)snap.bleConnectSeq);
    }
    printf("UserDefaults (%s):\n", kPenDefaultsDomain.UTF8String);
    printf("  Name=%s Model=%s PressureMax=%ld MAC=%s SOC=%s Connected=%d MiPPReady=%d RadioInitOK=%d Charging=%d Firmware=%s\n",
           [saved[@"Name"] isKindOfClass:[NSString class]] ? [saved[@"Name"] UTF8String] : "(none)",
           [saved[@"PenModel"] isKindOfClass:[NSString class]] ? [saved[@"PenModel"] UTF8String] : "Unknown",
           saved[@"PressureMax"] ? [saved[@"PressureMax"] integerValue] : 0L,
           [saved[@"MAC"] isKindOfClass:[NSString class]] ? [saved[@"MAC"] UTF8String] : "(none)",
           saved[@"SOC"] ? [[saved[@"SOC"] stringValue] UTF8String] : "(none)",
           [saved[@"Connected"] boolValue],
           [saved[@"MiPPReady"] boolValue],
           [saved[@"RadioInitOK"] boolValue],
           [saved[@"Charging"] boolValue],
           [saved[@"Firmware"] isKindOfClass:[NSString class]] ? [saved[@"Firmware"] UTF8String] : "(none)");
    return 0;
}

static int postCliCommand(NSString *cmd, NSDictionary *userInfo) {
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:kCommandNotificationName
                                                                   object:cmd
                                                                 userInfo:userInfo
                                                       deliverImmediately:YES];
    printf("Sent command '%s' to running piano-pen-daemon.\n", cmd.UTF8String);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        kBatteryServiceUUID     = [CBUUID UUIDWithString:@"180F"];
        kBatteryLevelCharUUID   = [CBUUID UUIDWithString:@"2A19"];
        kDeviceInfoServiceUUID  = [CBUUID UUIDWithString:@"180A"];
        kModelNumberCharUUID    = [CBUUID UUIDWithString:@"2A24"];
        kFirmwareRevCharUUID    = [CBUUID UUIDWithString:@"2A28"];
        kPnpIdCharUUID          = [CBUUID UUIDWithString:@"2A50"];
        kHidServiceUUID         = [CBUUID UUIDWithString:@"1812"];

        kMiPPServiceUUID        = [CBUUID UUIDWithString:@"0000FE10-AA6C-462A-964A-7F2ED5B3E512"];
        kMiPPWriteCharUUID      = [CBUUID UUIDWithString:@"0000FE11-AA6C-462A-964A-7F2ED5B3E512"];
        kMiPPReadNotifyCharUUID = [CBUUID UUIDWithString:@"0000FE12-AA6C-462A-964A-7F2ED5B3E512"];

        BOOL dumpGatt = NO;
        BOOL verbose = NO;
        for (int i = 1; i < argc; ++i) {
            if (strcmp(argv[i], "--status") == 0) return printStatusOnly();
            if (strcmp(argv[i], "--find-pen") == 0) return postCliCommand(@"find-pen", nil);
            if (strcmp(argv[i], "--apply-config") == 0) return postCliCommand(@"apply-config", nil);
            if (strcmp(argv[i], "--repair-ble") == 0) return postCliCommand(@"repair-ble", nil);
            if (strcmp(argv[i], "--haptic-test") == 0) {
                NSString *pat = (i + 1 < argc) ? [NSString stringWithUTF8String:argv[i + 1]] : @"short";
                return postCliCommand(@"haptic-tick", @{@"pattern": pat ?: @"short"});
            }
            if (strcmp(argv[i], "--dump-gatt") == 0) { dumpGatt = YES; verbose = YES; }
            if (strcmp(argv[i], "--verbose") == 0 || strcmp(argv[i], "-v") == 0) verbose = YES;
            if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
                printf("Usage: piano-pen-daemon [--status | --dump-gatt | --verbose | --find-pen | --haptic-test <short|short2|light|long> | --apply-config | --repair-ble]\n");
                return 0;
            }
        }

        installAsyncSafeSignals();

        PianoPenDaemon *daemon = [[PianoPenDaemon alloc] init];
        daemon.dumpGattMode = dumpGatt;
        daemon.verbose = verbose;
        [daemon start];

        CFRunLoopRun();

        [daemon stop];
    }
    return 0;
}

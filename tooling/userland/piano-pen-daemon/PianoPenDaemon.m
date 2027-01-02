// SPDX-License-Identifier: BSD-2-Clause-Patent
// PianoPenDaemon: zero-idle-overhead macOS companion daemon for Xiaomi Focus Pen
// (M80p), Xiaomi Focus Pen Pro (P81c), and Xiaomi Smart Pen on Xiaomi Pad 8 Pro.
//
// Factory-verified protocols (extracted from stock HyperOS OS4.0.5.0.XPYCNXM
// sc96231_tx.ko, mca_wireless_revchg.ko, and BluetoothExtension.apk
// MiuiBleOobHelperService):
//   - IOKit PianoPenCharger watcher (IONotificationPort + IOServiceAddInterestNotification,
//     0.0% idle CPU when detached; zero continuous BLE scanning).
//   - Magnetic auto-connect/pair using exact 6-byte PenMAC read over Qi from SC96231
//     (0x200001de..01e3) on attach / RTX_INT_TX_BLE_CONNECT.
//   - Xiaomi MiPP GATT Service:
//       Service:     0000FE10-AA6C-462A-964A-7F2ED5B3E512
//       Write:       0000FE11-AA6C-462A-964A-7F2ED5B3E512
//       Read/Notify: 0000FE12-AA6C-462A-964A-7F2ED5B3E512
//     Handles wake/sleep sync (0x56, 0x61), Hall dock state sync (0x51),
//     charger state query/notify (0x54/0xD4/0x55), pen feature query (0x01/0x81),
//     disconnect/error ACK (0x58->D8 00, 0x5D->DD 00), and gesture notifications
//     (double-tap 0xDF, slide 0xE3, pinch 0xDC).
//   - Standard BLE Battery (0x180F/0x2A19) + Device Info (0x180A/0x2A28, 0x2A50).
//   - Pure IOKit system sleep/wake (IORegisterForSystemPower, zero AppKit/GPU cost).

#import <Foundation/Foundation.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <IOBluetooth/IOBluetooth.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <signal.h>

static NSString *const kPenDefaultsDomain = @"org.piano.pen";
static NSString *const kChargerServiceName = @"PianoPenCharger";
static NSString *const kGestureNotificationName = @"org.piano.pen.gesture";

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

// Verified MiPP command frames (from MiuiBleOobHelperService.<clinit>)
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
    // Exact official STYLUS_NAME list from MiuiBleOobHelperService + Chinese variants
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

static NSString *hexString(NSData *data) {
    const uint8_t *b = data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 3];
    for (NSUInteger i = 0; i < data.length; ++i) {
        [s appendFormat:(i + 1 < data.length) ? @"%02X " : @"%02X", b[i]];
    }
    return s;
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

@interface PianoPenDaemon : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@property (nonatomic, strong) CBCentralManager *central;
@property (nonatomic, strong, nullable) CBPeripheral *penPeripheral;
@property (nonatomic, strong, nullable) CBCharacteristic *mippWriteChar;
@property (nonatomic, strong, nullable) CBCharacteristic *mippNotifyChar;
@property (nonatomic, assign) BOOL dumpGattMode;
@property (nonatomic, assign) BOOL verbose;
@property (nonatomic, assign) BOOL bleConnected;
@property (nonatomic, assign) BOOL mippReady;
@property (nonatomic, assign) BOOL mippCharging;
@property (nonatomic, assign) BOOL scanning;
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

// Cached state
@property (nonatomic, copy, nullable) NSString *targetMac;
@property (nonatomic, copy) NSString *penName;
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

@implementation PianoPenDaemon

- (instancetype)init {
    self = [super init];
    if (self) {
        _penName = @"Xiaomi Focus Pen";
        _bleSoc = -1;
        _lastPublishedSoc = -1;
        _lastCharger = [[PianoPenSnapshot alloc] init];
        NSDictionary *saved = [[NSUserDefaults standardUserDefaults] persistentDomainForName:kPenDefaultsDomain];
        if ([saved[@"MAC"] isKindOfClass:[NSString class]]) {
            _targetMac = normalizeMac(saved[@"MAC"]);
        }
        if ([saved[@"Name"] isKindOfClass:[NSString class]] && [saved[@"Name"] length] > 0) {
            _penName = [saved[@"Name"] copy];
        }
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

    // Inspect already-paired Bluetooth devices once at startup (zero radio scan).
    [self syncFromIOBluetoothPairedDevices];
    [self publishUserDefaults];
}

- (void)stop {
    [self stopBoundedScan];
    [self cancelDockReconnectRetry];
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
    // Only run a low-frequency 2.5 s check while the pen is physically docked.
    // When detached, cancel the timer completely for 0.0% idle CPU.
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
            // Wake pen immediately when lifted off the magnetic dock.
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
// Xiaomi MiPP (0000FE10) GATT Command Helpers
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

- (void)runMiPPInitHandshake {
    if (!self.mippReady) return;
    [self sendMiPPBytes:kCmdForceSleepExit length:sizeof(kCmdForceSleepExit) label:@"FORCE_SLEEP_EXIT"];
    [self sendMiPPBytes:kCmdPadScreenOn length:sizeof(kCmdPadScreenOn) label:@"PAD_SCREEN_ON"];
    [self sendMiPPHallState:self.lastCharger.attached];
    [self sendMiPPBytes:kCmdReadPenFeature length:sizeof(kCmdReadPenFeature) label:@"READ_PEN_FEATURE"];
    [self sendMiPPBytes:kCmdReadChargerState length:sizeof(kCmdReadChargerState) label:@"READ_CHARGER_STATE"];
}

- (void)handleSystemSleepWithNotification:(long)notificationID {
    [self stopBoundedScan];
    [self cancelDockReconnectRetry];
    if (self.mippReady) {
        [self sendMiPPBytes:kCmdPadScreenOff length:sizeof(kCmdPadScreenOff) label:@"PAD_SCREEN_OFF"];
        [self sendMiPPBytes:kCmdForceSleepEnter length:sizeof(kCmdForceSleepEnter) label:@"FORCE_SLEEP_ENTER"];
        // Allow up to 150 ms for CoreBluetooth to flush queued MiPP sleep writes before suspending.
        io_connect_t domain = self.rootPowerDomain;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(150 * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            if (domain != IO_OBJECT_NULL) {
                IOAllowPowerChange(domain, notificationID);
            }
        });
        return;
    }
    if (self.rootPowerDomain != IO_OBJECT_NULL) {
        IOAllowPowerChange(self.rootPowerDomain, notificationID);
    }
}

- (void)cancelDockReconnectRetry {
    if (self.dockRetryTimer) {
        dispatch_source_cancel(self.dockRetryTimer);
        self.dockRetryTimer = nil;
    }
}

- (void)scheduleDockReconnectRetry {
    if (self.bleConnected || !self.lastCharger.attached) return;
    if (self.dockRetryCount >= 4) return;
    [self cancelDockReconnectRetry];
    const uint64_t delaySec = (uint64_t)(2u << self.dockRetryCount);  // 2s, 4s, 8s, 16s bounded backoff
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
            [strongSelf requestMagneticConnect];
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

- (void)handleMiPPNotify:(NSData *)value {
    if (value.length < 1) return;
    const uint8_t *b = value.bytes;
    const uint8_t op = b[0];
    if (self.verbose) {
        [self log:@"MiPP RX: [%@]", hexString(value)];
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
            [self emitGesture:@"double-tap" payload:value];
            break;

        case 0xE3: // STYLUS_SLIDE_REPORT
            [self emitGesture:@"slide" payload:value];
            break;

        case 0xDC: // STYLUS_PINCH_PRESSURE_REPORT
            [self emitGesture:@"pinch" payload:value];
            break;

        case 0x81: // READ_PEN_FEATURE_RESPONSE
            [self log:@"MiPP pen features: [%@]", hexString(value)];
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
             gesture, (unsigned long)self.gestureSeq, hexString(payload)];
    }
    NSDictionary *info = @{
        @"gesture": gesture,
        @"seq": @(self.gestureSeq),
        @"hex": hexString(payload),
    };
    [[NSDistributedNotificationCenter defaultCenter] postNotificationName:kGestureNotificationName
                                                                   object:gesture
                                                                 userInfo:info
                                                       deliverImmediately:YES];
    [self publishUserDefaults];
}

// -----------------------------------------------------------------------------
// Bounded, rate-limited Bluetooth connect / auto-pair (zero continuous scan)
// -----------------------------------------------------------------------------
- (void)requestMagneticConnect {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastConnectAttempt < 5.0) return;
    self.lastConnectAttempt = now;

    if (self.targetMac.length == 17) {
        IOBluetoothDevice *dev = [IOBluetoothDevice deviceWithAddressString:self.targetMac];
        if (dev) {
            if (dev.name.length > 0) self.penName = dev.name;
            if (!dev.isConnected) {
                [self log:@"connecting IOBluetoothDevice %@ (%@)", self.targetMac, dev.name ?: @"Xiaomi Focus Pen"];
                IOReturn kr = [dev openConnection:nil withPageTimeout:4000 authenticationRequired:NO];
                if (kr != kIOReturnSuccess && !dev.isPaired) {
                    [self log:@"device not yet paired; starting IOBluetoothDevicePair for %@", self.targetMac];
                    IOBluetoothDevicePair *pair = [IOBluetoothDevicePair pairWithDevice:dev];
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

        if (dev.name.length > 0) self.penName = dev.name;
        if (addr.length == 17 && !self.targetMac) self.targetMac = addr;
        if (dev.isConnected) {
            self.bleConnected = YES;
        }
    }
}

- (void)tryCoreBluetoothReconnect:(BOOL)allowBoundedScan {
    if (self.central.state != CBManagerStatePoweredOn) return;

    // Zero-radio-cost lookup of already-connected MiPP / HID / Battery peripherals.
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
    if (self.scanTimeoutTimer) {
        dispatch_source_cancel(self.scanTimeoutTimer);
        self.scanTimeoutTimer = nil;
    }
    if (self.scanning) {
        [self.central stopScan];
        self.scanning = NO;
        if (self.verbose) [self log:@"stopped bounded BLE scan"];
    }
}

- (void)connectPeripheral:(CBPeripheral *)p {
    [self stopBoundedScan];
    self.penPeripheral = p;
    self.mippWriteChar = nil;
    self.mippNotifyChar = nil;
    self.mippReady = NO;
    p.delegate = self;
    if (p.name.length > 0) self.penName = p.name;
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
        self.bleConnected = NO;
        self.mippReady = NO;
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
    if (candidate.length > 0) self.penName = candidate;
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
    self.bleConnected = NO;
    self.mippReady = NO;
    [self log:@"connect failed (%@)", error ? error.localizedDescription : @"unknown"];
    [self publishUserDefaults];
    [self scheduleDockReconnectRetry];
}

- (void)centralManager:(CBCentralManager *)central
didDisconnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    (void)central;
    (void)peripheral;
    self.bleConnected = NO;
    self.mippReady = NO;
    self.mippWriteChar = nil;
    self.mippNotifyChar = nil;
    self.mippCharging = NO;
    [self log:@"disconnected (%@)", error ? error.localizedDescription : @"clean"];
    [self publishUserDefaults];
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
        self.mippReady = YES;
        [self log:@"MiPP service ready (0000FE10/FE11/FE12)"];
        [self runMiPPInitHandshake];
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
        if (fw.length > 0) {
            self.firmwareRev = [fw stringByTrimmingCharactersInSet:[NSCharacterSet controlCharacterSet]];
            [self publishUserDefaults];
        }
    } else if ([characteristic.UUID isEqual:kPnpIdCharUUID] && characteristic.value.length >= 7) {
        const uint8_t *p = characteristic.value.bytes;
        self.pnpVid = (uint16_t)(p[1] | ((uint16_t)p[2] << 8));
        self.pnpPid = (uint16_t)(p[3] | ((uint16_t)p[4] << 8));
        [self log:@"PnP ID: src=%u vid=0x%04x pid=0x%04x (%u)", p[0], self.pnpVid, self.pnpPid, self.pnpPid];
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
            [self log:@"published org.piano.pen: name=%@ mac=%@ soc=%ld%% connected=%d mipp=%d attached=%d charging=%d",
                 d[@"Name"], d[@"MAC"] ?: @"-", (long)effectiveSoc,
                 self.bleConnected, self.mippReady, self.lastCharger.attached, effectiveCharging];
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
    printf("  Name=%s MAC=%s SOC=%s Connected=%d MiPPReady=%d Charging=%d Firmware=%s\n",
           [saved[@"Name"] isKindOfClass:[NSString class]] ? [saved[@"Name"] UTF8String] : "(none)",
           [saved[@"MAC"] isKindOfClass:[NSString class]] ? [saved[@"MAC"] UTF8String] : "(none)",
           saved[@"SOC"] ? [[saved[@"SOC"] stringValue] UTF8String] : "(none)",
           [saved[@"Connected"] boolValue],
           [saved[@"MiPPReady"] boolValue],
           [saved[@"Charging"] boolValue],
           [saved[@"Firmware"] isKindOfClass:[NSString class]] ? [saved[@"Firmware"] UTF8String] : "(none)");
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
            if (strcmp(argv[i], "--dump-gatt") == 0) { dumpGatt = YES; verbose = YES; }
            if (strcmp(argv[i], "--verbose") == 0 || strcmp(argv[i], "-v") == 0) verbose = YES;
            if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
                printf("Usage: piano-pen-daemon [--status | --dump-gatt | --verbose]\n");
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

// SPDX-License-Identifier: BSD-2-Clause-Patent
// PianoPenDaemon: zero-idle-overhead macOS companion daemon for Xiaomi Focus Pen
// & Xiaomi Smart Pen on Xiaomi Pad 8 Pro (piano, SM8750).
//
// Bridges PianoPenCharger (IOKit SC96231 + Hall driver) <-> macOS CoreBluetooth /
// IOBluetooth <-> org.piano.pen UserDefaults (consumed by PianoPencilBanner):
//   - Watches IORegistry "PianoPenCharger" via IONotificationPort +
//     IOServiceAddInterestNotification (event-driven, 0.0% idle CPU).
//   - On magnetic attach / RTX_INT_TX_BLE_CONNECT (PenMAC + BleConnectSeq),
//     triggers bounded, rate-limited Bluetooth auto-connect / pairing to the
//     exact 6-byte PenMAC read over Qi from SC96231 (0x200001de..01e3).
//   - Subscribes to standard BLE Battery Service (0x180F / 0x2A19) notifications
//     and Device Information (0x180A) without continuous background scanning.
//   - Publishes org.piano.pen UserDefaults (Name, MAC, SOC, Connected, Attached,
//     Charging, Firmware, UpdatedAt) for instant HUD display even when undocked.
//   - Provides --status and --dump-gatt diagnostics for live M80p HOGP capture.

#import <Foundation/Foundation.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <IOBluetooth/IOBluetooth.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOMessage.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <signal.h>

static NSString *const kPenDefaultsDomain = @"org.piano.pen";
static NSString *const kChargerServiceName = @"PianoPenCharger";

static CBUUID *kBatteryServiceUUID;
static CBUUID *kBatteryLevelCharUUID;
static CBUUID *kDeviceInfoServiceUUID;
static CBUUID *kModelNumberCharUUID;
static CBUUID *kFirmwareRevCharUUID;
static CBUUID *kHidServiceUUID;

static volatile sig_atomic_t gShouldExit = 0;

static void handleSignal(int sig) {
    (void)sig;
    gShouldExit = 1;
    CFRunLoopStop(CFRunLoopGetMain());
}

static BOOL isXiaomiStylusName(NSString *name) {
    if (!name || name.length == 0) return NO;
    NSString *lower = name.lowercaseString;
    NSArray<NSString *> *keywords = @[
        @"xiaomi focus pen",
        @"focus pen",
        @"xiaomi smart pen",
        @"smart pen",
        @"xiaomi stylus",
        @"mi stylus",
        @"小米焦点触控笔",
        @"小米灵感触控笔",
        @"m80p",
    ];
    for (NSString *kw in keywords) {
        if ([lower containsString:kw]) return YES;
    }
    return NO;
}

static NSString *normalizeMac(NSString *raw) {
    if (!raw || raw.length == 0) return nil;
    NSString *upper = [[raw stringByReplacingOccurrencesOfString:@"-" withString:@":"] uppercaseString];
    if (upper.length == 17) return upper;
    return nil;
}

@interface PianoPenSnapshot : NSObject
@property (nonatomic, assign) BOOL servicePresent;
@property (nonatomic, assign) BOOL attached;
@property (nonatomic, assign) BOOL mislocated;
@property (nonatomic, assign) BOOL charging;
@property (nonatomic, assign) BOOL full;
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
        snap.chargerSoc = [dict[@"PenSOC"] integerValue];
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
@property (nonatomic, assign) BOOL dumpGattMode;
@property (nonatomic, assign) BOOL verbose;
@property (nonatomic, assign) BOOL bleConnected;
@property (nonatomic, assign) BOOL scanning;
@property (nonatomic, strong, nullable) dispatch_source_t scanTimeoutTimer;
@property (nonatomic, strong, nullable) dispatch_source_t chargerPollFallback;
@property (nonatomic, assign) IONotificationPortRef notifyPort;
@property (nonatomic, assign) io_iterator_t matchIter;
@property (nonatomic, assign) io_object_t interestNotif;
@property (nonatomic, assign) io_service_t chargerService;

// Cached state
@property (nonatomic, copy, nullable) NSString *targetMac;
@property (nonatomic, copy) NSString *penName;
@property (nonatomic, copy, nullable) NSString *firmwareRev;
@property (nonatomic, assign) NSInteger bleSoc;
@property (nonatomic, assign) NSInteger lastPublishedSoc;
@property (nonatomic, assign) NSUInteger lastBleConnectSeq;
@property (nonatomic, assign) NSTimeInterval lastConnectAttempt;
@property (nonatomic, strong) PianoPenSnapshot *lastCharger;

- (void)start;
- (void)stop;
- (void)handleChargerUpdated;
- (void)attachChargerService:(io_service_t)svc;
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

    // Also inspect already-paired Bluetooth devices once at startup (zero scanning).
    [self syncFromIOBluetoothPairedDevices];
    [self publishUserDefaults];
}

- (void)stop {
    [self stopBoundedScan];
    if (self.chargerPollFallback) {
        dispatch_source_cancel(self.chargerPollFallback);
        self.chargerPollFallback = nil;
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
    // Only run a low-frequency 2.5 s check while the pen is physically docked
    // (to pick up IORegistry property updates that do not emit kIOGeneralInterest).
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
    const BOOL newlyAttached = snap.attached && !self.lastCharger.attached;
    const BOOL seqAdvanced = (snap.bleConnectSeq > self.lastBleConnectSeq);
    self.lastCharger = snap;
    [self updateActivePollTimer:snap.attached || snap.charging];

    if (snap.penMac.length == 17) {
        self.targetMac = snap.penMac;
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
// Bounded, rate-limited Bluetooth connect / auto-pair (zero continuous scan)
// -----------------------------------------------------------------------------
- (void)requestMagneticConnect {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastConnectAttempt < 5.0) return;
    self.lastConnectAttempt = now;

    // 1. Direct IOBluetooth classic/BLE-paired device connect by exact SC96231 MAC.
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

    // 2. Also attempt CoreBluetooth retrieveConnectedPeripherals (zero radio cost)
    //    and a bounded 12 s targeted scan if still not connected.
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

    // Check already-connected HID / Battery peripherals first (zero scan cost).
    NSArray<CBPeripheral *> *connected = [self.central retrieveConnectedPeripheralsWithServices:@[
        kHidServiceUUID, kBatteryServiceUUID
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
    [self.central scanForPeripheralsWithServices:@[kHidServiceUUID, kBatteryServiceUUID]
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
    [self log:@"connected to %@; discovering GATT services", peripheral.name ?: self.penName];
    if (self.dumpGattMode) {
        [peripheral discoverServices:nil];
    } else {
        [peripheral discoverServices:@[kBatteryServiceUUID, kDeviceInfoServiceUUID, kHidServiceUUID]];
    }
    [self publishUserDefaults];
}

- (void)centralManager:(CBCentralManager *)central
didDisconnectPeripheral:(CBPeripheral *)peripheral
                 error:(NSError *)error {
    (void)central;
    (void)peripheral;
    self.bleConnected = NO;
    [self log:@"disconnected (%@)", error ? error.localizedDescription : @"clean"];
    [self publishUserDefaults];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (error) return;
    for (CBService *svc in peripheral.services) {
        if (self.dumpGattMode) {
            printf("GATT Service: %s\n", svc.UUID.UUIDString.UTF8String);
            [peripheral discoverCharacteristics:nil forService:svc];
        } else if ([svc.UUID isEqual:kBatteryServiceUUID]) {
            [peripheral discoverCharacteristics:@[kBatteryLevelCharUUID] forService:svc];
        } else if ([svc.UUID isEqual:kDeviceInfoServiceUUID]) {
            [peripheral discoverCharacteristics:@[kModelNumberCharUUID, kFirmwareRevCharUUID] forService:svc];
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
        if ([ch.UUID isEqual:kBatteryLevelCharUUID]) {
            [peripheral readValueForCharacteristic:ch];
            if (ch.properties & CBCharacteristicPropertyNotify) {
                [peripheral setNotifyValue:YES forCharacteristic:ch];
            }
        } else if ([ch.UUID isEqual:kModelNumberCharUUID] || [ch.UUID isEqual:kFirmwareRevCharUUID]) {
            [peripheral readValueForCharacteristic:ch];
        }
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
               characteristic.value.description.UTF8String);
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
    NSInteger effectiveSoc = self.lastCharger.chargerSoc > 0 ? self.lastCharger.chargerSoc
                           : (self.bleSoc >= 0 ? self.bleSoc : -1);

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"Name"] = self.penName ?: @"Xiaomi Focus Pen";
    if (self.targetMac.length == 17) d[@"MAC"] = self.targetMac;
    if (effectiveSoc >= 0 && effectiveSoc <= 100) d[@"SOC"] = @(effectiveSoc);
    d[@"Connected"] = @(self.bleConnected);
    d[@"Attached"] = @(self.lastCharger.attached);
    d[@"Charging"] = @(self.lastCharger.charging);
    d[@"Full"] = @(self.lastCharger.full);
    if (self.firmwareRev.length > 0) d[@"Firmware"] = self.firmwareRev;
    d[@"UpdatedAt"] = @((NSInteger)[[NSDate date] timeIntervalSince1970]);

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setPersistentDomain:d forName:kPenDefaultsDomain];
    [defaults synchronize];

    if (effectiveSoc != self.lastPublishedSoc) {
        self.lastPublishedSoc = effectiveSoc;
        if (self.verbose) {
            [self log:@"published org.piano.pen: name=%@ mac=%@ soc=%ld%% connected=%d attached=%d charging=%d",
                 d[@"Name"], d[@"MAC"] ?: @"-", (long)effectiveSoc,
                 self.bleConnected, self.lastCharger.attached, self.lastCharger.charging];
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
    printf("  Name=%s MAC=%s SOC=%s Connected=%d\n",
           [saved[@"Name"] isKindOfClass:[NSString class]] ? [saved[@"Name"] UTF8String] : "(none)",
           [saved[@"MAC"] isKindOfClass:[NSString class]] ? [saved[@"MAC"] UTF8String] : "(none)",
           saved[@"SOC"] ? [[saved[@"SOC"] stringValue] UTF8String] : "(none)",
           [saved[@"Connected"] boolValue]);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        kBatteryServiceUUID = [CBUUID UUIDWithString:@"180F"];
        kBatteryLevelCharUUID = [CBUUID UUIDWithString:@"2A19"];
        kDeviceInfoServiceUUID = [CBUUID UUIDWithString:@"180A"];
        kModelNumberCharUUID = [CBUUID UUIDWithString:@"2A24"];
        kFirmwareRevCharUUID = [CBUUID UUIDWithString:@"2A26"];
        kHidServiceUUID = [CBUUID UUIDWithString:@"1812"];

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

        signal(SIGINT, handleSignal);
        signal(SIGTERM, handleSignal);

        PianoPenDaemon *daemon = [[PianoPenDaemon alloc] init];
        daemon.dumpGattMode = dumpGatt;
        daemon.verbose = verbose;
        [daemon start];

        while (!gShouldExit) {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 60.0, false);
        }

        [daemon stop];
    }
    return 0;
}

// WiiPair – see WiiPair.h and README.md.

#import "WiiPair.h"
#import <objc/message.h>

// ---------------------------------------------------------------- helpers

BOOL WiiPairIsWiiRemote(IOBluetoothDevice *d) {
    NSString *name = d.name;
    // Before its name has been read, macOS reports an unpaired device's address as its name.
    BluetoothDeviceAddress a, b;
    BOOL nameIsAddress = name.length && IOBluetoothNSStringToDeviceAddress(name, &a) == kIOReturnSuccess &&
                         IOBluetoothNSStringToDeviceAddress(d.addressString, &b) == kIOReturnSuccess &&
                         memcmp(a.data, b.data, 6) == 0;
    if (name.length && !nameIsAddress) return [name hasPrefix:@"Nintendo RVL-CNT-01"];
    // Classes of device seen on Wii Remotes: 0x002504 (common), 0x002594, 0x000508 (some -TR models).
    BluetoothClassOfDevice cod = d.classOfDevice;
    return cod == 0x002504 || cod == 0x002594 || cod == 0x000508;
}

static BOOL IsRealAddress(NSString *s) {
    BluetoothDeviceAddress a;
    static const uint8_t zero[6] = {0};
    return s.length && IOBluetoothNSStringToDeviceAddress(s, &a) == kIOReturnSuccess && memcmp(a.data, zero, 6) != 0;
}

static NSString *AddressFromSystemProfiler(void) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/system_profiler"];
    task.arguments = @[ @"-json", @"SPBluetoothDataType" ];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil]) return nil;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSArray *items = [root isKindOfClass:[NSDictionary class]] ? root[@"SPBluetoothDataType"] : nil;
    NSDictionary *info = [items isKindOfClass:[NSArray class]] && items.count ? items[0] : nil;
    if (![info isKindOfClass:[NSDictionary class]]) return nil;
    // macOS 12+: controller_properties.controller_address; macOS 11: local_device_title.general_address
    NSArray *paths = @[ @[ @"controller_properties", @"controller_address" ], @[ @"local_device_title", @"general_address" ] ];
    for (NSArray *p in paths) {
        id section = info[p[0]];
        id addr = [section isKindOfClass:[NSDictionary class]] ? section[p[1]] : nil;
        if ([addr isKindOfClass:[NSString class]] && IsRealAddress(addr)) return addr;
    }
    return nil;
}

NSString *WiiPairHostAddress(void) {
    static NSString *cached;
    if (cached) return cached;
    NSString *a = [IOBluetoothHostController defaultController].addressAsString;
    if (!IsRealAddress(a)) a = AddressFromSystemProfiler();
    if (IsRealAddress(a)) cached = a;
    return cached;
}

BOOL WiiPairMakePIN(NSString *address, BluetoothPINCode *pin) {
    BluetoothDeviceAddress a;
    if (!address || IOBluetoothNSStringToDeviceAddress(address, &a) != kIOReturnSuccess) return NO;
    memset(pin, 0, sizeof *pin);
    for (int i = 0; i < 6; i++) pin->data[i] = a.data[5 - i];
    return YES;
}

uint64_t WiiPairPackPIN(const BluetoothPINCode *pin) {
    uint64_t code = 0;
    for (int i = 5; i >= 0; i--) code = (code << 8) | pin->data[i];
    return code;
}

static SEL NumberSelector(void) {
    return NSSelectorFromString(@"replyPINCodeWithNumber:");
}

BOOL WiiPairNumberMethodAvailable(void) {
    return [IOBluetoothDevicePair instancesRespondToSelector:NumberSelector()];
}

BOOL WiiPairRemovePairing(IOBluetoothDevice *device) {
    SEL remove = NSSelectorFromString(@"remove");
    if (![device respondsToSelector:remove]) return NO;
    ((void (*)(id, SEL))objc_msgSend)(device, remove);
    return YES;
}

static NSString *Hex(const uint8_t *b, int n) {
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < n; i++) [s appendFormat:i ? @" %02x" : @"%02x", b[i]];
    return s;
}

// ---------------------------------------------------------------- WiiPairer

typedef NS_ENUM(int, PairStep) { StepIdle, StepConnect, StepPair, StepDone };

@interface WiiPairer () <IOBluetoothDevicePairDelegate>
@end

@implementation WiiPairer {
    void (^_completion)(IOReturn);
    IOBluetoothDevicePair *_pair;
    PairStep _step;
    uint64_t _gen;
    NSDate *_deadline;
    NSDate *_connectDeadline;
}

- (instancetype)initWithDevice:(IOBluetoothDevice *)device {
    if (!(self = [super init])) return nil;
    _device = device;
    _timeout = 15;
    return self;
}

- (void)log:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2) {
    if (!_logger) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    _logger(msg);
}

- (void)pairWithCompletion:(void (^)(IOReturn))completion {
    _completion = [completion copy];
    _deadline = [NSDate dateWithTimeIntervalSinceNow:_timeout];
    uint64_t gen = ++_gen;
    if (_device.isConnected) {
        [self startPairing];
    } else {
        // Wii Remotes can't authenticate before pairing, so never ask for it. Page timeout
        // 0x2000 slots ≈ 5 s. On macOS 12+ the completion callback may never arrive, so poll too.
        _step = StepConnect;
        _connectDeadline = [NSDate dateWithTimeIntervalSinceNow:7];
        [self log:@"Connecting to %@…", _device.addressString];
        IOReturn r = [_device openConnection:self withPageTimeout:0x2000 authenticationRequired:NO];
        if (r != kIOReturnSuccess) {
            [self finish:r];
            return;
        }
    }
    [self poll:gen];
}

- (void)connectionComplete:(IOBluetoothDevice *)device status:(IOReturn)status {
    if (_step != StepConnect) return;
    if (status == kIOReturnSuccess)
        [self startPairing];
    else
        [self finish:status];
}

- (void)poll:(uint64_t)gen {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self->_gen != gen || self->_step == StepDone) return;
        if (self->_step == StepConnect) {
            if (self->_device.isConnected) {
                [self startPairing];
            } else if ([self->_connectDeadline timeIntervalSinceNow] < 0) {
                [self finish:kIOReturnTimeout];
                return;
            }
        } else if (self->_step == StepPair && !self->_device.isConnected) {
            [self log:@"The Wii Remote dropped the connection during pairing."];
            [self finish:kIOReturnNotAttached];
            return;
        }
        if ([self->_deadline timeIntervalSinceNow] < 0) {
            [self finish:kIOReturnTimeout];
            return;
        }
        [self poll:gen];
    });
}

- (void)startPairing {
    if (_step == StepPair || _step == StepDone) return;
    _step = StepPair;
    if (_button == WiiPairButtonSync && !_hostAddress) _hostAddress = WiiPairHostAddress();  // warm before the PIN request
    [self log:@"Pairing (%@ PIN)…", _button == WiiPairButtonSync ? @"SYNC button" : @"1+2"];
    _pair = [IOBluetoothDevicePair pairWithDevice:_device];
    _pair.delegate = self;
    IOReturn r = [_pair start];
    if (r != kIOReturnSuccess) [self finish:r];
}

- (void)devicePairingPINCodeRequest:(id)sender {
    NSString *source = _button == WiiPairButtonSync ? _hostAddress : _device.addressString;
    BluetoothPINCode pin;
    if (!WiiPairMakePIN(source, &pin)) {
        [self log:@"Can't work out the PIN: the %@ Bluetooth address is unknown.",
                  _button == WiiPairButtonSync ? @"Mac's" : @"Wii Remote's"];
        [self finish:kIOReturnError];
        return;
    }
    BOOL useNumber = _method == WiiPairPINMethodNumber ||
                     (_method == WiiPairPINMethodAuto && [sender respondsToSelector:NumberSelector()]);
    if (useNumber && ![sender respondsToSelector:NumberSelector()]) {
        [self log:@"This macOS has no replyPINCodeWithNumber:; use WiiPairPINMethodBytes."];
        [self finish:kIOReturnUnsupported];
        return;
    }
    if (useNumber) {
        uint64_t code = WiiPairPackPIN(&pin);
        if (pin.data[5] == 0x00)
            [self log:@"Warning: this PIN ends in 0x00, which can't be sent as a number – use the SYNC button."];
        [self log:@"PIN %@ (reversed %@), sent as pairing code 0x%012llx", Hex(pin.data, 6), source, code];
        ((void (*)(id, SEL, id))objc_msgSend)(sender, NumberSelector(), @(code));
    } else {
        [self log:@"PIN %@ (reversed %@), sent as raw bytes", Hex(pin.data, 6), source];
        [sender replyPINCode:6 PINCode:&pin];
    }
}

- (void)devicePairingUserConfirmationRequest:(id)sender numericValue:(BluetoothNumericValue)numericValue {
    [sender replyUserConfirmation:YES];  // not expected for a Wii Remote (no Secure Simple Pairing)
}

- (void)devicePairingFinished:(id)sender error:(IOReturn)error {
    if (_step != StepPair) return;
    [self finish:error];
}

- (void)finish:(IOReturn)result {
    if (_step == StepDone) return;
    _step = StepDone;
    _gen++;
    _pair.delegate = nil;
    if (result != kIOReturnSuccess) [_pair stop];
    _pair = nil;
    void (^c)(IOReturn) = _completion;
    _completion = nil;
    if (c) c(result);
}

- (void)cancel {
    if (_step == StepDone) return;
    _completion = nil;
    [self finish:kIOReturnAborted];
}

@end

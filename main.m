// wiipair – pair a Nintendo Wii Remote with this Mac. See README.md.

#import "WiiPair.h"

static void Usage(void) {
    printf("usage: wiipair [options]\n"
           "\n"
           "With no options: wait for a Wii Remote in pairing mode (press the red SYNC button under\n"
           "the battery cover) and pair it with this Mac.\n"
           "\n"
           "  -l, --list              list the Wii Remotes paired with this Mac, then exit\n"
           "  -u, --unpair ADDR|all   remove a pairing from this Mac, then exit\n"
           "  -d, --device ADDR       only pair the Wii Remote with this address\n"
           "      --one-two           you pressed 1+2 instead of SYNC (needs --method bytes; macOS 11 or earlier)\n"
           "      --method M          how the PIN is given to macOS: auto (default) | number | bytes\n"
           "      --host-address A    this Mac's Bluetooth address, if it can't be detected\n"
           "  -t, --timeout SECONDS   give up after this long (default 60)\n"
           "  -v, --verbose           show each step\n"
           "  -h, --help              this help\n");
}

static void Say(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void Say(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    printf("%s\n", s.UTF8String);
    fflush(stdout);
}

static BOOL SameAddress(NSString *a, NSString *b) {
    BluetoothDeviceAddress x, y;
    return a && b && IOBluetoothNSStringToDeviceAddress(a, &x) == kIOReturnSuccess &&
           IOBluetoothNSStringToDeviceAddress(b, &y) == kIOReturnSuccess && memcmp(x.data, y.data, 6) == 0;
}

static NSArray<IOBluetoothDevice *> *PairedWiiRemotes(void) {
    NSMutableArray *a = [NSMutableArray array];
    for (IOBluetoothDevice *d in [IOBluetoothDevice pairedDevices])
        if (WiiPairIsWiiRemote(d)) [a addObject:d];
    return a;
}

// ---------------------------------------------------------------- pairing session

@interface Session : NSObject <IOBluetoothDeviceInquiryDelegate>
@property (nonatomic, copy) NSString *deviceFilter;
@property (nonatomic) WiiPairButton button;
@property (nonatomic) WiiPairPINMethod method;
@property (nonatomic, copy) NSString *hostAddress;
@property (nonatomic) BOOL verbose;
- (void)start;
@end

@implementation Session {
    IOBluetoothDeviceInquiry *_inquiry;
    IOBluetoothDevice *_candidate;
    WiiPairer *_pairer;
    BOOL _busy;
    int _attempts;
}

- (void)start {
    if (self.button == WiiPairButtonSync && !self.hostAddress) {
        self.hostAddress = WiiPairHostAddress();
        if (!self.hostAddress) {
            Say(@"Can't read this Mac's Bluetooth address. Find it in System Information > Bluetooth and pass "
                @"--host-address.");
            exit(1);
        }
    }
    if (self.verbose)
        Say(@"Mac Bluetooth address %@; PIN method: %@", self.hostAddress ?: @"-",
            self.method == WiiPairPINMethodBytes ? @"bytes"
            : WiiPairNumberMethodAvailable()     ? @"number"
                                                 : @"bytes (number not available)");
    Say(@"Press the red SYNC button on the Wii Remote (under the battery cover)…");
    [self search];
}

- (void)search {
    if (_busy) return;
    if (!_inquiry) {
        _inquiry = [IOBluetoothDeviceInquiry inquiryWithDelegate:self];
        _inquiry.inquiryLength = 4;
        _inquiry.updateNewDeviceNames = YES;
    }
    [_inquiry clearFoundDevices];
    _candidate = nil;
    IOReturn r = [_inquiry start];
    if (r != kIOReturnSuccess) {
        Say(@"Bluetooth search failed to start (0x%08x). Is Bluetooth on, and does Terminal have Bluetooth "
            @"permission (System Settings > Privacy & Security > Bluetooth)?", r);
        exit(1);
    }
}

- (void)consider:(IOBluetoothDevice *)d {
    if (_candidate || _busy || !WiiPairIsWiiRemote(d)) return;
    if (self.deviceFilter && !SameAddress(self.deviceFilter, d.addressString)) return;
    _candidate = d;
    [_inquiry stop];  // -> deviceInquiryComplete
}

- (void)deviceInquiryDeviceFound:(IOBluetoothDeviceInquiry *)sender device:(IOBluetoothDevice *)device {
    if (self.verbose) Say(@"  found %@ [%@]", device.name ?: @"?", device.addressString);
    [self consider:device];
}

- (void)deviceInquiryDeviceNameUpdated:(IOBluetoothDeviceInquiry *)sender
                                device:(IOBluetoothDevice *)device
                      devicesRemaining:(uint32_t)devicesRemaining {
    [self consider:device];
}

- (void)deviceInquiryComplete:(IOBluetoothDeviceInquiry *)sender error:(IOReturn)error aborted:(BOOL)aborted {
    IOBluetoothDevice *d = _candidate;
    _candidate = nil;
    if (d) {
        [self pair:d];
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [self search];
        });
    }
}

- (void)pair:(IOBluetoothDevice *)d {
    if (d.isPaired) {
        Say(@"%@ is already paired with this Mac. If it won't connect, the Wii Remote has probably forgotten the "
            @"pairing: run  wiipair --unpair %@  then pair again.", d.addressString, d.addressString);
        exit(0);
    }
    _busy = YES;
    _attempts++;
    Say(@"Found %@ [%@]. Pairing…", d.name ?: @"Wii Remote", d.addressString);
    _pairer = [[WiiPairer alloc] initWithDevice:d];
    _pairer.button = self.button;
    _pairer.method = self.method;
    _pairer.hostAddress = self.hostAddress;
    if (self.verbose)
        _pairer.logger = ^(NSString *m) {
            Say(@"  %@", m);
        };
    [_pairer pairWithCompletion:^(IOReturn r) {
        [self finished:r device:d];
    }];
}

- (void)finished:(IOReturn)r device:(IOBluetoothDevice *)d {
    _pairer = nil;
    if (r == kIOReturnSuccess) {
        Say(@"Paired %@ [%@].", d.name ?: @"Wii Remote", d.addressString);
        Say(@"macOS now treats it as a game controller. It stays paired: press any button on it to reconnect "
            @"(no SYNC needed).");
        exit(0);
    }
    if (r == kIOReturnNotAttached)
        Say(@"The Wii Remote dropped the connection. If this keeps happening it is refusing pairing after too many "
            @"failed attempts: take its batteries out for a minute, then try again.");
    else if (r == kIOReturnTimeout)
        Say(@"Timed out talking to the Wii Remote (0x%08x). Keep it close to the Mac and press SYNC again.", r);
    else
        Say(@"Pairing was rejected (0x%08x). Make sure you pressed the red SYNC button, not 1+2.", r);
    if (_attempts >= 3) {
        Say(@"Giving up after %d attempts – repeated failures can lock the Wii Remote out for a while.", _attempts);
        exit(1);
    }
    Say(@"Press SYNC again to retry…");
    _busy = NO;
    [self search];
}

@end

// ---------------------------------------------------------------- main

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        Session *session = [Session new];
        NSString *unpair = nil;
        BOOL list = NO;
        double timeout = 60;

        for (int i = 1; i < argc; i++) {
            NSString *a = @(argv[i]);
            BOOL hasNext = i + 1 < argc;
            if ([a isEqualToString:@"-l"] || [a isEqualToString:@"--list"]) {
                list = YES;
            } else if (([a isEqualToString:@"-u"] || [a isEqualToString:@"--unpair"]) && hasNext) {
                unpair = @(argv[++i]);
            } else if (([a isEqualToString:@"-d"] || [a isEqualToString:@"--device"]) && hasNext) {
                session.deviceFilter = @(argv[++i]);
            } else if ([a isEqualToString:@"--one-two"]) {
                session.button = WiiPairButtonOneTwo;
            } else if ([a isEqualToString:@"--method"] && hasNext) {
                NSString *m = @(argv[++i]).lowercaseString;
                NSDictionary *methods = @{@"auto" : @(WiiPairPINMethodAuto), @"number" : @(WiiPairPINMethodNumber),
                                          @"bytes" : @(WiiPairPINMethodBytes)};
                if (!methods[m]) {
                    fprintf(stderr, "--method must be auto, number or bytes\n");
                    return 2;
                }
                session.method = (WiiPairPINMethod)[methods[m] integerValue];
            } else if ([a isEqualToString:@"--host-address"] && hasNext) {
                session.hostAddress = @(argv[++i]);
            } else if (([a isEqualToString:@"-t"] || [a isEqualToString:@"--timeout"]) && hasNext) {
                timeout = atof(argv[++i]);
            } else if ([a isEqualToString:@"-v"] || [a isEqualToString:@"--verbose"]) {
                session.verbose = YES;
            } else if ([a isEqualToString:@"-h"] || [a isEqualToString:@"--help"]) {
                Usage();
                return 0;
            } else {
                fprintf(stderr, "unknown option: %s\n\n", argv[i]);
                Usage();
                return 2;
            }
        }

        if (list) {
            NSArray *paired = PairedWiiRemotes();
            if (!paired.count) Say(@"No Wii Remotes are paired with this Mac.");
            for (IOBluetoothDevice *d in paired)
                Say(@"%@  %@%@", d.addressString, d.name ?: @"Wii Remote", d.isConnected ? @"  (connected)" : @"");
            return 0;
        }

        if (unpair) {
            BOOL all = [unpair isEqualToString:@"all"];
            int removed = 0;
            for (IOBluetoothDevice *d in PairedWiiRemotes()) {
                if (!all && !SameAddress(unpair, d.addressString)) continue;
                if (d.isConnected) [d closeConnection];
                if (!WiiPairRemovePairing(d)) {
                    Say(@"This macOS can't remove pairings from the command line; use System Settings > Bluetooth.");
                    return 1;
                }
                Say(@"Removed the pairing for %@.", d.addressString);
                removed++;
            }
            if (!removed) Say(@"No paired Wii Remote matches %@ (see wiipair --list).", unpair);
            return removed ? 0 : 1;
        }

        if (session.button == WiiPairButtonOneTwo && session.method != WiiPairPINMethodBytes)
            Say(@"Note: a 1+2 PIN ends in a zero byte, which the number method can't send. Expect this to fail "
                @"unless you also pass --method bytes on macOS 11 or earlier.");

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            Say(@"No Wii Remote paired within %.0f seconds.", timeout);
            exit(1);
        });
        [session start];
        CFRunLoopRun();
    }
    return 0;
}

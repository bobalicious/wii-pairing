// Tests for WiiPair. No hardware needed. Run: tests/run-tests.sh
#import "../WiiPair.h"
#import <dlfcn.h>

static int gFail = 0;
static void Check(BOOL ok, const char *name, NSString *detail) {
    if (!ok) gFail++;
    printf("%s  %-60s %s\n", ok ? "PASS" : "FAIL", name, detail.UTF8String);
}

// Apple's own conversion, used by the Bluetooth daemon on macOS 12+ (private; tests only).
@interface CBUtil : NSObject
+ (long long)preSSPStringToPairingCode:(NSString *)s;
@end

int main(void) {
    @autoreleasepool {
        BluetoothPINCode pin;
        BOOL ok = WiiPairMakePIN(@"AC:DE:48:00:11:22", &pin);
        uint8_t want[6] = {0x22, 0x11, 0x00, 0x48, 0xde, 0xac};
        Check(ok && memcmp(pin.data, want, 6) == 0, "PIN = address bytes reversed", @"AC:DE:48:00:11:22 -> 22 11 00 48 de ac");
        Check(WiiPairMakePIN(@"00-1f-32-12-34-56", &pin) && pin.data[0] == 0x56 && pin.data[5] == 0x00,
              "PIN accepts dash-separated, lower-case addresses", @"");
        Check(!WiiPairMakePIN(@"not an address", &pin), "PIN rejects a malformed address", @"");

        WiiPairMakePIN(@"AC:DE:48:00:11:22", &pin);
        uint64_t code = WiiPairPackPIN(&pin);
        Check(code == 0xacde48001122ULL, "packed pairing code = PIN bytes little-endian",
              [NSString stringWithFormat:@"0x%012llx", code]);

        // Cross-check the packing against Apple's own string -> pairing-code conversion.
        dlopen("/System/Library/Frameworks/CoreBluetooth.framework/CoreBluetooth", RTLD_NOW);
        Class util = NSClassFromString(@"CBUtil");
        if (util && [util respondsToSelector:@selector(preSSPStringToPairingCode:)]) {
            BluetoothPINCode ascii = {{'1', '2', '3', '4', '5', '6'}};
            long long apple = [util preSSPStringToPairingCode:@"123456"];
            Check((uint64_t)apple == WiiPairPackPIN(&ascii), "packing matches macOS's own encoding of \"123456\"",
                  [NSString stringWithFormat:@"0x%012llx", (uint64_t)apple]);
        } else {
            printf("SKIP  macOS's own encoding not available on this system\n");
        }

        Check(WiiPairNumberMethodAvailable() || ![[NSProcessInfo processInfo] isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){12, 0, 0}],
              "replyPINCodeWithNumber: exists on this macOS (12+)", NSProcessInfo.processInfo.operatingSystemVersionString);

        printf("\n%s (%d failure%s)\n", gFail ? "FAILED" : "ALL PASSED", gFail, gFail == 1 ? "" : "s");
        return gFail ? 1 : 0;
    }
}

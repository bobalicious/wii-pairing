// WiiPair – pair a Nintendo Wii Remote with a Mac, including macOS 12 (Monterey)
// and later, where System Settings can't.
//
// Self-contained: depends only on Foundation and IOBluetooth. See README.md.

#import <Foundation/Foundation.h>
#import <IOBluetooth/IOBluetooth.h>

NS_ASSUME_NONNULL_BEGIN

// Which button was used to put the Wii Remote into pairing mode. It decides the PIN.
typedef NS_ENUM(NSInteger, WiiPairButton) {
    // Red SYNC button (under the battery cover). PIN = the Mac's Bluetooth address, reversed.
    // The Wii Remote bonds with the Mac: afterwards any button press reconnects it.
    WiiPairButtonSync = 0,
    // 1 and 2 held together. PIN = the Wii Remote's own address, reversed. Not remembered by the
    // Wii Remote. Doesn't work with WiiPairPINMethodNumber (see README: "The zero-byte limit").
    WiiPairButtonOneTwo,
};

// How the PIN is handed to macOS.
typedef NS_ENUM(NSInteger, WiiPairPINMethod) {
    // Number if this macOS offers it, otherwise bytes.
    WiiPairPINMethodAuto = 0,
    // Private -[IOBluetoothDevicePair replyPINCodeWithNumber:]: the PIN bytes packed little-endian
    // into an integer. Needed on macOS 12 and later.
    WiiPairPINMethodNumber,
    // Public -[IOBluetoothDevicePair replyPINCode:PINCode:]. Works up to macOS 11; from macOS 12
    // the binary PIN is lost on the way to the Bluetooth daemon.
    WiiPairPINMethodBytes,
};

typedef void (^WiiPairLogger)(NSString *message);

// YES for a Wii Remote, judged by its Bluetooth name ("Nintendo RVL-CNT-01…") or, before the
// name is known, its class of device.
BOOL WiiPairIsWiiRemote(IOBluetoothDevice *device);

// The Mac's Bluetooth address ("AC:DE:48:00:11:22"), or nil. Tries IOBluetooth first, then
// system_profiler (IOBluetooth can report 00:00:00:00:00:00, e.g. just after Bluetooth is turned
// on). The first call can take a second or two; the result is cached.
NSString *_Nullable WiiPairHostAddress(void);

// The 6-byte Wii Remote PIN for a Bluetooth address: the address bytes in reverse order.
BOOL WiiPairMakePIN(NSString *address, BluetoothPINCode *pin);

// The PIN as macOS 12+'s 64-bit "pairing code": byte 0 in the lowest 8 bits.
uint64_t WiiPairPackPIN(const BluetoothPINCode *pin);

// Whether this macOS has -[IOBluetoothDevicePair replyPINCodeWithNumber:].
BOOL WiiPairNumberMethodAvailable(void);

// Remove a pairing from this Mac (private -[IOBluetoothDevice remove]). Returns NO if unavailable.
BOOL WiiPairRemovePairing(IOBluetoothDevice *device);

// Pairs one Wii Remote. Use on the main thread; the completion is called on the main queue.
@interface WiiPairer : NSObject

- (instancetype)initWithDevice:(IOBluetoothDevice *)device;

@property (nonatomic, readonly) IOBluetoothDevice *device;
@property (nonatomic) WiiPairButton button;                   // default: WiiPairButtonSync
@property (nonatomic) WiiPairPINMethod method;                // default: WiiPairPINMethodAuto
@property (nonatomic, copy, nullable) NSString *hostAddress;  // override the Mac's address (SYNC PIN)
@property (nonatomic) NSTimeInterval timeout;                 // whole operation; default 15 s
@property (nonatomic, copy, nullable) WiiPairLogger logger;   // progress messages; default none

// Connects to the Wii Remote if needed (it must be in pairing mode: LEDs flashing), then pairs.
// result is kIOReturnSuccess, an IOReturn / HCI error from macOS, kIOReturnTimeout, or
// kIOReturnNotAttached if the Wii Remote dropped the connection.
- (void)pairWithCompletion:(void (^)(IOReturn result))completion;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END

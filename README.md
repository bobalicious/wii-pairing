# wiipair: pair a Wii Remote with a modern Mac

Since macOS 12 (Monterey), a Mac can't pair a Nintendo Wii Remote. System Settings asks for a passcode that can't be typed, and the pairing code that older tools used no longer works. `wiipair` pairs one anyway: you press the red SYNC button and run one command.

After that, macOS treats the Wii Remote as an ordinary paired Bluetooth game controller. It reconnects whenever you press one of its buttons.

This repo contains both:
- **`wiipair`**, a small command-line tool;
- **`WiiPair.h` / `WiiPair.m`**, the pairing code, which depends only on Apple's Foundation and IOBluetooth frameworks, so you can drop it into your own app.

## Tested on

| Mac | macOS | Result |
|---|---|---|
| MacBook Pro, Intel Core i7 | 12.2.1 (Monterey) | Pairs, and reconnects on a button press |
| MacBook Air, Apple M1 | 14.4.1 (Sonoma) | Pairs, and reconnects on a button press |

The Wii Remote tested was an original `RVL-CNT-01`. Not yet tested:
- macOS 13 (Ventura) and macOS 15 or later;
- the Wii Remote Plus (`RVL-CNT-01-TR`).

## Quick start

You need Apple's free command-line developer tools (`xcode-select --install`).

```bash
./build.sh                 # builds build/wiipair
./build/wiipair            # then press the red SYNC button under the Wii Remote's battery cover
```

```
Press the red SYNC button on the Wii Remote (under the battery cover)…
Found Nintendo RVL-CNT-01 [00-1f-32-12-34-56]. Pairing…
Paired Nintendo RVL-CNT-01 [00-1f-32-12-34-56].
macOS now treats it as a game controller. It stays paired: press any button on it to reconnect (no SYNC needed).
```

The first time, macOS asks whether Terminal may use Bluetooth. Allow it. If you miss the prompt, go to *System Settings → Privacy & Security → Bluetooth*.

**Use the SYNC button, not 1+2.** The 1+2 PIN can't be sent this way; see [the zero-byte limit](#the-zero-byte-limit).

### Other commands

| Command | What it does |
|---|---|
| `wiipair --list` | List the Wii Remotes paired with this Mac |
| `wiipair --unpair ADDR` (or `all`) | Remove a pairing, e.g. one the Wii Remote has forgotten |
| `wiipair --device ADDR` | Pair only the Wii Remote with this address |
| `wiipair --verbose` | Show each step, including the PIN sent |
| `wiipair --host-address ADDR` | Give the Mac's Bluetooth address, if it can't be detected |
| `wiipair --method number\|bytes` | Force how the PIN is handed to macOS (see below) |

### After pairing

- **Reconnecting:** press any button on the Wii Remote. Its LEDs keep flashing until an app talks to it; that's normal.
- **Using it in apps:** apps that read game controllers through macOS's standard interface for them (HID) see it as a Nintendo Wii Remote, vendor ID `0x057E`, product ID `0x0306`. Whether a particular app, such as an emulator, can use a Wii Remote paired this way depends on how that app talks to it; that hasn't been tested here.
- **One machine at a time:** a Wii Remote remembers only the last machine it paired with via SYNC. Pairing it with another Mac or a Wii breaks the earlier pairing. macOS still lists the old pairing, but it no longer works. Run `wiipair --unpair ADDR`, then pair again.

## How it works

### The Wii Remote's PIN

A Wii Remote uses old-style Bluetooth PIN pairing. Its PIN is 6 raw bytes: a Bluetooth address written backwards ([WiiBrew](https://wiibrew.org/wiki/Wiimote)).

| Button pressed | PIN | Remembered? |
|---|---|---|
| Red **SYNC** | The **Mac's** address, reversed. `AC:DE:48:00:11:22` → `22 11 00 48 DE AC` | Yes. The Wii Remote reconnects to this Mac on any button press. |
| **1 + 2** | The **Wii Remote's** own address, reversed | No |

Those bytes aren't printable characters, so they can't be typed into a passcode box. That's why System Settings can't pair a Wii Remote.

### Why the old pairing code stopped working in macOS 12

Apps answer a PIN request with `-[IOBluetoothDevicePair replyPINCode:PINCode:]`, which takes the PIN as raw bytes. Tools such as WiimotePair and WiiPair did exactly that, and it worked up to macOS 11.

macOS 12 introduced a new Bluetooth service, `bluetoothd`, and apps now hand PINs to it as a single 64-bit "pairing code" number. Inside, IOBluetooth converts the PIN bytes to a text string, then the string to that number. A Wii Remote PIN contains bytes such as `0x83`, which aren't valid text, so the string comes out empty and the number is **0**. You can watch this happen in the system log (`log stream --process bluetoothd --info`):

```
handlePairingAgentRespondToPairing: Pincode (received as a number) 0 …
Enforcement complete with STATUS 705
```

The private conversion functions are in CoreBluetooth: `+[CBUtil preSSPStringToPairingCode:]` and `+[CBUtil preSSPPairingCodeToString:]`. Calling them shows the number is just the PIN's bytes packed in order, first byte lowest:

```
"1234"  ->  0x34333231
```

### The fix

`IOBluetoothDevicePair` also has an undocumented method, `-replyPINCodeWithNumber:(NSNumber *)`, that takes that number directly and skips the text step. `wiipair` packs the Wii Remote's PIN the same way and calls it:

```
PIN bytes   22 11 00 48 de ac
pairing code  0xacde48001122      (the Mac's address, read as a number)
```

The PIN then reaches the Wii Remote intact, and pairing succeeds. The test suite checks this packing against macOS's own `preSSPStringToPairingCode:`.

### The zero-byte limit

A number can't record leading zeros, so if the PIN's **last** byte is `0x00`, it's lost. The last PIN byte is the first byte of the address it comes from:
- **1+2 never works this way.** Nintendo's Wii Remote addresses all start with `00` (for example `00:1B:7A`, `00:19:1D`, `00:17:AB`).
- **SYNC fails on a Mac whose own Bluetooth address starts with `00`.** Some older Apple address ranges do. Most current Macs' addresses don't.

`wiipair` warns you when this applies.

## Other macOS pitfalls this handles

These turned up while getting it working on macOS 12 and 14, and are useful to know if you write your own Wii Remote code:
- **The waiting versions of IOBluetooth's calls can hang for 20 seconds.** On the new Bluetooth service, `-openConnection`, and the call that waits for a data channel to open, can sit for their whole 20-second timeout even when the link came up in half a second. Their "finished" signals sometimes never arrive. `WiiPairer` uses the non-waiting versions and checks `-isConnected` itself.
- **The Mac's Bluetooth address can come back as all zeros.** `IOBluetoothHostController.addressAsString` sometimes returns `00:00:00:00:00:00`, for example just after Bluetooth is switched on. `WiiPairHostAddress()` falls back to `system_profiler`.
- **Repeated failed attempts lock you out.** After several wrong PINs, pairing is refused straight away; the system log shows `BT_ERROR_PAIRING_TOO_MANY_ATTEMPTS`. Take the batteries out for a minute and switch the Mac's Bluetooth off and on. `wiipair` stops after 3 attempts to avoid triggering this.
- **macOS wants pairing before it opens the Wii Remote's data channels.** Even an app that opens them itself is blocked until the Wii Remote is paired. Pairing is required, not optional.
- **A pairing macOS still lists can be stale,** because the Wii Remote has paired elsewhere since. macOS then asks for a PIN again, and nothing answers. Remove the pairing and pair again.

## Using it in your own code

Add `WiiPair.h` and `WiiPair.m` to your project and link Foundation and IOBluetooth. Your app's `Info.plist` needs `NSBluetoothAlwaysUsageDescription`.

```objc
#import "WiiPair.h"

// `device` is an IOBluetoothDevice for a Wii Remote in pairing mode (LEDs flashing after SYNC),
// e.g. from an IOBluetoothDeviceInquiry. WiiPairIsWiiRemote(device) tells you if it is one.
WiiPairer *pairer = [[WiiPairer alloc] initWithDevice:device];
pairer.button = WiiPairButtonSync;     // the default
pairer.logger = ^(NSString *m) { NSLog(@"%@", m); };
[pairer pairWithCompletion:^(IOReturn result) {
    if (result == kIOReturnSuccess) {
        // Paired. macOS attaches it as a HID game controller.
    }
}];
```

Call it on the main thread, and keep a strong reference to the `WiiPairer` until the completion runs. Other functions:

| Function | What it does |
|---|---|
| `WiiPairHostAddress()` | The Mac's Bluetooth address |
| `WiiPairMakePIN()` | The PIN for an address |
| `WiiPairPackPIN()` | The PIN as a pairing-code number |
| `WiiPairNumberMethodAvailable()` | Whether this macOS has the undocumented method |
| `WiiPairRemovePairing()` | Remove a pairing |

`main.m` is a complete example: search, pair, list and unpair.

## Caveats

- **This relies on undocumented Apple methods:** `replyPINCodeWithNumber:`, and `-[IOBluetoothDevice remove]` for unpairing. A macOS update could change or remove either. `WiiPairPINMethodAuto` falls back to the public method when the number method is missing; that fallback only works up to macOS 11.
- **Not for the App Store.** Apps that use undocumented methods are rejected there.
- **Prebuilt copies need signing.** Building from source, as above, works without it. If you hand out a prebuilt `wiipair`, macOS shows security warnings unless it's signed with a Developer ID and notarised by Apple.

## Files

```
WiiPair.h / WiiPair.m   the pairing code (Foundation + IOBluetooth only)
main.m                  the wiipair command-line tool
Info.plist              embedded in the tool (Bluetooth permission text)
build.sh                builds build/wiipair
tests/                  PIN and packing tests (tests/run-tests.sh, no hardware needed)
LICENSE                 MIT
```

## References

- WiiBrew, [Wiimote: Bluetooth pairing](https://wiibrew.org/wiki/Wiimote): the PIN format.
- [OatmealDome/WiimotePair](https://github.com/OatmealDome/WiimotePair) and [snosrap/WiiPair](https://github.com/snosrap/WiiPair): earlier pairing tools, using the public `replyPINCode:PINCode:`.
- Dolphin emulator, [issue 12662](https://bugs.dolphin-emu.org/issues/12662): reports of Wii Remotes failing to pair on macOS 12 and later.

## Licence

MIT. See [LICENSE](LICENSE).

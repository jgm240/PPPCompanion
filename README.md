# PPPCompanion

A small Mac app for the **Xiaomi Mi Portable Photo Printer** (the 2×3″ ZINK printer, model
XMKDDYJ01HM, Mi Home id `hannto.printer.basil`). It prints photos straight from your Mac over
Bluetooth, without a phone.

- Open a photo (⌘O, drag and drop, paste, or *Open With* in Finder). HEIC, JPEG and PNG all work.
- See it on the paper: **Fill** (crop to cover) or **Whole photo** (white bands), turn it left or
  right. Wide photos stand up on their own.
- Choose 1–10 copies and **Print** (⌘P), with progress ("Sending the photo", "Warming up",
  "Printing").
- See the printer's battery, what it is doing and its firmware version.
- **Connect** pairs the printer with your Mac if needed, opens its serial port and holds it open,
  reconnecting by itself if the printer drops it, until you press Disconnect. It works with just
  the printer chosen, before you have its token. With the token, PPPCompanion also checks the status
  every few seconds and keeps the printer from switching itself off. Without Connect, PPPCompanion
  connects just for each check or print.

## Make

Pick what to print with the **Make** selector:

- **Photo** — open, drag-and-drop, paste, or *Screenshot…* (native region capture). Fill or fit, turn, copies.
- **Frame** — wrap a photo in an **Instant Film** border (with a handwritten caption) or a **Film strip** look (sprocket holes, frame number).
- **Label** — type text for an adhesive label, optionally boxed.
- **QR** — turn a link or text into a QR sticker with an optional caption.
- **Business card** — type a **GitHub username** and PPPCompanion builds a card from the public profile: name, bio, location, avatar, a QR to the profile, and a **Programmer of** list of top repos. Light or dark.
- **Custom trading card** — design an original monster card: name, max **HP**, element, a colour and a background **pattern** (solid, gradient, dots, stripes, or **holo**), your own **art**, and up to three **abilities** with damage values, plus flavour text and a rarity. Not based on any existing game.

A **menu-bar widget** shows the printer's battery/state and offers **Screenshot → Print** and **Check Printer** without opening the window.

## Setting up

1. Switch the printer on. Open **PPPCompanion ▸ Settings…** (⌘,).
2. Pick the printer from the list (press **Search Nearby** if it is not there), or type its
   Bluetooth address.
3. Press **Get from Xiaomi Account…** and sign in on Xiaomi's own login page, which opens inside
   the app (email, phone number or Xiaomi ID and password; Xiaomi asks for any verification code
   itself). Use the account you set the printer up with in Mi Home. PPPCompanion then looks through
   your devices in every Xiaomi region, finds the printer and fills in its token and address.
   With a phone you can scan a QR code with Mi Home instead. The login page runs in a private
   browser that keeps nothing, and PPPCompanion keeps nothing from the sign-in except the token.
   (You can also paste the token yourself: 24 hex characters, the printer's own key from Mi Home.)
4. **Save**. The token goes into your login keychain; the address into the app's preferences.

The first connection asks for Bluetooth permission. If macOS asks to pair, accept.

## Building

Needs macOS 14 or later and Xcode (or its command-line tools).

```bash
./build.sh            # builds build/PPPCompanion.app
```

```bash
./build.sh install    # also copies it to /Applications
```

```bash
swift test            # protocol and layout tests, against a pretend printer
```

## How it works

The printer speaks Bluetooth Classic (RFCOMM channel 1, not BLE). Each frame carries an
RC4-encrypted JSON-RPC message (status, battery, the print job) or a 924-byte piece of the photo
as a 1040 × 1560 baseline JPEG; the RC4 key is the token. `Sources/PPPCompanionCore` has the
protocol, `Sources/PPPCompanion` the app and the IOBluetooth link.

The protocol follows the notes in the MIT-licensed
[mi-portable-photo-printer](https://github.com/fliptheweb/mi-portable-photo-printer) project, and
the token lookup follows the MIT-licensed
[Xiaomi-cloud-tokens-extractor](https://github.com/PiotrMachowski/Xiaomi-cloud-tokens-extractor)
(sign-in, then the signed and RC4-encrypted device-list calls). Both are fresh Swift
implementations. Xiaomi's cloud endpoints are unofficial and may change.

## Not affiliated

Xiaomi and Hannto are trademarks of their owners. PPPCompanion is an unofficial app, not made,
endorsed or supported by Xiaomi or Hannto. It does not work with other models, such as the
Portable Photo Printer Pro or the Instant Photo Printer 1S, which use different protocols.

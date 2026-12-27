<div align="center">

<img src="docs/images/icon.png" alt="Glisse app icon: a cursor sliding into an iPhone" width="128">

# Glisse

**Your Mac's mouse and keyboard, on your iPhone.**
Push the cursor past the edge of the screen: it keeps going on the iPhone next to it. Push it back, and it's home.

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)
![Swift 5.10](https://img.shields.io/badge/Swift-5.10-F05138?logo=swift&logoColor=white)
![ESP32](https://img.shields.io/badge/dongle-ESP32-E7352C?logo=espressif&logoColor=white)
![License: MIT](https://img.shields.io/badge/license-MIT-blue)

<img src="docs/images/hero.png" alt="A Mac display and an iPhone side by side: the cursor crosses the lit right edge of the Mac and lands on the iPhone as an AssistiveTouch pointer, an ESP32 dongle plugged into the Mac" width="860">

https://github.com/user-attachments/assets/2d3c361e-b732-4452-a744-62e2ec992f78

<sub><b>Past the Edge</b>: the 20-second film. A cursor, a very small dongle and a bad idea. Sound on.</sub>

</div>

Glisse is a free, open-source take on **Universal Control for the iPhone**. Apple only does it with an iPad, and
an iOS app can't drive the rest of the phone, so Glisse goes through hardware: a **$5 ESP32 board** plugged into
the Mac's USB port pretends to be a **Bluetooth mouse and keyboard** for the iPhone, and a small **menu bar app**
feeds it your real mouse and keyboard whenever the cursor is "on the iPhone". No app to install on the phone,
nothing on the network: the iPhone just thinks it has a mouse.

- **Mouse**: move, left, right, middle, back and forward buttons, vertical and horizontal scroll.
- **Keyboard**: type on the iPhone while the cursor is there (letters, digits, punctuation, arrows, ⌘ ⌥ ⌃ ⇧,
  function keys); keys go back to the Mac the moment the cursor does.
- **Smooth**: the dongle sends one HID report per Bluetooth connection interval (11–15 ms on iOS), with a
  response curve that evens out the double acceleration (macOS, then iOS).
- **Safe**: while the mouse is on the iPhone the Mac's cursor is frozen and hidden, and nothing leaks to the Mac.
- **Hands off**: unplug the dongle or walk away with the phone, the Mac takes the mouse back by itself.

<p align="center">
  <img src="docs/images/how-it-works.png" alt="How Glisse works: the Mac menu bar app captures mouse and keyboard with a CGEventTap and sends them over USB serial to an ESP32 dongle, which is a Bluetooth HID mouse and keyboard for the iPhone's AssistiveTouch" width="860">
</p>

## What you need

| | |
| --- | --- |
| **A Mac** | macOS 14 or later, Xcode 16 or the Command Line Tools (Swift 5.10). |
| **An ESP32 board** | Any ESP32 with Bluetooth: a classic ESP32 dev kit (WROOM), an ESP32-S3 or an ESP32-C3. Not the S2 (no Bluetooth). Around $5. One dongle per device; two dongles, one on each screen edge, drive an iPhone and an iPad at once. |
| **An iPhone or an iPad** | iOS/iPadOS 13 or later: Glisse uses the system's AssistiveTouch mouse support, nothing else. The iPad works the same way; pick **iPad** for that side in the settings so the pointer starts on the right screen size. |
| **A cable** | Each board stays plugged into the Mac. |

## Install

### 1. Flash the dongle

```sh
brew install arduino-cli
arduino-cli config add board_manager.additional_urls https://espressif.github.io/arduino-esp32/package_esp32_index.json
arduino-cli core update-index && arduino-cli core install esp32:esp32
arduino-cli lib install NimBLE-Arduino

git clone https://github.com/Snouzy/glisse.git
cd glisse/firmware
make upload                 # BOARD=classic by default; BOARD=s3 or BOARD=c3 for those chips
```

The port is detected (`/dev/cu.usbserial*`, `usbmodem*`…); pass `PORT=/dev/cu.xxx` if you have several.
With two dongles, give each its own Bluetooth name so you can tell them apart when pairing:
`make upload NAME="Glisse iPad"` (the default is `Glisse`).
`make monitor` opens the serial monitor: type `?` to get `glisse 0.6.1 paired 0 connected 0 interval 15 bonds 0 addr aa:bb:cc:dd:ee:ff adv 1 reason 0 restarts 0 up 0 reset poweron drops 0 dropup 0 advfail 0`.

> On an Apple Silicon Mac without Rosetta, the `ctags` tool Arduino ships is x86-only. `brew install ctags`, then
> replace `~/Library/Arduino15/packages/builtin/tools/ctags/5.8-arduino11/ctags` with a symlink to
> `/opt/homebrew/bin/ctags`.

### 2. Pair the iPhone or iPad

Settings › Accessibility › Touch › **AssistiveTouch**: turn it on, then **Devices › Bluetooth Devices ›** the dongle's name (**Glisse**, or the `NAME` you flashed, such as **Glisse iPad**).
No code to type. In the same screen, set the **pointer speed to the minimum**: the Mac estimates where the iOS
pointer is, and iOS's own acceleration makes the estimate drift. For a pointer you can actually see, go to
Accessibility › **Pointer Control**: increase contrast, pick a color, make it bigger, and turn off auto-hide.

The dongle holds one device at a time, even though it can remember several. To pair an iPad while an iPhone is
already paired, turn the iPhone's Bluetooth off (or take it out of range) until the iPad is connected, otherwise
the iPhone grabs the dongle and the iPad never sees it. iPadOS 13.4 or later is required for a Bluetooth pointer.
To move the dongle to another device deliberately, use **Forget the pairing** in Settings: it clears the bonds
and drops the current link, so the other device can pair. With a second dongle, give it another name and pair it
with the other device: each edge of the Mac can drive its own iPhone or iPad.

### 3. Install the Mac app

```sh
cd ../mac
./scripts/install.sh        # builds Glisse.app, copies it to ~/Applications and launches it
```

macOS asks for the **Accessibility** permission: a small panel shows Glisse's icon — drag it onto the Accessibility
list in System Settings, then switch Glisse on. Glisse needs it to read the mouse and keyboard and to hold them
back while they are on the iPhone. A device icon appears in the menu bar, following the side where the mouse is
(or the last side used): crossed out without a dongle, with an exclamation mark until the device is connected,
plain when ready.

`scripts/build-app.sh` signs with your *Developer ID Application* certificate when one is in the keychain, and ad
hoc otherwise (macOS then forgets the permission after each rebuild).

## Use it

- **Go**: push the cursor against the middle third of the screen's edge, right or left, where a dongle's device
  sits (see Settings). After a short resistance it is on that edge's device; the Mac's cursor stays parked and
  hidden at the edge. The top and bottom thirds of the edge never cross, so swinging the mouse to a corner
  button can't drop you on the phone by accident; the shortcut above still goes over from anywhere.
- **Click, scroll, type**: everything goes to that side's device. A right click opens the AssistiveTouch menu.
- **Come back**: push the pointer against the Mac side of the device, or press the shortcut (**⌃⌥⌘P** by default)
  from anywhere. The shortcut also sends the cursor over from wherever it is, and brings it back to the same spot.
- **Lose the dongle or the phone**: the Mac takes the mouse back on its own.
- **The dongle goes quiet** (Mac slept, USB wedged, board stuck): Glisse notices the silence within seconds, reopens the serial port and, if that is not enough, restarts the board itself. No unplugging. A dongle that stops being seen by the phone keeps advertising at 20–30 ms until it is back, and the Settings status line shows why the last link dropped and whether the board restarted on its own (watchdog, crash, brownout). If the phone itself stopped reconnecting (iOS blacklists a device after a Bluetooth disconnect), set a **Reconnect command** for that side and use **Reconnect the device**.

If another Mac or an iPad is linked with Universal Control, it claims a screen edge too, and wins: macOS handles
it before Glisse sees anything. In System Settings › Displays, put that device on the side opposite the dongle,
and under Advanced… turn off *Automatically reconnect to any nearby Mac or iPad*.

## Settings

Menu › **Settings…** (⌘,). Every change applies immediately.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.png">
    <img src="docs/images/settings-light.png" alt="The Glisse settings window: left and right device sections with dongle status, serial port, device and screen size; shortcut recorder, edge resistance, blocked apps, pointer speed and linearity, scroll direction, return resistance and language" width="520">
  </picture>
</p>

| Setting | What it does |
| --- | --- |
| **Shortcut** | Click the button, press the combination you want. It needs ⌃, ⌥ or ⌘ (or a function key); Esc cancels. |
| **Left / Right device** | One section per screen edge: the dongle's status (with the last drop's Bluetooth reason and the board's restart cause when it is not connected), its **Serial port**, **Device** (iPhone or iPad), and the pointer's **Screen width** and **Screen height** in mouse units. Leave the serial port empty to pick a free USB serial port; each dongle is remembered by its USB serial number, so it is found again if macOS renames the device. Changing the device sets the starting screen size. |
| **Edge resistance** | How hard to push against the edge before crossing, so you don't fall onto the iPhone by accident. Crossing only counts in the middle third of the left/right edge; the shortcut still switches from anywhere. |
| **Blocked apps** | Apps the cursor never leaves from, so a game can't drop you on the iPhone with a big mouse swing: **Add an app…**, pick it, remove it with the trash button. The shortcut still switches by hand. |
| **Speed** | Mouse units sent to the device per point moved on the Mac. |
| **Linearity** | At 1 the motion is proportional. Below, small moves are amplified and big ones held back, to compensate for the acceleration iOS adds on top of macOS's. 0.75 by default. |
| **Invert scroll** | For the wheel direction you expect on the phone. |
| **Return resistance** | How far to push against the Mac side of the device before coming back. Absorbs the gap between the estimated pointer and the real one. |
| **Language** | Follows the Mac by default; French and English can be forced here. Relaunch to apply. |
| **Reconnect command** | In each device section: an optional shell command run while that side stays disconnected (with its own backoff), for example to ask the phone to reconnect over Bluetooth. |
| **Reconnect** | In each device section, and in the menu's dongle submenu: restarts the dongle's advertising and runs that side's reconnect command right away, without restarting the board. |
| **Restart the dongle** | In each device section: pulses that board's reset line through its serial port. Handy when the device forgot Glisse and the dongle still thinks it is connected. Pairing is kept. |
| **Forget the pairing** | In each device section: clears that dongle's Bluetooth bonds, after a confirmation. Then forget Glisse on the device and pair again. |

The interface follows the Mac's language: French or English. Force one in Settings › Language.

## How it holds together

- iOS never reports where its pointer is. Glisse integrates the deltas on a virtual rectangle the size of the
  iPhone and **pins the real pointer to the edge** when you enter and when you push against the Mac side, so the two
  resync at every crossing. The shortcut is the fallback that never misses.
- macOS's mouse/cursor dissociation (`CGAssociateMouseAndMouseCursorPosition`) does not hold for a background app, so
  while the mouse is on the iPhone Glisse **re-parks the cursor on every event**, like Synergy does, and reads the
  event's deltas instead of its position.
- The cursor is hidden with SkyLight's private `SetsCursorInBackground` property (the one Synergy and Barrier
  use), and an invisible panel sits under the parked cursor as a last net for stray clicks.
- The firmware is written straight on **NimBLE**: a composite HID report map (report 1 mouse with five buttons,
  X/Y, wheel and AC pan; report 2 a standard six-key keyboard), Just Works bonding, and **one mouse report per
  negotiated interval**, with deltas accumulated and the remainder carried over, instead of one notification per
  event. It asks iOS for 15–30 ms connection parameters, inside Apple's Accessory Design Guidelines (interval
  min ≥ 15 ms, min + 15 ms ≤ max, max × (latency + 1) ≤ 2 s, supervision timeout ≥ 2 s) — the firmware asserts
  them at compile time, because a value outside those bounds makes iOS drop the link right after encryption
  (reason 531).
- The Mac talks to the dongle over USB serial at 115200 with a text protocol you can type in a serial monitor:
  `M dx dy` move, `S dz dh` scroll, `B mask` buttons, `K mods k1…k6` keyboard, `R` release all, `?` status, `!` forget
  bonds.

## Development

```sh
cd mac
swift test                  # GlisseCore: wire protocol, edge guard, virtual cursor, response curve, key map, hotkey
./scripts/install.sh        # rebuild and relaunch the app
./scripts/screenshots.sh    # re-render the README images off screen (settings from the real SwiftUI view, SVG illustrations)
swift scripts/make-icon.swift   # redraw the app icon

cd ../firmware
make compile && make upload # BOARD=classic|s3|c3; NAME="Glisse iPad" for a second dongle
python3 ../mac/scripts/reset-dongle.py   # USB-reset every plugged-in Glisse dongle
```

- `mac/Sources/GlisseCore`: everything testable without a screen (serial protocol, edge crossing, the virtual
  pointer on the iPhone, response curve, macOS key code → HID usage map, hotkey matching).
- `mac/Sources/GlisseApp`: the menu bar app (CGEventTap, serial port, controller state machine, cursor hiding,
  settings window).
- `firmware/glisse/dongle.cpp`: the dongle. The `.ino` is a stub because Arduino's prototype generator mangles
  static functions.

## FAQ

**Can I use my Mac's mouse and keyboard on my iPhone, like Universal Control?**
Yes, that is what Glisse does. Apple's Universal Control only pairs a Mac with an iPad or another Mac; Glisse adds
the iPhone by making a tiny ESP32 board behave as a Bluetooth mouse and keyboard the phone already knows how to use.

**Do I need to jailbreak or install anything on the iPhone?**
No. iOS has supported Bluetooth mice since iOS 13 through AssistiveTouch. Glisse only uses that.

**Why a dongle? Can't the Mac be the Bluetooth mouse itself?**
macOS cannot act as a Bluetooth HID peripheral; it is always the host. A $5 board can.

**Does it work with an iPad?**
Yes, the same way, and with a second dongle it can work next to an iPhone: each separate dongle should have its
own Bluetooth name (`NAME="Glisse iPad"` when flashing), and each edge its own device. Choose **iPad** for that
side in the settings first: the pointer then starts from the iPad's 4:3 screen instead of the phone's tall one,
and you can fine-tune the width and height sliders. If the iPad is also linked with Universal Control, give each
device a different edge.

**Is the pointer position exact?**
No: iOS never tells where its pointer is. The Mac estimates it, pins it to the edge at each crossing and keeps a
return resistance so the mouse doesn't come back by surprise. The shortcut always brings it back.

**Does anything leave my computer?**
No. Nothing goes on the network. The Mac talks to the dongle over a USB cable, the dongle talks to the iPhone
over Bluetooth.

## License

[MIT](LICENSE)

---

<details>
<summary><strong>En français</strong></summary>

Glisse fait passer la souris et le clavier du Mac sur l'iPhone (ou l'iPad) posé à côté, comme Universal Control le
fait avec un iPad. Pousse le curseur contre le tiers central du bord de l'écran, à droite ou à gauche : il continue sur l'appareil,
avec les clics, la molette, les boutons latéraux et le clavier. Ramène-le par le même bord, ou avec le raccourci
(⌃⌥⌘P par défaut). Depuis une app bloquée dans les Réglages (un jeu, par exemple), le bord ne mène nulle part ; le raccourci passe quand même.

Rien à installer sur l'iPhone : une carte ESP32 à 5 € branchée en USB au Mac se fait passer pour une souris et un
clavier Bluetooth (AssistiveTouch), et une app dans la barre des menus lui envoie la vraie souris quand le curseur
est « sur l'iPhone ». Un dongle par bord : avec deux cartes, l'iPhone reste d'un côté et l'iPad de l'autre. Rien
ne passe par le réseau.

- **Montage** : flasher la carte (`cd firmware && make upload`, `NAME="Glisse iPad"` pour donner son propre nom
  Bluetooth à un second dongle), appairer l'appareil dans Réglages › Accessibilité › Toucher › AssistiveTouch ›
  Appareils › Appareils Bluetooth, mettre la vitesse du pointeur au minimum, puis `cd mac && ./scripts/install.sh`.
  macOS demande l'accès Accessibilité.
- **Réglages** (⌘,) : une section par bord (gauche et droite), chacune avec l'état de son dongle (et, s'il n'est pas
  relié, la raison de la dernière coupure et la cause du redémarrage de la carte), son port série, l'appareil posé de
  ce côté (iPhone ou iPad) et la taille de son écran, une commande de reconnexion facultative ; puis raccourci (clique,
  appuie la combinaison), résistance au bord (dans le tiers central seulement), apps bloquées (le bord n'y mène nulle
  part), vitesse, linéarité (compense l'accélération d'iOS), molette inversée, bouton arrière, résistance au retour,
  langue (français ou anglais), reconnecter l'appareil, redémarrer le dongle et oublier l'appairage (avec
  confirmation), pour chaque côté.
- **Universal Control** : si un autre Mac ou un iPad prend un bord, range-le du côté opposé dans Réglages Système
  › Écrans, et décoche la reconnexion automatique.
- **Limite** : iOS ne dit pas où est son curseur ; le retour par le bord est une estimation recalée à chaque
  passage. Le raccourci ramène toujours la souris.

Tests : `swift test` dans `mac/`. Licence MIT.

</details>

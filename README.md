# X16/65: the Commander X16 on the MEGA65

X16/65 turns a [MEGA65](https://mega65.org) into a [Commander X16](https://www.commanderx16.com), the 8-bit computer started by David Murray, The 8-Bit Guy.
X16/65 is an unofficial port of Jean-Yves Vinet's [X16 core for MiSTer](https://github.com/vinej/x16_mister), made with the
[MiSTer2MEGA65](https://github.com/sy2002/MiSTer2MEGA65) framework. Neither the X16's makers nor the MEGA65 team are involved.

## Features

The X16:

- 65C816 or 65C02 processor at 8 MHz, 512 KB or 2 MB of banked RAM, both chosen in the menu
- VERA with its FX functions, PSG and PCM sound, YM2151
- X16 cartridge files, two joysticks as gamepads, mouse

Made for the MEGA65:

- Keyboard: the keys type what is printed on them, every character of the X16 can be typed, and RUN/STOP + RESTORE works as on a C64
- The X16's disk is a real SD card in the rear microSD slot, read and written directly, not an image file
- Picture on VGA and HDMI at the same time, with seven HDMI modes
- Sound on HDMI and the headphone jack, which has its own volume
- All twelve gamepad buttons can be played with a one-button joystick and the keyboard
- Date and time from the MEGA65's clock; the settings of the menu and of the X16 are kept after power-off

## Getting started

The download is a ZIP file on the [releases page](https://github.com/ddhz/X16on65/releases): `x16-65-<version>-r6.zip` holds the core (`.cor`), the folder `X16` for the SD card and the documents.

X16/65 runs on a MEGA65 with board R6 or R6A. There is a separate, untested download for board R5; for any other board than R6 and R6A, read [Boards](#boards) first.

### The folder `X16` at the top level of the tray card

The tray card needs the folder `X16` from the download at its top level, as the core looks for the ROM and its settings only there:

| File | Content |
|---|---|
| `rom.bin` | the X16's ROM, which you add yourself |
| `x16cfg11` | settings of the core's menu |
| `x16nvram` | the X16's own settings (its command `MENU`) |

Without `rom.bin` the X16 cannot start. The core cannot create the two settings files: if one is missing, it says so at the start, and those settings are not saved.
Your normal MEGA65 card will do, or any FAT32 card up to 32 GB.

`rom.bin` is not in the download, because its KERNAL and BASIC are commercial code which the X16 project may use for the X16, and we have no licence to pass it on. The X16 project publishes it in
`Release.R49.ROM.Image.zip` of [release r49](https://github.com/X16Community/x16-rom/releases/tag/r49). Other releases have not been tested, and the core does not check the file. The right one is:

```text
Size      262144 bytes
SHA-256   b81654cc8c87ed96e3ffc7c8e7c312c9f3b7b870c7bb34de61e61eac931b819a
```

### The rear slot for the X16's disk

The rear slot's microSD card is the X16's disk, with programs as plain files and folders. It must be an SDHC or SDXC card (4 GB or more) with a classic partition table (MBR, not GPT) and one FAT32 partition.
Without this card the X16 starts all the same, but cannot load or save anything.

### Update

The name of the menu's settings file, now `x16cfg11`, changes whenever the menu changes. If a new version brings a file `x16cfg...` with a name that is not on your tray card yet, add that file alone to the folder `X16`:
copying the whole folder would also replace `x16nvram`, and with it the X16's own settings. The new menu starts with its defaults. Older `x16cfg...` files are no longer used and can be deleted.

### Menu

HELP opens and closes the core's menu. Its line "Help" has four pages with the most important facts of this text.

| Line | Meaning | Default |
|---|---|---|
| HDMI | Seven picture modes. VGA is always on and does not depend on it | 720p 60 Hz |
| HDMI: CRT emulation | Makes the HDMI picture look like a tube screen | off |
| Sound filter | Removes false high tones | on |
| Headphones | Volume of the 3.5 mm jack: 0, -10, -20 or -30 dB. HDMI keeps its level | -30 dB, the quietest |
| ALT: extra X16 keys | ALT with another key gives the keys the MEGA65 does not have, see [`KEYBOARD.md`](KEYBOARD.md) | off |
| Pad buttons on keys | Keys press the buttons of joystick 1, see below | off |
| Swap joystick ports | Exchanges the two ports | off |
| 2 MB RAM | Off: 512 KB, as an X16 without extra RAM. Counts from the next X16 reset | on |
| CPU | 65C816 or 65C02. Counts from the next X16 reset | 65C816 |
| Cartridge | Loads a cartridge file, see below | `<None>` |

A few programs need the 65C02: MEGAMAN, DREAMTRK and GAME-OF-LIFE are known. If a program stops in the monitor or shows nothing, try it with the other CPU.

The headphone jack is at its quietest by default, so little or no sound there is normal. Turn it up step by step, without the headphones on your head.

### Resets

| | Effect |
|---|---|
| Reset button, tapped; or CTRL + MEGA + INST/DEL | The X16 starts again. A cartridge stays in |
| Reset button, held for 2 seconds | Everything starts again as after power-on: the ROM is loaded again, a cartridge is taken out, the clock is set again |
| RUN/STOP + RESTORE | Back to BASIC, the program is kept. The X16's CTRL + MEGA + RESTORE does the same |

### Keyboard

The keys type what is printed on them. MEGA is the X16's Commodore key, ALT its right Alt and NO SCROLL its 40/80 DISPLAY key. SHIFT LOCK is a held Shift key, so digits give symbols; for capital letters use CAPS LOCK.
F13 moves the cursor to the end of the line, MEGA + cursor up and down are Page Up and Page Down, and MEGA + INST/DEL is Delete.

The symbols `\ { } | ~ _` and the accents exist only in the X16's ISO mode, which CTRL + O switches on. Accents are typed with MEGA and a dead key, for example MEGA + E and then `e` for `é`.

[`KEYBOARD.md`](KEYBOARD.md) has the full details: every key and character, the menu line "ALT: extra X16 keys", and the reasons for these choices.

### Joysticks and mouse

Port 1 is `JOY(1)`, port 2 is `JOY(2)`. The X16 has gamepads with twelve buttons, so:

| X16 gamepad | Joystick, both ports | With "Pad buttons on keys", `JOY(1)` only |
|---|---|---|
| B | fire | Z or MEGA |
| A | second button | X or CTRL |
| X | third button | S |
| Y | | A |
| L, R | | D, C |
| Select | | left Shift |
| Start | ALT + RESTORE, `JOY(1)` only | RETURN |

Some games take the joystick only if you start them with Start: press ALT + RESTORE. This works for `JOY(1)` only; if your joystick is in port 2, use "Swap joystick ports".
With "Pad buttons on keys" the X16 still gets these keys as keys as well.

A Commodore 1351 mouse, in either port, should be recognised by itself. An Amiga mouse does not work.

### Cartridges

The menu line "Cartridge" loads X16 cartridge files from the tray card; the MEGA65's own cartridge slot is not used. It accepts `.crt` files as made for the X16 emulator and plain images
(`.bin`, `.rom`) of up to 3.5 MB. C64 cartridges are also called `.crt`, but do not work and are refused.

The X16 starts again with the cartridge. To skip it once, tap the reset button and hold Shift until `READY.` The entry `<None>` takes it out.
After power-off the slot is empty, and what a cartridge saves in its own memory (NVRAM) is lost.

### Settings and clock

The menu's settings are saved when you close the menu, the X16's own (`MENU`, then `SAVE SETTINGS`) about two seconds after a change. The drive light does not show it, so wait 5 seconds before you switch off.

`SAVE SETTINGS` offers two places, `NVRAM - 0` and `NVRAM - 1`. They are two profiles of the X16, each with its own screen mode, colours and keyboard layout, and both are in the file `x16nvram`.
The X16 starts with the one used last, at first 0. Saving to the other one does not select it: NO SCROLL switches between the two in BASIC.

Leave the tray card in: after a card change nothing is saved until the next start with your own card (power-on, or reset button held for 2 seconds).
The empty `x16cfg11` and `x16nvram` from the download bring back the defaults of the menu and of the X16.

Date and time come from the MEGA65's clock at power-on. A date set on the X16 lasts until power-off or a long reset; the MEGA65's clock is not changed.

## Known limits

Games that need many buttons cannot be played well with a one-button joystick; INVADERZ and ROBOTS are examples. SNES gamepads do not fit the MEGA65's ports, and gamepads 3 and 4 do not exist.

Some VERA FX demos show one garbled character in VERA's version number. This is a fault of the demos, not of the core: they can only draw version numbers up to 9, and the core reports 47.0.2.

In the X16's `MENU`, leave the video output on VGA: NTSC and RGB are of no use here. The MEGA65's floppy drive, IEC port and cartridge slot are not used.

### Not tested yet

The core has been tested on one MEGA65 R6A. Nobody has tried these yet; reports are welcome:

- a board R6 (without the A)
- a board R5: its core is a file of its own, and nothing in this text has been tried with it
- a real mouse
- a joystick with a second or third button
- real X16 cartridge files: only our own test cartridge has been tried

Please report faults as an [issue on GitHub](https://github.com/ddhz/X16on65/issues), with the version, the CPU setting and the program.

## Boards

| Board | |
|---|---|
| R6A | supported, tested |
| R6 | should work with the same file, not tested yet |
| R5 | **untested**: a separate file that nobody has run yet, see below |
| Other | not supported |

The R5 download, `x16-65-<version>-r5-UNTESTED.zip`, is made from the same source as the one for the R6. Only for board R5, and at your own risk.
Its page `docs/testing-r5.md` says what to try, what to report and how to go back. Please report good results too: the mark "untested" goes once the core has proved itself on an R5.

## How this was made

AI-assisted development is part of my daily work as a professional software engineer, and I built this port the same way: Claude Code (Claude Opus 5.5/5.6) wrote the code, and I led the engineering.

I defined the goals and requirements, made the main design decisions, planned the work, tested on a real MEGA65, and decided what is ready for release.

The X16 core and the framework underneath are the work of the people named below.

## Credits and licence

X16/65 is an unofficial port by David Hernandez (DavidH). It stands on the work of others:

- Jean-Yves Vinet: Commander X16 core for MiSTer
- sy2002 and MJoergen: MiSTer2MEGA65; MJoergen also the 65C02
- Sergiy Dvodnenko (srg320): 65C816
- Frank van den Hoef: VERA; JeffreyH: VERA FX
- Sehyeon Kim: YM2151
- the MiSTer community: video and sound parts

X16/65 is free software under the GNU General Public License, version 3 (`LICENSE`), without any warranty. Some parts have other licences:
`AUTHORS` has the complete list, `docs/third-party-licences.md` the texts. The X16's ROM is not part of this project.

The complete source code, with everything needed to build the core, is public: `SOURCE.txt` in the download says where, and from which commit it was built.
`VERSIONS.md` lists the versions of all components and tools.

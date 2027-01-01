# X16/65 on board R5: for testers

**Nobody has run this core on a MEGA65 with board R5 yet.** You may be the first. It is made from the same source as the core for the R6A, which is tested,
and the two boards connect the FPGA in the same way, according to the files of the MiSTer2MEGA65 framework. That is all we know: use it at your own risk.

- Install it **only on a board R5**. To see which one you have: in the MEGA65's own core, hold RESTORE for one second, release it, press HELP, and
  read "MEGA65 Model". If the core selection menu says that the file is not intended for your hardware, stop.
- Install it in a slot from 2 to 7 that you do not need, for example slot 5. **Leave slots 0 and 1 as they are**: they are your way back.
- `README.md` explains the SD cards and the use, the MEGA65's manual the installation. Where it says that something is tested, it means the R6A.

## What to try

In this order, as far as you like. Every single line helps, also the ones that work.

If you smell or hear something unusual, or something gets hot, switch off at once and report it.

1. **Start**: the X16's start screen with `2048K HIGH RAM` and `READY.` The menu (HELP) says `X16/65 ... R5 UNTESTED` in its first line.
2. **Picture**: VGA; HDMI. Both at the same time, if you can. Another HDMI mode in the menu.
3. **Keyboard**: type a line with letters, digits and symbols, delete some of it, cursor keys, RETURN.
4. **Tray slot**: change something in the menu, for example "Sound filter", close the menu, wait 5 seconds, switch off and on. Is it still changed?
5. **Rear slot**: `DOS"$"` lists the X16's card. `SAVE"TEST.PRG"` a small BASIC program, `NEW`, then `LOAD"TEST.PRG"` and `LIST`.
6. **Memory**: copy `RAMTEST.PRG` from the folder `x16-disk` of this download to the X16's card. `LOAD"RAMTEST.PRG"`, `RUN`, and let it run for 10 minutes or
   more. It must say `BANKS 1 TO 255` and `WRONG BYTES: 0`. Any key stops it. If it counts wrong bytes, please report everything it shows, then try again
   with "2 MB RAM" switched off in the menu and the reset button tapped.
7. **Sound**: volume low, headphones not on your head. `FMINST 0,16`, then `FMNOTE 0,$4A` plays a tone, `FMNOTE 0,0` ends it. On HDMI and on the headphone jack; "Headphones" in the
   menu changes the jack's volume.
8. **Joysticks**: a game, or `10 PRINT JOY(1),JOY(2):GOTO 10`, with a joystick in port 1, then in port 2. All directions and fire. RUN/STOP ends it.
9. **Reset button**: tapped, the X16 starts again. Held for 2 seconds, everything starts again as after power-on.
10. **Clock**: `?DA$,TI$` shows the MEGA65's date and time.
11. **Anything else**: programs, a cartridge file, the 65C02, a mouse.

## What to report

Please open an issue on the project's GitHub page: its address is in `SOURCE.txt`. **Good news is as useful as bad news**: without it the core stays marked as untested.

- the board, as "MEGA65 Model" shows it, and the version in the menu's first line
- for each line above: good, bad or not tried
- for each fault: what you did, what you saw, and whether it happens every time. A photo of the screen helps
- your monitor (VGA or HDMI, its model) and your SD cards (maker and size), if the fault has to do with them

## How to go back

- Switch off and on: the MEGA65 starts its own core as before. X16/65 only starts if you hold NO SCROLL at power-on and choose its slot, unless you have made it the default core.
- If you have made it the default core: hold NO SCROLL at power-on, and choose the MEGA65's own core in the core selection menu.
- To remove it, install any other core in the same slot. Slots 0 and 1 are not touched by an installation in another slot.
- Your SD cards: delete the folder `X16` from the tray card.

# X16/65: the keyboard

How the MEGA65's keys become the X16's, and why. The short version is in `README.md`.

## Principle

**The keys type what is printed on them.** The X16 was designed for a PC keyboard: it receives keys, not characters, and its ROM turns them into characters with a layout table.
The core therefore sends, for every MEGA65 key, the key of a US keyboard that gives the printed symbol, and adds or hides Shift where the two keyboards differ.

This mapping is only correct with the X16's default layout, `ABC/X16`. There is no reason to change the layout on a MEGA65: after `KEYMAP`, some keys would type the wrong symbols.

The X16 has two character sets, and the core cannot know which one is in use. It starts in PETSCII, as the C64 does; CTRL + O switches to ISO, which has the accents and the
characters `\ { } | ~ _`. `PRINT CHR$(143)` switches back to PETSCII. Both clear the screen.
In ISO, BASIC keywords can be typed in lower or upper case, but variable names must be in upper case, that is with Shift or CAPS LOCK.

Where this page gives two results, the first is PETSCII and the second ISO.

## Modifiers and special keys

| MEGA65 | X16 |
|---|---|
| left Shift, right Shift, CTRL | the same |
| SHIFT LOCK | a held left Shift |
| CAPS LOCK | Caps Lock |
| MEGA | left Alt, which is the X16's Commodore key |
| ALT | right Alt (AltGr) |
| NO SCROLL | Scroll Lock, the X16's 40/80 DISPLAY key: in the BASIC editor, switches to the other saved profile (screen mode, colours and keyboard layout); with Shift: next video output mode (VGA, composite, RGB). Only VGA gives a normal picture on the MEGA65; RUN/STOP + RESTORE brings it back |
| RETURN, ESC, TAB, Space, cursor keys | the same |
| RUN/STOP | STOP; with Shift: RUN |
| CLR/HOME | Home: cursor to the top left; with Shift: clears the screen too |
| INST/DEL | Backspace; with Shift: INST, makes room for a character |
| F1, F3 ... F11 | the same; with Shift: F2, F4 ... F12 |
| F13 | End: cursor to the end of the line |
| Shift + F13 | Shift + End: cursor to the bottom of the screen |
| MEGA + CLR/HOME | End |
| MEGA + cursor up, cursor down | Page Up, Page Down |
| MEGA + INST/DEL | Delete: the character under the cursor |
| MEGA + F13 | Menu key |
| HELP | opens the core's menu; the X16 never sees it |
| RESTORE | nothing alone, see [Requests](#requests-break-reset-start) |

**SHIFT LOCK and CAPS LOCK** are not the same: SHIFT LOCK shifts digits and symbols too, CAPS LOCK is applied by the X16's ROM to the 26 letters only.
For these, the ROM swaps Shift in every combination, also with MEGA, ALT and CTRL. With CAPS LOCK on, MEGA + Shift + E is the dead acute and MEGA + Shift + S is `ß`.
CTRL with a letter then needs Shift too: CTRL + Shift + O switches to ISO, CTRL + O does nothing. In PETSCII, MEGA with a letter gives nothing while CAPS LOCK is on.

**MEGA is the left Alt** because the X16's ROM uses that key as its Commodore key. In PETSCII, MEGA with a letter gives the C64's graphics, with 1 to 8 its colours,
and MEGA + Shift switches between upper and lower case. Held for more than half a second, MEGA + Shift keeps switching, because a PC keyboard repeats modifier keys too and the ROM does not filter them.

**Page Up, Page Down, End, Delete and Menu** do not exist on the MEGA65. The first four are on the key that does something similar, together with MEGA, so that
INST/DEL alone stays the Backspace that everybody expects. F13 has no counterpart on the X16, whose function keys end at F12: it is a second and easier place for End, which BASIC's editor uses.
The Menu key needs MEGA because BASIC ignores it; only programs that read the code `$06` notice it. The X16's own menu is the BASIC command `MENU`.
F13 with CTRL or ALT is End with that modifier, which gives nothing, as on an X16.

## Symbols

| MEGA65 key | alone | with Shift | with MEGA, ISO only |
|---|---|---|---|
| 1 | `1` | `!` | `¡` |
| 2 | `2` | `"` | |
| 3 | `3` | `#` | `£` |
| 4 | `4` | `$` | `¢` |
| 5 | `5` | `%` | `§` |
| 6 | `6` | `&` | dead key: circumflex |
| 7 | `7` | `'` | `¶` |
| 8 | `8` | `(` | |
| 9 | `9` | `)` | `ª` |
| 0 | `0` | | `º` |
| `+` | `+` | graphic / dead key: grave | |
| `-` | `-` | graphic / `_` | |
| `£` | `£` / `\` | graphic / `\|` | `«` |
| `@` | `@` | graphic / `{` | |
| `*` | `*` | graphic / `}` | |
| `↑` | `↑` / `^` | `π` / `~` | `~` |
| `←` | `←` / `` ` `` | as alone | dead key: grave |
| `:` | `:` | `[` | `{` |
| `;` | `;` | `]` | `}` |
| `=` | `=` | graphic / `_` | `_` |
| `,` | `,` | `<` | `~` |
| `.` | `.` | `>` | `\|` |
| `/` | `/` | `?` | `\` |

In PETSCII, MEGA with 1 to 8 gives the C64's colours; with the other keys of this table it gives a graphic character, `π` (on `↑` and `,`), `£` (on `/`) or nothing.

- **The symbols on the front of the keys**, `{ } ~ | \ _`, are typed with MEGA, and appear in ISO only: PETSCII does not have them.
- **`£` in ISO** is MEGA + 3, as on an X16. The `£` key itself gives `\` there, because the two characters share a code.
- **0 with Shift** gives nothing, as no symbol is printed there.
- **Shift + `+`** is the graphic character of the C64. In ISO the same key of the US keyboard is the dead grave: a side effect that the core cannot avoid, as it does not know the character set.

## Accents

Accents exist in ISO only. Press the dead key, which shows nothing, release it and MEGA, then type the letter; with Shift on the letter you get the capital.
A second key without a combination gives both characters, or only itself.

| Dead key | Accent | Then | Gives |
|---|---|---|---|
| MEGA + `←` | grave | a e i o u, Space | `à è ì ò ù`, `` ` `` |
| MEGA + E | acute | a e i o u y | `á é í ó ú ý` |
| | and others | n, c, s, Shift + S, z | `ñ å ÷ × ®` |
| MEGA + 6 | circumflex | a e i o u | `â ê î ô û` |
| MEGA + U | diaeresis | a e i o u y | `ä ë ï ö ü ÿ` |
| MEGA + N | tilde | a n o | `ã ñ õ` |
| MEGA + C | cedilla | c | `ç` |
| MEGA + K | ring | a | `å` |
| MEGA + V | caron | s z | `š ž` |
| | and others | c, Shift + C | `¹ ²` |

The X16 has more dead keys, which give nothing that is not available above or below: MEGA + B (`ã`), MEGA + J (`õ ø`), MEGA + P (`þ º`, with Shift `Þ ª`; `,` with Space), MEGA + W with z (`¿`, with Shift `¯`),
MEGA + X with Space (`.`), MEGA + Shift + S with Space (no-break space), and two more that the next table names.

With CAPS LOCK on, the dead keys that are letters need Shift as well, for example MEGA + Shift + E. 6 and `←` are not affected.

The grave is on `←` because that key carries the printed `` ` ``. On a US keyboard it is the same key.

## Other ISO characters

| Keys | Character | | Keys | Character |
|---|---|---|---|---|
| MEGA + S | `ß` | | MEGA + Shift + 2 | `€` |
| MEGA + Shift + 7 | `æ` | | MEGA + Y | `¥` |
| MEGA + Shift + `:` | `Æ` | | MEGA + G | `©` |
| MEGA + Q, with Shift | `œ`, `Œ` | | MEGA + R | `®` |
| MEGA + O, with Shift | `ø`, `Ø` | | MEGA + M | `µ` |
| MEGA + D, with Shift | `ð`, `Ð` | | MEGA + Shift + 8 | `°` |
| MEGA + T, with Shift | `þ`, `Þ` | | MEGA + Shift + 9 | `·` |
| MEGA + `£`, with Shift | `«`, `»` | | MEGA + Shift + `+` | `±` |
| MEGA + Shift + `/` | `¿` | | MEGA + L | `¬` |
| MEGA + Shift + K | soft hyphen, shown as the Commander X16 logo | | Shift + Space | no-break space |
| MEGA + E, then S | `÷` | | MEGA + Shift + A, B, C | `¹`, `²`, `³` |
| MEGA + Shift + `;`, then `=` | `×` | | MEGA + A, then Space | `¯` |

**`æ` and `Æ` are exceptions.** On a US keyboard they belong to the key `'`, which is not a key of its own on the MEGA65 but Shift + 7. So Shift is already needed to reach the key,
and cannot also tell `æ` from `Æ`. That is why `æ` is on 7, where `'` is, and `Æ` on `:`.

There is one known side effect, in PETSCII only. MEGA + Shift switches upper and lower case when pressed; if both are still held after the 7 and another key is pressed, the case switches a second time.
This is accepted, as the combination has no use in PETSCII.

## ALT

ALT is the X16's right Alt. In ISO the ROM makes no difference between the two Alt keys, so ALT with a letter or digit gives the same as MEGA, dead keys included.
With a symbol key, ALT sends the key as it is on a US keyboard, where MEGA gives the symbol on the front of the key: ALT + `/` is `÷` at once, for example.
ALT + `:` and ALT + `;` give nothing, as the ROM has no character there.

**No character needs ALT.** This is deliberate: all characters of the X16's normal layout can be typed with MEGA and Shift, so nobody has to remember which of the two keys to take,
and ALT is free for the option below. In PETSCII, ALT with a letter, digit or symbol key gives nothing, except ALT + 3 (`£`), ALT + P (`,`) and ALT + X (`.`), as on an X16. After `KEYMAP` with another layout, ALT is that layout's AltGr,
except for ALT + Shift + 7 and ALT + Shift + `:`, which stay `æ` and `Æ`.

### The menu line "ALT: extra X16 keys"

Some keys of a PC keyboard have no place on the MEGA65 at all. They add no character; they only matter to programs that read key codes. With this option, ALT held gives these keys:

| With ALT held | X16 key |
|---|---|
| 0 to 9, `.`, `+`, `-`, `*`, `/` | the same on the keypad |
| RETURN | keypad Enter |
| INST/DEL | Insert |
| F13 | Print Screen |
| NO SCROLL | Num Lock |
| MEGA | left Windows, held like a modifier |
| CTRL | right Ctrl, held like a modifier |

The option is off by default because it costs the right Alt: while it is on, the X16 never sees ALT. All other keys then work as if ALT were not held, so ALT + `:` is simply `:`.
The exception is a key pressed while ALT + MEGA (Windows) or ALT + CTRL (right Ctrl) is held: it is sent with that modifier and without translation, since a program that asks for
such a combination wants the key and not its symbol.

A key keeps its meaning from the moment it is pressed until it is released, even if ALT is released first. MEGA or CTRL pressed before ALT stays left Alt or left Ctrl.
Shift + INST/DEL has the same effect in BASIC without the option, but a program that reads key codes sees Backspace with Shift. The right Windows key has no mapping.

## Requests: break, reset, Start

| Keys | Effect |
|---|---|
| RUN/STOP + RESTORE | back to BASIC: clears the screen and returns to PETSCII, the program is kept |
| CTRL + MEGA + RESTORE | the same |
| CTRL + MEGA + INST/DEL | reset of the X16 |
| ALT + RESTORE | Start button of joystick 1 |

RUN/STOP + RESTORE is the habit of a C64 user, CTRL + MEGA + RESTORE that of an X16 user, so both work. CTRL + MEGA + INST/DEL is the X16's Ctrl + Alt + Del.
These requests do not pass through the X16's keyboard queue: a program that hangs no longer reads its keys, and this is exactly when they are needed.

CTRL + MEGA + RUN/STOP, and CTRL + ALT + RUN/STOP without the option above, also go back to BASIC. The X16 makes these from its key codes, so a hung program can block them.

RESTORE alone does nothing. Start is on ALT + RESTORE because some games can only be played with a joystick if its Start button
starts them, and a C64 joystick has none. RETURN cannot replace it: the X16 sees that key as well, and such a game then takes the keyboard instead of the joystick.

## How the core handles the keys

These rules matter if you change `CORE/vhdl/keyboard.vhd`, or wonder why a key behaves as it does.

- **The meaning of a key is fixed when it is pressed**, at the second scan that sees it down (one scan takes 1.1 ms). Otherwise Shift and a letter pressed in the same instant could be misread. It is then kept until the key is released.
- **The modifiers follow the newest key.** While a translated key is held, the X16 sees the Shift or Alt that this key needs, and the real modifiers afterwards. The ROM looks at modifiers only when a key goes down or repeats.
- **Shift and Alt never overlap by accident**: modifiers are released before others are pressed, as the ROM switches upper and lower case when both are down.
- **An added Shift is the right one.** The left Shift is also the Select button of the X16's keyboard joystick.
- **Nothing is lost when typing fast.** The X16 drops key codes when its queue of 16 is full, and a lost release would leave a key stuck. The core therefore waits, and keeps up to 8 presses, each with its own modifiers.
  At most 8 keys, not counting modifiers, are down at the same time.
- **Keys held during a reset are ignored until they are released**, or CTRL + MEGA + INST/DEL would reset forever. CAPS LOCK is the exception: the X16 starts with it off, so the core sends one press if it is on.

In simulation, a key reaches the X16's queue after at most 4.9 ms. The X16 then reads one key code per frame, 59.5 per second, so the X16 sets the pace and not the core.

### Codes

The X16 receives PS/2 codes, set 2. Hexadecimal, `E0` means extended. S = sent with Shift, A = sent with left Alt, neither = sent without them, even if the real key is held. Letters, digits and the keys not listed use the codes of the same key on a US keyboard, with the real modifiers.

| Key | alone | with Shift | with MEGA |
|---|---|---|---|
| 2 | `1E` | S `52` | A `1E` |
| 6 | `36` | S `3D` | A `36` |
| 7 | `3D` | `52` | A `3D` |
| 8 | `3E` | S `46` | A `3E` |
| 9 | `46` | S `45` | A `46` |
| 0 | `45` | none | A `45` |
| `+` | S `55` | A `0E` | A `55` |
| `-` | `4E` | S `4E` | A `4E` |
| `£` | `5D` | S `5D` | A `5D` |
| `@` | S `1E` | S `54` | A `54` |
| `*` | S `3E` | S `5B` | A `5B` |
| `↑` | S `36` | S `0E` | S `0E` |
| `←` | `0E` | `0E` | A `0E` |
| `:` | S `4C` | `54` | S `54` |
| `;` | `4C` | `5B` | S `5B` |
| `=` | `55` | S `4E` | S `4E` |
| `,` | `41` | S `41` | S `0E` |
| `.` | `49` | S `49` | S `5D` |
| `/` | `4A` | S `4A` | `5D` |

With CTRL, or with MEGA and Shift together, nothing is translated: the code in the column "alone" goes out with the real modifiers, without the added Shift. The exceptions are
MEGA + Shift + 7, sent as A `52` with the real Shift hidden, and MEGA + Shift + `:`, sent as S A `52`. ALT without MEGA and CTRL follows the same rule and has the same two exceptions, with the right Alt.

| Key | Code | | Key | Code |
|---|---|---|---|---|
| left Shift, right Shift | `12`, `59` | | CTRL | `14` |
| MEGA | `11` | | ALT | `E0 11` |
| CAPS LOCK | `58` | | NO SCROLL | `7E` |
| RUN/STOP | `E0 77` | | INST/DEL | `66` |
| CLR/HOME | `E0 6C` | | End | `E0 69` |
| Page Up, Page Down | `E0 7D`, `E0 7A` | | Delete | `E0 71` |
| Menu | `E0 2F` | | F1, F3 ... F11 | `05 04 03 83 01 78` |
| cursor up, down, left, right | `E0 75`, `E0 72`, `E0 6B`, `E0 74` | | F2, F4 ... F12 | `06 0C 0B 0A 09 07` |

With the menu line "ALT: extra X16 keys":

| Key | Code | | Key | Code |
|---|---|---|---|---|
| keypad 0 to 9 | `70 69 72 7A 6B 73 74 6C 75 7D` | | Print Screen | `E0 7C` |
| keypad `. + - *` | `71 79 7B 7C` | | Num Lock | `77` |
| keypad `/`, Enter | `E0 4A`, `E0 5A` | | left Windows | `E0 1F` |
| Insert | `E0 70` | | right Ctrl | `E0 14` |

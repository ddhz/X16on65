; carttest: our own cartridge, to test the cartridge banks.  GNU GPL v3 or later.
;
; This file is ROM bank 32; scripts/mk-cart.py adds the other banks and writes the bank types at $C100.  The KERNAL finds "CX16" and
; calls $C004 with interrupts off.  Then, with interrupts on:
;   1. every bank from 33 to 255 is checked against its type, twice:
;        0          reads $FF, ignores writes
;        1          holds mk-cart.py's pattern in all 16 KB, ignores writes
;        3, 5       holds the pattern, keeps what is written (put back afterwards, so that the test runs again after a reset)
;        2, 4       round 1: is filled with the pattern; round 2: still holds it
;      The code runs in low RAM and changes the ROM bank, so an interrupt that comes back to another bank is noticed too.
;   2. code in bank 32 itself adds up a page of it again and again for 10 interrupts: always the same sum, or an interrupt did harm.
;   3. the result is shown; a key returns to BASIC.
; Pattern: byte = low address byte EOR (bank + 3 x high address byte): one wrong bank or address bit gives another byte.
; Time: about 40 ms per bank and round; 224 banks 18 s.
;
; Marker for a testbench: RESULT ($7F0) = $AA all right, $EE error, then bank ($7F1).
; Needs no 65816.  Only documented KERNAL calls, and the IRQ vector at $0314.  User zero page $22 on, golden RAM $0400-$07FF.
.setcpu "65C02"

CHROUT = $FFD2
GETIN  = $FFE4
CINV   = $0314
ROMB   = $01

PTR    = $22            ; and $23
KEY    = $24            ; of this page: bank + 3 x high address byte
CURB   = $25            ; bank under test
ROUND  = $26
TICKS  = $27            ; interrupts
SUM    = $28
OLDIRQ = $29            ; and $2A
STR    = $2B            ; and $2C
MODE   = $2D            ; 0 = compare, 1 = write
N_ROM  = $2E
N_RAM  = $2F
N_NONE = $30
BADIRQ = $31
DIGIT  = $32

TYPES  = $0700          ; copy; index = bank - 32
RESULT = $07F0
BADBNK = $07F1

.import __LOWCODE_LOAD__

.segment "CODE"
    .byte "CX16"
    .assert * = $C004, error, "the KERNAL calls $C004"
    ldx #0
:   lda __LOWCODE_LOAD__,x
    sta $0400,x
    lda __LOWCODE_LOAD__+$100,x
    sta $0500,x
    lda __LOWCODE_LOAD__+$200,x
    sta $0600,x
    lda types,x
    sta TYPES,x
    inx
    bne :-
    jsr begin                   ; low RAM; comes back with bank 32 selected
    cli
    jsr all_banks

    ; Code in the cartridge, interrupted
    stz BADIRQ
    jsr add_up
    sta SUM
    lda TICKS
    clc
    adc #10
    sta DIGIT
@again:
    jsr add_up
    cmp SUM
    beq :+
    inc BADIRQ
:   lda TICKS
    cmp DIGIT
    bne @again
    jsr report
    jsr wait_key
    sei                         ; as we came
    jsr unhook
    rts                         ; to the KERNAL, which goes on to BASIC

add_up:                         ; the page with the types
    ldx #0
    txa
    clc
:   adc types,x
    inx
    bne :-
    rts

.segment "TYPES"
types:
    .res 256, 0                 ; mk-cart.py writes 224 bytes here

.segment "LOWCODE"
begin:
    stz RESULT
    stz BADBNK
    stz TICKS
    lda CINV
    sta OLDIRQ
    lda CINV+1
    sta OLDIRQ+1
    lda #<tick
    sta CINV
    lda #>tick
    sta CINV+1
    lda #<t_title
    ldy #>t_title
    jmp print

unhook:
    lda OLDIRQ
    sta CINV
    lda OLDIRQ+1
    sta CINV+1
    rts

tick:
    inc TICKS
    jmp (OLDIRQ)

; ---- banks ----
all_banks:
    lda #1
    sta ROUND
@round:
    stz N_ROM
    stz N_RAM
    stz N_NONE
    lda #33
    sta CURB
@bank:
    lda CURB
    sta ROMB
    jsr one_bank
    bcc :+
    lda CURB                    ; the first bad bank ends the test
    sta BADBNK
    bra @end
:   inc CURB
    bne @bank
    inc ROUND
    lda ROUND
    cmp #3
    bne @round
@end:
    lda #32
    sta ROMB
    rts

one_bank:                       ; carry set: bad
    stz MODE
    ldx CURB
    lda TYPES-32,x
    beq none
    cmp #1
    beq rom
    inc N_RAM
    and #1
    bne @data
    lda ROUND                   ; types 2 and 4
    cmp #1
    bne @data
    inc MODE
    jsr pattern
    stz MODE
@data:
    jsr pattern
    bcs bad
    lda $D234                   ; keeps what is written
    tay
    eor #$FF
    sta $D234
    cmp $D234
    bne bad
    tya
    sta $D234
    cmp $D234
    bne bad
good:
    clc
    rts
bad:
    sec
    rts
rom:
    inc N_ROM
    jsr pattern
    bcs bad
    lda $D234
    tay
    eor #$FF
    sta $D234
    cpy $D234
    bne bad
    bra good
none:
    inc N_NONE
    lda #$11
    sta $C000
    sta $FFFF
    lda $C000
    and $FFFF
    and $D234
    and $E9A5
    cmp #$FF
    bne bad
    bra good

pattern:                        ; all 16 KB of the selected bank; compare: carry set if a byte is wrong
    stz PTR
    lda #$C0
    sta PTR+1
@page:
    lda PTR+1
    asl a                       ; the carry out of 8 bits does not count
    clc
    adc PTR+1
    clc
    adc CURB
    sta KEY
    ldy #0
    lda MODE
    bne @write
@read:
    tya
    eor KEY
    cmp (PTR),y
    bne @wrong
    iny
    bne @read
    bra @next
@write:
    tya
    eor KEY
    sta (PTR),y
    iny
    bne @write
@next:
    inc PTR+1
    bne @page
    clc
    rts
@wrong:
    sec
    rts

; ---- text ----
report:
    lda N_ROM
    ldx #<t_rom
    ldy #>t_rom
    jsr number
    lda N_RAM
    ldx #<t_ram
    ldy #>t_ram
    jsr number
    lda N_NONE
    ldx #<t_none
    ldy #>t_none
    jsr number
    lda BADIRQ
    beq :+
    lda #<t_badirq
    ldy #>t_badirq
    jsr print
    bra @error
:   lda BADBNK
    beq @fine
    ldx #<t_badbank
    ldy #>t_badbank
    jsr number
@error:
    lda #$EE
    bra @end
@fine:
    lda #<t_ok
    ldy #>t_ok
    jsr print
    lda #$AA
@end:
    pha
    lda #<t_key
    ldy #>t_key
    jsr print
    pla
    sta RESULT
    rts

wait_key:
    stz ROMB
    jsr GETIN
    cmp #0
    beq wait_key
    lda #32
    sta ROMB
    rts

number:                         ; text X/Y, with the number A in place of "@"
    sta DIGIT
    stx STR
    bra print2
print:                          ; text A/Y, ends with 0
    sta STR
print2:
    sty STR+1
    stz ROMB
@next:
    lda (STR)
    beq @end
    cmp #'@'
    bne :+
    jsr decimal
    bra @step
:   jsr CHROUT
@step:
    inc STR
    bne @next
    inc STR+1
    bra @next
@end:
    lda #32
    sta ROMB
    rts

decimal:                        ; DIGIT, 3 places
    lda #100
    jsr place
    lda #10
    jsr place
    lda DIGIT
    ora #'0'
    jmp CHROUT
place:
    sta KEY
    ldx #'0'
:   lda DIGIT
    cmp KEY
    bcc :+
    sbc KEY
    sta DIGIT
    inx
    bra :-
:   txa
    jmp CHROUT

t_title:   .byte 13, "CARTRIDGE TEST. 224 BANKS TAKE 18 S", 13, 0
t_rom:     .byte "BANKS FROM 33 ON: @ ROM, ", 0
t_ram:     .byte "@ RAM, ", 0
t_none:    .byte "@ MISSING", 13, 0
t_ok:      .byte "ALL OK", 13, 0
t_badbank: .byte "WRONG: BANK @", 13, 0
t_badirq:  .byte "WRONG: BANK 32 AFTER AN INTERRUPT", 13, 0
t_key:     .byte "PRESS A KEY FOR BASIC", 13, 0

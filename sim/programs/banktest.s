; Adapted from x16_mister sim/banktest.s@3a22474.  What changed:
;   - 64 or 256 RAM banks, all tested; banks that do not exist must be open bus and ignore writes. The testbench puts the
;     highest bank, 63 or 255, at $FFE0 of ROM bank 0 (`top`, 63 in this file). "Top bank" below: block RAM or SDRAM;
;   - no cartridge: ROM banks 16-255 read $FF; the cartridge tests (t2, t3, t4, t7) moved to banked RAM or dropped;
;   - new: distinct contents of the 16 ROM banks, open bus in I/O, interrupt vectors from bank 0.
;
; Boots from ROM bank 0 at $C000, copies the worker to low RAM $0400 (bank-switching code must not run from the
; switched window), then:
;   t0  both bank registers hold all 8 bits
;   t1  all 256 RAM banks written in ascending order, then: 0 to top hold their own data, the others read open bus
;   t2  banked RAM, back-to-back, bank 0 and the top bank: indexed, indirect, read-modify-write
;   t3  code executed from bank 40 and from the top bank; there it also changes data in its own bank
;   t4  ROM banks 1-15 distinct (the testbench fills them), 16-255 read $FF, writes to ROM ignored
;   t5  I/O space without a device reads open bus
;   t6  BRK with ROM bank 5 selected, emulation and native: vector from bank 0 and bank latch cleared;
;       plain reads of the vector addresses still see bank 5
;   t7  the RAM bank count of the R49 KERNAL (ramtas) gives 64, or 0 for 256
;   t8  bank 40 and the top bank in turn at every access, over the whole 8 KB; banks 63 and 64 likewise (64: if it exists)
;   t9  native mode, top bank: 16-bit reads, writes and read-modify-write at even and odd addresses, block move
;   t10 only with a 65C02 ($FFE1 of ROM bank 0 = 1; then the native parts of t6 and t9 are left out): RMB, SMB, BBR, BBS, every bit
;   t11 WAI, with a VIA 1 timer interrupt from ROM bank 5: it waits, the handler runs, the bank latch is cleared; with interrupts off
;       it goes on without the handler
;   t12 plain reads of the vector addresses after one and two writes in a row are no vector pulls
; Then, by $FFE2: 0 endless loop, 1 STP, 2 WAI that no interrupt ends, 3 endless reads of VERA. A reset must get the CPU out of each.
;
; Markers in low RAM: $0002 = $AA pass, $EE fail; $0003 = fail code; $0004 = value that failed; $0005 = bank.
.setcpu "65816"
.a8
.i8

RAMB  = $00
ROMB  = $01
DONE  = $02
FCODE = $03
FVAL  = $04
BANK  = $05
EXPT  = $10
PTR   = $12
HITS  = $14           ; bit 0: emulation handler ran, bit 1: native handler ran
SEEN  = $15           ; first ROM byte seen by the interrupted code after the interrupt
TOP   = $16           ; highest RAM bank
BA    = $17           ; t8: the two banks
BB    = $18
CNT   = $19
TICKS = $1A           ; t11: timer interrupts
BITS  = $1B           ; t10
CPU02 = $1C
ENDING = $1D
OWN   = $A180         ; t3: data beside the code

T1CL  = $9F04         ; VIA 1
T1CH  = $9F05
ACR   = $9F0B
IER   = $9F0E

.import __LOWCODE_LOAD__

.macro FAILNE code    ; fail if the flags say "not equal"; A = actual value
    beq :+
    ldx #code
    jmp fail
:
.endmacro
.macro CHECK val, code
    cmp #val
    FAILNE code
.endmacro

.segment "CODE"
reset:
    sei                       ; $78 = first ROM byte, checked in t4 and t6
    ldx #$FF
    txs
    ldx #0
@cl:
.repeat 10, I
    lda __LOWCODE_LOAD__+I*256,x
    sta $0400+I*256,x
.endrepeat
    inx
    bne @cl
    jmp worker

; Interrupt handlers, only in bank 0.  Like the KERNAL, they do not write $0001.
emu_brk:
    pha
    phx
    tsx
    lda $103,x                ; status on the stack: B clear = interrupt
    and #$10
    beq @irq
    lda #1
    tsb HITS
    plx
    pla
    rti
@irq:
    bit T1CL                  ; clears the timer's flag
    inc TICKS
    plx
    pla
    rti
nat_brk:
    lda #2
    tsb HITS
    rti

.segment "LOWCODE"
worker:
    lda top                   ; ROM bank 0 is still selected
    sta TOP
    lda cpu                   ; 2: a 65C02
    asl a
    sta CPU02
    lda ending
    sta ENDING
    ; ---- t0 ----
    lda #200
    sta ROMB
    lda #201
    sta RAMB
    lda ROMB
    CHECK 200, 1
    lda RAMB
    CHECK 201, 2
    stz ROMB

    ; ---- t1 ----  ascending, so that a mirror would overwrite the low banks
    ldx #0
@w: stx RAMB
    txa
    eor #$A5
    sta $A000
    txa
    eor #$5A
    sta $BFFF
    inx
    bne @w
@r: stx RAMB
    stx BANK
    txa
    eor #$A5
    cpx TOP
    beq :+
    bcc :+
    lda #$A0                  ; open bus: last byte fetched, the address high byte
:   sta EXPT
    lda $A000
    cmp EXPT
    FAILNE 11
    ldx BANK
    txa
    eor #$5A
    cpx TOP
    beq :+
    bcc :+
    lda #$BF
:   sta EXPT
    lda $BFFF
    cmp EXPT
    FAILNE 12
    ldx BANK
    inx
    bne @r

    ; ---- t2 ----  bank 0, $B9C6: upstream's SD sector buffer, where stale bytes were seen
    stz BANK
@t2:lda BANK
    sta RAMB
    ldx #0
@f: txa
    eor #$5C
    sta $B9C6,x
    inx
    bne @f
    lda #$C6
    sta PTR
    lda #$B9
    sta PTR+1
@v: txa
    eor #$5C
    sta EXPT
    lda $B9C6,x
    cmp EXPT
    FAILNE 21
    phx                       ; TXY of the 65816 only
    ply
    lda (PTR),y
    cmp EXPT
    FAILNE 22
    inc $B9C6,x
    lda $B9C6,x
    dec a
    cmp EXPT
    FAILNE 23
    inx
    bne @v
    lda BANK
    bne :+
    lda TOP
    sta BANK
    jmp @t2
:
    ; ---- t3 ----
    lda #40
    sta BANK
@t3:lda BANK
    sta RAMB
    lda #$30
    sta OWN
    ldx #0
@c: lda ramsub,x
    sta $A100,x
    inx
    cpx #(ramsub_end - ramsub)
    bne @c
    stz $20
    jsr $A100
    lda $20
    CHECK $7B, 31             ; $77 + 4 x inc
    lda OWN
    CHECK $34, 32
    lda BANK
    cmp TOP
    beq :+
    lda TOP
    sta BANK
    jmp @t3
:

    ; ---- t4 ----
    ldx #1
@b: stx ROMB
    stx BANK
    lda #$11
    sta $C000                 ; must be ignored
    lda $C000                 ; the testbench writes bank ^ $C3 at $C000 of banks 1-15
    pha
    txa
    eor #$C3
    cpx #16
    bcc :+
    lda #$FF
:   sta EXPT
    pla
    cmp EXPT
    FAILNE 41
    ldx BANK
    inx
    bne @b
    stz ROMB
    lda #$11
    sta $C000
    lda $C000
    CHECK $78, 42

    ; ---- t5 ----
    lda $9FFF
    CHECK $9F, 51
    lda $9F60
    CHECK $9F, 52

    ; ---- t6 ----  the testbench fills the rest of banks 1-15 with $EA
    stz HITS
    lda #5
    sta ROMB
    brk
    .byte 0
    lda $C000                 ; latch cleared by the vector pull: bank 0
    CHECK $78, 61
    lda ROMB
    CHECK 5, 62               ; low RAM keeps the old value
    sta ROMB
    lda $C000
    CHECK 5 ^ $C3, 63
    lda $FFE6                 ; not a vector pull: bank 5
    CHECK $EA, 64
    lda $FFFE
    CHECK $EA, 65
    ldx CPU02
    bne @no816a
    clc
    xce                       ; native mode
    brk
    .byte 0
    lda $C000
    sta SEEN
    sec
    xce
    lda SEEN
    CHECK $78, 66
@no816a:
    lda HITS
    ora CPU02                 ; 2 for a 65C02: it has no native mode
    CHECK 3, 67
    stz ROMB

    ; ---- t7 ----  copy of ramtas (x16-rom kernal/drivers/x16/memory.s)
    stz RAMB
    ldx $A000
    inx
    ldy #1
@p1:sty RAMB
    lda $A000
    stx $A000
    stz RAMB
    cpx $A000
    beq @p2
    sty RAMB
    sta $A000
    iny
    bne @p1
@p2:stz RAMB
    dex
    stx $A000
    ldx #1
    stx RAMB
@bk:ldx #8
@cl:lda $A000,x
    eor #$FF
    sta $A000,x
    cmp $A000,x
    bne @end
    eor #$FF
    sta $A000,x
    dex
    bne @cl
    inc RAMB
    cpy RAMB
    bne @bk
@end:
    lda TOP
    inc a
    sta EXPT
    lda RAMB
    cmp EXPT
    FAILNE 71

    ; ---- t8 ----  every access changes the bank; step 33, so that every address bit is used
    lda #40
    sta BA
    lda TOP
    sta BB
    jsr alternate
    lda TOP
    bpl @no64
    lda #63
    sta BA
    lda #64
    sta BB
    jsr alternate
@no64:

    ; ---- t9 ----
    lda CPU02
    beq @is816
    jmp c02_tests
@is816:
    lda TOP
    sta RAMB
    sta BANK
    clc
    xce
    rep #$30
    .a16
    .i16
    ldx #0
@ww:txa                       ; even addresses from $A000, odd ones from $B001
    eor #$5AC3
    sta $A000,x
    sta $B001,x
    inx
    inx
    cpx #512
    bne @ww
    ldx #0
@wr:txa
    eor #$5AC3
    sta EXPT
    lda $A000,x
    cmp EXPT
    bne @bad
    inc $B001,x
    lda $B001,x
    dec a
    cmp EXPT
    bne @bad
    dec $B001,x
    inx
    inx
    cpx #512
    bne @wr
    ldx #$B001
    ldy #$A801
    lda #511
    mvn #0,#0                 ; top bank to itself: a read and a write per byte, plus the instruction again
    ldx #0
@wm:txa
    eor #$5AC3
    cmp $A801,x
    bne @bad
    inx
    inx
    cpx #512
    bne @wm
    sec
    xce
    .a8
    .i8
    bra @ok9
@bad:
    sec                       ; back to 8 bits; A = low byte
    xce
    ldx #91
    jmp fail
@ok9:
    stz RAMB
    jmp wai_tests

    ; ---- t10 ----  as bytes, since .setcpu is 65816 here; the jump over 3 bytes shows a branch
c02_tests:
.repeat 8, I
    stz BITS
    .byte $87 + I*16, BITS    ; SMB
    lda BITS
    CHECK 1<<I, 101
    .byte $0F + I*16, BITS, 3 ; BBR: not taken
    .byte $8F + I*16, BITS, 3 ; BBS: taken, over the jump
    jmp fail10
    lda #$FF
    sta BITS
    .byte $07 + I*16, BITS    ; RMB
    lda BITS
    CHECK $FF ^ (1<<I), 102
    .byte $8F + I*16, BITS, 3 ; BBS: not taken
    .byte $0F + I*16, BITS, 3 ; BBR: taken
    jmp fail10
.endrepeat
    jmp wai_tests
fail10:
    ldx #103
    jmp fail

    ; ---- t11 ----
wai_tests:
    stz TICKS
    lda #5
    sta ROMB
    stz ACR                   ; timer 1: once
    lda #$C0
    sta IER
    lda #<600
    sta T1CL
    lda #>600
    sta T1CH
    cli
    wai
    nop
    lda TICKS                 ; the handler ran, so the vector came from bank 0
    CHECK 1, 111
    lda $C000
    CHECK $78, 112            ; and the pull cleared the latch
    lda ROMB
    CHECK 5, 113
    sei
    lda #<600
    sta T1CL
    lda #>600
    sta T1CH
    wai                       ; ends by the interrupt line alone
    lda TICKS
    CHECK 1, 114
    lda $9F0D                 ; it did wait: the timer's flag is set
    and #$40
    CHECK $40, 115
    lda #$7F
    sta IER
    bit T1CL

    ; ---- t12 ----
    lda #5
    sta ROMB
    ldx #$FF
    txs
    pha                       ; one write, then the read
    lda $FFFA
    CHECK $EA, 121
    lda $FFFF
    CHECK $EA, 122
    jsr @sub                  ; two writes
@sub:
    lda $FFFE
    CHECK $EA, 123
    lda $C000                 ; the latch is not cleared
    CHECK 5 ^ $C3, 124
    ldx #$FF
    txs
    stz ROMB

    ldx ENDING
    lda #$AA
    sta DONE
    cpx #1
    beq @stp
    cpx #2
    beq @wai
    cpx #3
    beq @vera
@hp:bra @hp
@stp:
    stp
    bra @go
@wai:
    wai
@go:                          ; must not be reached
    lda #0
    ldx #125
    jmp fail
@vera:
    lda $9F20
    bra @vera

fail:                         ; A = actual value, X = code
    sta FVAL
    stx FCODE
    lda #$EE
    sta DONE
@hf:bra @hf

; Writes the same addresses of banks BA and BB with different values, a bank change before every access, then reads them back
; twice: directly, and by a read-modify-write
alternate:
    jsr start8
@w: lda BA
    sta RAMB
    jsr value
    sta (PTR)
    ldx BB
    stx RAMB
    eor #$FF
    sta (PTR)
    jsr next8
    bne @w
    jsr start8
@r: jsr value
    sta EXPT
    lda BA
    sta BANK
    sta RAMB
    lda (PTR)                 ; read, change the bank, read
    ldx BB
    stx RAMB
    tax
    lda (PTR)
    eor #$FF
    cmp EXPT
    FAILNE 81
    txa
    cmp EXPT
    FAILNE 82
    lda (PTR)                 ; read-modify-write in BB, then BA must be unchanged
    inc a
    sta (PTR)
    lda BA
    sta RAMB
    lda (PTR)
    cmp EXPT
    FAILNE 83
    lda BB
    sta RAMB
    lda (PTR)
    dec a
    eor #$FF
    cmp EXPT
    FAILNE 84
    jsr next8
    bne @r
    rts
start8:
    stz PTR
    lda #$A0
    sta PTR+1
    lda #248                  ; x 33 = 8184 bytes
    sta CNT
    rts
next8:                        ; Z set: finished
    clc
    lda PTR
    adc #33
    sta PTR
    bcc :+
    inc PTR+1
:   dec CNT
    rts
value:                        ; depends on every address bit
    lda PTR+1
    asl a
    asl a
    asl a
    eor PTR
    eor PTR+1
    rts

ramsub:                       ; runs at $A100; position-independent
    lda #$77
    sta $20
    ldx #4
@l: inc $20
    inc OWN
    dex
    bne @l
    rts
ramsub_end:

.segment "CONFIG"             ; $FFE0
top:.byte 63                  ; the testbench writes 255 here for 2 MB
cpu:.byte 0                   ; 1: 65C02
ending:
    .byte 0

.segment "NVECTORS"           ; $FFE4: COP, BRK, ABORT, NMI, (none), IRQ
    .word nat_brk, nat_brk, nat_brk, nat_brk, nat_brk, nat_brk
.segment "VECTORS"            ; $FFFA: NMI, RESET, IRQ/BRK
    .word emu_brk, reset, emu_brk

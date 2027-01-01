; RAMTEST.PRG: memory test of the X16's RAM banks, for the MEGA65's SDRAM.  GNU GPL v3 or later.
;
;   LOAD"RAMTEST.PRG"  RUN        runs until a key is pressed
;
; Tests banks 1 to the highest one the KERNAL counted at the last reset (63 or 255).  Bank 0 belongs to the KERNAL: never touched.
; One pass: all banks written, then all banks read, so every byte waits for seconds before it is read. In passes 2, 6, 10 ...
; there is a pause of 5 s between: only refresh keeps the contents then.
; Pattern: low address byte EOR (pass x $9D + bank x $6B + high address byte x $1D). All three factors are odd, so two bytes whose
; addresses differ in one bit are different, and every byte changes in every pass: a stuck address line, a lost write and
; the neighbour's byte are all noticed.
; Shown: complete passes, wrong bytes, and of the first wrong byte: bank, address, value written, value read, value of a second read
; (equal to "written": the read failed; equal to "read": the memory holds the wrong value).
;
; Settings for the simulator (tb_dos.sv) or for trying one bank, by POKE between LOAD and RUN:
;   2061 first bank (1)   2062 last bank (0 = highest)   2063 pause in jiffies (255 = 4.25 s)
;
; Assembled by scripts/mk-sd-image.sh.  Runs on a 65C02 too.  Only documented KERNAL calls; user zero page $22-$7F.
.setcpu "65C02"

CHROUT = $FFD2
GETIN  = $FFE4
RDTIM  = $FFDE
MEMTOP = $FF99
RAMB   = $00

PTR    = $22            ; and $23
SEED   = $24            ; of this page
BSEED  = $25            ; of this bank
PSEED  = $26            ; of this pass
CURB   = $27            ; bank under test
TMP    = $28
LASTB  = $29
PASSNO = $2A            ; low 8 bits
BAD    = $2B            ; a wrong byte in this bank
STR    = $2C            ; and $2D
MODE   = $2E            ; 0 = write, 1 = read
OLDB   = $2F
JIFFY  = $30
LEFT   = $31

K_PASS = $9D
K_BANK = $6B
K_PAGE = $1D

.macro PRINT text
    lda #<text
    ldy #>text
    jsr print
.endmacro

    .org $07FF
    .word $0801                 ; load address
    .word basic_end, 10         ; 10 SYS2064
    .byte $9E, "2064", 0
basic_end:
    .word 0
    .assert * = $080D, error, "settings must be at 2061"
p_first: .byte 1
p_last:  .byte 0
p_pause: .byte 255
    .assert * = $0810, error, "start must be at 2064"

start:
    lda RAMB
    sta OLDB
    lda p_last
    bne :+
    sec
    jsr MEMTOP                  ; A = number of RAM banks, 0 = 256
    dec a
:   sta LASTB
    ldx #first_end - passes - 1 ; counters to 0, no first error
:   lda zero,x
    sta passes,x
    dex
    bpl :-
    stz PSEED
    stz PASSNO
    PRINT t_title
    lda p_first
    jsr decimal
    PRINT t_to
    lda LASTB
    jsr decimal
    PRINT t_key

next_pass:
    inc PASSNO
    clc
    lda PSEED
    adc #K_PASS
    sta PSEED
    PRINT t_write
    jsr status
    stz MODE
    jsr all_banks
    bcs stop
    lda PASSNO
    and #3
    cmp #2
    bne :+
    PRINT t_wait
    jsr status
    jsr pause
    bcs stop
:   PRINT t_read
    jsr status
    lda #1
    sta MODE
    jsr all_banks
    bcs stop
    ldx #passes + 7 - passes
    jsr count
    bra next_pass

stop:
    PRINT t_stop
    jsr status
    lda OLDB
    sta RAMB
    rts

; Write (MODE = 0) or check all banks.  Carry set: a key was pressed
all_banks:
    lda p_first
    sta CURB
    lda PSEED
    sta BSEED
@bank:
    jsr GETIN
    cmp #0
    bne @key
    lda CURB
    sta RAMB
    lda BSEED
    sta SEED
    stz PTR
    lda #$A0
    sta PTR+1
    stz BAD
@page:
    ldy #0
    lda MODE
    bne @check
@write:
    tya
    eor SEED
    sta (PTR),y
    iny
    bne @write
    bra @page_done
@check:
    lda (PTR),y
    eor SEED
    sta TMP
    cpy TMP
    bne @wrong
@checked:
    iny
    bne @check
@page_done:
    clc
    lda SEED
    adc #K_PAGE
    sta SEED
    inc PTR+1
    lda PTR+1
    cmp #$C0
    bne @page
    lda BAD
    beq :+
    jsr status                  ; show errors at once, not only at the end of the pass
:   lda CURB
    cmp LASTB
    beq @done
    inc CURB
    clc
    lda BSEED
    adc #K_BANK
    sta BSEED
    bra @bank
@done:
    clc
    rts
@key:
    sec
    rts
@wrong:
    lda #1
    sta BAD
    ldx #errors + 7 - passes
    jsr count
    lda have_first
    bne @checked
    inc have_first
    lda (PTR),y
    sta f_again
    lda TMP
    eor SEED
    sta f_read
    tya
    eor SEED
    sta f_wrote
    sty f_addr
    lda PTR+1
    sta f_addr+1
    lda CURB
    sta f_bank
    bra @checked

; Wait p_pause jiffies.  Carry set: a key was pressed
pause:
    lda p_pause
    sta LEFT
    jsr RDTIM
    sta JIFFY
@wait:
    jsr GETIN
    cmp #0
    bne @key
    jsr RDTIM
    cmp JIFFY
    beq @wait
    sta JIFFY
    dec LEFT
    bne @wait
    clc
    rts
@key:
    sec
    rts

; Add 1 to the counter whose last digit is at passes + X: 8 decimal digits.  Keeps Y.
; X must not go below 0 between two digits: passes,x with X = $FF is 255 bytes higher, not one lower
count:
    phy
    ldy #8
@digit:
    inc passes,x
    lda passes,x
    cmp #'9'+1
    bne @done
    lda #'0'
    sta passes,x
    dex
    dey
    bne @digit
@done:
    ply
    rts

; Counters and first error, always at the same place
status:
    PRINT t_passes
    ldx #passes - passes
    jsr number
    PRINT t_errors
    ldx #errors - passes
    jsr number
    lda have_first
    beq @done
    PRINT t_first
    lda f_bank
    jsr decimal
    PRINT t_addr
    lda f_addr+1
    jsr hex
    lda f_addr
    jsr hex
    PRINT t_wrote
    lda f_wrote
    jsr hex
    PRINT t_got
    lda f_read
    jsr hex
    PRINT t_again
    lda f_again
    jsr hex
@done:
    rts

print:                          ; text at A/Y, ends with 0
    sta STR
    sty STR+1
    ldy #0
@char:
    lda (STR),y
    beq @done
    phy
    jsr CHROUT
    ply
    iny
    bne @char
@done:
    rts

number:                         ; counter at passes + X without leading zeros
    ldy #7
:   lda passes,x
    cmp #'0'
    bne @rest
    inx
    dey
    bne :-
@rest:
    lda passes,x
    phx
    phy
    jsr CHROUT
    ply
    plx
    inx
    dey
    bpl @rest
    rts

decimal:                        ; A, without leading zeros
    ldx #'0'
    ldy #'0'
:   cmp #100
    bcc :+
    sbc #100
    inx
    bra :-
:   cmp #10
    bcc :+
    sbc #10
    iny
    bra :-
:   ora #'0'
    pha
    phy
    cpx #'0'
    beq @tens
    txa
    jsr CHROUT
    ply
    bra @print_tens
@tens:
    ply
    cpy #'0'
    beq @ones
@print_tens:
    tya
    jsr CHROUT
@ones:
    pla
    jmp CHROUT

hex:
    pha
    lsr
    lsr
    lsr
    lsr
    jsr @digit
    pla
    and #$0F
@digit:
    ora #'0'
    cmp #'9'+1
    bcc :+
    adc #6
:   jmp CHROUT

; $93 clear, $13 home
t_title:  .byte $93, "RAMTEST, BANKS ", 0
t_to:     .byte " TO ", 0
t_key:    .byte ". ANY KEY STOPS IT", 0
t_write:  .byte $13, 13, 13, "WRITING        ", 0
t_wait:   .byte $13, 13, 13, "WAITING        ", 0
t_read:   .byte $13, 13, 13, "READING        ", 0
t_stop:   .byte $13, 13, 13, "STOPPED        ", 0
t_passes: .byte 13, "COMPLETE PASSES: ", 0
t_errors: .byte 13, "WRONG BYTES: ", 0
t_first:  .byte 13, "FIRST: BANK ", 0
t_addr:   .byte " ADDRESS $", 0
t_wrote:  .byte " WRITTEN $", 0
t_got:    .byte " READ $", 0
t_again:  .byte " AGAIN $", 0

zero:     .byte "00000000", "00000000", 0
passes:   .res 8
errors:   .res 8
have_first: .res 1
first_end:
f_bank:   .res 1
f_addr:   .res 2
f_wrote:  .res 1
f_read:   .res 1
f_again:  .res 1

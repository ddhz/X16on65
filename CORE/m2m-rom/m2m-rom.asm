; ****************************************************************************
; Commander X16 for MEGA65: QNICE ROM, based on the MiSTer2MEGA65 template
;
; Main program that is used to build m2m-rom.rom by make-rom.sh.
; The ROM is loaded by QNICE (QNICE_FIRMWARE_M2M in CORE/vhdl/globals.vhd).
;
; The execution starts at the label START_FIRMWARE.
;
; done by DavidH in 2026 and licensed under GPL v3
; ****************************************************************************

; If the define RELEASE is defined, then the ROM will be a self-contained and
; self-starting ROM that includes the Monitor (QNICE "operating system") and
; jumps to START_FIRMWARE. In this case it is assumed, that the firmware is
; located in ROM and the variables are located in RAM.
;
; If RELEASE is not defined, then it is assumed that we are in the develop and
; debug mode so that the firmware runs in RAM and can be changed/loaded using
; the standard QNICE Monitor mechanisms such as "M/L" or QTransfer.

#define RELEASE

; ----------------------------------------------------------------------------
; Firmware: M2M system
; ----------------------------------------------------------------------------

; main.asm is the mandatory, so always include it
; It jumps to START_FIRMWARE (see below) after the QNICE "operating system"
; called "Monitor" has been included and initialized
#include "../../M2M/rom/main.asm"

; Only include the Shell, if you want to use the pre-build core automation
; and user experience. If you build your own, then remove this include and
; also remove the include "shell_vars.asm" in the variables section below.
#include "../../M2M/rom/shell.asm"

; ----------------------------------------------------------------------------
; Firmware: Main Code
; ----------------------------------------------------------------------------

                ; Run the Shell: This is where you could put your own system
                ; instead of the shell
START_FIRMWARE  RBRA    START_SHELL, 1

; ----------------------------------------------------------------------------
; Core specific callback functions: Submenus
; ----------------------------------------------------------------------------

; SUBMENU_SUMMARY callback function:
;
; Called when displaying the main menu for every %s that is found in the
; "headline" / starting point of any submenu in config.vhd: You are able to
; change the standard semantics when it comes to summarizing the status of the
; very submenu that is meant by the "headline" / starting point.
;
; Input:
;   R8: pointer to the string that includes the "%s"
;   R9: pointer to the menu item within the M2M$CFG_OPTM_GROUPS structure
;  R10: end-of-menu-marker: if R9 == R10: we reached end of the menu structure
; Output:
;   R8: 0, if no custom SUBMENU_SUMMARY, else:
;       string pointer to completely new headline (do not modify/re-use R8)
;   R9, R10: unchanged

SUBMENU_SUMMARY XOR     R8, R8                  ; R8 = 0 = no custom string
                RET

; ----------------------------------------------------------------------------
; Core specific callback functions: File browsing and disk image mounting
; ----------------------------------------------------------------------------

; FILTER_FILES callback function:
;
; Called by the file- and directory browser. Used to make sure that the 
; browser is only showing valid files and directories.
;
; Input:
;   R8: Name of the file in capital letters
;   R9: 0=file, 1=directory
;  R10: Context (see CTX_* in sysdef.asm)
; Output:
;   R8: 0=do not filter file, i.e. show file
;
; X16: the menu line "Cartridge" shows .crt, .bin and .rom
FILTER_FILES    INCRB
                MOVE    R9, R0                  ; R0: save R9

                CMP     1, R9                   ; always show directories
                RBRA    _FFILES_SHOW, Z
                CMP     CTX_LOAD_ROM, R10       ; other context: show all
                RBRA    _FFILES_SHOW, !Z

                MOVE    X16_EXT_CRT, R9
                RSUB    M2M$CHK_EXT, 1
                RBRA    _FFILES_SHOW, C
                MOVE    X16_EXT_BIN, R9
                RSUB    M2M$CHK_EXT, 1
                RBRA    _FFILES_SHOW, C
                MOVE    X16_EXT_ROM, R9
                RSUB    M2M$CHK_EXT, 1
                RBRA    _FFILES_SHOW, C

                MOVE    1, R8                   ; anything else: hide it
                RBRA    _FFILES_RET, 1

_FFILES_SHOW    XOR     R8, R8
_FFILES_RET     MOVE    R0, R9
                DECRB
                RET

; BROWSE_LIST callback function (patches/0006):
;
; Called by the file browser each time it has read a folder.
;
; Input:
;   R10: head of the sorted linked list (M2M/rom/llist.asm), 0 = nothing there
; Output:
;   R10: (new) head. All other registers remain unchanged
;
; X16: the menu line "Cartridge" gets the entry "<None>" on top. It is an
; element like those of _DIRBR_NEWELM, but not on the heap. FAT32 allows no
; "<" in names, so no file can be called like this.
BROWSE_LIST     INCRB
                MOVE    SF_CONTEXT, R0
                CMP     CTX_LOAD_ROM, @R0
                RBRA    _BLIST_RET, !Z

                MOVE    X16_NONE_ELEM, R0
                MOVE    R10, @R0++              ; next: the old head
                MOVE    0, @R0++                ; previous: none
                MOVE    X16_NONE_DATA, @R0++    ; size of the data
                MOVE    X16_NONE_NAME, R1
_BLIST_NAME     MOVE    @R1++, R2
                MOVE    R2, @R0++
                CMP     0, R2
                RBRA    _BLIST_NAME, !Z
                MOVE    0, @R0                  ; not a folder

                CMP     0, R10
                RBRA    _BLIST_HEAD, Z
                MOVE    R10, R1
                ADD     SLL$PREV, R1
                MOVE    X16_NONE_ELEM, @R1
_BLIST_HEAD     MOVE    X16_NONE_ELEM, R10
_BLIST_RET      DECRB
                RET

; FILE_SELECTED callback function (patches/0006):
;
; Called when the user has left the file browser, before anything is done with
; the file.
;
; Input and output: as returned by SELECT_FILE
;   R8: name of the file, if R9 = 0
;   R9: 0 = file selected, 2 = cancelled by Run/Stop, ...
; All other registers remain unchanged
;
; X16: "<None>" empties the slot (cart_loader.vhd, status 0; the X16 starts
; again without a cartridge). Then "cancelled": M2M goes back to the menu, which
; shows what the "loaded" flag says.
FILE_SELECTED   INCRB
                CMP     0, R9
                RBRA    _FSEL_RET, !Z
                MOVE    X16_NONE_ELEM, R0
                ADD     SLL$DATA, R0
                CMP     R0, R8
                RBRA    _FSEL_RET, !Z

                MOVE    R10, R1
                MOVE    CRTROM_MAN_DEV, R8      ; the first and only load line
                MOVE    @R8, R8
                MOVE    CRTROM_CSR_STATUS, R9
                MOVE    CRTROM_CSR_ST_IDLE, R10
                RSUB    CRTROM_CSR_W, 1
                MOVE    CRTROM_MAN_LDF, R8
                MOVE    0, @R8
                MOVE    R1, R10
                XOR     R8, R8
                MOVE    2, R9
_FSEL_RET       DECRB
                RET

; PREP_LOAD_IMAGE callback function:
;
; Some images need to be parsed, for example to extract configuration data or
; to move the file read pointer to the start position of the actual data.
; Sanity checks ("is this a valid file") can also be implemented here.
; Last but not least: The mount system supports the concept of a 2-bit
; "image type". In case this is used at the core of your choice, make sure
; you return the correct image type.
;
; Input:
;   R8: File handle: You are allowed to modify the read pointer of the handle
;   R9: @TODO: Future release: Context (see CTX_* in sysdef.asm)
; Output:
;   R8: 0=OK, error code otherwise
;   R9: image type if R8=0, otherwise 0 or optional ptr to  error msg string
;
; X16: never return an error here. LOAD_IMAGE has already told cart_loader.vhd
; "loading", which holds the X16 in reset, and would not take that back. The
; loader checks the file itself.
PREP_LOAD_IMAGE XOR     R8, R8                  ; no errors
                XOR     R9, R9                  ; image type hardcoded to 0
                RET

; ----------------------------------------------------------------------------
; Core specific callback functions: Custom tasks
; ----------------------------------------------------------------------------

; PREP_START callback function:
;
; Called right before the core is being started. At this point, the core
; is ready to run, settings are loaded (if the core uses settings) and the
; core is still held in reset (if RESET_KEEP is on). So at this point in time,
; you can execute tasks that change the run-state of the core.
;
; Input: None
; Output:
;   R8: 0=OK, else pointer to string with error message
;   R9: 0=OK, else error code
;
; X16: set the headphone volume before the X16 makes its first sound. The
; audio chip has forgotten it whenever this firmware starts again: both have
; the same reset. Then say so if a settings file cannot be used. Never an error:
; that would be fatal.
PREP_START      RSUB    X16_HP_SET, 1
                RSUB    X16_CFG_CHECK, 1
                XOR     R8, R8
                XOR     R9, R9
                RET

; Show a page, until Space is pressed, if the menu's settings file (CFG_FILE in
; config.vhd) or the X16's (X16_NV_NAME) is missing or has the wrong size: M2M
; and MAIN_LOOP_TASK cannot create or lengthen a file, so the user's settings
; would be lost at power-off without a word. Nothing appears if both are good.
; Only for PREP_START: CONFIG_DEVH is mounted (else the mandatory rom.bin has
; stopped the start), and CONFIG_FILE = 0 has no other cause (HELP_MENU_INIT).
; The X16 already runs behind the page, without keyboard and joysticks.
; Changes no register.
X16_CFG_CHECK   SYSCALL(enter, 1)

                MOVE    CONFIG_FILE, R0
                MOVE    @R0, R0                 ; R0: 0 = menu's file unusable
                XOR     R1, R1                  ; R1: 0 = X16's file unusable
                MOVE    X16_NV_FILE, R9
                MOVE    X16_NV_NAME, R10
                MOVE    X16_NV_SIZE, R11
                RSUB    _X16NV_FOPEN, 1
                RBRA    _X16CC_BOTH, !C
                MOVE    1, R1
                CMP     0, R0
                RBRA    _X16CC_RET, !Z          ; both are good

_X16CC_BOTH     MOVE    M2M$RAMROM_DEV, R2
                MOVE    M2M$RAMROM_4KWIN, R3
                MOVE    @R2, R4                 ; R4/R5: save the selection
                MOVE    @R3, R5

                RSUB    FRAME_FULLSCR, 1
                MOVE    X16_CC_HEAD, R8
                RSUB    SCR$PRINTSTR, 1
                CMP     0, R0
                RBRA    _X16CC_NVRAM, !Z
                MOVE    X16_CC_INDENT, R8
                RSUB    SCR$PRINTSTR, 1
                MOVE    M2M$CONFIG, @R2         ; the name: config.vhd
                MOVE    M2M$CFG_CFG_FILE, @R3
                MOVE    M2M$RAMROM_DATA, R8     ; SCR$PRINTSTR reads devices
                RSUB    SCR$PRINTSTR, 1
                MOVE    X16_CC_MENU, R8
                RSUB    SCR$PRINTSTR, 1
_X16CC_NVRAM    CMP     0, R1
                RBRA    _X16CC_TAIL, !Z
                MOVE    X16_CC_INDENT, R8
                RSUB    SCR$PRINTSTR, 1
                MOVE    X16_NV_NAME, R8
                RSUB    SCR$PRINTSTR, 1
                MOVE    X16_CC_X16, R8
                RSUB    SCR$PRINTSTR, 1
_X16CC_TAIL     MOVE    X16_CC_TAIL, R8
                RSUB    SCR$PRINTSTR, 1
                RSUB    SCR$OSM_M_ON, 1

_X16CC_KEY      RSUB    HANDLE_IO, 1            ; as WHS_SHOW_PAGES
                RSUB    KEYB$SCAN, 1
                RSUB    KEYB$GETKEY, 1
                CMP     M2M$KEY_SPACE, R8
                RBRA    _X16CC_KEY, !Z

                RSUB    SCR$OSM_OFF, 1
                MOVE    R4, @R2
                MOVE    R5, @R3
_X16CC_RET      SYSCALL(leave, 1)
                RET

; Set the volume of the 3.5 mm jack from the menu's submenu "Headphones":
; the registers "output volume" of both channels in the audio
; chip AK4432 (boards R4 to R6), written through M2M's I2C controller
; (M2M/vhdl/i2c/i2c_controller.vhd). HDMI keeps its level.
; If the chip does not answer or the bus is stuck: go on without a message, but
; leave a code in the X16's settings RAM, clock chip register 0x20, unused by
; the ROM: PRINT I2CPEEK($6F,$20) in BASIC. 1 good, 2 no acknowledge, 3 bus
; never free, 4 transfer never began, 5 never ended.
; Changes no register.
X16_HP_SET      SYSCALL(enter, 1)

                MOVE    X16_HP_TABLE, R0
_X16HP_FIND     MOVE    @R0++, R8               ; menu line
                MOVE    @R0++, R1               ; R1: its register value
                RSUB    M2M$GET_SETTING, 1
                CMP     1, R9
                RBRA    _X16HP_FOUND, Z
                CMP     X16_HP_TABLE_END, R0
                RBRA    _X16HP_FIND, !Z         ; none: the last, the quietest

_X16HP_FOUND    MOVE    M2M$RAMROM_DEV, R2
                MOVE    M2M$RAMROM_4KWIN, R3
                MOVE    @R2, R4                 ; R4/R5: save the selection
                MOVE    @R3, R5
                MOVE    X16_I2C_DEV, @R2
                MOVE    0, @R3

                MOVE    X16_HP_R_BUSY, R7       ; R7: the code
                MOVE    1, R9                   ; wait until the bus is free
                RSUB    _X16HP_WAIT, 1
                RBRA    _X16HP_RET, !C

                ; Five bytes, two per word, high byte first: command, number
                ; of the left register (16 bits), left, right. The chip counts
                ; the register up by itself
                MOVE    M2M$RAMROM_DATA, R0
                MOVE    X16_HP_CMD, @R0++
                MOVE    R1, R6
                OR      X16_HP_REG, R6
                MOVE    R6, @R0++
                SWAP    R1, R6
                AND     0xFF00, R6
                MOVE    R6, @R0
                MOVE    X16_I2C_CONFIG, R0
                MOVE    X16_HP_SEND, @R0        ; starts the transfer

                ; The controller still says "idle" for up to 10 us after that:
                ; see it begin first, then end. "No acknowledge" (bit 2) ends
                ; it as well, and there is nothing to be done about it
                MOVE    X16_HP_R_BEGIN, R7
                XOR     R9, R9
                RSUB    _X16HP_WAIT, 1
                RBRA    _X16HP_RET, !C
                MOVE    X16_HP_R_END, R7
                XOR     R10, R10                ; collects the status bits
                MOVE    1, R9
                RSUB    _X16HP_WAIT, 1
                RBRA    _X16HP_RET, !C
                MOVE    X16_HP_R_NACK, R7
                AND     0x0004, R10
                RBRA    _X16HP_RET, !Z
                MOVE    X16_HP_R_OK, R7

_X16HP_RET      MOVE    X16_NV_DEV, @R2         ; the code for BASIC
                MOVE    0, @R3
                MOVE    X16_HP_RESULT, R0
                MOVE    R7, @R0
                MOVE    R4, @R2
                MOVE    R5, @R3
                SYSCALL(leave, 1)
                RET

; Wait until the I2C controller's status bit 0 (idle) is R9. Device selected.
; Returns C=1 if so, C=0 after X16_HP_LIMIT tries, and in R10 also all status
; bits seen ("no acknowledge" is cleared by the read that sees it). A transfer takes about
; 0.6 ms, the limit is some ms
_X16HP_WAIT     INCRB
                MOVE    X16_I2C_STATUS, R0
                MOVE    X16_HP_LIMIT, R1
_X16HP_W_LOOP   MOVE    @R0, R2
                OR      R2, R10
                AND     0x0001, R2
                CMP     R2, R9
                RBRA    _X16HP_W_OK, Z
                SUB     1, R1
                RBRA    _X16HP_W_LOOP, !Z
                AND     0xFFFB, SR              ; clear Carry
                RBRA    _X16HP_W_RET, 1
_X16HP_W_OK     OR      0x0004, SR              ; set Carry
_X16HP_W_RET    DECRB
                RET

; MAIN_LOOP_TASK callback function (patches/0005):
;
; Called in each round of the Shell's main loop while the core runs. Not
; called while the on-screen-menu or the file browser is open, nor from
; HANDLE_IO: so nobody else is using the 512-byte sector buffer.
; Changes no register.
;
; X16: save the X16's settings RAM (CORE/vhdl/nvram.vhd) in /X16/x16nvram,
; about 2 seconds after the X16 has changed it. No message and no new try if
; the card or the file is missing or the file has the wrong size: the next
; change tries again. The FAT32 library cannot create or lengthen a file.
MAIN_LOOP_TASK  INCRB
                MOVE    M2M$RAMROM_DEV, R0
                MOVE    M2M$RAMROM_4KWIN, R1
                MOVE    @R0, R2                 ; R2/R3: save the selection
                MOVE    @R1, R3
                MOVE    X16_NV_DEV, @R0
                MOVE    X16_NV_WIN_CTL, @R1
                MOVE    M2M$RAMROM_DATA, R4
                CMP     0, @R4                  ; changed?
                RSUB    X16_NV_SAVE, !Z
                MOVE    R2, @R0
                MOVE    R3, @R1
                DECRB
                RET

; Device and control window are selected
X16_NV_SAVE     SYSCALL(enter, 1)

                ; Clear "changed" first, then copy: if the X16 writes in the
                ; meantime, "changed" is set again and we save once more
                MOVE    M2M$RAMROM_DATA, R0
                MOVE    0, @R0
                MOVE    M2M$RAMROM_4KWIN, R1
                MOVE    0, @R1
                MOVE    X16_NV_BUF, R1
                MOVE    X16_NV_SIZE, R2
_X16NV_COPY     MOVE    @R0++, @R1++
                SUB     1, R2
                RBRA    _X16NV_COPY, !Z

                ; Mount the card again: it may be another one by now, and the
                ; handles of the old one would lead to a foreign sector. We
                ; use M2M's own device handle and also renew the handle of the
                ; menu's settings file: after our mount a new card accepts
                ; writes, and M2M would write to it with the old handle.
                ; CONFIG_FILE = 0 means: M2M does not save the menu's settings
                MOVE    CONFIG_FILE, R4
                MOVE    CONFIG_DEVH, R8
                MOVE    1, R9                   ; partition #1, as M2M
                SYSCALL(f32_mnt_sd, 1)
                CMP     0, R9
                RBRA    _X16NV_MOUNTED, Z
                MOVE    0, @R4                  ; no card
                RBRA    _X16NV_FAILED, 1

_X16NV_MOUNTED  CMP     0, @R4
                RBRA    _X16NV_OPEN, Z          ; M2M has no settings file
                MOVE    M2M$RAMROM_DEV, R0      ; its name: config.vhd
                MOVE    M2M$CONFIG, @R0
                MOVE    M2M$RAMROM_4KWIN, R0
                MOVE    M2M$CFG_CFG_FILE, @R0
                MOVE    R4, R9
                MOVE    M2M$RAMROM_DATA, R10
                MOVE    OPTM_ICOUNT, R11
                MOVE    @R11, R11
                RSUB    _X16NV_FOPEN, 1
                RBRA    _X16NV_OPEN, C
                MOVE    0, @R4

_X16NV_OPEN     MOVE    X16_NV_FILE, R9
                MOVE    X16_NV_NAME, R10
                MOVE    X16_NV_SIZE, R11
                RSUB    _X16NV_FOPEN, 1
                RBRA    _X16NV_FAILED, !C

                ; Write only if something differs
                MOVE    X16_NV_FILE, R8
                MOVE    X16_NV_BUF, R1
                MOVE    X16_NV_SIZE, R2
_X16NV_COMPARE  SYSCALL(f32_fread, 1)
                CMP     0, R10
                RBRA    _X16NV_FAILED, !Z
                CMP     R9, @R1++
                RBRA    _X16NV_WRITE, !Z
                SUB     1, R2
                RBRA    _X16NV_COMPARE, !Z
                RBRA    _X16NV_DONE, 1          ; nothing new

_X16NV_WRITE    XOR     R9, R9
                XOR     R10, R10
                SYSCALL(f32_fseek, 1)
                CMP     0, R9
                RBRA    _X16NV_FAILED, !Z
                MOVE    X16_NV_BUF, R1
                MOVE    X16_NV_SIZE, R2
_X16NV_BYTE     MOVE    @R1++, R9               ; still in the sector buffer
                SYSCALL(f32_fwrite, 1)
                CMP     0, R9
                RBRA    _X16NV_FAILED, !Z
                SUB     1, R2
                RBRA    _X16NV_BYTE, !Z
                SYSCALL(f32_fflush, 1)          ; now to the card
                CMP     0, R9
                RBRA    _X16NV_FAILED, !Z
                MOVE    X16_NV_LOG_OK, R8
                SYSCALL(puts, 1)
                RBRA    _X16NV_DONE, 1

_X16NV_FAILED   MOVE    X16_NV_LOG_ERR, R8
                SYSCALL(puts, 1)

                ; There is one sector buffer, but two device handles (see
                ; shell_vars.asm). Its content belongs to nobody now: both
                ; must read again, and nobody may write out our leftovers
_X16NV_DONE     MOVE    CONFIG_DEVH, R8
                ADD     FAT32$DEV_BUFFERED_FDH, R8
                MOVE    0, @R8
                MOVE    HANDLE_DEV, R8
                ADD     FAT32$DEV_BUFFERED_FDH, R8
                MOVE    0, @R8
                SYSCALL(leave, 1)
                RET

; Open a file on CONFIG_DEVH. R9: file handle, R10: name, R11: expected size
; Returns C=1 if the file is there and has this size (less than 64 KB)
_X16NV_FOPEN    INCRB
                MOVE    R9, R0
                MOVE    R11, R1
                MOVE    CONFIG_DEVH, R8
                XOR     R11, R11                ; "/" separates folders
                SYSCALL(f32_fopen, 1)
                CMP     0, R10
                RBRA    _X16NV_FO_NO, !Z
                MOVE    R0, R2
                ADD     FAT32$FDH_SIZE_HI, R2
                CMP     0, @R2
                RBRA    _X16NV_FO_NO, !Z
                MOVE    R0, R2
                ADD     FAT32$FDH_SIZE_LO, R2
                CMP     R1, @R2
                RBRA    _X16NV_FO_NO, !Z
                OR      0x0004, SR              ; set Carry
                RBRA    _X16NV_FO_RET, 1
_X16NV_FO_NO    AND     0xFFFB, SR              ; clear Carry
_X16NV_FO_RET   DECRB
                RET

; OSM_SEL_POST callback function:
;
; Called each time the user selects something in the on-screen-menu (OSM),
; and while the OSM is still visible. This means, that this callback function
; is called on each press of one of the valid selection keys with the
; exception that pressing a selection key while hovering over a submenu entry
; or exit point does not call this function. All the functionality and
; semantics associated with a certain menu item is already handled by the
; framework when OSM_SELECTED is called, so you are not able to change the
; basic semantics but you are able to add core specific additional
; "intelligent" semantics and behaviors.
;
; Input:
;   R8: selected menu group (as defined in config.vhd)
;   R9: selected item within menu group
;       in case of single selected items: 0=not selected, 1=selected
;   R10: OPTM_KEY_SELECT (by default means "Return") or
;        OPTM_KEY_SELALT (by default means "Space")
; Output:
;   R8: 0=OK, else pointer to string with error message
;   R9: 0=OK, else error code
;
; X16: a new headphone volume is heard at once. The line "Cartridge" shows its
; file, so it does not need M2M's "=" for a loaded file as well. Nothing reads
; that bit of the menu.
OSM_SEL_POST    CMP     X16_HP_GROUP, R8
                RBRA    _OSMSP_CART, !Z
                RSUB    X16_HP_SET, 1
                RBRA    _OSMSP_RET, 1
_OSMSP_CART     CMP     X16_CART_GROUP, R8
                RBRA    _OSMSP_RET, !Z
                MOVE    X16_MENU_CART, R8
                XOR     R9, R9
                RSUB    M2M$FORCE_MENU, 1
_OSMSP_RET      XOR     R8, R8
                XOR     R9, R9
                RET

; OSM_SEL_PRE callback function:
;
; Identical to the OSM_SEL_POST callback function (see above) but it is being
; called before the functionality and semantics associated with a certain
; menu item has been handled by the framework.
OSM_SEL_PRE     INCRB
                XOR     R8, R8
                XOR     R9, R9
                DECRB
                RET

; ----------------------------------------------------------------------------
; Core specific callback functions: Custom messages
; ----------------------------------------------------------------------------

; CUSTOM_MSG callback function:
;
; Called in various situations where the Shell needs to output a message
; to the end user. The situations and contexts are described in sysdef.asm
;
; Input:
;   R8: Situation (CMSG_* constants in sysdef.asm)
;   R9: Context   (CTX_* constants in sysdef.asm)
; Output:
;   R8: 0=no custom message available, otherwise pointer to string

CUSTOM_MSG      XOR     R8, R8
                RET              

; ----------------------------------------------------------------------------
; Core specific constants and strings
; ----------------------------------------------------------------------------

; File extensions of cartridges; the browser gives names in capital letters
X16_EXT_CRT     .ASCII_W ".CRT"
X16_EXT_BIN     .ASCII_W ".BIN"
X16_EXT_ROM     .ASCII_W ".ROM"

; Settings RAM: device and file as in globals.vhd, size and control window as
; in nvram.vhd
X16_NV_DEV      .EQU 0x0102
X16_NV_WIN_CTL  .EQU 0xFFFF
X16_NV_SIZE     .EQU 89
X16_NV_NAME     .ASCII_W "/X16/x16nvram"
X16_NV_LOG_OK   .ASCII_W "X16 settings saved.\n"
X16_NV_LOG_ERR  .ASCII_W "X16 settings NOT saved.\n"

; Page about unusable settings files: 38 characters per line
X16_CC_HEAD     .ASCII_P "\n Settings will not be saved.\n\n"
                .ASCII_W " File missing or wrong size:\n\n"
X16_CC_INDENT   .ASCII_W "   "
X16_CC_MENU     .ASCII_W "  (Help menu)\n"
X16_CC_X16      .ASCII_W "  (X16 settings)\n"
X16_CC_TAIL     .ASCII_P "\n Copy from the download to /X16 on\n"
                .ASCII_P " the SD card that has rom.bin.\n\n"
                .ASCII_P " Until then these settings are lost\n"
                .ASCII_P " at power-off.\n\n\n"
                .ASCII_W " Press Space to start.\n"

; Cartridge: group and line as in config.vhd, compared by check-menu.py, and
; the browser's first entry, also the menu's text for an empty slot
; (OPTM_S_CRTROM in config.vhd)
X16_CART_GROUP  .EQU 10                         ; OPTM_G_CART_LOAD
X16_MENU_CART   .EQU 37                         ; "Cartridge:%s"
X16_NONE_NAME   .ASCII_W "<None>"
X16_NONE_DATA   .EQU 8                          ; name, its end, folder flag

; Headphone volume. Group and lines as in config.vhd, compared by
; scripts/check-menu.py: number, then the line's text as comment
X16_HP_GROUP    .EQU 4                          ; OPTM_G_HEADPHONES
X16_MENU_HP_0   .EQU 20                         ; "0 dB"
X16_MENU_HP_10  .EQU 21                         ; "-10 dB"
X16_MENU_HP_20  .EQU 22                         ; "-20 dB"
X16_MENU_HP_30  .EQU 23                         ; "-30 dB"

; Menu line and register value: 0x18 = 0 dB, one more = 0.5 dB less
X16_HP_TABLE    .DW X16_MENU_HP_0,  0x0018
                .DW X16_MENU_HP_10, 0x002C
                .DW X16_MENU_HP_20, 0x0040
                .DW X16_MENU_HP_30, 0x0054
X16_HP_TABLE_END .DW 0

; I2C controller as QNICE sees it: device, configuration, status
X16_I2C_DEV     .EQU 0x0005                     ; C_DEV_I2C, qnice_wrapper.vhd
X16_I2C_CONFIG  .EQU 0x70F0
X16_I2C_STATUS  .EQU 0x70F1
X16_HP_CMD      .EQU 0xC000                     ; AK4432: "write", register..
X16_HP_REG      .EQU 0x0400                     ; ..0x0004
X16_HP_SEND     .EQU 0xA532                     ; bus 5, 5 bytes, address 0x19
X16_HP_LIMIT    .EQU 0x4000
X16_HP_RESULT   .EQU 0x7019                     ; settings RAM: register 0x20
X16_HP_R_OK     .EQU 1                          ; the chip has taken it all
X16_HP_R_NACK   .EQU 2                          ; no acknowledge
X16_HP_R_BUSY   .EQU 3                          ; the bus was never free
X16_HP_R_BEGIN  .EQU 4                          ; the transfer never began
X16_HP_R_END    .EQU 5                          ; it never ended

; This needs to be the last thing before the "Variables" sections starts
END_OF_ROM      .DW 0

; ----------------------------------------------------------------------------
; Variables: Need to be located in RAM
; ----------------------------------------------------------------------------

#ifdef RELEASE
                .ORG    0x8000                  ; RAM starts at 0x8000
#endif

; X16 settings RAM: file handle and copy of the bytes
X16_NV_FILE     .BLOCK  FAT32$FDH_STRUCT_SIZE
X16_NV_BUF      .BLOCK  89                      ; X16_NV_SIZE

; File browser: the entry "<None>"
X16_NONE_ELEM   .BLOCK  11                      ; SLL$OVRHD_SIZE + X16_NONE_DATA

; M2M Shell variables (only include, if you included "shell.asm" above)
#include "../../M2M/rom/shell_vars.asm"

; ----------------------------------------------------------------------------
; Heap and Stack: Need to be located in RAM after the variables
; ----------------------------------------------------------------------------

; The On-Screen-Menu uses the heap for several data structures. This heap
; is located before the main system heap in memory.
; You need to deduct MENU_HEAP_SIZE from the actual heap size below.
; Example: If your HEAP_SIZE would be 29696, then you write 29696-1024=28672
; instead, but when doing the sanity check calculations, you use 29696
MENU_HEAP_SIZE  .EQU 1024

#ifndef RELEASE

; heap for storing the sorted structure of the current directory entries
; this needs to be the last variable before the monitor variables as it is
; only defined as "BLOCK 1" to avoid a large amount of null-values in
; the ROM file
HEAP_SIZE       .EQU 6144                       ; 7168 - 1024 = 6144
HEAP            .BLOCK 1

; in RELEASE mode: 28k of heap which leads to a better user experience when
; it comes to folders with a lot of files
#else

HEAP_SIZE       .EQU 28672                      ; 29696 - 1024 = 28672
HEAP            .BLOCK 1

; The monitor variables use 22 words, round to 32 for being safe and subtract
; it from FF00 because this is at the moment the highest address that we
; can use as RAM: 0xFEE0
; The stack starts at 0xFEE0 (search var VAR$STACK_START in osm_rom.lis to
; calculate the address). To see, if there is enough room for the stack
; given the HEAP_SIZE do this calculation: Add 29696 words to HEAP which
; is currently 0xXXXX and subtract the result from 0xFEE0. This yields
; currently a stack size of more than 1.5k words, which is sufficient
; for this program.

                .ORG    0xFEE0                  ; TODO: automate calculation
#endif

; STACK_SIZE: Size of the global stack and should be a minimum of 768 words
; after you subtract B_STACK_SIZE.
; B_STACK_SIZE: Size of local stack of the the file- and directory browser. It
; should also have a minimum size of 768 words. If you are not using the
; Shell, then B_STACK_SIZE is not used.
STACK_SIZE      .EQU    1536
B_STACK_SIZE    .EQU    768

#include "../../M2M/rom/main_vars.asm"
